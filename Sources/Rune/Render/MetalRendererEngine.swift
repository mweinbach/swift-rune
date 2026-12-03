import Foundation
import RuneRef
#if canImport(simd)
import simd
#endif

#if canImport(Metal) && canImport(QuartzCore)
@preconcurrency import Metal
import QuartzCore

/// What a compositor that paints only through the renderer (`Compositor.partialFrames`) said of
/// this frame (`damaged.rs::Slots`, `73a372dd6`): none (draws whole), its frame (armed rectangles;
/// effect slots draw it whole), or its frame with unchanged slots (`effectsUnchanged`).
public enum DamageSlots: Sendable, Equatable {
    case off
    case armed
    case unchanged
}

/// Upstream-parity GPU rendering engine for `RenderFrame` (`render.rs` + `pass.rs` + `layers.rs` + `backdrop_blur.rs` + `layer_blur.rs`).
internal final class RenderFrameEngine {
    let device: MTLDevice

    // Main uber-shader pipelines (`vs` and `vs_springs`) across pixel formats & blend modes
    var uberVert: MTLFunction
    var uberVertSprings: MTLFunction
    var uberFrag: MTLFunction

    var pipelineSRGB: MTLRenderPipelineState
    var pipelineGamma: MTLRenderPipelineState
    var pipelineFloat: MTLRenderPipelineState?
    var pipelineAddSRGB: MTLRenderPipelineState?
    var pipelineAddGamma: MTLRenderPipelineState?
    var pipelineAddFloat: MTLRenderPipelineState?

    var pipelineSpringsSRGB: MTLRenderPipelineState
    var pipelineSpringsGamma: MTLRenderPipelineState
    var pipelineSpringsFloat: MTLRenderPipelineState?
    var pipelineSpringsAddSRGB: MTLRenderPipelineState?
    var pipelineSpringsAddGamma: MTLRenderPipelineState?
    var pipelineSpringsAddFloat: MTLRenderPipelineState?
    private struct ExtraPipelineKey: Hashable {
        let formatRawValue: UInt
        let additive: Bool
        let springs: Bool
    }
    private var extraPipelines: [ExtraPipelineKey: MTLRenderPipelineState] = [:]
    fileprivate var layersPreparedState: (instances: [RenderInstance], tracker: ResidentLayerTracker?, width: Int, height: Int, revision: UInt64)?

    var layerBlur: LayerBlurPipeline?
    let backdropBlur: BackdropBlurPass
    let layersPool: LayersPool = LayersPool()
    let uploader: AtlasUploader = AtlasUploader()
    let maskFill = MetalOutlineAtlasFill()
    let outlineText: MetalOutlineText
    let breakers: PipelineBreakers = PipelineBreakers()
    let gpuLoss: GpuDeviceTracker

    struct BackdropEntry {
        let format: MTLPixelFormat
        let texture: MTLTexture
    }

    var springBindings: GPUSpringBindings?
    var springTimeSeconds: Double = 0
    var backdrops: [BackdropEntry] = []
    var backdropUsed = false
    var currentFormat: MTLPixelFormat = .bgra8Unorm_srgb
    var hasExplicitFormat: Bool = false
    var extraFormats: [MTLPixelFormat] = []
    var lastViewportSize: (Int, Int) = (0, 0)

    // Retained-frame partial damage state (`render/damaged.rs`, `#3040`, `#3081`, `#29ffe62bb`).
    struct RetainedDamageTarget {
        let texture: MTLTexture
        let format: MTLPixelFormat
        var current: Bool
    }
    struct DamageClearPipeline {
        let pipeline: MTLRenderPipelineState
        let format: MTLPixelFormat
    }
    struct DamageBlitPipeline {
        let pipeline: MTLRenderPipelineState
        let sampler: MTLSamplerState
        let format: MTLPixelFormat
    }
    struct DamageState {
        var retained: RetainedDamageTarget?
        var clearPipeline: DamageClearPipeline?
        var blitPipeline: DamageBlitPipeline?
        var armed: [SIMD4<UInt32>] = []
        var runs: SharedDamageRuns?
        var clear: SIMD4<Float> = .zero
        var copyDst: Bool = true
        var drawn: Result<KeptDraw, LoopDamageDecline>?
        var cycleCacheKey: (paint: UInt64, width: UInt32, height: UInt32, indices: [UInt32])?
        var cycleCacheValue: (rects: [SIMD4<UInt32>], runs: SharedDamageRuns)?
        var heldPaint: UInt64?
        var heldInstances: [RenderInstance] = []
        var looped: Bool = false
        /// What a compositor that opted in to partial frames said of this frame (`Slots`, `73a372dd6`).
        var slots: DamageSlots = .off

        mutating func clearRetained() {
            retained = nil
            armed.removeAll(keepingCapacity: true)
            runs = nil
            drawn = nil
            looped = false
            cycleCacheKey = nil
            cycleCacheValue = nil
        }
    }
    let damageLock = NSLock()
    var damage = DamageState()

    var hasCompiledShaders: Bool {
        _ = (pipelineSRGB, pipelineSpringsSRGB, backdropBlur)
        return true
    }

    init(device: MTLDevice, gpuLoss: GpuDeviceTracker? = nil) throws {
        self.device = device
        self.outlineText = MetalOutlineText(device: device)
        self.gpuLoss = gpuLoss ?? GpuDeviceTracker(device: device)
        let lib: MTLLibrary
        do {
            lib = try ShaderLibraryCache.load(
                named: "shader",
                source: RenderShaders.shaderMSL,
                requiredFunction: "vs_springs",
                on: device
            )
        } catch {
            throw MetalRenderer.RendererError.shaderCompileFailed("RenderShaders.shaderMSL: \(error)")
        }

        guard let vs = lib.makeFunction(name: "vs"),
              let vsSprings = lib.makeFunction(name: "vs_springs"),
              let fs = lib.makeFunction(name: "fs") else {
            throw MetalRenderer.RendererError.shaderCompileFailed("Missing vs/vs_springs/fs in RenderShaders.shaderMSL")
        }

        self.uberVert = vs
        self.uberVertSprings = vsSprings
        self.uberFrag = fs

        self.pipelineSRGB = try Self.makePipeline(device: device, vert: vs, frag: fs, format: .bgra8Unorm_srgb, additive: false)
        self.pipelineGamma = try Self.makePipeline(device: device, vert: vs, frag: fs, format: .bgra8Unorm, additive: false)
        self.pipelineSpringsSRGB = try Self.makePipeline(device: device, vert: vsSprings, frag: fs, format: .bgra8Unorm_srgb, additive: false)
        self.pipelineSpringsGamma = try Self.makePipeline(device: device, vert: vsSprings, frag: fs, format: .bgra8Unorm, additive: false)

        do {
            self.backdropBlur = try BackdropBlurPass(device: device)
        } catch {
            throw MetalRenderer.RendererError.shaderCompileFailed("Sub-pass compilation failed: \(error)")
        }
    }

    /// Compile-before-swap hot reload for built-in Rune Metal shaders (`shader`, `layer_blur`,
    /// `backdrop_blur`, `backdrop_composite`, `shader_windfoil`, `shader_windfoil_rgb`,
    /// `damage_clear`, `damage_blit`). Leaves active working pipelines untouched on compile failure.
    func reloadShader(named name: String, source: String) throws {
        ShaderSourceRegistry.shared.setOverride(named: name, source: source)
        ShaderLibraryCache.invalidate(device: device, named: name)

        switch name {
        case "shader":
            let lib = try device.makeLibrary(source: source, options: nil)
            guard let vs = lib.makeFunction(name: "vs"),
                  let vsSprings = lib.makeFunction(name: "vs_springs"),
                  let fs = lib.makeFunction(name: "fs") else {
                throw MetalRenderer.RendererError.shaderCompileFailed("Missing vs/vs_springs/fs in reloaded 'shader'")
            }
            let newSRGB = try Self.makePipeline(device: device, vert: vs, frag: fs, format: .bgra8Unorm_srgb, additive: false)
            let newGamma = try Self.makePipeline(device: device, vert: vs, frag: fs, format: .bgra8Unorm, additive: false)
            let newSpringsSRGB = try Self.makePipeline(device: device, vert: vsSprings, frag: fs, format: .bgra8Unorm_srgb, additive: false)
            let newSpringsGamma = try Self.makePipeline(device: device, vert: vsSprings, frag: fs, format: .bgra8Unorm, additive: false)

            // All base PSOs compiled cleanly -> swap atomically and clear lazy derivatives.
            uberVert = vs
            uberVertSprings = vsSprings
            uberFrag = fs
            pipelineSRGB = newSRGB
            pipelineGamma = newGamma
            pipelineSpringsSRGB = newSpringsSRGB
            pipelineSpringsGamma = newSpringsGamma
            pipelineFloat = nil
            pipelineAddSRGB = nil
            pipelineAddGamma = nil
            pipelineAddFloat = nil
            pipelineSpringsFloat = nil
            pipelineSpringsAddSRGB = nil
            pipelineSpringsAddGamma = nil
            pipelineSpringsAddFloat = nil
            extraPipelines.removeAll(keepingCapacity: true)
            breakers.shaderChanged()
            invalidateDamage()
            layersPool.giveBack(all: true)

        case "layer_blur":
            let newBlur = try LayerBlurPipeline(device: device)
            layerBlur = newBlur
            layersPool.giveBack(all: true)
            invalidateDamage()

        case "backdrop_blur":
            try backdropBlur.reload(device: device, blurSource: source)
            layersPool.giveBack(all: true)
            invalidateDamage()

        case "backdrop_composite":
            try backdropBlur.reload(device: device, compositeSource: source)
            layersPool.giveBack(all: true)
            invalidateDamage()

        case "shader_windfoil":
            try outlineText.reload(vertex: uberVert, dualSource: false, source: source)
            maskFill.forget()
            layersPool.giveBack(all: true)
            invalidateDamage()

        case "shader_windfoil_rgb":
            try outlineText.reload(vertex: uberVert, dualSource: true, source: source)
            maskFill.forget()
            layersPool.giveBack(all: true)
            invalidateDamage()

        case "damage_clear", "damage_blit":
            damageLock.lock()
            damage.clearPipeline = nil
            damage.blitPipeline = nil
            damageLock.unlock()
            invalidateDamage()

        default:
            // Any other named shader in ShaderLibraryCache is already invalidated above.
            invalidateDamage()
        }
    }

    static func makePipeline(
        device: MTLDevice,
        vert: MTLFunction,
        frag: MTLFunction,
        format: MTLPixelFormat,
        additive: Bool,
        dualSource: Bool = false,
        replacing: Bool = false
    ) throws -> MTLRenderPipelineState {
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = vert
        desc.fragmentFunction = frag
        let att = desc.colorAttachments[0]!
        att.pixelFormat = format
        att.isBlendingEnabled = !replacing
        att.rgbBlendOperation = .add
        att.alphaBlendOperation = .add
        att.sourceRGBBlendFactor = .one
        att.sourceAlphaBlendFactor = .one
        att.destinationRGBBlendFactor = additive ? .one : (dualSource ? .oneMinusSource1Color : .oneMinusSourceAlpha)
        att.destinationAlphaBlendFactor = additive ? .one : .oneMinusSourceAlpha
        return try device.makeRenderPipelineState(descriptor: desc)
    }

    private func dropFeature(_ feature: BreakerFeature) {
        switch feature {
        case .isolation:
            pipelineFloat = nil
            pipelineSpringsFloat = nil
        case .plusLighter:
            pipelineAddSRGB = nil
            pipelineAddGamma = nil
            pipelineAddFloat = nil
            pipelineSpringsAddSRGB = nil
            pipelineSpringsAddGamma = nil
            pipelineSpringsAddFloat = nil
        case .layerBlur:
            layerBlur = nil
        }
    }

    private static func failRealMetalBuildForTesting(device: MTLDevice, feature: BreakerFeature) throws -> Never {
        _ = try device.makeLibrary(source: "invalid_msl_for_\(feature.rawValue) { return ;", options: nil)
        throw MetalRenderer.RendererError.shaderCompileFailed("Forced build failure for \(feature.rawValue)")
    }

