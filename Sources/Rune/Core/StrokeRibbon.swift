import RuneMotion

extension StrokeExpansion {
    /// Two offset chains, with corresponding cross sections for direct strip
    /// triangulation. Corners may have several outer vertices per inner vertex.
    struct Ribbon {
        var right: [Vec2] = []
        var left: [Vec2] = []
        var sections: [(r: Int, l: Int)] = []
        var startCap: [Vec2] = []
        var endCap: [Vec2] = []
        var closed = false
        var simple = true

        mutating func reset(limit: Int = .max) {
            right.removeAll(keepingCapacity: right.capacity <= limit)
            left.removeAll(keepingCapacity: left.capacity <= limit)
            sections.removeAll(keepingCapacity: sections.capacity <= limit)
            startCap.removeAll(keepingCapacity: startCap.capacity <= limit)
            endCap.removeAll(keepingCapacity: endCap.capacity <= limit)
            simple = true
            closed = false
        }

        var contours: [[Vec2]] {
            if closed { return [right, Array(left.reversed())] }
            var polygon = right
            polygon.append(contentsOf: endCap)
            polygon.append(contentsOf: left.reversed())
            polygon.append(contentsOf: startCap)
            return polygon.isEmpty ? [] : [polygon]
        }

        mutating func add(right outer: [Vec2], left inner: [Vec2]) {
            let r = right.count, l = left.count
            right.append(contentsOf: outer)
            left.append(contentsOf: inner)
            if simple {
                for i in 0..<max(outer.count, inner.count) {
                    sections.append((r + min(i, outer.count - 1), l + min(i, inner.count - 1)))
                }
            }
        }

        /// The boundary must be simple and every oriented strip triangle must
        /// remain positive at the displayed precision. Otherwise use the planar union.
        func appendSimple(vertices: inout [Vec2], triangles: inout [Triangle],
                          cutStart: Bool = false, cutEnd: Bool = false, scratch: StrokeExpansionScratch? = nil) -> Bool {
            guard simple, sections.count >= 2 else { return false }
            if sections.count > 2 || closed {
                if !StrokeBoundary.isSimple(contours, scratch: scratch) { return false }
            }
            let base = vertices.count
            let firstTriangle = triangles.count
            let leftBase = base + right.count
            var valid = true
            vertices.append(contentsOf: right)
            vertices.append(contentsOf: left)
            func push(_ a: Int, _ b: Int, _ c: Int, _ mask: UInt8) {
                guard StrokeExpansion.area(vertices[a], vertices[b], vertices[c]) > 0 else { valid = false; return }
                triangles.append(([a, b, c], mask))
            }

            let edges = sections.count - (closed ? 0 : 1)
            for i in 0..<edges {
                let a = sections[i], b = sections[(i + 1) % sections.count]
                let r0 = a.r + base, l0 = a.l + leftBase
                let r1 = b.r + base, l1 = b.l + leftBase
                if r0 != r1 {
                    let endEdge = !closed && !cutEnd && i == edges - 1 && endCap.isEmpty
                    push(r0, r1, l1, endEdge ? 3 : 1)
                }
                if l0 != l1 {
                    let startEdge = !closed && !cutStart && i == 0 && startCap.isEmpty
                    push(r0, l1, l0, startEdge ? 6 : 2)
                }
            }
            func addCap(_ points: [Vec2], from start: Int, to end: Int) {
                guard !points.isEmpty else { return }
                let first = vertices.count
                vertices.append(contentsOf: points)
                for i in points.indices {
                    let last = i == points.count - 1
                    push(start, first + i, last ? end : first + i + 1, i == 0 ? 3 : 2)
                }
            }
            if !closed {
                addCap(startCap, from: leftBase, to: base)
                addCap(endCap, from: leftBase - 1, to: leftBase + left.count - 1)
            }
            if !valid {
                vertices.removeSubrange(base...)
                triangles.removeSubrange(firstTriangle...)
            }
            return valid
        }
    }
}
