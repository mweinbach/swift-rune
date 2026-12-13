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
    /// A producer can publish another texture as we replay damage scissors.
    /// All such passes must use the image and clips captured by encodeUI.
    fileprivate weak var preparedSurfaceRenderer: SurfaceRenderer?
    var loopPixelCheck = LoopPixelMonitor.configured().map(MetalLoopPixelCheck.init)
    var frameGpuTelemetry: WindowGpuTelemetry?
    var gpuFrameTimer: GpuTimestampRing?
    let frameDraws = FrameDrawCounters()
    let device: MTLDevice
    var extendedPaintPipelines: [ExtendedPaintKey: MTLRenderPipelineState] = [:]
    var cutoutPipelines: [MTLPixelFormat: MTLRenderPipelineState] = [:]
    var unsupportedCutoutFormats: Set<MTLPixelFormat> = []
    var pendingCompact: [CompactGlyphPipelineKey: OutlinePipelineBuild<CompactGlyphBuild.Prepared>] = [:]
    var compactGlyphPipelines: [MTLPixelFormat: MTLRenderPipelineState] = [:]
    var unsupportedCompactFormats: Set<MTLPixelFormat> = []
    var compactLCDPipelines: [MTLPixelFormat: MTLRenderPipelineState] = [:]
    var unsupportedCompactLCDFormats: Set<MTLPixelFormat> = []
    var layerEffectPipelines: [LayerPipelineKey: MTLRenderPipelineState] = [:]
    var shadowPipelines: [ShadowPipelineKey: MTLRenderPipelineState] = [:]
    var pinnedLayerPipelines: [MTLPixelFormat: MTLRenderPipelineState] = [:]
    var pinnedLayerDraws: UInt64 = 0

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
    fileprivate var layersPreparedState: (instances: [RenderInstance], tracker: ResidentLayerTracker?, width: Int,
                                            height: Int, revision: UInt64, surfacePositions: [UInt32],
                                            filters: FrameFilters, shaders: [ElementShaderDraw], srgb: Bool)?

    var layerBlur: LayerBlurPipeline? {
        didSet { layerBlur?.frameDraws = frameDraws }
    }
    let backdropCopier = MetalBackdropCopy()
    var backdropBlur: BackdropBlurPass? {
        didSet {
            backdropBlur?.copier.preferBlit = backdropCopier.preferBlit
            backdropBlur?.frameDraws = frameDraws
            backdropBlur?.copier.frameDraws = frameDraws
        }
    }
    var backdropEpoch: UInt64 { backdropBlur?.pyramidEpoch ?? 0 }
    let effectWarm = EffectWarmWorker<WarmMetalEffect>()
    let layersPool: LayersPool = LayersPool()
    let uploader: AtlasUploader = AtlasUploader()
    var preparedDefaultUI = DefaultUIPrepared()
    let maskFill = MetalOutlineAtlasFill()
    let outlineText: MetalOutlineText
    let breakers: PipelineBreakers = PipelineBreakers()
    let gpuLoss: GpuDeviceTracker

    struct BackdropEntry {
        let format: MTLPixelFormat
        let texture: MTLTexture
        var origin: SIMD2<UInt32>
        var retention = BackdropRetention()
        var active: Bool { retention.idle == 0 }
        var size: SIMD2<UInt32> { [UInt32(texture.width), UInt32(texture.height)] }
    }

    var springBindings: GPUSpringBindings?
    var springTimeSeconds: Double = 0
    var backdrops: [BackdropEntry] = []
    var backdropUsed = false
    var backdropBlurUsed = false
    private var backdropPyramidSize = SIMD2<UInt32>.zero
    var layerPrecision: LayerPrecision = .highPrecision
    private var hasHighDepthSecondary = false
    private var wideWindow = false
    private var layerSrgbBlend = false
    var currentFormat: MTLPixelFormat = .bgra8Unorm_srgb
    var hasExplicitFormat: Bool = false
    var extraFormats: [MTLPixelFormat] = []
    var lastViewportSize: (Int, Int) = (0, 0)

    // Retained-frame partial damage state (`render/damaged.rs`, `#3040`, `#3081`, `#29ffe62bb`).
    struct RetainedDamageTarget {
        var texture: MTLTexture
        var scrollBack: MTLTexture?
        var scrollIdle: UInt32 = 0
        let format: MTLPixelFormat
        var current: Bool
        var lastPartialFrame: UInt64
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
        var automaticPlan = HardwareFrameDamage()
        var cull = DamageCullScratch()
        var automaticGeneration: UInt64?
        var replay: BackdropReplay?
        var manualHistory: ArmedDamageHistory?
        var policy = RetainedDamageState.cold
        var admission = RetainedDamagePolicy.platformDefault
        var direct: RetainedDamageSpec?
        var retained: RetainedDamageTarget?
        var scroll: ScrollBlit?
        var lastScroll: ScrollBlit?
        var clearPipeline: DamageClearPipeline?
        var blitPipeline: DamageBlitPipeline?
        var armed: [SIMD4<UInt32>] = []
        var presented: [SIMD4<UInt32>]?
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

        var baseline = DamagePresentBaseline.stale
        var lastRestore: DamageRestorePath?
        var inPlace = false
        var recordedMiss = false
        private var memory = DamageMemory()
        var gaugeBytes: Int { memory.bytes + automaticPlan.gaugeBytes }

        mutating func syncGauge() {
            var total = cull.storageBytes + DamageMemory.bytes(armed) + DamageMemory.bytes(heldInstances)
            if let manualHistory { total += manualHistory.storageBytes }
            if let presented { total += DamageMemory.bytes(presented) }
            if let key = cycleCacheKey { total += DamageMemory.bytes(key.indices) }
            if let cache = cycleCacheValue {
                total += DamageMemory.bytes(cache.rects)
                if !cull.shares(cache.runs) { total += DamageMemory.runsBytes(cache.runs.runs) }
            }
            if automaticGeneration == nil, let runs, runs !== cycleCacheValue?.runs, !cull.shares(runs) {
                total += DamageMemory.runsBytes(runs.runs)
            }
            memory.set(total)
        }

        mutating func trimUnused() {
            cull.trimUnused()
            manualHistory?.trimUnused()
            automaticPlan.trimUnused()
            if armed.isEmpty && armed.capacity > FrameDamage.maxRects { armed = [] }
            syncGauge()
        }

        mutating func disarm() {
            scroll = nil
            lastScroll = nil
            armed.removeAll(keepingCapacity: true)
            runs = nil
            replay = nil
            drawn = nil
            slots = .off
            looped = false
            direct = nil
            recordedMiss = false
            syncGauge()
        }

        mutating func missed() {
            guard !recordedMiss else { return }
            recordedMiss = true
            scroll = nil
            lastScroll = nil
            retained?.scrollBack = nil
            policy.step(.missed, policy: admission)
            retained?.current = false
            if policy.allocated == nil { retained = nil }
            manualHistory = nil
            replay = nil
            direct = nil
            syncGauge()
        }

        mutating func clearRetained() {
            scroll = nil
            lastScroll = nil
            policy.step(.release, policy: admission)
            direct = nil
            automaticPlan.reset()
            cull.clear()
            automaticGeneration = nil
            replay = nil
            manualHistory = nil
            heldInstances = []
            heldPaint = nil
            retained = nil
            presented = nil
            armed = []
            recordedMiss = false
            baseline = .stale
            lastRestore = nil
            slots = .off
            inPlace = false
            runs = nil
            drawn = nil
            looped = false
            cycleCacheKey = nil
            cycleCacheValue = nil
            memory.set(0)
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
        #if DEBUG
        if ShaderRefusal.classic { _ = try device.makeLibrary(source: ShaderRefusal.invalidMSL, options: nil) }
        #endif
        let prepared = try ShaderLibraryCache.makeState(
            named: "shader", source: RenderShaders.shaderMSL,
            requiredFunction: "vs_springs", on: device, variant: 0, pipelineCount: 4
        ) { lib, _ in
            guard let vs = lib.makeFunction(name: "vs"),
                  let vsSprings = lib.makeFunction(name: "vs_springs"),
                  let fs = lib.makeFunction(name: "fs") else {
                throw MetalRenderer.RendererError.shaderCompileFailed("Missing vs/vs_springs/fs in RenderShaders.shaderMSL")
            }

            let pipelineSRGB = try Self.makePipeline(device: device, vert: vs, frag: fs, format: .bgra8Unorm_srgb, additive: false)
            let pipelineGamma = try Self.makePipeline(device: device, vert: vs, frag: fs, format: .bgra8Unorm, additive: false)
            let pipelineSpringsSRGB = try Self.makePipeline(device: device, vert: vsSprings, frag: fs, format: .bgra8Unorm_srgb, additive: false)
            let pipelineSpringsGamma = try Self.makePipeline(device: device, vert: vsSprings, frag: fs, format: .bgra8Unorm, additive: false)
            return (uberVert: vs,
                    uberVertSprings: vsSprings,
                    uberFrag: fs,
                    pipelineSRGB: pipelineSRGB,
                    pipelineGamma: pipelineGamma,
                    pipelineSpringsSRGB: pipelineSpringsSRGB,
                    pipelineSpringsGamma: pipelineSpringsGamma)
        }
        self.uberVert = prepared.uberVert
        self.uberVertSprings = prepared.uberVertSprings
        self.uberFrag = prepared.uberFrag
        self.pipelineSRGB = prepared.pipelineSRGB
        self.pipelineGamma = prepared.pipelineGamma
        self.pipelineSpringsSRGB = prepared.pipelineSpringsSRGB
        self.pipelineSpringsGamma = prepared.pipelineSpringsGamma
        layersPool.sparePolicy = device.hasUnifiedMemory ? .integratedGpu : .standard
        #if os(macOS) && !arch(arm64)
        let intel = device.name.lowercased().contains("intel")
        damage.admission = .forAdapterInfo(GpuFallbackCandidate(index: 0, name: device.name,
            deviceType: device.isLowPower && intel ? .integratedGpu : .other,
            vendor: intel ? GpuPresentPolicy.intelVendorID : 0))
        #endif
    }

    /// Compile-before-swap hot reload for built-in Rune Metal shaders (`shader`, `layer_blur`,
    /// `backdrop_blur`, `backdrop_composite`, `shader_windfoil`, `shader_windfoil_rgb`,
    /// `damage_clear`, `damage_blit`). Leaves active working pipelines untouched on compile failure.
    func reloadShader(named name: String, source: String) throws {
        effectWarm.shaderChanged()
        ShaderSourceRegistry.shared.setOverride(named: name, source: source)
        ShaderLibraryCache.invalidate(device: device, named: name)

        if name == "glyph_compact" || name == "shader" || name == "shader_windfoil_rgb" {
            pendingCompact.removeAll(keepingCapacity: true)
            compactLCDPipelines.removeAll(keepingCapacity: true)
            unsupportedCompactLCDFormats.removeAll(keepingCapacity: true)
            ShaderLibraryCache.invalidate(device: device, named: "glyph_compact_lcd")
        }
        switch name {
        case "glyph_compact":
            compactGlyphPipelines.removeAll(keepingCapacity: true)
            unsupportedCompactFormats.removeAll(keepingCapacity: true)
            invalidateDamage()
        case "extended_paint":
            extendedPaintPipelines.removeAll(keepingCapacity: true)
            layersPool.blurAtlas.clear(shaders: true)
            cutoutPipelines.removeAll(keepingCapacity: true)
            unsupportedCutoutFormats.removeAll(keepingCapacity: true)
            layersPool.clearRendered()
            layersPreparedState = nil
            invalidateDamage()
        case "layer_effects", "filtered_backdrop":
            layerEffectPipelines.removeAll(keepingCapacity: true)
            invalidateDamage()
        case "shader":
            extendedPaintPipelines.removeAll(keepingCapacity: true)
            layersPool.blurAtlas.clear(shaders: true)
            cutoutPipelines.removeAll(keepingCapacity: true)
            unsupportedCutoutFormats.removeAll(keepingCapacity: true)
            layersPool.clearRendered()
            layersPreparedState = nil
            compactGlyphPipelines.removeAll(keepingCapacity: true)
            unsupportedCompactFormats.removeAll(keepingCapacity: true)
            let lib = try MetalShaderVersion.makeLibrary(source: source, on: device)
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
            pinnedLayerPipelines.removeAll(keepingCapacity: true)
            pinnedLayerDraws = 0
            outlineText.vertexChanged()
            breakers.shaderChanged()
            invalidateDamage()
            layersPool.giveBack(all: true)

        case "layer_blur":
            let newBlur = try LayerBlurPipeline(device: device, pixelFormat: layersPool.layerFormat)
            layerBlur = newBlur
            layersPool.giveBack(all: true)
            invalidateDamage()

        case "backdrop_blur":
            try requireBackdropBlur().reload(device: device, blurSource: source)
            layersPool.giveBack(all: true)
            invalidateDamage()

        case "backdrop_blit":
            layersPool.giveBack(all: true)
            invalidateDamage()

        case "backdrop_composite":
            try requireBackdropBlur().reload(device: device, compositeSource: source)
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

    func dropFeature(_ feature: BreakerFeature) {
        switch feature {
        case .isolation:
            pinnedLayerPipelines.removeAll(keepingCapacity: true)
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
            layersPool.blurAtlas.clear(shaders: true)
            layerBlur = nil
            layersPool.trimBlurScratch(all: true)
        }
    }

    static func failRealMetalBuildForTesting(device: MTLDevice, feature: BreakerFeature) throws -> Never {
        _ = try device.makeLibrary(source: "invalid_msl_for_\(feature.rawValue) { return ;", options: nil)
        throw MetalRenderer.RendererError.shaderCompileFailed("Forced build failure for \(feature.rawValue)")
    }

    private func ensureIsolationPipelines() throws -> Bool {
        let forceInvalid = breakers.shouldForceBuildFailureForTesting(.isolation)
        if !forceInvalid, pipelineFloat != nil, pipelineSpringsFloat != nil {
            return true
        }
        do {
            try requireEffect(.isolation)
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
            try requireEffect(.plusLighter)
            return true
        } catch {
            dropFeature(.plusLighter)
            throw error
        }
    }

    private func ensureLayerBlurPipeline() throws -> LayerBlurPipeline {
        let forceInvalid = breakers.shouldForceBuildFailureForTesting(.layerBlur)
        if !forceInvalid, let existing = layerBlur, existing.pixelFormat == layersPool.layerFormat {
            return existing
        }
        do {
            try requireEffect(.layerBlur)
            guard let layerBlur else {
                throw MetalRenderer.RendererError.shaderCompileFailed("Missing layer blur pipeline")
            }
            return layerBlur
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
        let built = try? ShaderLibraryCache.linkedState(on: device, vertex: vert, fragment: uberFrag,
                                                       format: format, additive: additive) {
            try Self.makePipeline(device: device, vert: vert, frag: uberFrag, format: format, additive: additive)
        }
        if let built {
            extraPipelines[key] = built
            return built
        }
        return nil
    }

    func pipelineFor(format: MTLPixelFormat, additive: Bool, springs: Bool) throws -> MTLRenderPipelineState {
        if format.compactWideColor != nil {
            // Binding an SDR pipeline to an XR attachment is a Metal validation error.
            guard let pipeline = extraPipeline(format: format, additive: additive, springs: springs) else {
                throw MetalRenderer.RendererError.shaderCompileFailed("Missing compact wide color pipeline")
            }
            return pipeline
        }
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

    var subpixelWake: Waker? {
        layersPool.syncElementShaders ? nil : layersPool.elementShaderWake
    }

    func outlineSupport(format: MTLPixelFormat, lcd: Bool) -> (outlines: Bool, lcd: Bool) {
        guard springBindings == nil,
              outlineText.pipeline(vertex: uberVert, format: format, additive: false, dualSource: false) != nil
        else { return (false, false) }
        return (true, lcd && outlineText.pipeline(vertex: uberVert, format: format, additive: false,
                                                 dualSource: true, wake: subpixelWake) != nil)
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
        var beginIndex: UInt32? = nil
        var provisionalShader = false
        var descriptorID: Int? = nil

        var projection: SIMD4<Float> {
            isLayer ? SIMD4(origin.x, origin.y, Float(texture.width), Float(texture.height)) : .zero
        }
    }

    @discardableResult
    func ensureBackdrop(format: MTLPixelFormat, size: (Int, Int),
                        origin: SIMD2<UInt32> = .zero) -> MTLTexture? {
        let w = min(max(size.0, 1), LayerPoolLimits.maxDimension)
        let h = min(max(size.1, 1), LayerPoolLimits.maxDimension)
        if let index = backdrops.firstIndex(where: { $0.format == format }),
           backdrops[index].texture.width == w, backdrops[index].texture.height == h {
            backdrops[index].origin = origin
            backdrops[index].retention = BackdropRetention()
            return backdrops[index].texture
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
        let entry = BackdropEntry(format: format, texture: tex, origin: origin)
        if let idx = backdrops.firstIndex(where: { $0.format == format }) {
            backdrops[idx] = entry
        } else {
            backdrops.append(entry)
        }
        return tex
    }

    private var activeBackdrop: BackdropEntry? {
        backdrops.first { $0.active && $0.format == currentFormat } ?? backdrops.first { $0.active }
    }

    private func seedBackdrop(format: MTLPixelFormat) {
        guard backdropUsed, !backdrops.contains(where: { $0.format == format && $0.active }),
              let active = activeBackdrop else { return }
        ensureBackdrop(format: format, size: (active.texture.width, active.texture.height), origin: active.origin)
    }

    private func prepareBackdrops(instances: [RenderInstance], width: Int, height: Int) {
        let prior = activeBackdrop ?? backdrops.first(where: { $0.format == currentFormat }) ?? backdrops.first
        let plan = BackdropPoolPlan(instances: instances, viewport: [UInt32(width), UInt32(height)],
                                    retaining: prior?.size) { index in
            guard let scope = layersPool.scopeIndex(forBeginInstance: index),
                  scope < layersPool.planner.dispositions.count else { return nil }
            return layersPool.planner.dispositions[scope]
        }
        backdropUsed = plan.used
        backdropBlurUsed = plan.blur
        backdropPyramidSize = plan.pyramid
        let formats = plan.formats(primary: currentFormat, layer: layersPool.layerFormat, explicit: extraFormats)
        if let region = plan.window {
            for format in formats {
                ensureBackdrop(format: format, size: (Int(region.size.x), Int(region.size.y)), origin: region.origin)
            }
        }
        for index in backdrops.indices.reversed() {
            if !formats.contains(backdrops[index].format), backdrops[index].retention.shouldRelease(used: false) {
                backdrops.remove(at: index)
            }
        }
        backdropBlur?.endFrame(used: plan.blur)
    }

    func trimInactiveBackdrops() {
        backdrops.removeAll { !$0.active || !backdropUsed }
        if !backdropBlurUsed { backdropBlur?.giveBack() }
    }

    func restBackdrops(all: Bool) {
        if all {
            backdrops.removeAll()
            backdropUsed = false
            backdropBlurUsed = false
            backdropPyramidSize = .zero
        } else {
            trimInactiveBackdrops()
        }
        if !backdropBlurUsed { backdropBlur = nil }
    }

    @discardableResult
    func precheckLayerFeatures(_ instances: [RenderInstance]) -> Bool {
        pollBreakerChecks()
        let wanted = neededLayerFeatures(instances)
        if wanted.contains(.plusLighter) {
            _ = breakers.checkingGpu(.plusLighter) { try ensurePlusLighterPipelines() }
        }
        if wanted.contains(.layerBlur) {
            _ = breakers.checkingGpu(.layerBlur) { try ensureLayerBlurPipeline() }
        }
        guard wanted.contains(.isolation) else { return false }
        return breakers.checkingGpu(.isolation) {
            // Aligned SDR layers reuse both already-built root pipelines.
            if usesRootLayerPipelines && !breakers.shouldForceBuildFailureForTesting(.isolation) { return true }
            return try ensureIsolationPipelines()
        } ?? false
    }

    private func prepareLayersForFrame(frame: RenderFrame, viewport: (Int, Int),
                                       surface: MTLPixelFormat? = nil) {
        let rootFormat = surface ?? currentFormat
        let vw = max(1, viewport.0)
        let vh = max(1, viewport.1)
        let allowIsolation = precheckLayerFeatures(frame.instances)
        let positions = frame.surfaces.map { $0.beforeInstance }
        let geometry = uploader.layerGeometry(for: frame.instances)
        let key = geometry != 0 && !gpuLoss.isLost && layersPool.elementShaderCache?.compiler.checking != true
            ? LayerPlanGuard(frame: frame, geometry: geometry, viewport: (vw, vh),
                format: UInt32(truncatingIfNeeded: rootFormat.rawValue),
                storage: MetalLayerFormat.asGpu(layersPool.layerFormat),
                cacheBudget: UInt64(layersPool.cacheBudgetBytes),
                bindings: uploader.bindingGeneration &+ gpuLoss.errorGeneration,
                extraFormats: extraFormats.count, isolation: allowIsolation, breakers: breakers)
            : nil
        if !canRepeatCutouts(format: rootFormat) || !layersPool.keepLayerPlan(key, tracker: frame.residentTracker) {
            layersPool.prepareLayers(
                device: device,
                instances: frame.instances,
                viewport: SIMD2<Float>(Float(vw), Float(vh)),
                isolate: allowIsolation,
                tracker: frame.residentTracker, motionBlurs: frame.layerMotionBlurs,
                dropShadows: frame.layerDropShadows, surfacePositions: positions,
                atlasFormat: self.allowsBlurAtlas ? rootFormat : nil,
                inlineCutouts: { plan in
                    self.prepareCutouts(frame, plan: &plan, format: rootFormat)
                }
            )
            layersPool.rememberLayerPlan(key)
        }
        prepareBackdrops(instances: frame.instances, width: vw, height: vh)
        layersPreparedState = (frame.instances, frame.residentTracker, vw, vh, layersPool.planRevision,
                               positions, frame.filters, frame.elementShaders, frame.srgbBlend)
    }

    private func hasPlan(for frame: RenderFrame, viewport: (Int, Int)) -> Bool {
        guard let prepared = layersPreparedState, prepared.tracker === frame.residentTracker,
              prepared.width == viewport.0, prepared.height == viewport.1, prepared.revision == layersPool.planRevision,
              prepared.instances.count == frame.instances.count,
              prepared.srgb == frame.srgbBlend, prepared.filters == frame.filters, prepared.shaders == frame.elementShaders,
              prepared.surfacePositions.elementsEqual(frame.surfaces, by: { $0 == $1.beforeInstance }) else { return false }
        return prepared.instances.withUnsafeBufferPointer { prior in
            frame.instances.withUnsafeBufferPointer { $0.baseAddress == prior.baseAddress }
        }
    }

    func selectCache(for frame: RenderFrame, viewport: (Int, Int)? = nil, command: MTLCommandBuffer? = nil) -> (any Error)? {
        do {
            try MetalTextureLimits.validate(frame, viewport: viewport, on: device)
        } catch { return error }
        if !uploader.directImages.binding && uploader.directImages.populated {
            // Returning to ordinary frames also invalidates layers built
            // against a manually supplied image publication.
            uploader.resetImagePages()
            layersPreparedState = nil
            layersPool.invalidateImages(nil)
            releaseDamageRetained()
        }
        if !uploader.directImages.binding { layersPool.validateImages(in: frame) }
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
            backdropBlur?.giveBack()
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

    private var promoteUnitImages: Bool {
        uploader.promoteUnitImages && springBindings == nil
            && ShaderSourceRegistry.shared.override(named: "shader") == nil
            && ShaderSourceRegistry.shared.override(named: "extended_paint") == nil
    }

    /// A new preparation invalidates the previous one even when its upload
    /// fails. Only a fully installed, immutable instance shadow can be reused.
    func rememberDefaultUI(_ frame: RenderFrame, viewport: (Int, Int)) {
        preparedDefaultUI.clear()
        guard let paint = frame.instanceStream?.paint, frame.maskFills == nil,
              frame.glyphPageFills.isEmpty, !uploader.glyphTextures.isEmpty,
              !uploader.imageTextures.isEmpty, holdsUIShadow(frame) else { return }
        preparedDefaultUI.latch(sequence: uploader.prepareSequence,
                                viewport: SIMD2(viewport.0, viewport.1), frame: frame, paint: paint)
    }

    func resetDrawnFrameBuffersForGiveBack() {
        preparedDefaultUI.clear()
        layersPreparedState = nil
        uploader.retireInstanceUploads()
    }

    func holdsUIShadow(_ frame: RenderFrame) -> Bool {
        guard let stream = frame.instanceStream,
              let shadow = uploader.heldInstances(paint: stream.paint, length: frame.instances.count) else { return false }
        return shadow.sharesStorage(with: frame.instances)
    }

    func prepare(frame: RenderFrame, viewport: (Int, Int)) -> Result<Void, Error> {
        preparedDefaultUI.clear()
        let upload = FrameStageEmitter.isActive ? FrameStageEmitter.enter(.upload) : nil
        defer { upload?.end() }
        let frame = frame.encodingScrollFadeStrips()
        selectLayerStorage(srgbBlend: frame.srgbBlend)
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
        _ = uploader.ensureInstanceBuffer(device: device, frame: frame, viewport: SIMD2(vw, vh),
                                          format: currentFormat,
                                          compactPipeline: compactGlyphPipeline(for: frame, format: currentFormat),
                                          promoteImages: promoteUnitImages, readBy: nil)
        uploader.prepareBatches(instances: frame.instances, glyphPageCount: preparedGlyphs.count, imagePageCount: max(1, preparedPages.count))

        prepareLayersForFrame(frame: frame, viewport: (vw, vh))
        if backdropBlurUsed {
            do {
                try requireBackdropBlur().reservePyramid(device: device, need: backdropPyramidSize)
            } catch {
                return .failure(error)
            }
        }
        return .success(())
    }

    var usesRootLayerPipelines: Bool {
        layersPool.layerFormat == .bgra8Unorm || layersPool.layerFormat == .bgra8Unorm_srgb
    }

    func selectLayerStorage(surface: MTLPixelFormat? = nil, srgbBlend: Bool) {
        layerSrgbBlend = srgbBlend
        let primary = surface ?? (hasExplicitFormat ? currentFormat : (srgbBlend ? .bgra8Unorm : .bgra8Unorm_srgb))
        let storage: MTLPixelFormat = layerPrecision == .highPrecision || wideWindow || hasHighDepthSecondary
            ? .rgba16Float : MetalLayerFormat.matching(primary, srgbBlend: srgbBlend)
        guard storage != layersPool.layerFormat else { return }
        layersPool.selectLayerFormat(storage)
        layersPreparedState = nil
        layerBlur = nil
        invalidateDamage()
    }

    func matchWindowLayers(wide: Bool) {
        guard layerPrecision != .matchSurface || wideWindow != wide else { return }
        layerPrecision = .matchSurface
        wideWindow = wide
        selectLayerStorage(srgbBlend: layerSrgbBlend)
    }

    func setLayerPrecision(_ precision: LayerPrecision) {
        layerPrecision = precision
        selectLayerStorage(srgbBlend: layerSrgbBlend)
    }

    func addFormat(_ format: MTLPixelFormat) {
        if format != currentFormat && !extraFormats.contains(format) { extraFormats.append(format) }
        if !LayerPolicy.isSDR8(MetalLayerFormat.asGpu(format)) { hasHighDepthSecondary = true }
        selectLayerStorage(srgbBlend: layerSrgbBlend)
        seedBackdrop(format: format)
    }

    func setFormat(_ format: MTLPixelFormat) {
        hasExplicitFormat = true
        selectLayerStorage(surface: format, srgbBlend: format == .bgra8Unorm || format == .rgba8Unorm)
        if currentFormat == format { return }
        if !extraFormats.contains(currentFormat) {
            extraFormats.append(currentFormat)
        }
        extraFormats.removeAll { $0 == format }
        currentFormat = format
        seedBackdrop(format: format)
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
        loadExisting: Bool = false,
        backdropReplay: BackdropReplay? = nil
    ) -> Result<Void, Error> {
        let upload = FrameStageEmitter.isActive ? FrameStageEmitter.enter(.upload) : nil
        defer { upload?.end() }
        var range = range
        maskFill.frameDraws = frameDraws
        backdropCopier.frameDraws = frameDraws
        surfaceRenderer?.frameDraws = frameDraws
        frame.pinImagesForSubmit(commandBuffer)
        let frame = frame.encodingScrollFadeStrips(range: &range)
        let targetW = max(1, target.width)
        let targetH = max(1, target.height)
        selectLayerStorage(surface: target.pixelFormat, srgbBlend: frame.srgbBlend)
        if let error = selectCache(for: frame, viewport: (targetW, targetH), command: commandBuffer) { return .failure(error) }
        if let backdropReplay, backdropReplay.epoch != backdropEpoch {
            return .failure(LoopDamageDecline("backdrop blur"))
        }
        lastViewportSize = (targetW, targetH)
        let viewport = SIMD2<Float>(Float(targetW), Float(targetH))
        if !hasPlan(for: frame, viewport: (targetW, targetH)) || !canRepeatCutouts(format: target.pixelFormat) {
            prepareLayersForFrame(frame: frame, viewport: (targetW, targetH), surface: target.pixelFormat)
        }
        if let range, layersPool.splitsLayer(range, restoringInlineClips: rootScissor != nil) {
            return .failure(RenderFrameInputError("drawRange cannot split a layer scope"))
        }
        if rootScissor == nil { backdropBlur?.beginFrame() }
        layersPool.recordUse(of: commandBuffer)
        defer {
            layersPool.endFrame()
            if range == nil || (range?.upperBound ?? 0) >= frame.instances.count {
                layersPreparedState = nil
            }
        }

        let reusePages: Bool
        if defaultUI, preparedDefaultUI.isPrepared {
            reusePages = preparedDefaultUI.take(sequence: uploader.prepareSequence,
                viewport: SIMD2(targetW, targetH), frame: frame, paint: frame.instanceStream?.paint,
                shadowMatches: holdsUIShadow(frame)) == .ready
        } else {
            preparedDefaultUI.clear()
            reusePages = false
        }
        let glyphPages: [MTLTexture]
        let imagePages: [MTLTexture]
        let curves: MTLTexture?
        let frameHasBitmapLCD = frame.hasBitmapLCDGlyphs
        let dummyCurves: MTLTexture?
        do {
            let plans = frame.glyphPageFills.isEmpty ? frame.maskFills.map { [$0] } ?? [] : frame.glyphPageFills
            let fill: MTLRenderPipelineState?
            if reusePages {
                glyphPages = uploader.glyphTextures
                fill = nil
            } else {
                let prepared = try self.glyphPages(for: frame)
                glyphPages = prepared.textures
                fill = prepared.fill
            }
            if let fillPipeline = fill, let first = plans.lazy.compactMap({ $0 }).first {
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
                        uploader.recordGlyphFill(plan, page: page, command: commandBuffer)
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
            if reusePages {
                imagePages = uploader.imageTextures
            } else {
                imagePages = try uploader.requiredImagePages(
                    device: device, pages: frame.imagePages, fallback: frame.images, revision: frame.imageRevision,
                    patch: frame.imagePatch, pageRevisions: frame.imagePageRevisions, pagePatches: frame.imagePagePatches
                )
            }
        } catch {
            return .failure(error)
        }
        let glyphTex = glyphPages[0]
        uploader.atlasesRead(by: commandBuffer)
        if let read = DeviceTailRead(uploader.nativeImageBindings) {
            commandBuffer.addCompletedHandler { _ in withExtendedLifetime(read) {} }
        }
        let imageTex = imagePages.first ?? uploader.imageTexture
        let instances = frame.instances
        guard let instanceBuffer = uploader.ensureInstanceBuffer(
            device: device, frame: frame, viewport: SIMD2(targetW, targetH),
            format: target.pixelFormat, compactPipeline: compactGlyphPipeline(for: frame, format: target.pixelFormat),
            promoteImages: promoteUnitImages, readBy: commandBuffer) else {
            return .failure(MetalRenderer.RendererError.metalUnavailable)
        }
        uploader.prepareBatches(instances: instances, glyphPageCount: glyphPages.count, imagePageCount: max(1, imagePages.count))

        let missingPage: MTLTexture?
        do {
            missingPage = try (uploader.usesMissingImagePage || !frame.elementShaders.isEmpty)
                ? uploader.missingImageTexture(device: device) : nil
        } catch {
            return .failure(error)
        }

        upload?.end()
        if let r = range {
            let clamped = r.clamped(to: 0..<instances.count)
            if clamped.isEmpty && r.upperBound != instances.count {
                return .success(())
            }
        }
        let sliceRange = range?.clamped(to: 0..<instances.count) ?? (0..<instances.count)

        let springsActive: Bool
        if let bindings = springBindings, !bindings.nodes.isEmpty, bindings.ids.count >= instances.count,
           bindings.nodesBuffer != nil, bindings.idsBuffer != nil {
            springsActive = true
        } else {
            springsActive = false
        }

        let shadowAnalysis = DropShadowAnalysis(frame.instances, draws: frame.layerDropShadows,
                                                motion: frame.layerMotionBlurs)
        let stamps = !springsActive && range == nil && rootScissor == nil
            ? layersPool.renderStamps(in: frame, directImages: uploader.directImages.binding)
            : []
        let descriptors = range == nil && rootScissor == nil
            ? layersPool.beginLayerDescriptors(device: device, command: commandBuffer,
                context: LayerDescriptorContext(errorGeneration: gpuLoss.errorGeneration, deviceLost: gpuLoss.isLost))
            : nil
        var renderedSuccessfully = false
        defer {
            descriptors?.finish(command: commandBuffer, valid: renderedSuccessfully)
            if !renderedSuccessfully { layersPool.clearRendered() }
        }
        let occlusion = springsActive ? InstanceOcclusion() : uploader.activeOcclusion
        let byteSource = defaultUI && frame.srgbBlend &&
            (target.pixelFormat == .bgra8Unorm || target.pixelFormat == .rgba8Unorm)
        let globals = RenderGlobals(
            viewport: viewport,
            pad: springsActive ? splitSpringTime(springTimeSeconds) : .zero,
            flags: SIMD4<Float>(frame.srgbBlend ? 1 : 0, byteSource ? 1 : 0, frame.fadeStops.x, frame.fadeStops.y)
        )
        if let sr = surfaceRenderer {
            sr.srgbBlend = frame.srgbBlend
            if preparedSurfaceRenderer !== sr && (!frame.surfaces.isEmpty || sr.hasPreparedSurfaces) {
                let result = sr.prepare(draws: frame.surfaces, viewport: (UInt32(targetW), UInt32(targetH)), commandBuffer: commandBuffer)
                if case .failure(let error) = result { return .failure(error) }
            }
        }

        if layersPool.blurAtlas.active {
            do {
                try layersPool.blurAtlas.encode(device: device, command: commandBuffer, frame: frame,
                    counters: frameDraws, directImages: uploader.directImages.binding) { enc, destination, buffer, records, span in
                    try self.drawBlurCapture(enc, target: destination, buffer: buffer,
                        records: records, span: span, globals: globals, glyphPages: glyphPages,
                        imagePages: imagePages, defaultImage: imageTex, missing: missingPage,
                        curves: curves, dummy: dummyCurves, geometry: frame.subpixelGeometry)
                }
                let atlas = layersPool.blurAtlas.stats
                layersPool.recordExtraPass(atlas.blurPasses)
            } catch { return .failure(error) }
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
                scopeIndex: nil, descriptorID: 0
            )
        ]

        var layerShaders = MetalFrameElementShaders(frame)
        var batchStart = sliceRange.lowerBound
        var blurPacking = backdropReplay?.packing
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
        let compact = uploader.activeCompact
        reportPinned()
        let observation = uploader.glyphPackRecorder.isEnabled || RenderFrameProfile.shared.reportPins
            ? GlyphDrawObservation(instances, hasShadow: true) : nil
        defer { observation?.finish(uploader.glyphPackRecorder) }
        var runCursor = 0
        if sliceRange.lowerBound > 0 {
            var upper = imageRuns.count
            while runCursor < upper {
                let mid = runCursor + (upper - runCursor) / 2
                if imageRuns[mid].0.upperBound <= sliceRange.lowerBound { runCursor = mid + 1 } else { upper = mid }
            }
        }
        func encodeBatch(start: Int, end: Int, scope: inout TargetScope, cutouts: Range<Int>? = nil) {
            // Keep the clear even when it satisfies the entire range.
            let start = !scope.cleared && !scope.isLayer && start == 0 && end > 0
                ? clearedRange(start..<end, frame: frame, target: target, clear: frame.clearColor).lowerBound
                : start
            let count = end - start
            guard count > 0 else {
                if !scope.cleared {
                    let rpd = MTLRenderPassDescriptor()
                    rpd.colorAttachments[0].texture = scope.texture
                    rpd.colorAttachments[0].loadAction = .clear
                    rpd.colorAttachments[0].clearColor = scope.clearColor
                    rpd.colorAttachments[0].storeAction = .store
                    let enc = commandBuffer.makeRenderCommandEncoder(descriptor: rpd)
                    if enc != nil { frameDraws.addPass() }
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
            frameDraws.addPass()
            if let sc = scissorStack.last ?? nil {
                enc.setScissorRect(sc)
            }
            let widePipeline: MTLRenderPipelineState
            let extendedPaint = cutouts != nil || instances[start].needsExtendedPaint
            if cutouts != nil {
                guard let pipeline = cutoutPipelines[scope.format] else {
                    enc.endEncoding()
                    outlineError = MetalRenderer.RendererError.shaderCompileFailed("Missing prepared inline cutout target")
                    return
                }
                widePipeline = pipeline
            } else if extendedPaint {
                do {
                    widePipeline = try extendedPaintPipeline(
                        format: scope.format, additive: scope.additive, springs: springsActive
                    )
                } catch {
                    enc.endEncoding()
                    outlineError = error
                    return
                }
            } else if let activeCurves = curves ?? dummyCurves {
                let lcd = frame.requestsLCD
                    && !scope.isLayer && !scope.additive && frame.clearColor.w >= 1.0
                let dual = lcd ? outlineText.pipeline(vertex: uberVert, format: scope.format,
                    additive: false, dualSource: true, wake: subpixelWake) : nil
                if !springsActive,
                   let pipe = dual ?? outlineText.pipeline(vertex: uberVert, format: scope.format,
                                                           additive: scope.additive, dualSource: false) {
                    widePipeline = pipe
                    enc.setFragmentTexture(activeCurves, index: 2)
                    var geom = frame.subpixelGeometry
                    enc.setFragmentBytes(&geom, length: MemoryLayout<RenderSubpixelGeometry>.stride, index: 2)
                    outlineText.recordDraw(dualSource: dual != nil)
                } else if curves != nil {
                    enc.endEncoding()
                    outlineError = MetalRenderer.RendererError.shaderCompileFailed("Windfoil is unavailable for this render target")
                    return
                } else {
                    do {
                        widePipeline = try pipelineFor(format: scope.format, additive: scope.additive, springs: springsActive)
                    } catch {
                        enc.endEncoding()
                        outlineError = error
                        return
                    }
                }
            } else {
                do {
                    widePipeline = try pipelineFor(format: scope.format, additive: scope.additive, springs: springsActive)
                } catch {
                    enc.endEncoding()
                    outlineError = error
                    return
                }
            }

            var g = globals
            g.projection = scope.projection
            if descriptors?.bindGlobals(g, id: scope.descriptorID, encoder: enc) != true {
                enc.setVertexBytes(&g, length: MemoryLayout<RenderGlobals>.stride, index: 1)
                enc.setFragmentBytes(&g, length: MemoryLayout<RenderGlobals>.stride, index: 1)
            }
            var pass = PassRenderState()
            pass.bindTexture(glyphTex, index: 0, to: enc)
            let layer = scope.isLayer
            let flags: UInt32 = (layer ? 2 : 0) | (springsActive ? 8 : 0)
            func drawWide(_ range: Range<Int>) {
                pass.bindPipeline(widePipeline, to: enc)
                pass.bindVertex(instanceBuffer, offset: range.lowerBound * MemoryLayout<RenderInstance>.stride,
                                index: 0, to: enc)
                if springsActive, let nodes = springBindings?.nodesBuffer, let ids = springBindings?.idsBuffer {
                    pass.bindVertex(nodes, offset: 0, index: 2, to: enc)
                    pass.bindVertex(ids, offset: range.lowerBound * MemoryLayout<UInt32>.stride,
                                    index: 3, to: enc)
                }
                observation?.observe(range, flags: flags)
                frameDraws.addDraws()
                enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: range.count)
            }
            func drawVisible(_ span: Range<Int>) {
                occlusion.forEachVisible(in: span, cullEnd: sliceRange.upperBound) { range in
                    guard let compact, !layer else { drawWide(range); return }
                    forEachDrawSegment(range, runs: compact.runs) { segment in
                        switch segment {
                        case .wide(let wide):
                            drawWide(wide)
                        case .compact(let wide, let packed, let block, let isLCD):
                            observation?.observe(wide, flags: flags | 1 | (isLCD ? 4 : 0))
                            frameDraws.addDraws()
                            compact.draw(packed, styleBlock: block, isLCD: isLCD, encoder: enc, pass: &pass)
                        }
                    }
                }
            }
            let usePlainView = extendedPaint && frame.srgbBlend &&
                ShaderSourceRegistry.shared.override(named: cutouts == nil ? "extended_paint" : "inline_cutout") == nil
            func bindImage(_ image: MTLTexture, page: Int = 0) {
                let plain = usePlainView ? uploader.plainImageView(image, page: page) : nil
                pass.bindTexture(plain ?? image, index: 1, to: enc)
                if extendedPaint {
                    // Native block pages retain their own transfer format.
                    var transfer: UInt32 = plain != nil ? 2 : (image.pixelFormat == .rgba8Unorm_srgb ? 1 : 0)
                    if pass.changeTransfer(transfer) {
                        enc.setFragmentBytes(&transfer, length: MemoryLayout<UInt32>.stride, index: 3)
                    }
                }
            }
            if let cutouts {
                for index in cutouts {
                    let draw = layersPool.preparedCutouts[index]
                    let page = Int(draw.imagePage)
                    if let binding = draw.leafIsImage
                        ? (imagePages.indices.contains(page) ? imagePages[page] : missingPage) : imageTex {
                        bindImage(binding, page: draw.leafIsImage ? page : 0)
                    }
                    var uniforms = draw.toUniforms()
                    enc.setFragmentBytes(&uniforms, length: MemoryLayout<InlineCutoutUniforms>.stride, index: 4)
                    let leaf = Int(draw.leafInstance)
                    drawWide(leaf..<(leaf + 1))
                }
            } else if !imageRuns.isEmpty && (imagePages.count > 1 || glyphPages.count > 1 || missingPage != nil || uploader.usesMissingGlyphPage) {
                while runCursor < imageRuns.count && imageRuns[runCursor].0.upperBound <= start { runCursor += 1 }
                var next = runCursor
                while next < imageRuns.count && imageRuns[next].0.lowerBound < end {
                    let (batchRange, bind) = imageRuns[next]
                    let lo = max(start, batchRange.lowerBound)
                    let hi = min(end, batchRange.upperBound)
                    next += 1
                    var imageIndex = 0
                    let boundTex: MTLTexture?
                    switch bind {
                    case .image(let p):
                        pass.bindTexture(glyphTex, index: 0, to: enc)
                        imageIndex = p
                        boundTex = p < imagePages.count ? imagePages[p] : missingPage
                    case .glyph(let p):
                        guard let index = RunKind.resolveGlyphPage(p + 1, available: glyphPages.count,
                                                                   kinds: uploader.batchKinds, span: lo..<hi) else { continue }
                        pass.bindTexture(glyphPages[index], index: 0, to: enc)
                        boundTex = imageTex
                    }
                    if let bt = boundTex { bindImage(bt, page: imageIndex) }
                    drawVisible(lo..<hi)
                }
            } else {
                if let it = imageTex { bindImage(it) }
                drawVisible(start..<end)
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
                let clip = frame.surfaces[surfaceCursor].clip
                guard clip.z > clip.x, clip.w > clip.y else {
                    surfaceCursor += 1
                    continue
                }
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
                    frameDraws.addPass()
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

        var layerEffectError: Error?
        func compositeLayer(
            source: MTLTexture,
            destRect: SIMD4<Float>,
            contentSize: SIMD2<Float>,
            scopeInst: RenderInstance,
            clampSource: Bool,
            radiiOverride: SIMD4<Float>? = nil,
            descriptorID: Int?,
            filterData: [SIMD4<Float>]? = nil,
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
                frameDraws.addPass()
                if let sc = scissorStack.last ?? nil {
                    enc.setScissorRect(sc)
                }
                var quadID: Int?
                if scopeInst.isAffineLayer || scopeInst.isPerspectiveLayer || scopeInst.layerBlendMode != .normal || filterData != nil {
                    guard var uniforms = ProjectedLayerUniforms(
                        instance: scopeInst, source: destRect, contentSize: contentSize,
                        hole: radiiOverride ?? scopeInst.radii
                    ) else {
                        enc.endEncoding()
                        return
                    }
                    let mode: BlendMode = scopeInst.layerBlendMode == .normal && parent.additive ? .plusLighter : scopeInst.layerBlendMode
                    do {
                        let pipeline = try layerEffectPipeline(format: parent.format, mode: mode)
                        enc.setRenderPipelineState(pipeline)
                    } catch {
                        layerEffectError = error
                        enc.endEncoding()
                        return
                    }
                    uniforms.forward0.w = filterData == nil ? 0 : scopeInst.params.w
                    if descriptors?.bindEffects(uniforms, id: descriptorID, data: filterData,
                                                device: device, encoder: enc) != true {
                        uniforms.bind(enc, tag: scopeInst.params.w, data: filterData)
                    }
                } else {
                    if RenderFrameProfile.shared.pinned != false, !parent.additive, let pinned = pinnedLayerPipelines[parent.format] {
                        enc.setRenderPipelineState(pinned)
                        pinnedLayerDraws &+= 1
                    } else {
                        do {
                            enc.setRenderPipelineState(try pipelineFor(format: parent.format, additive: parent.additive, springs: false))
                        } catch {
                            enc.endEncoding()
                            layerEffectError = error
                            return
                        }
                    }
                    quadID = descriptors?.bindQuad(compositeInst, id: descriptorID, encoder: enc)
                    if quadID == nil {
                        enc.setVertexBytes(&compositeInst, length: MemoryLayout<RenderInstance>.stride, index: 0)
                    }
                }
                var g = globals
                g.projection = parent.projection
                // Per-flight stop pairs must not overwrite the descriptor
                // reused for the enclosing target.
                let stops = scopeInst.layerFadeStops
                if let stops { g.flags.z = stops.x; g.flags.w = stops.y }
                if stops != nil || descriptors?.bindGlobals(g, id: parent.descriptorID, encoder: enc) != true {
                    enc.setVertexBytes(&g, length: MemoryLayout<RenderGlobals>.stride, index: 1)
                    enc.setFragmentBytes(&g, length: MemoryLayout<RenderGlobals>.stride, index: 1)
                }
                enc.setFragmentTexture(glyphTex, index: 0)
                enc.setFragmentTexture(source, index: 1)
                if let quadID {
                    frameDraws.addDraws()
                    enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4,
                                       instanceCount: 1, baseInstance: quadID)
                } else {
                    frameDraws.addDraws()
                    enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
                }
                enc.endEncoding()
            }
        }

        // Draw only the ranges reaching each dirty tile. Adjacent tiles
        // can reference the same glyph or image run, so each starts its
        // binding walk at the enclosing scope's original cursor.
        func compositeTiles(_ layer: MetalLayerTiles.Active, index: Int,
                            begin: Int, marker: RenderInstance) {
            let parent = stack[stack.count - 1]
            let parentScissor = scissorStack.last ?? nil
            let cursor = runCursor
            defer { runCursor = cursor }
            for item in layer.records {
                let tile = item.work.placement
                let tileID = descriptors?.nextTile()
                let rect = tile.rect
                let content = SIMD2(rect.z, rect.w)
                if !layer.encoded, let runs = item.work.runs {
                    var scope = TargetScope(texture: item.slot.texture, format: item.slot.texture.pixelFormat,
                        origin: SIMD2(rect.x, rect.y), contentSize: content,
                        clearColor: MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0),
                        cleared: false, scopeInstance: marker, blurSigma: 0,
                        additive: false, isLayer: true, cacheNodeId: nil, cacheSignature: nil,
                        scopeIndex: nil, beginIndex: UInt32(begin), descriptorID: tileID)
                    runCursor = cursor
                    for run in runs {
                        guard let clip = run.scissor(in: tile) else { continue }
                        scissorStack.append(MTLScissorRect(x: Int(clip.x), y: Int(clip.y),
                                                           width: Int(clip.z), height: Int(clip.w)))
                        let end = Int(run.range.upperBound)
                        var start = Int(run.range.lowerBound)
                        while start < end {
                            var next = start + 1
                            let extended = instances[start].needsExtendedPaint
                            while next < end && instances[next].needsExtendedPaint == extended { next += 1 }
                            encodeBatch(start: start, end: next, scope: &scope)
                            start = next
                        }
                        scissorStack.removeLast()
                        if outlineError != nil { return }
                    }
                    if !scope.cleared { encodeBatch(start: begin, end: begin, scope: &scope) }
                    layersPool.recordExtraPass()
                }
                // Only the logical content rectangle can contribute. The
                // extra texels in an edge bucket and filter padding must
                // never overlap an adjacent tile.
                let x = Int(rect.x - parent.origin.x), y = Int(rect.y - parent.origin.y)
                let x0 = max(x, parentScissor?.x ?? 0), y0 = max(y, parentScissor?.y ?? 0)
                let right = parentScissor.map { $0.x + $0.width } ?? parent.texture.width
                let bottom = parentScissor.map { $0.y + $0.height } ?? parent.texture.height
                let x1 = min(x + Int(rect.z), right), y1 = min(y + Int(rect.w), bottom)
                guard x1 > x0 && y1 > y0 else { continue }
                scissorStack.append(MTLScissorRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0))
                compositeLayer(source: item.slot.texture, destRect: rect, contentSize: content,
                               scopeInst: marker, clampSource: false, radiiOverride: .zero,
                               descriptorID: tileID, clearIndex: begin)
                scissorStack.removeLast()
            }
            if layerEffectError == nil && outlineError == nil { layersPool.finishTiles(at: index) }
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

            // Only split at a transition between the bundled shader and the
            // extended paint shader. Glyph batches keep their LCD pipeline.
            if i > batchStart && inst.needsExtendedPaint != instances[batchStart].needsExtendedPaint {
                flushPendingUpTo(i)
                batchStart = i
            }

            if kind == KIND_LAYER {
                let scopeIdx = layersPool.scopeIndex(forBeginInstance: i)
                if layersPool.blurAtlas.contains(i) {
                    if i > batchStart { flushPendingUpTo(i) }
                    let current = stack[stack.count - 1]
                    do {
                        i = try layersPool.blurAtlas.composite(at: i, before: sliceRange.upperBound,
                            command: commandBuffer, target: current.texture, origin: current.origin,
                            clear: current.cleared ? nil : current.clearColor,
                            scissor: scissorStack.last ?? nil, stops: frame.fadeStops, counters: frameDraws)
                    } catch { return .failure(error) }
                    stack[stack.count - 1].cleared = true
                    batchStart = i
                    continue
                }
                if let scopeIdx, let first = layersPool.cutoutIndex(at: scopeIdx) {
                    if i > batchStart { flushPendingUpTo(i) }
                    // Adjacent cutouts share one encoder, never crossing a
                    // surface insertion, a slice boundary, or a parent scope.
                    let draws = layersPool.preparedCutouts
                    let initial = draws[first]
                    var next = first + 1
                    var after = Int(initial.leafInstance) + Int(initial.holeCount) + 1
                    while next < draws.count && after < sliceRange.upperBound &&
                            Int(draws[next].layerInstance) == after {
                        if surfaceCursor < frame.surfaces.count &&
                            Int(frame.surfaces[surfaceCursor].beforeInstance) <= after { break }
                        let following = draws[next]
                        after = Int(following.leafInstance) + Int(following.holeCount) + 1
                        next += 1
                    }
                    encodeBatch(start: Int(initial.leafInstance), end: after,
                                scope: &stack[stack.count - 1], cutouts: first..<next)
                    batchStart = after
                    i = after
                    continue
                }
                flushPendingUpTo(i)
                batchStart = i + 1
                if let scopeIdx, let layer = layersPool.tiledLayer(at: scopeIdx) {
                    compositeTiles(layer, index: scopeIdx, begin: i, marker: inst)
                    let matchEnd = findMatchingLayerEnd(from: i)
                    batchStart = min(instances.count, matchEnd + 1)
                    i = matchEnd + 1
                    continue
                }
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
                        let outer = (scissorStack.last ?? nil).map {
                            SIMD4(Int32($0.x), Int32($0.y), Int32($0.x + $0.width), Int32($0.y + $0.height))
                        }
                        guard let clipped = DamageCull.inlineScissor(inst.clip, origin: top.origin,
                                                                      size: (UInt32(tw), UInt32(th)), parent: outer) else {
                            let matchEnd = findMatchingLayerEnd(from: i)
                            while surfaceCursor < frame.surfaces.count && Int(frame.surfaces[surfaceCursor].beforeInstance) <= matchEnd {
                                surfaceCursor += 1
                            }
                            batchStart = min(instances.count, matchEnd + 1)
                            i = matchEnd + 1
                            continue
                        }
                        scissorStack.append(MTLScissorRect(x: Int(clipped.x), y: Int(clipped.y),
                            width: Int(clipped.z - clipped.x), height: Int(clipped.w - clipped.y)))
                        layerScopeStack.append(.inline(pushedScissor: true))
                    } else {
                        layerScopeStack.append(.inline(pushedScissor: false))
                    }
                    i += 1
                    continue

                case .some(.cached(let rect, let cache)):
                    let additive = inst.layerBlend == .plusLighter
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
                            descriptorID: descriptors?.id(for: scopeIdx), clearIndex: i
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
                    let additive = inst.layerBlend == .plusLighter
                    let scopeAdditive = additive && (breakers.checkingGpu(.plusLighter) {
                        try ensurePlusLighterPipelines()
                    } ?? false)
                    // Shadow stamps certify alpha-mask reuse only. Capture the
                    // sharp color layer afresh at its actual pixel phase.
                    if cache == nil, inst.params.w != layerDropShadowParam,
                       let index = scopeIdx, scopeAdditive == additive,
                       let entry = layersPool.renderedTarget(at: index, stamps: stamps) {
                        let matchEnd = findMatchingLayerEnd(from: i)
                        compositeLayer(source: entry.slot.texture, destRect: rect,
                            contentSize: entry.contentSize, scopeInst: inst,
                            clampSource: additive, radiiOverride: inst.radii,
                            descriptorID: descriptors?.id(for: index),
                                       filterData: frame.filters.layerUniforms(at: UInt32(i), marker: inst), clearIndex: i)
                        batchStart = min(instances.count, matchEnd + 1)
                        i = matchEnd + 1
                        continue
                    }
                    if let index = scopeIdx { layersPool.setRendered(.zero, at: index) }
                    let committedTex = scopeIdx.flatMap { layersPool.targetEntry(at: $0)?.slot.texture }
                    if let layerTex = committedTex {
                        stack.append(
                            TargetScope(
                                texture: layerTex,
                                format: layerTex.pixelFormat,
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
                                scopeIndex: scopeIdx, beginIndex: UInt32(i),
                                descriptorID: descriptors?.id(for: scopeIdx)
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
                    guard var scopeInst = finished.scopeInstance else {
                        i += 1
                        continue
                    }

                    layersPool.recordExtraPass(1)
                    var compositedSource = finished.texture
                    // `El.shader` (params.w == 2) runs ahead of the layer blur (`layers/encode.rs`).
                    var provisionalShader = finished.provisionalShader
                    if scopeInst.params.w == layerShaderParam, finished.cacheNodeId == nil {
                        let pass = layerShaders.encode(
                            frame: frame, beginIndex: finished.beginIndex, source: finished.texture,
                            images: imagePages, missing: missingPage,
                            layerOrigin: finished.origin, contentSize: finished.contentSize,
                            device: device, commandBuffer: commandBuffer, pool: layersPool)
                        provisionalShader = provisionalShader || pass.pending
                        if pass.hidden { scopeInst.fill.w = 0 }
                        if let shaded = pass.texture {
                            frameDraws.addPass()
                            frameDraws.addDraws()
                            compositedSource = shaded
                        }
                    }
                    if provisionalShader { stack[stack.count - 1].provisionalShader = true }
                    var blurResolved = finished.blurSigma <= 0.05
                    if finished.blurSigma > 0.05,
                       let blurPipeline = breakers.checkingGpu(.layerBlur, { try ensureLayerBlurPipeline() }) {
                        if let blurred = blurPipeline.encode(
                            device: device,
                            commandBuffer: commandBuffer,
                            pool: layersPool,
                            source: compositedSource,
                            sigma: finished.blurSigma,
                            additive: finished.additive,
                            logicalSize: finished.contentSize,
                            scopeIndex: finished.scopeIndex
                        ) {
                            if blurred !== compositedSource, compositedSource !== finished.texture {
                                layersPool.recycleTarget(compositedSource)
                            }
                            compositedSource = blurred
                            blurResolved = true
                        }
                    }

                    if let nid = finished.cacheNodeId, let sig = finished.cacheSignature, let sIdx = finished.scopeIndex {
                        if compositedSource !== finished.texture {
                            layersPool.detachInUse(compositedSource)
                            layersPool.updateTargetTexture(at: sIdx, texture: compositedSource)
                            layersPool.recycleTarget(finished.texture)
                        }
                        if !provisionalShader && blurResolved {
                            layersPool.finishCachedLayer(at: sIdx, node: nid, signature: sig)
                        }
                    }

                    let destRect = SIMD4<Float>(
                        finished.origin.x,
                        finished.origin.y,
                        finished.contentSize.x,
                        finished.contentSize.y
                    )
                    if scopeInst.params.w == layerDropShadowParam, let begin = finished.beginIndex,
                       let draw = frame.layerDropShadows.first(where: { $0.layerInstance == begin }) {
                        if !stack[stack.count - 1].cleared {
                            encodeBatch(start: i, end: i, scope: &stack[stack.count - 1])
                        }
                        let parent = stack[stack.count - 1]
                        let parentRect = SIMD4(parent.origin.x, parent.origin.y,
                                               parent.contentSize.x, parent.contentSize.y)
                        let content = shadowAnalysis.content(begin, rendered: destRect).rect
                        let stamp: LayerRenderReuse.Stamp
                        if !provisionalShader, let index = finished.scopeIndex, stamps.indices.contains(index) {
                            stamp = stamps[index]
                        } else { stamp = .zero }
                        do {
                            try drawDropShadow(command: commandBuffer, source: compositedSource, sourceRect: destRect,
                                target: parent.texture, parent: parentRect, parentAdditive: parent.additive,
                                scissor: scissorStack.last ?? nil, marker: scopeInst, globals: globals,
                                draw: draw, content: content, stamp: stamp)
                        } catch { layerEffectError = error }
                        if compositedSource !== finished.texture { layersPool.recycleTarget(compositedSource) }
                        i += 1
                        continue
                    }
                    let data = finished.beginIndex.flatMap { frame.filters.layerUniforms(at: $0, marker: scopeInst) }
                    if scopeInst.params.w == layerScrollFadeBlurParam, let data {
                        do {
                            let blurred = try scrollFadeFirstPass(commandBuffer: commandBuffer, source: compositedSource,
                                                                 marker: scopeInst, rect: destRect, data: data,
                                                                 globals: globals)
                            if compositedSource !== finished.texture { layersPool.recycleTarget(compositedSource) }
                            compositedSource = blurred
                        } catch {
                            blurResolved = false
                            layerEffectError = error
                        }
                    }
                    compositeLayer(
                        source: compositedSource,
                        destRect: destRect,
                        contentSize: finished.contentSize,
                        scopeInst: scopeInst,
                        clampSource: scopeInst.layerBlend == .plusLighter,
                        radiiOverride: (finished.cacheNodeId != nil || (scopeInst.params.w >= 0.5 && scopeInst.params.w < 1.5)) ? .zero : scopeInst.radii,
                        descriptorID: finished.descriptorID, filterData: data,
                        clearIndex: i
                    )
                    if finished.cacheNodeId == nil, scopeInst.params.w != layerDropShadowParam,
                       let index = finished.scopeIndex, !provisionalShader, stamps.indices.contains(index), stamps[index] != .zero,
                       finished.additive == (scopeInst.layerBlend == .plusLighter),
                       blurResolved {
                        if compositedSource !== finished.texture {
                            // Keep the resolved blur, never the unfiltered
                            // intermediate or a pipeline's shared scratch.
                            layersPool.detachInUse(compositedSource)
                            layersPool.updateTargetTexture(at: index, texture: compositedSource)
                            layersPool.recycleTarget(finished.texture)
                        }
                        layersPool.setRendered(stamps[index], at: index)
                    } else if finished.cacheNodeId == nil, compositedSource !== finished.texture {
                        layersPool.recycleTarget(compositedSource)
                    }
                    i += 1
                    continue
                }
            }

            // Reject empty fractional clips before the scissor rounds outward or
            // the two antialiased edges leave a sliver of coverage in a batch.
            guard inst.clip.z > inst.clip.x, inst.clip.w > inst.clip.y else {
                flushPendingUpTo(i)
                batchStart = i + 1
                i += 1
                continue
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

                let mark = i < frame.marks.count && frame.marks[i] != 0 ? frame.marks[i] : effectMark(inst)
                let wantsBackdrop = inst.params.x >= 0.5 && (hook != nil || backdropHook != nil)
                var backdropSnap: MTLTexture?
                if wantsBackdrop && !cur.texture.isFramebufferOnly && cur.texture.storageMode != .memoryless {
                    let vw = max(1, Int(globals.viewport.x))
                    let vh = max(1, Int(globals.viewport.y))
                    backdropUsed = true
                    if let snap = ensureBackdrop(format: cur.format, size: (vw, vh)),
                       backdropCopier.encode(commandBuffer, source: cur.texture, into: snap, origin: cur.origin,
                                             inLayer: cur.isLayer) {
                        backdropSnap = snap
                    }
                }

                var layerOpacity: Float = 1.0
                var layerTurn: Float = 0.0
                if cur.isLayer {
                    for scope in stack where scope.isLayer {
                        if let si = scope.scopeInstance {
                            layerOpacity *= si.fill.w
                            if case let .rotation(angle, _) = si.layerTransform {
                                layerTurn = angle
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
                site.instanceIndex = UInt32(clamping: i)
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
                        frameDraws.addPass()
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
                let cur = stack[stack.count - 1]
                if stack.count == 1, range == nil, rootScissor == nil,
                   frame.width == targetW, frame.height == targetH, blurPacking == nil {
                    blurPacking = BackdropBlurPacking(frame, maxDimension: GpuDeviceLimits.metalTextureDimension(device))
                }
                var layerGlobals = globals
                layerGlobals.projection = cur.projection
                backdropUsed = true
                backdropBlurUsed = true
                let filter = frame.backdropFilters.first { $0.instance == UInt32(i) }
                var filterPipeline: MTLRenderPipelineState?
                if filter != nil {
                    do {
                        filterPipeline = try layerEffectPipeline(format: cur.format, mode: .plusLighter,
                                                                backdrop: true)
                    } catch { layerEffectError = error }
                }
                let prepared = stack.count == 1 ? blurPacking?.record(at: i) : nil
                if backdropReplay != nil && prepared == nil { return .failure(LoopDamageDecline("backdrop blur")) }
                let pass: BackdropBlurPass
                do { pass = try requireBackdropBlur() }
                catch { return .failure(error) }
                pass.encode(
                    device: device,
                    commandBuffer: commandBuffer,
                    source: cur.texture,
                    target: cur.texture,
                    targetFormat: cur.format,
                    instanceIndex: i,
                    instance: inst,
                    instanceBuffer: instanceBuffer,
                    viewport: SIMD2<Float>(Float(cur.texture.width), Float(cur.texture.height)),
                    originOffset: cur.origin,
                    prepared: prepared, cachedEpoch: backdropReplay?.epoch ?? 0,
                    filterPipeline: filterPipeline,
                    snapshot: backdrops.first { $0.active && $0.format == cur.format }.map {
                        BackdropBlurPass.Snapshot(texture: $0.texture, origin: $0.origin, inLayer: cur.isLayer)
                    },
                    scissor: stack.count == 1 ? rootScissor : nil
                ) { encoder in
                    if filterPipeline != nil, let filter {
                        filter.toUniforms().withUnsafeBytes { bytes in
                            encoder.setFragmentBytes(bytes.baseAddress!, length: bytes.count, index: 2)
                        }
                    }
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
        if let layerEffectError { return .failure(layerEffectError) }
        renderedSuccessfully = true
        layersPool.recordImages(in: frame, direct: uploader.directImages.binding)
        if !frame.surfaces.isEmpty {
            surfaceRenderer?.trackSubmission(commandBuffer: commandBuffer)
        }
        return .success(())
    }

    func renderOffscreen(
        _ frame: RenderFrame,
        commandQueue: MTLCommandQueue,
        readbackRegion: MTLRegion? = nil,
        encode: (MTLTexture, MTLCommandBuffer) throws -> Void
    ) throws -> Frame {
        let previous = layersPool.syncElementShaders
        layersPool.syncElementShaders = true
        defer { layersPool.syncElementShaders = previous }
        if let error = selectCache(for: frame) { throw error }
        let targetWidth = max(1, frame.width)
        let targetHeight = max(1, frame.height)
        let pixelFormat: MTLPixelFormat = frame.srgbBlend ? .bgra8Unorm : .bgra8Unorm_srgb
        let texDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: pixelFormat,
            width: targetWidth,
            height: targetHeight,
            mipmapped: false
        )
        texDesc.usage = [.renderTarget, .shaderRead]
        texDesc.storageMode = .shared
        guard let targetTex = device.makeTexture(descriptor: texDesc) else {
            throw MetalRenderer.RendererError.textureAllocationFailed(resource: "Render target", width: targetWidth, height: targetHeight)
        }
        guard let cmdBuf = commandQueue.makeCommandBuffer() else {
            throw MetalRenderer.RendererError.metalUnavailable
        }

        try encode(targetTex, cmdBuf)
        gpuLoss.attach(to: cmdBuf)
        resolveGpuTimer(cmdBuf)
        cmdBuf.commit()
        cmdBuf.waitUntilCompleted()
        if let error = cmdBuf.error { throw error }

        let region = readbackRegion ?? MTLRegionMake2D(0, 0, targetWidth, targetHeight)
        let w = region.size.width, h = region.size.height
        guard w > 0, h > 0, region.origin.x >= 0, region.origin.y >= 0,
              region.origin.x <= targetWidth - w, region.origin.y <= targetHeight - h,
              region.origin.z == 0, region.size.depth == 1 else {
            throw MetalRenderer.RendererError.textureAllocationFailed(resource: "Readback region", width: w, height: h)
        }
        var bgra = Array<UInt8>(repeating: 0, count: w * h * 4)
        targetTex.getBytes(&bgra, bytesPerRow: w * 4, from: region, mipmapLevel: 0)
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

/// Multi-window AppKit hosts erase State at the delivery boundary. A quiet
/// comparison can keep passive canvas data unchanged until a draw is certain.
protocol QuietShapeRuntime: AnyObject {
    var canHoldPassiveShapes: Bool { get }
    func holdPassiveShapes(_ body: () -> RenderFrame) -> RenderFrame
    func promotePassiveShapes(_ renderer: MetalRenderer) -> RenderFrame?
    func latchPostAcquireLive(_ renderer: MetalRenderer) -> RenderFrame?
}

extension Runtime: QuietShapeRuntime {
    func holdPassiveShapes(_ body: () -> RenderFrame) -> RenderFrame {
        withPassiveShapeMode(.hold, body)
    }

    func promotePassiveShapes(_ renderer: MetalRenderer) -> RenderFrame? {
        renderer.withFrameOutlines(self) {
            repaintDirtyVersionedShapes() ? versionedShapeFrame : nil
        }
    }

    func latchPostAcquireLive(_ renderer: MetalRenderer) -> RenderFrame? {
        guard livePending else { return nil }
        return renderer.withFrameOutlines(self) { latchPostAcquireLive() }
    }
}

extension MetalRenderer {
    /// Builds a frame using the cached layer textures available on this renderer.
    public func frame<State>(_ runtime: Runtime<State>, at time: Double) -> RenderFrame {
        frame(runtime, at: time, asynchronousSubtrees: false)
    }

    internal func frame<State>(_ runtime: Runtime<State>, at time: Double, asynchronousSubtrees: Bool) -> RenderFrame {
        let result = withFrameOutlines(runtime) { runtime.renderFrame(at: time, gpuSubtrees: true) }
        submitSubtreeCaptures(runtime, wait: !asynchronousSubtrees)
        return result
    }

    internal func withFrameOutlines<State, T>(_ runtime: Runtime<State>, _ body: () -> T) -> T {
        trimUnfocusedResources()
        setFrameWake(runtime.waker)
        runtime.setImageGpuDeviceKey(imageUploadGuard?.deviceKey)
        setSyncElementShaders(runtime.hasPendingFrameCaptures || runtime.hasPendingSubtreeCaptures)
        if !runtime.sharedWindowSettings.prewarm.isEmpty { setPrewarmEffects(runtime.sharedWindowSettings.prewarm) }
        renderEngine.selectLayerStorage(srgbBlend: runtime.srgbBlend)
        runtime.syncPrewarmShaders(self)
        _ = runtime.syncShaderStatusesFrom(syncElementShaderStatuses)
        defer {
            if runtime.hasPendingShaderPrewarm { runtime.syncPrewarmShaders(self) }
            // The view may have started watching a spec during this commit.
            if runtime.syncShaderStatusesFrom(syncElementShaderStatuses) { runtime.waker.wake() }
        }
        renderEngine.layersPool.registerTracker(runtime.residentCacheTracker)
        let atlas = runtime.textSystem.glyphAtlas
        attachText(atlas)
        if !retainCPUForHandover {
            atlas.releaseCPUPages()
            atlas.prepareGPUOutlines()
        }
        let previousDeferred = atlas.defersOutlineMasks
        atlas.defersOutlineMasks = !retainCPUForHandover
        defer { atlas.defersOutlineMasks = previousDeferred }
        let previous = runtime.textSystem.outlineRendererSupport
        let format = renderEngine.hasExplicitFormat ? renderEngine.currentFormat :
            (runtime.srgbBlend ? MTLPixelFormat.bgra8Unorm : .bgra8Unorm_srgb)
        runtime.textSystem.outlineRendererSupport = { [unowned self] lcd in
            if self.retainCPUForHandover { return (false, false) }
            let active = self.renderEngine.outlineText.installed
            let joining = lcd && self.renderEngine.outlineText.subpixelPending(for: format)
            let ready = self.renderEngine.outlineSupport(format: format, lcd: lcd)
            if !active { self.attachText(atlas) }
            if (!active && ready.outlines) || (joining && ready.lcd) {
                self.invalidatePoseBindings()
                if !active { self.renderEngine.uploader.forgetInstances() }
                self.invalidateDamage()
            }
            return ready
        }
        defer { runtime.textSystem.outlineRendererSupport = previous }
        return body()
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
        let encoded = encodeUI(frame: frame, into: drawable.texture, commandBuffer: cmdBuf,
                               hook: hook, backdropHook: backdropHook, automaticDamage: true)
        if case .failure = encoded { return encoded }
        renderEngine.gpuLoss.attach(to: cmdBuf)
        renderEngine.warmAfterPresentation(cmdBuf)
        resolveGpuTimer(cmdBuf)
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
        backdropHook: EffectBackdropHook? = nil,
        automaticDamage: Bool = false
    ) -> Result<Void, Error> {
        if renderEngine.preparedDefaultUI.isPrepared {
            // Reject a changed target before any retained pixels are copied.
            // The actual encoder consumes the receipt after selecting its cache.
            var probe = renderEngine.preparedDefaultUI
            let decision = probe.take(sequence: renderEngine.uploader.prepareSequence,
                viewport: SIMD2(target.width, target.height), frame: frame,
                paint: frame.instanceStream?.paint, shadowMatches: renderEngine.holdsUIShadow(frame))
            if decision == .targetMismatch {
                disarmDamage()
                renderEngine.endAutomaticDamage()
            }
            if decision != .ready || hook != nil || backdropHook != nil { renderEngine.preparedDefaultUI.clear() }
        }
        renderEngine.selectLayerStorage(surface: target.pixelFormat, srgbBlend: frame.srgbBlend)
        guard let frame = ordinaryFrameAfterPose(frame, encode: {
            hook == nil && backdropHook == nil &&
                encodeStagedPose(frame: frame, target: target, command: commandBuffer)
        }) else {
            renderEngine.endAutomaticDamage()
            return .success(())
        }
        let sr = acquireSurfaceRenderer(frame.surfaces, pixelFormat: target.pixelFormat)
        let prior = renderEngine.preparedSurfaceRenderer
        defer { renderEngine.preparedSurfaceRenderer = prior }
        if automaticDamage, backdropHook == nil, !renderEngine.isDamageArmed,
           hook == nil || renderEngine.armedForCompositor {
            var surfaces = PreparedSurfaceDamage.none
            if let sr {
                sr.srgbBlend = frame.srgbBlend
                let size = (UInt32(clamping: target.width), UInt32(clamping: target.height))
                if case let .failure(error) = sr.prepare(draws: frame.surfaces, viewport: size,
                                                         commandBuffer: commandBuffer) {
                    renderEngine.endAutomaticDamage()
                    return .failure(error)
                }
                renderEngine.preparedSurfaceRenderer = sr
                surfaces = PreparedSurfaceDamage.prepare(
                    instances: frame.instances, size: size,
                    before: (0..<sr.count).map { sr.beforeInstance(at: $0) }, source: sr)
            }
            renderEngine.armAutomaticDamage(frame: frame, target: target, compositedEffects: hook != nil,
                                            surfaces: surfaces, source: sr)
        } else {
            renderEngine.endAutomaticDamage()
        }
        if hook == nil && backdropHook == nil && renderEngine.isDamageArmed {
            if renderEngine.drawArmed(frame: frame, into: target, commandBuffer: commandBuffer,
                                      surfaceRenderer: sr) {
                sr?.markFrameCommitted()
                return .success(())
            }
        } else if let hook, backdropHook == nil, renderEngine.isDamageArmed, renderEngine.armedForCompositor {
            // An opted-in compositor's `drawUI(withEffects:)` redraws only the armed rectangles (`73a372dd6`).
            if renderEngine.drawArmed(frame: frame, into: target, commandBuffer: commandBuffer,
                                      surfaceRenderer: sr, hook: hook, clear: frame.clearColor) {
                sr?.markFrameCommitted()
                return .success(())
            }
        }
        renderEngine.damageLock.lock()
        renderEngine.damage.presented = nil
        if renderEngine.damage.drawn == nil { renderEngine.damage.recordedMiss = false }
        renderEngine.damage.automaticPlan.reset()
        renderEngine.damage.automaticGeneration = nil
        renderEngine.damage.missed()
        renderEngine.damageLock.unlock()
        let result = renderEngine.draw(
            frame: frame, into: target, commandBuffer: commandBuffer, surfaceRenderer: sr,
            hook: hook, backdropHook: backdropHook, defaultUI: true
        )
        if case .success = result { sr?.markFrameCommitted() }
        return result
    }

    /// Encodes a `RenderFrame` into `target` without committing (matches `render::Renderer::draw_range`).
    @discardableResult
    public func drawRange(
        frame: RenderFrame,
        into target: MTLTexture,
        commandBuffer: MTLCommandBuffer,
        range: Range<Int>? = nil
    ) -> Result<Void, Error> {
        if gpuPose.armed != nil || gpuPose.staged != nil { disarmPose() }
        let sr = acquireSurfaceRenderer(frame.surfaces, pixelFormat: target.pixelFormat)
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
        if gpuPose.armed != nil || gpuPose.staged != nil { disarmPose() }
        let sr = acquireSurfaceRenderer(frame.surfaces, pixelFormat: target.pixelFormat)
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
        if gpuPose.armed != nil || gpuPose.staged != nil { disarmPose() }
        let sr = acquireSurfaceRenderer(frame.surfaces, pixelFormat: target.pixelFormat)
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

    #if os(macOS)
    /// Re-render an ordinary frame once, then read only the visible source
    /// rectangle. A retained pose submission belongs to the display callback
    /// and must not be consumed by an auxiliary offscreen render.
    internal func dragSnapshot(_ start: DragOutStart, frame: RenderFrame?, scale: Float) -> DragImage? {
        guard start.item.dragImage == nil, let frame, gpuPose.staged == nil, gpuPose.armed == nil,
              let width = UInt32(exactly: frame.width), let height = UInt32(exactly: frame.height),
              let crop = DragImage.snapshotCrop(rect: start.rect, scale: scale, size: (width, height)),
              UInt64(crop[2]) * UInt64(crop[3]) <= 16 * 1024 * 1024 else { return nil }
        let region = MTLRegionMake2D(Int(crop[0]), Int(crop[1]), Int(crop[2]), Int(crop[3]))
        guard let pixels = try? renderEngine.renderOffscreen(
            frame, commandQueue: commandQueue, readbackRegion: region, encode: { target, commands in
                try encodeUI(frame: frame, into: target, commandBuffer: commands).get()
            }
        ) else { return nil }
        return DragImage(width: crop[2], height: crop[3], rgba: Data(pixels.rgba))
            .size(Float(crop[2]) / scale, Float(crop[3]) / scale)
            .at(.init(Float(crop[0]) / scale, Float(crop[1]) / scale))
    }
    #endif

    // MARK: - GPU Springs, Cache Budget & `#819` Give-Back

    public func withSprings(nodes: [GPUSpringNode], ids: [UInt32], timeSeconds: Double = 0) {
        disarmPose()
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

    /// Prefer an integer texture-load draw over a texture copy on Metal.
    /// Non-sampleable layers continue using the copy encoder.
    public func setPreferBackdropBlit(_ enabled: Bool) {
        renderEngine.backdropCopier.preferBlit = enabled
        renderEngine.backdropBlur?.copier.preferBlit = enabled
    }

    @discardableResult
    public func prepare(frame: RenderFrame, viewport: (Int, Int)) -> Result<Void, Error> {
        // Defer the static upload to arm. A pose tick is independent of the
        // ordinary frame's instance stream and must leave its bindings alone.
        if gpuPose.staged != nil { return .success(()) }
        if gpuPose.armed != nil { disarmPose() }
        return renderEngine.prepare(frame: frame, viewport: viewport)
    }

    public var layerPrecision: LayerPrecision { renderEngine.layerPrecision }
    public var layerFormat: GpuTextureFormat { MetalLayerFormat.asGpu(renderEngine.layersPool.layerFormat) }
    public var layerCacheBudget: UInt64 { UInt64(renderEngine.layersPool.cacheBudgetBytes) }

    public func setLayerPrecision(_ precision: LayerPrecision) {
        if layerPrecision != precision { disarmPose() }
        renderEngine.setLayerPrecision(precision)
    }

    /// Additional HDR render targets require float layers even when the
    /// primary frame is submitted to an SDR drawable.
    public func addFormat(_ format: MTLPixelFormat) {
        let prior = layerFormat
        renderEngine.addFormat(format)
        if prior != layerFormat { disarmPose() }
    }

    internal func matchWindowLayers(wide: Bool = false) {
        let prior = layerFormat
        renderEngine.matchWindowLayers(wide: wide)
        if prior != layerFormat { disarmPose() }
    }

    public func setFormat(_ format: MTLPixelFormat) {
        if let current = metalPose?.format, current != format { disarmPose() }
        renderEngine.setFormat(format)
    }

    /// Retain compiled pipeline states and cached built-ins during an active trim.
    public func dropShaderModules() {
        ShaderLibraryCache.dropModules(device: device, releaseBinaries: false)
    }

    /// Release both source and binary library handles for a parked device.
    public func releasePipelineCache() {
        ShaderLibraryCache.dropModules(device: device, releaseBinaries: true)
    }

    func giveBackForWindowRest(all: Bool) {
        scaledRenderer = nil
        releasePipelineCache()
        if all { disarmPose() }
        renderEngine.layersPool.giveBackForWindowRest(all: all)
        renderEngine.layersPreparedState = nil
        renderEngine.restBackdrops(all: all)
        renderEngine.releaseDamageRetained()
        if all {
            // A busy shared command queue must never stall the main event
            // loop. Keep only live upload allocations until their readers end.
            renderEngine.resetDrawnFrameBuffersForGiveBack()
            renderEngine.uploader.resetImagePages()
            renderEngine.uploader.trimUploads()
            renderEngine.maskFill.forget()
            renderEngine.outlineText.giveBack()
        } else {
            if !renderEngine.gpuLoss.isLostOrTerminalFailed, renderEngine.uploader.demoteQuietUploads(at: nil) {
                disarmPose()
                renderEngine.invalidateDamage()
            }
        }
    }

    /// `#819` GPU memory give-back on window rest / occlusion.
    public func giveBack(all: Bool = false, residentCaches: Bool = false) {
        giveBack(all: all, residentCaches: residentCaches, keepingImages: false)
    }

    func giveBack(all: Bool, residentCaches: Bool, keepingImages: Bool) {
        releasePipelineCache()
        if all { disarmPose() }
        renderEngine.layersPool.giveBack(all: all, residentCaches: residentCaches)
        renderEngine.layersPreparedState = nil
        renderEngine.restBackdrops(all: all)
        if all { renderEngine.extraFormats.removeAll() }
        renderEngine.releaseDamageRetained()
        if all {
            renderEngine.resetDrawnFrameBuffersForGiveBack()
            if !keepingImages { renderEngine.uploader.resetImagePages() }
            renderEngine.uploader.trimUploads()
            renderEngine.maskFill.forget()
            renderEngine.outlineText.giveBack()
        } else {
            if !renderEngine.gpuLoss.isLostOrTerminalFailed, renderEngine.uploader.demoteQuietUploads(at: nil) {
                disarmPose()
                renderEngine.invalidateDamage()
            }
        }
    }

    public func uploadFastPathSnapshot() -> UploadFastPathSnapshot? {
        renderEngine.uploader.uploadStats.snapshot(device: deviceKey.rawValue)
    }

    public func setStrictUploadPrefixCheck(_ strict: Bool) {
        renderEngine.uploader.uploadStats.strictCheck = strict
    }

    public func resetUploadPrefixStats() {
        renderEngine.uploader.uploadStats.reset()
    }

    public func takeUploadPrefixStats() -> UploadFastPathSnapshot {
        defer { resetUploadPrefixStats() }
        return renderEngine.uploader.uploadStats.snapshot(device: deviceKey.rawValue)
    }

    public func lastInstances() -> [RenderInstance]? { renderEngine.uploader.lastInstances() }
    public func heldInstances(paint: UInt64, length: Int) -> [RenderInstance]? {
        renderEngine.uploader.heldInstances(paint: paint, length: length)
    }

    public func trimUploads() {
        guard !renderEngine.gpuLoss.isLostOrTerminalFailed else { return }
        let generation = renderEngine.uploader.bindingGeneration
        renderEngine.uploader.trimUploads()
        if generation != renderEngine.uploader.bindingGeneration {
            disarmPose()
            renderEngine.invalidateDamage()
        }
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
        if let warmed = WarmGpuCoordinator.shared.surfaceGpu(), warmed.isAlive {
            if preferredDevice == nil || warmed.device.registryID == preferredDevice?.registryID {
                if let renderer = warmed.takeRenderer() { return renderer }
                return try makeOnAvailableAdapter(warmed: warmed, presented: true)
            }
            // Mismatched display GPU: drop `warmed` so prewarmed handles observe `isLost == true`.
        }
        return try makeWindowRenderer(device: preferredDevice, preferred: true)
    }

    static func makeWindowRenderer(device: MTLDevice? = nil, preferred: Bool = false) throws -> MetalRenderer {
        GpuEvents.starting()
        let renderer: MetalRenderer
        if let device, !preferred {
            renderer = try MetalRenderer(device: device)
        } else {
            renderer = try makeOnAvailableAdapter(preferredDevice: device, presented: true)
        }
        GpuEvents.recordReady(backend: .metal)
        return renderer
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
        guard gpuPose.staged == nil else { return }
        renderEngine.armDamage(rects: rects, clear: clear, size: size, format: format, copyDst: copyDst)
    }

    /// Arms an explicit retained redraw and limits its draw calls to
    /// painter-order spans covering the submitted scissors.
    public func armDamageCulled(
        instances: [RenderInstance], rects: [SIMD4<UInt32>], clear: SIMD4<Float>,
        size: (UInt32, UInt32), format: MTLPixelFormat, copyDst: Bool
    ) {
        renderEngine.armDamageCulled(instances: instances, rects: rects, clear: clear,
                                     size: size, format: format, copyDst: copyDst)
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
            surfaceRenderer: acquireSurfaceRenderer(frame.surfaces, pixelFormat: target.pixelFormat)
        )
    }

    /// Whether a loop or cycle can leave every cached layer untouched.
    public func cycleLeavesLayers() -> Bool {
        renderEngine.cycleLeavesLayers()
    }

    /// Cancel the pending update without recording a failed presentation.
    public func disarmDamage() {
        renderEngine.damageLock.withLock { renderEngine.damage.disarm() }
    }

    /// A full compositor redraw can still present a patch when the only
    /// out-of-place operation is an unchanged, entirely covered effect.
    public func canPresentWholeAsPartial(frame: RenderFrame, present: [SIMD4<Int32>],
                                         size: (UInt32, UInt32)) -> Bool {
        renderEngine.canPresentWholeAsPartial(frame: frame, present: present, size: size)
    }

    /// Retain the actual top-left XYWH presentation through damageDrawn(),
    /// including allocation or copy fallback to a whole frame (nil).
    public func presentedDamageRects() -> [SIMD4<UInt32>]? {
        renderEngine.damageLock.lock()
        defer { renderEngine.damageLock.unlock() }
        return renderEngine.damage.presented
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
            surfaceRenderer: acquireSurfaceRenderer(frame.surfaces, pixelFormat: target.pixelFormat),
            hook: hook,
            clear: clear
        )
    }

    /// Drops retained damage textures and cached pipelines (`Renderer::invalidate_damage`).
    public func invalidateDamage() {
        renderEngine.invalidateDamage()
    }

    internal var lastDamageRestore: DamageRestorePath? {
        renderEngine.damageLock.withLock { renderEngine.damage.lastRestore }
    }

    public func retainedDamageResidency() -> (bytes: UInt64, current: Bool)? {
        renderEngine.damageLock.withLock {
            guard let target = renderEngine.damage.retained,
                  let spec = renderEngine.damage.policy.allocated else { return nil }
            return (spec.logicalBytes * (target.scrollBack == nil ? 1 : 2), target.current)
        }
    }

    @discardableResult
    public func trimDamageIdle() -> Bool {
        renderEngine.releaseDamageRetained()
    }

    @discardableResult
    public func trimDamageActive() -> Bool {
        let engine = renderEngine
        let retired: RenderFrameEngine.RetainedDamageTarget? = engine.damageLock.withLock {
            guard engine.damage.armed.isEmpty, let prior = engine.damage.retained else { return nil }
            engine.damage.policy.step(.activeTrim)
            guard engine.damage.policy.allocated == nil else { return nil }
            engine.damage.clearRetained()
            return prior
        }
        if retired != nil { engine.loopPixelCheck?.release() }
        return retired != nil
    }

    public func trimDamageUnused() {
        renderEngine.damageLock.withLock { renderEngine.damage.trimUnused() }
    }

    public func clearDamageLoopUnits() {
        renderEngine.damageLock.withLock {
            renderEngine.damage.cull.clear()
            renderEngine.damage.syncGauge()
        }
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

    func cycleLeavesLayers() -> Bool {
        damageLock.withLock {
            guard damage.looped, !damage.armed.isEmpty, let table = damage.runs,
                  !table.runs.isEmpty, !table.layersReached else { return false }
            return damage.retained?.current == true
        }
    }

    func canPresentWholeAsPartial(frame: RenderFrame, present: [SIMD4<Int32>],
                                  size: (UInt32, UInt32)) -> Bool {
        guard damageLock.withLock({
            damage.slots == .unchanged && damage.drawn == .failure(LoopDamageDecline("effect")) &&
                damage.baseline.canPresentPartial && damage.inPlace
        }), Self.inPlaceBesidesEffects(frame) else { return false }
        let slots = frame.instances.enumerated().compactMap { index, item in
            item.primitiveKind == .effect ? (index, item) : nil
        }
        return DamageCull.backdropEffectsFitPresent(slots, rects: present, size: size)
    }

    static func inPlaceBesidesEffects(_ frame: RenderFrame) -> Bool {
        guard frame.surfaces.isEmpty, frame.elementShaders.isEmpty, frame.filters.isEmpty else { return false }
        for item in frame.instances {
            if item.primitiveKind == .backdropBlur { return false }
            if item.primitiveKind == .layer &&
                (item.layerTransform != nil || layerBlurSigma(item.params.z) > 0) { return false }
        }
        return true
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
        damage.syncGauge()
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

    @discardableResult
    func releaseDamageRetained() -> Bool {
        let oldRetained: RetainedDamageTarget?
        let oldRuns: SharedDamageRuns?
        damageLock.lock()
        oldRetained = damage.retained
        oldRuns = damage.runs
        damage.clearRetained()
        damageLock.unlock()
        loopPixelCheck?.release()
        withExtendedLifetime(oldRuns) {}
        return oldRetained != nil
    }

    private func makeDamageState(name: String, source: String, format: MTLPixelFormat) -> MTLRenderPipelineState? {
        let vertex = name + "_vs", fragment = name + "_fs"
        return try? ShaderLibraryCache.makeState(
            named: name, source: source, requiredFunction: vertex, on: device, variant: format
        ) { library, _ in
            guard let vs = library.makeFunction(name: vertex), let fs = library.makeFunction(name: fragment) else {
                throw MetalRenderer.RendererError.shaderCompileFailed("Missing damage functions in " + name)
            }
            let desc = MTLRenderPipelineDescriptor()
            desc.vertexFunction = vs
            desc.fragmentFunction = fs
            desc.colorAttachments[0].pixelFormat = format
            desc.colorAttachments[0].isBlendingEnabled = false
            return try device.makeRenderPipelineState(descriptor: desc)
        }
    }

    private func makeDamageClearPipeline(format: MTLPixelFormat) -> DamageClearPipeline? {
        guard let state = makeDamageState(name: "damage_clear", source: RenderShaders.damageClearMSL,
                                          format: format) else { return nil }
        return DamageClearPipeline(pipeline: state, format: format)
    }

    private func makeDamageBlitPipeline(format: MTLPixelFormat) -> DamageBlitPipeline? {
        let sampDesc = MTLSamplerDescriptor()
        sampDesc.minFilter = .nearest
        sampDesc.magFilter = .nearest
        sampDesc.sAddressMode = .clampToEdge
        sampDesc.tAddressMode = .clampToEdge
        guard let pso = makeDamageState(name: "damage_blit", source: RenderShaders.damageBlitMSL,
                                        format: format),
              let samp = device.makeSamplerState(descriptor: sampDesc) else { return nil }
        return DamageBlitPipeline(pipeline: pso, sampler: samp, format: format)
    }

    func endAutomaticDamage() {
        damageLock.withLock {
            if damage.automaticGeneration != nil {
                damage.retained?.current = false
                damage.automaticGeneration = nil
                damage.automaticPlan.reset()
                damage.replay = nil
                damage.manualHistory = nil
                damage.presented = nil
            }
        }
    }

    /// A retained texture belongs to one concrete uploader generation. A
    /// command on another target, a rest trim or a pose must reseed it before
    /// any scissored update can reuse those pixels.
    private func damageShaderStatus(_ hash: UInt64) -> ShaderStatus {
        layersPool.shaderCache(on: device)?.compiler.shaderStatusByHash(
            hash, format: UInt64(layersPool.layerFormat.rawValue)) ?? .pending
    }

    func armAutomaticDamage(frame: RenderFrame, target: MTLTexture, compositedEffects: Bool = false,
                            surfaces: PreparedSurfaceDamage = .none,
                            source: (any NativeSurfaceDamageSource)? = nil) {
        guard let stream = frame.instanceStream, springBindings == nil,
              target.sampleCount == 1, target.width == frame.width, target.height == frame.height,
              ShaderSourceRegistry.shared.override(named: "shader") == nil,
              ShaderSourceRegistry.shared.override(named: "extended_paint") == nil else {
            endAutomaticDamage()
            return
        }
        let size = (UInt32(clamping: target.width), UInt32(clamping: target.height))
        let flat = !InstanceBytes.hasLayerOrEffect(frame.instances[...])
        let packing = flat ? nil : BackdropBlurPacking(frame, maxDimension: GpuDeviceLimits.metalTextureDimension(device))
        var selectedRuns: SharedDamageRuns?
        var scroll: ScrollBlit?
        let allowScroll = !target.isFramebufferOnly && !compositedEffects && scrollBlitFits(size, target.pixelFormat)
        var replay: BackdropReplay?
        let rects: [SIMD4<UInt32>]? = damageLock.withLock {
            let previous = damage.automaticGeneration.flatMap { uploader.lastInstances(generation: $0) }
            let offerScroll = allowScroll && damage.slots == .off
            guard let request = damage.automaticPlan.plan(frame, previous: previous, flat: flat, skipPrefix: 0,
                                                          swap: UInt64(target.pixelFormat.rawValue),
                                                          spatial: true, packing: packing,
                                                          pyramid: backdropEpoch,
                                                          unchangedEffects: compositedEffects,
                                                          allowScroll: offerScroll,
                                                          surfaceDamage: surfaces, surfaceSource: source,
                                                          shaderStatus: frame.elementShaders.isEmpty ? nil : damageShaderStatus) else { return nil }
            damage.manualHistory = nil
            damage.automaticGeneration = stream.generation
            damage.heldInstances = []
            damage.heldPaint = nil
            if compositedEffects, damage.slots != .unchanged, !flat,
               frame.instances.contains(where: { $0.params.y == KIND_EFFECT }) {
                damage.retained?.current = false
                return [SIMD4(0, 0, size.0, size.1)]
            }
            switch request.plan {
            case .all(let why):
                frameGpuTelemetry?.wholeReason = why
                damage.retained?.current = false
                return [SIMD4(0, 0, size.0, size.1)]
            case let .scrollBlit(blit, draw, _):
                selectedRuns = request.replaySurfaces ? nil : request.runs
                scroll = blit
                return draw
            case let .part(draw, _):
                frameGpuTelemetry?.syntheticPresent = request.syntheticPresent
                selectedRuns = request.replaySurfaces ? nil : request.runs
                if request.replayEpoch != 0, let packing {
                    replay = BackdropReplay(packing: packing, epoch: request.replayEpoch)
                }
                return draw
            }
        }
        if let rects {
            armDamage(rects: rects, clear: frame.clearColor, size: size, format: target.pixelFormat,
                      copyDst: false, automatic: true, scroll: scroll != nil)
            if let scroll, !armScrollCopy(scroll) {
                damageLock.withLock { damage.missed() }
                endAutomaticDamage()
                return
            }
            if let selectedRuns {
                damageLock.withLock {
                    if !damage.armed.isEmpty {
                        damage.runs = selectedRuns
                        damage.replay = replay
                    }
                }
            }
        } else {
            endAutomaticDamage()
        }
    }

    func armDamage(
        rects: [SIMD4<UInt32>],
        clear: SIMD4<Float>,
        size: (UInt32, UInt32),
        format: MTLPixelFormat,
        copyDst: Bool,
        automatic: Bool = false,
        scroll: Bool = false
    ) {
        if !automatic { endAutomaticDamage() }
        damageLock.withLock {
            damage.baseline.beginFrame()
            damage.inPlace = false
            damage.recordedMiss = false
            damage.scroll = nil
            damage.lastScroll = nil
        }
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

        // Restoring via an exact-texel render pass avoids the large transient
        // AGX allocations caused by opening a blit encoder to the drawable.
        let copyDst = RetainedDamagePolicy.restoreViaCopy(copyDestination: copyDst, metal: true)
        let bpp = RetainedDamageSpec.pixelBytes(format)
        let spec = RetainedDamageSpec(size: SIMD2(size.0, size.1), format: UInt64(format.rawValue),
                                      viewFormat: UInt64(format.rawValue), bytesPerPixel: bpp, needsBlit: !copyDst)
        var clamped: [SIMD4<UInt32>] = []
        clamped.reserveCapacity(min(rects.count, FrameDamage.maxRects))
        for r in rects.prefix(FrameDamage.maxRects) {
            let x = min(r.x, size.0)
            let y = min(r.y, size.1)
            let w = min(r.z, size.0 - x)
            let h = min(r.w, size.1 - y)
            if w > 0 && h > 0 { clamped.append(SIMD4(x, y, w, h)) }
        }
        let area = RetainedDamagePolicy.armedPixels(clamped, size: spec.size)
        // The Swift explicit loop API can enter immediately after an ordinary
        // full UI draw. Count that matching draw as the first priming sample.
        damageLock.lock()
        damage.armed = []
        damage.direct = nil
        damage.replay = nil
        damage.runs = nil
        guard area > 0 else {
            damage.drawn = .failure(LoopDamageDecline("empty"))
            damageLock.unlock()
            return
        }
        if !automatic && damage.policy == .cold && lastViewportSize == (Int(size.0), Int(size.1)) &&
            !damage.admission.gates(bytes: spec.logicalBytes) {
            damage.policy = .primed(spec)
        }
        let admission = damage.admission
        let action = damage.policy.step(scroll ? .armScroll(spec) : .arm(spec, pixels: area), policy: admission)
        if action == .primeDirect || action == .none {
            let retired = damage.policy.allocated == nil ? damage.retained : nil
            if retired != nil { damage.retained = nil }
            damage.direct = spec
            damage.armed = clamped
            damage.clear = clear
            damage.drawn = nil
            damage.looped = false
            damageLock.unlock()
            withExtendedLifetime(retired) {}
            return
        }
        // Pipeline and texture allocation never holds the submission lock.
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
                builtRetained = RetainedDamageTarget(texture: tex, format: format, current: false, lastPartialFrame: layersPool.frameNumber)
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

        if needRetained { damage.policy.install(spec) }
        damage.armed = clamped
        damage.replay = nil
        damage.runs = nil
        damage.clear = clear
        damage.copyDst = copyDst
        damage.drawn = nil
        damage.looped = false
        damageLock.unlock()
        _ = droppedRetained
    }

    private func buildCulledRuns(
        instances: [RenderInstance],
        rects: [SIMD4<Int32>],
        size: (UInt32, UInt32),
        always: [UInt32] = []
    ) -> SharedDamageRuns? {
        damageLock.withLock {
            try? damage.cull.cull(instances, size: size, rects: rects, always: always)
        }
    }

    func armDamageCulled(
        instances: [RenderInstance], rects: [SIMD4<UInt32>], clear: SIMD4<Float>,
        size: (UInt32, UInt32), format: MTLPixelFormat, copyDst: Bool, scroll: Bool = false
    ) {
        armDamage(rects: rects, clear: clear, size: size, format: format, copyDst: copyDst, scroll: scroll)
        damageLock.withLock {
            guard !damage.armed.isEmpty else { return }
            let edges = damage.armed.map(DamageCull.edges)
            let culled = try? damage.cull.cull(instances, size: size, rects: edges)
            damage.runs = culled
            damage.syncGauge()
        }
    }

    private func rejectPatchedSlots(_ slots: [UInt32], in instances: [RenderInstance],
                                    previous: [RenderInstance]?, size: (UInt32, UInt32),
                                    rects: [SIMD4<Int32>]) -> LoopDamageDecline? {
        if let history = damageLock.withLock({ damage.manualHistory }) {
            if let reason = history.rejectSlots(slots, instances: instances, held: previous, rects: rects,
                                                physicalEpoch: backdropEpoch) {
                return LoopDamageDecline(reason)
            }
        } else if InstanceBytes.hasLayerOrEffect(instances[...]) {
            let frame = RenderFrame(width: Int(size.0), height: Int(size.1), instances: instances)
            let current = DamageHazards(frame: frame, packing: nil, unchangedEffects: damageSlots == .unchanged)
            if let reason = current.checkSlots(slots, current: instances, previous: previous) {
                return LoopDamageDecline(reason)
            }
        }
        return nil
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

        guard let previous = held ?? uploader.heldInstances(paint: paint, length: instances.count) else {
            return .failure(LoopDamageDecline("buffer"))
        }
        var changed: [UInt32] = []
        for raw in patched {
            guard let index = Int(exactly: raw), instances.indices.contains(index) else {
                return .failure(LoopDamageDecline("index"))
            }
            guard !FrameDamage.instancesBitEqual(previous[index], instances[index]) else { continue }
            changed.append(raw)
        }
        let bounds = (0..<(changed.count * 2)).lazy.map { i in
            DamageCull.patchedBounds(i.isMultiple(of: 2) ? previous : instances,
                                     at: Int(changed[i / 2]), size: size)
        }
        var presentRects = DamageCull.gather(bounds, size: size)
        if presentRects.isEmpty {
            frameGpuTelemetry?.syntheticPresent = true
            presentRects = [SIMD4(0, 0, 1, 1)]
        }
        let drawRects = presentRects.map(DamageCull.xywh)
        if let why = rejectPatchedSlots(changed, in: instances, previous: previous, size: size, rects: presentRects) {
            return .failure(why)
        }
        guard let runs = buildCulledRuns(instances: instances, rects: presentRects, size: size,
                                        always: changed.sorted()) else {
            return .failure(LoopDamageDecline("open layer"))
        }

        armDamage(rects: drawRects, clear: clear, size: size, format: format, copyDst: copyDst)
        damageLock.lock()
        let armedOk = !damage.armed.isEmpty
        if armedOk {
            damage.runs = runs
            damage.looped = true
            damage.heldPaint = paint
            damage.heldInstances = instances
            damage.syncGauge()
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
        if indices.contains(where: { instances.indices.contains(Int($0)) && instances[Int($0)].primitiveKind == .layer }) {
            // A cycle can cross the opaque-to-faded threshold without moving
            // a vertex. Its old inline runs no longer describe the new scope.
            damage.cycleCacheKey = nil
            damage.cycleCacheValue = nil
            cached = nil
        } else if let key = damage.cycleCacheKey,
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
            for raw in indices {
                guard let index = Int(exactly: raw), instances.indices.contains(index) else {
                    return .failure(LoopDamageDecline("index"))
                }
            }
            let gathered = DamageCull.gather(indices.lazy.map {
                DamageCull.patchedBounds(instances, at: Int($0), size: size)
            }, size: size)
            guard !gathered.isEmpty else { return .failure(LoopDamageDecline("empty")) }
            drawRects = gathered.map(DamageCull.xywh)
            guard let built = buildCulledRuns(instances: instances, rects: gathered, size: size) else {
                return .failure(LoopDamageDecline("open layer"))
            }
            runs = built
            damageLock.lock()
            damage.cycleCacheKey = (paint, size.0, size.1, indices)
            damage.cycleCacheValue = (drawRects, runs)
            damageLock.unlock()
        }

        let presentRects = drawRects.map(DamageCull.edges)
        if let why = rejectPatchedSlots(indices, in: instances, previous: nil, size: size, rects: presentRects) {
            return .failure(why)
        }
        armDamage(rects: drawRects, clear: clear, size: size, format: format, copyDst: copyDst)
        damageLock.lock()
        let armedOk = !damage.armed.isEmpty
        if armedOk {
            damage.runs = runs
            damage.looped = true
            damage.heldPaint = paint
            damage.heldInstances = instances
            damage.syncGauge()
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
        frame.pinImagesForSubmit(commandBuffer)
        damageLock.lock()
        let rects = damage.armed
        var scroll = damage.scroll
        damage.scroll = nil
        damage.lastScroll = nil
        damage.presented = nil
        damage.lastRestore = nil
        let slotsState = damage.slots
        let checking = damage.looped || frame.instanceStream?.patchBase != nil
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
        damage.inPlace = slotsState != .off && Self.inPlaceBesidesEffects(frame)
        if hook != nil, let kept = damage.retained,
           kept.texture.width == dst.width, kept.texture.height == dst.height, kept.format == dst.pixelFormat {
            damage.baseline.markHooked()
        }
        // A whole automatic seed paints every slot. Accept it even when the
        // app has not promised it can keep the previous frame's slot pixels.
        let seeding = damage.automaticGeneration != nil && slotsState == .armed &&
            rects.count == 1 && rects[0] == SIMD4<UInt32>(0, 0, UInt32(dst.width), UInt32(dst.height))
        if case .failure(let why) = Self.redrawsInPlace(frame, slots: hook != nil && (slotsState == .unchanged || seeding)) {
            damage.runs = nil
            damage.drawn = .failure(why)
            damageLock.unlock()
            return false
        }
        var runs = damage.runs
        let automatic = damage.automaticGeneration != nil
        let previousHistory = damage.manualHistory
        let direct = damage.direct
        damage.direct = nil
        var replay = damage.replay
        damage.replay = nil
        damage.runs = nil
        if let direct {
            guard direct.size == SIMD2(UInt32(dst.width), UInt32(dst.height)),
                  direct.format == UInt64(dst.pixelFormat.rawValue) else {
                damage.missed()
                damage.drawn = .failure(LoopDamageDecline("size"))
                damageLock.unlock()
                return false
            }
            damageLock.unlock()
            let outcome = draw(frame: frame, into: dst, commandBuffer: commandBuffer,
                               surfaceRenderer: surfaceRenderer, hook: hook, backdropHook: nil, defaultUI: true)
            return damageLock.withLock {
                switch outcome {
                case .success:
                    if damage.policy.priming != nil { damage.policy.step(.finish(partial: false)) }
                    else { damage.missed() }
                    if automatic { damage.automaticPlan.finish(whole: true, pyramid: 0) }
                    else { damage.heldInstances = frame.instances }
                    damage.drawn = .success(.whole)
                    damage.syncGauge()
                    return true
                case let .failure(error):
                    damage.missed()
                    damage.drawn = .failure(LoopDamageDecline(String(describing: error)))
                    return false
                }
            }
        }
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
        var wasCurrent = kept.current
        damage.policy.step(.begin)
        damageLock.unlock()

        var history: ArmedDamageHistory?
        if !automatic {
            let spatial = InstanceBytes.hasLayerOrEffect(frame.instances[...])
            let packing = spatial ? BackdropBlurPacking(frame, maxDimension: GpuDeviceLimits.metalTextureDimension(device)) : nil
            var current = ArmedDamageHistory(frame, packing: packing, unchangedEffects: hook != nil && slotsState == .unchanged,
                                             shaderStatus: frame.elementShaders.isEmpty ? nil : damageShaderStatus)
            func reject(_ reason: String) -> Bool {
                damageLock.withLock {
                    damage.retained?.current = false
                    damage.manualHistory = nil
                    damage.drawn = .failure(LoopDamageDecline(reason))
                }
                return false
            }
            if let reason = current.hazards.blocked { return reject(reason) }
            if spatial && (frame.width != dst.width || frame.height != dst.height) { return reject("size") }
            if wasCurrent, let previousHistory {
                let edges = rects.map(DamageCull.edges)
                if let reason = current.check(previous: previousHistory, rects: edges, physicalEpoch: backdropEpoch) {
                    return reject(reason)
                }
                if !current.hazards.blurs.isEmpty {
                    if runs == nil {
                        runs = buildCulledRuns(instances: frame.instances, rects: edges, size: current.hazards.size)
                    }
                    guard let culled = runs, !culled.layersReached else { return reject("layer") }
                    let (separated, usesPyramid) = current.hazards.separatingBlurs(culled, rects: edges)
                    runs = separated
                    if usesPyramid, let packing {
                        replay = BackdropReplay(packing: packing, epoch: backdropEpoch)
                    }
                }
            } else {
                wasCurrent = false
            }
            history = current
        }
        if let replay, replay.epoch == 0 || replay.epoch != backdropEpoch {
            wasCurrent = false
        }

        var workingTexture = kept.texture
        if wasCurrent, let blit = scroll {
            if slotsState == .off, let back = Self.encodeScrollCopy(blit, kept: kept, rects: rects, command: commandBuffer) {
                workingTexture = back
            } else {
                // Missing or incompatible backings must draw all of the frame.
                wasCurrent = false
            }
        }
        if !wasCurrent { scroll = nil }
        let check = checking && wasCurrent ? loopPixelCheck : nil
        let slot = check?.acquire(workingTexture)
        var outcome: Result<KeptDraw, LoopDamageDecline>
        if !wasCurrent {
            switch draw(
                frame: frame,
                into: workingTexture,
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
        } else if slot != nil && check?.monitor.spoil == true {
            outcome = .success(.partial)
        } else {
            backdropBlur?.beginFrame()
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
                clearPass.colorAttachments[0].texture = workingTexture
                clearPass.colorAttachments[0].loadAction = .load
                clearPass.colorAttachments[0].storeAction = .store
                if let enc = commandBuffer.makeRenderCommandEncoder(descriptor: clearPass) {
                    frameDraws.addPass()
                    enc.setScissorRect(scissor)
                    enc.setRenderPipelineState(clearPso.pipeline)
                    var color = clear
                    enc.setFragmentBytes(&color, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
                    frameDraws.addDraws()
                    enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                    enc.endEncoding()
                } else {
                    drawFailure = MetalRenderer.RendererError.metalUnavailable
                    break
                }

                if let runs, rectIdx < runs.runs.count {
                    for run in runs.runs[rectIdx] {
                        var runScissor = scissor
                        if let clip = runs.inlineClips[run.lowerBound] {
                            let b = DamageCull.intersection(clip, DamageCull.edges(rect))
                            if DamageCull.empty(b) { continue }
                            runScissor = MTLScissorRect(x: Int(b.x), y: Int(b.y),
                                                       width: Int(b.z - b.x), height: Int(b.w - b.y))
                        }
                        if case .failure(let err) = draw(
                            frame: frame,
                            into: workingTexture,
                            commandBuffer: commandBuffer,
                            surfaceRenderer: surfaceRenderer,
                            hook: hook,
                            backdropHook: nil,
                            range: run,
                            defaultUI: true,
                            rootScissor: runScissor,
                            loadExisting: true, backdropReplay: replay
                        ) {
                            drawFailure = err
                            break
                        }
                    }
                } else {
                    if case .failure(let err) = draw(
                        frame: frame,
                        into: workingTexture,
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

        if case .success(.partial) = outcome, let check, let slot,
           case .success = draw(frame: frame, into: slot.texture, commandBuffer: commandBuffer,
                                surfaceRenderer: surfaceRenderer, hook: hook, backdropHook: nil, defaultUI: true) {
            check.encode(slot, kept: workingTexture, command: commandBuffer, rects: rects)
        }

        if case .success = outcome {
            if copyDst {
                if let blit = commandBuffer.makeRuneBlitCommandEncoder() {
                    blit.copy(
                        from: workingTexture,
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
                } else {
                    outcome = .failure(LoopDamageDecline("damage copy encoder unavailable"))
                }
            } else if let blitPso {
                let pass = MTLRenderPassDescriptor()
                pass.colorAttachments[0].texture = dst
                pass.colorAttachments[0].loadAction = .dontCare
                pass.colorAttachments[0].storeAction = .store
                if let enc = commandBuffer.makeRenderCommandEncoder(descriptor: pass) {
                    frameDraws.addPass()
                    enc.setRenderPipelineState(blitPso.pipeline)
                    enc.setFragmentTexture(workingTexture, index: 0)
                    enc.setFragmentSamplerState(blitPso.sampler, index: 0)
                    frameDraws.addDraws()
                    enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                    enc.endEncoding()
                } else {
                    outcome = .failure(LoopDamageDecline("damage blit encoder unavailable"))
                }
            }
        }

        damageLock.lock()
        if case .success(.partial) = outcome {
            damage.retained?.lastPartialFrame = layersPool.frameNumber
            damage.lastScroll = scroll
            damage.presented = scroll?.presentationRects(drawing: rects) ?? rects
        }
        if case let .success(draw) = outcome {
            let whole = draw == .whole
            damage.retained?.finishScroll(scroll, partial: !whole)
            damage.policy.step(.finish(partial: !whole))
            let epoch = whole && backdropBlur?.preparedBatches != 1 ? 0 : backdropEpoch
            damage.retained?.current = true
            damage.lastRestore = copyDst ? .copy : .blit
            if automatic {
                damage.automaticPlan.finish(whole: whole, pyramid: epoch)
            } else {
                if whole { history?.seed(epoch: epoch) }
                damage.manualHistory = history
                damage.heldInstances = frame.instances
            }
        } else {
            damage.missed()
        }
        damage.drawn = outcome
        damage.syncGauge()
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
        let slots = damage.slots
        damage.slots = .off
        let result = damage.drawn ?? .failure(LoopDamageDecline("not armed"))
        damage.drawn = nil
        switch result {
        case .failure(let reason):
            damage.missed()
            damage.baseline.finishFrame(drawn: false, cleanEffect: reason.reason == "effect" &&
                                        slots != .off && damage.inPlace)
        case .success:
            damage.baseline.finishFrame(drawn: damage.inPlace, cleanEffect: false)
        }
        damage.recordedMiss = false
        damage.syncGauge()
        damageLock.unlock()
        return result
    }
}
#endif