    private func ensureIsolationPipelines() throws -> Bool {
        let forceInvalid = breakers.shouldForceBuildFailureForTesting(.isolation)
        if !forceInvalid, pipelineFloat != nil, pipelineSpringsFloat != nil {
            return true
        }
        do {
            if forceInvalid {
                try Self.failRealMetalBuildForTesting(device: device, feature: .isolation)
            }
            let pf = try Self.makePipeline(device: device, vert: uberVert, frag: uberFrag, format: .rgba16Float, additive: false)
            let psf = try Self.makePipeline(device: device, vert: uberVertSprings, frag: uberFrag, format: .rgba16Float, additive: false)
            self.pipelineFloat = pf
            self.pipelineSpringsFloat = psf
            return true
        } catch {
            dropFeature(.isolation)
            throw error
        }
    }

    private func ensurePlusLighterPipelines() throws -> Bool {
        let forceInvalid = breakers.shouldForceBuildFailureForTesting(.plusLighter)
        if !forceInvalid,
           pipelineAddSRGB != nil, pipelineAddGamma != nil, pipelineAddFloat != nil,
           pipelineSpringsAddSRGB != nil, pipelineSpringsAddGamma != nil, pipelineSpringsAddFloat != nil {
            return true
        }
        do {
            if forceInvalid {
                try Self.failRealMetalBuildForTesting(device: device, feature: .plusLighter)
            }
            let p1 = try Self.makePipeline(device: device, vert: uberVert, frag: uberFrag, format: .bgra8Unorm_srgb, additive: true)
            let p2 = try Self.makePipeline(device: device, vert: uberVert, frag: uberFrag, format: .bgra8Unorm, additive: true)
            let p3 = try Self.makePipeline(device: device, vert: uberVert, frag: uberFrag, format: .rgba16Float, additive: true)
            let p4 = try Self.makePipeline(device: device, vert: uberVertSprings, frag: uberFrag, format: .bgra8Unorm_srgb, additive: true)
            let p5 = try Self.makePipeline(device: device, vert: uberVertSprings, frag: uberFrag, format: .bgra8Unorm, additive: true)
            let p6 = try Self.makePipeline(device: device, vert: uberVertSprings, frag: uberFrag, format: .rgba16Float, additive: true)
            self.pipelineAddSRGB = p1
            self.pipelineAddGamma = p2
            self.pipelineAddFloat = p3
            self.pipelineSpringsAddSRGB = p4
            self.pipelineSpringsAddGamma = p5
            self.pipelineSpringsAddFloat = p6
            return true
        } catch {
            dropFeature(.plusLighter)
            throw error
        }
    }

    private func ensureLayerBlurPipeline() throws -> LayerBlurPipeline {
        let forceInvalid = breakers.shouldForceBuildFailureForTesting(.layerBlur)
        if !forceInvalid, let existing = layerBlur {
            return existing
        }
        do {
            if forceInvalid {
                try Self.failRealMetalBuildForTesting(device: device, feature: .layerBlur)
            }
            let built = try LayerBlurPipeline(device: device, pixelFormat: .rgba16Float)
            self.layerBlur = built
            return built
        } catch {
            dropFeature(.layerBlur)
            throw error
        }
    }

    private func extraPipeline(format: MTLPixelFormat, additive: Bool, springs: Bool) -> MTLRenderPipelineState? {
        let key = ExtraPipelineKey(formatRawValue: format.rawValue, additive: additive, springs: springs)
        if let cached = extraPipelines[key] {
            return cached
        }
        let vert = springs ? uberVertSprings : uberVert
        if let built = try? Self.makePipeline(device: device, vert: vert, frag: uberFrag, format: format, additive: additive) {
            extraPipelines[key] = built
            return built
        }
        return nil
    }

    private func pipelineFor(format: MTLPixelFormat, additive: Bool, springs: Bool) -> MTLRenderPipelineState {
        switch (springs, additive, format) {
        case (false, false, .rgba16Float):
            if pipelineFloat == nil { _ = try? ensureIsolationPipelines() }
            return pipelineFloat ?? ((try? Self.makePipeline(device: device, vert: uberVert, frag: uberFrag, format: .rgba16Float, additive: false)) ?? pipelineSRGB)
        case (false, false, .bgra8Unorm): return pipelineGamma
        case (false, false, .bgra8Unorm_srgb): return pipelineSRGB
        case (false, false, _): return extraPipeline(format: format, additive: false, springs: false) ?? pipelineSRGB
        case (false, true, .rgba16Float): return pipelineAddFloat ?? pipelineFloat ?? pipelineSRGB
        case (false, true, .bgra8Unorm): return pipelineAddGamma ?? pipelineGamma
        case (false, true, .bgra8Unorm_srgb): return pipelineAddSRGB ?? pipelineSRGB
        case (false, true, _):
            return extraPipeline(format: format, additive: true, springs: false)
                ?? extraPipeline(format: format, additive: false, springs: false)
                ?? pipelineAddSRGB ?? pipelineSRGB
        case (true, false, .rgba16Float):
            return pipelineSpringsFloat ?? ((try? Self.makePipeline(device: device, vert: uberVertSprings, frag: uberFrag, format: .rgba16Float, additive: false)) ?? pipelineSpringsSRGB)
        case (true, false, .bgra8Unorm): return pipelineSpringsGamma
        case (true, false, .bgra8Unorm_srgb): return pipelineSpringsSRGB
        case (true, false, _): return extraPipeline(format: format, additive: false, springs: true) ?? pipelineSpringsSRGB
        case (true, true, .rgba16Float): return pipelineSpringsAddFloat ?? pipelineSpringsFloat ?? pipelineSpringsSRGB
        case (true, true, .bgra8Unorm): return pipelineSpringsAddGamma ?? pipelineSpringsGamma
        case (true, true, .bgra8Unorm_srgb): return pipelineSpringsAddSRGB ?? pipelineSpringsSRGB
        case (true, true, _):
            return extraPipeline(format: format, additive: true, springs: true)
                ?? extraPipeline(format: format, additive: false, springs: true)
                ?? pipelineSpringsAddSRGB ?? pipelineSpringsSRGB
        }
    }

    func outlineSupport(format: MTLPixelFormat, lcd: Bool) -> (outlines: Bool, lcd: Bool) {
        guard springBindings == nil,
              outlineText.pipeline(vertex: uberVert, format: format, additive: false, dualSource: false) != nil
        else { return (false, false) }
        return (true, lcd && outlineText.pipeline(vertex: uberVert, format: format, additive: false, dualSource: true) != nil)
    }

    private struct TargetScope {
        let texture: MTLTexture
        let format: MTLPixelFormat
        let origin: SIMD2<Float>
        let contentSize: SIMD2<Float>
        let clearColor: MTLClearColor
        var cleared: Bool
        let scopeInstance: RenderInstance?
        let blurSigma: Float
        let additive: Bool
        let isLayer: Bool
        let cacheNodeId: UInt64?
        let cacheSignature: UInt64?
        let scopeIndex: Int?

        var projection: SIMD4<Float> {
            isLayer ? SIMD4(origin.x, origin.y, Float(texture.width), Float(texture.height)) : .zero
        }
    }

