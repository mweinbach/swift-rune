import Foundation
import RuneMotion

/// CSS Color 4 D65 matrix transforms. Inputs and outputs are linear and may
/// lie outside the destination gamut. The transfer curve is applied separately.
@inlinable public func linearP3ToSrgb(_ rgb: SIMD3<Float>) -> SIMD3<Float> {
    let (r, g, b) = (rgb.x, rgb.y, rgb.z)
    return SIMD3(
        1.224_940_2 * r - 0.224_940_18 * g,
        -0.042_056_955 * r + 1.042_057 * g,
        -0.019_637_555 * r - 0.078_636_05 * g + 1.098_273_6 * b
    )
}

@inlinable public func linearSrgbToP3(_ rgb: SIMD3<Float>) -> SIMD3<Float> {
    let (r, g, b) = (rgb.x, rgb.y, rgb.z)
    return SIMD3(
        0.822_461_96 * r + 0.177_538_04 * g,
        0.033_194_2 * r + 0.966_805_8 * g,
        0.017_082_63 * r + 0.072_397_44 * g + 0.910_519_9 * b
    )
}

@inlinable public func linearBt2020ToSrgb(_ rgb: SIMD3<Float>) -> SIMD3<Float> {
    let (r, g, b) = (rgb.x, rgb.y, rgb.z)
    return SIMD3(
        1.660_491 * r - 0.587_641_1 * g - 0.072_849_86 * b,
        -0.124_550_48 * r + 1.132_899_9 * g - 0.008_349_422 * b,
        -0.018_150_764 * r - 0.100_578_9 * g + 1.118_729_7 * b
    )
}

@inlinable public func linearSrgbToBt2020(_ rgb: SIMD3<Float>) -> SIMD3<Float> {
    let (r, g, b) = (rgb.x, rgb.y, rgb.z)
    return SIMD3(
        0.627_403_9 * r + 0.329_283_03 * g + 0.043_313_067 * b,
        0.069_097_29 * r + 0.919_540_4 * g + 0.011_362_315 * b,
        0.016_391_44 * r + 0.088_013_31 * g + 0.895_595_25 * b
    )
}

private typealias Triple = SIMD3<Float>

private func unitColorChannel(_ c: Float) -> Float {
    c.isNaN ? 0 : min(max(c, 0), 1)
}

private func clampedRGB(_ v: Triple) -> Triple {
    Triple(unitColorChannel(v.x), unitColorChannel(v.y), unitColorChannel(v.z))
}

private func rgbFromOKLab(_ lab: Triple) -> Triple {
    let (r, g, b) = MotionColor.oklabToLinear(L: lab.x, a: lab.y, b: lab.z)
    return Triple(r, g, b)
}

private func labFromRGB(_ rgb: Triple) -> Triple {
    let (l, a, b) = MotionColor.linearToOKLab(r: rgb.x, g: rgb.y, b: rgb.z)
    return Triple(l, a, b)
}

private enum MappingGamut {
    case srgb, displayP3

    func contains(_ rgb: Triple, tolerance: Float = 0) -> Bool {
        let x = self == .srgb ? rgb : linearSrgbToP3(rgb)
        let unit = (-tolerance)...(1 + tolerance)
        return unit.contains(x.x) && unit.contains(x.y) && unit.contains(x.z)
    }

    func clip(_ rgb: Triple) -> Triple {
        switch self {
        case .srgb: return clampedRGB(rgb)
        case .displayP3: return linearP3ToSrgb(clampedRGB(linearSrgbToP3(rgb)))
        }
    }

    private func error(_ clipped: Triple, _ lab: Triple) -> Float {
        let d = labFromRGB(clipped) - lab
        return (d.x * d.x + d.y * d.y + d.z * d.z).squareRoot()
    }

