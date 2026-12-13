import Foundation
import RuneMotion

/// A strip of positive triangles is single-covered if its internal edges cancel
/// and the remaining boundary is simple, with exactly one outer contour.
enum StrokeBoundary {
    typealias Point = StrokeExpansion.Point
    private static let epsilon = 1e-9

    /// Treat numerically uncertain orientations as potential intersections.
    /// Testing a normalized angle alone misses long, nearly parallel crossings.
    static func touches(_ a: Point, _ b: Point, _ c: Point, _ d: Point) -> Bool {
        let ab = b - a, cd = d - c
        let l = hypot(ab.x, ab.y), m = hypot(cd.x, cd.y)
        guard l.isFinite, m.isFinite else { return true }
        let tol = max(1e-12, min(epsilon, min(l, m) * 1e-4))
        if min(a.x, b.x) - max(c.x, d.x) > tol || min(c.x, d.x) - max(a.x, b.x) > tol
            || min(a.y, b.y) - max(c.y, d.y) > tol || min(c.y, d.y) - max(a.y, b.y) > tol {
            return false
        }
        if min(l, m) <= 1e-12 {
            func near(_ p: Point, _ origin: Point, _ delta: Point) -> Bool {
                let v = p - origin, len2 = StrokeExpansion.dot(delta, delta)
                let t = len2 > 0 ? max(0, min(1, StrokeExpansion.dot(v, delta) / len2)) : 0
                let error = v - delta * t
                return StrokeExpansion.dot(error, error) <= tol * tol
            }
            return near(a, c, cd) || near(b, c, cd) || near(c, a, ab) || near(d, a, ab)
        }
        func orientation(_ v: Point, _ w: Point, _ length: Double) -> Int {
            let left = v.x * w.y, right = v.y * w.x
            let det = left - right
            let error = 16 * Double.ulpOfOne * (abs(left) + abs(right)) + length * tol
            guard abs(det) > error else { return 0 }
            return det > 0 ? 1 : -1
        }
        return orientation(ab, c - a, l) * orientation(ab, d - a, l) <= 0
            && orientation(cd, a - c, m) * orientation(cd, b - c, m) <= 0
    }

    struct Edge {
        let a: Point
        let b: Point
        let next: Int
        var minX: Double { min(a.x, b.x) }
        var maxX: Double { max(a.x, b.x) }
        var minY: Double { min(a.y, b.y) }
        var maxY: Double { max(a.y, b.y) }
    }