    @discardableResult
    func ensureBackdrop(format: MTLPixelFormat, size: (Int, Int)) -> MTLTexture? {
        let w = min(max(size.0, 1), LayerPoolLimits.maxDimension)
        let h = min(max(size.1, 1), LayerPoolLimits.maxDimension)
        if let existing = backdrops.first(where: { $0.format == format && $0.texture.width == w && $0.texture.height == h }) {
            return existing.texture
        }
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: format,
            width: w,
            height: h,
            mipmapped: false
        )
        desc.usage = [.renderTarget, .shaderRead]
        desc.storageMode = .private
        guard let tex = device.makeTexture(descriptor: desc) else { return nil }
        tex.label = "rune.effect.backdrop"
        let entry = BackdropEntry(format: format, texture: tex)
        if let idx = backdrops.firstIndex(where: { $0.format == format }) {
            backdrops[idx] = entry
        } else {
            backdrops.append(entry)
        }
        return tex
    }

    private func prepareLayersForFrame(frame: RenderFrame, viewport: (Int, Int)) {
        let vw = max(1, viewport.0)
        let vh = max(1, viewport.1)
        let hasNonHiddenLayer = frame.instances.contains {
            Float(Int($0.params.y.rounded())) == KIND_LAYER && $0.fill.w > 0
        }
        let allowIsolation = hasNonHiddenLayer
            ? (breakers.checkingGpu(.isolation) { try ensureIsolationPipelines() } ?? false)
            : false
        layersPool.prepareLayers(
            device: device,
            instances: frame.instances,
            viewport: SIMD2<Float>(Float(vw), Float(vh)),
            isolate: allowIsolation,
            tracker: frame.residentTracker
        )
        layersPreparedState = (frame.instances, frame.residentTracker, vw, vh, layersPool.planRevision)
    }

    private func hasPlan(for frame: RenderFrame, viewport: (Int, Int)) -> Bool {
        guard let prepared = layersPreparedState, prepared.tracker === frame.residentTracker,
              prepared.width == viewport.0, prepared.height == viewport.1, prepared.revision == layersPool.planRevision,
              prepared.instances.count == frame.instances.count else { return false }
        return prepared.instances.withUnsafeBufferPointer { prior in
            frame.instances.withUnsafeBufferPointer { $0.baseAddress == prior.baseAddress }
        }
    }

    func selectCache(for frame: RenderFrame, viewport: (Int, Int)? = nil, command: MTLCommandBuffer? = nil) -> (any Error)? {
        do {
            try MetalTextureLimits.validate(frame, viewport: viewport, on: device)
        } catch { return error }
        let ordered = layersPool.canUseTextures(in: command)
        if !ordered, let first = frame.elidedLayers.first { return MetalRenderer.RendererError.missingCachedLayer(first.node) }
        // A prepared plan can retire a cache belonging to a clipped-out layer. Its visible
        // layers have already been validated and remain usable while the plan is current.
        if !frame.elidedLayers.isEmpty, !hasPlan(for: frame, viewport: viewport ?? (frame.width, frame.height)),
           let missing = layersPool.missingLayer(in: frame) { return MetalRenderer.RendererError.missingCachedLayer(missing) }
        layersPool.registerTracker(frame.residentTracker)
        uploader.selectRuntime(frame.residentTracker)
        if !ordered {
            layersPool.discardUnorderedSubmission()
            backdropBlur.giveBack()
            backdrops.removeAll()
        }
        return nil
    }

    private func glyphPages(for frame: RenderFrame) throws -> (textures: [MTLTexture], fill: MTLRenderPipelineState?) {
        let hasPlans = frame.maskFills != nil || !frame.glyphPageFills.isEmpty
        if hasPlans && !frame.usesGlyphAtlasMasks {
            // Only the direct outline shader runs while moving. The first mask-sampling
            // frame can still replay all placements from its own immutable plan.
            return ([try uploader.missingImageTexture(device: device)], nil)
        }
        let fill = hasPlans ? outlineText.pipeline(vertex: uberVert, format: .r8Unorm, additive: false,
                                                    dualSource: false, replacing: true) : nil
        return (try uploader.syncGlyphPages(device: device, frame: frame, deferred: fill != nil), fill)
    }

    func prepare(frame: RenderFrame, viewport: (Int, Int)) -> Result<Void, Error> {
        if let error = selectCache(for: frame, viewport: viewport) { return .failure(error) }
        let vw = max(1, viewport.0)
        let vh = max(1, viewport.1)
        lastViewportSize = (vw, vh)
        if !hasExplicitFormat {
            currentFormat = frame.srgbBlend ? .bgra8Unorm : .bgra8Unorm_srgb
        }
        let preparedGlyphs: [MTLTexture]
        do {
            preparedGlyphs = try glyphPages(for: frame).textures
        } catch { return .failure(error) }
        let preparedPages: [MTLTexture]
        do {
            preparedPages = try uploader.requiredImagePages(
                device: device, pages: frame.imagePages, fallback: frame.images, revision: frame.imageRevision,
                patch: frame.imagePatch, pageRevisions: frame.imagePageRevisions, pagePatches: frame.imagePagePatches
            )
        } catch {
            return .failure(error)
        }
        _ = uploader.ensureInstanceBuffer(device: device, instances: frame.instances)
        uploader.prepareBatches(instances: frame.instances, glyphPageCount: preparedGlyphs.count, imagePageCount: max(1, preparedPages.count))

        prepareLayersForFrame(frame: frame, viewport: (vw, vh))

        var needsBackdrop = false
        var hasLayers = false
        for inst in frame.instances {
            let kind = Float(Int(inst.params.y.rounded()))
            if kind == KIND_LAYER {
                hasLayers = true
            } else if (kind == KIND_EFFECT && inst.params.x != 0) || kind == KIND_BACKDROP_BLUR {
                needsBackdrop = true
            }
            if needsBackdrop && hasLayers { break }
        }
        if needsBackdrop {
            ensureBackdrop(format: currentFormat, size: (vw, vh))
            for fmt in extraFormats {
                ensureBackdrop(format: fmt, size: (vw, vh))
            }
            if hasLayers {
                ensureBackdrop(format: .rgba16Float, size: (vw, vh))
            }
        }
        return .success(())
    }

    func setFormat(_ format: MTLPixelFormat) {
        hasExplicitFormat = true
        if currentFormat == format { return }
        if !extraFormats.contains(currentFormat) {
            extraFormats.append(currentFormat)
        }
        extraFormats.removeAll { $0 == format }
        currentFormat = format
        if !backdrops.isEmpty && lastViewportSize.0 > 0 && lastViewportSize.1 > 0 {
            ensureBackdrop(format: format, size: lastViewportSize)
        }
    }

    func draw(
        frame: RenderFrame,
        into target: MTLTexture,
        commandBuffer: MTLCommandBuffer,
        surfaceRenderer: SurfaceRenderer?,
        hook: EffectHook?,
        backdropHook: EffectBackdropHook?,
        range: Range<Int>? = nil,
        defaultUI: Bool = false,
        rootScissor: MTLScissorRect? = nil,
        loadExisting: Bool = false
    ) -> Result<Void, Error> {
        let targetW = max(1, target.width)
        let targetH = max(1, target.height)
        if let error = selectCache(for: frame, viewport: (targetW, targetH), command: commandBuffer) { return .failure(error) }
        lastViewportSize = (targetW, targetH)
        let viewport = SIMD2<Float>(Float(targetW), Float(targetH))
        if !hasPlan(for: frame, viewport: (targetW, targetH)) {
            prepareLayersForFrame(frame: frame, viewport: (targetW, targetH))
        }
        if range == nil || range?.lowerBound == 0 { backdropUsed = false }
        layersPool.recordUse(of: commandBuffer)
        defer {
            layersPool.endFrame()
            if range == nil || (range?.upperBound ?? 0) >= frame.instances.count {
                layersPreparedState = nil
            }
        }

        let glyphPages: [MTLTexture]
        let imagePages: [MTLTexture]
        let curves: MTLTexture?
        let frameHasBitmapLCD = frame.hasBitmapLCDGlyphs
        let dummyCurves: MTLTexture?
        do {
            let plans = frame.glyphPageFills.isEmpty ? frame.maskFills.map { [$0] } ?? [] : frame.glyphPageFills
            let prepared = try self.glyphPages(for: frame)
            glyphPages = prepared.textures
            if let fillPipeline = prepared.fill, let first = plans.lazy.compactMap({ $0 }).first {
                // Resting masks keep the immutable curves used when their placements were
                // allocated, even if an application subsequently replaces the frame's direct outlines.
                let records = try outlineText.sync(first.curves, readBy: commandBuffer)
                let standIn = try uploader.missingImageTexture(device: device)
                for (page, plan) in plans.enumerated() {
                    if let plan {
                        try maskFill.encode(plan, page: page, into: glyphPages[page], curves: records,
                                            standIn: standIn, pipeline: fillPipeline, command: commandBuffer,
                                            baseChange: uploader.glyphPageChange(index: page),
                                            subpixelGeometry: frame.subpixelGeometry)
                    }
                }
                curves = try frame.outlines.map { direct in
                    if direct.storeID == first.curves.storeID && direct.generation == first.curves.generation &&
                        direct.usedTexels <= first.curves.usedTexels { return records }
                    return try outlineText.sync(direct, readBy: commandBuffer)
                }
            } else {
                curves = try frame.outlines.map { try outlineText.sync($0, readBy: commandBuffer) }
            }
            dummyCurves = (curves == nil && frameHasBitmapLCD) ? try outlineText.dummyOutlineTexture() : nil
            imagePages = try uploader.requiredImagePages(
                device: device, pages: frame.imagePages, fallback: frame.images, revision: frame.imageRevision,
                patch: frame.imagePatch, pageRevisions: frame.imagePageRevisions, pagePatches: frame.imagePagePatches
            )
        } catch {
            return .failure(error)
        }
        let glyphTex = glyphPages[0]
        uploader.atlasesRead(by: commandBuffer)
        let imageTex = imagePages.first ?? uploader.imageTexture
        let instances = frame.instances
        guard let instanceBuffer = uploader.ensureInstanceBuffer(device: device, instances: instances, readBy: commandBuffer) else {
            return .failure(MetalRenderer.RendererError.metalUnavailable)
        }
        uploader.prepareBatches(instances: instances, glyphPageCount: glyphPages.count, imagePageCount: max(1, imagePages.count))

        let missingPage: MTLTexture?
        do {
            missingPage = try uploader.usesMissingImagePage ? uploader.missingImageTexture(device: device) : nil
        } catch {
            return .failure(error)
        }

        if let r = range {
            let clamped = r.clamped(to: 0..<instances.count)
            if clamped.isEmpty && r.upperBound != instances.count {
                return .success(())
            }
        }
        let sliceRange = range?.clamped(to: 0..<instances.count) ?? (0..<instances.count)

        let springsActive: Bool
        if let bindings = springBindings, !bindings.nodes.isEmpty, bindings.ids.count >= instances.count {
            springsActive = true
        } else {
            springsActive = false
        }

        let byteSource = defaultUI && frame.srgbBlend &&
            (target.pixelFormat == .bgra8Unorm || target.pixelFormat == .rgba8Unorm)
        let globals = RenderGlobals(
            viewport: viewport,
            pad: springsActive ? splitSpringTime(springTimeSeconds) : .zero,
            flags: SIMD4<Float>(frame.srgbBlend ? 1 : 0, byteSource ? 1 : 0, frame.fadeStops.x, frame.fadeStops.y)
        )
        if let sr = surfaceRenderer {
            sr.srgbBlend = frame.srgbBlend
            if !frame.surfaces.isEmpty {
                let result = sr.prepare(draws: frame.surfaces, viewport: (UInt32(targetW), UInt32(targetH)))
                if case .failure(let error) = result { return .failure(error) }
            }
        }

        let clear = MTLClearColor(
            red: Double(frame.clearColor.x),
            green: Double(frame.clearColor.y),
            blue: Double(frame.clearColor.z),
            alpha: Double(frame.clearColor.w)
        )
        var stack: [TargetScope] = [
            TargetScope(
                texture: target,
                format: target.pixelFormat,
                origin: .zero,
                contentSize: SIMD2<Float>(Float(targetW), Float(targetH)),
                clearColor: clear,
                cleared: loadExisting || sliceRange.lowerBound > 0,
                scopeInstance: nil,
                blurSigma: 0,
                additive: false,
                isLayer: false,
                cacheNodeId: nil,
                cacheSignature: nil,
                scopeIndex: nil
            )
        ]

        var batchStart = sliceRange.lowerBound
        var backdropBlurCount = 0
        var effectCounter: UInt32 = 0
        var surfaceCursor = 0
        while surfaceCursor < frame.surfaces.count && Int(frame.surfaces[surfaceCursor].beforeInstance) < sliceRange.lowerBound {
            surfaceCursor += 1
        }
        enum LayerScopeKind {
            case isolated
            case inline(pushedScissor: Bool)
        }
        var layerScopeStack: [LayerScopeKind] = []
        var scissorStack: [MTLScissorRect?] = [rootScissor]
        var outlineError: Error?

        // Each scope takes the next range in painter order. Start at the first run that
        // overlaps a partial draw, then advance once per binding change across all scopes.
        let imageRuns = uploader.imageBatches
        var runCursor = 0
        if sliceRange.lowerBound > 0 {
            var upper = imageRuns.count
            while runCursor < upper {
                let mid = runCursor + (upper - runCursor) / 2
                if imageRuns[mid].0.upperBound <= sliceRange.lowerBound { runCursor = mid + 1 } else { upper = mid }
            }
        }
        func encodeBatch(start: Int, end: Int, scope: inout TargetScope) {
            let count = end - start
            guard count > 0 else {
                if !scope.cleared {
                    let rpd = MTLRenderPassDescriptor()
                    rpd.colorAttachments[0].texture = scope.texture
                    rpd.colorAttachments[0].loadAction = .clear
                    rpd.colorAttachments[0].clearColor = scope.clearColor
                    rpd.colorAttachments[0].storeAction = .store
                    let enc = commandBuffer.makeRenderCommandEncoder(descriptor: rpd)
                    enc?.endEncoding()
                    scope.cleared = true
                }
                return
            }
            let rpd = MTLRenderPassDescriptor()
            rpd.colorAttachments[0].texture = scope.texture
            rpd.colorAttachments[0].loadAction = scope.cleared ? .load : .clear
            rpd.colorAttachments[0].clearColor = scope.clearColor
            rpd.colorAttachments[0].storeAction = .store
            scope.cleared = true

            guard let enc = commandBuffer.makeRenderCommandEncoder(descriptor: rpd) else { return }
            if let sc = scissorStack.last ?? nil {
                enc.setScissorRect(sc)
            }
            if let activeCurves = curves ?? dummyCurves {
                let lcd = frame.requestsLCD
                    && !scope.isLayer && !scope.additive && frame.clearColor.w >= 1.0
                let dual = lcd ? outlineText.pipeline(vertex: uberVert, format: scope.format, additive: false, dualSource: true) : nil
                if !springsActive,
                   let pipe = dual ?? outlineText.pipeline(vertex: uberVert, format: scope.format,
                                                           additive: scope.additive, dualSource: false) {
                    enc.setRenderPipelineState(pipe)
                    enc.setFragmentTexture(activeCurves, index: 2)
                    var geom = frame.subpixelGeometry
                    enc.setFragmentBytes(&geom, length: MemoryLayout<RenderSubpixelGeometry>.stride, index: 2)
                    outlineText.recordDraw(dualSource: dual != nil)
                } else if curves != nil {
                    enc.endEncoding()
                    outlineError = MetalRenderer.RendererError.shaderCompileFailed("Windfoil is unavailable for this render target")
                    return
                } else {
                    enc.setRenderPipelineState(pipelineFor(format: scope.format, additive: scope.additive, springs: springsActive))
                }
            } else {
                enc.setRenderPipelineState(pipelineFor(format: scope.format, additive: scope.additive, springs: springsActive))
            }

            var g = globals
            g.projection = scope.projection
            enc.setVertexBytes(&g, length: MemoryLayout<RenderGlobals>.stride, index: 1)
            enc.setFragmentBytes(&g, length: MemoryLayout<RenderGlobals>.stride, index: 1)
            enc.setFragmentTexture(glyphTex, index: 0)
            if !imageRuns.isEmpty && (imagePages.count > 1 || glyphPages.count > 1 || missingPage != nil) {
                while runCursor < imageRuns.count && imageRuns[runCursor].0.upperBound <= start { runCursor += 1 }
                var next = runCursor
                while next < imageRuns.count && imageRuns[next].0.lowerBound < end {
                    let (batchRange, bind) = imageRuns[next]
                    let lo = max(start, batchRange.lowerBound)
                    let hi = min(end, batchRange.upperBound)
                    next += 1
                    let boundTex: MTLTexture?
                    switch bind {
                    case .image(let p):
                        enc.setFragmentTexture(glyphTex, index: 0)
                        boundTex = p < imagePages.count ? imagePages[p] : missingPage
                    case .glyph(let p):
                        let index = p + 1 // RenderBatchBind indexes Rust's overflow pages, excluding page zero.
                        enc.setFragmentTexture(glyphPages.indices.contains(index) ? glyphPages[index] : glyphTex, index: 0)
                        boundTex = imageTex
                    }
                    if let bt = boundTex { enc.setFragmentTexture(bt, index: 1) }
                    enc.setVertexBuffer(instanceBuffer, offset: lo * MemoryLayout<RenderInstance>.stride, index: 0)
                    if springsActive, let bindings = springBindings {
                        enc.setVertexBuffer(bindings.nodesBuffer, offset: 0, index: 2)
                        enc.setVertexBuffer(bindings.idsBuffer, offset: lo * MemoryLayout<UInt32>.stride, index: 3)
                    }
                    enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: hi - lo)
                }
            } else {
                let instanceOffset = start * MemoryLayout<RenderInstance>.stride
                enc.setVertexBuffer(instanceBuffer, offset: instanceOffset, index: 0)
                if springsActive, let bindings = springBindings {
                    enc.setVertexBuffer(bindings.nodesBuffer, offset: 0, index: 2)
                    enc.setVertexBuffer(bindings.idsBuffer, offset: start * MemoryLayout<UInt32>.stride, index: 3)
                }
                if let it = imageTex { enc.setFragmentTexture(it, index: 1) }

                enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: count)
            }
            enc.endEncoding()
        }

        func flushPendingUpTo(_ idx: Int) {
            if idx > batchStart {
                encodeBatch(start: batchStart, end: idx, scope: &stack[stack.count - 1])
            } else if !stack[stack.count - 1].cleared {
                encodeBatch(start: idx, end: idx, scope: &stack[stack.count - 1])
            }
        }

        func flushSurfacesBefore(_ instanceIndex: Int) {
            let safeIndex = min(instanceIndex, sliceRange.upperBound)
            while surfaceCursor < frame.surfaces.count && Int(frame.surfaces[surfaceCursor].beforeInstance) <= instanceIndex {
                flushPendingUpTo(safeIndex)
                batchStart = safeIndex
                let top = stack[stack.count - 1]
                let rpd = MTLRenderPassDescriptor()
                rpd.colorAttachments[0].texture = top.texture
                rpd.colorAttachments[0].loadAction = top.cleared ? .load : .clear
                rpd.colorAttachments[0].clearColor = top.clearColor
                rpd.colorAttachments[0].storeAction = .store
                stack[stack.count - 1].cleared = true
                if let sr = surfaceRenderer, let enc = commandBuffer.makeRenderCommandEncoder(descriptor: rpd) {
                    if let sc = scissorStack.last ?? nil {
                        enc.setScissorRect(sc)
                    }
                    sr.draw(
                        encoder: enc,
                        index: surfaceCursor,
                        pixelFormat: top.format,
                        blend: top.additive ? .plusLighter : .sourceOver,
                        targetViewport: SIMD4<Float>(
                            Float(top.texture.width),
                            Float(top.texture.height),
                            top.origin.x,
                            top.origin.y
                        )
                    )
                    enc.endEncoding()
                }
                surfaceCursor += 1
            }
        }

        func compositeLayer(
            source: MTLTexture,
            destRect: SIMD4<Float>,
            contentSize: SIMD2<Float>,
            scopeInst: RenderInstance,
            clampSource: Bool,
            radiiOverride: SIMD4<Float>? = nil,
            clearIndex: Int
        ) {
            if !stack[stack.count - 1].cleared {
                encodeBatch(start: clearIndex, end: clearIndex, scope: &stack[stack.count - 1])
            }
            let parent = stack[stack.count - 1]
            let sizeMismatch = abs(contentSize.x - destRect.z) > 0.5 || abs(contentSize.y - destRect.w) > 0.5
            let uvRect = sizeMismatch ? SIMD4<Float>(0, 0, contentSize.x, contentSize.y) : .zero
            var compositeInst = RenderInstance(
                rect: destRect,
                radii: radiiOverride ?? scopeInst.radii,
                fill: SIMD4<Float>(1, 1, 1, scopeInst.fill.w),
                border: scopeInst.border,
                params: SIMD4<Float>(clampSource ? 1.0 : 0.0, Float(KIND_LAYER), 0, 0),
                uv: uvRect,
                clip: scopeInst.clip,
                fade: scopeInst.fade
            )
            let rpd = MTLRenderPassDescriptor()
            rpd.colorAttachments[0].texture = parent.texture
            rpd.colorAttachments[0].loadAction = .load
            rpd.colorAttachments[0].storeAction = .store
            if let enc = commandBuffer.makeRenderCommandEncoder(descriptor: rpd) {
                if let sc = scissorStack.last ?? nil {
                    enc.setScissorRect(sc)
                }
                let compPipe = pipelineFor(format: parent.format, additive: parent.additive, springs: false)
                enc.setRenderPipelineState(compPipe)
                var g = globals
                g.projection = parent.projection
                enc.setVertexBytes(&compositeInst, length: MemoryLayout<RenderInstance>.stride, index: 0)
                enc.setVertexBytes(&g, length: MemoryLayout<RenderGlobals>.stride, index: 1)
                enc.setFragmentBytes(&g, length: MemoryLayout<RenderGlobals>.stride, index: 1)
                enc.setFragmentTexture(glyphTex, index: 0)
                enc.setFragmentTexture(source, index: 1)
                enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
                enc.endEncoding()
            }
        }

        func findMatchingLayerEnd(from beginIndex: Int) -> Int {
            var depth = 1
            var matchEnd = beginIndex + 1
            while matchEnd < instances.count {
                let k = Float(Int(instances[matchEnd].params.y.rounded()))
                if k == KIND_LAYER {
                    depth += 1
                } else if k == KIND_LAYER_END {
                    depth -= 1
                    if depth == 0 { break }
                }
                matchEnd += 1
            }
            return matchEnd
        }

        var i = sliceRange.lowerBound
        while i < sliceRange.upperBound {
            flushSurfacesBefore(i)

            let inst = instances[i]
            let kind = Float(Int(inst.params.y.rounded()))

            if kind == KIND_LAYER {
                flushPendingUpTo(i)
                batchStart = i + 1

                let scopeIdx = layersPool.scopeIndex(forBeginInstance: i)
                let disp: LayerDisposition? = scopeIdx.flatMap {
                    $0 < layersPool.planner.dispositions.count ? layersPool.planner.dispositions[$0] : nil
                }

                switch disp {
                case .none, .some(.skip):
                    let matchEnd = findMatchingLayerEnd(from: i)
                    while surfaceCursor < frame.surfaces.count && Int(frame.surfaces[surfaceCursor].beforeInstance) <= matchEnd {
                        surfaceCursor += 1
                    }
                    batchStart = min(instances.count, matchEnd + 1)
                    i = matchEnd + 1
                    continue

                case .some(.inline):
                    if inst.clip != NO_CLIP {
                        let top = stack[stack.count - 1]
                        let tw = top.texture.width
                        let th = top.texture.height
                        var x0 = min(max(Int(floorf(inst.clip.x) - top.origin.x), 0), tw)
                        var y0 = min(max(Int(floorf(inst.clip.y) - top.origin.y), 0), th)
                        var x1 = min(max(Int(ceilf(inst.clip.z) - top.origin.x), 0), tw)
                        var y1 = min(max(Int(ceilf(inst.clip.w) - top.origin.y), 0), th)
                        if let outer = scissorStack.last ?? nil {
                            x0 = max(x0, outer.x)
                            y0 = max(y0, outer.y)
                            x1 = min(x1, outer.x + outer.width)
                            y1 = min(y1, outer.y + outer.height)
                        }
                        if x1 <= x0 || y1 <= y0 {
                            let matchEnd = findMatchingLayerEnd(from: i)
                            while surfaceCursor < frame.surfaces.count && Int(frame.surfaces[surfaceCursor].beforeInstance) <= matchEnd {
                                surfaceCursor += 1
                            }
                            batchStart = min(instances.count, matchEnd + 1)
                            i = matchEnd + 1
                            continue
                        }
                        scissorStack.append(MTLScissorRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0))
                        layerScopeStack.append(.inline(pushedScissor: true))
                    } else {
                        layerScopeStack.append(.inline(pushedScissor: false))
                    }
                    i += 1
                    continue

                case .some(.cached(let rect, let cache)):
                    let additive = inst.params.x >= 0.5
                    let cachedHit: (texture: MTLTexture, contentSize: SIMD2<Float>)?
                    if let sIdx = scopeIdx, let entry = layersPool.targetEntry(at: sIdx) {
                        cachedHit = (entry.slot.texture, entry.contentSize)
                    } else {
                        let cacheNid = unpackFloat4ToU64(inst.radii)
                        let cacheSig = unpackFloat4ToU64(inst.uv)
                        cachedHit = layersPool.claimRetained(key: cacheNid, signature: cacheSig)
                    }
                    if let hit = cachedHit {
                        let matchEnd = findMatchingLayerEnd(from: i)
                        compositeLayer(
                            source: hit.texture,
                            destRect: rect,
                            contentSize: hit.contentSize,
                            scopeInst: inst,
                            clampSource: additive,
                            radiiOverride: .zero,
                            clearIndex: i
                        )
                        while surfaceCursor < frame.surfaces.count && Int(frame.surfaces[surfaceCursor].beforeInstance) <= matchEnd {
                            surfaceCursor += 1
                        }
                        batchStart = min(instances.count, matchEnd + 1)
                        i = matchEnd + 1
                        continue
                    }
                    // Defensive fallback if target vanished mid-frame
                    fallthrough

                case .some(.render(let rect, let cache)):
                    let sigma = min(max(inst.params.z, 0.0), LayerBlurConstants.maxSigma)
                    let targetRect = rect
                    let additive = inst.params.x >= 0.5
                    let scopeAdditive = additive && (breakers.checkingGpu(.plusLighter) {
                        try ensurePlusLighterPipelines()
                    } ?? false)
                    let committedTex = scopeIdx.flatMap { layersPool.targetEntry(at: $0)?.slot.texture }
                    if let layerTex = committedTex {
                        stack.append(
                            TargetScope(
                                texture: layerTex,
                                format: .rgba16Float,
                                origin: SIMD2<Float>(targetRect.x, targetRect.y),
                                contentSize: SIMD2<Float>(targetRect.z, targetRect.w),
                                clearColor: MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0),
                                cleared: false,
                                scopeInstance: inst,
                                blurSigma: sigma,
                                additive: scopeAdditive,
                                isLayer: true,
                                cacheNodeId: cache?.0,
                                cacheSignature: cache?.1,
                                scopeIndex: scopeIdx
                            )
                        )
                        scissorStack.append(nil)
                        layerScopeStack.append(.isolated)
                    } else {
                        layerScopeStack.append(.inline(pushedScissor: false))
                    }
                    i += 1
                    continue
                }
            }

            if kind == KIND_LAYER_END {
                flushPendingUpTo(i)
                batchStart = i + 1
                guard let scopeKind = layerScopeStack.popLast() else {
                    i += 1
                    continue
                }
                switch scopeKind {
                case .inline(let pushedScissor):
                    if pushedScissor {
                        _ = scissorStack.popLast()
                    }
                    i += 1
                    continue
                case .isolated:
                    _ = scissorStack.popLast()
                    guard stack.count > 1 else {
                        i += 1
                        continue
                    }
                    let finished = stack.removeLast()
                    guard let scopeInst = finished.scopeInstance else {
                        i += 1
                        continue
                    }

                    layersPool.recordExtraPass(1)
                    var compositedSource = finished.texture
                    // `El.shader` (params.w == 2) runs ahead of the layer blur (`layers/encode.rs`).
                    if scopeInst.params.w >= 1.5, finished.cacheNodeId == nil,
                       let shaded = layersPool.encodeElementShader(
                           frame: frame, scopeIndex: finished.scopeIndex, source: finished.texture,
                           layerOrigin: finished.origin, contentSize: finished.contentSize,
                           device: device, commandBuffer: commandBuffer
                       ) {
                        compositedSource = shaded
                    }
                    if finished.blurSigma > 0.05,
                       let blurPipeline = breakers.checkingGpu(.layerBlur, { try ensureLayerBlurPipeline() }) {
                        if let blurred = blurPipeline.encode(
                            device: device,
                            commandBuffer: commandBuffer,
                            pool: layersPool,
                            source: compositedSource,
                            sigma: finished.blurSigma,
                            additive: finished.additive
                        ) {
                            if blurred !== compositedSource, compositedSource !== finished.texture {
                                layersPool.recycleTarget(compositedSource)
                            }
                            compositedSource = blurred
                        }
                    }

                    if let nid = finished.cacheNodeId, let sig = finished.cacheSignature, let sIdx = finished.scopeIndex {
                        if compositedSource !== finished.texture {
                            layersPool.detachInUse(compositedSource)
                            layersPool.updateTargetTexture(at: sIdx, texture: compositedSource)
                            layersPool.recycleTarget(finished.texture)
                        }
                        layersPool.finishCachedLayer(at: sIdx, node: nid, signature: sig)
                    }

                    let destRect = SIMD4<Float>(
                        finished.origin.x,
                        finished.origin.y,
                        finished.contentSize.x,
                        finished.contentSize.y
                    )
                    compositeLayer(
                        source: compositedSource,
                        destRect: destRect,
                        contentSize: finished.contentSize,
                        scopeInst: scopeInst,
                        clampSource: scopeInst.params.x >= 0.5,
                        radiiOverride: (finished.cacheNodeId != nil || (scopeInst.params.w >= 0.5 && scopeInst.params.w < 1.5)) ? .zero : scopeInst.radii,
                        clearIndex: i
                    )
                    if finished.cacheNodeId == nil, compositedSource !== finished.texture {
                        layersPool.recycleTarget(compositedSource)
                    }
                    i += 1
                    continue
                }
            }

            if kind == KIND_EFFECT {
                flushPendingUpTo(i)
                batchStart = i + 1

                let cur = stack[stack.count - 1]
                let edge: (Float, Float, Int) -> Int = { v, o, maxV in
                    min(max(Int(v - o), 0), maxV)
                }
                let bleed = max(Float(0), inst.params.z)
                let sx0 = max(floorf(inst.clip.x), floorf(inst.rect.x - bleed))
                let sy0 = max(floorf(inst.clip.y), floorf(inst.rect.y - bleed))
                let sx1 = min(ceilf(inst.clip.z), ceilf(inst.rect.x + inst.rect.z + bleed))
                let sy1 = min(ceilf(inst.clip.w), ceilf(inst.rect.y + inst.rect.w + bleed))
                var x0 = edge(sx0, cur.origin.x, cur.texture.width)
                var y0 = edge(sy0, cur.origin.y, cur.texture.height)
                var x1 = edge(sx1, cur.origin.x, cur.texture.width)
                var y1 = edge(sy1, cur.origin.y, cur.texture.height)
                // Inside an inline scope, intersect the slot's scissor with the scope's scissor (`#2972`).
                if let outer = scissorStack.last ?? nil {
                    x0 = max(x0, outer.x)
                    y0 = max(y0, outer.y)
                    x1 = min(x1, outer.x + outer.width)
                    y1 = min(y1, outer.y + outer.height)
                }
                if x1 <= x0 || y1 <= y0 {
                    i += 1
                    continue
                }

                let mark = i < frame.marks.count ? frame.marks[i] : effectMark(inst)
                let wantsBackdrop = inst.params.x >= 0.5 && (hook != nil || backdropHook != nil)
                let canCopyBackdrop = cur.isLayer
                    || (cur.texture.storageMode != .memoryless && cur.texture.usage.contains(.shaderRead))

                var backdropSnap: MTLTexture?
                if wantsBackdrop && canCopyBackdrop {
                    let vw = max(1, Int(globals.viewport.x))
                    let vh = max(1, Int(globals.viewport.y))
                    backdropUsed = true
                    if let snap = ensureBackdrop(format: cur.format, size: (vw, vh)) {
                        if cur.isLayer {
                            let clearPass = MTLRenderPassDescriptor()
                            clearPass.colorAttachments[0].texture = snap
                            clearPass.colorAttachments[0].loadAction = .clear
                            clearPass.colorAttachments[0].storeAction = .store
                            clearPass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
                            if let clearEnc = commandBuffer.makeRenderCommandEncoder(descriptor: clearPass) {
                                clearEnc.endEncoding()
                            }
                        }
                        let srcX = max(0, Int(-cur.origin.x))
                        let srcY = max(0, Int(-cur.origin.y))
                        let dstX = max(0, Int(cur.origin.x))
                        let dstY = max(0, Int(cur.origin.y))
                        let copyW = min(cur.texture.width - srcX, vw - dstX)
                        let copyH = min(cur.texture.height - srcY, vh - dstY)
                        if copyW > 0 && copyH > 0, let blit = commandBuffer.makeBlitCommandEncoder() {
                            blit.copy(
                                from: cur.texture,
                                sourceSlice: 0,
                                sourceLevel: 0,
                                sourceOrigin: MTLOrigin(x: srcX, y: srcY, z: 0),
                                sourceSize: MTLSize(width: copyW, height: copyH, depth: 1),
                                to: snap,
                                destinationSlice: 0,
                                destinationLevel: 0,
                                destinationOrigin: MTLOrigin(x: dstX, y: dstY, z: 0)
                            )
                            blit.endEncoding()
                        }
                        backdropSnap = snap
                    }
                }

                var layerOpacity: Float = 1.0
                var layerTurn: Float = 0.0
                if cur.isLayer {
                    for scope in stack where scope.isLayer {
                        if let si = scope.scopeInstance {
                            layerOpacity *= si.fill.w
                            if si.border.y != 0 {
                                layerTurn = si.border.y
                            }
                        }
                    }
                }
                var site = EffectSite(
                    index: effectCounter,
                    instance: inst,
                    mark: mark,
                    data: inst.uv,
                    scale: inst.params.w,
                    pixelFormat: cur.format,
                    origin: cur.origin,
                    pixelSize: (cur.texture.width, cur.texture.height),
                    inLayer: cur.isLayer,
                    opacity: layerOpacity * inst.fill.w,
                    turn: layerTurn,
                    srgbBlend: frame.srgbBlend,
                    backdrop: backdropSnap,
                    fadeStops: frame.fadeStops
                )
                site.scissor = SIMD4(UInt32(x0), UInt32(y0), UInt32(x1 - x0), UInt32(y1 - y0))

                if let bh = backdropHook, wantsBackdrop {
                    bh(.backdrop(commandBuffer), site)
                }

                if hook != nil || backdropHook != nil {
                    let rpd = MTLRenderPassDescriptor()
                    rpd.colorAttachments[0].texture = cur.texture
                    rpd.colorAttachments[0].loadAction = .load
                    rpd.colorAttachments[0].storeAction = .store
                    if let enc = commandBuffer.makeRenderCommandEncoder(descriptor: rpd) {
                        enc.setScissorRect(MTLScissorRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0))
                        hook?(enc, site)
                        backdropHook?(.draw(enc), site)
                        enc.endEncoding()
                    }
                }
                effectCounter &+= 1
                i += 1
                continue
            }

            if kind == KIND_BACKDROP_BLUR {
                flushPendingUpTo(i)
                batchStart = i + 1
                backdropBlurCount += 1
                let cur = stack[stack.count - 1]
                var layerGlobals = globals
                layerGlobals.projection = cur.projection
                backdropUsed = true
                backdropBlur.encode(
                    device: device,
                    commandBuffer: commandBuffer,
                    source: cur.texture,
                    target: cur.texture,
                    targetFormat: cur.format,
                    instanceIndex: i,
                    instance: inst,
                    instanceBuffer: instanceBuffer,
                    viewport: SIMD2<Float>(Float(cur.texture.width), Float(cur.texture.height)),
                    originOffset: cur.origin
                ) { encoder in
                    encoder.setVertexBytes(&layerGlobals, length: MemoryLayout<RenderGlobals>.stride, index: 1)
                    encoder.setFragmentBytes(&layerGlobals, length: MemoryLayout<RenderGlobals>.stride, index: 1)
                }
                i += 1
                continue
            }
            i += 1
        }

        // Flush remaining batch & trailing surfaces on the root target
        flushPendingUpTo(sliceRange.upperBound)
        flushSurfacesBefore(sliceRange.upperBound)
        if let outlineError { return .failure(outlineError) }
        if !frame.surfaces.isEmpty {
            surfaceRenderer?.trackSubmission(commandBuffer: commandBuffer)
        }
        return .success(())
    }

    func renderOffscreen(
        _ frame: RenderFrame,
        commandQueue: MTLCommandQueue,
        encode: (MTLTexture, MTLCommandBuffer) throws -> Void
    ) throws -> Frame {
        if let error = selectCache(for: frame) { throw error }
        let w = max(1, frame.width)
        let h = max(1, frame.height)
        let pixelFormat: MTLPixelFormat = frame.srgbBlend ? .bgra8Unorm : .bgra8Unorm_srgb
        let texDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: pixelFormat,
            width: w,
            height: h,
            mipmapped: false
        )
        texDesc.usage = [.renderTarget, .shaderRead]
        texDesc.storageMode = .shared
        guard let targetTex = device.makeTexture(descriptor: texDesc) else {
            throw MetalRenderer.RendererError.textureAllocationFailed(resource: "Render target", width: w, height: h)
        }
        guard let cmdBuf = commandQueue.makeCommandBuffer() else {
            throw MetalRenderer.RendererError.metalUnavailable
        }

        try encode(targetTex, cmdBuf)
        gpuLoss.attach(to: cmdBuf)
        cmdBuf.commit()
        cmdBuf.waitUntilCompleted()
        if let error = cmdBuf.error { throw error }

        var bgra = Array<UInt8>(repeating: 0, count: w * h * 4)
        targetTex.getBytes(&bgra, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        var rgba = Array<UInt8>(repeating: 0, count: w * h * 4)
        for i in stride(from: 0, to: bgra.count, by: 4) {
            let b = bgra[i]
            let g = bgra[i + 1]
            let r = bgra[i + 2]
            let a = bgra[i + 3]
            if a > 0 && a < 255 {
                let af = Float(a) / 255.0
                if frame.srgbBlend {
                    rgba[i] = UInt8(min(255.0, (Float(r) / af).rounded()))
                    rgba[i + 1] = UInt8(min(255.0, (Float(g) / af).rounded()))
                    rgba[i + 2] = UInt8(min(255.0, (Float(b) / af).rounded()))
                } else {
                    let lr = min(1.0, RefShader.srgbToLinear(Float(r) / 255.0) / af)
                    let lg = min(1.0, RefShader.srgbToLinear(Float(g) / 255.0) / af)
                    let lb = min(1.0, RefShader.srgbToLinear(Float(b) / 255.0) / af)
                    rgba[i] = UInt8((RefShader.linearToSRGB(lr) * 255.0).rounded())
                    rgba[i + 1] = UInt8((RefShader.linearToSRGB(lg) * 255.0).rounded())
                    rgba[i + 2] = UInt8((RefShader.linearToSRGB(lb) * 255.0).rounded())
                }
                rgba[i + 3] = a
            } else {
                rgba[i] = r
                rgba[i + 1] = g
                rgba[i + 2] = b
                rgba[i + 3] = a
            }
        }
        return Frame(width: w, height: h, rgba: rgba)
    }
}

