import Foundation

/// GPU-compressed 4-channel texture formats supported by Rune's KTX2 reader.
/// Every block occupies 16 bytes. Partial edge blocks are stored in full.
public enum BlockFormat: Hashable, Sendable {
    case astc(w: UInt8, h: UInt8)
    case bc7

    public var blockDimensions: (width: UInt32, height: UInt32) {
        switch self {
        case .astc(let w, let h): return (UInt32(w), UInt32(h))
        case .bc7: return (4, 4)
        }
    }

    public var blockBytes: Int { 16 }
    public var isBC7: Bool { self == .bc7 }
    public var isASTC: Bool { self != .bc7 }

    /// The fourteen ASTC LDR block footprints in Vulkan format-number order.
    static let astcFootprints: [(UInt8, UInt8)] = [
        (4, 4), (5, 4), (5, 5), (6, 5), (6, 6), (8, 5), (8, 6),
        (8, 8), (10, 5), (10, 6), (10, 8), (10, 10), (12, 10), (12, 12),
    ]

    public var isValid: Bool {
        guard case .astc(let w, let h) = self else { return true }
        return Self.astcFootprints.contains { $0 == (w, h) }
    }

    public func levelByteLen(width: UInt32, height: UInt32) -> Int? {
        guard isValid, width != 0, height != 0 else { return nil }
        let (bw, bh) = blockDimensions
        let cols = UInt64((width - 1) / bw + 1)
        let rows = UInt64((height - 1) / bh + 1)
        let (length, overflow) = (cols * rows).multipliedReportingOverflow(by: UInt64(blockBytes))
        return overflow ? nil : Int(exactly: length)
    }
}

/// Compressed mip levels of a still image, ordered from the largest level down.
/// A partial chain is allowed. Each level contains tightly packed block rows.
public struct Blocks: Equatable, Sendable {
    public var format: BlockFormat
    public var size: SIMD2<UInt32>
    public var levels: [[UInt8]]
    public var gamut: ColorGamut
    public var srgb: Bool
    public var premultiplied: Bool

    public init(format: BlockFormat, size: SIMD2<UInt32>, levels: [[UInt8]],
                gamut: ColorGamut = .srgb, srgb: Bool = true, premultiplied: Bool = false) {
        self.format = format
        self.size = size
        self.levels = levels
        self.gamut = gamut
        self.srgb = srgb
        self.premultiplied = premultiplied
    }
}

/// Renderer metadata that survives release of a compressed image's CPU storage.
public struct BlockUploadInfo: Equatable, Sendable {
    public let format: BlockFormat
    public let srgb: Bool
    public let premultiplied: Bool
    public let baseSize: SIMD2<UInt32>
    public let mipCount: UInt32
    public let totalBlockBytes: Int
    public let maxAlloc: UInt64

    internal func dimensions(_ level: Int) -> SIMD2<UInt32> {
        SIMD2(max(1, baseSize.x >> level), max(1, baseSize.y >> level))
    }

    internal func level(for drawn: SIMD2<Float>, filter: ImageFilter, limit: UInt32) -> Int {
        ImageMipChain.level(size: baseSize, count: Int(mipCount), drawn: drawn, filter: filter, limit: limit)
    }
}

/// Metadata for a single draw's mip of a block-compressed standalone image.
public struct BlockPageMeta: Equatable, Sendable {
    public let sourceId: UInt64
    public let mipLevel: UInt32
    public let gamut: ColorGamut
    public let levelBytes: Int
    public let generation: UInt64
    public internal(set) var gpuAllocID: UInt64 = 0
    public let info: BlockUploadInfo
    public var format: BlockFormat { info.format }
    public var srgb: Bool { info.srgb }
    public var premultiplied: Bool { info.premultiplied }
    public var baseSize: SIMD2<UInt32> { info.baseSize }
    public var mipCount: UInt32 { info.mipCount }
    public var totalBlockBytes: Int { info.totalBlockBytes }
}

internal final class BlockMipChain: Sendable, Equatable {
    let levels: [[UInt8]]
    let info: BlockUploadInfo
    private let lease: ImageStorageLease

    static func == (lhs: BlockMipChain, rhs: BlockMipChain) -> Bool {
        lhs === rhs || (lhs.info == rhs.info && lhs.levels == rhs.levels)
    }

