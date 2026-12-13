#if canImport(Metal) && canImport(QuartzCore)
@preconcurrency import Metal

extension RenderFrameEngine {
    private var allowsInlineCutouts: Bool {
        springBindings == nil && ShaderSourceRegistry.shared.override(named: "shader") == nil &&
            ShaderSourceRegistry.shared.override(named: "extended_paint") == nil
    }

    func canRepeatCutouts(format: MTLPixelFormat) -> Bool {
        layersPool.preparedCutouts.isEmpty ||
            (allowsInlineCutouts && cutoutPipelines[format] != nil &&
             cutoutPipelines[layersPool.layerFormat] != nil)
    }

    func prepareCutouts(_ frame: RenderFrame, plan: inout [LayerPlanScope],
                        format: MTLPixelFormat) -> [InlineCutoutDraw] {
        guard !plan.isEmpty, allowsInlineCutouts else { return [] }
        let draws = InlineCutoutDraw.prepare(frame, plan: &plan)
        guard !draws.isEmpty else { return [] }
        // An isolated or retained parent can have a different working
        // format. Admit replacement only when both targets are supported.
        if !prepareCutoutPipeline(format) || !prepareCutoutPipeline(layersPool.layerFormat) {
            for i in plan.indices { plan[i].inlineCutout = .none }
            return []
        }
        return draws
    }

    private func prepareCutoutPipeline(_ format: MTLPixelFormat) -> Bool {
        if cutoutPipelines[format] != nil { return true }
        guard !unsupportedCutoutFormats.contains(format) else { return false }
        let vertex = uberVert
        do {
            cutoutPipelines[format] = try ShaderLibraryCache.makeState(
                named: "inline_cutout", source: RenderShaders.inlineCutoutMSL, requiredFunction: "fs",
                on: device, variant: [AnyHashable(format.rawValue), AnyHashable(ObjectIdentifier(vertex))]
            ) { library, _ in
                guard let fragment = library.makeFunction(name: "fs") else {
                    throw MetalRenderer.RendererError.shaderCompileFailed("Missing inline cutout fragment")
                }
                return try Self.makePipeline(device: device, vert: vertex, frag: fragment, format: format, additive: false)
            }
            return true
        } catch {
            unsupportedCutoutFormats.insert(format)
            return false
        }
    }
}
#endif
