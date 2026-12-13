import Foundation
import RuneRef

#if canImport(Metal) && canImport(QuartzCore)
import Metal
import QuartzCore
#if canImport(simd)
import simd
#endif

/// Hardware-accelerated Metal instanced uber-quad renderer (`rune::MetalRenderer`).
///
/// Shares the exact 32-float `Primitive` layout and analytic SDF formulas with `RuneRef`,
/// rendering entire UI frames in a single instanced draw call (or split only across isolated
/// `layerBegin`/`layerEnd` offscreen passes).
public final class MetalRenderer {
    public let device: MTLDevice
    public let commandQueue: MTLCommandQueue
    private struct PackedReferencePipelines {
        let paint, composite, additive: MTLRenderPipelineState
    }
    private var packedReferencePipelines: [MTLPixelFormat: PackedReferencePipelines] = [:]
    private var extendedReferencePipelines: [MTLPixelFormat: MTLRenderPipelineState] = [:]
    private var pipelineLinearSRGB: MTLRenderPipelineState
    private var pipelineGammaSRGB: MTLRenderPipelineState
    private var pipelineFloatLayer: MTLRenderPipelineState
    private var pipelineBlur: MTLRenderPipelineState
    private var pipelineCompositeLinear: MTLRenderPipelineState
    private var pipelineCompositeGamma: MTLRenderPipelineState
    private var pipelineCompositeFloat: MTLRenderPipelineState
    private var pipelineCompositeAddLinear: MTLRenderPipelineState
    private var pipelineCompositeAddGamma: MTLRenderPipelineState
    private var pipelineCompositeAddFloat: MTLRenderPipelineState
    private var computeSpringsPipeline: MTLComputePipelineState
    private let samplerLinear: MTLSamplerState

    public var hasCompiledExtendedShaders: Bool {
        _ = computeSpringsPipeline
        return renderEngine.hasCompiledShaders
    }

    public typealias GPUSpringTrack = Rune.GPUSpringTrack
    public typealias GPUSpringNode = Rune.GPUSpringNode

    private struct BlurUniforms {
        var bounds: SIMD4<Float>
        var params: SIMD4<Float>
    }

    private struct LayerCompositeUniforms {
        var rect: SIMD4<Float>
        var clip: SIMD4<Float>
        var radii: SIMD4<Float>
        var extra: SIMD4<Float>
        var vp: SIMD4<Float>
    }

    private struct AtlasTexture {
        var texels: [UInt8]
        var texture: MTLTexture
    }

    private var referenceGlyphPages: [AtlasTexture] = []
    private var referenceImagePages: [AtlasTexture] = []
    private var surfaceRenderer: SurfaceRenderer?
    private var surfaceBuild: SurfaceRenderer.Building?
    private var surfaceBuildFailed = false
    /// Source-over formats compiled during adoption rather than by the build worker.
    internal private(set) var surfaceFormatCompiles = 0
    internal let renderEngine: RenderFrameEngine
    internal var scaledRenderer: MetalRenderer?
    let gpuPose = PoseGpuState()
    var metalPose: MetalPoseStorage?
    var drawingPoseFormat: MTLPixelFormat?
    public private(set) var deviceKey: DeviceKey
    private var ownedGpuLease: GpuLease?
    private weak var attachedGpuLease: GpuLease?
    private var attachedGpuTracker: GpuDeviceTracker?
    var imageUploadGuard: ImageUploadGuard?

    public var activeSurfaceRenderer: SurfaceRenderer? { surfaceRenderer }

    /// Walk the renderer's current allocation pools on its rendering thread.
    public func gpuResourceUsage(windowID: UInt64 = 0) -> GpuResourceUsage {
        var usage = GpuResourceUsage(deviceEpoch: attachedGpuTracker == nil ? 0 : deviceKey.rawValue,
                                     windowID: windowID)
        let engine = renderEngine
        engine.layersPool.collectGpuResources(into: &usage)
        engine.backdropBlur?.collectGpuResources(into: &usage, active: engine.backdropBlurUsed)
        engine.uploader.collectGpuResources(into: &usage)
        metalPose?.collectGpuResources(into: &usage)
        engine.outlineText.collectGpuResources(into: &usage)
        surfaceRenderer?.collectGpuResources(into: &usage)
        for page in referenceGlyphPages { usage.add(page.texture, to: .glyphAtlas) }
        for page in referenceImagePages { usage.add(page.texture, to: .imageAtlas) }
        for entry in engine.backdrops {
            usage.add(entry.texture, to: .backdropCopies, pinnedBackdrop: engine.backdropUsed && entry.active)
        }
        let retained = engine.damageLock.withLock { engine.damage.retained }
        usage.add(retained?.texture, to: .damageCopy)
        usage.add(retained?.scrollBack, to: .damageCopy)
        if let nodes = engine.springBindings?.nodesBuffer {
            usage[.instanceBuffers].add(bytes: UInt64(nodes.length))
        }
        if let ids = engine.springBindings?.idsBuffer {
            usage[.instanceBuffers].add(bytes: UInt64(ids.length))
        }
        if let scaledRenderer { usage.includeSecondary(scaledRenderer.gpuResourceUsage(windowID: windowID)) }
        return usage
    }

    /// Returns a weak `GpuHandle` lending this renderer's Metal device and command queue
    /// (`Renderer::gpu_handle`, `#2990`), or `nil` when detached.
    public func gpuHandle() -> GpuHandle? {
        guard let tracker = attachedGpuTracker else { return nil }
        return GpuHandle(lease: attachedGpuLease, tracker: tracker, key: deviceKey)
    }

    /// Attaches an externally owned `WarmedGpuHandle` weakly (`Renderer::attach_gpu`, `#2990`):
    /// dropping `warmed` releases its lease so existing and future `GpuHandle`s report `isLost`.
    public func attachGpu(_ warmed: WarmedGpuHandle) {
        ownedGpuLease = nil
        attachedGpuLease = warmed.lease
        attachedGpuTracker = warmed.tracker
        deviceKey = warmed.deviceKey
        attachImageWriter(to: warmed.tracker)
    }

    /// Detaches any host GPU lease so `gpuHandle()` returns `nil` and previously lent handles
    /// backed by this renderer's owned lease report `isLost`.
    public func detachGpu() {
        ownedGpuLease = nil
        attachedGpuLease = nil
        attachedGpuTracker = nil
        imageUploadGuard = nil
        uploader.nativeImageBindings = nil
    }

    /// Start only on the first real surface draw. There is no video
    /// library, sampler or video pipeline cost for text-only frames.
    public func buildSurfaces(_ draws: [SurfaceDraw], pixelFormat: MTLPixelFormat,
                              done: @escaping @Sendable () -> Void) {
        guard !draws.isEmpty, surfaceRenderer == nil, surfaceBuild == nil,
              !surfaceBuildFailed, !gpuTracker.isLost else { return }
        surfaceBuild = SurfaceRenderer.build(device: device, pixelFormat: pixelFormat,
                                             extraFormats: renderEngine.extraFormats, done: done)
    }

    public var surfacesPending: Bool { surfaceRenderer == nil && surfaceBuild != nil }

    public func trimUnusedSurfaces() { surfaceRenderer?.trimUnused() }

    public func firstChangedSurfaceBefore() -> Int? {
        surfaceRenderer?.changedBeforeInstances.min().map { Int(clamping: $0) }
    }

    public func planSurfaceDamage(_ instances: [RenderInstance], size: (UInt32, UInt32)) -> SurfaceDamagePlan {
        guard !surfacesPending else { return .whole }
        guard let sr = surfaceRenderer else { return .unchanged }
        return PreparedSurfaceDamage.prepare(instances: instances, size: size,
                                             before: (0..<sr.count).map { sr.beforeInstance(at: $0) }, source: sr).plan
    }

    @discardableResult
    internal func pollSurfaceBuild() -> Bool {
        guard let building = surfaceBuild else { return false }
        do {
            guard let finished = try SurfaceRenderer.finish(building) else { return false }
            // A secondary surface can be registered while the worker compiles.
            // Only these late additions require a pipeline on the render thread.
            if renderEngine.hasExplicitFormat, try finished.addFormat(renderEngine.currentFormat) {
                surfaceFormatCompiles += 1
            }
            for format in renderEngine.extraFormats {
                if try finished.addFormat(format) { surfaceFormatCompiles += 1 }
            }
            surfaceRenderer = finished
        } catch {
            // Avoid a retry/wake loop on an unsupported adapter. An
            // explicit synchronous capture can still retry the build.
            surfaceBuildFailed = true
            Diagnostic.emit(.shader, .degraded, .gpuUncapturedError,
                            message: "Native surface shader compilation failed: \(error)")
        }
        surfaceBuild = nil
        return true
    }

    internal func acquireSurfaceRenderer(_ draws: [SurfaceDraw], pixelFormat: MTLPixelFormat,
                                         synchronous: Bool = false) -> SurfaceRenderer? {
        let wake = renderEngine.layersPool.elementShaderWake
        let sync = synchronous || renderEngine.layersPool.syncElementShaders || wake == nil
        if sync && !draws.isEmpty { surfaceBuild?.waitForBuild() }
        pollSurfaceBuild()
        // Even when this frame has no draws, an existing renderer needs
        // prepare([]) to release the previous producer's imported planes.
        if surfaceRenderer != nil || draws.isEmpty { return surfaceRenderer }
        if sync {
            surfaceRenderer = try? SurfaceRenderer(device: device, pixelFormat: pixelFormat,
                                                   extraFormats: renderEngine.extraFormats)
        } else if let wake {
            buildSurfaces(draws, pixelFormat: pixelFormat) { [weak wake] in wake?.wake() }
        }
        return surfaceRenderer
    }

    func importCompositorSurface(_ surface: NativeSurface, format: MTLPixelFormat,
                                 commandBuffer: MTLCommandBuffer) throws -> ImportedSurface? {
        // The compositor may be the only consumer. Join a pending async
        // build before mounting a synchronous renderer for an immediate read.
        surfaceBuild?.waitForBuild()
        pollSurfaceBuild()
        if surfaceRenderer == nil {
            surfaceRenderer = try SurfaceRenderer(device: device, pixelFormat: format,
                                                  extraFormats: renderEngine.extraFormats)
        }
        return try surfaceRenderer?.surfaceTexture(for: surface, commandBuffer: commandBuffer)
    }

    func ageCompositorSurfaces() {
        // Direct imports encode their waits and retentions on this frame's
        // command buffer. The host, not this cache, owns its commit.
        surfaceRenderer?.noteFrameSubmitted()
        surfaceRenderer?.pruneStale()
    }

    public enum RendererError: Error, CustomStringConvertible {
        case metalUnavailable
        case shaderCompileFailed(String)
        case missingCachedLayer(UInt64)
        case textureAllocationFailed(resource: String, width: Int, height: Int)

