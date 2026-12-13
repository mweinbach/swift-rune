#if canImport(CRuneGL)
import CRuneGL
import Foundation

/// Specialized versions of the app's bundled GL shaders. The regular shader
/// remains available throughout compilation, partial failures and hot reload.
final class PinnedGL {
    private(set) var ready: RenderPipelinePins = []
    private(set) var errors: [PinnedPipelineSlot: String] = [:]
    var enabled: RenderPipelinePins = [.draw, .layer]
    var forceSplit = false
    var forcedPreparationAttempted = false
    private var runs = PinnedFrameRuns()

    func forgetPrograms() {
        ready = []
        errors = [:]
        forcedPreparationAttempted = false
        runs.reset()
    }

    private func source(_ shader: String, slot: PinnedPipelineSlot, load: (String) throws -> String) throws -> String? {
        let marker = "float kind = vParams.y;"
        guard shader.contains(marker) else { return nil }
        var fragment = shader.replacingOccurrences(of: marker, with: "const float kind = \(slot.kind.rawValue).0;")
        if slot == .glyph { fragment = try load("outline.frag") + "\n" + fragment }
        if slot == .imageFast {
            // The direct upload may add nearest sampling after classification.
            // Preserve nearest and the opacity witness when folding known flags.
            let flags = "uint flags = uint(max(vParams.z, 0.0) + 0.5);"
            let wrap = "uint wrap = uint(max(vParams.w, 0.0) + 0.5);"
            guard fragment.contains(flags), fragment.contains(wrap) else { return nil }
            fragment = fragment.replacingOccurrences(of: flags, with: "uint flags = 1u | (uint(vParams.z + 0.5) & 132u);")
                .replacingOccurrences(of: wrap, with: "const uint wrap = 0u;")
        }
        return fragment
    }

    func compile(_ slots: [PinnedPipelineSlot], handle: OpaquePointer,
                 cancelled: () -> Bool, load: (String) throws -> String) {
        guard !cancelled(), let vertex = try? load("frame.vert"), let fragment = try? load("frame.frag") else { return }
        let built = PinnedPipelineSlot.compile(slots, cancelled: cancelled) { slot -> RenderPipelinePins? in
            if ready.contains(slot.mask) { return slot.mask }
            let vs: String, text: String
            if slot == .rectOpaque {
                guard let opaqueVertex = try? load("rect_opaque.vert"),
                      let opaqueFragment = try? load("rect_opaque.frag") else { return nil }
                vs = opaqueVertex
                text = opaqueFragment
            } else if slot == .rectFast {
                guard let fast = try? load("rect_fast.frag") else { return nil }
                vs = vertex
                text = fast
            } else if slot == .layer {
                // A layer is composited with the fullscreen shader after
                // its children have rendered, outside the instance spans.
                let mode = "uniform int uMode;"
                guard let fullscreen = try? load("fullscreen.vert"),
                      let layer = try? load("layer.frag"), layer.contains(mode) else { return nil }
                vs = fullscreen
                text = layer.replacingOccurrences(of: mode, with: "const int uMode = 1;")
            } else {
                guard let specialized = try? source(fragment, slot: slot, load: load) else { return nil }
                vs = vertex
                text = specialized
            }
            var error = [CChar](repeating: 0, count: 2048)
            let count = error.count
            guard rune_gl_pin_frame(handle, UInt32(slot.rawValue), vs, text, &error, count) != 0 else {
                errors[slot] = error.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
                return nil
            }
            errors.removeValue(forKey: slot)
            return slot.mask
        }
        if let built {
            let programs = PinnedPipelineSlot.scatter(built, slots: slots)
            for case let mask? in programs { ready.formUnion(mask) }
        }
    }

    func withPrograms(handle: OpaquePointer, kinds: [RunKind], rebatched: Bool,
                      lcd: Bool, draw: () throws -> Void) rethrows {
        let forced = RenderFrameProfile.shared.pinned
        let available: RenderPipelinePins = forced == false ? [] : ready.intersection(enabled)
        let useLayer = available.contains(.layer)
        if useLayer { rune_gl_pinned_layer(handle, 1) }
        defer { if useLayer { rune_gl_pinned_layer(handle, 0) } }
        guard available.hasDrawPinned, rune_gl_compact_allowed(handle) != 0 else {
            if rebatched { runs.reset() }
            return try draw()
        }
        runs.prepare(kinds: kinds, rebatched: rebatched, available: available, lcd: lcd, forceSplit: forceSplit || forced == true)
        guard !runs.words.isEmpty else { return try draw() }
        try runs.words.withUnsafeBytes { bytes in
            _ = rune_gl_pinned_runs(handle, bytes.bindMemory(to: UInt32.self).baseAddress, runs.words.count, kinds.count)
            defer { _ = rune_gl_pinned_runs(handle, nil, 0, 0) }
            try draw()
        }
    }
}

extension PortableGLRenderer {
    func pinnedDraws(_ slot: PinnedPipelineSlot) -> UInt64 {
        guard let handle else { return 0 }
        return rune_gl_pinned_draws(handle, UInt32(slot.rawValue))
    }

    /// Run on the existing context-owning startup worker. Avoid compiling
    /// shaders for content that the first visible frame never uses.
    func prepareWindowPipelines(_ frame: RenderFrame, cancelled: () -> Bool) {
        let forced = RenderFrameProfile.shared.pinned
        guard !cancelled(), forced != false,
              forced == true || !GpuFallbackChain.isSoftwareAdapter(backend: adapter.backend.rawValue, deviceType: .other,
                                                   name: adapter.device) else { return }
        let kinds = frame.instances.map(RunKind.of)
        var wanted: RenderPipelinePins = []
        emitSpanDraws(kinds, span: kinds.indices, pinned: .draw, lcdPass: frame.requestsLCD, forceSplit: forced == true) { _, slot in
            if let pin = slot.pin { wanted.insert(pin.mask) }
        }
        if frame.instances.contains(where: { $0.primitiveKind == .layer }) { wanted.insert(.layer) }
        if !wanted.isEmpty { preparePinned(wanted, cancelled: cancelled) }
    }
}
#endif
