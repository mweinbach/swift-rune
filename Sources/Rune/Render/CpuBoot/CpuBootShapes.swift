import Foundation

/// Prepared segment and triangle rasterizers. Solve conservative scanline
/// bounds in Double, then shade the uncertain edge pixels with the same
/// Float operations and ownership rules as CpuBootShade.boxes.
protocol CpuBootPreparedShape {
    var empty: Bool { get }
    func coverage(_ x: Float, _ y: Float) -> Float
    func row(_ y: Float, _ x0: UInt32, _ x1: UInt32, _ whole: (Float, Float)) -> CpuBootShapeRow
}

struct CpuBootShapeRow {
    let visible: (UInt32, UInt32)
    let inside: (UInt32, UInt32)
    let alpha: Float

    init(_ visible: (UInt32, UInt32), inside: (UInt32, UInt32)? = nil, alpha: Float = 1) {
        self.visible = visible
        self.inside = inside ?? (visible.1, visible.1)
        self.alpha = alpha
    }
}

private struct ScanInterval {
    var low: Double
    var high: Double

    init(_ low: Double, _ high: Double) {
        self.low = low
        self.high = high
    }

    mutating func clampBand(_ k: Double, _ offset: Double, _ minValue: Double, _ maxValue: Double) {
        guard k.isFinite, offset.isFinite, minValue.isFinite, maxValue.isFinite else { return }
        guard k != 0 else {
            if offset < minValue || offset > maxValue { low = .infinity; high = -.infinity }
            return
        }
        let a = (minValue - offset) / k, b = (maxValue - offset) / k
        guard a.isFinite && b.isFinite else { return }
        low = max(low, k > 0 ? a : b)
        high = min(high, k > 0 ? b : a)
    }

    /// Clip to the half-plane k * (x - origin) + offset >= threshold.
    mutating func halfPlane(_ k: Double, origin: Double, offset: Double, threshold: Double) {
        guard k.isFinite, offset.isFinite, threshold.isFinite else { return }
        guard k != 0 else {
            if offset < threshold { low = .infinity; high = -.infinity }
            return
        }
        let cut = (threshold - offset) / k
        guard cut.isFinite else { return }
        if k > 0 { low = max(low, origin + cut) }
        else { high = min(high, origin + cut) }
    }

    /// Inclusive limits on pixel centres to a half-open integer range.
    func centres(_ x0: UInt32, _ x1: UInt32) -> (UInt32, UInt32) {
        guard low <= high else { return (x1, x1) }
        let a = UInt32(max(Double(x0), min(Double(x1), ceil(low - 0.5))))
        let b = UInt32(max(Double(a), min(Double(x1), floor(high - 0.5) + 1)))
        return (a, b)
    }
}

private func finiteFill(_ i: RenderInstance) -> Bool {
    i.fill.x.isFinite && i.fill.y.isFinite && i.fill.z.isFinite && i.fill.w.isFinite
}

struct CpuBootSegment: CpuBootPreparedShape {
    private let a: SIMD2<Float>
    private let width: Float
    private let weight: Float
    private let length: Float
    private let halfLength: Float
    private let direction: SIMD2<Float>
    private let round: Bool
    private let short: Bool
    private let horizontal: Bool
    var empty: Bool { weight == 0 || (short && !round) || !length.isFinite }

    init?(_ i: RenderInstance) {
        guard finiteFill(i), i.radii.x.isFinite, i.radii.y.isFinite, i.radii.z.isFinite,
              i.radii.w.isFinite, i.params.x.isFinite else { return nil }
        a = SIMD2(i.radii.x, i.radii.y)
        let ab = SIMD2(i.radii.z, i.radii.w) - a
        length = hypotf(ab.x, ab.y)
        short = length < 1e-4
        halfLength = length * 0.5
        direction = short ? .zero : ab / length
        horizontal = direction.y == 0 && abs(direction.x) == 1
        width = max(i.params.x, 0.5)
        weight = min(i.params.x * 2, 1)
        round = i.params.z > 0.5
    }

    @inline(__always)
    func coverage(_ x: Float, _ y: Float) -> Float {
        let dx = x - a.x, dy = y - a.y
        let distance: Float
        if short {
            distance = hypotf(dx, dy) - width
        } else {
            let along = dx * direction.x + dy * direction.y
            if round {
                let t = max(0, min(length, along))
                distance = hypotf(dx - direction.x * t, dy - direction.y * t) - width
            } else {
                let qx = abs(along - halfLength) - halfLength
                let qy = abs(direction.x * dy - direction.y * dx) - width
                distance = min(max(qx, qy), 0) + hypotf(max(0, qx), max(0, qy))
            }
        }
        return max(0, min(1, 0.5 - distance)) * weight
    }

