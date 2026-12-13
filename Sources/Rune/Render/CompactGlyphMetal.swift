import Foundation

extension RenderShaders {
    /// Use the ordinary projection and fragment code so clipping, transfer,
    /// coverage gamma and byte rounding track the wide path exactly.
    static let compactGlyphMSL = shaderMSL + """

    struct CompactGlyphVertex {
        packed_float4 rect;
        ushort2 uvOrigin;
        uint styleIndex;
    };
    struct CompactGlyphStyle {
        float4 fill;
        float4 clip;
        uint4 fade;
        float4 gammaAndPad;
    };

    vertex RenderOut vs_glyph_compact(
        uint vi [[vertex_id]],
        uint iid [[instance_id]],
        const device CompactGlyphVertex *vertices [[buffer(0)]],
        constant RenderGlobals &g [[buffer(1)]],
        constant CompactGlyphStyle *styles [[buffer(2)]]
    ) {
        CompactGlyphVertex v = vertices[iid];
        CompactGlyphStyle style = styles[min(v.styleIndex, 63u)];
        RenderInstanceIn i;
        i.rect = float4(v.rect);
        #ifdef RUNE_ATLAS_LCD
        i.radii = float4(max(1.0f, style.gammaAndPad.y), 0.0, 0.0, 0.0);
        #else
        i.radii = float4(0.0);
        #endif
        i.fill = style.fill;
        i.border = float4(0.0);
        i.params = float4(0.0, 2.0, 0.0, style.gammaAndPad.x);
        i.uv = float4(float2(v.uvOrigin), 0.0, 0.0);
        i.clip = style.clip;
        i.fade = style.fade;
        return base_vs(i, vi, g);
    }
    """
}

#if canImport(Metal) && canImport(QuartzCore)
@preconcurrency import Metal
import RuneStaging
import QuartzCore

struct MetalCompactGlyphPipelines {
    let gray: MTLRenderPipelineState
    let lcd: MTLRenderPipelineState?
    let effectiveLCD: Bool
    let lcdPipelineBuilt: Bool
}

struct CompactGlyphPipelineKey: Hashable {
    let format: MTLPixelFormat
    let lcd: Bool
}

/// A compile holds immutable shader resources. The render engine owns the
/// completion ticket and adopts the result between frames on its own thread.
struct CompactGlyphBuild: @unchecked Sendable {
    let device: MTLDevice
    let key: CompactGlyphPipelineKey
    let lcdFragment: MTLFunction?

    struct Prepared: @unchecked Sendable {
        let pipeline: MTLRenderPipelineState
    }

    func compile() throws -> Prepared {
        let source = key.lcd
            ? "#define RUNE_ATLAS_LCD 1\n" + RenderShaders.compactGlyphMSL
            : RenderShaders.compactGlyphMSL
        let pipeline = try ShaderLibraryCache.makeState(
            named: key.lcd ? "glyph_compact_lcd" : "glyph_compact", source: source,
            requiredFunction: "vs_glyph_compact", on: device, variant: key.format
        ) { library, _ in
            guard let vertex = library.makeFunction(name: "vs_glyph_compact"),
                  let fragment = lcdFragment ?? library.makeFunction(name: "fs") else {
                throw MetalRenderer.RendererError.shaderCompileFailed("Missing compact glyph entry points")
            }
            return try RenderFrameEngine.makePipeline(device: device, vert: vertex, frag: fragment,
                format: key.format, additive: false, dualSource: key.lcd)
        }
        return Prepared(pipeline: pipeline)
    }
}

extension RenderFrameEngine {
    private func acceptCompact(_ result: Result<CompactGlyphBuild.Prepared, Error>,
                               for key: CompactGlyphPipelineKey) -> MTLRenderPipelineState? {
        switch result {
        case let .success(output):
            if key.lcd { compactLCDPipelines[key.format] = output.pipeline }
            else { compactGlyphPipelines[key.format] = output.pipeline }
            return output.pipeline
        case .failure:
            // A refused LCD variant leaves the gray compact pipeline usable.
            if key.lcd { unsupportedCompactLCDFormats.insert(key.format) }
            else { unsupportedCompactFormats.insert(key.format) }
            return nil
        }
    }

    @discardableResult
    func pollCompactGlyphs(wait: Bool = false) -> Bool {
        guard !pendingCompact.isEmpty else { return false }
        var changed = false
        for (key, job) in pendingCompact {
            guard let result = job.take(wait: wait) else { continue }
            pendingCompact[key] = nil
            _ = acceptCompact(result, for: key)
            changed = true
        }
        return changed
    }

