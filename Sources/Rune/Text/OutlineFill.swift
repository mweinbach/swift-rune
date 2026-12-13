import Foundation
#if os(Android)
import Android
#endif

// MARK: - Coverage Lanes Abstraction (rune::text::outline::lanes & cover)

/// Scalar / SIMD IEEE single-precision lane arithmetic matching `rune::text::outline::lanes::Lanes`.
public protocol OutlineCoverageLanes {
    associatedtype LaneMask
    static var laneCount: Int { get }
    static func splat(_ v: Float) -> Self
    static func load(_ v: SIMD4<Float>) -> Self
    static func store(_ x: Self) -> SIMD4<Float>
    static func loadWide(_ x: SIMD8<Float>) -> Self
    static func storeWide(_ x: Self) -> SIMD8<Float>
    static func add(_ a: Self, _ b: Self) -> Self
    static func sub(_ a: Self, _ b: Self) -> Self
    static func mul(_ a: Self, _ b: Self) -> Self
    static func div(_ a: Self, _ b: Self) -> Self
    static func neg(_ a: Self) -> Self
    static func sqrt(_ a: Self) -> Self
    static func lt(_ a: Self, _ b: Self) -> LaneMask
    static func le(_ a: Self, _ b: Self) -> LaneMask
    static func ge(_ a: Self, _ b: Self) -> LaneMask
    static func gt(_ a: Self, _ b: Self) -> LaneMask
    static func ne(_ a: Self, _ b: Self) -> LaneMask
    static func select(_ m: LaneMask, _ a: Self, _ b: Self) -> Self
    static func same(_ a: LaneMask, _ b: LaneMask) -> LaneMask
    static func and(_ a: LaneMask, _ b: LaneMask) -> LaneMask
    static func andNot(_ a: LaneMask, _ b: LaneMask) -> LaneMask
    static func bits(_ m: LaneMask) -> UInt32
    static func clamp(_ x: Self, _ lo: Self, _ hi: Self) -> Self
    static func maxLanes(_ a: Self, _ b: Self) -> Self
}

public extension OutlineCoverageLanes {
    static func loadWide(_ x: SIMD8<Float>) -> Self { load(x.lowHalf) }
    static func storeWide(_ x: Self) -> SIMD8<Float> { SIMD8(lowHalf: store(x), highHalf: .zero) }
}

extension Float: OutlineCoverageLanes {
    public typealias LaneMask = Bool
    public static var laneCount: Int { 1 }
    public static func splat(_ v: Float) -> Float { v }
    public static func load(_ v: SIMD4<Float>) -> Float { v[0] }
    public static func store(_ x: Float) -> SIMD4<Float> { SIMD4<Float>(x, 0, 0, 0) }
    public static func add(_ a: Float, _ b: Float) -> Float { a + b }
    public static func sub(_ a: Float, _ b: Float) -> Float { a - b }
    public static func mul(_ a: Float, _ b: Float) -> Float { a * b }
    public static func div(_ a: Float, _ b: Float) -> Float { a / b }
    public static func neg(_ a: Float) -> Float { -a }
    public static func sqrt(_ a: Float) -> Float { a.squareRoot() }
    public static func lt(_ a: Float, _ b: Float) -> Bool { a < b }
    public static func le(_ a: Float, _ b: Float) -> Bool { a <= b }
    public static func ge(_ a: Float, _ b: Float) -> Bool { a >= b }
    public static func gt(_ a: Float, _ b: Float) -> Bool { a > b }
    public static func ne(_ a: Float, _ b: Float) -> Bool { a != b }
    public static func select(_ m: Bool, _ a: Float, _ b: Float) -> Float { m ? a : b }
    public static func same(_ a: Bool, _ b: Bool) -> Bool { a == b }
    public static func and(_ a: Bool, _ b: Bool) -> Bool { a && b }
    public static func andNot(_ a: Bool, _ b: Bool) -> Bool { a && !b }
    public static func bits(_ m: Bool) -> UInt32 { m ? 1 : 0 }
    public static func clamp(_ x: Float, _ lo: Float, _ hi: Float) -> Float {
        let clampedLo = x < lo ? lo : x
        return clampedLo > hi ? hi : clampedLo
    }
    public static func maxLanes(_ a: Float, _ b: Float) -> Float { a > b ? a : b }
}

/// Four-lane `SIMD4<Float>` implementation (`F4` / `Portable`).
public struct OutlineF4: OutlineCoverageLanes, Sendable, Equatable {
    public var v: SIMD4<Float>
    public typealias LaneMask = SIMDMask<SIMD4<Int32>>
    public static var laneCount: Int { 4 }

    public init(_ v: SIMD4<Float>) { self.v = v }
    public static func splat(_ x: Float) -> OutlineF4 { OutlineF4(SIMD4<Float>(repeating: x)) }
    public static func load(_ x: SIMD4<Float>) -> OutlineF4 { OutlineF4(x) }
    public static func store(_ x: OutlineF4) -> SIMD4<Float> { x.v }
    public static func add(_ a: OutlineF4, _ b: OutlineF4) -> OutlineF4 { OutlineF4(a.v + b.v) }
    public static func sub(_ a: OutlineF4, _ b: OutlineF4) -> OutlineF4 { OutlineF4(a.v - b.v) }
    public static func mul(_ a: OutlineF4, _ b: OutlineF4) -> OutlineF4 { OutlineF4(a.v * b.v) }
    public static func div(_ a: OutlineF4, _ b: OutlineF4) -> OutlineF4 { OutlineF4(a.v / b.v) }
    public static func neg(_ a: OutlineF4) -> OutlineF4 { OutlineF4(-a.v) }
    public static func sqrt(_ a: OutlineF4) -> OutlineF4 {
        OutlineF4(SIMD4<Float>(
            a.v[0].squareRoot(),
            a.v[1].squareRoot(),
            a.v[2].squareRoot(),
            a.v[3].squareRoot()
        ))
    }
    public static func lt(_ a: OutlineF4, _ b: OutlineF4) -> LaneMask { a.v .< b.v }
    public static func le(_ a: OutlineF4, _ b: OutlineF4) -> LaneMask { a.v .<= b.v }
    public static func ge(_ a: OutlineF4, _ b: OutlineF4) -> LaneMask { a.v .>= b.v }
    public static func gt(_ a: OutlineF4, _ b: OutlineF4) -> LaneMask { a.v .> b.v }
    public static func ne(_ a: OutlineF4, _ b: OutlineF4) -> LaneMask { a.v .!= b.v }
    public static func select(_ m: LaneMask, _ a: OutlineF4, _ b: OutlineF4) -> OutlineF4 {
        OutlineF4(b.v.replacing(with: a.v, where: m))
    }
    public static func same(_ a: LaneMask, _ b: LaneMask) -> LaneMask { a .== b }
    public static func and(_ a: LaneMask, _ b: LaneMask) -> LaneMask { a .& b }
    public static func andNot(_ a: LaneMask, _ b: LaneMask) -> LaneMask { a .& .!b }
    public static func bits(_ m: LaneMask) -> UInt32 {
        var mask: UInt32 = 0
        for i in 0..<4 where m[i] { mask |= (1 << i) }
        return mask
    }
    public static func clamp(_ x: OutlineF4, _ lo: OutlineF4, _ hi: OutlineF4) -> OutlineF4 {
        let a = select(lt(x, lo), lo, x)
        return select(gt(a, hi), hi, a)
    }
    public static func maxLanes(_ a: OutlineF4, _ b: OutlineF4) -> OutlineF4 {
        select(gt(a, b), a, b)
    }
}

/// Eight-lane `SIMD8<Float>` implementation for mask fills.
public struct OutlineF8: OutlineCoverageLanes, Sendable, Equatable {
    public var v: SIMD8<Float>
    public typealias LaneMask = SIMDMask<SIMD8<Int32>>
    public static var laneCount: Int { 8 }

    public init(_ v: SIMD8<Float>) { self.v = v }
    public static func splat(_ x: Float) -> OutlineF8 { OutlineF8(SIMD8<Float>(repeating: x)) }
    public static func load(_ x: SIMD4<Float>) -> OutlineF8 { OutlineF8(SIMD8(lowHalf: x, highHalf: x)) }
    public static func store(_ x: OutlineF8) -> SIMD4<Float> { x.v.lowHalf }
    public static func loadWide(_ x: SIMD8<Float>) -> OutlineF8 { OutlineF8(x) }
    public static func storeWide(_ x: OutlineF8) -> SIMD8<Float> { x.v }
    public static func add(_ a: OutlineF8, _ b: OutlineF8) -> OutlineF8 { OutlineF8(a.v + b.v) }
    public static func sub(_ a: OutlineF8, _ b: OutlineF8) -> OutlineF8 { OutlineF8(a.v - b.v) }
    public static func mul(_ a: OutlineF8, _ b: OutlineF8) -> OutlineF8 { OutlineF8(a.v * b.v) }
    public static func div(_ a: OutlineF8, _ b: OutlineF8) -> OutlineF8 { OutlineF8(a.v / b.v) }
    public static func neg(_ a: OutlineF8) -> OutlineF8 { OutlineF8(-a.v) }
    public static func sqrt(_ a: OutlineF8) -> OutlineF8 {
        OutlineF8(SIMD8<Float>(
            a.v[0].squareRoot(),
            a.v[1].squareRoot(),
            a.v[2].squareRoot(),
            a.v[3].squareRoot(),
            a.v[4].squareRoot(),
            a.v[5].squareRoot(),
            a.v[6].squareRoot(),
            a.v[7].squareRoot()
        ))
    }
    public static func lt(_ a: OutlineF8, _ b: OutlineF8) -> LaneMask { a.v .< b.v }
    public static func le(_ a: OutlineF8, _ b: OutlineF8) -> LaneMask { a.v .<= b.v }
    public static func ge(_ a: OutlineF8, _ b: OutlineF8) -> LaneMask { a.v .>= b.v }
    public static func gt(_ a: OutlineF8, _ b: OutlineF8) -> LaneMask { a.v .> b.v }
    public static func ne(_ a: OutlineF8, _ b: OutlineF8) -> LaneMask { a.v .!= b.v }
    public static func select(_ m: LaneMask, _ a: OutlineF8, _ b: OutlineF8) -> OutlineF8 {
        OutlineF8(b.v.replacing(with: a.v, where: m))
    }
    public static func same(_ a: LaneMask, _ b: LaneMask) -> LaneMask { a .== b }
    public static func and(_ a: LaneMask, _ b: LaneMask) -> LaneMask { a .& b }
    public static func andNot(_ a: LaneMask, _ b: LaneMask) -> LaneMask { a .& .!b }
    public static func bits(_ m: LaneMask) -> UInt32 {
        var mask: UInt32 = 0
        for i in 0..<8 where m[i] { mask |= (1 << i) }
        return mask
    }
    public static func clamp(_ x: OutlineF8, _ lo: OutlineF8, _ hi: OutlineF8) -> OutlineF8 {
        let a = select(lt(x, lo), lo, x)
        return select(gt(a, hi), hi, a)
    }
    public static func maxLanes(_ a: OutlineF8, _ b: OutlineF8) -> OutlineF8 {
        select(gt(a, b), a, b)
    }
}

// MARK: - Closed-Form Box-Filtered Coverage (rune::text::outline::cover)

public enum OutlineCover {
    internal static func moved(_ code: UInt32, radius r: Float) -> SIMD2<Float> {
        SIMD2<Float>(Float(Int32(code & 3) - 1) * r, Float((code >> 2) & 3) * r)
    }

    internal static func hintY(_ y: Float, _ a: SIMD4<Float>, _ b: SIMD4<Float>, _ c: SIMD4<Float>) -> Float {
        if y < a[1] { return y }
        if y <= a[2] { return (y - a[1]) * c[0] + a[1] }
        if y <= b[0] { return (y - a[2]) * c[1] + a[3] }
        if y <= b[2] { return y + (b[1] - b[0]) }
        return (y - b[2]) * c[2] + b[3]
    }

