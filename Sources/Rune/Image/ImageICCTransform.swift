import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

// MARK: - Embedded RGB ICC-to-sRGB Conversion (`crates/rune-image/src/icc.rs`)

/// Embedded ICC colour-profile conversion to sRGB for decoded RGBA8 and RGB8 images
/// (`crates/rune-image/src/icc.rs`).
///
/// Matches browser and Skia colour management: RGB ICC profiles convert to sRGB with relative
/// colorimetric intent (clipping out-of-gamut colours and preserving alpha). Untagged images,
/// sRGB-equivalent profiles (detected via a 5×5×5 = 125-colour RGB identity probe), non-RGB
/// profiles (grey, CMYK, Lab, XYZ), oversized profiles (> 16 MiB), and corrupt/unreadable
/// profiles are safe no-ops leaving pixels unchanged.
public final class ImageICCTransform: @unchecked Sendable {
    /// Upper bound on an embedded ICC profile accepted for parsing (16 MiB).
    public static let maxProfileBytes: Int = 16 * 1024 * 1024

    private static let probeLevels: [UInt8] = [0, 32, 128, 192, 255]

    private static let probeRGBA: [UInt8] = {
        var buf = [UInt8](repeating: 0, count: 125 * 4)
        var i = 0
        for r in probeLevels {
            for g in probeLevels {
                for b in probeLevels {
                    buf[i] = r; buf[i + 1] = g; buf[i + 2] = b; buf[i + 3] = 255
                    i += 4
                }
            }
        }
        return buf
    }()

    private enum Implementation: Sendable {
        case matrixTRC(MatrixTRC)
        #if canImport(CoreGraphics)
        case coreGraphics(Data)
        #endif
    }

    private struct MatrixTRC: Sendable {
        // 3x3 matrix mapping source linear RGB -> linear sRGB (already adapted from D50 PCS to D65 sRGB).
        let m00, m01, m02: Float
        let m10, m11, m12: Float
        let m20, m21, m22: Float
        let rLUT: [Float] // 256 entries
        let gLUT: [Float] // 256 entries
        let bLUT: [Float] // 256 entries

        /// A matrix/TRC profile is Display P3 if transforming a 5×5×5 RGB cube
        /// into P3 changes no channel by more than one code point. Test before
        /// gamut clipping so DCI-P3 and sRGB stay distinguishable at saturation.
        var isDisplayP3: Bool {
            for r in ImageICCTransform.probeLevels {
                for g in ImageICCTransform.probeLevels {
                    for b in ImageICCTransform.probeLevels {
                        let lr = rLUT[Int(r)], lg = gLUT[Int(g)], lb = bLUT[Int(b)]
                        let sr = m00 * lr + m01 * lg + m02 * lb
                        let sg = m10 * lr + m11 * lg + m12 * lb
                        let sb = m20 * lr + m21 * lg + m22 * lb
                        let pr = 0.82246197 * sr + 0.17753803 * sg
                        let pg = 0.03319420 * sr + 0.96680580 * sg
                        let pb = 0.01708263 * sr + 0.07239744 * sg + 0.91051993 * sb
                        if abs(Int(LinearMipGenerator.linearToSrgb(pr)) - Int(r)) > 1 ||
                           abs(Int(LinearMipGenerator.linearToSrgb(pg)) - Int(g)) > 1 ||
                           abs(Int(LinearMipGenerator.linearToSrgb(pb)) - Int(b)) > 1 {
                            return false
                        }
                    }
                }
            }
            return true
        }

        func applyPixel(r: UInt8, g: UInt8, b: UInt8) -> (UInt8, UInt8, UInt8) {
            let lr = rLUT[Int(r)]
            let lg = gLUT[Int(g)]
            let lb = bLUT[Int(b)]
            let sr = m00 * lr + m01 * lg + m02 * lb
            let sg = m10 * lr + m11 * lg + m12 * lb
            let sb = m20 * lr + m21 * lg + m22 * lb
            return (
                LinearMipGenerator.linearToSrgb(sr),
                LinearMipGenerator.linearToSrgb(sg),
                LinearMipGenerator.linearToSrgb(sb)
            )
        }
    }

