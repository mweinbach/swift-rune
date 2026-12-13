import Foundation

#if canImport(Metal)
@preconcurrency import Metal

// MARK: - Metal pipeline cache + pass for `El.shader` (`render/element_shader.rs` `Cache`/`Scratch`)

/// Bounded LRU cache of compiled element-shader pipelines keyed by `ShaderSpec.contentHash`.
///
/// A spec that fails WGSL translation or MSL compilation is remembered as broken (the element
/// draws unshaded) and logged once, like upstream's `CompileState::Broken`.
final class MetalElementShaderCache {
    struct Pipeline: @unchecked Sendable {
        let value: MTLRenderPipelineState
    }

    private final class Shared: @unchecked Sendable {
        let device: MTLDevice
        let sampler: MTLSamplerState
        let pipelines = ElementShaderDeviceCache<Pipeline>(retainsBase: true)

        init?(device: MTLDevice) {
            let desc = MTLSamplerDescriptor()
            desc.minFilter = .linear
            desc.magFilter = .linear
            desc.sAddressMode = .clampToEdge
            desc.tAddressMode = .clampToEdge
            desc.rAddressMode = .clampToEdge
            guard let sampler = device.makeSamplerState(descriptor: desc) else { return nil }
            self.device = device
            self.sampler = sampler
        }

        func compile(_ spec: ShaderSpec, format: MTLPixelFormat,
                     token: ElementShaderCompileToken) throws -> Pipeline {
            try ShaderLibraryCache.withCompiler(on: device) {
                try autoreleasepool { try build(spec, format: format, token: token) }
            }
        }

        private func build(_ spec: ShaderSpec, format: MTLPixelFormat,
                           token: ElementShaderCompileToken) throws -> Pipeline {
            let features = MetalCapabilities(device: device, includeCounters: false).features
            let source = try ElementShaderMSL.source(for: spec, features: features)
            if token.isCancelled { throw CancellationError() }
            let library = try MetalShaderVersion.makeLibrary(source: source, on: device)
            guard let vs = library.makeFunction(name: elementShaderMSLVertexName),
                  let fs = library.makeFunction(name: elementShaderMSLFragmentName) else {
                throw ElementShaderSourceError("missing entry functions")
            }
            if token.isCancelled { throw CancellationError() }
            let desc = MTLRenderPipelineDescriptor()
            desc.label = "rune.element.shader"
            desc.vertexFunction = vs
            desc.fragmentFunction = fs
            desc.colorAttachments[0].pixelFormat = format
            desc.colorAttachments[0].isBlendingEnabled = false
            return Pipeline(value: try device.makeRenderPipelineState(descriptor: desc))
        }
    }

    /// The last renderer using a device releases its sampler and pipelines.
    /// Driver calls remain outside the registry lock.
    private final class Registry: @unchecked Sendable {
        private struct Slot { weak var value: Shared? }
        private var slots: [ObjectIdentifier: Slot] = [:]
        private let lock = NSLock()

        func acquire(_ device: MTLDevice) -> Shared? {
            if DevicePipelineRegistry.isBypassed { return Shared(device: device) }
            let key = ObjectIdentifier(device)
            if let shared = lock.withLock({ slots[key]?.value }) { return shared }
            guard let shared = Shared(device: device) else { return nil }
            return lock.withLock {
                if let found = slots[key]?.value { return found }
                slots = slots.filter { $0.value.value != nil }
                slots[key] = Slot(value: shared)
                return shared
            }
        }

        func evict(_ device: MTLDevice) {
            _ = lock.withLock { slots.removeValue(forKey: ObjectIdentifier(device)) }
        }
    }

    private static let registry = Registry()
    static func evict(device: MTLDevice) { registry.evict(device) }
    private let shared: Shared
    let compiler: ElementShaderCompiler<Pipeline>
    var sampler: MTLSamplerState { shared.sampler }
    var count: Int { compiler.count }
    func isBroken(_ hash: UInt64) -> Bool { compiler.isBroken(hash) }

