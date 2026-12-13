import Foundation

// Scalar approximations adapted from libm 0.2.16 (e_powf.c, e_expf.c,
// s_atanf.c, e_atan2f.c, k_sinf.c, k_cosf.c and e_rem_pio2f.c in FreeBSD
// msun). Conversion to float by Ian Lance Taylor, Cygnus Support.
// Trigonometric kernels optimized by Bruce D. Evans.
//
// Copyright (C) 1993 by Sun Microsystems, Inc. All rights reserved.
// Developed at SunPro, a Sun Microsystems, Inc. business.
// Permission to use, copy, modify, and distribute this
// software is freely granted, provided that this notice
// is preserved.

/// The CPU oracle needs the same rounding at each intermediate step as
/// the pinned Rust math library. Tiny differences can change a byte after
/// mask coverage, blending and sRGB conversion.
enum OracleMath {
    // Swift Float.pi is rounded down. Rust f32::consts::PI uses nearest.
    static let pi = Float(Double.pi)

    /// exp(x) for a nonpositive Gaussian exponent.
    static func falloff(_ x: Float) -> Float {
        guard x > -103.972084 else { return x.isNaN ? x : 0 }
        if x >= -0x1p-13 { return 1 + x }
        // Reduce by k * ln(2). Keep both pieces through reconstruction.
        let k: Float
        if x < Float(bitPattern: 0xbf85_1592) {
            k = (x * 1.4426950216 - 0.5).rounded(.towardZero)
        } else {
            k = x < -0.3465735903 ? -1 : 0
        }
        let high = x - k * 0.69314575195
        let low = k * 0.0000014286067653
        let r = high - low
        let square = r * r
        let c = r - square * (0.16666625440 - square * 0.0027667332906)
        let value = 1 + (r * c / (2 - c) - low + high)
        return k == 0 ? value : scaled(value, by: Int(k))
    }

    /// atan2 for the positive components of a corner's radius vector.
    static func cornerAngle(_ y: Float, _ x: Float) -> Float {
        if x != 1 && y.bitPattern > x.bitPattern + (26 << 23) { return pi * 0.5 }
        let t = y / x
        if t < 0x1p-12 { return t }
        // Reduce around 0, 1/2, 1, 3/2 or the vertical axis.
        let r: Float, high: Float, low: Float
        switch t {
        case ..<0.4375:
            r = t
            high = 0
            low = 0
        case ..<0.6875:
            r = (2 * t - 1) / (2 + t)
            high = 0.46364760399
            low = 5.0121582440e-9
        case ..<1.1875:
            r = (t - 1) / (t + 1)
            high = 0.78539812565
            low = 3.7748947079e-8
        case ..<2.4375:
            r = (t - 1.5) / (1 + 1.5 * t)
            high = 0.98279368877
            low = 3.4473217170e-8
        case ..<0x1p26:
            r = -1 / t
            high = 1.5707962513
            low = 7.5497894159e-8
        default:
            return 1.5707962513
        }
        let z = r * r
        let w = z * z
        let odd = z * (0.33333328366 + w * (0.14253635705 + w * 0.061687607318))
        let even = w * (-0.19999158382 - w * 0.10648017377)
        let tail = r * (odd + even)
        return high == 0 ? r - tail : high - ((tail - low) - r)
    }

    /// x^y for an sRGB channel or glyph coverage. The high and low parts
    /// retain libm's rounding through log2(x) * y and exp2 reconstruction.
    static func unitPower(_ x: Float, _ y: Float) -> Float {
        if y == 0 || x == 1 { return 1 }
        if y == 1 { return x }
        if y == 2 { return x * x }
        if y == 0.5 { return x.squareRoot() }
        guard x >= 0, x <= 1, y > 0 else { return powf(x, y) }
        if x == 0 || y.isInfinite { return 0 }

        @inline(__always)
        func head(_ f: Float) -> Float { Float(bitPattern: f.bitPattern & 0xffff_f000) }

        let logHigh: Float, logLow: Float
        if y > 0x1p27 {
            // Only bases very close to one can survive this exponent.
            guard x.bitPattern >= 0x3f7f_fff8 else { return 0 }
            let d = x - 1
            let w = (d * d) * (0.5 - d * (0.333333333333 - d * 0.25))
            let u = d * 1.4426879883
            let v = d * 7.0526075433e-6 - w * 1.4426950216
            logHigh = head(u + v)
            logLow = v - (logHigh - u)
        } else {
            // Normalize around one or one and a half.
            var n = x.exponent
            var a = x.significand
            let fraction = a.significandBitPattern
            let offset = fraction > 0x1c_c471 && fraction < 0x5d_b3d7
            if fraction >= 0x5d_b3d7 {
                a *= 0.5
                n += 1
            }
            let center: Float = offset ? 1.5 : 1
            let diff = a - center
            let reciprocal = 1 / (a + center)
            let s = diff * reciprocal
            let sh = head(s)
            let sumBits = ((a.bitPattern >> 1) & 0xffff_f000) | 0x2000_0000
            let sumHigh = Float(bitPattern: sumBits + (offset ? 0x0060_0000 : 0x0040_0000))
            let sumLow = a - (sumHigh - center)
            let sl = reciprocal * ((diff - sh * sumHigh) - sh * sumLow)
            let square = s * s
            var p = 0.23066075146 + square * 0.20697501302
            p = 0.27272811532 + square * p
            p = 0.33333334327 + square * p
            p = 0.42857143283 + square * p
            p = 0.60000002384 + square * p
            let r = square * square * p + sl * (sh + s)
            let th = head(3 + sh * sh + r)
            let tl = r - ((th - 3) - sh * sh)
            let u = sh * th
            let v = sl * th + tl * s
            let ph = head(u + v)
            let pl = v - (ph - u)
            let zh = 0.9619140625 * ph
            let zl = -0.00011736857402 * ph + pl * 0.96179670095 + (offset ? 1.56322085e-6 : 0)
            let shift: Float = offset ? 0.584960938 : 0
            logHigh = head(zh + zl + shift + Float(n))
            logLow = zl - (((logHigh - Float(n)) - shift) - zh)
        }

        let yh = head(y)
        let low = (y - yh) * logHigh + y * logLow
        var high = yh * logHigh
        let exponent = low + high
        if exponent < -150 || (exponent == -150 && low <= exponent - high) { return 0 }
        let n = abs(exponent) > 0.5 ? exponent.rounded() : 0
        high -= n
        let t = Float(bitPattern: (low + high).bitPattern & 0xffff_8000)
        let u = t * 0.693145752
        let v = (low - (t - high)) * 0.69314718246 + t * 1.42860654e-6
        let z = u + v
        let w = v - (z - u)
        let square = z * z
        var p = -1.6533901999e-6 + square * 4.1381369442e-8
        p = 6.6137559770e-5 + square * p
        p = -0.002777777845 + square * p
        p = 0.16666667163 + square * p
        let d = z - square * p
        let r = (z * d) / (d - 2) - (w + z * w)
        return scaled(1 - (r - z), by: Int(n))
    }

