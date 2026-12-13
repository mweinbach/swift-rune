import RuneMotion

/// Preserves the original float predicates, candidate order and edge masks.
/// The convex shortcut requires a single winding and a rounding margin.
/// Other rings use linked indices so clipping one ear never shifts the tail.
struct SimpleRing {
    typealias Triangle = ShapeTriangulate.Triangle
    private struct Link {
        var previous: UInt32
        var next: UInt32
    }
    private struct Projection {
        var x: Float
        var index: UInt32
    }

    private let points: [Vec2]
    private let sign: Double
    private let safe: Bool
    private let dx: Double
    private let dy: Double

    init(_ points: [Vec2]) {
        self.points = points
        var minX = Float.infinity, maxX = -Float.infinity
        var minY = Float.infinity, maxY = -Float.infinity
        var area: Float = 0
        var bounded = true
        for i in points.indices {
            let a = points[i], b = points[i + 1 == points.count ? 0 : i + 1]
            area += a.x * b.y - b.x * a.y
            if abs(a.x) <= 1e14 && abs(a.y) <= 1e14 {
                minX = min(a.x, minX); maxX = max(a.x, maxX)
                minY = min(a.y, minY); maxY = max(a.y, maxY)
            } else { bounded = false }
        }
        sign = area > 0 ? 1 : -1
        safe = bounded && area.isFinite && area != 0
        dx = Double(maxX) - Double(minX)
        dy = Double(maxY) - Double(minY)
    }

    func triangles() -> [Triangle] {
        let count = points.count
        if safe && strictlyConvex() {
            var result: [Triangle] = []
            result.reserveCapacity(count - 2)
            result.append(([count - 1, 0, 1], 3))
            for k in 1..<(count - 3) { result.append(([count - 1, k, k + 1], 2)) }
            result.append(([count - 3, count - 2, count - 1], 3))
            return result
        }
        // Swift allocates small scratch buffers on the stack and falls back to
        // the heap for large rings. Only well-conditioned rings use the index.
        let indexed = safe && count >= 20
        return withUnsafeTemporaryAllocation(of: Link.self, capacity: count) { links in
            withUnsafeTemporaryAllocation(of: Projection.self, capacity: indexed ? count : 0) { projected in
                clip(links: links, projected: projected)
            }
        }
    }

    private func strictlyConvex() -> Bool {
        func less(_ a: Vec2, _ b: Vec2) -> Bool { a.x < b.x || (a.x == b.x && a.y < b.y) }
        let n = points.count
        var minima = 0
        for i in points.indices {
            let a = points[i == 0 ? n - 1 : i - 1], b = points[i], c = points[i == n - 1 ? 0 : i + 1]
            let u = (Double(b.x) - Double(a.x)) * (Double(c.y) - Double(a.y))
            let v = (Double(b.y) - Double(a.y)) * (Double(c.x) - Double(a.x))
            let roundoff = 8 * Double.ulpOfOne * (abs(u) + abs(v)) + 1e-200
            if sign * (u - v) <= roundoff { return false }
            if less(b, a) && less(b, c) {
                minima += 1
                if minima > 1 { return false }
            }
        }
        guard minima == 1 else { return false }
        let a = points[n - 1]
        for k in 0..<(n - 3) {
            let b = points[k], c = points[k + 1]
            if cross(a, b, c) <= 0 { return false }
            let error = errorBound(abs(Double(a.x) - Double(c.x)), abs(Double(a.y) - Double(c.y)))
            if -sign * StrokeExpansion.area(c, a, points[k + 2]) <= error { return false }
            if k + 2 != n - 2 && -sign * StrokeExpansion.area(c, a, points[n - 2]) <= error { return false }
        }
        return true
    }

    @inline(__always)
    private func errorBound(_ w: Double, _ h: Double) -> Double {
        8 * Double(Float.ulpOfOne) * (w * dy + h * dx) + 1e-24
    }

