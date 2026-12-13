#if canImport(Metal)
@preconcurrency import Metal

private extension GpuTextureViewDimension {
    func metalType(samples: UInt32) -> MTLTextureType {
        switch self {
        case .d1: return .type1D
        case .d2: return samples > 1 ? .type2DMultisample : .type2D
        case .d2Array: return samples > 1 ? .type2DMultisampleArray : .type2DArray
        case .cube: return .typeCube
        case .cubeArray: return .typeCubeArray
        case .d3: return .type3D
        }
    }
}

/// An owning Metal texture. Views share its use counter and translate lazy
/// clears back into the same physical mip and array coordinates.
public final class MetalTextureResource {
    public let texture: MTLTexture
    public let plan: GpuTexturePlan
    public let initialization: LazyTextureInit.Tracker?
    public let uses: MetalResourceUseCounter?
    private let externalOwner: AnyObject?

    /// Wrap storage supplied by an embedder without clearing its contents.
    /// The driver texture supplies the real dimensions and all derived views
    /// retain the imported allocation and its owner.
    public init(importing texture: MTLTexture, format: GpuTextureFormat, usage: GpuTextureUsage,
                viewFormats: [GpuTextureFormat] = [], owner: AnyObject? = nil) throws {
        guard let target = MetalWriteCheck.Target(texture: texture, format: format), !texture.isFramebufferOnly else {
            throw GpuValidationError("Imported Metal texture has an incompatible format or framebuffer-only storage")
        }
        let device = texture.device
        let plan = try GpuTexturePlan(target, usage: usage,
                                       features: MetalCapabilities(device: device, includeCounters: false).features,
                                       limits: .metal(device), samples: .init(device: device), viewFormats: viewFormats,
                                       imported: true, label: texture.label ?? "imported texture")
        if !texture.usage.isEmpty {
            guard (!plan.needsPixelFormatView || texture.usage.contains(.pixelFormatView)),
                  (!usage.contains(.renderAttachment) || texture.usage.contains(.renderTarget)),
                  (!usage.contains(.textureBinding) || texture.usage.contains(.shaderRead)),
                  (!usage.contains(.storageBinding) || texture.usage.contains([.shaderRead, .shaderWrite])) else {
                throw GpuValidationError("Imported Metal texture does not support the declared usage")
            }
        }
        self.texture = texture
        self.plan = plan
        self.externalOwner = owner
        self.uses = nil
        self.initialization = nil
    }

    init(device: MTLDevice, plan: GpuTexturePlan, label: String, compact: CompactWideColorFormat? = nil) throws {
        let target = plan.target
        guard target.compactXr == (compact != nil),
              let format = compact?.pixelFormat ?? target.format.metalPixelFormat else {
            throw GpuValidationError("\(label): unsupported Metal texture format")
        }
        let desc = MTLTextureDescriptor()
        desc.textureType = plan.dimension.metalType(samples: target.samples)
        desc.pixelFormat = format
        desc.width = Int(target.size.width)
        desc.height = Int(target.size.height)
        desc.depth = target.dimension == .d3 ? Int(target.size.depthOrArrayLayers) : 1
        desc.arrayLength = Int(plan.layers)
        desc.mipmapLevelCount = Int(target.mips)
        desc.sampleCount = Int(target.samples)
        desc.storageMode = plan.shared ? .shared : .private
        var usage: MTLTextureUsage = []
        if !plan.usage.isDisjoint(with: [.textureBinding, .storageBinding]) { usage.insert(.shaderRead) }
        if plan.usage.contains(.storageBinding) { usage.insert(.shaderWrite) }
        if plan.needsRenderTarget { usage.insert(.renderTarget) }
        if plan.needsPixelFormatView { usage.insert(.pixelFormatView) }
        desc.usage = usage
        guard let texture = device.makeTexture(descriptor: desc) else {
            throw GpuCapturedError.outOfMemory("\(label): could not allocate \(desc.width)×\(desc.height) Metal texture")
        }
        texture.label = label
        self.texture = texture
        self.plan = plan
        self.externalOwner = nil
        self.uses = plan.shared && plan.usage.contains(.copyDst) ? MetalResourceUseCounter() : nil
        initialization = plan.shared || plan.lazyClear
            ? .init(mips: target.mips, layers: plan.layers) : nil
    }

    #if DEBUG
    private(set) var sharedZeroCount = 0
    #endif
    private static let zeroTile = [UInt8](repeating: 0, count: 65_536)

    /// The caller holds the underlying tracker's lock. Shared storage is
    /// uncompressed, and only the requested mip and slice may be initialized.
    func zeroShared(_ cell: LazyTextureInit.Subresource) throws {
        let target = plan.target
        guard plan.shared, cell.mip < target.mips, cell.layer < plan.layers,
              let block = target.blockCopySize(), block > 0 else {
            throw GpuValidationError("Invalid shared Metal texture subresource")
        }
        let extent = GpuTextureClear.mipExtent(base: target.size, dimension: target.dimension, mip: cell.mip)
        guard let layout = MetalSharedZeroLayout(width: extent.width, blockBytes: block,
                                                 format: target.format, scratch: Self.zeroTile.count) else {
            throw GpuValidationError("Invalid shared Metal texture block layout")
        }
        let pitch = layout.pitch
        let zero = pitch <= Self.zeroTile.count ? Self.zeroTile : [UInt8](repeating: 0, count: pitch)
        let strip = layout.stripHeight
        #if DEBUG
        sharedZeroCount += 1
        #endif
        zero.withUnsafeBytes { bytes in
            guard let data = bytes.baseAddress else { return }
            for z in 0..<Int(extent.depthOrArrayLayers) {
                for y in stride(from: 0, to: Int(extent.height), by: strip) {
                    let rows = min(strip, Int(extent.height) - y)
                    MetalDeviceCapabilities.replaceTextureRect(
                        texture: texture, origin: .init(x: 0, y: y, z: z),
                        size: .init(width: Int(extent.width), height: rows, depth: 1),
                        mipmapLevel: Int(cell.mip), slice: Int(cell.layer), bytes: data,
                        bytesPerRow: target.dimension == .d1 ? 0 : pitch,
                        bytesPerImage: target.dimension == .d3 ? layout.bytesPerImage(height: rows) : 0
                    )
                }
            }
        }
    }

    public func makeView(format: GpuTextureFormat? = nil, dimension: GpuTextureViewDimension? = nil,
                         range: GpuImageSubresourceRange = .init(), label: String? = nil) throws -> MetalTextureBinding {
        let view = try plan.view(format: format, dimension: dimension, range: range, label: label ?? "texture view")
        let raw: MTLTexture
        if view.isWhole && texture.textureType == view.dimension.metalType(samples: plan.target.samples) {
            raw = texture
        } else {
            let mip = Int(view.range.baseMip)
            let layer = Int(view.range.baseLayer)
            guard let pixel = plan.target.format.metalViewFormat(view.format, aspect: view.aspect),
                  let result = texture.makeTextureView(
                    pixelFormat: plan.target.compactXr ? texture.pixelFormat : pixel, textureType: view.dimension.metalType(samples: plan.target.samples),
                    levels: mip..<(mip + Int(view.range.mips)), slices: layer..<(layer + Int(view.range.layers))
                  ) else {
                throw GpuCapturedError.outOfMemory("\(label ?? "texture view"): Metal could not create a view")
            }
            result.label = label ?? texture.label
            raw = result
        }
        return try MetalTextureBinding(raw, format: view.format, aspect: view.aspect, usage: plan.usage,
                                       owner: self, uses: uses, initialization: initialization?.view(view.range))
    }
}
#endif