        public var description: String {
            switch self {
            case .metalUnavailable: return "No Metal device is available on this machine"
            case .shaderCompileFailed(let msg): return "Metal shader compilation failed: \(msg)"
            case .missingCachedLayer(let node): return "Rune layer \(node) is unavailable. Rebuild the frame on its drawing renderer."
            case let .textureAllocationFailed(resource, width, height): return "Metal could not allocate the \(width)×\(height) \(resource)"
            }
        }
    }

    deinit {
        renderEngine.layersPool.elementShaderCache?.compiler.shutdown()
        renderEngine.layersPool.registerTracker(nil)
    }

    /// A second presentation target borrows the original GPU's device
    /// identity and lease but never its mutable renderer state.
    func makeSurfaceRenderer() throws -> MetalRenderer {
        guard let lease = attachedGpuLease, let tracker = attachedGpuTracker,
              !lease.tracker.isLost, !tracker.isLost else { throw RendererError.metalUnavailable }
        return try MetalRenderer(device: lease.device, commandQueue: lease.commandQueue, tracker: tracker,
                                 ownedLease: lease, deviceKey: deviceKey)
    }

    public convenience init(warmed: WarmedGpuHandle) throws {
        try self.init(
            device: warmed.device,
            commandQueue: warmed.commandQueue,
            tracker: warmed.tracker,
            ownedLease: warmed.lease,
            deviceKey: warmed.deviceKey
        )
    }

    public convenience init(device: MTLDevice? = nil) throws {
        guard let dev = device ?? MetalAdapterPicker.select(),
              let queue = dev.makeCommandQueue() else {
            throw RendererError.metalUnavailable
        }
        let tracker = GpuDeviceTracker(device: dev)
        let lease = GpuLease(device: dev, commandQueue: queue, tracker: tracker)
        try self.init(
            device: dev,
            commandQueue: queue,
            tracker: tracker,
            ownedLease: lease,
            deviceKey: DeviceKey.next()
        )
    }

    /// Renders on an app-owned `ExternalGpu` (`App.withGpu`, `e698c68d8`): its device, queue,
    /// loss tracker and `DeviceKey`, so a compositor's `GpuHandle` is the app's own device.
    public convenience init(gpu: ExternalGpu) throws {
        try self.init(
            device: gpu.device,
            commandQueue: gpu.commandQueue,
            tracker: gpu.tracker,
            ownedLease: gpu.lease,
            deviceKey: gpu.key
        )
    }

    private init(
        device dev: MTLDevice,
        commandQueue queue: MTLCommandQueue,
        tracker: GpuDeviceTracker,
        ownedLease: GpuLease,
        deviceKey: DeviceKey
    ) throws {
        self.device = dev
        self.commandQueue = queue
        self.deviceKey = deviceKey
        self.ownedGpuLease = ownedLease
        self.attachedGpuLease = ownedLease
        self.attachedGpuTracker = tracker

        let prepared = try ShaderLibraryCache.makeState(
            named: "legacy_rune", source: Self.mslSource,
            requiredFunction: "rune_vertex", on: dev, variant: 0, pipelineCount: 11
        ) { library, _ in
            guard let vertFn = library.makeFunction(name: "rune_vertex"),
                  let fragFn = library.makeFunction(name: "rune_fragment"),
                  let fsVertFn = library.makeFunction(name: "rune_fullscreen_vertex"),
                  let blurFragFn = library.makeFunction(name: "rune_blur_fragment"),
                  let compFragFn = library.makeFunction(name: "rune_layer_composite_fragment"),
                  let springsComputeFn = library.makeFunction(name: "rune_springs_compute") else {
                throw RendererError.shaderCompileFailed("Missing shader entry points")
            }

            func buildPipeline(
                vert: MTLFunction,
                frag: MTLFunction,
                pixelFormat: MTLPixelFormat,
                blend: Bool = true,
                additive: Bool = false
            ) throws -> MTLRenderPipelineState {
                let desc = MTLRenderPipelineDescriptor()
                desc.vertexFunction = vert
                desc.fragmentFunction = frag
                desc.colorAttachments[0].pixelFormat = pixelFormat
                desc.colorAttachments[0].isBlendingEnabled = blend
                if blend {
                    desc.colorAttachments[0].rgbBlendOperation = .add
                    desc.colorAttachments[0].alphaBlendOperation = .add
                    desc.colorAttachments[0].sourceRGBBlendFactor = .one
                    desc.colorAttachments[0].sourceAlphaBlendFactor = .one
                    desc.colorAttachments[0].destinationRGBBlendFactor = additive ? .one : .oneMinusSourceAlpha
                    desc.colorAttachments[0].destinationAlphaBlendFactor = additive ? .one : .oneMinusSourceAlpha
                }
                return try dev.makeRenderPipelineState(descriptor: desc)
            }

            let pipelineLinearSRGB = try buildPipeline(vert: vertFn, frag: fragFn, pixelFormat: .bgra8Unorm_srgb)
            let pipelineGammaSRGB = try buildPipeline(vert: vertFn, frag: fragFn, pixelFormat: .bgra8Unorm)
            let pipelineFloatLayer = try buildPipeline(vert: vertFn, frag: fragFn, pixelFormat: .rgba16Float)

            let pipelineBlur = try buildPipeline(vert: fsVertFn, frag: blurFragFn, pixelFormat: .rgba16Float, blend: false)

            let pipelineCompositeLinear = try buildPipeline(vert: fsVertFn, frag: compFragFn, pixelFormat: .bgra8Unorm_srgb)
            let pipelineCompositeGamma = try buildPipeline(vert: fsVertFn, frag: compFragFn, pixelFormat: .bgra8Unorm)
            let pipelineCompositeFloat = try buildPipeline(vert: fsVertFn, frag: compFragFn, pixelFormat: .rgba16Float)

            let pipelineCompositeAddLinear = try buildPipeline(vert: fsVertFn, frag: compFragFn, pixelFormat: .bgra8Unorm_srgb, additive: true)
            let pipelineCompositeAddGamma = try buildPipeline(vert: fsVertFn, frag: compFragFn, pixelFormat: .bgra8Unorm, additive: true)
            let pipelineCompositeAddFloat = try buildPipeline(vert: fsVertFn, frag: compFragFn, pixelFormat: .rgba16Float, additive: true)

            let computeSpringsPipeline = try dev.makeComputePipelineState(function: springsComputeFn)
            return (pipelineLinearSRGB: pipelineLinearSRGB,
                    pipelineGammaSRGB: pipelineGammaSRGB,
                    pipelineFloatLayer: pipelineFloatLayer,
                    pipelineBlur: pipelineBlur,
                    pipelineCompositeLinear: pipelineCompositeLinear,
                    pipelineCompositeGamma: pipelineCompositeGamma,
                    pipelineCompositeFloat: pipelineCompositeFloat,
                    pipelineCompositeAddLinear: pipelineCompositeAddLinear,
                    pipelineCompositeAddGamma: pipelineCompositeAddGamma,
                    pipelineCompositeAddFloat: pipelineCompositeAddFloat,
                    computeSpringsPipeline: computeSpringsPipeline)
        }
        self.pipelineLinearSRGB = prepared.pipelineLinearSRGB
        self.pipelineGammaSRGB = prepared.pipelineGammaSRGB
        self.pipelineFloatLayer = prepared.pipelineFloatLayer
        self.pipelineBlur = prepared.pipelineBlur
        self.pipelineCompositeLinear = prepared.pipelineCompositeLinear
        self.pipelineCompositeGamma = prepared.pipelineCompositeGamma
        self.pipelineCompositeFloat = prepared.pipelineCompositeFloat
        self.pipelineCompositeAddLinear = prepared.pipelineCompositeAddLinear
        self.pipelineCompositeAddGamma = prepared.pipelineCompositeAddGamma
        self.pipelineCompositeAddFloat = prepared.pipelineCompositeAddFloat
        self.computeSpringsPipeline = prepared.computeSpringsPipeline

        let sampDesc = MTLSamplerDescriptor()
        sampDesc.minFilter = .linear
        sampDesc.magFilter = .linear
        sampDesc.sAddressMode = .clampToEdge
        sampDesc.tAddressMode = .clampToEdge
        self.samplerLinear = dev.makeSamplerState(descriptor: sampDesc)!
        self.renderEngine = try RenderFrameEngine(device: dev, gpuLoss: tracker)
        self.renderEngine.layersPool.drawingQueue = queue
        attachImageWriter(to: tracker)
    }

    /// Hot-reloads a named Metal shader (`"shader"`, `"layer_blur"`, `"backdrop_blur"`,
    /// `"backdrop_composite"`, `"shader_windfoil"`, `"shader_windfoil_rgb"`, `"video"`,
    /// `"legacy_rune"`, `"damage_clear"`, `"damage_blit"`). Compiles before swapping so the
    /// active pipeline remains intact if compilation fails.
    public func reloadShader(named name: String, source: String) throws {
        switch name {
        case "legacy_rune":
            ShaderSourceRegistry.shared.setOverride(named: name, source: source)
            ShaderLibraryCache.invalidate(device: device, named: name)
            let lib = try MetalShaderVersion.makeLibrary(source: source, on: device)
            guard let vertFn = lib.makeFunction(name: "rune_vertex"),
                  let fragFn = lib.makeFunction(name: "rune_fragment"),
                  let fsVertFn = lib.makeFunction(name: "rune_fullscreen_vertex"),
                  let blurFragFn = lib.makeFunction(name: "rune_blur_fragment"),
                  let compFragFn = lib.makeFunction(name: "rune_layer_composite_fragment"),
                  let springsComputeFn = lib.makeFunction(name: "rune_springs_compute") else {
                throw RendererError.shaderCompileFailed("Missing shader entry points in reloaded 'legacy_rune'")
            }
            func makePSO(vert: MTLFunction, frag: MTLFunction, format: MTLPixelFormat, blend: Bool = true, additive: Bool = false) throws -> MTLRenderPipelineState {
                let desc = MTLRenderPipelineDescriptor()
                desc.vertexFunction = vert
                desc.fragmentFunction = frag
                desc.colorAttachments[0].pixelFormat = format
                desc.colorAttachments[0].isBlendingEnabled = blend
                if blend {
                    desc.colorAttachments[0].rgbBlendOperation = .add
                    desc.colorAttachments[0].alphaBlendOperation = .add
                    desc.colorAttachments[0].sourceRGBBlendFactor = .one
                    desc.colorAttachments[0].sourceAlphaBlendFactor = .one
                    desc.colorAttachments[0].destinationRGBBlendFactor = additive ? .one : .oneMinusSourceAlpha
                    desc.colorAttachments[0].destinationAlphaBlendFactor = additive ? .one : .oneMinusSourceAlpha
                }
                return try device.makeRenderPipelineState(descriptor: desc)
            }
            let pLinear = try makePSO(vert: vertFn, frag: fragFn, format: .bgra8Unorm_srgb)
            let pGamma = try makePSO(vert: vertFn, frag: fragFn, format: .bgra8Unorm)
            let pFloat = try makePSO(vert: vertFn, frag: fragFn, format: .rgba16Float)
            let pBlur = try makePSO(vert: fsVertFn, frag: blurFragFn, format: .rgba16Float, blend: false)
            let pCompLin = try makePSO(vert: fsVertFn, frag: compFragFn, format: .bgra8Unorm_srgb)
            let pCompGam = try makePSO(vert: fsVertFn, frag: compFragFn, format: .bgra8Unorm)
            let pCompFlt = try makePSO(vert: fsVertFn, frag: compFragFn, format: .rgba16Float)
            let pAddLin = try makePSO(vert: fsVertFn, frag: compFragFn, format: .bgra8Unorm_srgb, additive: true)
            let pAddGam = try makePSO(vert: fsVertFn, frag: compFragFn, format: .bgra8Unorm, additive: true)
            let pAddFlt = try makePSO(vert: fsVertFn, frag: compFragFn, format: .rgba16Float, additive: true)
            let pCompute = try device.makeComputePipelineState(function: springsComputeFn)

            pipelineLinearSRGB = pLinear
            pipelineGammaSRGB = pGamma
            pipelineFloatLayer = pFloat
            pipelineBlur = pBlur
            pipelineCompositeLinear = pCompLin
            pipelineCompositeGamma = pCompGam
            pipelineCompositeFloat = pCompFlt
            pipelineCompositeAddLinear = pAddLin
            pipelineCompositeAddGamma = pAddGam
            pipelineCompositeAddFloat = pAddFlt
            computeSpringsPipeline = pCompute
            packedReferencePipelines.removeAll()

        case "video":
            ShaderSourceRegistry.shared.setOverride(named: name, source: source)
            ShaderLibraryCache.invalidate(device: device, named: name)
            try surfaceRenderer?.reload(source: source)

        default:
            try renderEngine.reloadShader(named: name, source: source)
        }
    }

