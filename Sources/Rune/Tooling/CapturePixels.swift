import Foundation
import RuneRef

/// Packing and color conversion at the readback boundary. The 16-bit paths
/// operate on the source texture without passing through an 8-bit preview.
enum CapturePixels {
    /// PNG samples are full-range RGB, independent of the video matrix.
    static func hdrPNGCICP(_ color: SurfaceColorInfo) -> SIMD4<UInt8>? {
        let transfer: UInt8
        switch color.transfer {
        case .pq: transfer = 16
        case .hlg: transfer = 18
        case .srgb, .bt709, .linear: return nil
        }
        let primaries: UInt8 = switch color.gamut {
        case .bt2020: 9
        case .displayP3: 12
        case .srgb: 1
        }
        return SIMD4(primaries, transfer, 0, 1)
    }

    static func writePNG16LE(
        to file: URL, width: Int, height: Int, bytes: [UInt8], color: SurfaceColorInfo
    ) throws {
        let data = try PortablePNG.encodeRGBA16LE(width: width, height: height, bytes: bytes, cicp: hdrPNGCICP(color))
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file, options: .runeOutput)
    }

    static let srgbDecodeTable = (0...255).map { Color.extendedSrgbDecode(Float($0) / 255) }

    static func expand10(_ x: UInt16) -> UInt16 {
        let v = x & 0x3ff
        return (v << 6) | (v >> 4)
    }

    static func expand2(_ x: UInt16) -> UInt16 { (x & 3) * 0x5555 }
    static func expand8(_ x: UInt8) -> UInt16 { UInt16(x) * 257 }
    static func narrow(_ x: UInt16) -> UInt8 { UInt8((UInt32(x) * 255 + 32_768) / 65_535) }

    @inline(__always)
    static func unit(_ value: Float) -> Float { value.isNaN ? 0 : min(1, max(0, value)) }

    @inline(__always)
    static func byte(_ value: Float) -> UInt8 { UInt8((unit(value) * 255).rounded()) }

    @inline(__always)
    static func u16(_ value: Float) -> UInt16 { value.isFinite ? UInt16((unit(value) * 65_535).rounded()) : 0 }

    @inline(__always)
    static func read16(_ raw: [UInt8], _ i: Int) -> UInt16 { UInt16(raw[i]) | (UInt16(raw[i + 1]) << 8) }

    @inline(__always)
    static func read32(_ raw: [UInt8], _ i: Int) -> UInt32 {
        UInt32(read16(raw, i)) | (UInt32(read16(raw, i + 2)) << 16)
    }

    @inline(__always)
    static func put16(_ value: UInt16, into bytes: inout [UInt8], at i: Int) {
        bytes[i] = UInt8(truncatingIfNeeded: value)
        bytes[i + 1] = UInt8(value >> 8)
    }

    @inline(__always)
    static func unpack10(_ word: UInt32) -> SIMD4<Float> {
        SIMD4(Float(word & 1023) / 1023, Float((word >> 10) & 1023) / 1023,
              Float((word >> 20) & 1023) / 1023, Float(word >> 30) / 3)
    }

    @inline(__always)
    static func unpackHalf(_ bytes: [UInt8], _ i: Int) -> SIMD4<Float> {
        SIMD4(f16BitsToF32(read16(bytes, i)), f16BitsToF32(read16(bytes, i + 2)),
              f16BitsToF32(read16(bytes, i + 4)), f16BitsToF32(read16(bytes, i + 6)))
    }

    static func rgba16To8(_ bytes: [UInt8]) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: bytes.count / 2)
        for i in out.indices { out[i] = narrow(read16(bytes, i * 2)) }
        return out
    }

    static func writeEncoded(
        _ pixel: SIMD4<Float>, encode: CaptureEncode, into out: inout [UInt8], at i: Int
    ) {
        let rgb: SIMD3<Float>
        if encode.isHDR {
            rgb = encode.encodeHDR(SIMD3(pixel.x, pixel.y, pixel.z))
        } else {
            rgb = SIMD3(Color.extendedSrgbEncode(unit(pixel.x)), Color.extendedSrgbEncode(unit(pixel.y)),
                        Color.extendedSrgbEncode(unit(pixel.z)))
        }
        put16(u16(rgb.x), into: &out, at: i)
        put16(u16(rgb.y), into: &out, at: i + 2)
        put16(u16(rgb.z), into: &out, at: i + 4)
        put16(u16(pixel.w), into: &out, at: i + 6)
    }

    private static func straight(_ raw: SIMD4<Float>, premultiplied: Bool) -> SIMD4<Float> {
        let a = unit(raw.w)
        guard a > 0, raw.w.isFinite else { return .zero }
        var rgba = premultiplied && a < 1 ? raw / a : raw
        rgba.w = a
        return rgba
    }

    static func decodeRGBA8(
        _ raw: [UInt8], format: GpuTextureFormat, premultiplied: Bool
    ) -> [UInt8] {
        if format == .bgra8Unorm || format == .bgra8UnormSrgb {
            var out = raw
            for i in stride(from: 0, to: raw.count - 3, by: 4) { out.swapAt(i, i + 2) }
            return out
        }
        guard GpuCapturePlan.isHighDepth(format) else { return raw }
        let count = raw.count / (format == .rgba16Float ? 8 : 4)
        var out = [UInt8](repeating: 0, count: count * 4)
        for p in 0..<count {
            let sample = format == .rgba16Float ? unpackHalf(raw, p * 8) : unpack10(read32(raw, p * 4))
            let pixel = straight(sample, premultiplied: premultiplied)
            for c in 0..<3 { out[p * 4 + c] = byte(Color.extendedSrgbEncode(unit(pixel[c]))) }
            out[p * 4 + 3] = byte(pixel.w)
        }
        return out
    }

    static func decodeRGBA64LE(
        _ raw: [UInt8], format: GpuTextureFormat, premultiplied: Bool,
        srgbBlend: Bool, encode: CaptureEncode
    ) -> [UInt8] {
        guard GpuCapturePlan.isHighDepth(format) else {
            let bytes = decodeRGBA8(raw, format: format, premultiplied: premultiplied)
            var out = [UInt8](repeating: 0, count: bytes.count * 2)
            for i in bytes.indices { put16(expand8(bytes[i]), into: &out, at: i * 2) }
            return out
        }
        let count = raw.count / (format == .rgba16Float ? 8 : 4)
        var out = [UInt8](repeating: 0, count: count * 8)
        for p in 0..<count {
            let pixel: SIMD4<Float>
            if format == .rgba16Float {
                pixel = straight(unpackHalf(raw, p * 8), premultiplied: premultiplied)
            } else {
                let word = read32(raw, p * 4)
                if srgbBlend && !encode.isHDR {
                    // Already transfer-encoded. Preserve exact R10, G10, B10
                    // values when the client requested a straight-alpha target.
                    if !premultiplied || word >> 30 == 3 {
                        for c in 0..<3 {
                            let channel = UInt16(truncatingIfNeeded: word >> (10 * c))
                            put16(expand10(channel), into: &out, at: p * 8 + 2 * c)
                        }
                        put16(expand2(UInt16(word >> 30)), into: &out, at: p * 8 + 6)
                    } else {
                        let sample = straight(unpack10(word), premultiplied: true)
                        for c in 0..<4 { put16(u16(sample[c]), into: &out, at: p * 8 + 2 * c) }
                    }
                    continue
                }
                pixel = straight(unpack10(word), premultiplied: premultiplied)
            }
            if pixel.w > 0 { writeEncoded(pixel, encode: encode, into: &out, at: p * 8) }
        }
        return out
    }
}

struct DecodedCaptureFrame {
    let rgba8: [UInt8]?
    let rgba16LE: [UInt8]?
    let color: SurfaceColorInfo

    var byteLen: Int { rgba16LE?.count ?? rgba8?.count ?? 0 }

    init(
        raw: [UInt8], format: GpuTextureFormat, premultiplied: Bool, srgbBlend: Bool,
        encode: CaptureEncode, needRGBA8: Bool, needRGBA16: Bool
    ) {
        color = encode.colorInfo(format, srgbBlend: srgbBlend)
        if needRGBA16 && GpuCapturePlan.isHighDepth(format) {
            let wide = CapturePixels.decodeRGBA64LE(raw, format: format, premultiplied: premultiplied,
                                                    srgbBlend: srgbBlend, encode: encode)
            rgba16LE = wide
            if !needRGBA8 { rgba8 = nil }
            else if encode.isHDR {
                rgba8 = CapturePixels.decodeRGBA8(raw, format: format, premultiplied: premultiplied)
            } else { rgba8 = CapturePixels.rgba16To8(wide) }
        } else {
            rgba8 = CapturePixels.decodeRGBA8(raw, format: format, premultiplied: premultiplied)
            rgba16LE = nil
        }
    }
}