    func row(_ y: Float, _ x0: UInt32, _ x1: UInt32, _ whole: (Float, Float)) -> CpuBootShapeRow {
        let skipped = CpuBootShapeRow((x1, x1))
        guard x0 < x1 else { return skipped }
        let ax = Double(a.x), py = Double(y) - Double(a.y)
        let px0 = Double(x0) + 0.5 - ax, px1 = Double(x1) - 0.5 - ax
        let w = Double(width), len = Double(length)
        let pad = 1e-3 + 8e-6 * (max(abs(px0), abs(px1)) + abs(py) + len + w)
        guard pad.isFinite else { return CpuBootShapeRow((x0, x1)) }
        let reach = w + 0.5 + pad, inset = w - 0.5 - pad

        if short {
            let distance = reach * reach - py * py
            guard distance >= 0 else { return skipped }
            let span = sqrt(distance) + 1e-3
            let visible = ScanInterval(ax - span, ax + span).centres(x0, x1)
            let inner = inset * inset - py * py
            guard weight == 1, inset > 0, inner > 0, inner.isFinite else { return .init(visible) }
            let dx = sqrt(inner) - 1e-3
            let solid = ScanInterval(max(Double(whole.0), ax - dx), min(Double(whole.1), ax + dx))
            return .init(visible, inside: solid.centres(visible.0, visible.1))
        }

        if horizontal {
            let across = abs(y - a.y)
            guard Double(across) <= reach else { return skipped }
            let lo = direction.x > 0 ? ax : ax - len
            let hi = direction.x > 0 ? ax + len : ax
            let cap = (round ? reach : 0.5 + pad) + 1e-3
            let visible = ScanInterval(lo - cap, hi + cap).centres(x0, x1)
            let alpha = max(0, min(1, 0.5 - (across - width))) * weight
            guard alpha > 0 else { return .init(visible) }
            let limit = (round ? 0 : max(w - Double(across), 0)) + pad
            let solid = ScanInterval(max(Double(whole.0), lo + limit), min(Double(whole.1), hi - limit))
            return .init(visible, inside: solid.centres(visible.0, visible.1), alpha: alpha)
        }

        let dx = Double(direction.x), dy = Double(direction.y)
        let endPad = round ? reach : 0.5 + pad
        var band = ScanInterval(px0, px1)
        band.clampBand(-dy, dx * py, -reach, reach)
        band.clampBand(dx, dy * py, -endPad, len + endPad)
        let visible = ScanInterval(ax + band.low - 1e-3, ax + band.high + 1e-3).centres(x0, x1)
        let endInset = (round ? 0 : 0.5) + pad
        guard visible.0 < visible.1, weight == 1, inset > 0, endInset * 2 <= len else {
            return .init(visible)
        }
        var solid = ScanInterval(max(Double(visible.0) + 0.5, Double(whole.0)) - ax,
                                 min(Double(visible.1) - 0.5, Double(whole.1)) - ax)
        solid.clampBand(-dy, dx * py, -inset, inset)
        solid.clampBand(dx, dy * py, endInset, len - endInset)
        let inner = ScanInterval(ax + solid.low + 1e-3, ax + solid.high - 1e-3)
        return .init(visible, inside: inner.centres(visible.0, visible.1))
    }
}

private struct PreparedTriangleEdge {
    let a: SIMD2<Float>
    let edge: SIMD2<Float>
    let normal: SIMD2<Float>
    let sign: Float
    let lengthSquared: Float
    let antialiased: Bool
    let low: SIMD2<Float>
    let ordered: SIMD2<Float>
    let positive: Bool
    var empty: Bool { !antialiased && ordered == .zero && !positive }