    init?(device: MTLDevice) {
        guard let shared = Self.registry.acquire(device) else { return nil }
        self.shared = shared
        compiler = ElementShaderCompiler(shared: shared.pipelines, report: Self.reportCompileError) { spec, raw, token in
            guard let format = MTLPixelFormat(rawValue: UInt(raw)) else {
                throw ElementShaderSourceError("invalid layer format")
            }
            return try shared.compile(spec, format: format, token: token)
        }
    }

    func pipeline(for spec: ShaderSpec, device: MTLDevice, format: MTLPixelFormat,
                  wake: Waker? = nil, sync: Bool = false) -> MTLRenderPipelineState? {
        guard device === shared.device else { return nil }
        return compiler.pipeline(for: spec, format: UInt64(format.rawValue), wake: wake, sync: sync)?.value
    }

    static func reportCompileError(_ why: String) {
        let line = why.split(separator: "\n").prefix(6).joined(separator: " | ")
        FileHandle.standardError.write(Data("rune: element shader failed to compile (\(line)); drawing element unshaded\n".utf8))
    }

    /// Runs `draw` reading `source` (the isolated layer, origin `layerOrigin`, `contentSize`
    /// device pixels in use) into a fresh pooled texture of the same size, returning it.
    func encode(
        draw: ElementShaderDraw,
        pipeline: MTLRenderPipelineState,
        source: MTLTexture,
        images: [MTLTexture], missing: MTLTexture?,
        layerOrigin: SIMD2<Float>,
        contentSize: SIMD2<Float>,
        srgbBlend: Bool,
        device: MTLDevice,
        commandBuffer: MTLCommandBuffer,
        pool: LayersPool
    ) -> MTLTexture? {
        guard contentSize.x > 0, contentSize.y > 0,
              let target = pool.acquireTarget(device: device, width: source.width, height: source.height,
                                              format: source.pixelFormat, label: "rune.element.shader", bucketed: false)
        else { return nil }
        let rpd = MTLRenderPassDescriptor()
        rpd.colorAttachments[0].texture = target
        rpd.colorAttachments[0].loadAction = .clear
        rpd.colorAttachments[0].storeAction = .store
        rpd.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        guard let enc = commandBuffer.makeRenderCommandEncoder(descriptor: rpd) else {
            pool.recycleTarget(target)
            return nil
        }
        enc.label = "rune.element.shader"
        let w = min(Double(contentSize.x), Double(target.width))
        let h = min(Double(contentSize.y), Double(target.height))
        enc.setViewport(MTLViewport(originX: 0, originY: 0, width: w, height: h, znear: 0, zfar: 1))
        enc.setRenderPipelineState(pipeline)
        var boundMask: UInt8 = 0
        for (index, slot) in draw.textures.enumerated() {
            if let page = slot.page, let pageIndex = Int(exactly: page), images.indices.contains(pageIndex) {
                enc.setFragmentTexture(images[pageIndex], index: index + 1)
                boundMask |= 1 << index
            } else {
                enc.setFragmentTexture(missing, index: index + 1)
            }
        }
        var block = draw.uniformBlockWithBound(
            layerRect: SIMD4<Float>(layerOrigin.x, layerOrigin.y, Float(w), Float(h)),
            srgbBlend: srgbBlend, boundMask: boundMask
        )
        // Match the main renderer's transfer correction when a page
        // contains a mix of sRGB and linear texels. Direct compressed
        // bindings already use the pixel format of their source.
        for (index, slot) in draw.textures.enumerated() {
            guard let page = slot.page, images.indices.contains(Int(page)) else { continue }
            let format = images[Int(page)].pixelFormat
            let linear = slot.flags & IMAGE_FLAG_LINEAR != 0
            let needsTransfer = linear ? format == .rgba8Unorm_srgb : format == .rgba8Unorm
            if needsTransfer {
                block[76 + 12 * index + 10] |= 256
            }
        }
        block.withUnsafeMutableBytes { raw in
            enc.setVertexBytes(raw.baseAddress!, length: raw.count, index: 0)
            enc.setFragmentBytes(raw.baseAddress!, length: raw.count, index: 0)
        }
        enc.setFragmentTexture(source, index: 0)
        enc.setFragmentSamplerState(sampler, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
        return target
    }
}

extension LayersPool {
    func shaderCache(on device: MTLDevice) -> MetalElementShaderCache? {
        if elementShaderCache == nil { elementShaderCache = MetalElementShaderCache(device: device) }
        return elementShaderCache
    }
}

/// Pin a single outcome for every shader used in one frame. A worker can
/// complete while siblings are being encoded. Draining that completion
/// for a different shader must not admit a provisional parent texture or
/// shade only some of the siblings.
struct MetalFrameElementShaders {
    private enum Outcome {
        case ready(MTLRenderPipelineState)
        case unavailable(checking: Bool)
    }
    private var indices: [UInt32: Int] = [:]
    private var programs: [ElementShaderPipelineKey: Outcome] = [:]