extension MetalRenderer {
    /// Builds a frame using the cached layer textures available on this renderer.
    public func frame<State>(_ runtime: Runtime<State>, at time: Double) -> RenderFrame {
        renderEngine.layersPool.registerTracker(runtime.residentCacheTracker)
        let atlas = runtime.textSystem.glyphAtlas
        let previousDeferred = atlas.defersOutlineMasks
        atlas.defersOutlineMasks = true
        defer { atlas.defersOutlineMasks = previousDeferred }
        let previous = runtime.textSystem.outlineRendererSupport
        let format = renderEngine.hasExplicitFormat ? renderEngine.currentFormat :
            (runtime.srgbBlend ? MTLPixelFormat.bgra8Unorm : .bgra8Unorm_srgb)
        runtime.textSystem.outlineRendererSupport = { [renderEngine] lcd in
            renderEngine.outlineSupport(format: format, lcd: lcd)
        }
        defer { runtime.textSystem.outlineRendererSupport = previous }
        return runtime.renderFrame(at: time)
    }

    /// Renders an upstream-parity `RenderFrame` into a `CAMetalDrawable` and presents it.
    @discardableResult
    public func draw(
        frame: RenderFrame,
        to drawable: CAMetalDrawable,
        hook: EffectHook? = nil,
        backdropHook: EffectBackdropHook? = nil,
        synchronized: Bool = false
    ) -> Result<Void, Error> {
        let viewport = (drawable.texture.width, drawable.texture.height)
        if let error = renderEngine.selectCache(for: frame, viewport: viewport) { return .failure(error) }
        guard let cmdBuf = commandQueue.makeCommandBuffer() else { return .failure(RendererError.metalUnavailable) }
        let encoded = encodeUI(frame: frame, into: drawable.texture, commandBuffer: cmdBuf, hook: hook, backdropHook: backdropHook)
        if case .failure = encoded { return encoded }
        renderEngine.gpuLoss.attach(to: cmdBuf)
        if synchronized {
            cmdBuf.commit()
            cmdBuf.waitUntilScheduled()
            drawable.present()
        } else {
            cmdBuf.present(drawable)
            cmdBuf.commit()
        }
        GpuEvents.presented()
        return .success(())
    }

