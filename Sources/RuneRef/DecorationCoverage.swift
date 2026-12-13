import Foundation

public extension Primitive {
    /// One patterned text line. The same draw kind represents dashed borders
    /// when the fourth pattern lane is zero.
    static func styledLine(rect: SIMD4<Float>, color: SIMD4<Float>, thickness: Float,
                           pattern: SIMD4<Float>, clip: SIMD4<Float>) -> Self {
        Self(rect: rect, fill: color, params: [thickness, Float(PrimitiveKind.dashedRing.rawValue), 0, 1],
             uv: pattern, clip: clip)
    }
}

/// Analytic coverage of a dotted, dashed or wavy text line in one device-space quad.
/// Pattern lanes hold the period, dash length or amplitude, phase, and mode.
public func decorationLineCoverage(
    local: SIMD2<Float>, size: SIMD2<Float>, thickness: Float, pattern: SIMD4<Float>
) -> Float {
    guard thickness > 0, size.x > 0, size.y > 0 else { return 0 }
    @inline(__always) func unit(_ v: Float) -> Float { min(1, max(0, v)) }
    let xCoverage = unit(min(size.x, local.x + 0.5) - max(0, local.x - 0.5))
    if xCoverage <= 0 { return 0 }
    let period = max(1, pattern.x)
    let x = local.x + pattern.z
    var y = local.y - size.y * 0.5
    let half = thickness * 0.5
    let radius = max(half, 0.5)
    let weight = min(1, thickness) * xCoverage
    if pattern.w < 1.5 {
        let dx = x - (floorf(x / period) + 0.5) * period
        return unit(0.5 - (sqrtf(dx * dx + y * y) - radius)) * weight
    }
    if pattern.w < 2.5 {
        let dash = min(period, max(0, pattern.y))
        let yCoverage = unit(min(half, y + 0.5) - max(-half, y - 0.5))
        if dash >= period { return xCoverage * yCoverage }
        let d = dash * 0.5
        let at = x - d
        let center = at - period * floorf(at / period + 0.5)
        return unit(min(d, center + 0.5) - max(-d, center - 0.5)) * xCoverage * yCoverage
    }

    // Reflect to the first quarter-period. The closest point can lie on
    // the preceding lobe, so include its midpoint among the initial probes.
    let amplitude = max(0, pattern.y)
    let halfPeriod = period * 0.5
    let quarter = period * 0.25
    let k = (OracleMath.pi * 2) / period
    var u = x - period * floorf(x / period)
    if u >= halfPeriod { u -= halfPeriod; y = -y }
    if u > quarter { u = halfPeriod - u }
    let mid = quarter * 0.5, peak = amplitude * 0.70710678
    var t: Float = 0
    var best = u * u + y * y
    @inline(__always) func probe(_ x: Float, _ height: Float) {
        let dx = x - u, dy = height - y
        let d = dx * dx + dy * dy
        if d < best { best = d; t = x }
    }
    probe(mid, peak)
    probe(quarter, amplitude)
    probe(-mid, -peak)
    for _ in 0..<2 {
        let (s, c) = OracleMath.sinCos(k * t)
        let f = amplitude * s - y
        let derivative = amplitude * k * c
        let step = ((t - u) + f * derivative) / (1 + derivative * derivative)
        t = min(quarter, max(-quarter, t - step))
    }
    let dx = t - u, dy = amplitude * OracleMath.sinCos(k * t).sin - y
    let distance = sqrtf(dx * dx + dy * dy)
    return unit(0.5 - (distance - radius)) * weight
}