    private func makeCompactGlyphPipeline(format: MTLPixelFormat,
                                          lcdFragment: MTLFunction? = nil) -> MTLRenderPipelineState? {
        let key = CompactGlyphPipelineKey(format: format, lcd: lcdFragment != nil)
        let wake = outlineText.asyncSubpixel ? subpixelWake : nil
        if let job = pendingCompact[key] {
            // A synchronous capture joins an outstanding compile, even if its
            // scheduled owner wake hasn't been serviced yet.
            guard wake == nil, let result = job.take(wait: true) else { return nil }
            pendingCompact[key] = nil
            return acceptCompact(result, for: key)
        }
        let inputs = CompactGlyphBuild(device: device, key: key, lcdFragment: lcdFragment)
        if let wake {
            pendingCompact[key] = OutlinePipelineBuild(wake: wake) { try inputs.compile() }
            return nil
        }
        return acceptCompact(Result { try inputs.compile() }, for: key)
    }

    func prepareGlyphLCD(format: MTLPixelFormat, compact: Bool) -> Bool {
        guard ShaderSourceRegistry.shared.override(named: "shader_windfoil_rgb") == nil else { return false }
        let asynchronous = outlineText.asyncSubpixel
        outlineText.asyncSubpixel = false
        defer { outlineText.asyncSubpixel = asynchronous }
        guard outlineSupport(format: format, lcd: true).lcd else { return false }
        if !compact { return true }
        guard ShaderSourceRegistry.shared.override(named: "glyph_compact") == nil,
              ShaderSourceRegistry.shared.override(named: "shader") == nil,
              !unsupportedCompactLCDFormats.contains(format),
              let fragment = outlineText.compactLCDFragment else { return false }
        if compactLCDPipelines[format] != nil { return true }
        return makeCompactGlyphPipeline(format: format, lcdFragment: fragment) != nil
    }

    func compactGlyphPipeline(for frame: RenderFrame, format: MTLPixelFormat) -> MetalCompactGlyphPipelines? {
        guard RenderFrameProfile.shared.pinned != false, uploader.compactGlyphsEnabled, springBindings == nil,
              frame.instances.count >= MIN_COMPACT_GLYPH_RUN,
              !unsupportedCompactFormats.contains(format),
              ShaderSourceRegistry.shared.override(named: "shader") == nil else { return nil }

        let gray: MTLRenderPipelineState?
        if let existing = compactGlyphPipelines[format] { gray = existing }
        else {
            guard hasCompactGlyphCandidate(frame.instances) else { return nil }
            gray = makeCompactGlyphPipeline(format: format)
        }
        var lcd: MTLRenderPipelineState?
        let effectiveLCD = frame.clearColor.w >= 1 && frame.requestsLCD
        if effectiveLCD,
           !unsupportedCompactLCDFormats.contains(format),
           ShaderSourceRegistry.shared.override(named: "glyph_compact") == nil,
           ShaderSourceRegistry.shared.override(named: "shader_windfoil_rgb") == nil,
           compactLCDPipelines[format] != nil || hasCompactLCDCandidate(frame.instances),
           outlineText.pipeline(vertex: uberVert, format: format, additive: false,
                                dualSource: true, wake: subpixelWake) != nil,
           let fragment = outlineText.compactLCDFragment {
            lcd = compactLCDPipelines[format] ?? makeCompactGlyphPipeline(format: format, lcdFragment: fragment)
        }
        guard let gray else { return nil }
        return MetalCompactGlyphPipelines(gray: gray, lcd: lcd, effectiveLCD: effectiveLCD,
                                          lcdPipelineBuilt: compactLCDPipelines[format] != nil)
    }
}

/// An encoding snapshot borrows immutable buffers from a single wide-buffer
/// slot until the command containing this draw completes.
struct MetalCompactGlyphBinding {
    let pipeline: MetalCompactGlyphPipelines
    let vertices: MTLBuffer
    let styles: MTLBuffer
    let runs: [CompactGlyphRun]

    func draw(_ span: Range<Int>, styleBlock: UInt32, isLCD: Bool, encoder: MTLRenderCommandEncoder,
              pass: inout PassRenderState) {
        // The upload plan only excludes LCD ranges after this format has
        // both the dual-source state and the matching outline fragment.
        if isLCD {
            guard let lcd = pipeline.lcd else { preconditionFailure("LCD compact run without pipeline") }
            pass.bindPipeline(lcd, to: encoder)
        } else { pass.bindPipeline(pipeline.gray, to: encoder) }
        pass.bindVertex(vertices, offset: span.lowerBound * COMPACT_GLYPH_BYTES, index: 0, to: encoder)
        pass.bindVertex(styles, offset: Int(styleBlock) * COMPACT_STYLE_BLOCK_BYTES, index: 2, to: encoder)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: span.count)
    }
}

struct MetalCompactGlyphStorage {
    private(set) var state: CompactGlyphState?
    private var vertices: MTLBuffer?
    private var vertexCooldown = BufferCooldown()
    private var styles: MTLBuffer?
    var allocatedBytes: Int { (vertices?.length ?? 0) + (styles?.length ?? 0) }
    var retirementBuffers: [MTLBuffer] { [vertices, styles].compactMap { $0 } }

    func binding(_ pipeline: MetalCompactGlyphPipelines?) -> MetalCompactGlyphBinding? {
        guard let pipeline, let vertices, let styles, let state, state.sync.isSynced,
              !state.plan.isEmpty else { return nil }
        return MetalCompactGlyphBinding(pipeline: pipeline, vertices: vertices, styles: styles, runs: state.plan.runs)
    }

