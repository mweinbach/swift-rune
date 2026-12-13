/// The storage and initialization choices shared by Metal allocation and
/// validation. A view keeps the same underlying texture and lifetime.
public struct GpuTexturePlan: Equatable, Sendable {
    public let target: MetalWriteCheck.Target
    public let usage: GpuTextureUsage
    public let viewFormats: [GpuTextureFormat]
    public let layers: UInt32
    public let dimension: GpuTextureViewDimension
    public let shared: Bool
    public let lazyClear: Bool
    public var needsRenderTarget: Bool { usage.contains(.renderAttachment) || target.format.isDepthStencil }
    public var needsPixelFormatView: Bool {
        target.format.isCombinedDepthStencil || viewFormats.contains { $0 != target.format }
    }

    public init(_ target: MetalWriteCheck.Target, usage: GpuTextureUsage, features: GpuRequiredFeatures,
                limits: GpuDeviceLimits = .defaults, samples: MetalSampleCounts = .init(),
                sharedTextures: Bool = false, viewFormats: [GpuTextureFormat] = [],
                imported: Bool = false, label: String = "texture") throws {
        try MetalWriteCheck.validateCompressedTexture(target, usage: usage, deviceFeatures: features,
                                                       viewFormats: viewFormats, label: label)
        let format = target.format
        let supported = format.features(adapter: features, samples: samples)
        guard !target.compactXr || target.blockCopySize() == 4 else {
            throw GpuValidationError(reporting: "\(label): invalid BGR10_XR storage request")
        }
        guard format.isMapped, !usage.isEmpty, usage.isSubset(of: supported.allowedUsages) else {
            throw GpuValidationError(reporting: "\(label): unsupported format or texture usage for \(format)")
        }
        guard viewFormats.allSatisfy({
            $0.isSupported(by: features) && $0.removingSrgbSuffix() == format.removingSrgbSuffix()
        }) else {
            throw GpuValidationError(reporting: "\(label): incompatible texture view format")
        }
        let size = target.size
        guard size.width > 0, size.height > 0, size.depthOrArrayLayers > 0 else {
            throw GpuValidationError(reporting: "\(label): zero texture extent")
        }
        switch target.dimension {
        case .d1:
            guard size.width <= limits.maxTextureDimension1D, size.height == 1, size.depthOrArrayLayers == 1,
                  target.mips == 1, !format.isDepthStencil else {
                throw GpuValidationError(reporting: "\(label): invalid one-dimensional texture")
            }
            layers = 1
            dimension = .d1
        case .d2:
            guard max(size.width, size.height) <= limits.maxTextureDimension2D,
                  size.depthOrArrayLayers <= limits.maxTextureArrayLayers else {
                throw GpuValidationError(reporting: "\(label): two-dimensional texture exceeds device limits")
            }
            layers = size.depthOrArrayLayers
            dimension = layers > 1 ? .d2Array : .d2
        case .d3:
            guard max(size.width, size.height, size.depthOrArrayLayers) <= limits.maxTextureDimension3D,
                  !format.isDepthStencil else {
                throw GpuValidationError(reporting: "\(label): invalid three-dimensional texture")
            }
            layers = 1
            dimension = .d3
        }
        let extent = max(size.width, size.height, target.dimension == .d3 ? size.depthOrArrayLayers : 1)
        guard target.mips > 0, target.mips <= UInt32(UInt32.bitWidth - extent.leadingZeroBitCount) else {
            throw GpuValidationError(reporting: "\(label): invalid mip level count")
        }
        guard supported.flags.sampleCountSupported(target.samples),
              target.samples == 1 || (target.dimension == .d2 && target.mips == 1 &&
                  usage.contains(.renderAttachment) && !usage.contains(.storageBinding)) else {
            throw GpuValidationError(reporting: "\(label): unsupported multisample texture")
        }
        self.target = target
        self.usage = usage
        self.viewFormats = viewFormats
        shared = !imported && MetalSharedTexturePolicy.useSharedTexture(deviceSupports: sharedTextures, target: target, usage: usage)
        lazyClear = !imported && !shared && target.dimension == .d2 && !format.isCombinedDepthStencil && usage.contains(.renderAttachment)
    }

    public struct View: Equatable, Sendable {
        public let format: GpuTextureFormat
        public let aspect: GpuTextureAspect
        public let dimension: GpuTextureViewDimension
        public let range: LazyTextureInit.SubresourceRange
        public let isWhole: Bool
    }

    public func view(format override: GpuTextureFormat? = nil, dimension requested: GpuTextureViewDimension? = nil,
                     range: GpuImageSubresourceRange = .init(), label: String = "texture view") throws -> View {
        let format = override ?? target.format
        let dimension = requested ?? self.dimension
        guard target.format.hasAspect(range.aspect), format == target.format || viewFormats.contains(format),
              let pixel = target.format.metalViewFormatValue(format, aspect: range.aspect) else {
            throw GpuValidationError(reporting: "\(label): incompatible format or aspect")
        }
        guard range.baseMipLevel < target.mips, range.baseArrayLayer < layers else {
            throw GpuValidationError(reporting: "\(label): texture view starts out of bounds")
        }
        let availableMips = target.mips - range.baseMipLevel
        let availableLayers = layers - range.baseArrayLayer
        let mips = range.mipLevelCount ?? availableMips
        let count = range.arrayLayerCount ?? availableLayers
        guard mips > 0, mips <= availableMips, count > 0, count <= availableLayers else {
            throw GpuValidationError(reporting: "\(label): texture view range out of bounds")
        }
        let valid: Bool
        switch dimension {
        case .d1: valid = target.dimension == .d1
        case .d2: valid = target.dimension == .d2 && count == 1
        case .d2Array: valid = target.dimension == .d2
        case .d3: valid = target.dimension == .d3
        case .cube, .cubeArray:
            let size = GpuTextureClear.mipExtent(base: target.size, dimension: target.dimension, mip: range.baseMipLevel)
            valid = target.dimension == .d2 && size.width == size.height && target.samples == 1
                && (dimension == .cube ? count == 6 : count.isMultiple(of: 6))
        }
        guard valid else { throw GpuValidationError(reporting: "\(label): incompatible texture view dimension") }
        let isWhole = pixel == target.format.metalPixelFormatValue && dimension == self.dimension
            && mips == target.mips && count == layers
        return .init(format: format, aspect: range.aspect, dimension: dimension,
                     range: .init(baseMip: range.baseMipLevel, mips: mips, baseLayer: range.baseArrayLayer, layers: count),
                     isWhole: isWhole)
    }
}