    /// Draws the default UI into its known root target, including a compositor's drawUI callback.
    @discardableResult
    internal func encodeUI(
        frame: RenderFrame,
        into target: MTLTexture,
        commandBuffer: MTLCommandBuffer,
        hook: EffectHook? = nil,
        backdropHook: EffectBackdropHook? = nil
    ) -> Result<Void, Error> {
        if hook == nil && backdropHook == nil && renderEngine.isDamageArmed {
            if drawArmed(frame: frame, into: target, commandBuffer: commandBuffer) {
                return .success(())
            }
        } else if let hook, backdropHook == nil, renderEngine.isDamageArmed, renderEngine.armedForCompositor {
            // An opted-in compositor's `drawUI(withEffects:)` redraws only the armed rectangles (`73a372dd6`).
            if drawArmed(frame: frame, into: target, commandBuffer: commandBuffer, hook: hook, clear: frame.clearColor) {
                return .success(())
            }
        }
        return renderEngine.draw(
            frame: frame, into: target, commandBuffer: commandBuffer,
            surfaceRenderer: acquireSurfaceRenderer(pixelFormat: target.pixelFormat),
            hook: hook, backdropHook: backdropHook, defaultUI: true
        )
    }

    /// Encodes a `RenderFrame` into `target` without committing (matches `render::Renderer::draw_range`).
    @discardableResult
    public func drawRange(
        frame: RenderFrame,
        into target: MTLTexture,
        commandBuffer: MTLCommandBuffer,
        range: Range<Int>? = nil
    ) -> Result<Void, Error> {
        let sr = acquireSurfaceRenderer(pixelFormat: target.pixelFormat)
        return renderEngine.draw(
            frame: frame,
            into: target,
            commandBuffer: commandBuffer,
            surfaceRenderer: sr,
            hook: nil,
            backdropHook: nil,
            range: range
        )
    }