    private let impl: Implementation

    private init(impl: Implementation) {
        self.impl = impl
    }

    public struct Classification: Sendable {
        public let gamut: ColorGamut
        public let transform: ImageICCTransform?
    }

    /// Only full-range identity-matrix RGB with the sRGB transfer function is stored
    /// directly. HDR transfer curves and YUV declarations must go through conversion.
    public static func cicpGamut(primaries: UInt8, transfer: UInt8, matrix: UInt8, fullRange: Bool) -> ColorGamut? {
        guard matrix == 0, fullRange, transfer == 13 else { return nil }
        switch primaries {
        case 1: return .srgb
        case 12: return .displayP3
        default: return nil
        }
    }

    public static func pngCICPGamut(_ bytes: [UInt8]) -> ColorGamut? {
        guard bytes.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) else { return nil }
        var pos = 8
        while bytes.count - pos >= 12 {
            guard let count = Int(exactly: readBE32(bytes, pos)), count <= bytes.count - pos - 12 else { return nil }
            let kind = readBE32(bytes, pos + 4)
            if kind == fourCC("cICP"), count == 4 {
                return cicpGamut(primaries: bytes[pos + 8], transfer: bytes[pos + 9],
                                 matrix: bytes[pos + 10], fullRange: bytes[pos + 11] != 0)
            }
            if kind == fourCC("IDAT") || kind == fourCC("IEND") { return nil }
            pos += count + 12
        }
        return nil
    }

    /// Recognized cICP metadata takes precedence over an embedded ICC profile.
    public static func classify(icc: Data?, cicp: ColorGamut? = nil) -> Classification {
        if let cicp { return Classification(gamut: cicp, transform: nil) }
        guard let icc, let transform = toSRGB(icc) else { return Classification(gamut: .srgb, transform: nil) }
        if case .matrixTRC(let matrix) = transform.impl, matrix.isDisplayP3 {
            return Classification(gamut: .displayP3, transform: nil)
        }
        return Classification(gamut: .srgb, transform: transform)
    }

    @discardableResult
    public static func applyRGBA(icc: Data?, cicp: ColorGamut? = nil, rgba: inout [UInt8]) -> ColorGamut {
        let action = classify(icc: icc, cicp: cicp)
        action.transform?.applyRGBA(&rgba)
        return action.gamut
    }

    @discardableResult
    public static func applyRGB(icc: Data?, cicp: ColorGamut? = nil, rgb: inout [UInt8]) -> ColorGamut {
        let action = classify(icc: icc, cicp: cicp)
        action.transform?.applyRGB(&rgb)
        return action.gamut
    }

    /// Parses `icc` and builds a relative-colorimetric RGB-to-sRGB transform.
    /// Returns `nil` when `icc` is empty, exceeds `maxProfileBytes`, cannot be parsed, is not
    /// an RGB profile, or maps the 125-colour probe identically to sRGB.
    public static func toSRGB(_ icc: Data) -> ImageICCTransform? {
        guard !icc.isEmpty, icc.count <= maxProfileBytes, icc.count >= 128 else {
            return nil
        }
        let bytes = Array(icc)
        // ICC profile header validation:
        // bytes 36..40 == "acsp"
        guard bytes[36] == 0x61, bytes[37] == 0x63, bytes[38] == 0x73, bytes[39] == 0x70 else {
            return nil
        }
        // Color space of data at bytes 16..20 must be "RGB " (0x52 0x47 0x42 0x20).
        guard bytes[16] == 0x52, bytes[17] == 0x47, bytes[18] == 0x42, bytes[19] == 0x20 else {
            return nil
        }

        if let matrix = parseMatrixTRC(bytes) {
            let transform = ImageICCTransform(impl: .matrixTRC(matrix))
            var probe = probeRGBA
            transform.applyRGBA(&probe)
            if probe == probeRGBA {
                return nil
            }
            return transform
        }

        #if canImport(CoreGraphics)
        if let cgTransform = makeCoreGraphicsTransform(icc) {
            var probe = probeRGBA
            cgTransform.applyRGBA(&probe)
            if probe == probeRGBA {
                return nil
            }
            return cgTransform
        }
        #endif

        return nil
    }

    /// Converts straight-alpha RGBA8 pixels in place to sRGB, preserving alpha.
    public func applyRGBA(_ rgba: inout [UInt8]) {
        let validLen = rgba.count - (rgba.count % 4)
        guard validLen > 0 else { return }
        switch impl {
        case .matrixTRC(let mat):
            rgba.withUnsafeMutableBufferPointer { buf in
                var i = 0
                while i < validLen {
                    let (r, g, b) = mat.applyPixel(r: buf[i], g: buf[i + 1], b: buf[i + 2])
                    buf[i] = r
                    buf[i + 1] = g
                    buf[i + 2] = b
                    i += 4
                }
            }
        #if canImport(CoreGraphics)
        case .coreGraphics(let iccData):
            Self.applyCoreGraphicsRGBA(iccData: iccData, rgba: &rgba, validLen: validLen)
        #endif
        }
    }

    /// Converts opaque RGB8 pixels in place to sRGB.
    public func applyRGB(_ rgb: inout [UInt8]) {
        let validLen = rgb.count - (rgb.count % 3)
        guard validLen > 0 else { return }
        switch impl {
        case .matrixTRC(let mat):
            rgb.withUnsafeMutableBufferPointer { buf in
                var i = 0
                while i < validLen {
                    let (r, g, b) = mat.applyPixel(r: buf[i], g: buf[i + 1], b: buf[i + 2])
                    buf[i] = r
                    buf[i + 1] = g
                    buf[i + 2] = b
                    i += 3
                }
            }
        #if canImport(CoreGraphics)
        case .coreGraphics(let iccData):
            // Convert in 1024-pixel chunks via RGBA scratch to stay memory-bounded.
            let chunkPixels = 1024
            var rgbaChunk = [UInt8](repeating: 255, count: chunkPixels * 4)
            let totalPixels = validLen / 3
            var pixelOffset = 0
            while pixelOffset < totalPixels {
                let count = min(chunkPixels, totalPixels - pixelOffset)
                for p in 0..<count {
                    let s = (pixelOffset + p) * 3
                    let d = p * 4
                    rgbaChunk[d] = rgb[s]
                    rgbaChunk[d + 1] = rgb[s + 1]
                    rgbaChunk[d + 2] = rgb[s + 2]
                    rgbaChunk[d + 3] = 255
                }
                Self.applyCoreGraphicsRGBA(iccData: iccData, rgba: &rgbaChunk, validLen: count * 4)
                for p in 0..<count {
                    let s = p * 4
                    let d = (pixelOffset + p) * 3
                    rgb[d] = rgbaChunk[s]
                    rgb[d + 1] = rgbaChunk[s + 1]
                    rgb[d + 2] = rgbaChunk[s + 2]
                }
                pixelOffset += count
            }
        #endif
        }
    }

    /// Convenience: converts `rgba` in place to sRGB when `icc` carries a non-identity RGB ICC profile.
    public static func convertRGBAToSRGB(icc: Data?, rgba: inout [UInt8]) {
        guard let icc, let transform = toSRGB(icc) else { return }
        transform.applyRGBA(&rgba)
    }

    /// Convenience: converts `rgb` in place to sRGB when `icc` carries a non-identity RGB ICC profile.
    public static func convertRGBToSRGB(icc: Data?, rgb: inout [UInt8]) {
        guard let icc, let transform = toSRGB(icc) else { return }
        transform.applyRGB(&rgb)
    }

    // MARK: - Embedded ICC Extraction (PNG iCCP, JPEG APP2, WebP ICCP, GIF ICCRGBG1, AVIF colr)

    /// Extracts an embedded ICC profile from encoded PNG, JPEG, WebP, GIF, or AVIF bytes, if present.
    public static func extractEmbeddedProfile(from data: Data) -> Data? {
        extractEmbeddedProfile(Array(data))
    }

    internal static func extractEmbeddedProfile(_ bytes: [UInt8]) -> Data? {
        if bytes.starts(with: [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]) {
            return extractPNGProfile(bytes)
        }
        if bytes.starts(with: [0xff, 0xd8]) {
            return extractJPEGProfile(bytes)
        }
        if bytes.count >= 12 && bytes[0] == 0x52 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x46
            && bytes[8] == 0x57 && bytes[9] == 0x45 && bytes[10] == 0x42 && bytes[11] == 0x50 {
            return extractWebPProfile(bytes)
        }
        if bytes.starts(with: [0x47, 0x49, 0x46, 0x38]) {
            return extractGIFProfile(bytes)
        }
        if AvifLimits.ftypBrand(bytes) == .still {
            return try? AvifLimits.inspect(bytes, limits: .new())
        }
        return nil
    }

    private static func extractPNGProfile(_ bytes: [UInt8]) -> Data? {
        var pos = 8
        while bytes.count - pos >= 12 {
            let len = Int(clamping: readBE32(bytes, pos))
            let t0 = bytes[pos + 4], t1 = bytes[pos + 5], t2 = bytes[pos + 6], t3 = bytes[pos + 7]
            let dataStart = pos + 8
            guard let dataEnd = dataStart.addingChecked(len), let next = dataEnd.addingChecked(4), next <= bytes.count else {
                break
            }
            if t0 == 0x69 && t1 == 0x43 && t2 == 0x43 && t3 == 0x50 { // iCCP
                // name\0 + compression_method(0) + zlib stream
                var nul = dataStart
                while nul < dataEnd && bytes[nul] != 0 { nul += 1 }
                let compStart = nul + 2
                if compStart < dataEnd && bytes[nul + 1] == 0 {
                    if let inflated = inflateZlib(Array(bytes[compStart..<dataEnd]), maxBytes: maxProfileBytes) {
                        return Data(inflated)
                    }
                }
                return nil
            }
            if t0 == 0x49 && t1 == 0x44 && t2 == 0x41 && t3 == 0x54 { break } // IDAT
            pos = next
        }
        return nil
    }

    private static func extractJPEGProfile(_ bytes: [UInt8]) -> Data? {
        let sig: [UInt8] = Array("ICC_PROFILE\0".utf8)
        var chunks: [Int: ArraySlice<UInt8>] = [:]
        var totalChunks = 0
        var i = 2
        while i + 2 <= bytes.count {
            guard bytes[i] == 0xff else { break }
            while i < bytes.count && bytes[i] == 0xff { i += 1 }
            guard i < bytes.count else { break }
            let marker = bytes[i]
            i += 1
            if marker == 0xd9 || marker == 0xda { break }
            if marker == 0x01 || (marker >= 0xd0 && marker <= 0xd8) { continue }
            guard i + 2 <= bytes.count else { break }
            let len = Int((UInt16(bytes[i]) << 8) | UInt16(bytes[i + 1]))
            guard len >= 2, i + len <= bytes.count else { break }
            if marker == 0xe2 && len >= 2 + sig.count + 2 {
                let pStart = i + 2
                if bytes[pStart..<(pStart + sig.count)].elementsEqual(sig) {
                    let seq = Int(bytes[pStart + sig.count])
                    let total = Int(bytes[pStart + sig.count + 1])
                    if seq >= 1 && total >= 1 && seq <= total {
                        totalChunks = total
                        chunks[seq] = bytes[(pStart + sig.count + 2)..<(i + len)]
                    }
                }
            }
            i += len
        }
        guard totalChunks > 0 && chunks.count == totalChunks else { return nil }
        var out = Data()
        for seq in 1...totalChunks {
            guard let slice = chunks[seq] else { return nil }
            guard out.count + slice.count <= maxProfileBytes else { return nil }
            out.append(contentsOf: slice)
        }
        return out
    }

    private static func extractWebPProfile(_ bytes: [UInt8]) -> Data? {
        var pos = 12
        while bytes.count - pos >= 8 {
            let size = Int(clamping: UInt32(bytes[pos + 4]) | (UInt32(bytes[pos + 5]) << 8) | (UInt32(bytes[pos + 6]) << 16) | (UInt32(bytes[pos + 7]) << 24))
            let start = pos + 8
            guard let end = start.addingChecked(size), end <= bytes.count else { break }
            if bytes[pos] == 0x49 && bytes[pos + 1] == 0x43 && bytes[pos + 2] == 0x43 && bytes[pos + 3] == 0x50 { // ICCP
                guard size <= maxProfileBytes else { return nil }
                return Data(bytes[start..<end])
            }
            guard end < bytes.count else { break }
            pos = end + (size & 1)
        }
        return nil
    }

    private static func extractGIFProfile(_ bytes: [UInt8]) -> Data? {
        let appId: [UInt8] = Array("ICCRGBG1012".utf8)
        guard bytes.count >= 13 else { return nil }
        var pos = 13
        if (bytes[10] & 0x80) != 0 {
            pos += 3 << (Int(bytes[10] & 0x07) + 1)
        }
        while pos < bytes.count {
            let tag = bytes[pos]
            if tag == 0x3b { break }
            if tag == 0x21 {
                guard pos + 2 < bytes.count else { break }
                let label = bytes[pos + 1]
                pos += 2
                if label == 0xff && pos < bytes.count {
                    let blkSize = Int(bytes[pos])
                    if blkSize == 11 && pos + 1 + 11 <= bytes.count && bytes[(pos + 1)..<(pos + 12)].elementsEqual(appId) {
                        pos += 12
                        var out: [UInt8] = []
                        while pos < bytes.count {
                            let n = Int(bytes[pos])
                            pos += 1
                            if n == 0 { break }
                            guard pos + n <= bytes.count, out.count + n <= maxProfileBytes else { return nil }
                            out.append(contentsOf: bytes[pos..<(pos + n)])
                            pos += n
                        }
                        return out.isEmpty ? nil : Data(out)
                    }
                }
                while pos < bytes.count {
                    let n = Int(bytes[pos])
                    pos += 1
                    if n == 0 { break }
                    pos += n
                }
            } else if tag == 0x2c {
                break
            } else {
                break
            }
        }
        return nil
    }

    /// Inflates a zlib-wrapped (RFC 1950) deflate stream using `ImageGzip` by wrapping its raw deflate
    /// body in a synthetic gzip header or parsing zlib directly.
    private static func inflateZlib(_ bytes: [UInt8], maxBytes: Int) -> [UInt8]? {
        guard bytes.count >= 6 else { return nil }
        let cmf = bytes[0], flg = bytes[1]
        guard (cmf & 0x0f) == 8, ((UInt16(cmf) << 8 | UInt16(flg)) % 31) == 0 else { return nil }
        var start = 2
        if (flg & 0x20) != 0 { start += 4 }
        guard start + 4 <= bytes.count else { return nil }
        // Use PortablePNG.inflateZlib if available or raw deflate inflate via gzip wrapper:
        // Actually PortablePNG does not expose raw inflate; synthesize a valid DEFLATE parse via
        // a tiny self-contained zlib check or reuse PortablePNG.decompressZlib? Let's just use our own
        // zlib inflate helper below? Wait: we can wrap raw deflate in a dummy gzip only if we knew CRC/size,
        // so let's directly decode raw deflate cleanly using a small local helper or check if `ImageGzip` can expose `inflateRaw`.
        return try? ImageGzip.inflateZlib(bytes, maxBytes: maxBytes)
    }

    // MARK: - Pure-Swift ICC Matrix-TRC Parser (Cross-Platform)

    private static func parseMatrixTRC(_ bytes: [UInt8]) -> MatrixTRC? {
        guard bytes.count >= 132 else { return nil }
        let tagCount = Int(clamping: readBE32(bytes, 128))
        guard tagCount > 0 && tagCount <= 256, 132 + tagCount * 12 <= bytes.count else { return nil }

        var tags: [UInt32: Range<Int>] = [:]
        for i in 0..<tagCount {
            let base = 132 + i * 12
            let sig = readBE32(bytes, base)
            let off = Int(clamping: readBE32(bytes, base + 4))
            let len = Int(clamping: readBE32(bytes, base + 8))
            guard off >= 128, let end = off.addingChecked(len), end <= bytes.count else { continue }
            tags[sig] = off..<end
        }

        // If the profile has A2B0 LUT tags (complex CLUT profile), prefer CoreGraphics on Apple
        // unless Matrix-TRC is present without A2B0.
        if tags[fourCC("A2B0")] != nil {
            #if canImport(CoreGraphics)
            return nil
            #endif
        }

        guard let rXYZRange = tags[fourCC("rXYZ")],
              let gXYZRange = tags[fourCC("gXYZ")],
              let bXYZRange = tags[fourCC("bXYZ")],
              let rTRCRange = tags[fourCC("rTRC")],
              let gTRCRange = tags[fourCC("gTRC")],
              let bTRCRange = tags[fourCC("bTRC")],
              let rXYZ = parseXYZ(bytes, range: rXYZRange),
              let gXYZ = parseXYZ(bytes, range: gXYZRange),
              let bXYZ = parseXYZ(bytes, range: bXYZRange),
              let rLUT = parseTRC(bytes, range: rTRCRange),
              let gLUT = parseTRC(bytes, range: gTRCRange),
              let bLUT = parseTRC(bytes, range: bTRCRange) else {
            return nil
        }

        // PCS XYZ (D50) -> linear sRGB (D65) with Bradford chromatic adaptation D50 -> D65:
        // Exact sRGB D50-adapted XYZ -> linear sRGB matrix (inverse of ICC sRGB D50 matrix):
        //   [  3.1338561, -1.6168667, -0.4906146 ]
        //   [ -0.9787684,  1.9161415,  0.0334540 ]
        //   [  0.0719453, -0.2289914,  1.4052427 ]
        let x2s: [[Double]] = [
            [ 3.1338561, -1.6168667, -0.4906146],
            [-0.9787684,  1.9161415,  0.0334540],
            [ 0.0719453, -0.2289914,  1.4052427],
        ]
        // Source RGB -> PCS D50 XYZ matrix has columns (rXYZ, gXYZ, bXYZ).
        let src: [[Double]] = [
            [rXYZ.0, gXYZ.0, bXYZ.0],
            [rXYZ.1, gXYZ.1, bXYZ.1],
            [rXYZ.2, gXYZ.2, bXYZ.2],
        ]
        func mul(_ row: Int, _ col: Int) -> Float {
            Float(x2s[row][0] * src[0][col] + x2s[row][1] * src[1][col] + x2s[row][2] * src[2][col])
        }
        return MatrixTRC(
            m00: mul(0, 0), m01: mul(0, 1), m02: mul(0, 2),
            m10: mul(1, 0), m11: mul(1, 1), m12: mul(1, 2),
            m20: mul(2, 0), m21: mul(2, 1), m22: mul(2, 2),
            rLUT: rLUT, gLUT: gLUT, bLUT: bLUT
        )
    }

    private static func parseXYZ(_ bytes: [UInt8], range: Range<Int>) -> (Double, Double, Double)? {
        guard range.count >= 20, readBE32(bytes, range.lowerBound) == fourCC("XYZ ") else { return nil }
        let x = Double(Int32(bitPattern: readBE32(bytes, range.lowerBound + 8))) / 65536.0
        let y = Double(Int32(bitPattern: readBE32(bytes, range.lowerBound + 12))) / 65536.0
        let z = Double(Int32(bitPattern: readBE32(bytes, range.lowerBound + 16))) / 65536.0
        guard x.isFinite && y.isFinite && z.isFinite else { return nil }
        return (x, y, z)
    }

    private static func parseTRC(_ bytes: [UInt8], range: Range<Int>) -> [Float]? {
        guard range.count >= 12 else { return nil }
        let tagType = readBE32(bytes, range.lowerBound)
        if tagType == fourCC("curv") {
            let count = Int(clamping: readBE32(bytes, range.lowerBound + 8))
            if count == 0 {
                return (0..<256).map { Float($0) / 255.0 }
            }
            if count == 1 {
                guard range.count >= 14 else { return nil }
                let gammaFixed = UInt16(bytes[range.lowerBound + 12]) << 8 | UInt16(bytes[range.lowerBound + 13])
                let gamma = Double(gammaFixed) / 256.0
                return (0..<256).map { Float(pow(Double($0) / 255.0, gamma)) }
            }
            guard count <= 65536, range.count >= 12 + count * 2 else { return nil }
            var table = [Double](repeating: 0, count: count)
            for i in 0..<count {
                let off = range.lowerBound + 12 + i * 2
                table[i] = Double((UInt16(bytes[off]) << 8) | UInt16(bytes[off + 1])) / 65535.0
            }
            return (0..<256).map { i in
                let pos = Double(i) / 255.0 * Double(count - 1)
                let lo = Int(pos)
                let hi = min(lo + 1, count - 1)
                let frac = pos - Double(lo)
                return Float(table[lo] * (1.0 - frac) + table[hi] * frac)
            }
        } else if tagType == fourCC("para") {
            guard range.count >= 16 else { return nil }
            let funcType = (UInt16(bytes[range.lowerBound + 8]) << 8) | UInt16(bytes[range.lowerBound + 9])
            let paramCount: Int
            switch funcType {
            case 0: paramCount = 1
            case 1: paramCount = 3
            case 2: paramCount = 4
            case 3: paramCount = 5
            case 4: paramCount = 7
            default: return nil
            }
            guard range.count >= 12 + paramCount * 4 else { return nil }
            var p = [Double](repeating: 0, count: 7)
            for k in 0..<paramCount {
                p[k] = Double(Int32(bitPattern: readBE32(bytes, range.lowerBound + 12 + k * 4))) / 65536.0
            }
            let g = p[0], a = p[1], b = p[2], c = p[3], d = p[4], e = p[5], f = p[6]
            guard g.isFinite && g >= 0.0 else { return nil }
            if (funcType == 1 || funcType == 2) && !(a > 0.0) { return nil }
            return (0..<256).map { i in
                let x = Double(i) / 255.0
                let y: Double
                switch funcType {
                case 0:
                    y = pow(x, g)
                case 1:
                    let base = a * x + b
                    y = (x >= (-b / a) && base > 0.0) ? pow(base, g) : 0.0
                case 2:
                    let base = a * x + b
                    y = (x >= (-b / a) && base > 0.0) ? (pow(base, g) + c) : c
                case 3:
                    if x >= d {
                        let base = a * x + b
                        y = base > 0.0 ? pow(base, g) : 0.0
                    } else {
                        y = c * x
                    }
                case 4:
                    if x >= d {
                        let base = a * x + b
                        y = (base > 0.0 ? pow(base, g) : 0.0) + e
                    } else {
                        y = c * x + f
                    }
                default:
                    y = x
                }
                guard y.isFinite else { return 0.0 }
                return Float(min(max(y, 0.0), 1.0))
            }
        }
        return nil
    }

    #if canImport(CoreGraphics)
    private static func makeCoreGraphicsTransform(_ icc: Data) -> ImageICCTransform? {
        guard let srcCS = CGColorSpace(iccData: icc as CFData),
              srcCS.model == .rgb else {
            return nil
        }
        return ImageICCTransform(impl: .coreGraphics(icc))
    }

    private static func applyCoreGraphicsRGBA(iccData: Data, rgba: inout [UInt8], validLen: Int) {
        guard let srcCS = CGColorSpace(iccData: iccData as CFData),
              let dstCS = CGColorSpace(name: CGColorSpace.sRGB) else {
            return
        }
        let pixelCount = validLen / 4
        guard pixelCount > 0 else { return }
        // Preserve straight alpha explicitly while converting RGB through CGContext.
        var alphas = [UInt8](repeating: 255, count: pixelCount)
        for i in 0..<pixelCount {
            alphas[i] = rgba[i * 4 + 3]
            rgba[i * 4 + 3] = 255
        }
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue)
        let providerData = Data(bytes: rgba, count: validLen)
        guard let provider = CGDataProvider(data: providerData as CFData),
              let srcImage = CGImage(
                  width: pixelCount,
                  height: 1,
                  bitsPerComponent: 8,
                  bitsPerPixel: 32,
                  bytesPerRow: validLen,
                  space: srcCS,
                  bitmapInfo: bitmapInfo,
                  provider: provider,
                  decode: nil,
                  shouldInterpolate: false,
                  intent: .relativeColorimetric
              ) else {
            for i in 0..<pixelCount { rgba[i * 4 + 3] = alphas[i] }
            return
        }
        rgba.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress,
                  let ctx = CGContext(
                      data: base,
                      width: pixelCount,
                      height: 1,
                      bitsPerComponent: 8,
                      bytesPerRow: validLen,
                      space: dstCS,
                      bitmapInfo: bitmapInfo.rawValue
                  ) else { return }
            ctx.draw(srcImage, in: CGRect(x: 0, y: 0, width: pixelCount, height: 1))
        }
        for i in 0..<pixelCount {
            rgba[i * 4 + 3] = alphas[i]
        }
    }
    #endif

    @inline(__always)
    private static func fourCC(_ s: StaticString) -> UInt32 {
        s.withUTF8Buffer { buf in
            (UInt32(buf[0]) << 24) | (UInt32(buf[1]) << 16) | (UInt32(buf[2]) << 8) | UInt32(buf[3])
        }
    }

    @inline(__always)
    private static func readBE32(_ bytes: [UInt8], _ i: Int) -> UInt32 {
        (UInt32(bytes[i]) << 24) | (UInt32(bytes[i + 1]) << 16) | (UInt32(bytes[i + 2]) << 8) | UInt32(bytes[i + 3])
    }
}

