import Foundation
#if canImport(simd)
import simd
#endif

/// Premultiplied BGRA8 blending matching `Bgra8Unorm` and `Bgra8UnormSrgb` GPU quantization (`cpu_boot/blend.rs`).
public enum CpuBootBlend {
    /// Adding and subtracting `2^23 * 1.5` rounds IEEE-754 f32 to nearest integer, ties to even.
    private static let magic: Float = 12_582_912.0

    @inline(__always)
    private static func decodeSRGBUnit(_ s: Float) -> Float {
        s <= 0.04045 ? (s / 12.92) : powf((s + 0.055) / 1.055, 2.4)
    }

    /// Exact 256-entry IEC 61966-2-1 sRGB byte -> linear float lookup table.
    public static let srgbToLinearTable: [Float] = (0..<256).map { i in
        decodeSRGBUnit(Float(i) / 255.0)
    }

    /// Exact linear threshold cutoffs `decodeSRGB((k - 0.5) / 255)` for branchless linear -> sRGB8 quantization.
    private static let linearToSrgbCutoffs: [Float] = {
        var cuts = [Float](repeating: 0.0, count: 256)
        for k in 1..<256 {
            cuts[k] = decodeSRGBUnit((Float(k) - 0.5) / 255.0)
        }
        return cuts
    }()

    @inline(__always)
    public static func srgbToLinear(_ byte: UInt8) -> Float {
        srgbToLinearTable[Int(byte)]
    }

    /// Exact piecewise IEC 61966-2-1 linear float -> sRGB8 byte quantization (matches `.bgra8Unorm_srgb`).
    @inline(__always)
    public static func linearToSrgbByte(_ linear: Float) -> UInt8 {
        if linear.isNaN || linear <= 0.0 { return 0 }
        if linear >= 1.0 { return 255 }
        let cuts = linearToSrgbCutoffs
        var r = 0
        if linear >= cuts[r + 128] { r += 128 }
        if linear >= cuts[r + 64] { r += 64 }
        if linear >= cuts[r + 32] { r += 32 }
        if linear >= cuts[r + 16] { r += 16 }
        if linear >= cuts[r + 8] { r += 8 }
        if linear >= cuts[r + 4] { r += 4 }
        if linear >= cuts[r + 2] { r += 2 }
        if linear >= cuts[r + 1] { r += 1 }
        return UInt8(r)
    }

    @inline(__always)
    public static func quantize(_ x: Float) -> UInt8 {
        let clamped = min(max(0.0, x), 255.0)
        return UInt8(((clamped + magic) - magic))
    }

    @inline(__always)
    public static func quantizeColor(_ c: SIMD4<Float>) -> (UInt8, UInt8, UInt8, UInt8) {
        (
            quantize(c.z * 255.0),
            quantize(c.y * 255.0),
            quantize(c.x * 255.0),
            quantize(c.w * 255.0)
        )
    }

    @inline(__always)
    public static func quantizeLinearColor(_ c: SIMD4<Float>) -> (UInt8, UInt8, UInt8, UInt8) {
        (
            linearToSrgbByte(c.z),
            linearToSrgbByte(c.y),
            linearToSrgbByte(c.x),
            quantize(c.w * 255.0)
        )
    }

    public struct PreSrc: Sendable {
        public let c255: SIMD4<Float>
        public let invA: Float
        public let opaque: (UInt8, UInt8, UInt8, UInt8)?

        @inline(__always)
        public init(_ c: SIMD4<Float>) {
            let bgra = CpuBootBlend.quantizeColor(c)
            self.c255 = SIMD4<Float>(Float(bgra.0), Float(bgra.1), Float(bgra.2), Float(bgra.3))
            self.invA = 1 - c255.w / 255
            self.opaque = bgra.3 == 255 ? bgra : nil
        }
    }

    @inline(__always)
    public static func overRGBA(_ pixels: UnsafeMutablePointer<UInt8>, at offset: Int, c: SIMD4<Float>) {
        overRow(pixels, offset: offset, count: 1, src: PreSrc(c))
    }

    @inline(__always)
    public static func overLCD(_ pixels: UnsafeMutablePointer<UInt8>, at offset: Int, c: SIMD4<Float>, k: SIMD3<Float>) {
        let src = PreSrc(c)
        let keepR = 1 - Float(quantize(k.x * 255)) / 255
        let keepG = 1 - Float(quantize(k.y * 255)) / 255
        let keepB = 1 - Float(quantize(k.z * 255)) / 255
        pixels[offset] = quantize(src.c255.x + Float(pixels[offset]) * keepB)
        pixels[offset + 1] = quantize(src.c255.y + Float(pixels[offset + 1]) * keepG)
        pixels[offset + 2] = quantize(src.c255.z + Float(pixels[offset + 2]) * keepR)
        pixels[offset + 3] = quantize(src.c255.w + Float(pixels[offset + 3]) * src.invA)
    }