    /// Evaluates an array of `GPUSpringNode` tracks on the Metal GPU at `timeSeconds`.
    public func evaluateSpringsOnGPU(_ nodes: [GPUSpringNode], timeSeconds: Double) -> [SIMD4<Float>] {
        guard !nodes.isEmpty else { return [] }
        let whole = floor(timeSeconds)
        var splitTime = SIMD2<Float>(Float(whole), Float(timeSeconds - whole))
        let count = nodes.count
        guard let inBuf = device.makeBuffer(bytes: nodes, length: MemoryLayout<GPUSpringNode>.stride * count, options: .storageModeShared),
              let outBuf = device.makeBuffer(length: MemoryLayout<SIMD4<Float>>.stride * count, options: .storageModeShared),
              let cb = commandQueue.makeCommandBuffer(),
              let enc = cb.makeComputeCommandEncoder() else {
            return []
        }
        enc.setComputePipelineState(computeSpringsPipeline)
        enc.setBuffer(inBuf, offset: 0, index: 0)
        enc.setBuffer(outBuf, offset: 0, index: 1)
        enc.setBytes(&splitTime, length: MemoryLayout<SIMD2<Float>>.stride, index: 2)
        let tgSize = MTLSize(width: min(count, computeSpringsPipeline.maxTotalThreadsPerThreadgroup), height: 1, depth: 1)
        enc.dispatchThreads(MTLSize(width: count, height: 1, depth: 1), threadsPerThreadgroup: tgSize)
        enc.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()

        let ptr = outBuf.contents().bindMemory(to: SIMD4<Float>.self, capacity: count)
        return Array(UnsafeBufferPointer(start: ptr, count: count))
    }

    /// Renders `scene` on the Metal GPU into an offscreen texture and reads back an RGBA8 `Frame`
    /// (for headless `--snap` PNG output and GPU-vs-`RuneRef` equivalence tests!).
    public func renderOffscreen(_ scene: RefScene, surfaces: [SurfaceDraw] = []) throws -> Frame {
        try validate(scene)

        let w = scene.width
        let h = scene.height
        let pixelFormat: MTLPixelFormat = scene.srgbBlend ? .bgra8Unorm : .bgra8Unorm_srgb
        let texDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: pixelFormat,
            width: w,
            height: h,
            mipmapped: false
        )
        texDesc.usage = [.renderTarget, .shaderRead]
        texDesc.storageMode = .shared
        guard let targetTex = device.makeTexture(descriptor: texDesc) else {
            throw RendererError.textureAllocationFailed(resource: "render target", width: w, height: h)
        }
        guard let cmdBuf = commandQueue.makeCommandBuffer() else { throw RendererError.metalUnavailable }

        try encodeMainPass(scene: scene, surfaces: surfaces, into: targetTex, commandBuffer: cmdBuf)
        resolveGpuTimer(cmdBuf)
        cmdBuf.commit()
        cmdBuf.waitUntilCompleted()
        if let error = cmdBuf.error { throw error }