    @inline(__always)
    internal static func yLanes<L: OutlineCoverageLanes>(
        q1: L, q2: L, q3: L, lo: L, hi: L
    ) -> (L, L) {
        let two = L.splat(2.0)
        let a2 = L.add(L.sub(q1, L.mul(two, q2)), q3)
        let a1 = L.mul(two, L.sub(q2, q1))
        let rising = L.ge(q3, q1)
        let v0 = L.select(rising, lo, hi)
        let v1 = L.select(rising, hi, lo)
        return (lane(a2: a2, a1: a1, q1: q1, q3: q3, v: v0, rising: rising),
                lane(a2: a2, a1: a1, q1: q1, q3: q3, v: v1, rising: rising))
    }

    @inline(__always)
    private static func lane<L: OutlineCoverageLanes>(
        a2: L, a1: L, q1: L, q3: L, v: L, rising: L.LaneMask
    ) -> L {
        let zero = L.splat(0.0)
        let one = L.splat(1.0)
        let sg = L.select(rising, one, L.neg(one))
        let c = L.sub(q1, v)
        let sat0 = L.ge(L.mul(c, sg), zero)
        let sat1 = L.le(L.mul(L.sub(q3, v), sg), zero)
        let disc = L.maxLanes(zero, L.sub(L.mul(a1, a1), L.mul(L.splat(4.0), L.mul(a2, c))))
        let sq = L.sqrt(disc)
        let qq = L.mul(L.splat(-0.5), L.add(a1, L.select(L.ge(a1, zero), sq, L.neg(sq))))
        let useR1 = L.same(L.lt(a1, zero), rising)
        let num = L.select(useR1, qq, c)
        let den = L.select(useR1, a2, qq)
        let valid = L.ne(den, zero)
        let tRaw = L.select(valid, L.clamp(L.div(num, L.select(valid, den, one)), zero, one), zero)
        return L.select(sat0, zero, L.select(sat1, one, tRaw))
    }

    @inline(__always)
    internal static func integrateX<L: OutlineCoverageLanes>(
        q1: (L, L), q2: (L, L), q3: (L, L), t: (L, L), hx: L
    ) -> L {
        let zero = L.splat(0.0)
        let two = L.splat(2.0)
        let a2x = L.add(L.sub(q1.0, L.mul(two, q2.0)), q3.0)
        let a2y = L.add(L.sub(q1.1, L.mul(two, q2.1)), q3.1)
        let a1x = L.mul(two, L.sub(q2.0, q1.0))
        let a1y = L.mul(two, L.sub(q2.1, q1.1))
        let xRising = L.ge(q3.0, q1.0)
        let tx0 = lane(a2: a2x, a1: a1x, q1: q1.0, q3: q3.0, v: L.neg(hx), rising: xRising)
        let tx1 = lane(a2: a2x, a1: a1x, q1: q1.0, q3: q3.0, v: hx, rising: xRising)
        let tc0 = L.clamp(tx0, t.0, t.1)
        let tc1 = L.clamp(tx1, t.0, t.1)
        let t1 = L.select(xRising, tc0, tc1)
        let t2 = L.maxLanes(L.select(xRising, tc1, tc0), t1)

        let half = L.splat(0.5)
        let tmIn = L.mul(half, L.add(t1, t2))
        let dIn = L.mul(half, L.sub(t2, t1))
        let xMid = L.add(L.add(L.mul(L.add(L.mul(a2x, tmIn), a1x), tmIn), q1.0), hx)
        let dmidX = L.add(L.mul(L.mul(two, a2x), tmIn), a1x)
        let dmidY = L.add(L.mul(L.mul(two, a2y), tmIn), a1y)
        let vCubic = L.mul(
            L.div(L.mul(L.mul(L.mul(two, dIn), dIn), dIn), L.splat(3.0)),
            L.add(L.mul(a2x, dmidY), L.mul(L.mul(two, a2y), dmidX))
        )
        let v = L.add(L.mul(L.mul(L.mul(two, dIn), xMid), dmidY), vCubic)
        let inside = L.select(L.le(t2, t1), zero, v)

        let rab0 = L.select(xRising, t2, t.0)
        let rab1 = L.select(xRising, t.1, t1)
        let dOut = L.maxLanes(zero, L.sub(rab1, rab0))
        let tmOut = L.mul(half, L.add(rab0, rab1))
        let dOutY = L.add(L.mul(L.mul(two, a2y), tmOut), a1y)
        let acc = L.add(inside, L.mul(L.mul(dOut, dOutY), L.mul(two, hx)))
        return L.select(L.le(t.1, t.0), zero, acc)
    }

    /// Symmetric 5-tap LCD FIR filter weights `(w2, w1, w0)` for `coverage` modes `5, 6, 8, 9`,
    /// where `w2` weights taps `±2`, `w1` weights taps `±1`, and `w0` weights the center tap `0`.
    /// - Modes `5, 8`: FreeType default 5-tap FIR `(8, 77, 86, 77, 8) / 256`.
    /// - Modes `6, 9`: Light / Gibson 5-tap FIR `(1, 2, 3, 2, 1) / 9`.
    public static func firWeights(forCoverage coverage: UInt32) -> (w2: Float, w1: Float, w0: Float)? {
        switch coverage {
        case 5, 8:
            return (8.0 / 256.0, 77.0 / 256.0, 86.0 / 256.0)
        case 6, 9:
            return (1.0 / 9.0, 2.0 / 9.0, 3.0 / 9.0)
        default:
            return nil
        }
    }

    /// Returns whether `coverage` selects one of the 2D geometry-aware subpixel modes (`10, 11, 12`).
    @inline(__always)
    public static func is2DSubpixelCoverage(_ coverage: UInt32) -> Bool {
        coverage >= 10 && coverage <= 12
    }

    /// 2-tier wedding-cake filter parameters `(w0, scale0, w1, scale1)` for 2D subpixel defringing
    /// modes `11` (`fir5`, smooth) and `12` (`light5`, crisp), or `nil` for single-tier mode `10`.
    @inline(__always)
    public static func subpixel2DTiers(forCoverage coverage: UInt32) -> (w0: Float, scale0: Float, w1: Float, scale1: Float)? {
        switch coverage {
        case 11:
            return (w0: 0.55, scale0: 0.65, w1: 0.45, scale1: 1.35)
        case 12:
            return (w0: 0.65, scale0: 0.70, w1: 0.35, scale1: 1.30)
        default:
            return nil
        }
    }

    /// Closed-form box-filtered coverage in `[0, 1]` at `local` (rest px from pen, y up).
    public static func coverage(
        store: OutlineStore,
        record: UInt32,
        hint: UInt32 = 0,
        local: SIMD2<Float>,
        scale: Float,
        radius r: Float = 0,
        halfWidth hw: Float = 0.5
    ) -> Float {
        coverage(store: store, record: record, hint: hint, local: local, scale: scale, radius: r, halfWidthX: hw, halfHeightY: hw, slug: false)
    }

    /// Closed-form anisotropic box-filtered coverage in `[0, 1]` over
    /// `[local.x - hx, local.x + hx] × [local.y - hy, local.y + hy]` (rest px from pen, y up).
    public static func coverage(
        store: OutlineStore,
        record: UInt32,
        hint: UInt32 = 0,
        local: SIMD2<Float>,
        scale: Float,
        radius r: Float = 0,
        halfWidthX hx: Float,
        halfHeightY hy: Float
    ) -> Float {
        coverage(store: store, record: record, hint: hint, local: local, scale: scale, radius: r, halfWidthX: hx, halfHeightY: hy, slug: false)
    }

    /// Evaluates one subpixel's coverage at `local` for a packed LCD or grayscale `coverage` mode
    /// (`0, 1, 3, 5, 6, 7, 8, 9`), matching Metal/OpenGL `outline_glyph` and CPU `OutlineMaskFiller`.
    public static func subpixelCoverage(
        store: OutlineStore,
        record: UInt32,
        hint: UInt32 = 0,
        local: SIMD2<Float>,
        scale: Float,
        radius r: Float = 0,
        halfWidth hw: Float = 0.5,
        coverage mode: UInt32
    ) -> Float {
        if mode == 1 {
            return coverage(store: store, record: record, hint: hint, local: local, scale: scale, radius: r, halfWidth: hw, slug: true)
        }
        guard let weights = firWeights(forCoverage: mode) else {
            return coverage(store: store, record: record, hint: hint, local: local, scale: scale, radius: r, halfWidthX: hw, halfHeightY: hw, slug: false)
        }
        let vertical = (mode == 8 || mode == 9)
        let subH = hw / 3.0
        let step = (2.0 * hw) / 3.0
        let hx = vertical ? hw : subH
        let hy = vertical ? subH : hw
        let axis = vertical ? SIMD2<Float>(0, step) : SIMD2<Float>(step, 0)
        let cM2 = coverage(store: store, record: record, hint: hint, local: local - axis * 2, scale: scale, radius: r, halfWidthX: hx, halfHeightY: hy, slug: false)
        let cM1 = coverage(store: store, record: record, hint: hint, local: local - axis, scale: scale, radius: r, halfWidthX: hx, halfHeightY: hy, slug: false)
        let c0  = coverage(store: store, record: record, hint: hint, local: local, scale: scale, radius: r, halfWidthX: hx, halfHeightY: hy, slug: false)
        let cP1 = coverage(store: store, record: record, hint: hint, local: local + axis, scale: scale, radius: r, halfWidthX: hx, halfHeightY: hy, slug: false)
        let cP2 = coverage(store: store, record: record, hint: hint, local: local + axis * 2, scale: scale, radius: r, halfWidthX: hx, halfHeightY: hy, slug: false)
        let sum = weights.w2 * (cM2 + cP2) + weights.w1 * (cM1 + cP1) + weights.w0 * c0
        return min(1.0, max(0.0, sum))
    }

    /// Evaluates one channel (`0 = R, 1 = G, 2 = B`) of 2D geometry-aware subpixel coverage at
    /// logical pixel center `local` (rest px from pen, y up) for modes `10` (box), `11` (2-tier
    /// smooth `fir5`), and `12` (2-tier crisp `light5`).
    ///
    /// Matches Metal/OpenGL/CPU Boot `outline_glyph` and CPU `OutlineMaskFiller` bit-for-bit:
    /// - `pxStep = 2.0 * hw` (`= 1.0 / z`)
    /// - `sampleLocal = (local.x + ox * pxStep, local.y - oy * pxStep)`
    /// - `rx = max(ch.z, 0.05) * pxStep`, `ry = max(ch.w, 0.05) * pxStep`
    ///
    /// Pass `checkerboardParityFlip: true` only for direct screen-space PenTile evaluation on odd
    /// `(px + py) & 1` pixels; cached R8 atlas fills (`10, 11, 12`) keep `false`.
    public static func subpixel2DCoverage(
        store: OutlineStore,
        record: UInt32,
        hint: UInt32 = 0,
        local: SIMD2<Float>,
        scale: Float,
        radius r: Float = 0,
        halfWidth hw: Float = 0.5,
        coverage mode: UInt32,
        subpixel2D: OutlineSubpixel2D,
        channel: Int,
        checkerboardParityFlip: Bool = false,
        parityFlipVertical: Bool = false
    ) -> Float {
        let ch = subpixel2D.channel(channel)
        let s = subpixel2D.clampedStrength
        let pxStep = 2.0 * hw
        var ox = ch.x * s
        var oy = ch.y * s
        if checkerboardParityFlip {
            if parityFlipVertical {
                oy = -oy
            } else {
                ox = -ox
            }
        }
        let sampleLocal = SIMD2<Float>(local.x + ox * pxStep, local.y - oy * pxStep)
        let rx = max(ch.z, 0.05) * pxStep
        let ry = max(ch.w, 0.05) * pxStep
        guard let tiers = subpixel2DTiers(forCoverage: mode) else {
            return coverage(
                store: store, record: record, hint: hint, local: sampleLocal,
                scale: scale, radius: r, halfWidthX: rx, halfHeightY: ry, slug: false
            )
        }
        let c0 = coverage(
            store: store, record: record, hint: hint, local: sampleLocal,
            scale: scale, radius: r, halfWidthX: rx * tiers.scale0, halfHeightY: ry * tiers.scale0, slug: false
        )
        let c1 = coverage(
            store: store, record: record, hint: hint, local: sampleLocal,
            scale: scale, radius: r, halfWidthX: rx * tiers.scale1, halfHeightY: ry * tiers.scale1, slug: false
        )
        return min(1.0, max(0.0, tiers.w0 * c0 + tiers.w1 * c1))
    }

