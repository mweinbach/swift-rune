import Foundation

/// Container family identified by the bounded header probe. APNG and
/// animated WebP use their parent formats. Windows cursors report ICO.
public enum RasterFormat: Sendable, Hashable {
    case png, jpeg, gif, webp, bmp, ico, avif, jxl, exr, ktx2
}

/// Header metadata without decoding pixels or touching an image cache. Upright dimensions
/// are absent when the format or a bounded metadata scan cannot determine the orientation.
public struct RasterInfo: Sendable, Equatable, Hashable {
    public var encodedSize: SIMD2<UInt32>
    public var uprightSize: SIMD2<UInt32>?

    public init(encodedSize: SIMD2<UInt32>, uprightSize: SIMD2<UInt32>? = nil) {
        self.encodedSize = encodedSize
        self.uprightSize = uprightSize
    }
}

/// Validate raster headers against the source limits used for scaled decoding.
public func probeRaster(_ bytes: [UInt8], limits: ImageLimits = .new()) throws -> RasterInfo {
    try probeRasterWithFormat(bytes, limits: limits).info
}

public func probeRaster(_ data: Data, limits: ImageLimits = .new()) throws -> RasterInfo {
    try probeRaster(Array(data), limits: limits)
}

/// Probe metadata and the detected family under the same limits as
/// `probeRaster`. A successful probe does not verify the pixel payload.
public func probeRasterWithFormat(_ bytes: [UInt8], limits: ImageLimits = .new()) throws
    -> (info: RasterInfo, format: RasterFormat) {
    try RasterProbe(bytes).metadata(limits: limits)
}

public func probeRasterWithFormat(_ data: Data, limits: ImageLimits = .new()) throws
    -> (info: RasterInfo, format: RasterFormat) {
    try probeRasterWithFormat(Array(data), limits: limits)
}

internal struct RasterProbe {
    private static let maxItems = 4_096
    private static let maxIFDEntries = 256
    private let bytes: [UInt8]

    init(_ bytes: [UInt8]) { self.bytes = bytes }