        // Read back BGRA8 bytes and swizzle to RGBA8
        var bgra = Array<UInt8>(repeating: 0, count: w * h * 4)
        targetTex.getBytes(
            &bgra,
            bytesPerRow: w * 4,
            from: MTLRegionMake2D(0, 0, w, h),
            mipmapLevel: 0
        )
        SurfaceAlpha.premulToStraightRGBA(&bgra, bgra: true, srgbTarget: !scene.srgbBlend)
        return Frame(width: w, height: h, rgba: bgra)
    }

    /// Renders `scene` directly into a `CAMetalDrawable` for 60/120Hz native window presentation.
    @discardableResult
    public func render(scene: RefScene, surfaces: [SurfaceDraw] = [], to drawable: CAMetalDrawable) -> Result<Void, Error> {
        Result {
            guard let cmdBuf = commandQueue.makeCommandBuffer() else { throw RendererError.metalUnavailable }
            try encode(scene: scene, surfaces: surfaces, into: drawable.texture, commandBuffer: cmdBuf)
            cmdBuf.present(drawable)
            cmdBuf.commit()
        }
    }

    /// Encodes `scene` into an arbitrary caller-owned `MTLTexture` using `commandBuffer` without committing.
    public func encode(scene: RefScene, surfaces: [SurfaceDraw] = [], into target: MTLTexture, commandBuffer: MTLCommandBuffer) throws {
        try validate(scene)
        try encodeMainPass(scene: scene, surfaces: surfaces, into: target, commandBuffer: commandBuffer)
    }

    private func validate(_ scene: RefScene) throws {
        try MetalTextureLimits.validate(width: scene.width, height: scene.height, resource: "render target", on: device)
        for page in 0..<max(1, scene.glyphPages.count) {
            let single = scene.glyphPages.isEmpty
            let atlas = single ? scene.glyphs : scene.glyphPages[page]
            try MetalTextureLimits.validate(width: atlas.width, height: atlas.height,
                                            resource: single ? "glyph atlas" : "glyph atlas page \(page)", on: device)
        }
        for page in 0..<max(1, scene.imagePages.count) {
            let single = scene.imagePages.isEmpty
            let atlas = single ? scene.images : scene.imagePages[page]
            try MetalTextureLimits.validate(width: atlas.width, height: atlas.height,
                                            resource: single ? "image atlas" : "image atlas page \(page)", on: device)
        }
        try scene.validate()
    }

    /// A frame may be encoded before an earlier submission completes. Never overwrite a texture
    /// still referenced by that frame. Unchanged immutable page storage shares its Metal texture.
    private func atlasTexture(width: Int, height: Int, texels: [UInt8], format: MTLPixelFormat,
                              resource: String, previous: AtlasTexture?) throws -> AtlasTexture {
        if let previous, previous.texture.width == width, previous.texture.height == height,
           previous.texture.pixelFormat == format,
           texels.withUnsafeBufferPointer({ current in
               previous.texels.withUnsafeBufferPointer { $0.baseAddress == current.baseAddress }
           }) {
            return previous
        }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
        desc.usage = [.shaderRead]
        desc.storageMode = MetalSharedTexturePolicy.cpuWritableSampledStorage(on: device)
        guard let texture = device.makeTexture(descriptor: desc) else {
            throw RendererError.textureAllocationFailed(resource: resource, width: width, height: height)
        }
        texels.withUnsafeBytes { raw in
            if let base = raw.baseAddress {
                texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                                withBytes: base, bytesPerRow: width * (format == .r8Unorm ? 1 : 4))
            }
        }
        return AtlasTexture(texels: texels, texture: texture)
    }

    private func uploadAtlases(_ scene: RefScene) throws {
        referenceGlyphPages = try (0..<max(1, scene.glyphPages.count)).map { index in
            let atlas = scene.glyphAtlas(forPage: index)
            let previous = referenceGlyphPages.indices.contains(index) ? referenceGlyphPages[index] : nil
            return try atlasTexture(width: atlas.width, height: atlas.height, texels: atlas.texels,
                                    format: .r8Unorm, resource: "glyph atlas page \(index)", previous: previous)
        }
        let format: MTLPixelFormat = scene.srgbBlend ? .rgba8Unorm : .rgba8Unorm_srgb
        referenceImagePages = try (0..<max(1, scene.imagePages.count)).map { index in
            let atlas = scene.imageAtlas(forPage: index)
            let previous = referenceImagePages.indices.contains(index) ? referenceImagePages[index] : nil
            return try atlasTexture(width: atlas.width, height: atlas.height, texels: atlas.texels,
                                    format: format, resource: "image atlas page \(index)", previous: previous)
        }
    }

    private func makeFloatTexture(width: Int, height: Int, resource: String) throws -> MTLTexture {
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float,
            width: width,
            height: height,
            mipmapped: false
        )
        desc.usage = [.renderTarget, .shaderRead]
        desc.storageMode = .private
        guard let texture = device.makeTexture(descriptor: desc) else {
            throw RendererError.textureAllocationFailed(resource: resource, width: width, height: height)
        }
        return texture
    }

    private func runBoxBlurPass(
        source: MTLTexture,
        dest: MTLTexture,
        bounds: SIMD4<Float>,
        dirX: Float,
        dirY: Float,
        radius: Int,
        viewport: SIMD2<Float>,
        commandBuffer: MTLCommandBuffer
    ) {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = dest
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let enc = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        renderEngine.frameDraws.addPass()
        enc.setRenderPipelineState(pipelineBlur)
        var vp = viewport
        var u = BlurUniforms(
            bounds: bounds,
            params: SIMD4<Float>(dirX, dirY, Float(radius), 0)
        )
        enc.setVertexBytes(&vp, length: MemoryLayout<SIMD2<Float>>.stride, index: 0)
        enc.setFragmentBytes(&u, length: MemoryLayout<BlurUniforms>.stride, index: 0)
        enc.setFragmentTexture(source, index: 0)
        renderEngine.frameDraws.addDraws()
        enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        enc.endEncoding()
    }

    private func blurLayerTexture(
        _ inputTex: MTLTexture,
        width: Int,
        height: Int,
        radius: Float,
        rectBounds: SIMD4<Float>,
        viewport: SIMD2<Float>,
        commandBuffer: MTLCommandBuffer
    ) throws -> MTLTexture {
        let r = min(24, max(1, Int(radius.rounded())))
        let minX = Float(max(0, Int(floorf(rectBounds.x)) - r))
        let minY = Float(max(0, Int(floorf(rectBounds.y)) - r))
        let maxX = Float(min(width - 1, Int(ceilf(rectBounds.x + rectBounds.z)) + r))
        let maxY = Float(min(height - 1, Int(ceilf(rectBounds.y + rectBounds.w)) + r))
        if minX > maxX || minY > maxY { return inputTex }

        let scratch = try makeFloatTexture(width: width, height: height, resource: "blur intermediate")
        let ping = try makeFloatTexture(width: width, height: height, resource: "blur result")
        let b = SIMD4<Float>(minX, minY, maxX, maxY)
        // Copy full frame first with radius 0 into `ping`, then run 2 separable H+V box blur iterations
        let fullBounds = SIMD4<Float>(0, 0, Float(width - 1), Float(height - 1))
        runBoxBlurPass(source: inputTex, dest: ping, bounds: fullBounds, dirX: 1, dirY: 0, radius: 0, viewport: viewport, commandBuffer: commandBuffer)
        for _ in 0..<2 {
            runBoxBlurPass(source: ping, dest: scratch, bounds: b, dirX: 1, dirY: 0, radius: r, viewport: viewport, commandBuffer: commandBuffer)
            runBoxBlurPass(source: scratch, dest: ping, bounds: b, dirX: 0, dirY: 1, radius: r, viewport: viewport, commandBuffer: commandBuffer)
        }
        return ping
    }

    @discardableResult
    internal func renderScene(_ scene: RefScene, surfaces: [SurfaceDraw] = [], into target: MTLTexture, commandBuffer: MTLCommandBuffer) -> Result<Void, Error> {
        Result { try encode(scene: scene, surfaces: surfaces, into: target, commandBuffer: commandBuffer) }
    }

    private func packedReferencePipelines(for format: MTLPixelFormat) throws -> PackedReferencePipelines? {
        guard format.compactWideColor != nil else { return nil }
        if let existing = packedReferencePipelines[format] { return existing }
        let library = try ShaderLibraryCache.load(
            named: "legacy_rune", source: Self.mslSource, requiredFunction: "rune_vertex", on: device
        )
        guard let vertex = library.makeFunction(name: "rune_vertex"),
              let fragment = library.makeFunction(name: "rune_fragment"),
              let quad = library.makeFunction(name: "rune_fullscreen_vertex"),
              let composite = library.makeFunction(name: "rune_layer_composite_fragment") else {
            throw RendererError.shaderCompileFailed("Missing compact reference shader entry points")
        }
        let states = try PackedReferencePipelines(
            paint: RenderFrameEngine.makePipeline(device: device, vert: vertex, frag: fragment, format: format, additive: false),
            composite: RenderFrameEngine.makePipeline(device: device, vert: quad, frag: composite, format: format, additive: false),
            additive: RenderFrameEngine.makePipeline(device: device, vert: quad, frag: composite, format: format, additive: true)
        )
        packedReferencePipelines[format] = states
        return states
    }

    private func ensureExtendedReferencePipeline(_ format: MTLPixelFormat) throws {
        guard extendedReferencePipelines[format] == nil else { return }
        let library = try ShaderLibraryCache.load(
            named: "legacy_extended", source: Self.extendedReferenceMSL, requiredFunction: "rune_fragment", on: device
        )
        guard let vertex = library.makeFunction(name: "rune_vertex"), let fragment = library.makeFunction(name: "rune_fragment") else {
            throw RendererError.shaderCompileFailed("Missing extended reference shader entry points")
        }
        extendedReferencePipelines[format] = try RenderFrameEngine.makePipeline(
            device: device, vert: vertex, frag: fragment, format: format, additive: false
        )
    }

    private func encodeMainPass(scene: RefScene, surfaces: [SurfaceDraw] = [], into target: MTLTexture, commandBuffer: MTLCommandBuffer) throws {
        try uploadAtlases(scene)
        let packed = try packedReferencePipelines(for: target.pixelFormat)
        let extended = scene.primitives.contains {
            $0.boxSlant != 0 || ($0.kind == .multiGradient && $0.params.z < 0)
                || ($0.kind == .dashedRing && $0.uv.w > 0.5) || ($0.kind == .image && ($0.params.z != 0 || $0.params.w > 1))
        }
        if extended {
            try ensureExtendedReferencePipeline(target.pixelFormat)
            try ensureExtendedReferencePipeline(.rgba16Float)
        }

        let w = scene.width
        let h = scene.height
        let viewport = SIMD2<Float>(Float(w), Float(h))
        let ca = Double(RefShader.clamp01(scene.clearColor.w))
        let rootClear = MTLClearColorMake(
            Double(scene.clearColor.x) * ca,
            Double(scene.clearColor.y) * ca,
            Double(scene.clearColor.z) * ca,
            ca
        )

        var activeSurfRenderer: SurfaceRenderer? = nil
        if surfaces.isEmpty, let sr = surfaceRenderer, sr.hasPreparedSurfaces {
            try sr.prepare(draws: [], viewport: (UInt32(w), UInt32(h)), commandBuffer: commandBuffer).get()
        }
        if !surfaces.isEmpty {
            if let sr = acquireSurfaceRenderer(surfaces, pixelFormat: target.pixelFormat, synchronous: true) {
                sr.srgbBlend = scene.srgbBlend
                try sr.prepare(draws: surfaces, viewport: (UInt32(w), UInt32(h)), commandBuffer: commandBuffer).get()
                if !sr.isEmpty {
                    activeSurfRenderer = sr
                }
            }
        }
        var surfaceCursor = 0
        var backdropCount = 0

        struct TargetLevel {
            var texture: MTLTexture
            var clearColor: MTLClearColor
            var cleared: Bool
            var pending: [Primitive]
            var layerPrim: Primitive?
        }

        func flush(_ level: inout TargetLevel) {
            guard !level.cleared || !level.pending.isEmpty else { return }
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = level.texture
            pass.colorAttachments[0].loadAction = level.cleared ? .load : .clear
            pass.colorAttachments[0].storeAction = .store
            pass.colorAttachments[0].clearColor = level.clearColor
            if let enc = commandBuffer.makeRenderCommandEncoder(descriptor: pass) {
                renderEngine.frameDraws.addPass()
                let pipe: MTLRenderPipelineState
                switch level.texture.pixelFormat {
                case .bgra8Unorm: pipe = pipelineGammaSRGB
                case .rgba16Float: pipe = pipelineFloatLayer
                default: pipe = packed?.paint ?? pipelineLinearSRGB
                }
                if extended, let special = extendedReferencePipelines[level.texture.pixelFormat] {
                    enc.setRenderPipelineState(special)
                    var encoded: UInt32 = scene.srgbBlend ? 1 : 0
                    enc.setFragmentBytes(&encoded, length: MemoryLayout<UInt32>.stride, index: 1)
                } else {
                    enc.setRenderPipelineState(pipe)
                }
                if !level.pending.isEmpty {
                    var vp = viewport
                    let byteLen = level.pending.count * MemoryLayout<Primitive>.stride
                    if let primBuf = device.makeBuffer(bytes: level.pending, length: byteLen, options: .storageModeShared) {
                        enc.setVertexBuffer(primBuf, offset: 0, index: 0)
                        enc.setVertexBytes(&vp, length: MemoryLayout<SIMD2<Float>>.stride, index: 1)
                        enc.setFragmentBuffer(primBuf, offset: 0, index: 0)
                        enc.setFragmentSamplerState(samplerLinear, index: 0)
                        var glyphPage = 0
                        var imagePage = 0
                        var start = 0
                        func drawRun(through end: Int) {
                            guard end > start else { return }
                            enc.setFragmentTexture(referenceGlyphPages[glyphPage].texture, index: 0)
                            enc.setFragmentTexture(referenceImagePages[imagePage].texture, index: 1)
                            renderEngine.frameDraws.addDraws()
                            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4,
                                               instanceCount: end - start, baseInstance: start)
                        }
                        for (index, prim) in level.pending.enumerated() {
                            let requestedGlyph = prim.kind == .glyph ? prim.glyphPage : glyphPage
                            let glyph = referenceGlyphPages.indices.contains(requestedGlyph) ? requestedGlyph : 0
                            let image = prim.kind == .image ? prim.imagePage : imagePage
                            guard glyph != glyphPage || image != imagePage else { continue }
                            drawRun(through: index)
                            if referenceImagePages.indices.contains(image) {
                                start = index
                                glyphPage = glyph
                                imagePage = image
                            } else {
                                // A missing page is transparent; intervening flat-color draws still use the last bindings.
                                start = index + 1
                            }
                        }
                        drawRun(through: level.pending.count)
                    }
                }
                enc.endEncoding()
            }
            level.pending.removeAll(keepingCapacity: true)
            level.cleared = true
        }

        var stack: [TargetLevel] = [
            TargetLevel(texture: target, clearColor: rootClear, cleared: false, pending: [], layerPrim: nil)
        ]

        func flushSurfaces(upTo primIndex: UInt32) {
            guard let sr = activeSurfRenderer else { return }
            let total = sr.count
            guard surfaceCursor < total, sr.beforeInstance(at: surfaceCursor) <= primIndex else { return }
            flush(&stack[stack.count - 1])
            let tex = stack[stack.count - 1].texture
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = tex
            pass.colorAttachments[0].loadAction = .load
            pass.colorAttachments[0].storeAction = .store
            if let enc = commandBuffer.makeRenderCommandEncoder(descriptor: pass) {
                renderEngine.frameDraws.addPass()
                while surfaceCursor < total && sr.beforeInstance(at: surfaceCursor) <= primIndex {
                    sr.draw(encoder: enc, index: surfaceCursor, pixelFormat: tex.pixelFormat)
                    surfaceCursor += 1
                }
                enc.endEncoding()
            }
        }

        for (primIndex, prim) in scene.primitives.enumerated() {
            flushSurfaces(upTo: UInt32(primIndex))
            switch prim.kind {
            case .layerBegin:
                flush(&stack[stack.count - 1])
                let layerTex = try makeFloatTexture(width: w, height: h, resource: "layer")
                stack.append(
                    TargetLevel(
                        texture: layerTex,
                        clearColor: MTLClearColorMake(0, 0, 0, 0),
                        cleared: false,
                        pending: [],
                        layerPrim: prim
                    )
                )

            case .layerEnd:
                guard stack.count > 1 else { continue }
                var finished = stack.removeLast()
                flush(&finished)
                guard let lp = finished.layerPrim else { continue }
                var srcTex = finished.texture
                let blurRad = max(0, lp.params.w)
                if blurRad >= 0.5 {
                    srcTex = try blurLayerTexture(srcTex, width: w, height: h, radius: blurRad, rectBounds: lp.rect, viewport: viewport, commandBuffer: commandBuffer)
                }

                // Ensure destination target is cleared before compositing
                if !stack[stack.count - 1].cleared {
                    flush(&stack[stack.count - 1])
                }
                let dstTex = stack[stack.count - 1].texture
                let isAdd = lp.params.z >= 0.5
                // Reference scenes keep one viewport-sized source. The
                // projected compositor performs the homogeneous transform
                // and inverse sampling with a transparent texture border.
                if let transform = lp.layerTransform {
                    let clip = SIMD4(lp.clip.x, lp.clip.y, lp.clip.x + lp.clip.z, lp.clip.y + lp.clip.w)
                    var marker = RenderInstance.beginLayer(bounds: lp.rect, clip: clip, spec: LayerSpec(opacity: lp.params.x))
                    marker = marker.perspective(transform.rows.map(Float.init))
                    guard var u = ProjectedLayerUniforms(
                        instance: marker, source: SIMD4(0, 0, viewport.x, viewport.y), contentSize: viewport, hole: .zero
                    ) else { continue }
                    let pipeline = try renderEngine.layerEffectPipeline(
                        format: dstTex.pixelFormat, mode: isAdd ? .plusLighter : .normal
                    )
                    let pass = MTLRenderPassDescriptor()
                    pass.colorAttachments[0].texture = dstTex
                    pass.colorAttachments[0].loadAction = .load
                    pass.colorAttachments[0].storeAction = .store
                    if let enc = commandBuffer.makeRenderCommandEncoder(descriptor: pass) {
                        renderEngine.frameDraws.addPass()
                        var g = RenderGlobals(viewport: viewport)
                        enc.setRenderPipelineState(pipeline)
                        u.bind(enc)
                        enc.setVertexBytes(&g, length: MemoryLayout<RenderGlobals>.stride, index: 1)
                        enc.setFragmentBytes(&g, length: MemoryLayout<RenderGlobals>.stride, index: 1)
                        enc.setFragmentTexture(srcTex, index: 1)
                        renderEngine.frameDraws.addDraws()
                        enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
                        enc.endEncoding()
                    }
                    continue
                }
                let compPipe: MTLRenderPipelineState
                switch dstTex.pixelFormat {
                case .bgra8Unorm: compPipe = isAdd ? pipelineCompositeAddGamma : pipelineCompositeGamma
                case .rgba16Float: compPipe = isAdd ? pipelineCompositeAddFloat : pipelineCompositeFloat
                default:
                    compPipe = isAdd ? (packed?.additive ?? pipelineCompositeAddLinear)
                                     : (packed?.composite ?? pipelineCompositeLinear)
                }

                let pass = MTLRenderPassDescriptor()
                pass.colorAttachments[0].texture = dstTex
                pass.colorAttachments[0].loadAction = .load
                pass.colorAttachments[0].storeAction = .store
                if let enc = commandBuffer.makeRenderCommandEncoder(descriptor: pass) {
                    renderEngine.frameDraws.addPass()
                    enc.setRenderPipelineState(compPipe)
                    var vp = viewport
                    var u = LayerCompositeUniforms(
                        rect: lp.rect,
                        clip: lp.clip,
                        radii: .zero,
                        extra: SIMD4<Float>(RefShader.clamp01(lp.params.x), lp.turn, 0, 0),
                        vp: SIMD4<Float>(viewport.x, viewport.y, 0, 0)
                    )
                    enc.setVertexBytes(&vp, length: MemoryLayout<SIMD2<Float>>.stride, index: 0)
                    enc.setFragmentBytes(&u, length: MemoryLayout<LayerCompositeUniforms>.stride, index: 0)
                    enc.setFragmentTexture(srcTex, index: 0)
                    enc.setFragmentSamplerState(samplerLinear, index: 0)
                    renderEngine.frameDraws.addDraws()
                    enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
                    enc.endEncoding()
                }

            case .backdropBlur:
                guard prim.params.x > 0, prim.backdropOpacity > 0, backdropCount < MAX_BACKDROP_BLURS else { continue }
                backdropCount += 1
                flush(&stack[stack.count - 1])
                let texture = stack[stack.count - 1].texture
                var instance = RenderInstance(rect: prim.rect, radii: prim.radii, fill: SIMD4(0, 0, 0, prim.backdropOpacity),
                                              params: SIMD4(prim.params.x, KIND_BACKDROP_BLUR, 0, prim.params.w),
                                              clip: SIMD4(prim.clip.x, prim.clip.y, prim.clip.x + prim.clip.z, prim.clip.y + prim.clip.w))
                var globals = RenderGlobals(viewport: viewport)
                try renderEngine.requireBackdropBlur().encode(device: device, commandBuffer: commandBuffer, source: texture,
                                                 target: texture, targetFormat: texture.pixelFormat,
                                                 instance: instance, originOffset: .zero) { encoder in
                    encoder.setVertexBytes(&instance, length: MemoryLayout<RenderInstance>.stride, index: 0)
                    encoder.setVertexBytes(&globals, length: MemoryLayout<RenderGlobals>.stride, index: 1)
                    encoder.setFragmentBytes(&globals, length: MemoryLayout<RenderGlobals>.stride, index: 1)
                }

            default:
                stack[stack.count - 1].pending.append(prim)
            }
        }

        flushSurfaces(upTo: UInt32.max)
        flush(&stack[0])
        activeSurfRenderer?.trackSubmission(commandBuffer: commandBuffer)
    }

    // MARK: - Metal Shading Language (MSL) Uber-Shader matching `RefShader` 1:1

    internal static let mslSource = referenceSource(extended: false)
    internal static let extendedReferenceMSL = referenceSource(extended: true)

    private static func referenceSource(extended: Bool) -> String {
        let helpers = extended ? RenderShaders.extendedColorMSL + RenderShaders.slantedMSL(distance: "sd_box") + RenderShaders.decorationLineMSL : ""
        let gradientStop = extended ? """
         else if (kind == 11 && prim.params.z < 0.0) {
                float lean = prim.uv.z == 0.0 ? prim.uv.w : 0.0;
                float outerCoverage = box_cov(sd_slanted(localP, halfSize, prim.radii, lean));
                if (outerCoverage <= 0.0) return float4(0.0);
                float2 local = localP + halfSize - prim.uv.xy;
                float t;
                if (prim.uv.z > 0.0) {
                    t = length(local / max(prim.uv.zw, float2(1e-6)));
                } else if (prim.uv.z < 0.0) {
                    float horizontal = local.x < 0.0 ? -1.57079633 : 1.57079633;
                    float angle = local.y == 0.0 ? (local.x == 0.0 ? 0.0 : horizontal) : atan2(local.x, -local.y);
                    float turn = (angle - prim.uv.w) * 0.159154943;
                    t = turn - floor(turn);
                } else {
                    t = 0.5 + dot(localP, prim.uv.xy);
                }
                bool clipStart = prim.params.x >= 1.5, clipEnd = prim.params.w >= 1.5;
                float lo = clipStart ? prim.params.x - 2.0 : prim.params.x;
                float hi = clipEnd ? prim.params.w - 2.0 : prim.params.w;
                if ((clipStart && t < lo) || (clipEnd && t >= hi)) return float4(0.0);
                float u = hi <= lo + 1e-6 ? (t >= lo ? 1.0 : 0.0) : clamp((t - lo) / (hi - lo), 0.0, 1.0);
                outPremul = mix(prim.fill, prim.border, u) * outerCoverage;
            }
        """ : ""
        let styledLine = extended ? """
         else if (kind == 10 && prim.uv.w > 0.5) {
                float a = prim.fill.w * deco_line_cov(localP + halfSize, prim.rect.zw, prim.params.x, prim.uv);
                outPremul = float4(prim.fill.rgb * a, a);
            }
        """ : ""
        let imageArgs = extended ? ", uint flags, uint encoded" : ""
        let imageFlags = extended ? ", flags, encoded" : ""
        let sampleArgs = extended ? ", int wrap, float2 point" : ""
        let imageCall = extended ? ", uint(max(prim.params.z, 0.0)), encoded, int(max(prim.params.w, 0.0) + 0.5), localP + halfSize + prim.rect.xy" : ""
        let imageMask = extended ? """

                uint flags = uint(max(prim.params.z, 0.0));
                if ((flags & 2u) != 0u) tex = float4(tex.a);
                else if ((flags & 64u) != 0u) {
                    if (encoded != 0u) {
                        tex.rgb = max(float3(tex.a) - tex.rgb, float3(0.0));
                    } else if (tex.a > 0.0) {
                        float3 x = saturate(tex.rgb / tex.a);
                        float3 inv = 1.0 - select(1.055 * pow(x, float3(1.0 / 2.4)) - 0.055, 12.92 * x, x <= float3(0.0031308));
                        tex.rgb = select(pow((inv + 0.055) / 1.055, float3(2.4)), inv / 12.92, inv <= float3(0.04045)) * tex.a;
                    }
                }
        """ : ""
        let imageBounds = extended ? "wrap <= 1 && " : ""
        let wrapIndex = extended ? """
        static inline int wrappedIndex(int x, int n, int wrap) {
            if (wrap == 2) return clamp(x, 0, n - 1);
            int period = wrap == 4 ? 2 * n : n;
            int m = x % period;
            if (m < 0) m += period;
            return m >= n ? period - 1 - m : m;
        }

        """ : ""
        let imageLookup = extended ? """

            bool nearest = (flags & 4u) != 0u;
            if (wrap > 1) {
                if (any(source.zw <= float2(0.0))) return float4(0.0);
                int2 dim = int2(hi - lo) + int2(1);
                float2 at = (point - source.xy) / source.zw * float2(dim);
                if (wrap == 2) {
                    at = clamp(at, float2(-1.0), float2(dim) + 1.0);
                } else {
                    float2 period = float2(dim) * (wrap == 4 ? 2.0 : 1.0);
                    at = select(at, at - period * floor(at / period), abs(at) > float2(1048576.0));
                }
                float2 xy = at - (nearest ? 0.0 : 0.5);
                int2 b = int2(floor(xy));
                uint2 a = uint2(lo) + uint2(wrappedIndex(b.x, dim.x, wrap), wrappedIndex(b.y, dim.y, wrap));
                if (nearest) return image_texel(atlas, a, flags, encoded);
                uint2 z = uint2(lo) + uint2(wrappedIndex(b.x + 1, dim.x, wrap), wrappedIndex(b.y + 1, dim.y, wrap));
                float2 weight = fract(xy);
                return mix(mix(image_texel(atlas, a, flags, encoded), image_texel(atlas, uint2(z.x, a.y), flags, encoded), weight.x),
                           mix(image_texel(atlas, uint2(a.x, z.y), flags, encoded), image_texel(atlas, z, flags, encoded), weight.x), weight.y);
            }
            if (nearest) {
                uint2 t = uint2(clamp(floor(mix(start, end, coords)), lo, hi));
                return image_texel(atlas, t, flags, encoded);
            }
        """ : ""
        let fragmentArg = extended ? "\n    constant uint &encoded [[buffer(1)]]," : ""
        let imageColor = extended ? """

            if ((flags & 57u) != 0u) {
                if (texel.a <= 0.0) return float4(0.0);
                float3 c = texel.rgb;
                if (encoded != 0u && (flags & 16u) == 0u) {
                    c = select(pow((c + 0.055) / 1.055, float3(2.4)), c / 12.92, c <= float3(0.04045));
                } else if (encoded == 0u && (flags & 16u) != 0u) {
                    c = select(1.055 * pow(c, float3(1.0 / 2.4)) - 0.055, c * 12.92, c <= float3(0.0031308));
                }
                if ((flags & 1u) != 0u) c /= texel.a;
                c = image_linear_srgb(c, flags);
                if (encoded != 0u) {
                    c = saturate(c);
                    c = select(1.055 * pow(c, float3(1.0 / 2.4)) - 0.055, c * 12.92, c <= float3(0.0031308));
                }
                texel.rgb = c;
            }
        """ : ""
        let extendedRect = extended ? "\n        bool lean = prim.params.x >= 0.0 && prim.uv.z == 0.0 && prim.uv.w < 0.0;\n        if (lean) dOuter = sd_slanted(localP, halfSize, prim.radii, prim.uv.x);" : ""
        let extendedBorder = extended ? "\n            if (lean) dInner = dOuter + prim.params.x;" : ""
        let extendedLine = extended ? "\n        outerCov = box_cov(sd_slanted(localP, halfSize, prim.radii, prim.uv.w));" : ""
        let extendedAngle = extended ? "\n        if (prim.uv.z == 0.0) outerCov = box_cov(sd_slanted(localP, halfSize, prim.radii, prim.uv.w));" : ""
        let angleT = extended ? "prim.uv.z == 0.0 ? saturate(0.5 + dot(localP, prim.uv.xy)) : saturate(length(rel))" : "saturate(length(rel))"
        return """
    #include <metal_stdlib>
    using namespace metal;

    struct Primitive {
        float4 rect;
        float4 radii;
        float4 fill;
        float4 border;
        float4 params;
        float4 uv;
        float4 clip;
        float4 fade;
        float2 fadeOrigin;
        float turn;
        float _pad;
    };

    struct Varyings {
        float4 position [[position]];
        uint instanceId [[flat]];
    };

    vertex Varyings rune_vertex(
        uint vid [[vertex_id]],
        uint iid [[instance_id]],
        constant Primitive *prims [[buffer(0)]],
        constant float2 &viewport [[buffer(1)]]
    ) {
        Primitive p = prims[iid];
        float2 center = p.rect.xy + p.rect.zw * 0.5;
        float2 halfExt = p.rect.zw * 0.5 + float2(2.0);
        if (p.turn != 0.0) {
            float cs = abs(cos(p.turn));
            float sn = abs(sin(p.turn));
            halfExt = float2(
                p.rect.z * 0.5 * cs + p.rect.w * 0.5 * sn + 2.5,
                p.rect.z * 0.5 * sn + p.rect.w * 0.5 * cs + 2.5
            );
        }
        float2 corner = float2((vid & 1) ? 1.0 : -1.0, (vid & 2) ? 1.0 : -1.0);
        float2 px = center + corner * halfExt;
        float2 ndc = float2((px.x / viewport.x) * 2.0 - 1.0, 1.0 - (px.y / viewport.y) * 2.0);
        Varyings out;
        out.position = float4(ndc, 0.0, 1.0);
        out.instanceId = iid;
        return out;
    }

    static inline float pick_radius(float2 p, float4 radii) {
        if (p.x < 0.0) { return p.y < 0.0 ? radii.x : radii.w; }
        else           { return p.y < 0.0 ? radii.y : radii.z; }
    }

    static inline float sd_box(float2 p, float2 b, float4 radii) {
        float rawR = pick_radius(p, radii);
        float maxR = max(0.0, min(b.x, b.y));
        if (rawR >= 0.0) {
            float r = min(rawR, maxR);
            float2 q = abs(p) - b + r;
            return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
        } else {
            float r = min(-rawR, maxR);
            if (r <= 1e-4) {
                float2 q = abs(p) - b;
                return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0);
            }
            float2 q = abs(p) - b + r;
            float std_sd = length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
            float2 u = max(abs(p) - (b - r * 1.528665), 0.0) / (r * 1.528665);
            if (u.x > 0.0 && u.y > 0.0) {
                float se = (pow(pow(u.x, 2.4) + pow(u.y, 2.4), 1.0 / 2.4) - 1.0) * (r * 0.85);
                float w = saturate(min(u.x, u.y) * 2.0);
                return std_sd * (1.0 - w * 0.35) + se * (w * 0.35);
            }
            return std_sd;
        }
    }

    static inline float box_cov(float sd) { return saturate(0.5 - sd); }

    static inline float erf_approx(float x) {
        float s = x < 0.0 ? -1.0 : 1.0;
        float ax = abs(x);
        float t = 1.0 / (1.0 + 0.3275911 * ax);
        float y = 1.0 - (((((1.061405429 * t - 1.453152027) * t) + 1.421413741) * t - 0.284496736) * t + 0.254829592) * t * exp(-ax * ax);
        return s * y;
    }

    static inline float gaussian_shadow(float2 p, float2 halfSize, float4 radii, float blur) {
        if (blur <= 0.5) {
            return box_cov(sd_box(p, halfSize, radii));
        }
        float sigma = max(blur * 0.5, 0.25);
        float4 r4 = min(max(float4(0.0), abs(radii)), float4(min(halfSize.x, halfSize.y)));
        float invSqrt2Sigma = 1.0 / (1.41421356 * sigma);
        float low = max(-halfSize.y, p.y - 3.0 * sigma);
        float high = min(halfSize.y, p.y + 3.0 * sigma);
        if (low >= high) return 0.0;
        float step = (high - low) * 0.25;
        float integral = 0.0;
        for (int i = 0; i < 4; ++i) {
            float y = low + (float(i) + 0.5) * step;
            float2 c2 = select(r4.xy, r4.wz, y > 0.0);
            float2 cy = max(float2(0.0), float2(abs(y)) - (float2(halfSize.y) - c2));
            float2 xHalf = (float2(halfSize.x) - c2) + sqrt(max(float2(0.0), c2 * c2 - cy * cy));
            float xInt = 0.5 * (erf_approx((p.x + xHalf.x) * invSqrt2Sigma) - erf_approx((p.x - xHalf.y) * invSqrt2Sigma));
            float dy = (y - p.y) / sigma;
            float weight = 0.3989422804 * exp(-0.5 * dy * dy) / sigma;
            integral += xInt * weight * step;
        }
        return saturate(integral);
    }

    static inline float ring_arc(float2 p, float2 b, float r) {
        float cr = min(max(0.0, r), min(b.x, b.y));
        float sx = max(0.0, b.x - cr);
        float sy = max(0.0, b.y - cr);
        float topLen = 2.0 * sx;
        float sideLen = 2.0 * sy;
        float cornerLen = 1.5707963268 * cr;
        if (p.y <= -sy && abs(p.x) <= sx) return p.x + sx;
        if (p.x > sx && p.y < -sy) return topLen + saturate(atan2(p.x - sx, -(p.y + sy)) / 1.5707963268) * cornerLen;
        if (p.x >= sx && abs(p.y) <= sy) return topLen + cornerLen + (p.y + sy);
        if (p.x > sx && p.y > sy) return topLen + cornerLen + sideLen + saturate(atan2(p.y - sy, p.x - sx) / 1.5707963268) * cornerLen;
        if (p.y >= sy && abs(p.x) <= sx) return topLen + 2.0 * cornerLen + sideLen + (sx - p.x);
        if (p.x < -sx && p.y > sy) return 2.0 * topLen + 2.0 * cornerLen + sideLen + saturate(atan2(-(p.x + sx), p.y - sy) / 1.5707963268) * cornerLen;
        if (p.x <= -sx && abs(p.y) <= sy) return 2.0 * topLen + 3.0 * cornerLen + sideLen + (sy - p.y);
        return 2.0 * topLen + 3.0 * cornerLen + 2.0 * sideLen + saturate(atan2(-(p.y + sy), -(p.x + sx)) / 1.5707963268) * cornerLen;
    }

    \(helpers)static inline float4 image_texel(texture2d<float> atlas, uint2 pixel\(imageArgs)) {
        float4 texel = atlas.read(pixel);\(imageColor)
        return float4(texel.rgb * texel.a, texel.a);
    }

    \(wrapIndex)static inline float4 sample_image(texture2d<float> atlas, float4 uv, float4 source, float2 coords\(imageArgs)\(sampleArgs)) {
        float2 size = float2(atlas.get_width(), atlas.get_height());
        float2 start = saturate(uv.xy) * size;
        float2 end = saturate(uv.zw) * size;
        float2 lower = min(start, end);
        float2 upper = max(start, end);
        if (\(imageBounds)all(source.zw > source.xy)) {
            lower = clamp(source.xy, float2(0), size);
            upper = clamp(source.zw, float2(0), size);
        }
        // Normalizing an integer texel edge can round it just outside its atlas slot.
        float2 lo = min(floor(lower + lower * 1.1920929e-7), size - 1.0);
        float2 hi = clamp(ceil(upper - upper * 1.1920929e-7) - 1.0, lo, size - 1.0);\(imageLookup)
        float2 pixel = clamp(mix(start, end, coords) - 0.5, lo, hi);
        uint2 first = uint2(floor(pixel));
        uint2 last = min(first + uint2(1), uint2(hi));
        float2 f = fract(pixel);
        return mix(mix(image_texel(atlas, first\(imageFlags)), image_texel(atlas, uint2(last.x, first.y)\(imageFlags)), f.x),
                   mix(image_texel(atlas, uint2(first.x, last.y)\(imageFlags)), image_texel(atlas, last\(imageFlags)), f.x), f.y);
    }

    fragment float4 rune_fragment(
        Varyings in [[stage_in]],\(fragmentArg)
        constant Primitive *prims [[buffer(0)]],
        texture2d<float> glyphAtlas [[texture(0)]],
        texture2d<float> imageAtlas [[texture(1)]],
        sampler samp [[sampler(0)]]
    ) {
        Primitive prim = prims[in.instanceId];
        float2 frag = in.position.xy;

        if (prim.clip.z <= 0.0 || prim.clip.w <= 0.0) return float4(0.0);
        float clipX = saturate(min(frag.x - prim.clip.x + 0.5, (prim.clip.x + prim.clip.z) - frag.x + 0.5));
        float clipY = saturate(min(frag.y - prim.clip.y + 0.5, (prim.clip.y + prim.clip.w) - frag.y + 0.5));
        float fadeCov = clipX * clipY;
        if (fadeCov <= 0.0) return float4(0.0);

        if (prim.fade.z != 0.0) {
            float d = dot(frag - prim.fadeOrigin, prim.fade.xy) * prim.fade.z;
            fadeCov *= prim.fade.w + (1.0 - prim.fade.w) * saturate(d);
            if (fadeCov <= 0.0) return float4(0.0);
        }

        float2 center = prim.rect.xy + prim.rect.zw * 0.5;
        float2 halfSize = prim.rect.zw * 0.5;
        float2 localP = frag - center;
        if (prim.turn != 0.0) {
            float cs = cos(-prim.turn);
            float sn = sin(-prim.turn);
            localP = float2(localP.x * cs - localP.y * sn, localP.x * sn + localP.y * cs);
        }

        int kind = int(rint(prim.params.y));
        float4 outPremul = float4(0.0);

        if (kind == 0) {
            float dOuter = sd_box(localP, halfSize, prim.radii);\(extendedRect)
            float outerCov = box_cov(dOuter);
            if (outerCov <= 0.0) return float4(0.0);
            float dInner = dOuter - 10.0;
            if (prim.params.x < 0.0) {
                float4 s = prim.uv;
                float2 shift = float2((s.w - s.y) * 0.5, (s.x - s.z) * 0.5);
                float2 iHalf = max(float2(0.0), halfSize - float2((s.w + s.y) * 0.5, (s.x + s.z) * 0.5));
                float4 avgS = float4((s.x + s.w) * 0.5, (s.x + s.y) * 0.5, (s.z + s.y) * 0.5, (s.z + s.w) * 0.5);
                float4 iRad = select(min(float4(0.0), prim.radii + avgS), max(float4(0.0), prim.radii - avgS), prim.radii >= 0.0);
                dInner = sd_box(localP - shift, iHalf, iRad);
            } else if (prim.params.x > 0.0) {
                float bw = prim.params.x;
                float2 iHalf = max(float2(0.0), halfSize - bw);
                float4 iRad = select(min(float4(0.0), prim.radii + bw), max(float4(0.0), prim.radii - bw), prim.radii >= 0.0);
                dInner = sd_box(localP, iHalf, iRad);\(extendedBorder)
            }
            if (prim.border.w <= 0.0001) {
                float a = prim.fill.w * outerCov;
                outPremul = float4(prim.fill.rgb * a, a);
            } else {
                float innerCov = box_cov(dInner);
                float fillCov = (prim.border.w >= 0.999) ? box_cov((dOuter + dInner) * 0.5) : outerCov;
                float ba = prim.border.w * max(0.0, outerCov - innerCov);
                float fa = prim.fill.w * fillCov;
                float3 rgb = prim.border.rgb * ba + prim.fill.rgb * (fa * (1.0 - ba));
                outPremul = float4(rgb, ba + fa * (1.0 - ba));
            }
        } else if (kind == 1) {
            float4 boxRect = (prim.border.z > 0.0 && prim.border.w > 0.0) ? prim.border : prim.rect;
            float spread = prim.params.z;
            float2 sCenter = boxRect.xy + boxRect.zw * 0.5 + prim.uv.xy;
            float2 sHalf = max(float2(0.0), boxRect.zw * 0.5 + spread);
            float4 r4 = max(float4(0.0), abs(prim.radii) + float4(spread));
            float cov = gaussian_shadow(frag - sCenter, sHalf, r4, prim.params.x);
            if (prim.params.w > 0.5) {
                float2 cCenter = boxRect.xy + boxRect.zw * 0.5;
                cov *= (1.0 - box_cov(sd_box(frag - cCenter, boxRect.zw * 0.5, prim.radii)));
            }
            float a = prim.fill.w * cov;
            outPremul = float4(prim.fill.rgb * a, a);
        } else if (kind == 2) {
            float cov;
            if (prim.params.z == 1.0 && prim.turn == 0.0) {
                float2 offset = frag - prim.rect.xy;
                if (any(offset < 0.0) || any(offset >= prim.rect.zw)) return float4(0.0);
                float2 size = float2(glyphAtlas.get_width(), glyphAtlas.get_height());
                float2 start = prim.uv.xy * size;
                float2 texel = floor(start + abs(start) * 1.1920929e-7) + floor(offset);
                if (any(texel < 0.0) || any(texel >= size)) return float4(0.0);
                cov = glyphAtlas.read(uint2(texel)).r;
            } else {
                float2 uNorm = (localP + halfSize) / max(prim.rect.zw, float2(1e-4));
                if (uNorm.x < 0.0 || uNorm.x > 1.0 || uNorm.y < 0.0 || uNorm.y > 1.0) return float4(0.0);
                cov = glyphAtlas.sample(samp, mix(prim.uv.xy, prim.uv.zw, uNorm)).r;
            }
            if (prim.params.w > 0.0 && abs(prim.params.w - 1.0) > 1e-3) {
                cov = pow(saturate(cov), prim.params.w);
            }
            float a = prim.fill.w * cov;
            outPremul = float4(prim.fill.rgb * a, a);
        } else if (kind == 3) {
            float outerCov = box_cov(sd_box(localP, halfSize, prim.radii));
            if (outerCov <= 0.0) return float4(0.0);
            float spread = prim.params.z;
            float2 iHalf = max(float2(0.0), halfSize - spread);
            float4 r4 = max(float4(0.0), abs(prim.radii) - float4(spread));
            float lit = gaussian_shadow(localP - prim.uv.xy, iHalf, r4, prim.params.x);
            float a = prim.fill.w * outerCov * saturate(1.0 - lit);
            outPremul = float4(prim.fill.rgb * a, a);
        } else if (kind == 4) {
            float outerCov = box_cov(sd_box(localP, halfSize, prim.radii));\(extendedLine)
            if (outerCov <= 0.0) return float4(0.0);
            float2 dir = float2(cos(prim.params.z), sin(prim.params.z));
            float maxExt = abs(dir.x) * halfSize.x + abs(dir.y) * halfSize.y;
            float t = maxExt > 1e-4 ? saturate(0.5 + dot(localP, dir) / (2.0 * maxExt)) : 0.5;
            float4 col = mix(prim.fill, prim.border, t);
            if (prim.params.x > 0.0) {
                float2 innerHalf = max(float2(0.0), halfSize - prim.params.x);
                float4 innerRadii = max(float4(0.0), abs(prim.radii) - prim.params.x);
                outerCov = max(0.0, outerCov - box_cov(sd_box(localP, innerHalf, innerRadii)));
            }
            float a = col.w * outerCov;
            outPremul = float4(col.rgb * a, a);
        } else if (kind == 5) {
            float2 aPt = prim.uv.xy;
            float2 bPt = prim.uv.zw;
            float2 ab = bPt - aPt;
            float len2 = dot(ab, ab);
            float effW = max(prim.params.x, 1.0);
            float weight = saturate(prim.params.x);
            float halfW = effW * 0.5;
            float cov = 0.0;
            if (len2 < 1e-6) {
                cov = saturate(0.5 - (length(frag - aPt) - halfW)) * weight;
            } else if (prim.params.z >= 0.5) {
                float t = saturate(dot(frag - aPt, ab) / len2);
                cov = saturate(0.5 - (length(frag - (aPt + ab * t)) - halfW)) * weight;
            } else {
                float len = sqrt(len2);
                float2 dir = ab / len;
                float2 n = float2(-dir.y, dir.x);
                float2 rel = frag - (aPt + bPt) * 0.5;
                float2 q = float2(abs(dot(rel, dir)) - len * 0.5, abs(dot(rel, n)) - halfW);
                float d = length(max(q, 0.0)) + min(max(q.x, q.y), 0.0);
                cov = saturate(0.5 - d) * weight;
            }
            float alpha = prim.fill.w * cov;
            outPremul = float4(prim.fill.rgb * alpha, alpha);
        } else if (kind == 6) {
            float2 v0 = prim.uv.xy;
            float2 v1 = prim.uv.zw;
            float2 v2 = prim.fadeOrigin;
            float area2 = (v1.x - v0.x) * (v2.y - v0.y) - (v1.y - v0.y) * (v2.x - v0.x);
            if (abs(area2) < 1e-5) return float4(0.0);
            float sgn = area2 > 0.0 ? 1.0 : -1.0;
            float2 verts[3] = { v0, v1, v2 };
            int aaMask = int(rint(prim.params.x));
            float cov = 1.0;
            for (int i = 0; i < 3; ++i) {
                float2 va = verts[i];
                float2 vb = verts[(i + 1) % 3];
                float2 e = vb - va;
                float len = length(e);
                if (len < 1e-5) return float4(0.0);
                float d = (((frag.x - va.x) * e.y - (frag.y - va.y) * e.x) * sgn) / len;
                if ((aaMask & (1 << i)) != 0) {
                    cov = min(cov, saturate(0.5 - d));
                    if (cov <= 0.0) return float4(0.0);
                } else {
                    float2 oe = e * sgn;
                    bool owns = (oe.y > 0.0) || (oe.y == 0.0 && oe.x < 0.0);
                    if (d > 0.0 || (d == 0.0 && !owns)) return float4(0.0);
                }
            }
            float alpha = prim.fill.w * cov;
            outPremul = float4(prim.fill.rgb * alpha, alpha);
        } else if (kind == 7) {
            float outerCov = box_cov(sd_box(localP, halfSize, prim.radii));
            if (outerCov <= 0.0) return float4(0.0);
            float2 uNorm = saturate((localP + halfSize) / max(prim.rect.zw, float2(1e-4)));
            float4 tex = sample_image(imageAtlas, prim.uv, prim.border, uNorm\(imageCall));\(imageMask)
            outPremul = tex * float4(prim.fill.rgb, 1.0) * (prim.fill.a * outerCov);
        }\(styledLine) else if (kind == 10) {
            float bw = max(0.5, prim.params.x);
            float outerCov = box_cov(sd_box(localP, halfSize, prim.radii));
            if (outerCov <= 0.0) return float4(0.0);
            float2 iHalf = max(float2(0.0), halfSize - bw);
            float4 iRad = max(float4(0.0), abs(prim.radii) - bw);
            float ringCov = max(0.0, outerCov - box_cov(sd_box(localP, iHalf, iRad)));
            if (ringCov <= 0.0) return float4(0.0);
            float avgR = abs(pick_radius(localP, prim.radii));
            float arc = ring_arc(localP, max(float2(0.0), halfSize - bw * 0.5), max(0.0, avgR - bw * 0.5));
            float period = max(prim.params.z + prim.params.w, 1.0);
            float pos = fmod(arc + prim.uv.x, period);
            if (pos < 0.0) pos += period;
            float dCov = max(min(saturate(pos + 0.5), saturate(prim.params.z - pos + 0.5)), saturate(pos - period + prim.params.z + 0.5));
            float alpha = prim.fill.w * ringCov * dCov;
            outPremul = float4(prim.fill.rgb * alpha, alpha);
        }\(gradientStop) else if (kind == 11) {
            float outerCov = box_cov(sd_box(localP, halfSize, prim.radii));\(extendedAngle)
            if (outerCov <= 0.0) return float4(0.0);
            float2 rel = (frag - prim.uv.xy) / max(prim.uv.zw, float2(1e-3));
            float4 col = mix(prim.fill, prim.border, \(angleT));
            float a = col.w * outerCov;
            outPremul = float4(col.rgb * a, a);
        }

        return outPremul * fadeCov;
    }

    struct FullscreenVaryings {
        float4 position [[position]];
    };

    struct BlurUniforms {
        float4 bounds;
        float4 params;
    };

    struct LayerCompositeUniforms {
        float4 rect;
        float4 clip;
        float4 radii;
        float4 extra;
        float4 vp;
    };

    vertex FullscreenVaryings rune_fullscreen_vertex(
        uint vid [[vertex_id]],
        constant float2 &viewport [[buffer(0)]]
    ) {
        (void)viewport;
        float2 ndc = float2((vid & 1) ? 1.0 : -1.0, (vid & 2) ? 1.0 : -1.0);
        FullscreenVaryings out;
        out.position = float4(ndc, 0.0, 1.0);
        return out;
    }

    fragment float4 rune_blur_fragment(
        FullscreenVaryings in [[stage_in]],
        constant BlurUniforms &u [[buffer(0)]],
        texture2d<float, access::read> srcTex [[texture(0)]]
    ) {
        int2 px = int2(floor(in.position.xy));
        int minX = int(u.bounds.x);
        int minY = int(u.bounds.y);
        int maxX = int(u.bounds.z);
        int maxY = int(u.bounds.w);
        int r = int(rint(u.params.z));
        if (r <= 0 || px.x < minX || px.x > maxX || px.y < minY || px.y > maxY) {
            return srcTex.read(uint2(px));
        }
        int dx = int(rint(u.params.x));
        int dy = int(rint(u.params.y));
        float4 sum = float4(0.0);
        for (int k = -r; k <= r; ++k) {
            int sx = clamp(px.x + k * dx, minX, maxX);
            int sy = clamp(px.y + k * dy, minY, maxY);
            sum += srcTex.read(uint2(sx, sy));
        }
        return sum / float(2 * r + 1);
    }

    fragment float4 rune_layer_composite_fragment(
        FullscreenVaryings in [[stage_in]],
        constant LayerCompositeUniforms &u [[buffer(0)]],
        texture2d<float> layerTex [[texture(0)]],
        sampler samp [[sampler(0)]]
    ) {
        float2 frag = in.position.xy;
        if (u.clip.z <= 0.0 || u.clip.w <= 0.0) return float4(0.0);
        float clipX = saturate(min(frag.x - u.clip.x + 0.5, (u.clip.x + u.clip.z) - frag.x + 0.5));
        float clipY = saturate(min(frag.y - u.clip.y + 0.5, (u.clip.y + u.clip.w) - frag.y + 0.5));
        float clipCov = clipX * clipY;
        if (clipCov <= 0.0) return float4(0.0);

        float2 minB = min(u.rect.xy, u.clip.xy) - float2(2.0);
        float2 maxB = max(u.rect.xy + u.rect.zw, u.clip.xy + u.clip.zw) + float2(2.0);
        if (frag.x < minB.x || frag.x > maxB.x || frag.y < minB.y || frag.y > maxB.y) {
            return float4(0.0);
        }

        float opacity = u.extra.x;
        float turn = u.extra.y;
        float4 srcSample;
        if (turn != 0.0) {
            float2 center = u.rect.xy + u.rect.zw * 0.5;
            float2 rel = frag - center;
            float cs = cos(-turn);
            float sn = sin(-turn);
            float2 srcPos = center + float2(rel.x * cs - rel.y * sn, rel.x * sn + rel.y * cs);
            if (srcPos.x < 0.0 || srcPos.x >= u.vp.x || srcPos.y < 0.0 || srcPos.y >= u.vp.y) {
                return float4(0.0);
            }
            srcSample = layerTex.sample(samp, srcPos / u.vp.xy);
        } else {
            srcSample = layerTex.read(uint2(floor(frag)));
        }
        return srcSample * (opacity * clipCov);
    }

    fragment float4 rune_backdrop_fragment(
        FullscreenVaryings in [[stage_in]],
        constant LayerCompositeUniforms &u [[buffer(0)]],
        texture2d<float, access::read> snapTex [[texture(0)]],
        texture2d<float, access::read> blurredTex [[texture(1)]]
    ) {
        int2 px = int2(floor(in.position.xy));
        float4 dst = snapTex.read(uint2(px));
        if (u.clip.z <= 0.0 || u.clip.w <= 0.0) return dst;
        float2 frag = in.position.xy;
        float clipX = saturate(min(frag.x - u.clip.x + 0.5, (u.clip.x + u.clip.z) - frag.x + 0.5));
        float clipY = saturate(min(frag.y - u.clip.y + 0.5, (u.clip.y + u.clip.w) - frag.y + 0.5));
        float clipCov = clipX * clipY;
        if (clipCov <= 0.0) return dst;

        float2 center = u.rect.xy + u.rect.zw * 0.5;
        float2 halfSize = u.rect.zw * 0.5;
        float cov = box_cov(sd_box(frag - center, halfSize, u.radii)) * clipCov;
        if (cov <= 0.0) return dst;
        float4 blurred = blurredTex.read(uint2(px));
        return dst * (1.0 - cov) + blurred * cov;
    }

    struct SpringTrack {
        float4 abcd;
        float2 rates;
        float goal;
        uint kind;
        float2 start;
        float duration;
        float pad;
    };

    struct SpringNode {
        SpringTrack x;
        SpringTrack y;
        SpringTrack opacity;
    };

    inline float spring_exp(float x) {
        if (x < -87.0) return 0.0;
        float xc = clamp(x, -87.0, 88.0);
        float k = round(xc * 1.4426950408889634);
        float r = fma(-k, 0.0000014286068, fma(-k, 0.69314575, xc));
        float r2 = r * r;
        float a = 1.0 + r;
        float b = fma(r, 1.0 / 6.0, 0.5);
        float c = fma(r, 1.0 / 120.0, 1.0 / 24.0);
        float p = fma(r2, fma(r2, fma(r2, 1.0 / 720.0, c), b), a);
        return p * as_type<float>(uint(int(k) + 127) << 23u);
    }

    inline float2 spring_sample(SpringTrack s, float2 time) {
        float whole = float(int(time.x) - int(s.start.x));
        float t = max(whole + (time.y - s.start.y), 0.0);
        if (s.kind == 0u || t >= s.duration) return float2(s.goal, 0.0);
        float4 c = s.abcd;
        if (s.kind == 1u) {
            float e = exp(-s.rates.x * t);
            float co = cos(s.rates.y * t);
            float si = sin(s.rates.y * t);
            return float2(s.goal + e * (c.x * co + c.y * si), e * (c.z * co + c.w * si));
        }
        if (s.kind == 2u) {
            float e = exp(-s.rates.x * t);
            return float2(s.goal + (c.x + c.y * t) * e, (c.z + c.w * t) * e);
        }
        float e1 = spring_exp(c.z * t);
        float e2 = spring_exp(c.w * t);
        return float2(s.goal + (c.x * e1 + c.y * e2), c.x * c.z * e1 + c.y * c.w * e2);
    }

    kernel void rune_springs_compute(
        device const SpringNode *nodes [[buffer(0)]],
        device float4 *outputs [[buffer(1)]],
        constant float2 &time [[buffer(2)]],
        uint gid [[thread_position_in_grid]]
    ) {
        SpringNode n = nodes[gid];
        float x = spring_sample(n.x, time).x;
        float y = spring_sample(n.y, time).x;
        float op = clamp(spring_sample(n.opacity, time).x, 0.0, 1.0);
        outputs[gid] = float4(x, y, op, 0.0);
    }
    """
    }
}
#endif