    /// Evaluates all three `(R, G, B)` channels of 2D geometry-aware subpixel coverage at
    /// logical pixel center `local` (rest px from pen, y up).
    public static func subpixel2DCoverageRGB(
        store: OutlineStore,
        record: UInt32,
        hint: UInt32 = 0,
        local: SIMD2<Float>,
        scale: Float,
        radius r: Float = 0,
        halfWidth hw: Float = 0.5,
        coverage mode: UInt32,
        subpixel2D: OutlineSubpixel2D,
        checkerboardParityFlip: Bool = false,
        parityFlipVertical: Bool = false
    ) -> SIMD3<Float> {
        SIMD3<Float>(
            subpixel2DCoverage(
                store: store, record: record, hint: hint, local: local, scale: scale, radius: r,
                halfWidth: hw, coverage: mode, subpixel2D: subpixel2D, channel: 0,
                checkerboardParityFlip: checkerboardParityFlip,
                parityFlipVertical: parityFlipVertical
            ),
            subpixel2DCoverage(
                store: store, record: record, hint: hint, local: local, scale: scale, radius: r,
                halfWidth: hw, coverage: mode, subpixel2D: subpixel2D, channel: 1,
                checkerboardParityFlip: checkerboardParityFlip,
                parityFlipVertical: parityFlipVertical
            ),
            subpixel2DCoverage(
                store: store, record: record, hint: hint, local: local, scale: scale, radius: r,
                halfWidth: hw, coverage: mode, subpixel2D: subpixel2D, channel: 2,
                checkerboardParityFlip: checkerboardParityFlip,
                parityFlipVertical: parityFlipVertical
            )
        )
    }

    static func coverage(store: OutlineStore, record: UInt32, hint: UInt32, local: SIMD2<Float>,
                         scale: Float, radius r: Float, halfWidth hw: Float, slug: Bool) -> Float {
        coverage(store: store, record: record, hint: hint, local: local, scale: scale, radius: r, halfWidthX: hw, halfHeightY: hw, slug: slug)
    }

    static func coverage(store: OutlineStore, record: UInt32, hint: UInt32, local: SIMD2<Float>,
                         scale: Float, radius r: Float, halfWidthX hx: Float, halfHeightY hy: Float, slug: Bool) -> Float {
        if !store.hasFullCPUTexels && !store.hasCPURecord(record, hint: hint) {
            let fill = OutlineFillParams(record: record, hint: hint, scale: scale, radius: r, pen: .zero)
            guard let (localStore, rebuilt) = store.rebuiltFill(fill) else { return 0 }
            return coverage(store: localStore, record: rebuilt.record, hint: rebuilt.hint, local: local,
                            scale: scale, radius: r, halfWidthX: hx, halfHeightY: hy, slug: slug)
        }
        @inline(__always) func f(_ bits: UInt32) -> Float { Float(bitPattern: bits) }
        let head = store.texel(record)
        let count = head[1]
        guard count > 0 else { return 0 }
        let y0 = f(head[2])
        let invH = f(head[3])

        let hintData: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>)? = hint != 0
            ? (
                SIMD4<Float>(f(store.texel(hint)[0]), f(store.texel(hint)[1]), f(store.texel(hint)[2]), f(store.texel(hint)[3])),
                SIMD4<Float>(f(store.texel(hint + 1)[0]), f(store.texel(hint + 1)[1]), f(store.texel(hint + 1)[2]), f(store.texel(hint + 1)[3])),
                SIMD4<Float>(f(store.texel(hint + 2)[0]), f(store.texel(hint + 2)[1]), f(store.texel(hint + 2)[2]), f(store.texel(hint + 2)[3]))
            )
            : nil
        func hintMapY(_ y: Float) -> Float {
            guard let (a, b, c) = hintData else { return y }
            return hintY(y, a, b, c)
        }
        let reach: Float = hintData != nil ? GlyphOutline.hintReach : 0

        let (b0, b1): (UInt32, UInt32)
        if count > 1 {
            let last = Float(count - 1)
            func band(_ u: Float) -> UInt32 {
                UInt32(min(max(floor((u / scale - y0) * invH), 0), last))
            }
            b0 = band(local.y - hy - 2 * r - reach)
            b1 = band(local.y + hy + reach)
        } else {
            b0 = 0
            b1 = 0
        }

        var acc: Float = 0
        var rays = SIMD3<Float>.zero
        for band in b0...max(b0, b1) {
            let e0: Float = count > 1 ? (y0 + Float(band) / invH) * scale : -3.0e38
            let e1: Float = count > 1 ? (y0 + Float(band + 1) / invH) * scale : 3.0e38
            let entry = store.texel(head[0] &+ band)
            let sorted = entry[1] > UInt32(OutlineBuilder.sortMin)
            for k in 0..<entry[1] {
                let t0 = store.texel(entry[0] &+ 2 * k)
                let t1 = store.texel(entry[0] &+ 2 * k + 1)
                if f(t1[3]) * scale + r - local.x <= -hx {
                    if sorted { break }
                    continue
                }
                let code = t1[2]
                let oa = moved(code & 15, radius: r)
                let ob = moved((code >> 4) & 15, radius: r)
                let p0 = SIMD2<Float>(f(t0[0]) * scale + oa.x, hintMapY(f(t0[1]) * scale + oa.y))
                var p1 = SIMD2<Float>(f(t0[2]) * scale + oa.x, hintMapY(f(t0[3]) * scale + oa.y))
                let p2 = SIMD2<Float>(f(t1[0]) * scale + ob.x, hintMapY(f(t1[1]) * scale + ob.y))
                var wlo = -hy
                var whi = hy
                let be0 = hintMapY(e0 + oa.y)
                let be1 = hintMapY(e1 + oa.y)
                if (code & OutlineBuilder.connectorBit) != 0 {
                    p1 = (p0 + p2) * 0.5
                } else {
                    wlo = max(wlo, be0 - local.y)
                    whi = min(whi, be1 - local.y)
                }
                let q1 = p0 - local
                let q2 = p1 - local
                let q3 = p2 - local
                if slug {
                    let connector = code & OutlineBuilder.connectorBit != 0
                    slugCrossings(q1, q2, q3, low: connector ? -.greatestFiniteMagnitude : be0 - local.y,
                                  high: connector ? .greatestFiniteMagnitude : be1 - local.y, halfWidth: hx, into: &rays)
                    continue
                }
                let lo = max(wlo, min(q1.y, q3.y))
                let hi = min(whi, max(q1.y, q3.y))
                if hi <= lo || max(q1.x, q3.x) <= -hx {
                    continue
                }
                if min(q1.x, q3.x) >= hx {
                    let cy3 = min(max(q3.y, wlo), whi)
                    let cy1 = min(max(q1.y, wlo), whi)
                    acc += 2.0 * hx * (cy3 - cy1)
                    continue
                }
                let ty = yLanes(q1: q1.y, q2: q2.y, q3: q3.y, lo: lo, hi: hi)
                acc += integrateX(q1: (q1.x, q1.y), q2: (q2.x, q2.y), q3: (q3.x, q3.y), t: ty, hx: hx)
            }
        }
        if slug { return 0.5 * (min(abs(rays.x), 1) + min(abs(rays.y + rays.z), 1)) }
        return min(1.0, abs(acc) / (4.0 * hx * hy))
    }

    /// The shader's two-ray Slug test is needed at cell fringes even though its
    /// documented software atlas fallback uses the box-filter integration above.
    private static func slugCrossings(_ p0: SIMD2<Float>, _ p1: SIMD2<Float>, _ p2: SIMD2<Float>,
                                      low: Float, high: Float, halfWidth: Float, into rays: inout SIMD3<Float>) {
        func root(_ a: Float, _ b: Float, _ c: Float) -> Float {
            let quadratic = a - 2 * b + c, linear = 2 * (b - a)
            if abs(quadratic) < 1e-6 { return min(1, max(0, -a / (abs(linear) < 1e-6 ? 1e-6 : linear))) }
            let d = sqrt(max(0, linear * linear - 4 * quadratic * a))
            let t = (-linear - d) / (2 * quadratic)
            return min(1, max(0, t >= -1e-4 && t <= 1.0001 ? t : (-linear + d) / (2 * quadratic)))
        }
        func interpolate(_ a: Float, _ b: Float, _ c: Float, _ t: Float) -> Float {
            let left = a + (b - a) * t, right = b + (c - b) * t
            return left + (right - left) * t
        }
        let lo = max(min(p0.y, p2.y), low), hi = min(max(p0.y, p2.y), high)
        if p0.y != p2.y && lo <= 0 && hi > 0 {
            let x = interpolate(p0.x, p1.x, p2.x, root(p0.y, p1.y, p2.y))
            let sign: Float = p2.y > p0.y ? 1 : -1
            rays.x += sign * min(1, max(0, x / (2 * halfWidth) + 0.5))
            if x > 0 { rays.y += sign }
        }
        if p0.x != p2.x && min(p0.x, p2.x) <= 0 && max(p0.x, p2.x) > 0 {
            let y = interpolate(p0.y, p1.y, p2.y, root(p0.x, p1.x, p2.x))
            if abs(y) < halfWidth && y >= low && y < high {
                let sign: Float = p2.x > p0.x ? 1 : -1
                rays.z -= sign * (min(1, max(0, y / (2 * halfWidth) + 0.5)) - (y > 0 ? 1 : 0))
            }
        }
    }
}

// MARK: - Atlas Fill Residency & CPU Mask Rasterizer (atlas_fill, outline/fill, fill_bench)

/// Per-channel 2D subpixel centroid offsets and anisotropic filter radii for non-stripe
/// panel geometries (PenTile RGGB diamond, QD-OLED triangular, S-Stripe, Large-Blue RGB,
/// WOLED RWBG/RGWB, and custom 2D arrangements).
///
/// Each channel packs `(offsetX, offsetY, filterRadiusX, filterRadiusY)` in logical pixel units:
/// - `+offsetX`: screen right (`+X` in outline coordinates)
/// - `+offsetY`: screen down (`-Y` in outline coordinates)
/// - `filterRadiusX`, `filterRadiusY`: reconstruction half-extents (clamped `>= 0.05`;
///   `0.5` is a standard 1-px box).
public struct OutlineSubpixel2D: Sendable, Equatable, Hashable {
    public var red: SIMD4<Float>
    public var green: SIMD4<Float>
    public var blue: SIMD4<Float>
    public var strength: Float

    public static let none = OutlineSubpixel2D(
        red: SIMD4<Float>(0, 0, 0.5, 0.5),
        green: SIMD4<Float>(0, 0, 0.5, 0.5),
        blue: SIMD4<Float>(0, 0, 0.5, 0.5),
        strength: 0
    )

    public init(
        red: SIMD4<Float> = SIMD4<Float>(0, 0, 0.5, 0.5),
        green: SIMD4<Float> = SIMD4<Float>(0, 0, 0.5, 0.5),
        blue: SIMD4<Float> = SIMD4<Float>(0, 0, 0.5, 0.5),
        strength: Float = 1.0
    ) {
        self.red = red
        self.green = green
        self.blue = blue
        self.strength = strength.isFinite ? min(1.0, max(0.0, strength)) : 0.0
    }

