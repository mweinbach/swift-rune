// crates/rune/examples/gradient_triangle_parity/classify.rs
import Foundation

enum Rejection: String, CaseIterable {
    case notLinear = "not_linear"
    case stopLayout = "stop_layout"
    case degenerateAxis = "degenerate_axis"
    case outOfStopRange = "out_of_stop_range"
    case transparentBand = "transparent_band"
    case sliver = "sliver_or_tip_cull"
    case softEdge = "soft_edge_cut_or_apron"
    case pixelCenter = "cut_on_pixel_center"
    case mixedSeam = "mixed_hard_edge_seam"
}

private typealias DPoint = SIMD2<Double>

private func dot(_ a: DPoint, _ b: DPoint) -> Double { a.x * b.x + a.y * b.y }

private func nearCenter(_ value: Double, _ tolerance: Double) -> Bool {
    let offset = value - 0.5
    return abs(offset - offset.rounded()) < tolerance
}

/// Scan the dominant axis. Long or imprecise segments conservatively fall
/// back to the CPU cuts instead of sampling an unbounded number of pixels.
func hitsPixelCenter(_ p: Point2, _ q: Point2, tolerance: Float) -> Bool {
    guard tolerance.isFinite, tolerance < 0.5 else { return true }
    var a = DPoint(p), b = DPoint(q)
    let len = hypot(b.x - a.x, b.y - a.y)
    guard len.isFinite else { return true }
    guard len > 1e-6 else { return false }
    let tol = Double(tolerance), pad = 0.5 + tol
    if abs(b.y - a.y) <= 1e-6 { return nearCenter(a.y, tol) }
    if abs(b.x - a.x) <= 1e-6 { return nearCenter(a.x, tol) }
    if abs(b.y - a.y) > abs(b.x - a.x) {
        a = DPoint(a.y, a.x)
        b = DPoint(b.y, b.x)
    }
    let lo = floor(min(a.x, b.x) - pad), hi = ceil(max(a.x, b.x) + pad)
    guard hi - lo <= 4096 else { return true }
    let d = b - a, slope = d.y / d.x
    let limit = (min(a.y, b.y) - pad)...(max(a.y, b.y) + pad)
    for i in 0...Int(hi - lo) {
        let x = lo + Double(i) + 0.5
        let y = a.y + (x - a.x) * slope
        guard limit.contains(y) else { continue }
        let center = (y - 0.5).rounded() + 0.5
        if abs((x - a.x) * d.y - (center - a.y) * d.x) * (1 / len) < tol { return true }
    }
    return false
}

/// Inward-facing half-plane. The fan test clips the soft coverage strip by
/// the diagonal and each edge before checking actual pixel centers.
private struct Plane {
    let n: DPoint
    let d: Double

    init(_ normal: DPoint, _ offset: Double) { n = normal; d = offset }

    func distance(_ p: DPoint) -> Double { dot(n, p) + d }

    func clipped(_ polygon: [DPoint]) -> [DPoint] {
        guard polygon.count >= 3, var prev = polygon.last else { return [] }
        var last = distance(prev)
        var result: [DPoint] = []
        for p in polygon {
            let next = distance(p)
            if (last >= 0) != (next >= 0) {
                result.append(prev + (p - prev) * (last / (last - next)))
            }
            if next >= 0 { result.append(p) }
            prev = p
            last = next
        }
        return result
    }

    static func hasPixel(_ rect: [DPoint], bounds: [Plane], clippedBy edges: [Plane]) -> Bool {
        var region = rect
        for edge in edges {
            region = edge.clipped(region)
            guard region.count >= 3 else { return false }
        }
        var lo = DPoint(repeating: .infinity), hi = DPoint(repeating: -.infinity)
        for p in region {
            guard p.x.isFinite, p.y.isFinite else { return true }
            lo = DPoint(min(p.x, lo.x), min(p.y, lo.y))
            hi = DPoint(max(p.x, hi.x), max(p.y, hi.y))
        }
        let x0 = ceil(lo.x - 0.5), x1 = floor(hi.x - 0.5)
        let y0 = ceil(lo.y - 0.5), y1 = floor(hi.y - 0.5)
        guard x0 <= x1, y0 <= y1 else { return false }
        guard (x1 - x0 + 1) * (y1 - y0 + 1) <= 64 else { return true }
        let planes = bounds + edges
        for y in 0...Int(y1 - y0) {
            for x in 0...Int(x1 - x0) {
                let p = DPoint(x0 + Double(x) + 0.5, y0 + Double(y) + 0.5)
                if planes.allSatisfy({ $0.distance(p) >= 0 }) { return true }
            }
        }
        return false
    }
}

