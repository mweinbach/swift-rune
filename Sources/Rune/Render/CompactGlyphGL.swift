#if canImport(CRuneGL)
import CRuneGL
import Foundation

final class CompactGlyphGL {
    let recorder = GlyphPackRecorder()
    var enabled = true
    var state: CompactGlyphState?
    var wideLCDEnabled = true

    /// All three links run on the GL owner. A pending link holds only
    /// driver state and a paced refresh, never a borrowed source buffer.
    private struct Program {
        enum Kind { case gray, compactLCD, wideLCD }
        let kind: Kind
        var ready: Bool?
        var check: OutlineDriverCheck?

        mutating func link(_ handle: OpaquePointer, wake: Waker?,
                           vertex: String? = nil, fragment: String? = nil) {
            var error = [CChar](repeating: 0, count: 2048)
            let capacity = error.count
            #if canImport(Dispatch) && !os(WASI)
            let wait: Int32 = wake == nil ? 1 : 0
            #else
            let wait: Int32 = 1
            #endif
            let status = kind == .wideLCD
                ? rune_gl_compile_lcd_atlas(handle, vertex, fragment, wait, &error, capacity)
                : rune_gl_compile_compact(handle, kind == .gray ? 0 : 1, vertex, fragment, wait, &error, capacity)
            if status == 2, let wake {
                let pending = check ?? OutlineDriverCheck()
                check = pending
                _ = pending.takeRefresh()
                pending.schedule(wake)
            } else {
                check = nil
                ready = status == 1
            }
        }

        mutating func prepare(handle: OpaquePointer, wake: Waker?,
                              shaderSource: (String) throws -> String) -> Bool {
            if let ready { return ready }
            if check != nil { return false }
            let wide = kind == .wideLCD
            guard wide || (COMPACT_GLYPH_BYTES == 24 && COMPACT_STYLE_ENTRY_BYTES == 64
                           && MemoryLayout<CompactGlyphRun>.stride == 20),
                  ShaderSourceRegistry.shared.override(named: "frame.vert") == nil,
                  ShaderSourceRegistry.shared.override(named: "frame.frag") == nil,
                  ShaderSourceRegistry.shared.override(named: "common_frame.frag") == nil,
                  let vertex = try? shaderSource(wide ? "frame.vert" : "compact_glyph.vert"),
                  let frame = try? shaderSource("frame.frag"), frame.contains("float kind = vParams.y;") else {
                ready = false
                return false
            }
            let prefix = kind == .gray ? "" : "#define RUNE_ATLAS_LCD 1\n"
            let fragment = frame.replacingOccurrences(of: "float kind = vParams.y;", with: "const float kind = 2.0;")
            link(handle, wake: wake, vertex: prefix + vertex, fragment: prefix + fragment)
            return ready == true
        }
    }

    private var gray = Program(kind: .gray)
    private var compactLCD = Program(kind: .compactLCD)
    private var wideLCD = Program(kind: .wideLCD)

    var pending: Bool { gray.check != nil || compactLCD.check != nil || wideLCD.check != nil }

    func takeRefresh() -> Bool {
        let first = gray.check?.takeRefresh() == true
        let second = compactLCD.check?.takeRefresh() == true
        return wideLCD.check?.takeRefresh() == true || first || second
    }

    func poll(handle: OpaquePointer, wake: Waker?) {
        if gray.check != nil { gray.link(handle, wake: wake) }
        if compactLCD.check != nil { compactLCD.link(handle, wake: wake) }
        if wideLCD.check != nil { wideLCD.link(handle, wake: wake) }
    }

    func prepareLCD(handle: OpaquePointer, compact: Bool,
                    shaderSource: (String) throws -> String) -> Bool {
        if pending { poll(handle: handle, wake: nil) }
        if compact {
            guard rune_gl_compact_allowed(handle) != 0 else { return false }
            return compactLCD.prepare(handle: handle, wake: nil, shaderSource: shaderSource)
        }
        return wideLCD.prepare(handle: handle, wake: nil, shaderSource: shaderSource)
    }

    func forgetProgram() {
        gray = Program(kind: .gray)
        compactLCD = Program(kind: .compactLCD)
        wideLCD = Program(kind: .wideLCD)
        state = nil
    }

    func trim(handle: OpaquePointer, now: TimeInterval?) {
        guard state != nil else { return }
        state?.trimCPUShadow(at: now)
        let glyphs = state?.glyphCount ?? 0, styles = state?.styleCount ?? 0
        if rune_gl_trim_compact(handle, glyphs, styles) != 0 {
            // Keep exclusions until a subsequent ordinary upload repairs them.
            state?.sync.step(.buffersRecreated)
        }
    }

    /// Scope all borrowed arrays to one C call. No pointer survives an error,
    /// rejected shader, skipped presentation or nested draw.
    private func withCompactInput(_ upload: CompactGlyphUpload, handle: OpaquePointer,
                                  draw: () throws -> Void) rethrows -> Bool {
        let next = upload.next
        var spans: [UInt32] = []
        spans.reserveCapacity(upload.styleWrites.count * 2)
        for style in upload.styleWrites {
            spans.append(UInt32(style.lowerBound))
            spans.append(UInt32(style.count))
        }
        return try next.plan.runs.withUnsafeBytes { runs in
            try next.plan.glyphs.withUnsafeBytes { vertices in
                try next.plan.styles.withUnsafeBytes { styles in
                    try spans.withUnsafeBufferPointer { words in
                        var input = RuneGLCompactInput(
                            runs: runs.baseAddress, run_count: next.plan.runs.count, wide_count: next.wideCount,
                            vertices: vertices.baseAddress, vertex_count: next.glyphCount,
                            vertex_first: upload.glyphWrites.lowerBound, vertex_length: upload.glyphWrites.count,
                            styles: styles.baseAddress, style_count: next.styleCount, style_spans: words.baseAddress,
                            style_span_count: upload.styleWrites.count)
                        guard rune_gl_compact_glyphs(handle, &input) != 0 else { return false }
                        defer { _ = rune_gl_compact_glyphs(handle, nil) }
                        try draw()
                        return true
                    }
                }
            }
        }
    }