    /// Clamped subpixel offset strength in `[0, 1]`.
    @inline(__always)
    public var clampedStrength: Float {
        strength.isFinite ? min(1.0, max(0.0, strength)) : 0.0
    }

    /// Returns `(offsetX, offsetY, filterRadiusX, filterRadiusY)` for `0 = R, 1 = G, 2 = B`.
    @inline(__always)
    public func channel(_ index: Int) -> SIMD4<Float> {
        switch index {
        case 0: return red
        case 1: return green
        default: return blue
        }
    }
}

public let COVERAGE_LCD_RGB: UInt32 = 3
/// Swift's native FIR5 filter already occupies coverage 5. Wire recordings
/// translate Windfoil's 5 to this separate internal and shader value.
public let COVERAGE_LCD_BGR: UInt32 = 13

/// One mask the renderer or CPU fills (`rune::text::atlas_fill::Fill`).
public struct OutlineFillParams: Sendable, Equatable {
    public var record: UInt32
    public var hint: UInt32
    public var scale: Float
    public var radius: Float
    public var pen: SIMD2<Float>
    public var coverage: UInt32
    public var subpixel2D: OutlineSubpixel2D
    public var isLCD: Bool { coverage == COVERAGE_LCD_RGB || isLCDBGR }
    public var isLCDBGR: Bool { coverage == COVERAGE_LCD_BGR }

    public init(
        record: UInt32,
        hint: UInt32 = 0,
        scale: Float,
        radius: Float = 0,
        pen: SIMD2<Float>,
        coverage: UInt32 = 0,
        subpixel2D: OutlineSubpixel2D = .none
    ) {
        self.record = record
        self.hint = hint
        self.scale = scale
        self.radius = radius
        self.pen = pen
        self.coverage = coverage
        self.subpixel2D = subpixel2D
    }
}

/// Queued mask fill (`rune::text::atlas_fill::QueuedFill`).
public struct QueuedOutlineFill: Sendable, Equatable {
    /// Texels `[x, y, w, h]`.
    public var rect: SIMD4<UInt32>
    public var fill: OutlineFillParams
    public var isLCD: Bool { fill.isLCD }
    public var isLCDBGR: Bool { fill.isLCDBGR }
    /// Native run cells can restrict a glyph to part of a shared tile.
    var crop: SIMD4<Int>?

    public init(rect: SIMD4<UInt32>, fill: OutlineFillParams) {
        self.rect = rect
        self.fill = fill
    }
}

/// Residency state machine for GPU/CPU-filled atlas entries (`rune::text::atlas_fill::Residency`).
public enum AtlasFillResidency: Sendable, Equatable {
    public enum Event: Sendable, Equatable {
        case fillRan
        case rowsUploaded(page: UInt16, y0: UInt32, y1: UInt32)
        case filledOnCpu
    }

    public enum Effect: Sendable, Equatable {
        case queue
        case evict
    }

    case blank
    case gpuMask(page: UInt16, x: UInt32, y: UInt32, w: UInt32, h: UInt32)
    case uploaded(page: UInt16, x: UInt32, y: UInt32, w: UInt32, h: UInt32)
    case pending(page: UInt16, x: UInt32, y: UInt32, w: UInt32, h: UInt32, fill: OutlineFillParams)
    case filled(page: UInt16, x: UInt32, y: UInt32, w: UInt32, h: UInt32, fill: OutlineFillParams)

    public mutating func step(_ event: Event) -> [Effect] {
        switch (self, event) {
        case (.pending(let p, let x, let y, let w, let h, _), .filledOnCpu):
            self = .uploaded(page: p, x: x, y: y, w: w, h: h)
            return []
        case (.pending(let p, let x, let y, let w, let h, let f), .fillRan):
            self = .filled(page: p, x: x, y: y, w: w, h: h, fill: f)
            return []
        case (.filled(let p, let x, let y, let w, let h, let f), .rowsUploaded(let upPage, let y0, let y1))
            where p == upPage && y <= y1 && UInt64(y) + UInt64(h) >= UInt64(y0):
            self = .pending(page: p, x: x, y: y, w: w, h: h, fill: f)
            return [.queue]
        case (.gpuMask(let p, _, let y, _, let h), .rowsUploaded(let upPage, let y0, let y1))
            where p == upPage && y <= y1 && UInt64(y) + UInt64(h) >= UInt64(y0):
            return [.evict]
        default:
            return []
        }
    }
}

/// Instrumentation census for CPU mask fills (`rune::text::outline::fill::Census`).
public struct OutlineFillCensus: Sendable, Equatable {
    public var texels: UInt64 = 0
    public var integrals: UInt64 = 0
    public var clear: UInt64 = 0
    public var solid: UInt64 = 0
    public var pieces: UInt64 = 0
    public var rowPieces: UInt64 = 0
    public var rowSets: UInt64 = 0

    public init() {}
}

/// CPU outline mask rasterizer matching `outline/fill.rs` across 1-lane and 4-lane IEEE paths.
public enum OutlineMaskFiller {
    private static let margin: Float = 1.0 / 64.0

    private enum Stretch {
        case empty
        case within(lo: Float, hi: Float, right: Float)
        case bent
    }

    private struct Piece {
        var band: UInt32
        var p0, p1, p2: SIMD2<Float>
        var be0, be1: Float
        var connector: Bool
        var xMin, xMax: Float
        var monotoneX: Bool
        var rowStart, rowEnd: UInt32
    }

    private struct Cand {
        var piece: Int
        var row: UInt32
        var q0, q1, q2: Float
        var lo, hi: Float
        var wlo, whi: Float
        var ty0: Float = 0
        var ty1: Float = 0
    }

    private struct RowPiece {
        var ty0, ty1: Float
        var right: Float
        var xMin, xMax: Float
        var p0, p1, p2: SIMD2<Float>
        var stretch: Stretch
    }

    private struct CoverageSpec {
        let across: Float
        let down: Float
        let hx: Float
        let hy: Float
        let fir: (w2: Float, w1: Float, w0: Float)?
        let firHorizontal: Bool
        let firVertical: Bool
        let rowStartOffset: Int
        let rowExtra: Int
        let colStartOffset: Int
        let colExtra: Int

        init(_ coverage: UInt32) {
            let hw: Float = 0.5
            let subH: Float = hw / 3.0
            switch coverage {
            case COVERAGE_LCD_RGB, COVERAGE_LCD_BGR:
                across = 3.0; down = 1.0; hx = hw; hy = hw
                fir = nil; firHorizontal = false; firVertical = false
                rowStartOffset = 0; rowExtra = 0; colStartOffset = 0; colExtra = 0
            case 5, 6:
                across = 3.0; down = 1.0; hx = subH; hy = hw
                fir = OutlineCover.firWeights(forCoverage: coverage)
                firHorizontal = true; firVertical = false
                rowStartOffset = 0; rowExtra = 0; colStartOffset = -2; colExtra = 4
            case 7:
                across = 1.0; down = 3.0; hx = hw; hy = hw
                fir = nil; firHorizontal = false; firVertical = false
                rowStartOffset = 0; rowExtra = 0; colStartOffset = 0; colExtra = 0
            case 8, 9:
                across = 1.0; down = 3.0; hx = hw; hy = subH
                fir = OutlineCover.firWeights(forCoverage: coverage)
                firHorizontal = false; firVertical = true
                rowStartOffset = -2; rowExtra = 4; colStartOffset = 0; colExtra = 0
            case 10, 11, 12:
                across = 3.0; down = 1.0; hx = hw; hy = hw
                fir = nil; firHorizontal = false; firVertical = false
                rowStartOffset = 0; rowExtra = 0; colStartOffset = 0; colExtra = 0
            default:
                // Modes 0 (Windfoil box), 1 (Slug software box fallback), 2 (direct subpixel R8 fallback).
                across = 1.0; down = 1.0; hx = hw; hy = hw
                fir = nil; firHorizontal = false; firVertical = false
                rowStartOffset = 0; rowExtra = 0; colStartOffset = 0; colExtra = 0
            }
        }
    }

    private struct RowTable {
        var coverage: UInt32 = 0
        var hx: Float = 0.5
        var hy: Float = 0.5
        var starts: [Int] = []
        var rows: [RowPiece] = []
        var byMin: [Int] = []
        var tailStarts: [Int] = []
        var tails: [Float] = []
        var ly: [Float] = []
        var pieceCount: Int = 0
    }

    private struct RowTable2DKey: Hashable {
        var lyOffsetBits: UInt32
        var hxBits: UInt32
        var hyBits: UInt32
    }

    private struct Channel2DPlan {
        var offsetX: Float
        var tableIndex0: Int
        var tableIndex1: Int
        var weight0: Float
        var weight1: Float
    }

    private struct RowTableSet2D {
        var record: UInt32 = 0
        var hint: UInt32 = 0
        var scaleBits: UInt32 = 0
        var radiusBits: UInt32 = 0
        var coverage: UInt32 = 0
        var subpixel2D: OutlineSubpixel2D = .none
        var height: Int = 0
        var penYBits: UInt32 = 0
        var tileRow0: Int = 0
        var tables: [RowTable] = []
        var channels: [Channel2DPlan] = []
        var pieceCount: Int = 0
    }

    @inline(__always)
    private static func floorDiv3(_ x: Int) -> Int {
        x >= 0 ? (x / 3) : -((-x + 2) / 3)
    }

    /// Fills a single `w x h` R8 mask at `(atX, atY)` on its atlas page.
    public static func fillMask(
        store: OutlineStore,
        fill: OutlineFillParams,
        atX: UInt32,
        atY: UInt32,
        width w: UInt32,
        height h: UInt32
    ) -> [UInt8] {
        guard w > 0 && h > 0 else { return [] }
        if store.requiresRebuild(fill) {
            guard let (local, rebuilt) = store.rebuiltFill(fill) else {
                return [UInt8](repeating: 0, count: Int(w) * Int(h))
            }
            return fillMask(store: local, fill: rebuilt, atX: atX, atY: atY, width: w, height: h)
        }
        if fill.coverage == 4 {
            return fillTile(store: store, record: fill.record, width: w, height: h, subpixel2D: fill.subpixel2D)
        }
        if OutlineCover.is2DSubpixelCoverage(fill.coverage) {
            var census: OutlineFillCensus? = nil
            return fillMask2D(
                OutlineF8.self,
                store: store,
                fill: fill,
                tileCol0: 0,
                tileRow0: 0,
                width: w,
                height: h,
                census: &census
            )
        }
        var table = RowTable()
        var census: OutlineFillCensus? = nil
        buildRows(OutlineF8.self, store: store, fill: fill, atY: Int(atY), height: h, into: &table)
        var out: [UInt8] = []
        fillTexels(
            OutlineF8.self,
            table: table,
            coverage: fill.coverage,
            penX: fill.pen.x,
            atX: atX,
            width: w,
            height: h,
            out: &out,
            census: &census
        )
        return out
    }

    private static func fillMask2D<L: OutlineCoverageLanes>(
        _ lanes: L.Type,
        store: OutlineStore,
        fill: OutlineFillParams,
        tileCol0: Int,
        tileRow0: Int,
        width w: UInt32,
        height h: UInt32,
        census: inout OutlineFillCensus?
    ) -> [UInt8] {
        guard w > 0 && h > 0 else { return [] }
        var set = RowTableSet2D()
        buildRows2D(lanes, store: store, fill: fill, tileRow0: tileRow0, height: h, into: &set)
        var out: [UInt8] = []
        out.reserveCapacity(Int(w) * Int(h))
        fillTexels2D(
            lanes,
            set: set,
            penX: fill.pen.x,
            tileCol0: tileCol0,
            width: w,
            height: h,
            out: &out,
            census: &census
        )
        return out
    }