    init(_ frame: RenderFrame) {
        for (index, draw) in frame.elementShaders.enumerated() {
            indices[draw.layerInstance] = index
        }
    }

    mutating func encode(
        frame: RenderFrame,
        beginIndex: UInt32?,
        source: MTLTexture,
        images: [MTLTexture], missing: MTLTexture?,
        layerOrigin: SIMD2<Float>,
        contentSize: SIMD2<Float>,
        device: MTLDevice,
        commandBuffer: MTLCommandBuffer,
        pool: LayersPool
    ) -> (texture: MTLTexture?, pending: Bool, hidden: Bool) {
        guard let beginIndex, let index = indices[beginIndex],
              let cache = pool.shaderCache(on: device) else { return (nil, false, false) }
        let draw = frame.elementShaders[index]
        let key = ElementShaderPipelineKey(contentHash: draw.spec.contentHash, format: UInt64(source.pixelFormat.rawValue))
        let outcome: Outcome
        if let existing = programs[key] {
            outcome = existing
        } else {
            if let pipeline = cache.pipeline(for: draw.spec, device: device, format: source.pixelFormat,
                                             wake: pool.elementShaderWake, sync: pool.syncElementShaders) {
                outcome = .ready(pipeline)
            } else {
                outcome = .unavailable(checking: !cache.isBroken(key.contentHash))
            }
            programs[key] = outcome
        }
        switch outcome {
        case .unavailable(let checking):
            return (nil, checking, checking && draw.pending == .hidden)
        case .ready(let pipeline):
            let texture = cache.encode(draw: draw, pipeline: pipeline, source: source,
                images: images, missing: missing,
                layerOrigin: layerOrigin, contentSize: contentSize, srgbBlend: frame.srgbBlend,
                device: device, commandBuffer: commandBuffer, pool: pool)
            return (texture, texture == nil, false)
        }
    }
}

#if canImport(QuartzCore)
public extension MetalRenderer {
    func shaderStatus(_ spec: ShaderSpec) -> ShaderStatus { shaderStatusByHash(spec.contentHash) }

    func shaderStatusByHash(_ hash: UInt64) -> ShaderStatus {
        guard !gpuTracker.isLostOrTerminalFailed else { return .pending }
        let pool = renderEngine.layersPool
        return pool.shaderCache(on: device)?.compiler.shaderStatusByHash(
            hash, format: UInt64(pool.layerFormat.rawValue)) ?? .pending
    }

