import Foundation

#if canImport(Metal)
@preconcurrency import Metal

// MARK: - Metal pipeline cache + pass for `El.shader` (`render/element_shader.rs` `Cache`/`Scratch`)

/// Bounded LRU cache of compiled element-shader pipelines keyed by `ShaderSpec.contentHash`.
///
/// A spec that fails WGSL translation or MSL compilation is remembered as broken (the element
/// draws unshaded) and logged once, like upstream's `CompileState::Broken`.
final class MetalElementShaderCache {
    enum State {
        case working(MTLRenderPipelineState)
        case broken
    }

    struct Entry {
        var hash: UInt64
        var lastUsed: UInt64
        var state: State
    }

    private(set) var entries: [Entry] = []
    private var stamp: UInt64 = 0
    let sampler: MTLSamplerState

    init?(device: MTLDevice) {
        let desc = MTLSamplerDescriptor()
        desc.minFilter = .linear
        desc.magFilter = .linear
        desc.sAddressMode = .clampToEdge
        desc.tAddressMode = .clampToEdge
        desc.rAddressMode = .clampToEdge
        guard let sampler = device.makeSamplerState(descriptor: desc) else { return nil }
        self.sampler = sampler
    }

    var count: Int { entries.count }

    func isBroken(_ hash: UInt64) -> Bool {
        entries.contains { entry in
            if entry.hash == hash, case .broken = entry.state { return true }
            return false
        }
    }

    /// Compiles or fetches the pipeline for `spec`; nil when it is broken.
    func pipeline(for spec: ShaderSpec, device: MTLDevice, format: MTLPixelFormat) -> MTLRenderPipelineState? {
        stamp &+= 1
        let hash = spec.contentHash
        if let idx = entries.firstIndex(where: { $0.hash == hash }) {
            entries[idx].lastUsed = stamp
            if case .working(let p) = entries[idx].state { return p }
            return nil
        }
        if entries.count >= maxShaderPipelines,
           let oldest = entries.indices.min(by: { entries[$0].lastUsed < entries[$1].lastUsed }) {
            entries.swapAt(oldest, entries.count - 1)
            entries.removeLast()
        }
        let state = Self.compile(spec, device: device, format: format)
        entries.append(Entry(hash: hash, lastUsed: stamp, state: state))
        if case .working(let p) = state { return p }
        return nil
    }

    static func compile(_ spec: ShaderSpec, device: MTLDevice, format: MTLPixelFormat) -> State {
        do {
            let source = try ElementShaderMSL.source(for: spec)
            let options = MTLCompileOptions()
            let library = try device.makeLibrary(source: source, options: options)
            guard let vs = library.makeFunction(name: elementShaderMSLVertexName),
                  let fs = library.makeFunction(name: elementShaderMSLFragmentName) else {
                throw ElementShaderSourceError("missing entry functions")
            }
            let desc = MTLRenderPipelineDescriptor()
            desc.label = "rune.element.shader"
            desc.vertexFunction = vs
            desc.fragmentFunction = fs
            desc.colorAttachments[0].pixelFormat = format
            desc.colorAttachments[0].isBlendingEnabled = false
            return .working(try device.makeRenderPipelineState(descriptor: desc))
        } catch {
            reportCompileError(String(describing: error))
            return .broken
        }
    }

    static func reportCompileError(_ why: String) {
        let line = why.split(separator: "\n").prefix(6).joined(separator: " | ")
        FileHandle.standardError.write(Data("rune: element shader failed to compile (\(line)); drawing element unshaded\n".utf8))
    }

    /// Runs `draw` reading `source` (the isolated layer, origin `layerOrigin`, `contentSize`
    /// device pixels in use) into a fresh pooled texture of the same size, returning it.
    func encode(
        draw: ElementShaderDraw,
        source: MTLTexture,
        layerOrigin: SIMD2<Float>,
        contentSize: SIMD2<Float>,
        srgbBlend: Bool,
        device: MTLDevice,
        commandBuffer: MTLCommandBuffer,
        pool: LayersPool
    ) -> MTLTexture? {
        guard contentSize.x > 0, contentSize.y > 0,
              let pipeline = pipeline(for: draw.spec, device: device, format: source.pixelFormat),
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
        var block = draw.uniformBlock(
            layerRect: SIMD4<Float>(layerOrigin.x, layerOrigin.y, Float(w), Float(h)),
            srgbBlend: srgbBlend
        )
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
    /// Runs the `El.shader` pass for the isolated layer `scopeIndex` of `frame`, if it has one,
    /// returning the shaded texture to composite instead of `source` (nil: draw unshaded).
    func encodeElementShader(
        frame: RenderFrame,
        scopeIndex: Int?,
        source: MTLTexture,
        layerOrigin: SIMD2<Float>,
        contentSize: SIMD2<Float>,
        device: MTLDevice,
        commandBuffer: MTLCommandBuffer
    ) -> MTLTexture? {
        guard let scopeIndex, !frame.elementShaders.isEmpty,
              let draw = frame.elementShaders.first(where: { self.scopeIndex(forBeginInstance: Int($0.layerInstance)) == scopeIndex })
        else { return nil }
        if elementShaderCache == nil { elementShaderCache = MetalElementShaderCache(device: device) }
        return elementShaderCache?.encode(
            draw: draw, source: source, layerOrigin: layerOrigin, contentSize: contentSize,
            srgbBlend: frame.srgbBlend, device: device, commandBuffer: commandBuffer, pool: self
        )
    }
}
#endif