    /// Composite the same byte-rounded source coverage as native text rasterization.
    /// The GPU reads this ordered list from the same immutable outline snapshot.
    private static func fillTile(
        store: OutlineStore,
        record: UInt32,
        width: UInt32,
        height: UInt32,
        subpixel2D: OutlineSubpixel2D = .none
    ) -> [UInt8] {
        var pixels = [UInt8](repeating: 0, count: Int(width) * Int(height))
        let count = store.texel(record).x
        guard count <= 64 else { return pixels }
        for i in 0..<count {
            let base = record &+ 1 &+ 3 * i
            let r = store.texel(base), p = store.texel(base &+ 1), g = store.texel(base &+ 2)
            guard r.x < width, r.y < height, r.z > 0, r.w > 0,
                  r.z <= width - r.x, r.w <= height - r.y, g.z != 4, g.z <= 12 else { continue }
            let mask: [UInt8]
            if OutlineCover.is2DSubpixelCoverage(g.z) {
                let tilePen = SIMD2(Float(bitPattern: p.x), Float(bitPattern: p.y))
                let part = OutlineFillParams(
                    record: g.x,
                    hint: g.y,
                    scale: Float(bitPattern: p.z),
                    radius: Float(bitPattern: p.w),
                    pen: tilePen,
                    coverage: g.z,
                    subpixel2D: subpixel2D
                )
                var census: OutlineFillCensus? = nil
                mask = fillMask2D(
                    OutlineF4.self,
                    store: store,
                    fill: part,
                    tileCol0: Int(r.x),
                    tileRow0: Int(r.y),
                    width: r.z,
                    height: r.w,
                    census: &census
                )
            } else {
                let pen = SIMD2(Float(bitPattern: p.x) - Float(r.x), Float(bitPattern: p.y) - Float(r.y))
                let part = OutlineFillParams(record: g.x, hint: g.y, scale: Float(bitPattern: p.z),
                                             radius: Float(bitPattern: p.w), pen: pen, coverage: g.z)
                mask = fillMask(store: store, fill: part, atX: 0, atY: 0, width: r.z, height: r.w)
            }
            for row in 0..<Int(r.w) {
                let src = row * Int(r.z)
                let dst = (Int(r.y) + row) * Int(width) + Int(r.x)
                for col in 0..<Int(r.z) where mask[src + col] != 0 {
                    let alpha = Int(mask[src + col])
                    pixels[dst + col] = UInt8(alpha + (Int(pixels[dst + col]) * (255 - alpha) + 127) / 255)
                }
            }
        }
        return pixels
    }

    /// Query a tile's cell bounds with exactly the solver and byte rounding used to
    /// paint the full mask. A fringe query builds a single row at its original pen.
    static func hasInk(store: OutlineStore, fill: OutlineFillParams, columns: Range<Int>, row: Int) -> Bool {
        guard !columns.isEmpty else { return false }
        if OutlineCover.is2DSubpixelCoverage(fill.coverage) {
            var census: OutlineFillCensus? = nil
            let out = fillMask2D(
                OutlineF4.self,
                store: store,
                fill: fill,
                tileCol0: columns.lowerBound,
                tileRow0: row,
                width: UInt32(columns.count),
                height: 1,
                census: &census
            )
            return out.contains(where: { $0 != 0 })
        }
        var rows = RowTable(), out: [UInt8] = []
        var census: OutlineFillCensus?
        buildRows(OutlineF4.self, store: store, fill: fill, atY: row, height: 1,
                  absolutePenY: fill.pen.y, into: &rows)
        fillTexels(OutlineF4.self, table: rows, coverage: fill.coverage, penX: fill.pen.x, atX: UInt32(columns.lowerBound),
                   width: UInt32(columns.count), height: 1, absolutePenX: fill.pen.x, out: &out, census: &census)
        if out.contains(where: { $0 != 0 }) { return true }
        guard fill.coverage == 1 else { return false }
        return columns.contains { x in
            let local = SIMD2(Float(x) + 0.5 - fill.pen.x, fill.pen.y - Float(row) - 0.5)
            let rays = OutlineCover.coverage(store: store, record: fill.record, hint: fill.hint, local: local,
                                            scale: fill.scale, radius: fill.radius, halfWidth: 0.5, slug: true)
            return (rays * 255).rounded(.toNearestOrEven) > 0
        }
    }

    /// Groups fills sharing outline/scale/radius/coverage/height/pen.y (`outline::share_rows`).
    public static func shareRows(_ fills: [QueuedOutlineFill]) -> [[UInt32]] {
        struct Key: Hashable {
            var r, h, s, rad, c, ht, py: UInt32
            var subpixel2D: OutlineSubpixel2D
        }
        var groups: [[UInt32]] = []
        var index: [Key: Int] = Dictionary(minimumCapacity: fills.count)
        for (i, q) in fills.enumerated() {
            let f = q.fill
            let k = Key(
                r: f.record,
                h: f.hint,
                s: f.scale.bitPattern,
                rad: f.radius.bitPattern,
                c: f.coverage,
                ht: q.rect[3],
                py: f.pen.y.bitPattern,
                subpixel2D: OutlineCover.is2DSubpixelCoverage(f.coverage) ? f.subpixel2D : .none
            )
            let gi: Int
            if let existing = index[k] {
                gi = existing
            } else {
                gi = groups.count
                groups.append([])
                index[k] = gi
            }
            groups[gi].append(UInt32(i))
        }
        return groups
    }

    /// Fills a shared-row group using lane implementation `L` for single, unclipped outlines.
    public static func fillShared<L: OutlineCoverageLanes>(
        _ lanes: L.Type,
        store: OutlineStore,
        fills: [QueuedOutlineFill],
        group: [UInt32],
        outs: inout [[UInt8]],
        census: inout OutlineFillCensus?
    ) {
        var table = RowTable()
        var hasRows = false
        var table2D = RowTableSet2D()
        var hasRows2D = false
        for (idx, fillIndex) in group.enumerated() {
            let q = fills[Int(fillIndex)]
            // A native tile can refer to multiple outlines or clip one outline to a cell.
            // Materialize it as the frame's CPU fallback does, preserving crops and compositing.
            if q.fill.coverage == 4 || q.crop != nil || store.requiresRebuild(q.fill) {
                outs[idx] = q.mask(in: store)
                continue
            }
            let x = q.rect[0]
            let y = q.rect[1]
            let w = q.rect[2]
            let h = q.rect[3]
            if w == 0 || h == 0 {
                outs[idx].removeAll(keepingCapacity: true)
                continue
            }
            if OutlineCover.is2DSubpixelCoverage(q.fill.coverage) {
                let f = q.fill
                let same2D = hasRows2D
                    && table2D.record == f.record
                    && table2D.hint == f.hint
                    && table2D.scaleBits == f.scale.bitPattern
                    && table2D.radiusBits == f.radius.bitPattern
                    && table2D.coverage == f.coverage
                    && table2D.subpixel2D == f.subpixel2D
                    && table2D.height == Int(h)
                    && table2D.penYBits == f.pen.y.bitPattern
                    && table2D.tileRow0 == 0
                if !same2D {
                    buildRows2D(lanes, store: store, fill: f, tileRow0: 0, height: h, into: &table2D)
                    hasRows2D = true
                    if var c = census {
                        c.pieces += UInt64(table2D.pieceCount)
                        c.rowSets += 1
                        census = c
                    }
                }
                outs[idx].removeAll(keepingCapacity: true)
                fillTexels2D(
                    lanes,
                    set: table2D,
                    penX: f.pen.x,
                    tileCol0: 0,
                    width: w,
                    height: h,
                    out: &outs[idx],
                    census: &census
                )
                continue
            }
            let spec = CoverageSpec(q.fill.coverage)
            let penY = Float(y) + q.fill.pen.y
            let expectedRows = Int(h) + spec.rowExtra
            let same = hasRows && table.coverage == q.fill.coverage && table.ly.count == expectedRows && (0..<expectedRows).allSatisfy { row in
                let rawY = penY - (Float(Int(y) + spec.rowStartOffset + row) + 0.5)
                let ly = spec.down == 1.0 ? rawY : (rawY / spec.down)
                return ly == table.ly[row]
            }
            if !same {
                buildRows(lanes, store: store, fill: q.fill, atY: Int(y), height: h, into: &table)
                hasRows = true
                if var c = census {
                    c.pieces += UInt64(table.pieceCount)
                    c.rowSets += 1
                    census = c
                }
            }
            outs[idx].removeAll(keepingCapacity: true)
            fillTexels(
                lanes,
                table: table,
                coverage: q.fill.coverage,
                penX: q.fill.pen.x,
                atX: x,
                width: w,
                height: h,
                out: &outs[idx],
                census: &census
            )
        }
    }

    private static func buildRows2D<L: OutlineCoverageLanes>(
        _: L.Type,
        store: OutlineStore,
        fill: OutlineFillParams,
        tileRow0: Int,
        height h: UInt32,
        into set: inout RowTableSet2D
    ) {
        let sub = fill.subpixel2D
        let s = sub.clampedStrength
        let tiers = OutlineCover.subpixel2DTiers(forCoverage: fill.coverage)

        var keyToIndex: [RowTable2DKey: Int] = [:]
        var tables: [RowTable] = []
        var channels: [Channel2DPlan] = []
        channels.reserveCapacity(3)

        func tableIndex(offsetY: Float, hx: Float, hy: Float) -> Int {
            let oy = offsetY == 0 ? 0 : offsetY
            let key = RowTable2DKey(lyOffsetBits: oy.bitPattern, hxBits: hx.bitPattern, hyBits: hy.bitPattern)
            if let existing = keyToIndex[key] {
                return existing
            }
            let idx = tables.count
            keyToIndex[key] = idx
            var table = RowTable()
            buildRows(
                L.self,
                store: store,
                fill: fill,
                atY: tileRow0,
                height: h,
                absolutePenY: fill.pen.y,
                customHx: hx,
                customHy: hy,
                lyOffset: -oy,
                into: &table
            )
            tables.append(table)
            return idx
        }

        for chIdx in 0..<3 {
            let ch = sub.channel(chIdx)
            let ox = ch.x * s
            let oy = ch.y * s
            let rx = max(ch.z, 0.05)
            let ry = max(ch.w, 0.05)
            if let tiers {
                let t0 = tableIndex(offsetY: oy, hx: rx * tiers.scale0, hy: ry * tiers.scale0)
                let t1 = tableIndex(offsetY: oy, hx: rx * tiers.scale1, hy: ry * tiers.scale1)
                channels.append(Channel2DPlan(
                    offsetX: ox,
                    tableIndex0: t0,
                    tableIndex1: t1,
                    weight0: tiers.w0,
                    weight1: tiers.w1
                ))
            } else {
                let t0 = tableIndex(offsetY: oy, hx: rx, hy: ry)
                channels.append(Channel2DPlan(
                    offsetX: ox,
                    tableIndex0: t0,
                    tableIndex1: -1,
                    weight0: 1.0,
                    weight1: 0.0
                ))
            }
        }

        var totalPieces = 0
        for t in tables { totalPieces += t.pieceCount }
        set.record = fill.record
        set.hint = fill.hint
        set.scaleBits = fill.scale.bitPattern
        set.radiusBits = fill.radius.bitPattern
        set.coverage = fill.coverage
        set.subpixel2D = sub
        set.height = Int(h)
        set.penYBits = fill.pen.y.bitPattern
        set.tileRow0 = tileRow0
        set.tables = tables
        set.channels = channels
        set.pieceCount = totalPieces
    }