    init?(_ a: SIMD2<Float>, _ b: SIMD2<Float>, _ c: SIMD2<Float>, antialiased: Bool) {
        self.a = a
        self.antialiased = antialiased
        edge = b - a
        lengthSquared = max(edge.x * edge.x + edge.y * edge.y, 1e-6)
        normal = SIMD2(-edge.y, edge.x) / max(hypotf(edge.x, edge.y), 1e-6)
        sign = (c.x - a.x) * normal.x + (c.y - a.y) * normal.y >= 0 ? 1 : -1
        let swap = a.x > b.x || (a.x == b.x && a.y > b.y)
        low = swap ? b : a
        ordered = (swap ? a : b) - low
        let side = ordered.x * (c.y - low.y) - ordered.y * (c.x - low.x)
        positive = side > 0
        guard normal.x.isFinite, normal.y.isFinite, lengthSquared.isFinite,
              ordered.x.isFinite, ordered.y.isFinite, side.isFinite else { return nil }
    }

    @inline(__always)
    func coverage(_ x: Float, _ y: Float) -> Float {
        if !antialiased {
            let value = ordered.x * (y - low.y) - ordered.y * (x - low.x)
            return (positive ? value >= 0 : value < 0) ? 1 : 0
        }
        let dx = x - a.x, dy = y - a.y
        let d = (dx * normal.x + dy * normal.y) * sign
        if d <= -0.5 { return 0 }
        if d >= 0.5 { return 1 }
        let t = (dx * edge.x + dy * edge.y) / lengthSquared
        if t < 0 || t > 1 { return d < 0 ? 0 : 1 }
        return d + 0.5
    }

    func clamp(_ y: Double, outer: inout ScanInterval, inner: inout ScanInterval) {
        let anchor = antialiased ? a : low
        let ax = Double(anchor.x), dy = y - Double(anchor.y)
        let dx = max(abs(outer.low - ax), abs(outer.high - ax))
        let k: Double, offset: Double, pad: Double
        if antialiased {
            k = Double(normal.x * sign)
            offset = dy * Double(normal.y * sign)
            pad = 0.5 + 1e-3 + 8e-6 * (dx * abs(k) + abs(offset) + 1)
        } else {
            let direction: Double = positive ? 1 : -1
            k = -Double(ordered.y) * direction
            offset = Double(ordered.x) * dy * direction
            pad = 1e-4 + 8e-6 * (dx * abs(k) + abs(offset) + 1)
        }
        outer.halfPlane(k, origin: ax, offset: offset, threshold: -pad)
        if inner.low <= inner.high { inner.halfPlane(k, origin: ax, offset: offset, threshold: pad) }
    }
}

struct CpuBootTriangle: CpuBootPreparedShape {
    private let ab: PreparedTriangleEdge, bc: PreparedTriangleEdge, ca: PreparedTriangleEdge
    var empty: Bool { ab.empty || bc.empty || ca.empty }

    init?(_ i: RenderInstance) {
        let a = SIMD2(i.radii.x, i.radii.y), b = SIMD2(i.radii.z, i.radii.w), c = SIMD2(i.uv.x, i.uv.y)
        let mask = CpuBootShade.triangleMask(i.params.x)
        guard finiteFill(i),
              let ab = PreparedTriangleEdge(a, b, c, antialiased: mask & 1 != 0),
              let bc = PreparedTriangleEdge(b, c, a, antialiased: mask & 2 != 0),
              let ca = PreparedTriangleEdge(c, a, b, antialiased: mask & 4 != 0) else { return nil }
        self.ab = ab
        self.bc = bc
        self.ca = ca
    }

    @inline(__always)
    func coverage(_ x: Float, _ y: Float) -> Float {
        let first = ab.coverage(x, y)
        if first == 0 { return 0 }
        let second = first * bc.coverage(x, y)
        if second == 0 { return 0 }
        return second * ca.coverage(x, y)
    }

    func row(_ y: Float, _ x0: UInt32, _ x1: UInt32, _ whole: (Float, Float)) -> CpuBootShapeRow {
        var outer = ScanInterval(Double(x0) + 0.5, Double(x1) - 0.5)
        var inner = ScanInterval(max(outer.low, Double(whole.0)), min(outer.high, Double(whole.1)))
        ab.clamp(Double(y), outer: &outer, inner: &inner)
        bc.clamp(Double(y), outer: &outer, inner: &inner)
        ca.clamp(Double(y), outer: &outer, inner: &inner)
        guard outer.low <= outer.high else { return .init((x1, x1)) }
        let visible = ScanInterval(outer.low - 1e-3, outer.high + 1e-3).centres(x0, x1)
        let solid = ScanInterval(inner.low + 1e-3, inner.high - 1e-3).centres(visible.0, visible.1)
        return .init(visible, inside: solid)
    }
}