    @inline(__always)
    private func cross(_ a: Vec2, _ b: Vec2, _ c: Vec2) -> Float {
        let area = (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
        return sign > 0 ? area : -area
    }

    @inline(__always)
    private func inEar(_ a: Vec2, _ b: Vec2, _ c: Vec2, _ p: Vec2) -> Bool {
        cross(a, b, p) >= 0 && cross(b, c, p) >= 0 && cross(c, a, p) >= 0
    }

    private func triangle(_ a: Int, _ b: Int, _ c: Int) -> Triangle {
        func boundary(_ lhs: Int, _ rhs: Int) -> Bool {
            let distance = abs(lhs - rhs)
            return distance == 1 || distance == points.count - 1
        }
        var mask: UInt8 = 0
        if boundary(a, b) { mask |= 1 }
        if boundary(b, c) { mask |= 2 }
        if boundary(c, a) { mask |= 4 }
        return ([a, b, c], mask)
    }

    private func clip(links: UnsafeMutableBufferPointer<Link>, projected: UnsafeMutableBufferPointer<Projection>) -> [Triangle] {
        let n = points.count
        let indexed = !projected.isEmpty
        for i in points.indices {
            links[i] = Link(previous: UInt32(i == 0 ? n - 1 : i - 1), next: UInt32(i + 1 == n ? 0 : i + 1))
            if indexed { projected[i] = Projection(x: points[i].x, index: UInt32(i)) }
        }
        if indexed {
            var xs = projected
            xs.sort { $0.x < $1.x }
        }
        var count = n, length = projected.count, head = 0, current = 0, misses = 0
        var result: [Triangle] = []
        result.reserveCapacity(n - 2)

        func emptyEar(_ i: Int, _ j: Int, _ k: Int) -> Bool {
            let a = points[i], b = points[j], c = points[k]
            if !indexed {
                var cursor = Int(links[k].next)
                while cursor != i {
                    if inEar(a, b, c, points[cursor]) { return false }
                    cursor = Int(links[cursor].next)
                }
                return true
            }
            let x0 = Double(min(a.x, b.x, c.x)), x1 = Double(max(a.x, b.x, c.x))
            let y0 = Double(min(a.y, b.y, c.y)), y1 = Double(max(a.y, b.y, c.y))
            let w = x1 - x0, h = y1 - y0
            let area = sign * StrokeExpansion.area(a, b, c) - 8 * Double.ulpOfOne * w * h - 1e-300
            var lo = 0, hi = length
            var bottom = -Double.infinity, top = Double.infinity
            if area > 0 {
                let multiplier = 2 * errorBound(w, h) / area
                let px = multiplier * w, py = multiplier * h
                if px.isFinite && py.isFinite {
                    bottom = y0 - py; top = y1 + py
                    if px < dx {
                        func boundary(_ start: Int, _ end: Int, _ before: (Double) -> Bool) -> Int {
                            var start = start, end = end
                            while start < end {
                                let mid = start + (end - start) / 2
                                if before(Double(projected[mid].x)) { start = mid + 1 } else { end = mid }
                            }
                            return start
                        }
                        lo = boundary(0, length) { $0 < x0 - px }
                        hi = boundary(lo, length) { $0 <= x1 + px }
                    }
                }
            }
            for position in lo..<hi {
                let p = Int(projected[position].index)
                guard p != i, p != j, p != k, links[p].next != .max else { continue }
                let y = Double(points[p].y)
                if y >= bottom && y <= top && inEar(a, b, c, points[p]) { return false }
            }
            return true
        }

        while count > 3 {
            let i = Int(links[current].previous), k = Int(links[current].next)
            let area = cross(points[i], points[current], points[k])
            let empty = area > 0 && emptyEar(i, current, k)
            if empty || (misses >= count && area == 0) {
                if empty { result.append(triangle(i, current, k)) }
                links[i].next = UInt32(k)
                links[k].previous = UInt32(i)
                links[current].next = .max
                if head == current { head = k }
                count -= 1
                misses = 0
                if length >= 16 && length / 2 >= count {
                    var kept = 0
                    for index in 0..<length where links[Int(projected[index].index)].next != .max {
                        projected[kept] = projected[index]
                        kept += 1
                    }
                    length = kept
                }
            } else {
                misses += 1
                if misses > count && misses - count > count {
                    var b = Int(links[head].next)
                    while true {
                        let c = Int(links[b].next)
                        if c == head { return result }
                        result.append(triangle(head, b, c))
                        b = c
                    }
                }
            }
            current = k
        }
        let b = Int(links[head].next)
        result.append(triangle(head, b, Int(links[b].next)))
        return result
    }
}