    private var png: Bool { bytes.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) }
    private var gif: Bool { bytes.starts(with: "GIF87a".utf8) || bytes.starts(with: "GIF89a".utf8) }

    func metadata(limits: ImageLimits) throws -> (info: RasterInfo, format: RasterFormat) {
        let (format, (w, h)) = try ImageHeaderValidator.probeWithLimits(bytes, limits: limits.forProbe)
        let size = SIMD2(w, h)
        let upright: SIMD2<UInt32>?
        switch format {
        case .png: upright = pngOrientation()?.apply(size)
        case .jpeg: upright = jpegHeader()?.orientation.apply(size)
        case .webp: upright = webPOrientation()?.apply(size)
        case .avif:
            upright = AvifLimits.ftypBrand(bytes) == .still ? AvifLimits.orientation(bytes)?.uprightSize(size) : nil
        case .gif, .bmp, .ico, .exr: upright = size
        case .jxl, .ktx2: upright = nil
        }
        return (RasterInfo(encodedSize: size, uprightSize: upright), format)
    }

    var exifOrientation: UInt8 {
        if png { return pngOrientation()?.code ?? 1 }
        if bytes.starts(with: [255, 216]) { return jpegHeader()?.orientation.code ?? 1 }
        if bytes.starts(with: "RIFF".utf8) { return webPOrientation()?.code ?? 1 }
        return 1
    }

    /// A browser resize target is useful only for formats with predictable upright sizes.
    func webResizeTarget(maxPx: UInt32, limits: ImageLimits) throws -> SIMD2<UInt32>? {
        guard let source = webUprightSize() else { return nil }
        let (w, h) = LinearMipGenerator.scaledDimensions(width: source.x, height: source.y, maxPx: maxPx)
        guard limits.fits(width: w, height: h) else {
            throw ImageLoadError("\(w)×\(h) exceeds maximum decoded size")
        }
        return source == SIMD2(w, h) ? nil : SIMD2(w, h)
    }

    private func webUprightSize() -> SIMD2<UInt32>? {
        if png, bytes.count >= 24, bytes[12..<16].elementsEqual("IHDR".utf8) {
            return pngOrientation()?.apply(SIMD2(u32(16), u32(20)))
        }
        if bytes.starts(with: [255, 216]), let header = jpegHeader(), let size = header.size {
            return header.orientation.apply(size)
        }
        if bytes.starts(with: "BM".utf8), bytes.count >= 26, u32(14, little: true) >= 40 {
            let w = Int32(bitPattern: u32(18, little: true))
            let h = Int32(bitPattern: u32(22, little: true))
            if w > 0, h != 0, h != .min { return SIMD2(UInt32(w), h.magnitude) }
        }
        if gif, bytes.count >= 10 { return SIMD2(u16(6, little: true), u16(8, little: true)) }
        return nil
    }

    private func u16(_ i: Int, little: Bool = false) -> UInt32 {
        let raw = UInt16(bytes[i]) << 8 | UInt16(bytes[i + 1])
        return UInt32(little ? raw.byteSwapped : raw)
    }

    private func u32(_ i: Int, little: Bool = false) -> UInt32 {
        let raw = u16(i) << 16 | u16(i + 2)
        return little ? raw.byteSwapped : raw
    }

    private enum Orientation {
        case normal, exif(UInt8), unknown

        var code: UInt8 {
            if case .exif(let code) = self { return code }
            return 1
        }

        func apply(_ size: SIMD2<UInt32>) -> SIMD2<UInt32>? {
            switch self {
            case .normal: size
            case .exif(let value): value >= 5 ? SIMD2(size.y, size.x) : size
            case .unknown: nil
            }
        }
    }

    /// Ignore malformed orientation fields, but distinguish exhausting a scan budget
    /// from reaching the end of a valid directory that has no orientation.
    private func exif(_ start: Int, _ end: Int) -> Orientation? {
        guard end - start >= 8 else { return nil }
        let little: Bool
        switch u32(start) {
        case 0x4949_2a00: little = true
        case 0x4d4d_002a: little = false
        default: return nil
        }
        guard let offset = Int(exactly: u32(start + 4, little: little)),
              offset <= end - start - 2 else { return nil }
        let count = Int(u16(start + offset, little: little))
        var pos = start + offset + 2
        for _ in 0..<min(count, Self.maxIFDEntries) {
            guard end - pos >= 12 else { return nil }
            if u16(pos, little: little) == 0x0112 {
                guard u16(pos + 2, little: little) == 3, u32(pos + 4, little: little) == 1 else { return nil }
                let value = u16(pos + 8, little: little)
                return (1...8).contains(value) ? .exif(UInt8(value)) : nil
            }
            pos += 12
        }
        return count > Self.maxIFDEntries ? .unknown : .normal
    }

    private func pngOrientation() -> Orientation? {
        var pos = 8
        var count = 0
        while bytes.count - pos >= 12 {
            guard count < Self.maxItems, let size = Int(exactly: u32(pos)) else { return nil }
            count += 1
            guard size <= bytes.count - pos - 12 else { break }
            let tag = bytes[(pos + 4)..<(pos + 8)]
            if tag.elementsEqual("eXIf".utf8) { return exif(pos + 8, pos + 8 + size) ?? .normal }
            if tag.elementsEqual("IEND".utf8) { break }
            pos += 12 + size
        }
        return .normal
    }

    private func jpegHeader() -> (size: SIMD2<UInt32>?, orientation: Orientation)? {
        var pos = 2
        var count = 0
        var size: SIMD2<UInt32>?
        var found = Orientation.normal
        while pos < bytes.count {
            guard count < Self.maxItems else { return nil }
            guard bytes[pos] == 255 else { break }
            while pos < bytes.count && bytes[pos] == 255 { pos += 1 }
            guard pos < bytes.count else { break }
            let marker = bytes[pos]
            count += 1
            pos += 1
            if marker == 1 || (0xd0...0xd8).contains(marker) { continue }
            if marker == 0 || marker == 0xda || marker == 0xd9 { break }
            guard bytes.count - pos >= 2 else { return nil }
            let length = Int(u16(pos))
            guard length >= 2 else { break }
            guard length <= bytes.count - pos else { return nil }
            let payload = pos + 2
            pos += length
            switch marker {
            case 0xe1:
                if bytes[payload..<pos].starts(with: "Exif\0\0".utf8),
                   let orientation = exif(payload + 6, pos) {
                    found = orientation
                }
            case 0xc0...0xc3, 0xc5...0xc7, 0xc9...0xcb, 0xcd...0xcf:
                if pos - payload >= 5 { size = SIMD2(u16(payload + 3), u16(payload + 1)) }
            default: break
            }
        }
        return (size, found)
    }

    /// A header probe cannot promise that all animation decoders honor EXIF.
    /// The bounded WebP decoder composites ANMF patches in encoded coordinates
    /// and can apply the transform itself, including a tag after the last frame.
    var animatedWebPOrientation: UInt8 { webPOrientation(compositing: true)?.code ?? 1 }

    private func webPOrientation(compositing: Bool = false) -> Orientation? {
        guard bytes.count >= 20 else { return nil }
        let tag = bytes[12..<16]
        if tag.elementsEqual("VP8 ".utf8) || tag.elementsEqual("VP8L".utf8) { return .normal }
        guard tag.elementsEqual("VP8X".utf8), bytes.count >= 21 else { return nil }
        let animated = bytes[20] & 0x02 != 0
        let hasExif = bytes[20] & 0x08 != 0
        if animated && hasExif && !compositing { return nil }
        var pos = 12
        var sawFrame = false
        var count = 0
        while let chunk = ImageHeaderValidator.readRiffChunk(bytes, start: pos, end: bytes.count) {
            if pos != 12 {
                guard count < Self.maxItems else { return nil }
                count += 1
                let tag = bytes[pos..<(pos + 4)]
                if tag.elementsEqual("EXIF".utf8) {
                    guard compositing || (!animated && !sawFrame),
                          chunk.payloadEnd - chunk.payloadStart == Int(exactly: u32(pos + 4, little: true)) else { return nil }
                    let payload = bytes[chunk.payloadStart..<chunk.payloadEnd]
                    let start = payload.starts(with: "Exif\0\0".utf8) ? chunk.payloadStart + 6 : chunk.payloadStart
                    return exif(start, chunk.payloadEnd) ?? .normal
                }
                if tag.elementsEqual("ANMF".utf8) {
                    if hasExif && !compositing { return nil }
                    sawFrame = true
                }
            }
            pos = chunk.next
        }
        return hasExif ? nil : .normal
    }
}
