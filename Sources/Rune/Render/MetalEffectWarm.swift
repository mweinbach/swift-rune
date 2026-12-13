#if canImport(Metal) && canImport(QuartzCore)
@preconcurrency import Metal
import QuartzCore
import Foundation

/// Library functions stay alive through compilation. Only the drawing
/// thread installs a completed set and touches the layer or atlas caches.
enum WarmMetalEffect: @unchecked Sendable {
    case isolation(MTLRenderPipelineState, MTLRenderPipelineState, [MTLPixelFormat: MTLRenderPipelineState]?)
    case additive(MTLRenderPipelineState, MTLRenderPipelineState, MTLRenderPipelineState,
                  MTLRenderPipelineState, MTLRenderPipelineState, MTLRenderPipelineState)
    case layerBlur(LayerBlurPipeline)
    case backdrop(BackdropBlurPass)
}

private struct MetalEffectInputs: @unchecked Sendable {
    let device: MTLDevice
    let vertex, springs, fragment: MTLFunction
    let failures: PrewarmEffects
    let layerFormat: MTLPixelFormat

    init(_ engine: RenderFrameEngine) {
        device = engine.device
        layerFormat = engine.layersPool.layerFormat
        vertex = engine.uberVert
        springs = engine.uberVertSprings
        fragment = engine.uberFrag
        var failures = PrewarmEffects.none
        for feature in BreakerFeature.allCases where engine.breakers.shouldForceBuildFailureForTesting(feature) {
            failures.insert(EffectWarmMachine.effect(for: feature))
        }
        self.failures = failures
    }

    func build(_ effect: PrewarmEffects, includeLayerPins: Bool = false) throws -> WarmMetalEffect {
        if failures.contains(effect), let feature = effect.breaker {
            try RenderFrameEngine.failRealMetalBuildForTesting(device: device, feature: feature)
        }
        func pipeline(_ vertex: MTLFunction, _ format: MTLPixelFormat, _ additive: Bool) throws -> MTLRenderPipelineState {
            try ShaderLibraryCache.linkedState(on: device, vertex: vertex, fragment: fragment,
                                               format: format, additive: additive) {
                try RenderFrameEngine.makePipeline(device: device, vert: vertex, frag: fragment,
                                                   format: format, additive: additive)
            }
        }
        switch effect {
        case .isolation:
            let normal = try pipeline(vertex, .rgba16Float, false)
            let spring = try pipeline(springs, .rgba16Float, false)
            // Driver refusal of this optional optimization still leaves both
            // general pipelines available. Synchronous first draws skip it.
            let pins = includeLayerPins ? try? RenderFrameEngine.compileLayerPins(device: device) : nil
            return .isolation(normal, spring, pins)
        case .plusLighter:
            return try .additive(pipeline(vertex, .bgra8Unorm_srgb, true), pipeline(vertex, .bgra8Unorm, true),
                                 pipeline(vertex, .rgba16Float, true), pipeline(springs, .bgra8Unorm_srgb, true),
                                 pipeline(springs, .bgra8Unorm, true), pipeline(springs, .rgba16Float, true))
        case .layerBlur:
            return try .layerBlur(LayerBlurPipeline(device: device, pixelFormat: layerFormat))
        case .backdropBlur:
            return try .backdrop(BackdropBlurPass(device: device))
        default:
            throw MetalRenderer.RendererError.shaderCompileFailed("Unknown effect pipeline")
        }
    }
}

private extension PrewarmEffects {
    var breaker: BreakerFeature? {
        switch self {
        case .isolation: return .isolation
        case .plusLighter: return .plusLighter
        case .layerBlur: return .layerBlur
        default: return nil
        }
    }
}

extension RenderFrameEngine {
    /// Build source-over layer composites for both SDR transfer functions.
    /// Float, additive and filtered composites use their existing pipelines.
    static func compileLayerPins(device: MTLDevice) throws -> [MTLPixelFormat: MTLRenderPipelineState] {
        guard ShaderSourceRegistry.shared.override(named: "shader") == nil else {
            throw OffscreenRenderError.capture("Layer specialization unavailable for a custom shader")
        }
        let source = try RenderShaders.pinnedClassicMSL(.layer)
        let library = try MetalShaderVersion.makeLibrary(source: source, on: device)
        guard let vertex = library.makeFunction(name: "vs"), let fragment = library.makeFunction(name: "fs") else {
            throw OffscreenRenderError.capture("Pinned Metal layer entry points unavailable")
        }
        var pipelines: [MTLPixelFormat: MTLRenderPipelineState] = [:]
        for format in [MTLPixelFormat.bgra8Unorm_srgb, .bgra8Unorm] {
            pipelines[format] = try makePipeline(device: device, vert: vertex, frag: fragment,
                                                 format: format, additive: false)
        }
        return pipelines
    }

    var builtEffects: PrewarmEffects {
        var built: PrewarmEffects = []
        if pipelineFloat != nil || usesRootLayerPipelines { built.insert(.isolation) }
        if pipelineAddFloat != nil { built.insert(.plusLighter) }
        if layerBlur != nil { built.insert(.layerBlur) }
        if backdropBlur != nil { built.insert(.backdropBlur) }
        return built
    }

