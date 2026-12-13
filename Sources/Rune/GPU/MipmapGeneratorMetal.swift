#if canImport(Metal)
@preconcurrency import Metal

public extension MipmapGenerator {
    /// Records work into the supplied command buffer. Cubemaps and 2D arrays
    /// are filtered independently per face or slice.
    func generate(
        _ commands: MTLCommandBuffer, texture: MTLTexture, format: GpuTextureFormat? = nil,
        usage: GpuTextureUsage? = nil, initialization: LazyTextureInit.Tracker? = nil
    ) throws {
        try backend.generate(commands, texture: texture, format: format, usage: usage, initialization: initialization)
    }
}

public func generateMipmaps(
    device: MTLDevice, commands: MTLCommandBuffer, texture: MTLTexture
) throws {
    try MipmapGenerator(device: device).generate(commands, texture: texture)
}

final class MetalMipmapBackend {
    private let device: MTLDevice
    private let features: GpuRequiredFeatures
    private var library: MTLLibrary?
    private lazy var clear = MetalTextureClearEncoder(device: device)
    private var pipelines: [GpuTextureFormat: MTLRenderPipelineState] = [:]
    var cachedPipelineCount: Int { pipelines.count }

    init(device: MTLDevice, features: GpuRequiredFeatures?) {
        self.device = device
        let supported = MetalCapabilities(device: device, includeCounters: false).features
        self.features = features?.intersection(supported) ?? supported
    }

    private static let downsample = """
    #include <metal_stdlib>
    using namespace metal;
    struct MipVertex { float4 position [[position]]; float2 uv; };
    vertex MipVertex runeMipVertex(uint index [[vertex_id]]) {
        float x = float((index & 1u) << 2u) - 1.0f;
        float y = float((index & 2u) << 1u) - 1.0f;
        return MipVertex { float4(x, y, 0, 1), float2(x * .5f + .5f, .5f - y * .5f) };
    }
    fragment float4 runeMipColor(MipVertex in [[stage_in]], texture2d<float> source [[texture(0)]]) {
        constexpr sampler linearSampler(coord::normalized, address::clamp_to_edge, filter::linear);
        return source.sample(linearSampler, in.uv, level(0));
    }
    """

    private func pipeline(_ format: GpuTextureFormat) throws -> MTLRenderPipelineState {
        if let cached = pipelines[format] { return cached }
        guard let pixel = format.metalPixelFormat else { throw MipmapError.unsupportedFormat(format) }
        if library == nil {
            library = try MetalShaderVersion.makeLibrary(source: Self.downsample, on: device)
        }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = "rune.mipmap.\(format.rawValue)"
        descriptor.vertexFunction = library?.makeFunction(name: "runeMipVertex")
        descriptor.fragmentFunction = library?.makeFunction(name: "runeMipColor")
        descriptor.colorAttachments[0].pixelFormat = pixel
        let result = try device.makeRenderPipelineState(descriptor: descriptor)
        pipelines[format] = result
        return result
    }

    func generate(
        _ commands: MTLCommandBuffer, texture: MTLTexture,
        format requestedFormat: GpuTextureFormat?, usage requestedUsage: GpuTextureUsage?,
        initialization: LazyTextureInit.Tracker?
    ) throws {
        guard commands.device === device, texture.device === device else { throw MipmapError.deviceMismatch }
        guard !texture.isFramebufferOnly,
              let format = requestedFormat ?? GpuTextureFormat.allCases.first(where: {
                  $0.metalPixelFormatValue == texture.pixelFormat.rawValue
              }), let target = MetalWriteCheck.Target(texture: texture, format: format)
        else { throw MipmapError.invalidTexture }
        var available: GpuTextureUsage = []
        if texture.usage.isEmpty || texture.usage.contains(.renderTarget) { available.insert(.renderAttachment) }
        if texture.usage.isEmpty || texture.usage.contains(.shaderRead) { available.insert(.textureBinding) }
        let usage = requestedUsage?.intersection(available) ?? available
        guard let strategy = try MipmapGenerator.selectStrategy(
            nativeMetal: true, format: format, dimension: target.dimension, sampleCount: target.samples,
            mipLevelCount: target.mips, usage: usage, features: features
        ) else { return }
        let layers = target.dimension == .d3 ? 1 : target.size.depthOrArrayLayers
        if let initialization, initialization.hasUninit {
            for layer in 0..<layers where initialization.isUninit(.init(mip: 0, layer: layer)) {
                try clear.clear(commands, texture: texture, format: format,
                                range: .init(mipLevelCount: 1, baseArrayLayer: layer, arrayLayerCount: 1),
                                initialization: initialization)
            }
        }
        switch strategy {
        case .metalBlit:
            guard let blit = commands.makeRuneBlitCommandEncoder() else { throw MipmapError.invalidTexture }
            blit.label = "rune.generate_mipmaps"
            blit.generateMipmaps(for: texture)
            blit.endEncoding()
        case .renderPass:
            let state = try pipeline(format)
            for layer in 0..<Int(target.size.depthOrArrayLayers) {
                for level in 1..<Int(target.mips) {
                    // Restrict the sample view to the preceding level. Sampling
                    // the full parent while writing to a child aliases the pass.
                    guard let view = texture.makeTextureView(
                        pixelFormat: texture.pixelFormat, textureType: .type2D,
                        levels: (level - 1)..<level, slices: layer..<(layer + 1)
                    ) else { throw MipmapError.invalidTexture }
                    let pass = MTLRenderPassDescriptor()
                    pass.colorAttachments[0].texture = texture
                    pass.colorAttachments[0].level = level
                    pass.colorAttachments[0].slice = layer
                    pass.colorAttachments[0].loadAction = .dontCare
                    pass.colorAttachments[0].storeAction = .store
                    guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else {
                        throw MipmapError.invalidTexture
                    }
                    encoder.label = "rune.mipmap.downsample"
                    encoder.setRenderPipelineState(state)
                    encoder.setFragmentTexture(view, index: 0)
                    encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                    encoder.endEncoding()
                }
            }
        }
        _ = initialization?.step(.writeFull(.init(baseMip: 1, mips: target.mips - 1, baseLayer: 0, layers: layers)))
    }
}
#endif