    @inline(__always)
    public static func fillRow(_ pixels: UnsafeMutablePointer<UInt8>, offset: Int, count: Int, bgra: (UInt8, UInt8, UInt8, UInt8)) {
        var i = 0
        var p = offset
        if count >= 4 {
            let pixel = SIMD4<UInt8>(bgra.0, bgra.1, bgra.2, bgra.3)
            let pair = SIMD8(lowHalf: pixel, highHalf: pixel)
            let four = SIMD16(lowHalf: pair, highHalf: pair)
            while i + 4 <= count {
                UnsafeMutableRawPointer(pixels + p).storeBytes(of: four, as: SIMD16<UInt8>.self)
                i += 4
                p += 16
            }
        }
        while i < count {
            pixels[p + 0] = bgra.0
            pixels[p + 1] = bgra.1
            pixels[p + 2] = bgra.2
            pixels[p + 3] = bgra.3
            p += 4
            i += 1
        }
    }

    @inline(__always)
    public static func overRow(_ pixels: UnsafeMutablePointer<UInt8>, offset: Int, count: Int, src: PreSrc) {
        if let op = src.opaque {
            fillRow(pixels, offset: offset, count: count, bgra: op)
            return
        }
        if src.c255 == .zero { return }
        let inv = src.invA
        let s0 = src.c255.x
        let s1 = src.c255.y
        let s2 = src.c255.z
        let s3 = src.c255.w
        var i = 0
        if count >= 4 {
            i = count & ~3
            CpuBootBlendLanes.overSolid(pixels + offset, count: i, src: src)
        }
        var p = offset + i * 4
        while i < count {
            pixels[p + 0] = quantize(s0 + Float(pixels[p + 0]) * inv)
            pixels[p + 1] = quantize(s1 + Float(pixels[p + 1]) * inv)
            pixels[p + 2] = quantize(s2 + Float(pixels[p + 2]) * inv)
            pixels[p + 3] = quantize(s3 + Float(pixels[p + 3]) * inv)
            p += 4
            i += 1
        }
    }

    @inline(__always)
    public static func compositeRowBy(
        _ dst: UnsafeMutablePointer<UInt8>,
        offset: Int,
        src: UnsafePointer<SIMD4<Float>>,
        count: Int,
        opacity: Float
    ) {
        var i = 0
        if count >= 4 {
            i = count & ~3
            CpuBootBlendLanes.overLayer(dst + offset, src: src, count: i, opacity: opacity)
        }
        var p = offset + i * 4
        while i < count {
            let c = src[i] * opacity
            if c.w > 0 || c.x > 0 || c.y > 0 || c.z > 0 {
                overRGBA(dst, at: p, c: c)
            }
            p += 4
            i += 1
        }
    }

    /// Premultiplied linear-light source-over into an sRGB-encoded BGRA8 buffer (matching `.bgra8Unorm_srgb`).
    @inline(__always)
    public static func overRGBALinear(_ pixels: UnsafeMutablePointer<UInt8>, at offset: Int, c: SIMD4<Float>) {
        let sr = min(max(c.x, 0.0), 1.0)
        let sg = min(max(c.y, 0.0), 1.0)
        let sb = min(max(c.z, 0.0), 1.0)
        let sa = min(max(c.w, 0.0), 1.0)
        if sa >= 1.0 {
            pixels[offset] = linearToSrgbByte(sb)
            pixels[offset + 1] = linearToSrgbByte(sg)
            pixels[offset + 2] = linearToSrgbByte(sr)
            pixels[offset + 3] = 255
            return
        }
        if sr <= 0.0 && sg <= 0.0 && sb <= 0.0 && sa <= 0.0 { return }
        let inv = 1.0 - sa
        let lut = srgbToLinearTable
        let db = lut[Int(pixels[offset])]
        let dg = lut[Int(pixels[offset + 1])]
        let dr = lut[Int(pixels[offset + 2])]
        let da = Float(pixels[offset + 3]) / 255.0
        pixels[offset] = linearToSrgbByte(sb + db * inv)
        pixels[offset + 1] = linearToSrgbByte(sg + dg * inv)
        pixels[offset + 2] = linearToSrgbByte(sr + dr * inv)
        pixels[offset + 3] = quantize((sa + da * inv) * 255.0)
    }