    /// Encodes a `RenderFrame` with an `EffectHook` callback (`render::Renderer::draw_range_with`).
    @discardableResult
    public func drawRangeWith(
        frame: RenderFrame,
        into target: MTLTexture,
        commandBuffer: MTLCommandBuffer,
        range: Range<Int>? = nil,
        hook: EffectHook?
    ) -> Result<Void, Error> {
        let sr = acquireSurfaceRenderer(pixelFormat: target.pixelFormat)
        return renderEngine.draw(
            frame: frame,
            into: target,
            commandBuffer: commandBuffer,
            surfaceRenderer: sr,
            hook: hook,
            backdropHook: nil,
            range: range
        )
    }

    /// Encodes a `RenderFrame` with a two-phase `EffectBackdropHook` (`render::Renderer::draw_with_backdrop`).
    @discardableResult
    public func drawWithBackdrop(
        frame: RenderFrame,
        into target: MTLTexture,
        commandBuffer: MTLCommandBuffer,
        hook: EffectBackdropHook?
    ) -> Result<Void, Error> {
        let sr = acquireSurfaceRenderer(pixelFormat: target.pixelFormat)
        return renderEngine.draw(
            frame: frame,
            into: target,
            commandBuffer: commandBuffer,
            surfaceRenderer: sr,
            hook: nil,
            backdropHook: hook
        )
    }

    /// Headless offscreen `RenderFrame` render + straight-RGBA readback.
    public func renderOffscreen(
        _ frame: RenderFrame,
        hook: EffectHook? = nil,
        backdropHook: EffectBackdropHook? = nil
    ) throws -> Frame {
        try renderEngine.renderOffscreen(frame, commandQueue: commandQueue) { target, commands in
            try encodeUI(frame: frame, into: target, commandBuffer: commands, hook: hook, backdropHook: backdropHook).get()
        }
    }

    // MARK: - GPU Springs, Cache Budget & `#819` Give-Back

    public func withSprings(nodes: [GPUSpringNode], ids: [UInt32], timeSeconds: Double = 0) {
        if let existing = renderEngine.springBindings {
            existing.update(device: device, nodes: nodes, ids: ids)
        } else {
            renderEngine.springBindings = GPUSpringBindings(device: device, nodes: nodes, ids: ids)
        }
        renderEngine.springTimeSeconds = timeSeconds
    }

    public func setSpringTime(_ timeSeconds: Double) {
        renderEngine.springTimeSeconds = timeSeconds
    }

    public func updateSpringNode(index: Int, node: GPUSpringNode) {
        renderEngine.springBindings?.updateNode(index: index, node: node)
    }

    public func clearSprings() {
        renderEngine.springBindings = nil
    }

    public func springsAnimating(at timeSeconds: Double) -> Bool {
        renderEngine.springBindings?.hasActiveMotion(at: timeSeconds) ?? false
    }

    public var backdropTextures: [MTLTexture] {
        renderEngine.backdrops.map(\.texture)
    }

    @discardableResult
    public func prepare(frame: RenderFrame, viewport: (Int, Int)) -> Result<Void, Error> {
        renderEngine.prepare(frame: frame, viewport: viewport)
    }

    public func setFormat(_ format: MTLPixelFormat) {
        renderEngine.setFormat(format)
    }

    func giveBackForWindowRest(all: Bool) {
        renderEngine.layersPool.giveBackForWindowRest(all: all)
        renderEngine.layersPreparedState = nil
        if all || !renderEngine.backdropUsed {
            renderEngine.backdropBlur.giveBack()
            renderEngine.backdrops.removeAll()
        }
        if all {
            renderEngine.releaseDamageRetained()
            if let completion = commandQueue.makeCommandBuffer() {
                completion.commit()
                completion.waitUntilCompleted()
            }
            renderEngine.uploader.trimUploads()
            renderEngine.maskFill.forget()
            renderEngine.outlineText.giveBack()
        }
    }

    /// `#819` GPU memory give-back on window rest / occlusion.
    public func giveBack(all: Bool = false, residentCaches: Bool = false) {
        renderEngine.layersPool.giveBack(all: all, residentCaches: residentCaches)
        renderEngine.layersPreparedState = nil
        renderEngine.backdropBlur.giveBack()
        renderEngine.backdrops.removeAll()
        renderEngine.extraFormats.removeAll()
        if all {
            renderEngine.releaseDamageRetained()
            renderEngine.uploader.trimUploads()
            renderEngine.maskFill.forget()
            renderEngine.outlineText.giveBack()
        }
    }

    public func trimUploads() {
        renderEngine.uploader.trimUploads()
    }

    public func layerStats() -> LayerStats {
        renderEngine.layersPool.stats()
    }

    public func setLayerCacheBudget(_ bytes: Int) {
        renderEngine.layersPool.setCacheBudget(bytes)
    }

    public var pipelineBreakers: PipelineBreakers {
        renderEngine.breakers
    }

    public var gpuTracker: GpuDeviceTracker {
        renderEngine.gpuLoss
    }

    public var layersPool: LayersPool {
        renderEngine.layersPool
    }

    public var uploader: AtlasUploader {
        renderEngine.uploader
    }

    /// Adopts the prewarmed `WarmedGpuHandle` when its Metal device matches `preferredDevice`
    /// (or when `preferredDevice == nil`); otherwise drops the prewarmed handle (so any
    /// `prewarmGpuWith` handle reports `isLost`) and creates a fresh `MetalRenderer`.
    public static func adoptPrewarmedOrCreate(for preferredDevice: MTLDevice? = nil) throws -> MetalRenderer {
        if let warmed = WarmGpuCoordinator.shared.slot.take() {
            if preferredDevice == nil || warmed.device.registryID == preferredDevice?.registryID {
                return try MetalRenderer(warmed: warmed)
            }
            // Mismatched display GPU: drop `warmed` so prewarmed handles observe `isLost == true`.
        }
        return try MetalRenderer(device: preferredDevice)
    }

    // MARK: - Retained-Frame Partial Damage & Transparent Scissor Clear (`render/damaged.rs`, `#3040`, `#3081`, `#29ffe62bb`)

    /// Records the instances held for `paint` so subsequent `armLoop` / `armCycle` calls can
    /// bound previous-frame instance positions alongside new ones.
    public func recordHeldInstances(paint: UInt64, instances: [RenderInstance]) {
        renderEngine.recordHeldInstances(paint: paint, instances: instances)
    }

    /// Whether partial damage rectangles are currently armed for the next `drawArmed`.
    public var isDamageArmed: Bool {
        renderEngine.isDamageArmed
    }

    /// Current shared damage runs reference (if armed by `armLoop` / `armCycle`), exposed for tests.
    internal var armedDamageRuns: SharedDamageRuns? {
        renderEngine.armedDamageRuns
    }

    /// Inspection snapshot of internal damage state (for unit tests verifying `invalidateDamage` / `clearRetained`).
    internal var hasRetainedDamageState: Bool {
        renderEngine.hasRetainedDamageState
    }

    /// Arms `rects` (`[x, y, width, height]`) for partial redraw into the retained frame (`Renderer::arm_damage`).
    public func armDamage(
        rects: [SIMD4<UInt32>],
        clear: SIMD4<Float>,
        size: (UInt32, UInt32),
        format: MTLPixelFormat,
        copyDst: Bool = true
    ) {
        renderEngine.armDamage(rects: rects, clear: clear, size: size, format: format, copyDst: copyDst)
    }

    /// Arms a loop-only partial redraw for `patched` instance indices (`Renderer::arm_loop`, `#3040`, `#3081`).
    public func armLoop(
        paint: UInt64,
        instances: [RenderInstance],
        patched: [UInt32],
        clear: SIMD4<Float>,
        size: (UInt32, UInt32),
        format: MTLPixelFormat,
        copyDst: Bool = true
    ) -> Result<[SIMD4<Int32>], LoopDamageDecline> {
        renderEngine.armLoop(
            paint: paint,
            instances: instances,
            patched: patched,
            clear: clear,
            size: size,
            format: format,
            copyDst: copyDst
        )
    }

    /// Arms a cycle-only partial redraw caching and sharing `SharedDamageRuns` across identical paints (`29ffe62bb`).
    public func armCycle(
        paint: UInt64,
        instances: [RenderInstance],
        indices: [UInt32],
        clear: SIMD4<Float>,
        size: (UInt32, UInt32),
        format: MTLPixelFormat,
        copyDst: Bool = true
    ) -> Result<[SIMD4<Int32>], LoopDamageDecline> {
        renderEngine.armCycle(
            paint: paint,
            instances: instances,
            indices: indices,
            clear: clear,
            size: size,
            format: format,
            copyDst: copyDst
        )
    }

    /// Draws the armed damage rectangles into the retained texture and copies or fullscreen-blits
    /// the full kept image into `target` (`Renderer::draw_armed`, `#3040`, `#3081`).
    @discardableResult
    public func drawArmed(
        frame: RenderFrame,
        into target: MTLTexture,
        commandBuffer: MTLCommandBuffer
    ) -> Bool {
        renderEngine.drawArmed(
            frame: frame,
            into: target,
            commandBuffer: commandBuffer,
            surfaceRenderer: acquireSurfaceRenderer(pixelFormat: target.pixelFormat)
        )
    }