    /// CSS Color 4 §13.2 local-MINDE. Limit chroma to one, safely above
    /// both destination gamuts. This bounds the search to 14 iterations
    /// and avoids overflow of the cubic OKLab transform.
    func project(_ lab: Triple, source: Triple? = nil) -> Triple {
        let (l, a, b) = (lab.x, lab.y, lab.z)
        if l.isNaN || l <= 0 { return .zero }
        if l >= 1 { return Triple(repeating: 1) }
        let neutral = Triple(repeating: l * l * l)
        let scale = max(abs(a), abs(b))
        guard a.isFinite, b.isFinite, scale > 0 else { return neutral }
        let x = a / scale, y = b / scale
        let norm = (x * x + y * y).squareRoot()
        let hue = SIMD2(x / norm, y / norm)
        let chroma = scale * norm
        let jnd: Float = 0.02, epsilon: Float = 0.0001
        if chroma <= 1 {
            let rgb = source ?? rgbFromOKLab(lab)
            if contains(rgb) { return rgb }
            let clipped = clip(rgb)
            if error(clipped, lab) < jnd { return clipped }
        }
        var low: Float = 0, high = min(chroma, 1)
        var lowInGamut = true
        var best = neutral
        while high - low > epsilon {
            let mid = (low + high) * 0.5
            let candidate = Triple(l, hue.x * mid, hue.y * mid)
            let rgb = rgbFromOKLab(candidate)
            if lowInGamut, contains(rgb) {
                low = mid
                best = rgb
                continue
            }
            let clipped = clip(rgb)
            let distance = error(clipped, candidate)
            if distance < jnd {
                best = clipped
                if jnd - distance < epsilon { return best }
                lowInGamut = false
                low = mid
            } else {
                high = mid
            }
        }
        return best
    }

    func map(_ color: Color) -> Color {
        let source = Triple(color.r, color.g, color.b)
        // Display P3 primaries can drift by one ULP on a matrix round trip.
        if contains(source, tolerance: self == .displayP3 ? 1e-6 : 0) { return color }
        let mapped: Triple
        if color.r.isFinite, color.g.isFinite, color.b.isFinite {
            let lab = labFromRGB(source)
            mapped = lab.x.isNaN ? clampedRGB(source) : project(lab, source: source)
        } else {
            mapped = clampedRGB(source)
        }
        return Color(r: mapped.x, g: mapped.y, b: mapped.z, a: color.a)
    }
}

public extension Color {
    /// Mix in premultiplied linear RGB. Fading toward transparent retains hue.
    @inlinable func mixPremul(with other: Color, t: Float) -> Color {
        if t <= 0 { return self }
        if t >= 1 { return other }
        let alpha = a + (other.a - a) * t
        if alpha <= 1e-6 { return .transparent }
        let from = SIMD3(r, g, b) * a
        let to = SIMD3(other.r, other.g, other.b) * other.a
        let rgb = (from + (to - from) * t) / alpha
        return Color(r: rgb.x, g: rgb.y, b: rgb.z, a: alpha)
    }

    /// Reduce chroma perceptually in sRGB. Values in gamut are returned exactly.
    func mapGamutSrgb() -> Color { MappingGamut.srgb.map(self) }

    /// Map into Display P3 and return extended linear sRGB with unchanged alpha.
    func mapGamutP3() -> Color { MappingGamut.displayP3.map(self) }

    static func fromOKLabMapped(_ lab: [Float]) -> Color {
        guard lab.count >= 3 else { return .transparent }
        let rgb = MappingGamut.srgb.project(Triple(lab[0], lab[1], lab[2]))
        return Color(r: rgb.x, g: rgb.y, b: rgb.z, a: lab.count >= 4 ? unitColorChannel(lab[3]) : 1)
    }

    static func oklchaMapped(_ l: Float, _ c: Float, _ hueDegrees: Float, _ alpha: Float) -> Color {
        let chroma = (c > 0 && hueDegrees.isFinite) ? min(c, 1) : 0
        let rad = chroma > 0 ? hueDegrees * (.pi / 180.0) : 0
        let rgb = MappingGamut.srgb.project(Triple(l, chroma * cosf(rad), chroma * sinf(rad)))
        return Color(r: rgb.x, g: rgb.y, b: rgb.z, a: unitColorChannel(alpha))
    }

    static func oklchMapped(_ l: Float, _ c: Float, _ hueDegrees: Float) -> Color {
        oklchaMapped(l, c, hueDegrees, 1)
    }
}

public func oklchMapped(_ l: Float, _ c: Float, _ hueDegrees: Float) -> Color {
    Color.oklchMapped(l, c, hueDegrees)
}

public func oklchaMapped(_ l: Float, _ c: Float, _ hueDegrees: Float, _ alpha: Float) -> Color {
    Color.oklchaMapped(l, c, hueDegrees, alpha)
}
