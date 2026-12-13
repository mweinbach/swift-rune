import Foundation

/// KTX2 single-face 2D textures. The in-memory and seekable-file loaders share
/// the same admission checks. Only the selected mip range needs to be present.
enum KTX2Codec {
    static let signature: [UInt8] = [0xab, 0x4b, 0x54, 0x58, 0x20, 0x32, 0x30, 0xbb, 13, 10, 26, 10]
    static let headerSize = 80
    private static let metadataLimit: UInt32 = 1 << 20

    private static func u32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        bytes.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) }
    }

    private static func u64(_ bytes: [UInt8], _ offset: Int) -> UInt64 {
        bytes.withUnsafeBytes { UInt64(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt64.self)) }
    }

    /// A cache hint, never used to admit bytes. A worker always validates
    /// the complete file again on the descriptor used to read the levels.
    struct FileHeader: Sendable {
        let width: UInt32
        let height: UInt32
        let levels: Int

        func startLevel(for maxPx: UInt32) -> Int {
            KTX2Codec.startLevel(width: width, height: height, levels: levels, maxPx: maxPx)
        }
    }

    /// A second width may discover a level already claimed by another decoder.
    /// Transfer it to the canonical decode before reading the index or any body.
    struct Follow: Error {
        let canonical: CachedImage
        let follower: CachedImage
    }

    enum Stage { case header, success }
    typealias Registrar = @Sendable (FileHeader, Int, Stage) -> Follow?

    private struct Header {
        var hint: FileHeader { FileHeader(width: width, height: height, levels: levels) }

        let format: BlockFormat
        let srgb: Bool
        let width: UInt32
        let height: UInt32
        let levels: Int
        let zstd: Bool
        let dfd: (offset: UInt64, count: Int)
        let kvd: (offset: UInt64, count: Int)

        init(_ bytes: [UInt8]) throws {
            guard bytes.count >= headerSize else { throw ImageError("truncated KTX2 header") }
            guard bytes.starts(with: signature) else { throw ImageError("invalid KTX2 identifier") }
            let vk = u32(bytes, 12)
            switch vk {
            case 145, 146: format = .bc7
            case 157...184:
                let (w, h) = BlockFormat.astcFootprints[Int((vk - 157) / 2)]
                format = .astc(w: w, h: h)
            default:
                throw ImageError("unsupported KTX2 vkFormat \(vk) (expected ASTC LDR or BC7)")
            }
            srgb = vk.isMultiple(of: 2)
            let typeSize = u32(bytes, 16)
            guard typeSize == 1 else { throw ImageError("invalid KTX2 typeSize \(typeSize) for block format") }
            width = u32(bytes, 20)
            height = u32(bytes, 24)
            guard width != 0 && height != 0 else { throw ImageError("KTX2 image has zero dimension") }
            let depth = u32(bytes, 28), layers = u32(bytes, 32), faces = u32(bytes, 36)
            guard depth == 0 && layers == 0 && faces == 1 else {
                throw ImageError("unsupported KTX2 dimensionality (depth=\(depth), layers=\(layers), faces=\(faces), 2D single-face only)")
            }
            let scheme = u32(bytes, 44)
            guard scheme == 0 || scheme == 2 else {
                throw ImageError("unsupported KTX2 supercompressionScheme \(scheme) (expected 0=none or 2=zstd)")
            }
            zstd = scheme == 2
            let count = max(1, u32(bytes, 40))
            let maximum = LinearMipGenerator.mipCount(width: width, height: height)
            guard count <= maximum else {
                throw ImageError("KTX2 levelCount \(count) exceeds maximum \(maximum) for \(width)x\(height)")
            }
            levels = Int(count)
            let dfdLength = u32(bytes, 52), kvdLength = u32(bytes, 60)
            guard dfdLength <= metadataLimit && kvdLength <= metadataLimit else {
                throw ImageError("KTX2 metadata section exceeds size limit")
            }
            dfd = (UInt64(u32(bytes, 48)), Int(dfdLength))
            kvd = (UInt64(u32(bytes, 56)), Int(kvdLength))
        }

        func size(_ level: Int) -> SIMD2<UInt32> {
            SIMD2(max(1, width >> level), max(1, height >> level))
        }

        func selectedLevels(maxPx: UInt32?, limits: ImageLimits) throws -> Range<Int> {
            let side = min(limits.maxSide, IMAGE_MAX_SIDE)
            let srcSide = maxPx == nil ? side : limits.maxSourceSide
            let srcPixels = maxPx == nil ? limits.maxPixels : limits.maxSourcePixels
            guard max(width, height) <= srcSide && UInt64(width) * UInt64(height) <= srcPixels else {
                throw ImageError("image exceeds pixel budget")
            }
            let first = maxPx.map { startLevel(width: width, height: height, levels: levels, maxPx: $0) } ?? 0
            let out = size(first)
            guard max(out.x, out.y) <= side && UInt64(out.x) * UInt64(out.y) <= limits.maxPixels else {
                throw ImageError("image exceeds pixel budget")
            }
            return first..<(limits.mips ? levels : first + 1)
        }
    }

    /// Retain the smallest level that still covers the requested long side.
    static func startLevel(width: UInt32, height: UInt32, levels: Int, maxPx: UInt32) -> Int {
        var level = 0, longest = max(width, height)
        while level + 1 < levels && max(1, longest >> 1) >= maxPx {
            longest = max(1, longest >> 1)
            level += 1
        }
        return level
    }

    struct Color {
        let gamut: ColorGamut
        let srgb: Bool
        let premultiplied: Bool
    }

    static func color(_ dfd: [UInt8], defaultSRGB: Bool) throws -> Color {
        guard dfd.count >= 28 else { throw ImageError("missing or truncated KTX2 basic DFD") }
        guard u32(dfd, 0) == dfd.count && dfd.count.isMultiple(of: 4) else {
            throw ImageError("invalid KTX2 DFD totalSize")
        }
        var offset = 4
        var basic: Color?
        while offset < dfd.count {
            guard dfd.count - offset >= 8 else { throw ImageError("truncated KTX2 DFD descriptor block") }
            let kind = u32(dfd, offset)
            let count = Int(u32(dfd, offset + 4) >> 16)
            guard count >= 8 && count.isMultiple(of: 4) && count <= dfd.count - offset else {
                throw ImageError("invalid KTX2 DFD descriptor block size")
            }
            if kind == 0 {
                guard count >= 24 && (count - 24).isMultiple(of: 16) else {
                    throw ImageError("invalid KTX2 basic DFD block size")
                }
                if basic == nil {
                    let primaries = dfd[offset + 9]
                    let transfer = dfd[offset + 10]
                    guard transfer <= 2 else {
                        throw ImageError("unsupported KTX2 DFD transferFunction \(transfer) (expected linear or sRGB)")
                    }
                    basic = Color(gamut: primaries == 4 ? .bt2020 : primaries == 10 ? .displayP3 : .srgb,
                                  srgb: transfer == 0 ? defaultSRGB : transfer == 2,
                                  premultiplied: dfd[offset + 11] & 1 == 1)
                }
            }
            offset += count
        }
        guard let basic else { throw ImageError("missing KTX2 basic DFD block") }
        return basic
    }

    static func validateMetadata(_ bytes: [UInt8]) throws {
        guard bytes.count.isMultiple(of: 4) else { throw ImageError("KTX2 KVD length is not 4-byte aligned") }
        var offset = 0
        while offset < bytes.count {
            guard bytes.count - offset >= 4 else { throw ImageError("truncated KTX2 key/value header") }
            let length = u32(bytes, offset)
            offset += 4
            guard length <= bytes.count - offset else {
                throw ImageError("truncated KTX2 key/value entry or alignment padding")
            }
            let end = offset + Int(length)
            let aligned = (end + 3) & ~3
            guard bytes[end..<aligned].allSatisfy({ $0 == 0 }) else {
                throw ImageError("non-zero KTX2 KVD alignment padding")
            }
            guard let nul = bytes[offset..<end].firstIndex(of: 0) else {
                throw ImageError("incomplete KTX2 key/value entry (missing NUL)")
            }
            guard nul != offset else { throw ImageError("empty KTX2 key/value key") }
            if bytes[offset..<nul].elementsEqual("KTXorientation".utf8) {
                var value = bytes[(nul + 1)..<end]
                while value.last == 0 { value = value.dropLast() }
                guard value.elementsEqual("rd".utf8) else {
                    let orientation = String(decoding: value, as: UTF8.self)
                    throw ImageError("unsupported KTX2 KTXorientation '\(orientation)' (expected top-left 'rd')")
                }
            }
            offset = aligned
        }
    }

    static func probe(_ bytes: [UInt8], limits: ImageLimits) throws -> (UInt32, UInt32) {
        let header = try Header(bytes)
        _ = try header.selectedLevels(maxPx: nil, limits: limits)
        return (header.width, header.height)
    }

    static func decode(
        _ data: Data, id: String, maxPx: UInt32?, limits: ImageLimits, alive: () -> Bool
    ) throws -> DecodedImage {
        try decode(id: id, maxPx: maxPx, limits: limits, maxFileBytes: nil, alive: alive) { offset, count, label in
            guard offset <= data.count, count <= data.count - Int(offset) else {
                throw ImageError("truncated KTX2 " + label)
            }
            let start = data.startIndex + Int(offset)
            return Array(data[start..<(start + count)])
        }
    }

    static func decode(
        id: String, maxPx: UInt32?, limits: ImageLimits, maxFileBytes: UInt64?, alive: () -> Bool,
        register: Registrar? = nil,
        read: (_ offset: UInt64, _ count: Int, _ label: String) throws -> [UInt8]
    ) throws -> DecodedImage {
        guard alive() else { throw ImageError("image decode cancelled") }
        let header = try Header(read(0, headerSize, "header"))
        let selected = try header.selectedLevels(maxPx: maxPx, limits: limits)
        if let follow = register?(header.hint, selected.lowerBound, .header) { throw follow }
        #if DEBUG && !os(WASI)
        if maxFileBytes != nil { ImageDecodeCounters.shared.decodingBody(id) }
        #endif
        let index = try read(UInt64(headerSize), header.levels * 24, "level index")
        let dfd = header.dfd.count == 0 ? [] : try read(header.dfd.offset, header.dfd.count, "DFD")
        let color = try color(dfd, defaultSRGB: header.srgb)
        if header.kvd.count > 0 {
            try validateMetadata(read(header.kvd.offset, header.kvd.count, "KVD"))
        }

        var remaining = min(limits.maxAlloc, IMAGE_MAX_ALLOC)
        var levels: [[UInt8]] = []
        levels.reserveCapacity(selected.count)
        for level in selected {
            guard alive() else { throw ImageError("image decode cancelled") }
            let size = header.size(level)
            guard let expected = header.format.levelByteLen(width: size.x, height: size.y) else {
                throw ImageError("KTX2 level byte length overflow")
            }
            let offset = u64(index, level * 24)
            let length = u64(index, level * 24 + 8)
            let decoded = u64(index, level * 24 + 16)
            guard expected <= remaining && length <= (maxFileBytes ?? .max) else {
                throw ImageError("image exceeds pixel budget")
            }
            remaining -= UInt64(expected)
            guard decoded == expected else {
                throw ImageError("KTX2 level uncompressedByteLength \(decoded) does not match expected \(expected) for \(size.x)x\(size.y)")
            }
            guard header.zstd || length == expected else {
                throw ImageError("KTX2 level byteLength \(length) does not match expected \(expected)")
            }
            guard let count = Int(exactly: length), length <= UInt64.max - offset else {
                throw ImageError("KTX2 level range overflow")
            }
            let raw = try read(offset, count, "level \(level) data")
            let bytes = header.zstd ? try KTX2Zstd.decompress(raw, maxOutput: expected) : raw
            guard bytes.count == expected else {
                throw ImageError("KTX2 zstd level decoded \(bytes.count) bytes, expected \(expected)")
            }
            levels.append(bytes)
        }

        let blocks = Blocks(format: header.format, size: header.size(selected.lowerBound), levels: levels,
                            gamut: color.gamut, srgb: color.srgb, premultiplied: color.premultiplied)
        let decoded = try DecodedImage(id: id, blocks: blocks, limits: limits)
        _ = register?(header.hint, selected.lowerBound, .success)
        return decoded
    }
}