    /// Keep the scale factor normal so a subnormal result rounds once.
    private static func scaled(_ value: Float, by exponent: Int) -> Float {
        let shift = exponent < -126 ? 24 : 0
        let scale = Float(sign: .plus, exponent: exponent + shift, significand: 1)
        return (shift == 0 ? value : value * 0x1p-24) * scale
    }

    /// Reduce angles to +/- pi/4 and evaluate both polynomials at the
    /// same remainder. A one-ulp change can shift a glyph sample.
    static func sinCos(_ angle: Float) -> (sin: Float, cos: Float) {
        let a = abs(angle)
        if a < 0x1p-12 { return (angle, 1) }
        guard a.isFinite else { return (.nan, .nan) }
        let quadrant: Int, x: Double
        if a.bitPattern < 0x4dc9_0fdb {
            let n = (Double(a) * (2 / Double.pi)).rounded(.toNearestOrEven)
            quadrant = Int(n) & 3
            if a.bitPattern <= 0x40e2_31d5 {
                x = Double(a) - n * (Double.pi / 2)
            } else {
                x = Double(a) - n * 1.57079631090164184570 - n * 1.58932547735281966916e-8
            }
        } else {
            (quadrant, x) = reduceLargeAngle(a)
        }
        let z = x * x
        let w = z * z
        let s = z * x
        let sineTail = -0.000198393348360966317347 + z * 0.0000027183114939898219064
        let cosineTail = -0.00138867637746099294692 + z * 0.0000243904487962774090654
        let sin = Float((x + s * (-0.166666666416265235595 + z * 0.0083333293858894631756)) + s * w * sineTail)
        let cos = Float((1 - z * 0.499999997251031003120 + w * 0.0416666233237390631894) + w * z * cosineTail)
        let signed: Float = angle < 0 ? -1 : 1
        switch quadrant {
        case 0: return (signed * sin, cos)
        case 1: return (signed * cos, -sin)
        case 2: return (-signed * sin, -cos)
        default: return (-signed * cos, sin)
        }
    }

    /// For very large rotations, a Double quotient would lose the quadrant.
    /// Multiply the 24-bit mantissa by the first 192 fractional bits of 2/pi.
    private static func reduceLargeAngle(_ a: Float) -> (Int, Double) {
        let twoOverPi: [UInt64] = [0xdb62_9599_3c43_9041, 0xfc27_57d1_f534_ddc0, 0xa2f9_836e_4e44_1529]
        let mantissa = UInt64(a.significandBitPattern | 0x0080_0000)
        var product = [UInt64]()
        var carry: UInt64 = 0
        for limb in twoOverPi {
            let (hi, lo) = mantissa.multipliedFullWidth(by: limb)
            let (word, overflow) = lo.addingReportingOverflow(carry)
            product.append(word)
            carry = hi + (overflow ? 1 : 0)
        }
        product.append(carry)
        func bits(at offset: Int) -> UInt64 {
            let index = offset / 64
            let shift = offset % 64
            return (product[index] >> shift) | (product[index + 1] << (64 - shift))
        }
        let point = 192 + 23 - a.exponent
        let fraction = Int64(bitPattern: bits(at: point - 64))
        let whole = Int(bits(at: point) & 3)
        return ((whole + (fraction < 0 ? 1 : 0)) & 3, Double(fraction) * 0x1p-64 * (Double.pi / 2))
    }
}