    private static func buildRows<L: OutlineCoverageLanes>(
        _: L.Type,
        store: OutlineStore,
        fill: OutlineFillParams,
        atY: Int,
        height h: UInt32,
        absolutePenY: Float? = nil,
        customHx: Float? = nil,
        customHy: Float? = nil,
        lyOffset: Float = 0,
        into table: inout RowTable
    ) {
        @inline(__always) func f(_ bits: UInt32) -> Float { Float(bitPattern: bits) }
        let spec = CoverageSpec(fill.coverage)
        let rec = fill.record
        let scale = fill.scale
        let r = fill.radius
        let hx = customHx ?? spec.hx
        let hyVal = customHy ?? spec.hy
        let down = spec.down
        let rowStartOffset = spec.rowStartOffset
        let rowCount = Int(h) + spec.rowExtra
        let penY = absolutePenY ?? (Float(atY) + fill.pen.y)
        let head = store.texel(rec)
        let count = head[1]
        let y0 = f(head[2])
        let invH = f(head[3])

        let hintData: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>)? = fill.hint != 0
            ? (
                SIMD4<Float>(f(store.texel(fill.hint)[0]), f(store.texel(fill.hint)[1]), f(store.texel(fill.hint)[2]), f(store.texel(fill.hint)[3])),
                SIMD4<Float>(f(store.texel(fill.hint + 1)[0]), f(store.texel(fill.hint + 1)[1]), f(store.texel(fill.hint + 1)[2]), f(store.texel(fill.hint + 1)[3])),
                SIMD4<Float>(f(store.texel(fill.hint + 2)[0]), f(store.texel(fill.hint + 2)[1]), f(store.texel(fill.hint + 2)[2]), f(store.texel(fill.hint + 2)[3]))
            )
            : nil
        func hintMapY(_ y: Float) -> Float {
            guard let (a, b, c) = hintData else { return y }
            return OutlineCover.hintY(y, a, b, c)
        }
        let reach: Float = hintData != nil ? GlyphOutline.hintReach : 0

        func rowBands(_ ly: Float) -> (UInt32, UInt32) {
            guard count > 1 else { return (0, 0) }
            let last = Float(count - 1)
            func band(_ u: Float) -> UInt32 {
                UInt32(min(max(floor((u / scale - y0) * invH), 0), last))
            }
            return (band(ly - hyVal - 2 * r - reach), band(ly + hyVal + reach))
        }

        @inline(__always) func lyOf(_ row: Int) -> Float {
            let raw = penY - (Float(atY + rowStartOffset + row) + 0.5)
            let base = down == 1.0 ? raw : (raw / down)
            return lyOffset == 0 ? base : (base + lyOffset)
        }

        func firstRow(near: Float, test: (Float, Float) -> Bool, y: Float) -> UInt32 {
            var row = UInt32(min(max(near, 0), Float(rowCount)))
            while row > 0 && test(y, lyOf(Int(row) - 1)) { row -= 1 }
            while Int(row) < rowCount && !test(y, lyOf(Int(row))) { row += 1 }
            return row
        }

        let firstBand = rowBands(lyOf(rowCount > 0 ? rowCount - 1 : 0)).0
        let lastBand = rowBands(lyOf(0)).1
        let top = penY - Float(atY + rowStartOffset) - 0.5 + (lyOffset == 0 ? 0 : lyOffset * down)

        var pieces: [Piece] = []
        if count > 0 && rowCount > 0 {
            for band in firstBand...max(firstBand, lastBand) {
                let e0: Float = count > 1 ? (y0 + Float(band) / invH) * scale : -3.0e38
                let e1: Float = count > 1 ? (y0 + Float(band + 1) / invH) * scale : 3.0e38
                let entry = store.texel(head[0] &+ band)
                for k in 0..<entry[1] {
                    let t0 = store.texel(entry[0] &+ 2 * k)
                    let t1 = store.texel(entry[0] &+ 2 * k + 1)
                    let code = t1[2]
                    let oa = OutlineCover.moved(code & 15, radius: r)
                    let ob = OutlineCover.moved((code >> 4) & 15, radius: r)
                    let p0 = SIMD2<Float>(f(t0[0]) * scale + oa.x, hintMapY(f(t0[1]) * scale + oa.y))
                    var p1 = SIMD2<Float>(f(t0[2]) * scale + oa.x, hintMapY(f(t0[3]) * scale + oa.y))
                    let p2 = SIMD2<Float>(f(t1[0]) * scale + ob.x, hintMapY(f(t1[1]) * scale + ob.y))
                    let be0 = hintMapY(e0 + oa.y)
                    let be1 = hintMapY(e1 + oa.y)
                    let connector = (code & OutlineBuilder.connectorBit) != 0
                    if connector {
                        p1 = (p0 + p2) * 0.5
                    }
                    let ylo = min(p0.y, p2.y)
                    let yhi = max(p0.y, p2.y)
                    let yBoundLo = connector ? ylo : max(ylo, be0)
                    let yBoundHi = connector ? yhi : min(yhi, be1)
                    let xMin = min(p0.x, p2.x)
                    let xMax = max(p0.x, p2.x)
                    let rStart = firstRow(near: top - down * (yBoundHi + hyVal), test: { $0 - $1 > -hyVal }, y: yBoundHi)
                    let rEnd = firstRow(near: top - down * (yBoundLo - hyVal), test: { $0 - $1 >= hyVal }, y: yBoundLo)
                    pieces.append(Piece(
                        band: band,
                        p0: p0, p1: p1, p2: p2,
                        be0: be0, be1: be1,
                        connector: connector,
                        xMin: xMin, xMax: xMax,
                        monotoneX: p1.x >= xMin && p1.x <= xMax,
                        rowStart: rStart, rowEnd: rEnd
                    ))
                }
            }
        }
        table.pieceCount = pieces.count

        let rowBandsList = (0..<rowCount).map { rowBands(lyOf($0)) }
        var cands: [Cand] = []
        for (i, pc) in pieces.enumerated() where pc.rowStart < pc.rowEnd {
            for row in pc.rowStart..<pc.rowEnd {
                let (b0, b1) = rowBandsList[Int(row)]
                guard pc.band >= b0 && pc.band <= b1 else { continue }
                let ly = lyOf(Int(row))
                var wlo = -hyVal
                var whi = hyVal
                if !pc.connector {
                    wlo = max(wlo, pc.be0 - ly)
                    whi = min(whi, pc.be1 - ly)
                }
                let q0 = pc.p0.y - ly
                let q1 = pc.p1.y - ly
                let q2 = pc.p2.y - ly
                let lo = max(wlo, min(q0, q2))
                let hi = min(whi, max(q0, q2))
                guard hi > lo else { continue }
                cands.append(Cand(piece: i, row: row, q0: q0, q1: q1, q2: q2, lo: lo, hi: hi, wlo: wlo, whi: whi))
            }
        }

        let laneN = L.laneCount
        var idx = 0
        while idx < cands.count {
            var v0 = SIMD8<Float>.zero
            var v1 = SIMD8<Float>.zero
            var v2 = SIMD8<Float>.zero
            var v3 = SIMD8<Float>.zero
            var v4 = SIMD8<Float>.zero
            let countChunk = min(laneN, cands.count - idx)
            for k in 0..<laneN {
                let c = cands[idx + min(k, countChunk - 1)]
                v0[k] = c.q0
                v1[k] = c.q1
                v2[k] = c.q2
                v3[k] = c.lo
                v4[k] = c.hi
            }
            let (ty0L, ty1L) = OutlineCover.yLanes(
                q1: L.loadWide(v0), q2: L.loadWide(v1), q3: L.loadWide(v2),
                lo: L.loadWide(v3), hi: L.loadWide(v4)
            )
            let ty0 = L.storeWide(ty0L)
            let ty1 = L.storeWide(ty1L)
            for k in 0..<countChunk {
                cands[idx + k].ty0 = ty0[k]
                cands[idx + k].ty1 = ty1[k]
            }
            idx += laneN
        }

        var starts = [Int](repeating: 0, count: rowCount + 2)
        for c in cands {
            starts[Int(c.row) + 2] += 1
        }
        if starts.count > 2 {
            for k in 1..<(starts.count - 1) {
                starts[k + 1] += starts[k]
            }
        }

        var rows = [RowPiece](
            repeating: RowPiece(ty0: 0, ty1: 0, right: 0, xMin: 0, xMax: 0, p0: .zero, p1: .zero, p2: .zero, stretch: .empty),
            count: cands.count
        )
        for c in cands {
            let pc = pieces[c.piece]
            let right = 2.0 * hx * (min(max(c.q2, c.wlo), c.whi) - min(max(c.q0, c.wlo), c.whi))
            let stretch: Stretch
            if c.ty1 <= c.ty0 {
                stretch = .empty
            } else if !pc.monotoneX {
                stretch = .bent
            } else {
                let a2y = c.q0 - 2.0 * c.q1 + c.q2
                let a1y = 2.0 * (c.q1 - c.q0)
                let d = max(0, c.ty1 - c.ty0)
                let tm = 0.5 * (c.ty0 + c.ty1)
                let rVal = d * (2.0 * a2y * tm + a1y) * (2.0 * hx)
                let a2x = pc.p0.x - 2.0 * pc.p1.x + pc.p2.x
                let a1x = 2.0 * (pc.p1.x - pc.p0.x)
                let xa = (a2x * c.ty0 + a1x) * c.ty0 + pc.p0.x
                let xb = (a2x * c.ty1 + a1x) * c.ty1 + pc.p0.x
                stretch = .within(lo: min(xa, xb) - margin, hi: max(xa, xb) + margin, right: rVal)
            }
            let slot = starts[Int(c.row) + 1]
            rows[slot] = RowPiece(
                ty0: c.ty0, ty1: c.ty1, right: right,
                xMin: pc.xMin, xMax: pc.xMax,
                p0: pc.p0, p1: pc.p1, p2: pc.p2,
                stretch: stretch
            )
            starts[Int(c.row) + 1] = slot + 1
        }

        var byMin: [Int] = []
        byMin.reserveCapacity(rows.count)
        var tailStarts: [Int] = []
        tailStarts.reserveCapacity(rowCount)
        var tails: [Float] = []
        for row in 0..<rowCount {
            let a = starts[row]
            let b = starts[row + 1]
            var rowOrder = Array(0..<(b - a))
            rowOrder.sort { lhs, rhs in
                let lx = rows[a + lhs].xMin
                let rx = rows[a + rhs].xMin
                return lx == rx ? lhs < rhs : lx < rx
            }
            byMin.append(contentsOf: rowOrder)

            let base = tails.count
            tailStarts.append(base)
            let countRow = b - a
            tails.append(contentsOf: repeatElement(0.0, count: countRow + 1))
            for k in stride(from: countRow - 1, through: 0, by: -1) {
                tails[base + k] = tails[base + k + 1] + rows[a + rowOrder[k]].right
            }
        }