// MARK: - Loop Pixel Check Damage Lock Coordination (`crates/rune/src/render/pixel_check.rs`, `419e0c3a5`)

/// Coordinates `RUNE_LOOP_CHECK=2` scratch readback targets around a renderer's damage lock.
///
/// Mirrors `Renderer::pixel_check_arm` (`419e0c3a5`): resolving waits on GPU completion and
/// creating/dropping readback targets allocates or retires GPU textures, so none of those
/// operations ever execute while holding the damage lock.
public final class PixelCheckArmCoordinator<Check: AnyObject>: @unchecked Sendable {
    public struct Spec: Equatable, Sendable {
        public var width: UInt32
        public var height: UInt32
        public var format: UInt32

        public init(width: UInt32, height: UInt32, format: UInt32) {
            self.width = width
            self.height = height
            self.format = format
        }
    }

    private struct DamageState {
        var pixel: (check: Check, spec: Spec)? = nil
        var looped: Bool = false
    }

    private let damageLock = NSLock()
    private var state = DamageState()

    public init() {}

    /// True if the damage lock can be acquired immediately without blocking (for concurrency verification).
    internal func tryAcquireDamageLockForTesting() -> Bool {
        guard damageLock.try() else { return false }
        damageLock.unlock()
        return true
    }

    /// Snapshot of whether the current damage cycle was marked `looped`.
    public var isLooped: Bool {
        damageLock.lock()
        defer { damageLock.unlock() }
        return state.looped
    }