    func syncElementShaderStatuses(watched: [UInt64], report: (UInt64, ShaderStatus) -> Void) {
        let pool = renderEngine.layersPool
        guard !gpuTracker.isLostOrTerminalFailed,
              pool.elementShaderCache != nil || !watched.isEmpty else { return }
        pool.shaderCache(on: device)?.compiler.syncStatuses(
            format: UInt64(pool.layerFormat.rawValue), watched: watched,
            wake: pool.elementShaderWake, report: report)
    }

    func watchElementShaders(_ watched: [UInt64], report: (UInt64, ShaderStatus) -> Void) {
        syncElementShaderStatuses(watched: watched) { hash, status in
            if watched.contains(hash) { report(hash, status) }
        }
    }

    func setFrameWake(_ wake: Waker?) { renderEngine.layersPool.elementShaderWake = wake }
    func setSyncElementShaders(_ sync: Bool) { renderEngine.layersPool.syncElementShaders = sync }

    internal func withSyncElementShaders<T>(_ body: () throws -> T) rethrows -> T {
        let previous = renderEngine.layersPool.syncElementShaders
        setSyncElementShaders(true)
        defer { setSyncElementShaders(previous) }
        return try body()
    }

    func setPrewarmShaders(_ specs: some Sequence<ShaderSpec>) {
        renderEngine.layersPool.shaderCache(on: device)?.compiler.setPrewarmShaders(specs)
    }

    var prewarmShaders: [ShaderSpec] {
        renderEngine.layersPool.elementShaderCache?.compiler.prewarmShaders ?? []
    }

    func prewarmShader(_ spec: ShaderSpec) {
        guard !gpuTracker.isLostOrTerminalFailed else { return }
        renderEngine.layersPool.shaderCache(on: device)?.compiler.prewarmShader(
            spec, format: UInt64(renderEngine.layersPool.layerFormat.rawValue))
    }

    func warmElementShaders() {
        guard !gpuTracker.isLostOrTerminalFailed else { return }
        renderEngine.layersPool.elementShaderCache?.compiler.warmElementShaders(
            format: UInt64(renderEngine.layersPool.layerFormat.rawValue))
    }

    internal func takeElementShaderRefresh() -> Bool {
        renderEngine.layersPool.elementShaderCache?.compiler.takeRefresh() == true
    }

    var uberShader: String { renderEngine.outlineText.uberShader }

    var retainCPUForHandover: Bool { renderEngine.uploader.retainCPUForHandover }

    func setRetainCPUForHandover(_ enabled: Bool) {
        renderEngine.uploader.retainCPUForHandover = enabled
    }

    /// Apply this renderer's outline decision when taking ownership of a text atlas.
    func attachText(_ atlas: GlyphAtlas) {
        let rows = gpuHandle()?.limits.maxTextureDimension2D ?? OutlineStore.maxRows
        let support = renderEngine.outlineText.support
        atlas.withOutlineStore {
            $0.setSupport(support.forHandover(retainCPUForHandover))
            $0.setMaxTextureRows(rows)
        }
    }

    internal func takeAsyncPipelineRefresh() -> Bool {
        let shader = takeElementShaderRefresh()
        let compact = renderEngine.pollCompactGlyphs()
        let lcd = renderEngine.outlineText.pollSubpixel()
        if lcd {
            invalidatePoseBindings()
            invalidateDamage()
        }
        return pollSurfaceBuild() || shader || lcd || compact
    }

    var elementShadersPending: Bool {
        renderEngine.layersPool.elementShaderCache?.compiler.checking == true
    }

    var asyncPipelinesPending: Bool {
        surfacesPending || elementShadersPending || renderEngine.outlineText.subpixelPending
            || !renderEngine.pendingCompact.isEmpty
            || BreakerFeature.allCases.contains {
            if case .checking = renderEngine.breakers.health(for: $0) { return true }
            return false
        }
    }

    func waitCompactGlyphs() { renderEngine.pollCompactGlyphs(wait: true) }
    func waitElementShaders() { renderEngine.layersPool.elementShaderCache?.compiler.waitElementShaders() }
}
#endif
#endif
