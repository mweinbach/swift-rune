import Foundation

// Four independent pixels. Swift SIMD lowers to the target's vector width and
// works on unaligned rows, including RGB masks with no trailing padding.
enum CpuBootBlendLanes {
    private typealias Quad = SIMD16<Float>
    private typealias Bytes = SIMD16<UInt8>
    private static let alpha = Bytes(3, 3, 3, 3, 7, 7, 7, 7, 11, 11, 11, 11, 15, 15, 15, 15)
    private static let swapRB = Bytes(2, 1, 0, 3, 6, 5, 4, 7, 10, 9, 8, 11, 14, 13, 12, 15)
    private static let magic: Float = 12_582_912

    @inline(__always)
    private static func join(_ a: SIMD4<Float>, _ b: SIMD4<Float>, _ c: SIMD4<Float>, _ d: SIMD4<Float>) -> Quad {
        Quad(lowHalf: SIMD8(lowHalf: a, highHalf: b), highHalf: SIMD8(lowHalf: c, highHalf: d))
    }

    @inline(__always)
    private static func bgra(_ c: SIMD4<Float>) -> Quad {
        let v = SIMD4(c.z, c.y, c.x, c.w)
        return join(v, v, v, v)
    }

    @inline(__always)
    private static func rounded(_ x: Quad) -> Quad {
        let positive = Quad.zero.replacing(with: x, where: x .> 0)
        return positive.replacing(with: 255, where: positive .> 255) + magic
    }

    @inline(__always)
    private static func steps(_ x: Quad) -> Quad { rounded(x * 255) - magic }

    @inline(__always)
    private static func load(_ p: UnsafePointer<UInt8>) -> Quad {
        Quad(UnsafeRawPointer(p).loadUnaligned(as: Bytes.self))
    }

    @inline(__always)
    private static func store(_ p: UnsafeMutablePointer<UInt8>, _ v: Quad) {
        // In [0,255], the mantissa of the biased Float ends with exactly the
        // rounded byte. Narrowing via the bit pattern avoids scalar conversions.
        let words = unsafeBitCast(rounded(v), to: SIMD16<UInt32>.self)
        UnsafeMutableRawPointer(p).storeBytes(of: Bytes(truncatingIfNeeded: words), as: Bytes.self)
    }

    @inline(__always)
    private static func over(_ p: UnsafeMutablePointer<UInt8>, _ src255: Quad) {
        store(p, src255 + load(p) * (1 - src255[alpha] / 255))
    }

    @inline(__always)
    static func overSolid(_ pixels: UnsafeMutablePointer<UInt8>, count: Int, src: CpuBootBlend.PreSrc) {
        let c = src.c255
        let src255 = join(c, c, c, c)
        var i = 0
        while i + 4 <= count {
            let p = pixels + i * 4
            store(p, src255 + load(p) * src.invA)
            i += 4
        }
    }

    @inline(__always)
    static func overLayer(_ dst: UnsafeMutablePointer<UInt8>, src: UnsafePointer<SIMD4<Float>>,
                          count: Int, opacity: Float) {
        var i = 0
        while i + 4 <= count {
            let rgba = UnsafeRawPointer(src + i).loadUnaligned(as: Quad.self)
            over(dst + i * 4, steps(rgba[swapRB] * opacity))
            i += 4
        }
    }

    @inline(__always)
    static func overBytes(_ dst: UnsafeMutablePointer<UInt8>, src: UnsafePointer<UInt8>,
                          count: Int, opacity: Float) {
        var i = 0
        let factor = opacity / 255
        while i + 4 <= count {
            let source = load(src + i * 4)
            over(dst + i * 4, opacity == 1 ? source : steps(source * factor))
            i += 4
        }
    }

    @inline(__always)
    private static func coverage(_ m: UnsafePointer<UInt8>, _ lut: [Float],
                                 _ drawn: inout UInt64) -> SIMD4<Float> {
        var v = SIMD4<Float>.zero
        for lane in 0..<4 where m[lane] != 0 {
            drawn &+= 1
            v[lane] = lut[Int(m[lane])]
        }
        return v
    }

    /// Inputs are a wholly visible, one-to-one, contiguous gray mask run.
    static func overMask(_ dst: UnsafeMutablePointer<UInt8>, mask: UnsafePointer<UInt8>,
                         count: Int, fill: SIMD4<Float>, lut: [Float]) -> UInt64 {
        var drawn: UInt64 = 0
        let color = bgra(fill)
        var i = 0
        while i + 4 <= count {
            let v = coverage(mask + i, lut, &drawn)
            if v != .zero {
                let k = join(SIMD4(repeating: v.x), SIMD4(repeating: v.y),
                             SIMD4(repeating: v.z), SIMD4(repeating: v.w))
                over(dst + i * 4, steps(color * k))
            }
            i += 4
        }
        for lane in i..<count where mask[lane] != 0 {
            drawn &+= 1
            CpuBootBlend.overRGBA(dst, at: lane * 4, c: fill * lut[Int(mask[lane])])
        }
        return drawn
    }

    /// Intermediate tiles round both the fragment and the blended result.
    /// A zero-coverage sample must leave even a noncanonical destination alone.
    static func overMaskLayer(_ dst: UnsafeMutablePointer<SIMD4<Float>>, mask: UnsafePointer<UInt8>,
                              count: Int, fill: SIMD4<Float>, lut: [Float],
                              additive: Bool, half: HalfRounding) -> UInt64 {
        var drawn: UInt64 = 0
        for lane in 0..<count where mask[lane] != 0 {
            drawn &+= 1
            let c = CpuBootRaster.f16x4(fill * lut[Int(mask[lane])], half)
            let keep: Float = additive ? 1 : 1 - c.w
            dst[lane] = CpuBootRaster.f16x4(c + dst[lane] * keep, half)
        }
        return drawn
    }

    static func overLCD(_ dst: UnsafeMutablePointer<UInt8>, mask: UnsafePointer<UInt8>, count: Int,
                        fill: SIMD4<Float>, lut: [Float], bgr: Bool) -> UInt64 {
        var drawn: UInt64 = 0
        let color = bgra(fill)

        @inline(__always)
        func sample(_ at: Int, _ drawn: inout UInt64) -> SIMD4<Float> {
            let first = Int(mask[at]), green = Int(mask[at + 1]), last = Int(mask[at + 2])
            let sum = first + green + last
            guard sum > 0 else { return .zero }
            drawn &+= 1
            // Swift's Metal and CPU paths blend the powered channels
            // directly. A dim isolated stripe can survive quantization even
            // when pow(mean(coverage), e) would have discarded the pixel.
            let x = lut[first], y = lut[green], z = lut[last]
            let a = (x + y + z) * (1.0 / 3.0)
            return SIMD4(bgr ? x : z, y, bgr ? z : x, a)
        }

        var i = 0
        while i + 4 <= count {
            let j = i * 3
            let a = sample(j, &drawn), b = sample(j + 3, &drawn)
            let c = sample(j + 6, &drawn), d = sample(j + 9, &drawn)
            let k = join(a, b, c, d)
            if k != .zero {
                let p = dst + i * 4
                store(p, steps(color * k) + load(p) * (1 - steps(k * fill.w) / 255))
            }
            i += 4
        }
        for lane in i..<count {
            let v = sample(3 * lane, &drawn)
            if v == .zero { continue }
            let k = SIMD3(v.z, v.y, v.x)
            CpuBootBlend.overLCD(dst, at: lane * 4, c: fill * SIMD4(k, v.w), k: k * fill.w)
        }
        return drawn
    }
}