    static func isSimple(_ loops: [[Vec2]], scratch: StrokeExpansionScratch? = nil) -> Bool {
        var edges: [Edge] = []
        if let scratch {
            swap(&edges, &scratch.edges)
            edges.removeAll(keepingCapacity: true)
        }
        defer { if let scratch { swap(&edges, &scratch.edges) } }
        edges.reserveCapacity(loops.reduce(0) { $0 + $1.count })
        var total = 0.0, outer = 0
        var minX = Double.infinity, minY = Double.infinity
        var maxX = -Double.infinity, maxY = -Double.infinity
        var sumX = 0.0, sumY = 0.0
        for loop in loops {
            guard loop.count >= 3 else { return false }
            let first = edges.count
            var area = 0.0
            func point(_ i: Int) -> Point { Point(Double(loop[i].x), Double(loop[i].y)) }
            let origin = point(0)
            var a = origin, previous = point(loop.count - 1) - origin
            for index in loop.indices {
                let next = (index + 1) % loop.count
                let b = point(next)
                let direction = b - a
                let len = hypot(direction.x, direction.y)
                guard len > 1e-12, len.isFinite else { return false }
                if StrokeExpansion.dot(previous, direction) > 0,
                   abs(StrokeExpansion.cross(previous, direction)) <= 1e-6 * len * hypot(previous.x, previous.y) {
                    return false
                }
                area += StrokeExpansion.cross(a - origin, b - origin)
                minX = min(minX, a.x)
                minY = min(minY, a.y)
                maxX = max(maxX, a.x)
                maxY = max(maxY, a.y)
                sumX += abs(direction.x)
                sumY += abs(direction.y)
                edges.append(Edge(a: a, b: b, next: first + next))
                previous = -direction
                a = b
            }
            guard abs(area) > 1e-12 else { return false }
            if area > 0 { outer += 1 }
            total += area
        }
        guard outer == 1, total.isFinite, total > 1e-12 else { return false }

        func collision(_ i: Int, _ j: Int) -> Bool {
            let u = edges[i], v = edges[j]
            return u.next != j && v.next != i && touches(u.a, u.b, v.a, v.b)
        }
        if edges.count <= 24 {
            for i in edges.indices {
                for j in 0..<i where collision(i, j) { return false }
            }
            return true
        }

        // Keep verification bounded on both long thin traces and tightly
        // folded paths. A costly grid falls back to a sweep on the wider axis.
        let n = Double(edges.count)
        let cellX = max(1e-6, (maxX - minX) / n, 1.5 * sumX / n)
        let cellY = max(1e-6, (maxY - minY) / n, 1.5 * sumY / n)
        var entriesLeft = edges.count * 12 + 256
        var checksLeft = edges.count * 64 + 512
        func sweep() -> Bool {
            let x = maxX - minX >= maxY - minY
            func low(_ i: Int) -> Double { x ? edges[i].minX : edges[i].minY }
            func high(_ i: Int) -> Double { x ? edges[i].maxX : edges[i].maxY }
            let order = edges.indices.sorted { low($0) < low($1) }
            var budget = edges.count * 128 + 1024
            for (index, a) in order.enumerated() {
                let end = high(a) + epsilon
                for j in (index + 1)..<order.count {
                    let b = order[j]
                    if low(b) > end { break }
                    budget -= 1
                    if budget < 0 || collision(a, b) { return false }
                }
            }
            return true
        }
        var grid: [SIMD2<Int>: [Int]] = [:]
        grid.reserveCapacity(edges.count * 2)
        for (i, edge) in edges.enumerated() {
            let x0 = Int(floor((edge.minX - minX - epsilon) / cellX))
            let x1 = Int(floor((edge.maxX - minX + epsilon) / cellX))
            let y0 = Int(floor((edge.minY - minY - epsilon) / cellY))
            let y1 = Int(floor((edge.maxY - minY + epsilon) / cellY))
            if x1 - x0 > 64 || y1 - y0 > 64 { return sweep() }
            entriesLeft -= (x1 - x0 + 1) * (y1 - y0 + 1)
            if entriesLeft < 0 { return sweep() }
            for y in y0...y1 {
                for x in x0...x1 {
                    let key = SIMD2(x, y)
                    if let bucket = grid[key] {
                        checksLeft -= bucket.count
                        if bucket.count >= 64 || checksLeft < 0 { return sweep() }
                        for j in bucket where collision(i, j) { return false }
                    }
                    grid[key, default: []].append(i)
                }
            }
        }
        return true
    }

    /// Walk exposed edges after welding. Each boundary vertex must have
    /// exactly one predecessor and successor in its contour.
    static func verifies(_ vertices: [Vec2], _ triangles: [StrokeExpansion.Triangle]) -> Bool {
        var successor = Array(repeating: -1, count: vertices.count)
        var incoming = Array(repeating: false, count: vertices.count)
        for (indices, mask) in triangles where mask != 0 {
            for edge in 0..<3 where mask & (1 << edge) != 0 {
                let a = indices[edge], b = indices[(edge + 1) % 3]
                guard a != b, successor[a] == -1, !incoming[b] else { return false }
                successor[a] = b
                incoming[b] = true
            }
        }
        var loops: [[Vec2]] = []
        for first in vertices.indices where successor[first] >= 0 {
            var loop: [Vec2] = []
            var current = first
            repeat {
                let next = successor[current]
                guard next >= 0 else { return false }
                successor[current] = -1
                loop.append(vertices[current])
                current = next
            } while current != first
            loops.append(loop)
        }
        return isSimple(loops)
    }
}