        table.coverage = fill.coverage
        table.hx = hx
        table.hy = hyVal
        table.starts = starts
        table.rows = rows
        table.byMin = byMin
        table.tailStarts = tailStarts
        table.tails = tails
        table.ly = (0..<rowCount).map(lyOf)
    }

    private struct Job {
        var slot: Int
        var lane: Int
        var rowPieceIdx: Int
        var lx: Float
    }

    private static func evalRowCoverage<L: OutlineCoverageLanes>(
        _: L.Type,
        table: RowTable,
        row: Int,
        spec: CoverageSpec,
        pen: Float,
        atX: UInt32,
        colStartOffset: Int,
        evalWidth: Int,
        into dst: inout [Float],
        integrals: inout UInt64
    ) -> Int {
        let across = spec.across
        return evalRowCoverageCore(
            L.self,
            table: table,
            row: row,
            evalWidth: evalWidth,
            lxAt: { col in
                let raw = Float(Int(atX) + colStartOffset + col) + 0.5 - pen
                return across == 1.0 ? raw : (raw / across)
            },
            into: &dst,
            integrals: &integrals
        )
    }

    @inline(__always)
    private static func evalRowCoverageCore<L: OutlineCoverageLanes>(
        _: L.Type,
        table: RowTable,
        row: Int,
        evalWidth: Int,
        lxAt: (Int) -> Float,
        into dst: inout [Float],
        integrals: inout UInt64
    ) -> Int {
        let a = table.starts[row]
        let b = table.starts[row + 1]
        let n = b - a
        if n == 0 {
            for i in 0..<evalWidth { dst[i] = 0 }
            return 0
        }

        let hxVal = table.hx
        let area = 4.0 * table.hx * table.hy

        let zero = L.splat(0.0)
        let one = L.splat(1.0)
        let halfX = L.splat(hxVal)
        let laneN = L.laneCount

        let ly = table.ly[row]
        let tailBase = table.tailStarts[row]
        let groups = (evalWidth + laneN - 1) / laneN
        var slots = [SIMD8<Float>](repeating: .zero, count: groups * n)
        var startedList: [SIMD8<Float>] = []
        startedList.reserveCapacity(groups)
        var jobs: [Job] = []

        for g in 0..<groups {
            let c0 = g * laneN
            let activeLanes = min(laneN, evalWidth - c0)
            var lxs = SIMD8<Float>.zero
            for k in 0..<laneN {
                lxs[k] = lxAt(c0 + min(k, activeLanes - 1))
            }
            let lx = L.loadWide(lxs)
            var started = zero
            for k in 0..<n {
                let rowPieceIdx = a + table.byMin[a + k]
                let rp = table.rows[rowPieceIdx]
                let begun = L.lt(L.sub(L.splat(rp.xMin), lx), halfX)
                started = L.add(started, L.select(begun, one, zero))
                let spans = L.and(begun, L.gt(L.sub(L.splat(rp.xMax), lx), L.neg(halfX)))

                let constant: L
                let integral: L.LaneMask
                switch rp.stretch {
                case .empty:
                    continue
                case .within(let lo, let hi, let right):
                    let rightOf = L.ge(L.sub(L.splat(lo), lx), halfX)
                    let leftOf = L.le(L.sub(L.splat(hi), lx), L.neg(halfX))
                    constant = L.select(L.and(spans, rightOf), L.splat(right), zero)
                    integral = L.andNot(L.andNot(spans, rightOf), leftOf)
                case .bent:
                    constant = zero
                    integral = spans
                }
                let slot = g * n + k
                slots[slot] = L.storeWide(constant)
                var wanted = L.bits(integral) & UInt32((1 << activeLanes) - 1)
                while wanted != 0 {
                    let lane = wanted.trailingZeroBitCount
                    wanted &= wanted - 1
                    jobs.append(Job(slot: slot, lane: lane, rowPieceIdx: rowPieceIdx, lx: lxs[lane]))
                }
            }
            startedList.append(L.storeWide(started))
        }

        var jobIdx = 0
        while jobIdx < jobs.count {
            var v = [SIMD8<Float>](repeating: .zero, count: 8)
            let countChunk = min(laneN, jobs.count - jobIdx)
            for k in 0..<laneN {
                let j = jobs[jobIdx + min(k, countChunk - 1)]
                let rp = table.rows[j.rowPieceIdx]
                v[0][k] = rp.p0.x - j.lx
                v[1][k] = rp.p0.y - ly
                v[2][k] = rp.p1.x - j.lx
                v[3][k] = rp.p1.y - ly
                v[4][k] = rp.p2.x - j.lx
                v[5][k] = rp.p2.y - ly
                v[6][k] = rp.ty0
                v[7][k] = rp.ty1
            }
            let cov = L.storeWide(OutlineCover.integrateX(
                q1: (L.loadWide(v[0]), L.loadWide(v[1])),
                q2: (L.loadWide(v[2]), L.loadWide(v[3])),
                q3: (L.loadWide(v[4]), L.loadWide(v[5])),
                t: (L.loadWide(v[6]), L.loadWide(v[7])),
                hx: halfX
            ))
            for k in 0..<countChunk {
                let j = jobs[jobIdx + k]
                slots[j.slot][j.lane] = cov[k]
            }
            jobIdx += laneN
        }

        integrals += UInt64(jobs.count)

        for g in 0..<groups {
            let c0 = g * laneN
            let activeLanes = min(laneN, evalWidth - c0)
            var tailVec = SIMD8<Float>.zero
            for k in 0..<laneN {
                let tailOffset = min(n, max(0, Int(startedList[g][k])))
                tailVec[k] = table.tails[tailBase + tailOffset]
            }
            var acc = L.loadWide(tailVec)
            for k in 0..<n {
                acc = L.add(acc, L.loadWide(slots[g * n + k]))
            }
            let final = L.storeWide(acc)
            for k in 0..<activeLanes {
                dst[c0 + k] = min(1.0, abs(final[k]) / area)
            }
        }
        return n
    }

    private static func fillTexels2D<L: OutlineCoverageLanes>(
        _: L.Type,
        set: RowTableSet2D,
        penX: Float,
        tileCol0: Int,
        width w: UInt32,
        height h: UInt32,
        out: inout [UInt8],
        census: inout OutlineFillCensus?
    ) {
        let widthInt = Int(w)
        let heightInt = Int(h)
        let baseOut = out.count
        out.append(contentsOf: repeatElement(0, count: widthInt * heightInt))
        guard widthInt > 0, heightInt > 0 else { return }

        let penLogicalX = penX / 3.0
        let maxColCount = (widthInt + 2) / 3
        var buf0 = [Float](repeating: 0, count: maxColCount)
        var buf1 = [Float](repeating: 0, count: maxColCount)
        var totalIntegrals: UInt64 = 0
        var totalRowPieces: UInt64 = 0
        let colRem = ((tileCol0 % 3) + 3) % 3

        for chIdx in 0..<3 {
            let firstCol = (chIdx - colRem + 3) % 3
            guard firstCol < widthInt else { continue }
            let colCount = (widthInt - 1 - firstCol) / 3 + 1
            let logicalCol0 = floorDiv3(tileCol0 + firstCol)
            let plan = set.channels[chIdx]
            let table0 = set.tables[plan.tableIndex0]
            let ox = plan.offsetX

            if plan.tableIndex1 < 0 {
                for row in 0..<heightInt {
                    if table0.starts[row + 1] == table0.starts[row] { continue }
                    let n = evalRowCoverageCore(
                        L.self,
                        table: table0,
                        row: row,
                        evalWidth: colCount,
                        lxAt: { k in (Float(logicalCol0 + k) + 0.5 - penLogicalX) + ox },
                        into: &buf0,
                        integrals: &totalIntegrals
                    )
                    totalRowPieces += UInt64(n)
                    let rowBase = baseOut + row * widthInt + firstCol
                    for k in 0..<colCount {
                        let norm = buf0[k] * 255.0
                        out[rowBase + k * 3] = UInt8(clamping: Int(norm.rounded(.toNearestOrEven)))
                    }
                }
            } else {
                let table1 = set.tables[plan.tableIndex1]
                let w0 = plan.weight0
                let w1 = plan.weight1
                for row in 0..<heightInt {
                    let has0 = table0.starts[row + 1] != table0.starts[row]
                    let has1 = table1.starts[row + 1] != table1.starts[row]
                    if !has0 && !has1 { continue }
                    if has0 {
                        let n0 = evalRowCoverageCore(
                            L.self,
                            table: table0,
                            row: row,
                            evalWidth: colCount,
                            lxAt: { k in (Float(logicalCol0 + k) + 0.5 - penLogicalX) + ox },
                            into: &buf0,
                            integrals: &totalIntegrals
                        )
                        totalRowPieces += UInt64(n0)
                    } else {
                        for k in 0..<colCount { buf0[k] = 0 }
                    }
                    if has1 {
                        let n1 = evalRowCoverageCore(
                            L.self,
                            table: table1,
                            row: row,
                            evalWidth: colCount,
                            lxAt: { k in (Float(logicalCol0 + k) + 0.5 - penLogicalX) + ox },
                            into: &buf1,
                            integrals: &totalIntegrals
                        )
                        totalRowPieces += UInt64(n1)
                    } else {
                        for k in 0..<colCount { buf1[k] = 0 }
                    }
                    let rowBase = baseOut + row * widthInt + firstCol
                    for k in 0..<colCount {
                        let sum = min(1.0, max(0.0, w0 * buf0[k] + w1 * buf1[k]))
                        let norm = sum * 255.0
                        out[rowBase + k * 3] = UInt8(clamping: Int(norm.rounded(.toNearestOrEven)))
                    }
                }
            }
        }

        if var c = census {
            c.integrals += totalIntegrals
            c.rowPieces += totalRowPieces
            c.texels += UInt64(widthInt * heightInt)
            for i in baseOut..<(baseOut + widthInt * heightInt) {
                let byte = out[i]
                if byte == 0 { c.clear += 1 }
                if byte == 255 { c.solid += 1 }
            }
            census = c
        }
    }

    private static func fillTexels<L: OutlineCoverageLanes>(
        _: L.Type,
        table: RowTable,
        coverage: UInt32,
        penX: Float,
        atX: UInt32,
        width w: UInt32,
        height h: UInt32,
        absolutePenX: Float? = nil,
        out: inout [UInt8],
        census: inout OutlineFillCensus?
    ) {
        let start = out.count
        defer {
            if coverage == COVERAGE_LCD_BGR {
                for i in stride(from: start, to: out.count - 2, by: 3) { out.swapAt(i, i + 2) }
            }
        }
        let spec = CoverageSpec(coverage)
        let pen = absolutePenX ?? (Float(atX) + penX)
        let widthInt = Int(w)
        let heightInt = Int(h)

        if let weights = spec.fir, spec.firVertical {
            let rawRows = heightInt + 4
            var ring = [[Float]](repeating: [Float](repeating: 0, count: widthInt), count: 5)
            var ringHasInk = [Bool](repeating: false, count: 5)
            var integrals: UInt64 = 0
            for rawRow in 0..<rawRows {
                let slot = rawRow % 5
                let n = evalRowCoverage(
                    L.self, table: table, row: rawRow, spec: spec, pen: pen,
                    atX: atX, colStartOffset: 0, evalWidth: widthInt,
                    into: &ring[slot], integrals: &integrals
                )
                ringHasInk[slot] = (n != 0)
                if var c = census {
                    c.rowPieces += UInt64(n)
                    census = c
                }
                guard rawRow >= 4 else { continue }
                let baseOut = out.count
                out.append(contentsOf: repeatElement(0, count: widthInt))
                let s0 = (rawRow - 4) % 5
                let s1 = (rawRow - 3) % 5
                let s2 = (rawRow - 2) % 5
                let s3 = (rawRow - 1) % 5
                let s4 = slot
                if !ringHasInk[s0] && !ringHasInk[s1] && !ringHasInk[s2] && !ringHasInk[s3] && !ringHasInk[s4] {
                    if var c = census {
                        c.texels += UInt64(w)
                        c.clear += UInt64(w)
                        census = c
                    }
                    continue
                }
                let w2 = weights.w2, w1 = weights.w1, w0 = weights.w0
                for col in 0..<widthInt {
                    let sum = w2 * (ring[s0][col] + ring[s4][col])
                        + w1 * (ring[s1][col] + ring[s3][col])
                        + w0 * ring[s2][col]
                    let norm = min(1.0, max(0.0, sum)) * 255.0
                    out[baseOut + col] = UInt8(clamping: Int(norm.rounded(.toNearestOrEven)))
                }
                if var c = census {
                    c.texels += UInt64(w)
                    for col in 0..<widthInt {
                        let b = out[baseOut + col]
                        if b == 0 { c.clear += 1 }
                        if b == 255 { c.solid += 1 }
                    }
                    census = c
                }
            }
            if var c = census {
                c.integrals += integrals
                census = c
            }
            return
        }

        if let weights = spec.fir, spec.firHorizontal {
            let evalWidth = widthInt + 4
            var raw = [Float](repeating: 0, count: evalWidth)
            let w2 = weights.w2, w1 = weights.w1, w0 = weights.w0
            for row in 0..<heightInt {
                let baseOut = out.count
                out.append(contentsOf: repeatElement(0, count: widthInt))
                let a = table.starts[row]
                let b = table.starts[row + 1]
                if b == a {
                    if var c = census {
                        c.texels += UInt64(w)
                        c.clear += UInt64(w)
                        census = c
                    }
                    continue
                }
                var integrals: UInt64 = 0
                let n = evalRowCoverage(
                    L.self, table: table, row: row, spec: spec, pen: pen,
                    atX: atX, colStartOffset: -2, evalWidth: evalWidth,
                    into: &raw, integrals: &integrals
                )
                for col in 0..<widthInt {
                    let sum = w2 * (raw[col] + raw[col + 4])
                        + w1 * (raw[col + 1] + raw[col + 3])
                        + w0 * raw[col + 2]
                    let norm = min(1.0, max(0.0, sum)) * 255.0
                    out[baseOut + col] = UInt8(clamping: Int(norm.rounded(.toNearestOrEven)))
                }
                if var c = census {
                    c.integrals += integrals
                    c.texels += UInt64(w)
                    c.rowPieces += UInt64(n)
                    for col in 0..<widthInt {
                        let byte = out[baseOut + col]
                        if byte == 0 { c.clear += 1 }
                        if byte == 255 { c.solid += 1 }
                    }
                    census = c
                }
            }
            return
        }

        var rowBuf = [Float](repeating: 0, count: widthInt)
        for row in 0..<heightInt {
            let baseOut = out.count
            out.append(contentsOf: repeatElement(0, count: widthInt))
            let a = table.starts[row]
            let b = table.starts[row + 1]
            if b == a {
                if var c = census {
                    c.texels += UInt64(w)
                    c.clear += UInt64(w)
                    census = c
                }
                continue
            }
            var integrals: UInt64 = 0
            let n = evalRowCoverage(
                L.self, table: table, row: row, spec: spec, pen: pen,
                atX: atX, colStartOffset: 0, evalWidth: widthInt,
                into: &rowBuf, integrals: &integrals
            )
            for col in 0..<widthInt {
                let norm = rowBuf[col] * 255.0
                out[baseOut + col] = UInt8(clamping: Int(norm.rounded(.toNearestOrEven)))
            }
            if var c = census {
                c.integrals += integrals
                c.texels += UInt64(w)
                c.rowPieces += UInt64(n)
                for col in 0..<widthInt {
                    let byte = out[baseOut + col]
                    if byte == 0 { c.clear += 1 }
                    if byte == 255 { c.solid += 1 }
                }
                census = c
            }
        }
    }
}

