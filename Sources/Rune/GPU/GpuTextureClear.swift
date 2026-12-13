import Foundation

/// A nil count covers all remaining levels or layers. An explicit zero
/// count is an empty range and may start at the end of the texture.
public struct GpuImageSubresourceRange: Sendable, Equatable, Hashable {
    public var aspect: GpuTextureAspect
    public var baseMipLevel: UInt32
    public var mipLevelCount: UInt32?
    public var baseArrayLayer: UInt32
    public var arrayLayerCount: UInt32?

    public init(
        aspect: GpuTextureAspect = .all,
        baseMipLevel: UInt32 = 0, mipLevelCount: UInt32? = nil,
        baseArrayLayer: UInt32 = 0, arrayLayerCount: UInt32? = nil
    ) {
        self.aspect = aspect
        self.baseMipLevel = baseMipLevel
        self.mipLevelCount = mipLevelCount
        self.baseArrayLayer = baseArrayLayer
        self.arrayLayerCount = arrayLayerCount
    }
}

public enum ClearTextureError: LocalizedError, Equatable, Sendable, CustomStringConvertible {
    case missingAspect(format: GpuTextureFormat, aspect: GpuTextureAspect)
    case invalidMipRange(mips: UInt32, base: UInt32, count: UInt32?)
    case invalidLayerRange(layers: UInt32, base: UInt32, count: UInt32?)
    case noValidClearMode(format: GpuTextureFormat, dimension: GpuTextureDimension, sampleCount: UInt32)

    public var description: String {
        let message: String
        switch self {
        case let .missingAspect(format, aspect):
            message = "texture format \(format.rawValue) lacks aspect \(aspect)"
        case let .invalidMipRange(mips, base, count):
            message = "mip range base=\(base) count=\(count.map(String.init) ?? "remaining") outside 0..<\(mips)"
        case let .invalidLayerRange(layers, base, count):
            message = "layer range base=\(base) count=\(count.map(String.init) ?? "remaining") outside 0..<\(layers)"
        case let .noValidClearMode(format, dimension, count):
            message = "cannot clear \(format.rawValue) \(dimension) with \(count) samples and this usage"
        }
        return "CommandEncoder::clear_texture: \(message)"
    }

    public var errorDescription: String? { description }
}

public enum GpuTextureClear {
    public static let zeroBufferBytes = 256 << 10

    public enum Aspect: Sendable, Equatable {
        case color, depth, stencil, depthStencil

        public init(format: GpuTextureFormat) {
            switch (format.hasDepthAspect, format.hasStencilAspect) {
            case (true, true): self = .depthStencil
            case (true, false): self = .depth
            case (false, true): self = .stencil
            case (false, false): self = .color
            }
        }

        public var includesDepth: Bool { self == .depth || self == .depthStencil }
        public var includesStencil: Bool { self == .stencil || self == .depthStencil }
    }

    public enum Mode: Sendable, Equatable {
        case renderPass
        case bufferCopy(blockBytes: UInt32, blockWidth: UInt32, blockHeight: UInt32)
    }

    public struct Plan: Sendable, Equatable {
        public let aspect: Aspect
        public let mode: Mode
        public let mips: Range<UInt32>
        public let layers: Range<UInt32>

        public var subresources: LazyTextureInit.SubresourceRange {
            .init(baseMip: mips.lowerBound, mips: mips.upperBound - mips.lowerBound,
                  baseLayer: layers.lowerBound, layers: layers.upperBound - layers.lowerBound)
        }
    }

    public struct BufferCopyLayout: Sendable, Equatable {
        public let bytesPerRow: Int
        /// The number of physical texel rows cleared in one copy.
        public let stripRows: Int
    }

    private static func checkedRange(base: UInt32, count: UInt32?, total: UInt32) -> Range<UInt32>? {
        if let count {
            guard base <= total, count <= total - base else { return nil }
            return base..<(base + count)
        }
        guard base < total else { return nil }
        return base..<total
    }