private extension Int {
    func addingChecked(_ other: Int) -> Int? {
        let (val, ov) = self.addingReportingOverflow(other)
        return ov ? nil : val
    }
}

// MARK: - Zlib Inflate Extension on ImageGzip

extension ImageGzip {
    /// Inflates a zlib-wrapped (RFC 1950) DEFLATE stream capped at `maxBytes` (used by PNG `iCCP` ICC extraction),
    /// reusing `ImageGzip.inflateRawDeflate` so Huffman validation and bomb caps match SVGZ decompression.
    internal static func inflateZlib(_ bytes: [UInt8], maxBytes: Int) throws -> [UInt8] {
        guard bytes.count >= 6 else { throw ImageLoadError("malformed zlib stream") }
        let cmf = bytes[0], flg = bytes[1]
        guard (cmf & 0x0f) == 8, ((UInt16(cmf) << 8 | UInt16(flg)) % 31) == 0 else {
            throw ImageLoadError("malformed zlib header")
        }
        var start = 2
        if (flg & 0x20) != 0 { start += 4 }
        guard start + 4 <= bytes.count else { throw ImageLoadError("truncated zlib stream") }
        let rawDeflate = Array(bytes[start..<(bytes.count - 4)])
        var out: [UInt8] = []
        _ = try inflateRawDeflate(rawDeflate, start: 0, out: &out, maxBytes: maxBytes)
        return out
    }
}