    /// Returns how the preceding frame updated the retained damage target and clears armed state (`Renderer::damage_drawn`).
    @discardableResult
    public func damageDrawn() -> Result<KeptDraw, LoopDamageDecline> {
        renderEngine.damageDrawn()
    }

    // MARK: Partial frames for an opted-in compositor (`Compositor::partial_frames`, `73a372dd6`)

    /// Marks whether the frame about to be armed is a compositor's that opted in to partial frames
    /// (`Compositor.partialFrames`); hosts set it every frame before arming (`Renderer::arm_for_compositor`).
    public func armForCompositor(_ on: Bool) {
        renderEngine.armForCompositor(on)
    }

    /// Every effect slot of this frame paints what it painted in the last
    /// (`Frame::effects_unchanged`): `drawArmed(frame:into:commandBuffer:hook:clear:)` then
    /// redraws only the regions that changed, calling the hook only for slots that reach one.
    /// Without `armForCompositor(true)` it does nothing.
    public func effectsUnchanged() {
        renderEngine.effectsUnchanged()
    }

    /// Whether the armed frame is an opted-in compositor's.
    public var armedForCompositor: Bool {
        renderEngine.armedForCompositor
    }

    /// `drawArmed` for a compositor's `drawUI(withEffects:)` (`Renderer::draw_armed_with`): the
    /// opted-in compositor's effect slots that paint what they painted in the last frame are
    /// drawn by `hook` where they reach an armed rectangle (inside `EffectSite.scissor`) and left
    /// as kept elsewhere. A frame whose slots changed, asks for a backdrop, or is drawn on another
    /// `clear` than the armed one declines and must draw whole.
    @discardableResult
    public func drawArmed(
        frame: RenderFrame,
        into target: MTLTexture,
        commandBuffer: MTLCommandBuffer,
        hook: @escaping EffectHook,
        clear: SIMD4<Float>
    ) -> Bool {
        renderEngine.drawArmed(
            frame: frame,
            into: target,
            commandBuffer: commandBuffer,
            surfaceRenderer: acquireSurfaceRenderer(pixelFormat: target.pixelFormat),
            hook: hook,
            clear: clear
        )
    }

    /// Drops retained damage textures and cached pipelines (`Renderer::invalidate_damage`).
    public func invalidateDamage() {
        renderEngine.invalidateDamage()
    }

    /// Releases the retained damage texture while resting/occluded (`Renderer::release_damage_retained`).
    public func releaseDamageRetained() {
        renderEngine.releaseDamageRetained()
    }
}

internal extension RenderFrameEngine {
    /// Whether the frame about to be armed is an opted-in compositor's, set every frame before
    /// arming (`Renderer::arm_for_compositor`, `73a372dd6`).
    func armForCompositor(_ on: Bool) {
        damageLock.lock()
        damage.slots = on ? .armed : .off
        damageLock.unlock()
    }

    /// This frame's effect slots paint what they painted in the last (`Frame::effects_unchanged`);
    /// nothing unless it's an opted-in compositor's frame (`Renderer::effects_unchanged`).
    func effectsUnchanged() {
        damageLock.lock()
        if damage.slots == .armed { damage.slots = .unchanged }
        damageLock.unlock()
    }

    /// Whether the armed frame is an opted-in compositor's (`Renderer::armed_for_compositor`).
    var armedForCompositor: Bool {
        damageLock.lock()
        defer { damageLock.unlock() }
        return damage.slots != .off
    }

    var damageSlots: DamageSlots {
        damageLock.lock()
        defer { damageLock.unlock() }
        return damage.slots
    }

    /// Whether `frame` can redraw only part of its target as far as effect slots go
    /// (`Renderer::redraws_in_place`): a frame with effect slots draws whole, unless `slots` (an
    /// opted-in compositor said they paint what they painted last frame) and none of them asks
    /// for a backdrop, which needs the whole target up to it.
    static func redrawsInPlace(_ frame: RenderFrame, slots: Bool) -> Result<Void, LoopDamageDecline> {
        var hasEffect = false
        var backdrop = false
        for inst in frame.instances {
            let kind = inst.params.y
            if kind == KIND_EFFECT {
                hasEffect = true
                if inst.params.x != 0 { backdrop = true }
            } else if kind == KIND_BACKDROP_BLUR {
                backdrop = true
            }
        }
        if hasEffect && !(slots && !backdrop) { return .failure(LoopDamageDecline("effect")) }
        return .success(())
    }

    func recordHeldInstances(paint: UInt64, instances: [RenderInstance]) {
        damageLock.lock()
        damage.heldPaint = paint
        damage.heldInstances = instances
        damageLock.unlock()
    }

    var isDamageArmed: Bool {
        damageLock.lock()
        defer { damageLock.unlock() }
        return !damage.armed.isEmpty
    }

    var armedDamageRuns: SharedDamageRuns? {
        damageLock.lock()
        defer { damageLock.unlock() }
        return damage.runs
    }

    var hasRetainedDamageState: Bool {
        damageLock.lock()
        defer { damageLock.unlock() }
        return damage.retained != nil || damage.blitPipeline != nil || damage.clearPipeline != nil
            || !damage.armed.isEmpty || damage.runs != nil || damage.drawn != nil
    }

    func invalidateDamage() {
        let oldRetained: RetainedDamageTarget?
        let oldClear: DamageClearPipeline?
        let oldBlit: DamageBlitPipeline?
        let oldRuns: SharedDamageRuns?
        damageLock.lock()
        oldRetained = damage.retained
        oldClear = damage.clearPipeline
        oldBlit = damage.blitPipeline
        oldRuns = damage.runs
        damage.clearRetained()
        damage.clearPipeline = nil
        damage.blitPipeline = nil
        damageLock.unlock()
        _ = (oldRetained, oldClear, oldBlit, oldRuns)
    }

    func releaseDamageRetained() {
        let oldRetained: RetainedDamageTarget?
        let oldRuns: SharedDamageRuns?
        damageLock.lock()
        oldRetained = damage.retained
        oldRuns = damage.runs
        damage.clearRetained()
        damageLock.unlock()
        _ = (oldRetained, oldRuns)
    }

    private func makeDamageClearPipeline(format: MTLPixelFormat) -> DamageClearPipeline? {
        guard let lib = try? ShaderLibraryCache.load(
            named: "damage_clear",
            source: RenderShaders.damageClearMSL,
            requiredFunction: "damage_clear_vs",
            on: device
        ),
        let vs = lib.makeFunction(name: "damage_clear_vs"),
        let fs = lib.makeFunction(name: "damage_clear_fs") else {
            return nil
        }
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = vs
        desc.fragmentFunction = fs
        desc.colorAttachments[0].pixelFormat = format
        desc.colorAttachments[0].isBlendingEnabled = false
        guard let pso = try? device.makeRenderPipelineState(descriptor: desc) else { return nil }
        return DamageClearPipeline(pipeline: pso, format: format)
    }

    private func makeDamageBlitPipeline(format: MTLPixelFormat) -> DamageBlitPipeline? {
        guard let lib = try? ShaderLibraryCache.load(
            named: "damage_blit",
            source: RenderShaders.damageBlitMSL,
            requiredFunction: "damage_blit_vs",
            on: device
        ),
        let vs = lib.makeFunction(name: "damage_blit_vs"),
        let fs = lib.makeFunction(name: "damage_blit_fs") else {
            return nil
        }
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = vs
        desc.fragmentFunction = fs
        desc.colorAttachments[0].pixelFormat = format
        desc.colorAttachments[0].isBlendingEnabled = false
        let sampDesc = MTLSamplerDescriptor()
        sampDesc.minFilter = .nearest
        sampDesc.magFilter = .nearest
        sampDesc.sAddressMode = .clampToEdge
        sampDesc.tAddressMode = .clampToEdge
        guard let pso = try? device.makeRenderPipelineState(descriptor: desc),
              let samp = device.makeSamplerState(descriptor: sampDesc) else {
            return nil
        }
        return DamageBlitPipeline(pipeline: pso, sampler: samp, format: format)
    }

    func armDamage(
        rects: [SIMD4<UInt32>],
        clear: SIMD4<Float>,
        size: (UInt32, UInt32),
        format: MTLPixelFormat,
        copyDst: Bool
    ) {
        if !supportsDamageClear(clear) {
            damageLock.lock()
            damage.armed.removeAll(keepingCapacity: true)
            damage.runs = nil
            damage.drawn = .failure(LoopDamageDecline("clear"))
            damageLock.unlock()
            return
        }
        if size.0 == 0 || size.1 == 0 {
            damageLock.lock()
            damage.armed.removeAll(keepingCapacity: true)
            damage.runs = nil
            damage.drawn = .failure(LoopDamageDecline("size"))
            damageLock.unlock()
            return
        }

        // Check outside-lock resource needs so pipeline/texture allocation never holds `damageLock`.
        damageLock.lock()
        let needClear = damage.clearPipeline?.format != format
        let needBlit = !copyDst && damage.blitPipeline?.format != format
        let needRetained = damage.retained.map {
            $0.texture.width != Int(size.0) || $0.texture.height != Int(size.1) || $0.format != format
        } ?? true
        damageLock.unlock()

        let builtClear = needClear ? makeDamageClearPipeline(format: format) : nil
        let builtBlit = needBlit ? makeDamageBlitPipeline(format: format) : nil
        var builtRetained: RetainedDamageTarget?
        if needRetained {
            let desc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: format,
                width: Int(size.0),
                height: Int(size.1),
                mipmapped: false
            )
            desc.usage = [.renderTarget, .shaderRead]
            desc.storageMode = .private
            if let tex = device.makeTexture(descriptor: desc) {
                tex.label = "rune.damage.retained"
                builtRetained = RetainedDamageTarget(texture: tex, format: format, current: false)
            }
        }

        let droppedRetained: RetainedDamageTarget?
        damageLock.lock()
        if let builtClear { damage.clearPipeline = builtClear }
        if let builtBlit { damage.blitPipeline = builtBlit }
        if needRetained {
            droppedRetained = damage.retained
            damage.retained = builtRetained
        } else {
            droppedRetained = nil
        }

        guard damage.clearPipeline?.format == format,
              (copyDst || damage.blitPipeline?.format == format),
              damage.retained != nil else {
            damage.armed.removeAll(keepingCapacity: true)
            damage.runs = nil
            damage.drawn = .failure(LoopDamageDecline("alloc"))
            damageLock.unlock()
            _ = droppedRetained
            return
        }