    public static func plan(
        _ target: MetalWriteCheck.Target, hasRenderTarget: Bool,
        range: GpuImageSubresourceRange = .init()
    ) throws -> Plan? {
        let format = target.format
        guard format.hasAspect(range.aspect) else {
            throw ClearTextureError.missingAspect(format: format, aspect: range.aspect)
        }
        let aspect: Aspect
        switch range.aspect {
        case .all: aspect = .init(format: format)
        case .depthOnly: aspect = .depth
        case .stencilOnly: aspect = .stencil
        case .plane0, .plane1, .plane2: aspect = .color
        }
        guard let mips = checkedRange(base: range.baseMipLevel, count: range.mipLevelCount, total: target.mips)
        else {
            throw ClearTextureError.invalidMipRange(mips: target.mips, base: range.baseMipLevel,
                                                    count: range.mipLevelCount)
        }
        let totalLayers = target.dimension == .d3 ? 1 : target.size.depthOrArrayLayers
        guard let layers = checkedRange(base: range.baseArrayLayer, count: range.arrayLayerCount, total: totalLayers)
        else {
            throw ClearTextureError.invalidLayerRange(layers: totalLayers, base: range.baseArrayLayer,
                                                      count: range.arrayLayerCount)
        }
        let unsupported = ClearTextureError.noValidClearMode(
            format: format, dimension: target.dimension, sampleCount: target.samples
        )
        guard format != .nv12, format != .p010 else { throw unsupported }
        let mode: Mode
        if hasRenderTarget && target.dimension == .d2 && !format.isCompressed && format != .rgb9e5Ufloat {
            mode = .renderPass
        } else {
            guard !format.isDepthStencil, target.samples == 1, let bytes = target.blockCopySize() else {
                throw unsupported
            }
            let (width, height) = format.blockDimensions
            mode = .bufferCopy(blockBytes: bytes, blockWidth: width, blockHeight: height)
        }
        guard !mips.isEmpty, !layers.isEmpty else { return nil }
        return Plan(aspect: aspect, mode: mode, mips: mips, layers: layers)
    }

    public static func mipExtent(
        base: GpuExtent3D, dimension: GpuTextureDimension, mip: UInt32
    ) -> GpuExtent3D {
        func level(_ n: UInt32) -> UInt32 { mip < 32 ? max(1, n >> mip) : 1 }
        return .init(width: level(base.width),
                     height: dimension == .d1 ? 1 : level(base.height),
                     depthOrArrayLayers: dimension == .d3 ? level(base.depthOrArrayLayers) : 1)
    }

    /// Metal's native blit pitch is aligned to both a complete block and
    /// four bytes. A final strip may be smaller than the reusable zero buffer.
    public static func bufferCopyLayout(
        mipWidth: UInt32, blockBytes: UInt32, blockWidth: UInt32, blockHeight: UInt32,
        zerosLength: Int = zeroBufferBytes
    ) -> BufferCopyLayout? {
        guard mipWidth > 0, blockBytes > 0, blockWidth > 0, blockHeight > 0, zerosLength > 0 else { return nil }
        let block = UInt64(blockBytes)
        let blocks = (UInt64(mipWidth) + UInt64(blockWidth) - 1) / UInt64(blockWidth)
        let tight = blocks * block
        let align = block.isMultiple(of: 4) ? block : block.isMultiple(of: 2) ? 2 * block : 4 * block
        guard tight <= UInt64(zerosLength) else { return nil }
        let padded = ((tight + align - 1) / align) * align
        guard padded <= UInt64(zerosLength), let height = Int(exactly: blockHeight) else { return nil }
        let row = Int(padded)
        let (rows, overflow) = (zerosLength / row).multipliedReportingOverflow(by: height)
        return overflow ? nil : BufferCopyLayout(bytesPerRow: row, stripRows: rows)
    }
}