extension Ear {
    /// Absolute cut error grows with the dot product and the length of the
    /// original axis. A constant epsilon misses the large-axis fixture.
    func precision(_ ramp: Ramp) -> Float {
        let length = Double(ramp.length)
        guard length.isFinite && length > 0 else { return .infinity }
        let x = Double(max(abs(a.x), abs(b.x), abs(c.x))) + 1 + Double(abs(ramp.start.x))
        let y = Double(max(abs(a.y), abs(b.y), abs(c.y))) + 1 + Double(abs(ramp.start.y))
        let bound = x * Double(abs(ramp.axis.x)) + y * Double(abs(ramp.axis.y))
        let eps = Double(Float.ulpOfOne)
        let error = 4 * eps * bound / length + 8 * eps * length
        return error.isFinite ? max(1e-3, Float(error)) : .infinity
    }

    private func cutHitsCenter(_ ramp: Ramp, _ cut: Float, _ tol: Float) -> Bool {
        if abs(ramp.axis.x) <= 1e-6 || abs(ramp.axis.y) <= 1e-6 {
            let i = abs(ramp.axis.x) <= 1e-6 ? 1 : 0
            return nearCenter(Double(ramp.start[i]) + Double(ramp.axis[i]) * Double(cut), Double(tol))
        }
        var hits: [Point2] = []
        for i in 0..<3 {
            let u = vertices[i], v = vertices[(i + 1) % 3]
            if min(u.t, v.t) < cut && cut < max(u.t, v.t) { hits.append(u.intersection(v, at: cut)) }
        }
        return hits.count != 2 || hitsPixelCenter(hits[0], hits[1], tolerance: tol)
    }

    private func diagonalTouchesApron(_ cut: Float, above: Bool, tol: Double) -> Bool {
        var poly: [ClipVertex] = []
        guard ClipVertex.clip(vertices, into: &poly, at: cut, above: above), poly.count <= 4 else { return true }
        guard poly.count == 4 else { return false }
        let q = poly.map { DPoint($0.p) }
        let delta = q[2] - q[0]
        let length = hypot(delta.x, delta.y)
        guard length.isFinite && length > 1e-6 else { return true }
        let diagonal = DPoint(-delta.y, delta.x) / length
        let s1 = dot(q[1] - q[0], diagonal), s3 = dot(q[3] - q[0], diagonal)
        guard s1 * s3 < 0 else { return true }
        let center = (q[0] + q[1] + q[2] + q[3]) * 0.25
        var triangle: [Plane] = []
        for i in 0..<3 {
            let p = DPoint(vertices[i].p)
            let d = DPoint(vertices[(i + 1) % 3].p) - p
            let len = hypot(d.x, d.y)
            guard len.isFinite && len > 1e-6 else { return true }
            var n = DPoint(-d.y, d.x) / len
            if dot(DPoint(vertices[(i + 2) % 3].p) - p, n) < 0 { n = -n }
            triangle.append(Plane(n, -dot(n, p) + ((vertices[i].aa ? 0.5 : 0) + tol)))
        }
        for i in 0..<4 where poly[i].aa {
            let u = q[i], d = q[(i + 1) % 4] - u
            let len = hypot(d.x, d.y)
            guard len.isFinite && len > 1e-6 else { return true }
            let along = d / len
            var n = DPoint(-along.y, along.x)
            if dot(center - u, n) < 0 { n = -n }
            let h = 0.5 + tol, s0 = -tol, sEnd = len + tol
            let begin = u + s0 * along, end = u + sEnd * along
            let rect = [begin - h * n, end - h * n, end + h * n, begin + h * n]
            let normal = dot(n, u), tangent = dot(along, u)
            let bounds = [Plane(n, -normal + h), Plane(-n, normal + h),
                          Plane(along, -tangent - s0), Plane(-along, tangent + sEnd)]
            func half(_ sign: Double) -> Plane {
                let normal = sign >= 0 ? diagonal : -diagonal
                return Plane(normal, -dot(normal, q[0]) + tol)
            }
            let opposite = half(i < 2 ? s3 : s1)
            if Plane.hasPixel(rect, bounds: bounds, clippedBy: [opposite] + triangle) { return true }
            let own = half(i < 2 ? s1 : s3)
            for j in 0..<3 where !vertices[j].aa {
                let tn = triangle[j].n
                let outside = Plane(-tn, dot(tn, DPoint(vertices[j].p)) + tol)
                var edges = [own, Plane(-n, normal + tol), outside]
                edges += triangle.indices.filter { $0 != j }.map { triangle[$0] }
                if Plane.hasPixel(rect, bounds: bounds, clippedBy: edges) { return true }
            }
        }
        return false
    }

