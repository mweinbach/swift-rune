import RuneMotion

/// Convex clip contours are normalized to positive signed area. Use Double
/// for intersections so very shallow angles don't eat a whole edge.
struct VectorClipRing: Sendable {
    private let points: [Vec2]
    private static let epsilon = 1e-5

    private static func cross(_ a: Vec2, _ b: Vec2, _ c: Vec2) -> Double {
        let x = Double(b.x) - Double(a.x), y = Double(b.y) - Double(a.y)
        return x * (Double(c.y) - Double(a.y)) - y * (Double(c.x) - Double(a.x))
    }

    static func distanceSquared(_ a: Vec2, _ b: Vec2) -> Float {
        let x = a.x - b.x, y = a.y - b.y
        return x * x + y * y
    }

    init?(_ path: Path, _ transform: Affine2) {
        guard transform.isFinite, let subpath = path.subpaths.first(where: { $0.points.count >= 3 }) else { return nil }
        var ring = [Vec2]()
        ring.reserveCapacity(subpath.points.count)
        for p in subpath.points {
            let point = transform.transformPoint(p)
            guard point.x.isFinite, point.y.isFinite else { return nil }
            if let last = ring.last, Self.distanceSquared(last, point) <= 1e-10 { continue }
            ring.append(point)
        }
        while ring.count > 2 && Self.distanceSquared(ring[0], ring[ring.count - 1]) <= 1e-10 { ring.removeLast() }
        let n = ring.count
        guard n >= 3 else { return nil }
        var area = 0.0
        for i in 0..<n {
            let a = ring[i], b = ring[(i + 1) % n]
            area += Double(a.x) * Double(b.y) - Double(b.x) * Double(a.y)
        }
        guard area.isFinite, abs(area) > 1e-6 else { return nil }
        if area < 0 { ring.reverse() }
        for i in 0..<n {
            if Self.cross(ring[i], ring[(i + 1) % n], ring[(i + 2) % n]) < -1e-3 { return nil }
        }
        points = ring
    }

    func polygon(_ input: [Vec2]) -> [Vec2] {
        var poly = input, out = [Vec2]()
        for i in points.indices {
            guard poly.count >= 3, var previous = poly.last else { return [] }
            let a = points[i], b = points[(i + 1) % points.count]
            out.removeAll(keepingCapacity: true)
            out.reserveCapacity(poly.count + 2)
            var distance = Self.cross(a, b, previous)
            for current in poly {
                let d = Self.cross(a, b, current)
                let inside = d >= -Self.epsilon
                if inside != (distance >= -Self.epsilon), abs(distance - d) > 1e-12 {
                    let t = Float(min(1, max(0, distance / (distance - d))))
                    out.append(previous.lerp(current, t))
                }
                if inside { out.append(current) }
                previous = current
                distance = d
            }
            swap(&poly, &out)
        }
        return poly.count >= 3 ? poly : []
    }

    func segment(_ start: Vec2, _ end: Vec2) -> (Vec2, Vec2)? {
        var lo = 0.0, hi = 1.0
        for i in points.indices {
            let a = points[i], b = points[(i + 1) % points.count]
            let d = Self.cross(a, b, start)
            let delta = Self.cross(a, b, end) - d
            if abs(delta) <= 1e-12 {
                if d < -Self.epsilon { return nil }
                continue
            }
            let t = -d / delta
            if delta > 0 { lo = max(lo, t) } else { hi = min(hi, t) }
            if lo > hi + 1e-9 { return nil }
        }
        let u = Float(min(1, max(0, lo))), v = Float(min(1, max(0, hi)))
        guard v > u + 1e-6 else { return nil }
        return (start.lerp(end, u), start.lerp(end, v))
    }
}