    private func install(_ product: WarmMetalEffect) {
        switch product {
        case let .isolation(normal, springs, pins):
            if let pins, ShaderSourceRegistry.shared.override(named: "shader") == nil {
                pinnedLayerPipelines = pins
            }
            pipelineFloat = normal
            pipelineSpringsFloat = springs
        case let .additive(srgb, gamma, float, springSRGB, springGamma, springFloat):
            pipelineAddSRGB = srgb
            pipelineAddGamma = gamma
            pipelineAddFloat = float
            pipelineSpringsAddSRGB = springSRGB
            pipelineSpringsAddGamma = springGamma
            pipelineSpringsAddFloat = springFloat
        case let .layerBlur(pipeline):
            if pipeline.pixelFormat == layersPool.layerFormat { layerBlur = pipeline }
        case let .backdrop(pipeline): backdropBlur = pipeline
        }
    }

    func requireEffect(_ effect: PrewarmEffects) throws {
        let product: WarmMetalEffect
        if let answer = effectWarm.harvest(effect) {
            product = try answer.get()
        } else {
            product = try MetalEffectInputs(self).build(effect)
        }
        install(product)
        if effect == .layerBlur && layerBlur?.pixelFormat != layersPool.layerFormat {
            // The destination can change while a worker compiles the first pipeline.
            install(try MetalEffectInputs(self).build(effect))
        }
    }

    func requireBackdropBlur() throws -> BackdropBlurPass {
        if let backdropBlur { return backdropBlur }
        try requireEffect(.backdropBlur)
        guard let backdropBlur else {
            throw MetalRenderer.RendererError.shaderCompileFailed("Missing backdrop blur pipeline")
        }
        return backdropBlur
    }

    /// Start on the first completed drawable. Empty plans, failed command
    /// buffers and offscreen submissions never start a compiler.
    func warmAfterPresentation(_ command: MTLCommandBuffer) {
        guard !gpuLoss.isLostOrTerminalFailed else { return }
        if let complete = layersPool.elementShaderCache?.compiler.warmAfterPresentation(
            format: UInt64(layersPool.layerFormat.rawValue)
        ) {
            command.addCompletedHandler { complete($0.status == .completed) }
        }
        guard !effectWarm.wanted.isEmpty else { return }
        effectWarm.noteFrame()
        _ = pollEffectWarm()
        guard effectWarm.needsStart else { return }
        var built = builtEffects
        for feature in BreakerFeature.allCases where breakers.isBroken(feature) {
            built.insert(EffectWarmMachine.effect(for: feature))
        }
        let inputs = MetalEffectInputs(self)
        if let complete = effectWarm.afterFrame(built: built, build: { effect in
            try autoreleasepool { try inputs.build(effect, includeLayerPins: true) }
        }) {
            command.addCompletedHandler { complete($0.status == .completed) }
        }
    }

    @discardableResult
    func pollBreakerChecks() -> Bool {
        let effects = breakers.pollChecks { feature, _ in self.dropFeature(feature) }
        let changed = layersPool.elementShaderCache?.compiler.poll() == true || effects
        if effectWarm.wanted.isEmpty { return changed }
        return pollEffectWarm() || changed
    }

    @discardableResult
    func pollEffectWarm() -> Bool {
        effectWarm.poll { effect, result in
            if let feature = effect.breaker {
                guard !breakers.isBroken(feature) else { return }
                switch result {
                case let .success(product):
                    install(product)
                    breakers.mark(feature, broken: false)
                case .failure:
                    dropFeature(feature)
                    breakers.mark(feature, broken: true)
                }
            } else if case let .success(product) = result {
                install(product)
            }
        }
    }
}

public extension MetalRenderer {
    func setPrewarmEffects(_ effects: PrewarmEffects) { renderEngine.effectWarm.setWanted(effects) }
    func setPrewarmEffects(_ enabled: Bool) { setPrewarmEffects(PrewarmEffects(enabled)) }
    var prewarmEffects: PrewarmEffects { renderEngine.effectWarm.wanted }
    var hasActiveEffectWarmWorker: Bool { renderEngine.effectWarm.active }
    func benchEffectWarmTiming() -> EffectWarmTiming { renderEngine.effectWarm.timing }
    static func benchCalibrateCpuClock() { EffectWarmTiming.calibrateCpuClock() }
    @discardableResult
    func pollEffectWarm() -> Bool { renderEngine.pollEffectWarm() }

    func waitEffectWarm() {
        renderEngine.effectWarm.wait()
        renderEngine.pollEffectWarm()
    }

    @discardableResult
    func pollBreakerChecks() -> Bool {
        let effects = renderEngine.pollBreakerChecks()
        return pollSurfaceBuild() || effects
    }

    func precheckLayerFeatures(_ instances: [RenderInstance]) {
        _ = renderEngine.precheckLayerFeatures(instances)
    }
}
#endif