    func rejection(_ ramp: Ramp) -> Rejection? {
        guard minT >= 0, maxT <= 1 else { return .outOfStopRange }
        let inverse = 1 / ramp.lengthSquared
        guard ramp.lengthSquared.isFinite, inverse.isFinite, inverse != 0 else { return .degenerateAxis }
        let area = abs(area2(a, b, c))
        func distance(_ u: Point2, _ v: Point2) -> Float { hypot(u.x - v.x, u.y - v.y) }
        guard area >= 1e-2, min(distance(a, b), distance(b, c), distance(c, a)) >= 1e-3 else { return .sliver }
        for k in ramp.overlapping(minT, maxT) {
            let mid = (ramp.cuts[k] + ramp.cuts[k + 1]) * 0.5
            if ramp.sample(mid).w <= 0.0005 { return .transparentBand }
        }
        let tol = precision(ramp)
        guard tol.isFinite else { return .pixelCenter }
        let dt = tol / ramp.length
        let sorted = vertices.sorted { $0.t < $1.t }
        let lo = sorted[0], mid = sorted[1], hi = sorted[2]
        let interior = ramp.cuts.dropFirst().dropLast()
        var first: Float?, last: Float?
        for cut in interior where cut >= lo.t - dt && cut <= hi.t + dt {
            guard cut > lo.t, cut < hi.t, tol < 0.5 else { return .pixelCenter }
            if first == nil { first = cut }
            last = cut
            guard abs(cut - mid.t) * ramp.length >= max(1e-2, tol) else { return .sliver }
            let tip = cut < mid.t ? lo : hi
            let edge = min(distance(mid.p, tip.p), distance(lo.p, hi.p))
            let short = abs(tip.t - mid.t), span = hi.t - lo.t, d = abs(cut - tip.t)
            guard short > 1e-6, span > 1e-6 else { return .sliver }
            let fraction = d / short
            guard area * fraction * (d / span) >= 1e-2, fraction * edge >= 1e-3 else { return .sliver }
            if cutHitsCenter(ramp, cut, tol) { return .pixelCenter }
        }
        for i in 0..<3 where vertices[i].aa {
            let u = vertices[i], v = vertices[(i + 1) % 3]
            let edge = v.p - u.p
            let length = hypot(edge.x, edge.y)
            guard length > 1e-5 else { return .sliver }
            let n = Point2(-edge.y, edge.x) / length
            let extent = (0.5 + tol) * abs(dot(n, ramp.axis)) / ramp.lengthSquared + dt
            let low = min(u.t, v.t) - extent, high = max(u.t, v.t) + extent
            if interior.contains(where: { low <= $0 && $0 <= high }) { return .softEdge }
        }
        if mask & 7 != 0, let first, let last {
            guard first > mid.t || last < mid.t else { return .softEdge }
            let above = last < mid.t
            if diagonalTouchesApron(above ? last : first, above: above, tol: Double(tol)) { return .softEdge }
        }
        return nil
    }
}
