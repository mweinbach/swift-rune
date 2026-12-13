import Foundation
#if HeifImages && canImport(CRuneDesktopImages)
import CRuneDesktopImages
#endif

/// A HEIF failure before conversion to the general image loader error.
public enum HeifError: Error, Sendable, Equatable, CustomStringConvertible {
    case featureDisabled
    case codecUnavailable(String)
    case overBudget(width: UInt32, height: UInt32)
    case invalidInput(String)
    case decodeFailed(String)

    public var description: String {
        switch self {
        case .featureDisabled: "HEIF/HEIC images need Rune's HeifImages trait"
        case .codecUnavailable(let message): "HEIF/HEIC codec unavailable: \(message)"
        case .overBudget(0, 0): "HEIF/HEIC image exceeds pixel budget"
        case .overBudget(let width, let height): "HEIF/HEIC image \(width)×\(height) exceeds pixel budget"
        case .invalidInput(let message): "HEIF/HEIC: \(message)"
        case .decodeFailed(let message): "HEIF/HEIC decode failed: \(message)"
        }
    }
}

public typealias HEIFError = HeifError

internal enum HEIFCodec {
    private static let brands: Set<UInt32> = Set(
        ["heic", "heix", "hevc", "hevx", "heim", "heis", "hevm", "hevs", "mif1", "msf1"]
            .map { $0.utf8.reduce(0) { ($0 << 8) | UInt32($1) } }
    )