    /// Currently installed pixel-check spec, if any.
    public var installedSpec: Spec? {
        damageLock.lock()
        defer { damageLock.unlock() }
        return state.pixel?.spec
    }

    /// Arms a loop-only pixel check for `spec`, resolving any previous check and allocating a
    /// matching target outside `damageLock` (`render/pixel_check.rs::pixel_check_arm`, `419e0c3a5`).
    public func arm(
        spec: Spec,
        resolve: (Check) -> Void,
        create: (Spec) -> Check,
        dispose: ((Check) -> Void)? = nil
    ) {
        // Resolving waits on the GPU and creating/dropping allocates or retires textures:
        // never hold `damageLock` across those steps.
        damageLock.lock()
        var current = state.pixel
        state.pixel = nil
        damageLock.unlock()

        if let existing = current {
            resolve(existing.check)
        }
        if current?.spec != spec {
            if let old = current {
                current = nil
                dispose?(old.check)
            }
            current = (create(spec), spec)
        }

        let stale: Check?
        damageLock.lock()
        state.looped = true
        if state.pixel?.spec != spec, let fresh = current {
            stale = state.pixel?.check
            state.pixel = fresh
        } else {
            stale = current?.check
        }
        damageLock.unlock()

        if let stale {
            dispose?(stale)
        }
    }
}