    func canReuse(_ pipeline: MetalCompactGlyphPipelines?) -> Bool {
        guard let state, state.sync.isSynced else { return false }
        return !vertexCooldown.hasDeferredShrink && state.enabled == (pipeline != nil)
            && state.plan.packedAllowLCD == (pipeline?.lcd != nil)
    }

    func collectGpuResources(into usage: inout GpuResourceUsage) {
        if let vertices { usage[.instanceBuffers].add(bytes: UInt64(vertices.length)) }
        if let styles { usage[.instanceBuffers].add(bytes: UInt64(styles.length)) }
    }

    @discardableResult
    mutating func trim(at now: TimeInterval?) -> Bool {
        state?.trimCPUShadow(at: now)
        let vertexCap = vertices?.length ?? 0
        let styleCap = styles?.length ?? 0
        let usedVertices = (state?.glyphCount ?? 0) * COMPACT_GLYPH_BYTES
        let usedStyles = max(1, state?.plan.styleBlocks ?? 0) * COMPACT_STYLE_BLOCK_BYTES
        let releaseVertices = vertexCooldown.trim(
            currentBytes: vertexCap, usedBytes: usedVertices, minBytes: COMPACT_GLYPH_BUFFER_MIN_BYTES,
            stride: COMPACT_GLYPH_BYTES
        ) != nil
        let releaseStyles = usedStyles <= styleCap / 4
        guard releaseVertices || releaseStyles else { return false }
        if releaseVertices { vertices = nil }
        if releaseStyles { styles = nil }
        state?.sync.step(.buffersRecreated)
        return true
    }

    private static func buffer(device: MTLDevice, previous: MTLBuffer?, needed: Int,
                               initial: Int, label: String) -> MTLBuffer? {
        if let previous, previous.length >= needed { return previous }
        var size = initial
        while size < needed && size <= Int.max / 2 { size *= 2 }
        let buffer = device.makeBuffer(length: max(needed, size), options: .storageModeShared)
        buffer?.label = label
        return buffer
    }

    mutating func submit(device: MTLDevice, instances: [RenderInstance], previous: InstanceUploadBaseline?,
                         dirty: [Range<Int>], pipeline: MetalCompactGlyphPipelines?) -> CompactGlyphUpload {
        var change = CompactGlyphUpload(previous: state, baseline: previous, instances: instances,
                                        dirty: dirty, allowed: pipeline != nil, allowLCD: pipeline?.lcd != nil,
                                        effectiveLCD: pipeline?.effectiveLCD, lcdPipelineBuilt: pipeline?.lcdPipelineBuilt)
        if change.next.plan.isEmpty {
            state = change.next
            return change
        }
        let glyphBytes = change.next.glyphCount * COMPACT_GLYPH_BYTES
        let styleBytes = change.next.plan.styleBlocks * COMPACT_STYLE_BLOCK_BYTES
        let shrinkVertices = vertexCooldown.demand(
            count: change.next.glyphCount, currentBytes: vertices?.length ?? 0,
            stride: COMPACT_GLYPH_BYTES, allocationFloor: COMPACT_GLYPH_BUFFER_MIN_BYTES
        ) != nil
        guard let vb = Self.buffer(device: device, previous: shrinkVertices ? nil : vertices, needed: glyphBytes,
                                   initial: COMPACT_GLYPH_BUFFER_MIN_BYTES, label: "Rune gray glyphs"),
              let sb = Self.buffer(device: device, previous: styles, needed: styleBytes,
                                   initial: COMPACT_STYLE_BLOCK_BYTES, label: "Rune glyph styles") else {
            change = CompactGlyphUpload(previous: state, baseline: previous, instances: instances,
                                        dirty: dirty, allowed: false)
            state = change.next
            return change
        }
        if vertices !== vb || styles !== sb {
            // GPU bindings are recreated only in a writable ring slot. A trim
            // marks the slot unsynchronized so its next plan re-packs all data.
            change.forceCompleteUpload()
            vertices = vb
            styles = sb
        }
        if !change.glyphWrites.isEmpty {
            change.next.plan.glyphs.withUnsafeBytes { bytes in
                let offset = change.glyphWrites.lowerBound * COMPACT_GLYPH_BYTES
                vb.contents().advanced(by: offset).copyMemory(from: bytes.baseAddress!.advanced(by: offset),
                                                               byteCount: change.glyphWrites.count * COMPACT_GLYPH_BYTES)
            }
        }
        if !change.styleWrites.isEmpty {
            change.next.plan.styles.withUnsafeBytes { bytes in
                for range in change.styleWrites {
                    let offset = range.lowerBound * COMPACT_STYLE_ENTRY_BYTES
                    sb.contents().advanced(by: offset).copyMemory(from: bytes.baseAddress!.advanced(by: offset),
                                                                   byteCount: range.count * COMPACT_STYLE_ENTRY_BYTES)
                }
            }
        }
        state = change.next
        return change
    }
}
#endif