    /// Per-channel dual-source linear-light blend into an sRGB-encoded BGRA8 buffer (matching `.bgra8Unorm_srgb`).
    @inline(__always)
    public static func overLCDLinear(_ pixels: UnsafeMutablePointer<UInt8>, at offset: Int, c: SIMD4<Float>, k: SIMD3<Float>) {
        let sr = min(max(c.x, 0.0), 1.0)
        let sg = min(max(c.y, 0.0), 1.0)
        let sb = min(max(c.z, 0.0), 1.0)
        let sa = min(max(c.w, 0.0), 1.0)
        let keepR = 1.0 - min(max(k.x, 0.0), 1.0)
        let keepG = 1.0 - min(max(k.y, 0.0), 1.0)
        let keepB = 1.0 - min(max(k.z, 0.0), 1.0)
        let invA = 1.0 - sa
        let lut = srgbToLinearTable
        let db = lut[Int(pixels[offset])]
        let dg = lut[Int(pixels[offset + 1])]
        let dr = lut[Int(pixels[offset + 2])]
        let da = Float(pixels[offset + 3]) / 255.0
        pixels[offset] = linearToSrgbByte(sb + db * keepB)
        pixels[offset + 1] = linearToSrgbByte(sg + dg * keepG)
        pixels[offset + 2] = linearToSrgbByte(sr + dr * keepR)
        pixels[offset + 3] = quantize((sa + da * invA) * 255.0)
    }

    @inline(__always)
    public static func overRowLinear(_ pixels: UnsafeMutablePointer<UInt8>, offset: Int, count: Int, c: SIMD4<Float>) {
        let sr = min(max(c.x, 0.0), 1.0)
        let sg = min(max(c.y, 0.0), 1.0)
        let sb = min(max(c.z, 0.0), 1.0)
        let sa = min(max(c.w, 0.0), 1.0)
        if sa >= 1.0 {
            fillRow(pixels, offset: offset, count: count, bgra: (linearToSrgbByte(sb), linearToSrgbByte(sg), linearToSrgbByte(sr), 255))
            return
        }
        if sr <= 0.0 && sg <= 0.0 && sb <= 0.0 && sa <= 0.0 { return }
        let inv = 1.0 - sa
        let lut = srgbToLinearTable
        var i = 0
        var p = offset
        while i < count {
            let db = lut[Int(pixels[p])]
            let dg = lut[Int(pixels[p + 1])]
            let dr = lut[Int(pixels[p + 2])]
            let da = Float(pixels[p + 3]) / 255.0
            pixels[p] = linearToSrgbByte(sb + db * inv)
            pixels[p + 1] = linearToSrgbByte(sg + dg * inv)
            pixels[p + 2] = linearToSrgbByte(sr + dr * inv)
            pixels[p + 3] = quantize((sa + da * inv) * 255.0)
            p += 4
            i += 1
        }
    }

    @inline(__always)
    public static func compositeRowByLinear(
        _ dst: UnsafeMutablePointer<UInt8>,
        offset: Int,
        src: UnsafePointer<SIMD4<Float>>,
        count: Int,
        opacity: Float
    ) {
        var i = 0
        var p = offset
        while i < count {
            let c = src[i] * opacity
            if c.w > 0 || c.x > 0 || c.y > 0 || c.z > 0 {
                overRGBALinear(dst, at: p, c: c)
            }
            p += 4
            i += 1
        }
    }
}

extension CpuBootBlend {
    /// Blends a premultiplied BGRA8 span from an upright CPU layer.
    @inline(__always)
    static func overBGRA8(_ dst: UnsafeMutablePointer<UInt8>, src: UnsafePointer<UInt8>,
                          count: Int, opacity: Float, opaque: Bool) {
        if opacity == 1, opaque {
            dst.update(from: src, count: count * 4)
            return
        }
        let factor = opacity / 255
        let firstTail = count & ~3
        if firstTail > 0 { CpuBootBlendLanes.overBytes(dst, src: src, count: firstTail, opacity: opacity) }
        for pixel in firstTail..<count {
            let i = pixel * 4
            if src[i] | src[i + 1] | src[i + 2] | src[i + 3] == 0 { continue }
            if opacity == 1 {
                if src[i + 3] == 255 {
                    (dst + i).update(from: src + i, count: 4)
                } else {
                    let keep = 1 - Float(src[i + 3]) / 255
                    for j in i..<(i + 4) { dst[j] = quantize(Float(src[j]) + Float(dst[j]) * keep) }
                }
            } else {
                let rgba = SIMD4(Float(src[i + 2]), Float(src[i + 1]), Float(src[i]), Float(src[i + 3]))
                overRGBA(dst, at: i, c: rgba * factor)
            }
        }
    }
}