    func submit(handle: OpaquePointer, instances: [RenderInstance], baseline: InstanceUploadBaseline?,
                plan: InstanceWritePlan, replaced: Bool, bundled: Bool, lcd: Bool, wake: Waker?,
                shaderSource: (String) throws -> String,
                draw: (CompactGlyphUpload) throws -> Void) rethrows -> CompactGlyphUpload {
        let old = replaced ? nil : state
        if pending { poll(handle: handle, wake: wake) }
        let pinned = RenderFrameProfile.shared.pinned != false
        let eligible = pinned && enabled && bundled && gray.ready != false && rune_gl_compact_allowed(handle) != 0
        let allowed = eligible && (gray.ready == true ||
            (hasCompactGlyphCandidate(instances) &&
                gray.prepare(handle: handle, wake: wake, shaderSource: shaderSource)))
        let allowLCD = eligible && lcd && (compactLCD.ready == true ||
            (compactLCD.ready == nil && hasCompactLCDCandidate(instances) &&
                compactLCD.prepare(handle: handle, wake: wake, shaderSource: shaderSource)))
        var upload = CompactGlyphUpload(previous: old, baseline: baseline, instances: instances,
                                        dirty: plan.spans, allowed: allowed, allowLCD: allowLCD,
                                        effectiveLCD: lcd, lcdPipelineBuilt: compactLCD.ready == true)
        // Short, rotated or unpackable wide spans can remain after packing.
        // Only the renderer can verify each resulting page and clip run.
        let useWideLCD = pinned && lcd && bundled && wideLCDEnabled
        if useWideLCD, wideLCD.ready == nil, wideLCD.check == nil,
           upload.next.glyphCount < instances.count,
           instances.contains(where: { $0.isLCDGlyph && !($0.radii.w > 0) }) {
            _ = wideLCD.prepare(handle: handle, wake: wake, shaderSource: shaderSource)
        }
        rune_gl_enable_lcd_atlas(handle, useWideLCD && wideLCD.ready == true ? 1 : 0)
        let observer = recorder.isEnabled || RenderFrameProfile.shared.reportPins ? GlyphDrawObservation(instances, hasShadow: plan.baseline.shadow != nil) : nil
        if let observer {
            rune_gl_glyph_observer(handle, { opaque, start, count, flags in
                guard let opaque else { return }
                let tap = Unmanaged<GlyphDrawObservation>.fromOpaque(opaque).takeUnretainedValue()
                tap.observe(start..<(start + count), flags: flags)
            }, Unmanaged.passUnretained(observer).toOpaque())
        }
        defer {
            if let observer {
                rune_gl_glyph_observer(handle, nil, nil)
                observer.finish(recorder)
            }
        }
        if !upload.next.plan.isEmpty {
            if allowed {
                rune_gl_prepare_compact_capacity(handle, upload.next.glyphCount)
                if rune_gl_compact_needs_full(handle, upload.next.glyphCount, upload.next.styleCount) != 0 {
                    if upload.next.sync != .syncedWithShadow {
                        var unsynced = old
                        unsynced?.sync.step(.buffersRecreated)
                        upload = CompactGlyphUpload(previous: unsynced, baseline: baseline, instances: instances,
                                                    dirty: plan.spans, allowed: true, allowLCD: allowLCD,
                                                    effectiveLCD: lcd, lcdPipelineBuilt: compactLCD.ready == true)
                    }
                    upload.forceCompleteUpload()
                }
                if try withCompactInput(upload, handle: handle, draw: { try draw(upload) }) {
                    return upload
                }
            }
            // A missing pipeline or unsupported binding alignment is safe even
            // after an earlier compact frame. Repair every previously skipped slot.
            upload = CompactGlyphUpload(previous: old, baseline: baseline, instances: instances,
                                        dirty: plan.spans, allowed: false)
        }
        try draw(upload)
        return upload
    }
}

extension PortableGLRenderer {
    func setCompactGlyphsEnabled(_ enabled: Bool) { compactGlyphs.enabled = enabled }
    func setGlyphPackTelemetry(_ enabled: Bool) { compactGlyphs.recorder.setEnabled(enabled) }
    func glyphPackTelemetryEnabled() -> Bool { compactGlyphs.recorder.isEnabled }
    func glyphPackStats() -> GlyphPackStats { compactGlyphs.recorder.snapshot() }
    func takeGlyphPackStats() -> GlyphPackStats { compactGlyphs.recorder.take() }
    func resetGlyphPackStats() { compactGlyphs.recorder.reset() }

    var wideLCDAtlasDraws: UInt64 {
        guard let handle else { return 0 }
        return rune_gl_lcd_atlas_draws(handle)
    }
}
#endif