    init(_ blocks: Blocks, limits: ImageLimits) throws {
        guard blocks.format.isValid else { throw ImageError("unsupported block format: \(blocks.format)") }
        let w = blocks.size.x, h = blocks.size.y
        guard w > 0, h > 0 else { throw ImageError("block image has zero dimension") }
        let side = min(IMAGE_MAX_SIDE, limits.maxSide)
        guard w <= side, h <= side else {
            throw ImageError("block image dimensions \(w)x\(h) exceed maximum side of \(side) px")
        }
        guard UInt64(w) * UInt64(h) <= limits.maxPixels else { throw ImageError("image exceeds pixel budget") }
        guard !blocks.levels.isEmpty else { throw ImageError("block image must contain at least one mip level") }
        let maxMips = LinearMipGenerator.mipCount(width: w, height: h)
        guard blocks.levels.count <= maxMips else {
            throw ImageError("block image has \(blocks.levels.count) mip levels, exceeding maximum \(maxMips) for \(w)x\(h)")
        }
        let maxAlloc = min(IMAGE_MAX_ALLOC, limits.maxAlloc)
        var total = 0
        for (level, bytes) in blocks.levels.enumerated() {
            let mw = max(1, w >> level), mh = max(1, h >> level)
            guard let expected = blocks.format.levelByteLen(width: mw, height: mh) else {
                throw ImageError("block mip byte length overflow")
            }
            guard bytes.count == expected else {
                throw ImageError("block mip level \(level) (\(mw)x\(mh)) has \(bytes.count) bytes, expected \(expected)")
            }
            guard UInt64(total) + UInt64(expected) <= maxAlloc else { throw ImageError("image exceeds pixel budget") }
            total += expected
        }
        var lease = ImageStorageLease()
        lease.update(total)
        self.lease = lease
        levels = blocks.levels
        info = BlockUploadInfo(format: blocks.format, srgb: blocks.srgb, premultiplied: blocks.premultiplied,
                               baseSize: blocks.size, mipCount: UInt32(levels.count), totalBlockBytes: total,
                               maxAlloc: maxAlloc)
    }

    func level(_ index: Int) -> (width: UInt32, height: UInt32, bytes: [UInt8])? {
        guard levels.indices.contains(index) else { return nil }
        let size = info.dimensions(index)
        return (size.x, size.y, levels[index])
    }

    /// Raw texels preserve the transfer function, alpha convention and native gamut.
    func decodeRaw(_ index: Int) throws -> (width: UInt32, height: UInt32, bytes: [UInt8]) {
        guard let (w, h, bytes) = level(index) else { throw ImageError("block mip level out of bounds") }
        return (w, h, try info.format.decode(width: w, height: h, bytes: bytes, srgb: info.srgb, maxAlloc: info.maxAlloc))
    }

    func decodeStraight(_ index: Int, gamut: ColorGamut,
                        convertToSRGB: Bool) -> (width: UInt32, height: UInt32, rgba: [UInt8])? {
        guard var frame = try? decodeRaw(index) else { return nil }
        let conversion: ColorGamut = convertToSRGB ? gamut : .srgb
        if info.srgb {
            return (frame.width, frame.height, conversion.straightSRGB(frame.bytes, premultiplied: info.premultiplied))
        }
        frame.bytes.withUnsafeMutableBufferPointer { bytes in
            for p in stride(from: 0, to: bytes.count, by: 4) {
                let alpha = bytes[p + 3]
                if alpha == 0 {
                    bytes[p] = 0; bytes[p + 1] = 0; bytes[p + 2] = 0
                    continue
                }
                var rgb = SIMD3(Float(bytes[p]), Float(bytes[p + 1]), Float(bytes[p + 2])) / 255
                if info.premultiplied && alpha < 255 { rgb /= Float(alpha) / 255 }
                rgb = conversion.linearToSRGB(rgb)
                for channel in 0..<3 { bytes[p + channel] = LinearMipGenerator.linearToSrgb(rgb[channel]) }
            }
        }
        return (frame.width, frame.height, frame.bytes)
    }
}

extension DecodedImage {
    public init(id: String, blocks: Blocks, limits: ImageLimits = ImageLimits()) throws {
        let chain = try BlockMipChain(blocks, limits: limits)
        self.init(id: id, width: blocks.size.x, height: blocks.size.y, frames: [], loopCount: 0,
                  gamut: blocks.gamut, prepared: [], blocks: chain)
    }

    public var blockInfo: BlockUploadInfo? { blocks?.info }
    public var isBlocks: Bool { blocks != nil }
    public func blockLevel(_ level: Int) -> (width: UInt32, height: UInt32, bytes: [UInt8])? {
        blocks?.level(level)
    }
}