// MARK: - Recorded FillSet Benchmark Harness (rune::text::fill_bench)

public enum OutlineFillLanes: Sendable, Equatable {
    case native
    case portable
    case one
}

#if DEBUG && !os(WASI)
/// One sequence of captures per process, even when several windows submit.
internal final class OutlineFillRecorder: @unchecked Sendable {
    static let process = ProcessInfo.processInfo.environment["RUNE_FILL_RECORD"].map {
        OutlineFillRecorder(directory: URL(fileURLWithPath: $0, isDirectory: true))
    }
    private let directory: URL
    private let lock = NSLock()
    private var next = 0

    init(directory: URL) { self.directory = directory }

    func record(_ set: OutlineFillSet) {
        guard !set.fills.isEmpty, let bytes = set.encode() else { return }
        let number = lock.withLock { defer { next += 1 }; return next }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data(bytes).write(to: directory.appendingPathComponent("fills-\(number).bin"))
        } catch {
            let message = "rune: fill record: \(error)\n"
            FileHandle.standardError.write(Data(message.utf8))
        }
    }
}
#endif

/// Decodable recorded fill workload (`RUNEFIL1`, `rune::text::fill_bench::FillSet`).
public struct OutlineFillSet: Sendable {
    public static let magic: [UInt8] = Array("RUNEFIL1".utf8)
    private static let customMagic = Array("SWFTFIL1".utf8)

    public let store: OutlineStore
    public let fills: [QueuedOutlineFill]

    public init(store: OutlineStore, fills: [QueuedOutlineFill]) {
        self.store = store
        self.fills = fills
    }

    /// Pre-sync Swift recordings could contain untagged FIR5 masks. Select
    /// legacy coverage when reading those locally produced files.
    public static func decode(_ bytes: [UInt8], legacySwiftCoverage: Bool = false) -> OutlineFillSet? {
        guard bytes.count >= magic.count, Array(bytes[0..<magic.count]) == magic else { return nil }
        var pos = magic.count
        func nextU32() -> UInt32? {
            guard pos + 4 <= bytes.count else { return nil }
            let v = UInt32(bytes[pos])
                | (UInt32(bytes[pos + 1]) << 8)
                | (UInt32(bytes[pos + 2]) << 16)
                | (UInt32(bytes[pos + 3]) << 24)
            pos += 4
            return v
        }
        guard let texelCount = nextU32(), texelCount <= (bytes.count - pos) / 16 else { return nil }
        var texels: [SIMD4<UInt32>] = []
        texels.reserveCapacity(Int(texelCount))
        for _ in 0..<texelCount {
            guard let a = nextU32(), let b = nextU32(), let c = nextU32(), let d = nextU32() else { return nil }
            texels.append(SIMD4<UInt32>(a, b, c, d))
        }
        guard let fillCount = nextU32(), fillCount <= (bytes.count - pos) / 44 else { return nil }
        var fills: [QueuedOutlineFill] = []
        fills.reserveCapacity(Int(fillCount))
        for _ in 0..<fillCount {
            guard let x = nextU32(), let y = nextU32(), let w = nextU32(), let h = nextU32(),
                  let record = nextU32(), let hint = nextU32(),
                  let scaleBits = nextU32(), let radiusBits = nextU32(),
                  let pxBits = nextU32(), let pyBits = nextU32(),
                  let coverage = nextU32() else { return nil }
            fills.append(QueuedOutlineFill(
                rect: SIMD4<UInt32>(x, y, w, h),
                fill: OutlineFillParams(
                    record: record,
                    hint: hint,
                    scale: Float(bitPattern: scaleBits),
                    radius: Float(bitPattern: radiusBits),
                    pen: SIMD2<Float>(Float(bitPattern: pxBits), Float(bitPattern: pyBits)),
                    coverage: coverage == 5 && !legacySwiftCoverage ? COVERAGE_LCD_BGR : coverage
                )
            ))
        }
        if bytes[pos...].starts(with: customMagic) {
            pos += customMagic.count
            func channel() -> SIMD4<Float>? {
                guard let x = nextU32(), let y = nextU32(), let z = nextU32(), let w = nextU32() else { return nil }
                return SIMD4(Float(bitPattern: x), Float(bitPattern: y), Float(bitPattern: z), Float(bitPattern: w))
            }
            guard let entries = nextU32(), entries <= fillCount else { return nil }
            for _ in 0..<entries {
                guard let index = nextU32(), index < fillCount, let flags = nextU32(), (1...7).contains(flags)
                else { return nil }
                let item = Int(index)
                if flags & 4 != 0 { fills[item].fill.coverage = 5 }
                if flags & 1 != 0 {
                    let r = fills[item].rect
                    guard let x = nextU32(), let y = nextU32(), let w = nextU32(), let h = nextU32(),
                          x <= r.z, y <= r.w, w <= r.z - x, h <= r.w - y,
                          r.z <= Int.max, r.w <= Int.max else { return nil }
                    fills[item].crop = SIMD4(Int(x), Int(y), Int(w), Int(h))
                }
                if flags & 2 != 0 {
                    guard let red = channel(), let green = channel(), let blue = channel(),
                          let strength = nextU32() else { return nil }
                    fills[item].fill.subpixel2D = OutlineSubpixel2D(
                        red: red, green: green, blue: blue, strength: Float(bitPattern: strength))
                }
            }
        }
        return OutlineFillSet(store: OutlineStore(texels: texels), fills: fills)
    }

    public var masks: Int { fills.count }
    public var texels: UInt64 { fills.reduce(0) { $0 + UInt64($1.rect.z) * UInt64($1.rect.w) } }

    /// Serialize CPU-resident outlines in the same little-endian format used
    /// by Rune's fill benchmark. A retired prefix cannot be recorded.
    public func encode() -> [UInt8]? {
        guard store.hasFullCPUTexels else { return nil }
        let curves = store.usedTexels()
        guard let count = UInt32(exactly: curves.count), let jobs = UInt32(exactly: fills.count) else { return nil }
        var out = Self.magic
        out.reserveCapacity(out.count + 8 + curves.count * 16 + fills.count * 44)
        func word(_ value: UInt32) {
            withUnsafeBytes(of: value.littleEndian) { out.append(contentsOf: $0) }
        }
        word(count)
        for t in curves { word(t.x); word(t.y); word(t.z); word(t.w) }
        word(jobs)
        for job in fills {
            word(job.rect.x); word(job.rect.y); word(job.rect.z); word(job.rect.w)
            let f = job.fill
            word(f.record); word(f.hint); word(f.scale.bitPattern); word(f.radius.bitPattern)
            word(f.pen.x.bitPattern); word(f.pen.y.bitPattern); word(f.isLCDBGR ? 5 : f.coverage)
        }
        // Native tile crops and custom subpixel geometry live after the
        // standard records. Rust readers stop at the declared fill count.
        let custom = fills.indices.filter {
            fills[$0].crop != nil || fills[$0].fill.subpixel2D != .none || fills[$0].fill.coverage == 5
        }
        if !custom.isEmpty {
            out.append(contentsOf: Self.customMagic)
            word(UInt32(custom.count))
            for index in custom {
                let job = fills[index], geometry = job.fill.subpixel2D
                word(UInt32(index))
                let flags: UInt32 = (job.crop != nil ? 1 : 0) | (geometry != .none ? 2 : 0)
                word(job.fill.coverage == 5 ? flags | 4 : flags)
                if let crop = job.crop {
                    for component in 0..<4 {
                        guard let value = UInt32(exactly: crop[component]) else { return nil }
                        word(value)
                    }
                }
                if geometry != .none {
                    for channel in [geometry.red, geometry.green, geometry.blue] {
                        for component in 0..<4 { word(channel[component].bitPattern) }
                    }
                    word(geometry.strength.bitPattern)
                }
            }
        }
        return out
    }

    /// Time grouping and coverage on workers already started, in nanoseconds.
    public func time(threads: Int, lanes: OutlineFillLanes = .native) -> UInt64 {
        let pool = CpuBootPool(threads: max(1, min(threads, fills.count)))
        pool.run(extra: pool.threads - 1) {}
        let start = RuneExecutionContext.uptimeNanoseconds
        let result = pool.fillMasks(fills, store: store, lanes: lanes)
        return withExtendedLifetime(result) { RuneExecutionContext.uptimeNanoseconds &- start }
    }

    public static var isRecording: Bool {
        #if DEBUG && !os(WASI)
        OutlineFillRecorder.process != nil
        #else
        false
        #endif
    }

    public func bytes(lanes: OutlineFillLanes) -> [UInt8] {
        var outs = [[UInt8]](repeating: [], count: fills.count)
        for group in OutlineMaskFiller.shareRows(fills) {
            var groupOuts = [[UInt8]](repeating: [], count: group.count)
            var census: OutlineFillCensus? = nil
            switch lanes {
            case .native, .portable:
                OutlineMaskFiller.fillShared(OutlineF4.self, store: store, fills: fills, group: group, outs: &groupOuts, census: &census)
            case .one:
                OutlineMaskFiller.fillShared(Float.self, store: store, fills: fills, group: group, outs: &groupOuts, census: &census)
            }
            for (gi, fi) in group.enumerated() {
                outs[Int(fi)] = groupOuts[gi]
            }
        }
        return outs.flatMap { $0 }
    }

    public func census() -> OutlineFillCensus {
        var result = OutlineFillCensus()
        for group in OutlineMaskFiller.shareRows(fills) {
            var groupOuts = [[UInt8]](repeating: [], count: group.count)
            var optionalCensus: OutlineFillCensus? = result
            OutlineMaskFiller.fillShared(OutlineF4.self, store: store, fills: fills, group: group, outs: &groupOuts, census: &optionalCensus)
            if let updated = optionalCensus {
                result = updated
            }
        }
        return result
    }
}
