import Foundation
import RuneMotion

extension StrokeExpansion {
    /// Only subtract a rounded anchor if every Float vertex can be translated
    /// and restored exactly on that axis. This improves the precision of
    /// near-coincident intersections far from the origin.
    func triangulateSnapped(_ contours: [[Vec2]]) -> ExpandedTriangles {
        var dx = anchor.x.rounded(), dy = anchor.y.rounded()
        for loop in contours {
            for p in loop {
                guard p.x.isFinite, p.y.isFinite else { return ([], []) }
                let x = Double(p.x), y = Double(p.y)
                if abs(x - dx) > abs(x) || Double(Float(x - dx)) + dx != x { dx = 0 }
                if abs(y - dy) > abs(y) || Double(Float(y - dy)) + dy != y { dy = 0 }
            }
        }
        func local(_ p: Vec2) -> Vec2 {
            Vec2(Float(Double(p.x) - dx), Float(Double(p.y) - dy))
        }
        var loops = contours.map { $0.map(local) }
        for pass in 0...2 {
            let mesh = ShapeTriangulate.triangulateCompound(loops, rule: .nonZero)
            guard !mesh.triangles.isEmpty else { return ([], []) }
            var shifted = false
            let vertices = mesh.vertices.map { p in
                let q = Vec2(Float(Double(p.x) + dx), Float(Double(p.y) + dy))
                if local(q) != p { shifted = true }
                return q
            }
            var collapsed = false, flipped = false
            for (indices, _) in mesh.triangles {
                let area = Self.area(vertices[indices[0]], vertices[indices[1]], vertices[indices[2]])
                if !(area > 0) { collapsed = true }
                if !area.isFinite || area < 0 { flipped = true }
            }
            if !shifted && !collapsed { return (vertices, mesh.triangles) }
            if pass == 2 {
                let good = mesh.triangles.filter { triangle in
                    let i = triangle.indices
                    let area = Self.area(vertices[i[0]], vertices[i[1]], vertices[i[2]])
                    return area.isFinite && area > 0
                }
                if good.isEmpty || ((shifted || flipped) && !Self.disjoint(vertices, good)) {
                    return ([], [])
                }
                return (vertices, good)
            }
            // Rounding an intersection may change the topology. Rebuild from
            // exposed edges only, discarding internal triangulation diagonals.
            loops = Self.exposedLoops(vertices.map(local), mesh.triangles)
            if loops.isEmpty { return ([], []) }
        }
        return ([], [])
    }

    private static func exposedLoops(_ vertices: [Vec2], _ triangles: [Triangle]) -> [[Vec2]] {
        var edges = Array(repeating: [Int](), count: vertices.count)
        for (indices, mask) in triangles where mask != 0 {
            for i in 0..<3 where mask & (1 << i) != 0 {
                edges[indices[i]].append(indices[(i + 1) % 3])
            }
        }
        var loops: [[Vec2]] = []
        for start in edges.indices {
            while var current = edges[start].popLast() {
                var ring = [vertices[start]]
                while current != start {
                    if vertices[current] != ring.last { ring.append(vertices[current]) }
                    guard let next = edges[current].popLast() else { break }
                    current = next
                }
                if current == start, ring.count >= 3 { loops.append(ring) }
            }
        }
        return loops
    }

    /// Last-resort test for triangles changed by a Float-space intersection.
    /// A shared edge is safe when all remaining vertices lie on its far side.
    private static func disjoint(_ vertices: [Vec2], _ triangles: [Triangle]) -> Bool {
        let points = vertices.map { Point(Double($0.x), Double($0.y)) }
        func separates(_ a: [Int], from b: [Int]) -> Bool {
            for i in 0..<3 {
                let u = points[a[i]], v = points[a[(i + 1) % 3]]
                let d = v - u
                let apart = b.allSatisfy { j in
                    let p = points[j]
                    if p == u || p == v { return true }
                    let left = d.x * (p.y - u.y), right = d.y * (p.x - u.x)
                    let error = 16 * Double.ulpOfOne * (abs(left) + abs(right))
                    return left - right <= -error
                }
                if apart { return true }
            }
            return false
        }
        struct Bounds {
            var minX, maxX, minY, maxY: Double
            let indices: [Int]
        }
        let boxes = triangles.map { t -> Bounds in
            let a = points[t.indices[0]], b = points[t.indices[1]], c = points[t.indices[2]]
            return Bounds(minX: min(a.x, b.x, c.x), maxX: max(a.x, b.x, c.x),
                          minY: min(a.y, b.y, c.y), maxY: max(a.y, b.y, c.y), indices: t.indices)
        }.sorted { $0.minX < $1.minX }
        var remaining = triangles.count * 128 + 1024
        for (i, a) in boxes.enumerated() {
            for j in (i + 1)..<boxes.count {
                let b = boxes[j]
                if b.minX >= a.maxX { break }
                if b.minY >= a.maxY || a.minY >= b.maxY { continue }
                remaining -= 1
                if remaining < 0 { return false }
                if !separates(a.indices, from: b.indices) && !separates(b.indices, from: a.indices) {
                    return false
                }
            }
        }
        return true
    }
}