        var clamped: [SIMD4<UInt32>] = []
        clamped.reserveCapacity(min(rects.count, FrameDamage.maxRects))
        for r in rects.prefix(FrameDamage.maxRects) {
            let x = min(r.x, size.0)
            let y = min(r.y, size.1)
            let w = min(r.z, size.0 &- x)
            let h = min(r.w, size.1 &- y)
            if w > 0 && h > 0 {
                clamped.append(SIMD4<UInt32>(x, y, w, h))
            }
        }
        damage.armed = clamped
        damage.runs = nil
        damage.clear = clear
        damage.copyDst = copyDst
        damage.drawn = nil
        damage.looped = false
        damageLock.unlock()
        _ = droppedRetained
    }

    private static func buildCulledRuns(
        instances: [RenderInstance],
        rects: [SIMD4<UInt32>],
        size: (UInt32, UInt32)
    ) -> SharedDamageRuns {
        var perRect: [[Range<Int>]] = Array(repeating: [], count: rects.count)
        var layersReached = false
        var depth = 0
        for (idx, inst) in instances.enumerated() {
            let k = inst.params.y
            if k == KIND_LAYER {
                depth += 1
                layersReached = true
                continue
            }
            if k == KIND_LAYER_END {
                depth = max(0, depth - 1)
                layersReached = true
                continue
            }
            if depth > 0 || k == KIND_BACKDROP_BLUR || k == KIND_EFFECT {
                layersReached = true
                continue
            }
            guard let b = FrameDamage.instanceBounds(inst, size: size) else { continue }
            for (rIdx, rect) in rects.enumerated() {
                let rx1 = rect.x &+ rect.z
                let ry1 = rect.y &+ rect.w
                if b.x < rx1 && b.z > rect.x && b.y < ry1 && b.w > rect.y {
                    if let last = perRect[rIdx].last, last.upperBound == idx {
                        perRect[rIdx][perRect[rIdx].count - 1] = last.lowerBound..<(idx + 1)
                    } else {
                        perRect[rIdx].append(idx..<(idx + 1))
                    }
                }
            }
        }
        return SharedDamageRuns(runs: perRect, layersReached: layersReached)
    }

    func armLoop(
        paint: UInt64,
        instances: [RenderInstance],
        patched: [UInt32],
        clear: SIMD4<Float>,
        size: (UInt32, UInt32),
        format: MTLPixelFormat,
        copyDst: Bool
    ) -> Result<[SIMD4<Int32>], LoopDamageDecline> {
        guard supportsDamageClear(clear) else { return .failure(LoopDamageDecline("clear")) }
        guard size.0 > 0 && size.1 > 0 else { return .failure(LoopDamageDecline("size")) }
        guard !patched.isEmpty else { return .failure(LoopDamageDecline("empty")) }

        damageLock.lock()
        let held = (damage.heldPaint == paint && damage.heldInstances.count == instances.count)
            ? damage.heldInstances
            : nil
        damageLock.unlock()

        var rawRects: [SIMD4<UInt32>] = []
        rawRects.reserveCapacity(patched.count * 2)
        for rawIdx in patched {
            let idx = Int(rawIdx)
            guard idx < instances.count else { return .failure(LoopDamageDecline("index")) }
            if let old = held, let ob = FrameDamage.instanceBounds(old[idx], size: size) {
                rawRects.append(ob)
            }
            if let nb = FrameDamage.instanceBounds(instances[idx], size: size) {
                rawRects.append(nb)
            }
        }
        let gathered = FrameDamage.gatherRects(rawRects)
        guard !gathered.isEmpty else { return .failure(LoopDamageDecline("empty")) }
        let covered = gathered.reduce(UInt64(0)) { $0 + UInt64(FrameDamage.rectArea($1)) }
        if Float(covered) > FrameDamage.mostShare * Float(UInt64(size.0) * UInt64(size.1)) {
            return .failure(LoopDamageDecline("most"))
        }

        let drawRects = gathered.map { SIMD4<UInt32>($0.x, $0.y, $0.z &- $0.x, $0.w &- $0.y) }
        let presentRects = gathered.map { SIMD4<Int32>(Int32($0.x), Int32($0.y), Int32($0.z), Int32($0.w)) }
        let runs = Self.buildCulledRuns(instances: instances, rects: drawRects, size: size)

        armDamage(rects: drawRects, clear: clear, size: size, format: format, copyDst: copyDst)
        damageLock.lock()
        let armedOk = !damage.armed.isEmpty
        if armedOk {
            damage.runs = runs
            damage.looped = true
            damage.heldPaint = paint
            damage.heldInstances = instances
        }
        damageLock.unlock()
        guard armedOk else { return .failure(LoopDamageDecline("alloc")) }
        return .success(presentRects)
    }

    func armCycle(
        paint: UInt64,
        instances: [RenderInstance],
        indices: [UInt32],
        clear: SIMD4<Float>,
        size: (UInt32, UInt32),
        format: MTLPixelFormat,
        copyDst: Bool
    ) -> Result<[SIMD4<Int32>], LoopDamageDecline> {
        guard supportsDamageClear(clear) else { return .failure(LoopDamageDecline("clear")) }
        guard size.0 > 0 && size.1 > 0 else { return .failure(LoopDamageDecline("size")) }
        guard !indices.isEmpty else { return .failure(LoopDamageDecline("empty")) }

        let drawRects: [SIMD4<UInt32>]
        let runs: SharedDamageRuns

        damageLock.lock()
        let cached: (rects: [SIMD4<UInt32>], runs: SharedDamageRuns)?
        if let key = damage.cycleCacheKey,
           key.paint == paint && key.width == size.0 && key.height == size.1 && key.indices == indices {
            cached = damage.cycleCacheValue
        } else {
            cached = nil
        }
        damageLock.unlock()

        if let cached {
            drawRects = cached.rects
            runs = cached.runs
        } else {
            var rawRects: [SIMD4<UInt32>] = []
            rawRects.reserveCapacity(indices.count)
            for rawIdx in indices {
                let idx = Int(rawIdx)
                guard idx < instances.count else { return .failure(LoopDamageDecline("index")) }
                if let b = FrameDamage.instanceBounds(instances[idx], size: size) {
                    rawRects.append(b)
                }
            }
            let gathered = FrameDamage.gatherRects(rawRects)
            guard !gathered.isEmpty else { return .failure(LoopDamageDecline("empty")) }
            let covered = gathered.reduce(UInt64(0)) { $0 + UInt64(FrameDamage.rectArea($1)) }
            if Float(covered) > FrameDamage.mostShare * Float(UInt64(size.0) * UInt64(size.1)) {
                return .failure(LoopDamageDecline("most"))
            }
            drawRects = gathered.map { SIMD4<UInt32>($0.x, $0.y, $0.z &- $0.x, $0.w &- $0.y) }
            runs = Self.buildCulledRuns(instances: instances, rects: drawRects, size: size)
            damageLock.lock()
            damage.cycleCacheKey = (paint, size.0, size.1, indices)
            damage.cycleCacheValue = (drawRects, runs)
            damageLock.unlock()
        }

        let presentRects = drawRects.map { SIMD4<Int32>(Int32($0.x), Int32($0.y), Int32($0.x &+ $0.z), Int32($0.y &+ $0.w)) }
        armDamage(rects: drawRects, clear: clear, size: size, format: format, copyDst: copyDst)
        damageLock.lock()
        let armedOk = !damage.armed.isEmpty
        if armedOk {
            damage.runs = runs
            damage.heldPaint = paint
            damage.heldInstances = instances
        }
        damageLock.unlock()
        guard armedOk else { return .failure(LoopDamageDecline("alloc")) }
        return .success(presentRects)
    }

    func drawArmed(
        frame: RenderFrame,
        into dst: MTLTexture,
        commandBuffer: MTLCommandBuffer,
        surfaceRenderer: SurfaceRenderer?,
        hook: EffectHook? = nil,
        clear asked: SIMD4<Float>? = nil
    ) -> Bool {
        damageLock.lock()
        let rects = damage.armed
        let slotsState = damage.slots
        damage.armed.removeAll(keepingCapacity: true)
        damage.looped = false
        guard !rects.isEmpty else {
            damageLock.unlock()
            return false
        }
        let clear = damage.clear
        guard supportsDamageClear(clear) else {
            damage.runs = nil
            damage.drawn = .failure(LoopDamageDecline("clear"))
            damageLock.unlock()
            return false
        }
        // A clear other than the armed one: the kept frame was drawn on another ground (`draw_armed_with`).
        if let asked, asked != clear {
            damage.runs = nil
            damage.drawn = .failure(LoopDamageDecline("clear"))
            damageLock.unlock()
            return false
        }
        if case .failure(let why) = Self.redrawsInPlace(frame, slots: hook != nil && slotsState == .unchanged) {
            damage.runs = nil
            damage.drawn = .failure(why)
            damageLock.unlock()
            return false
        }
        let runs = damage.runs
        damage.runs = nil
        let copyDst = damage.copyDst
        guard let kept = damage.retained,
              kept.texture.width == dst.width,
              kept.texture.height == dst.height,
              kept.format == dst.pixelFormat,
              let clearPso = damage.clearPipeline, clearPso.format == dst.pixelFormat else {
            damage.drawn = .failure(LoopDamageDecline("size"))
            damageLock.unlock()
            return false
        }
        let blitPso = copyDst ? nil : damage.blitPipeline
        if !copyDst && blitPso?.format != dst.pixelFormat {
            damage.drawn = .failure(LoopDamageDecline("blit"))
            damageLock.unlock()
            return false
        }
        let wasCurrent = kept.current
        damageLock.unlock()

        let outcome: Result<KeptDraw, LoopDamageDecline>
        if !wasCurrent {
            switch draw(
                frame: frame,
                into: kept.texture,
                commandBuffer: commandBuffer,
                surfaceRenderer: surfaceRenderer,
                hook: hook,
                backdropHook: nil,
                range: nil,
                defaultUI: true,
                rootScissor: nil,
                loadExisting: false
            ) {
            case .success:
                outcome = .success(.whole)
            case .failure(let err):
                outcome = .failure(LoopDamageDecline("\(err)"))
            }
        } else {
            var drawFailure: Error?
            for (rectIdx, rect) in rects.enumerated() {
                let scissor = MTLScissorRect(
                    x: Int(rect.x),
                    y: Int(rect.y),
                    width: Int(rect.z),
                    height: Int(rect.w)
                )
                // Non-blending scissored clear (`CLEAR_WGSL` / opaque clear).
                let clearPass = MTLRenderPassDescriptor()
                clearPass.colorAttachments[0].texture = kept.texture
                clearPass.colorAttachments[0].loadAction = .load
                clearPass.colorAttachments[0].storeAction = .store
                if let enc = commandBuffer.makeRenderCommandEncoder(descriptor: clearPass) {
                    enc.setScissorRect(scissor)
                    enc.setRenderPipelineState(clearPso.pipeline)
                    var color = clear
                    enc.setFragmentBytes(&color, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
                    enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                    enc.endEncoding()
                }

                if let runs, !runs.layersReached, rectIdx < runs.runs.count {
                    for run in runs.runs[rectIdx] {
                        if case .failure(let err) = draw(
                            frame: frame,
                            into: kept.texture,
                            commandBuffer: commandBuffer,
                            surfaceRenderer: surfaceRenderer,
                            hook: hook,
                            backdropHook: nil,
                            range: run,
                            defaultUI: true,
                            rootScissor: scissor,
                            loadExisting: true
                        ) {
                            drawFailure = err
                            break
                        }
                    }
                } else {
                    if case .failure(let err) = draw(
                        frame: frame,
                        into: kept.texture,
                        commandBuffer: commandBuffer,
                        surfaceRenderer: surfaceRenderer,
                        hook: hook,
                        backdropHook: nil,
                        range: nil,
                        defaultUI: true,
                        rootScissor: scissor,
                        loadExisting: true
                    ) {
                        drawFailure = err
                    }
                }
                if drawFailure != nil { break }
            }
            if let drawFailure {
                outcome = .failure(LoopDamageDecline("\(drawFailure)"))
            } else {
                outcome = .success(.partial)
            }
        }

        if case .success = outcome {
            if copyDst {
                if let blit = commandBuffer.makeBlitCommandEncoder() {
                    blit.copy(
                        from: kept.texture,
                        sourceSlice: 0,
                        sourceLevel: 0,
                        sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                        sourceSize: MTLSize(width: dst.width, height: dst.height, depth: 1),
                        to: dst,
                        destinationSlice: 0,
                        destinationLevel: 0,
                        destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0)
                    )
                    blit.endEncoding()
                }
            } else if let blitPso {
                let pass = MTLRenderPassDescriptor()
                pass.colorAttachments[0].texture = dst
                pass.colorAttachments[0].loadAction = .dontCare
                pass.colorAttachments[0].storeAction = .store
                if let enc = commandBuffer.makeRenderCommandEncoder(descriptor: pass) {
                    enc.setRenderPipelineState(blitPso.pipeline)
                    enc.setFragmentTexture(kept.texture, index: 0)
                    enc.setFragmentSamplerState(blitPso.sampler, index: 0)
                    enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                    enc.endEncoding()
                }
            }
        }

        damageLock.lock()
        if case .success = outcome {
            damage.retained?.current = true
            damage.heldInstances = frame.instances
        } else {
            damage.retained?.current = false
        }
        damage.drawn = outcome
        damageLock.unlock()

        if case .success = outcome {
            return true
        }
        return false
    }

    func damageDrawn() -> Result<KeptDraw, LoopDamageDecline> {
        damageLock.lock()
        damage.armed.removeAll(keepingCapacity: true)
        damage.runs = nil
        damage.looped = false
        damage.slots = .off
        let result = damage.drawn ?? .failure(LoopDamageDecline("not armed"))
        damage.drawn = nil
        if case .failure = result {
            damage.retained?.current = false
        }
        damageLock.unlock()
        return result
    }
}
#endif