    /// Read the complete bounded ftyp box, including large-size and to-EOF variants.
    /// A compatible AV1 brand anywhere in the list must route to AVIF instead.
    static func isHEIF(_ data: Data) -> Bool {
        data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            func word(_ index: Int) -> UInt32 {
                UInt32(bigEndian: bytes.loadUnaligned(fromByteOffset: index, as: UInt32.self))
            }
            guard bytes.count >= 16, word(4) == 0x6674_7970 else { return false }  // ftyp
            let declared = word(0)
            let start = declared == 1 ? 16 : 8
            let end: Int
            if declared == 1 {
                guard bytes.count >= 24,
                      let count = Int(exactly: (UInt64(word(8)) << 32) | UInt64(word(12))) else { return false }
                end = count
            } else if declared == 0 {
                end = bytes.count
            } else if let count = Int(exactly: declared) {
                end = count
            } else {
                return false
            }
            guard end <= bytes.count, end >= start + 8, (end - start - 8).isMultiple(of: 4),
                  (end - start - 8) / 4 <= 256 else { return false }
            var matches = false
            for i in stride(from: start, to: end, by: 4) where i != start + 4 {
                let tag = word(i)
                if tag == 0x6176_6966 || tag == 0x6176_6973 { return false }  // avif or avis
                matches = matches || brands.contains(tag)
            }
            return matches
        }
    }

    static func checkedBytes(width: UInt32, height: UInt32, limits: ImageLimits) throws -> Int {
        guard width > 0, height > 0 else { throw HeifError.invalidInput("image has zero dimension") }
        let pixels = UInt64(width) * UInt64(height)
        guard pixels <= UInt64(Int.max / 4), limits.fits(width: width, height: height) else {
            throw HeifError.overBudget(width: width, height: height)
        }
        return Int(pixels) * 4
    }

    /// The codec need not allocate trailing padding behind the last row.
    static func planeLength(width: UInt32, height: UInt32, stride: Int, bpp: Int) throws -> Int {
        guard bpp > 0, let width = Int(exactly: width), width <= Int.max / bpp else {
            throw HeifError.invalidInput("row byte count overflow")
        }
        let row = width * bpp
        guard stride >= row else { throw HeifError.invalidInput("plane stride smaller than row width") }
        guard let rows = Int(exactly: height), rows > 0 else {
            throw HeifError.invalidInput("image has zero height")
        }
        let (before, overflow) = (rows - 1).multipliedReportingOverflow(by: stride)
        guard !overflow, before <= Int.max - row else { throw HeifError.invalidInput("plane byte length overflow") }
        return before + row
    }

    static func unpack(
        _ plane: UnsafeBufferPointer<UInt8>, width: UInt32, height: UInt32, stride: Int,
        alpha: Bool, premultiplied: Bool, limits: ImageLimits
    ) throws -> [UInt8] {
        let count = try checkedBytes(width: width, height: height, limits: limits)
        let bpp = alpha ? 4 : 3
        let need = try planeLength(width: width, height: height, stride: stride, bpp: bpp)
        guard plane.count >= need, let source = plane.baseAddress else {
            throw HeifError.invalidInput(alpha ? "truncated RGBA plane buffer" : "truncated RGB plane buffer")
        }
        return [UInt8](unsafeUninitializedCapacity: count) { output, initialized in
            for y in 0..<Int(height) {
                var src = source.advanced(by: y * stride)
                var dst = output.baseAddress!.advanced(by: y * Int(width) * 4)
                if alpha && !premultiplied {
                    dst.initialize(from: src, count: Int(width) * 4)
                    continue
                }
                for _ in 0..<width {
                    let a = alpha ? Int(src[3]) : 255
                    if a == 255 {
                        dst[0] = src[0]
                        dst[1] = src[1]
                        dst[2] = src[2]
                    } else {
                        for c in 0..<3 {
                            dst[c] = a == 0 ? 0 : UInt8(clamping: (Int(src[c]) * 255 + a / 2) / a)
                        }
                    }
                    dst[3] = UInt8(a)
                    src += bpp
                    dst += 4
                }
            }
            initialized = count
        }
    }

    typealias Pixels = (width: UInt32, height: UInt32, rgba: [UInt8], gamut: ColorGamut)

    static func readRGBA(_ data: Data, limits: ImageLimits) throws -> Pixels {
        #if !HeifImages
        throw HeifError.featureDisabled
        #elseif canImport(CRuneDesktopImages)
        guard !data.isEmpty else { throw HeifError.invalidInput("empty HEIF input") }
        guard limits.effectiveMaxPixels != 0 else { throw HeifError.overBudget(width: 0, height: 0) }
        func check(_ image: RuneHEIFImage) throws {
            guard image.error != 0 else { return }
            let message = image.message.map(String.init(cString:)) ?? "libheif error \(image.error)"
            switch image.error {
            case -1: throw HeifError.codecUnavailable(message)
            case 2, 3: throw HeifError.invalidInput(message)
            case 6 where image.suberror == 1000: throw HeifError.overBudget(width: 0, height: 0)
            default: throw HeifError.decodeFailed(message)
            }
        }
        func checkedDimensions(_ w: Int32, _ h: Int32) throws -> (UInt32, UInt32) {
            guard w > 0, h > 0 else { throw HeifError.invalidInput("image reported non-positive dimensions") }
            _ = try checkedBytes(width: UInt32(w), height: UInt32(h), limits: limits)
            return (UInt32(w), UInt32(h))
        }
        return try data.withUnsafeBytes { (source: UnsafeRawBufferPointer) in
            var image = RuneHEIFImage()
            rune_heif_open(&image, source.bindMemory(to: UInt8.self).baseAddress, source.count,
                           Int32(clamping: limits.effectiveMaxSide))
            defer { rune_heif_release(&image) }
            try check(image)
            if image.ispe_width > 0, image.ispe_height > 0 {
                _ = try checkedDimensions(image.ispe_width, image.ispe_height)
            }
            _ = try checkedDimensions(image.width, image.height)
            rune_heif_decode(&image)
            try check(image)
            let (w, h) = try checkedDimensions(image.width, image.height)
            guard let plane = image.plane, image.stride > 0 else {
                throw HeifError.decodeFailed("missing interleaved RGB/RGBA plane")
            }
            let alpha = image.has_alpha != 0
            let count = try planeLength(width: w, height: h, stride: Int(image.stride), bpp: alpha ? 4 : 3)
            var bytes = try unpack(.init(start: plane, count: count), width: w, height: h, stride: Int(image.stride),
                                   alpha: alpha, premultiplied: image.premultiplied != 0, limits: limits)
            var profile: Data?
            var gamut: ColorGamut?
            if image.icc_size > 0, image.icc_size <= ImageICCTransform.maxProfileBytes {
                var data = Data(count: image.icc_size)
                let read = data.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
                    rune_heif_icc(&image, raw.bindMemory(to: UInt8.self).baseAddress, raw.count)
                }
                if read != 0 { profile = data }
            } else if let primaries = UInt8(exactly: image.primaries), let transfer = UInt8(exactly: image.transfer) {
                // libheif converts the plane to full-range RGB.
                gamut = ImageICCTransform.cicpGamut(primaries: primaries, transfer: transfer, matrix: 0, fullRange: true)
            }
            let resolved = ImageICCTransform.applyRGBA(icc: profile, cicp: gamut, rgba: &bytes)
            return (w, h, bytes, resolved)
        }
        #else
        throw HeifError.codecUnavailable("system libheif is not available on this target")
        #endif
    }

    static func decode(
        _ data: Data, id: String, maxPx: UInt32?, limits: ImageLimits, alive: () -> Bool
    ) throws -> DecodedImage {
        do {
            var output = try readRGBA(data, limits: maxPx == nil ? limits : limits.forSourceDecode)
            guard alive() else { throw ImageError("image decode cancelled") }
            if let maxPx {
                let (w, h) = LinearMipGenerator.scaledDimensions(width: output.width, height: output.height, maxPx: maxPx)
                _ = try checkedBytes(width: w, height: h, limits: limits)
                (output.width, output.height, output.rgba) = try LinearMipGenerator.downsampleRGBATo(
                    width: output.width, height: output.height, bytes: output.rgba,
                    targetWidth: w, targetHeight: h, maxSourceSide: limits.maxSourceSide
                )
            }
            guard alive() else { throw ImageError("image decode cancelled") }
            let frame = AnimatedImageFrame(decodedWidth: output.width, height: output.height,
                                           rgba: Data(output.rgba), durationSeconds: 0.1)
            return DecodedImage(id: id, width: output.width, height: output.height, mips: [], frames: [frame],
                                gamut: output.gamut, generateMips: limits.mips)
        } catch let error as HeifError {
            throw ImageError(error.description)
        } catch let error as ImageLoadError {
            throw ImageError(error.message)
        }
    }
}
