import Foundation

/// Determines which regions of a compound or self-intersecting `Path` are filled, following the
/// SVG 2 / CSS `fill-rule` and HTML Canvas `CanvasFillRule` conventions (`rune_core::shape::FillRule`).
public enum FillRule: String, Sendable, Hashable, Codable {
    /// A point is inside when its signed winding number across all contours is non-zero (default).
    case nonZero
    /// A point is inside when a ray from the point crosses an odd number of contour edges.
    case evenOdd

    public static let `default`: FillRule = .nonZero
}

/// Planar arrangement for self-intersecting and overlapping compound shape contours
/// (`crates/rune-core/src/shape/planar.rs`).
internal enum ShapePlanar {
    struct Point2D: Equatable, Sendable {
        var x: Double
        var y: Double
        @inline(__always)
        init(_ x: Double, _ y: Double) {
            self.x = x
            self.y = y
        }
    }

    struct EdgeKey: Hashable, Sendable {
        let u: Int
        let v: Int
    }

    struct GridCell: Hashable, Sendable {
        let gx: Int64
        let gy: Int64
    }

    struct Loops {
        var vertices: [Point2D]
        /// Outer boundary loops (positive signed area; interior on the left).
        var outers: [[Int]]
        /// Hole boundary loops (negative signed area; filled exterior on the left).
        var holes: [[Int]]
    }

    @inline(__always)
    static func cross2(_ a: Point2D, _ b: Point2D, _ c: Point2D) -> Double {
        (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
    }

    @inline(__always)
    static func totalCmp(_ a: Double, _ b: Double) -> Bool {
        a.bitPattern != b.bitPattern && a.isTotallyOrdered(belowOrEqualTo: b)
    }

    static func signedArea2(_ pts: [Point2D]) -> Double {
        let n = pts.count
        guard n >= 3 else { return 0.0 }
        var sum = 0.0
        for i in 0..<n {
            let a = pts[i]
            let b = pts[(i + 1) % n]
            sum += a.x * b.y - b.x * a.y
        }
        return sum
    }

    static func loopArea2(_ verts: [Point2D], _ ring: [Int]) -> Double {
        let n = ring.count
        guard n >= 3 else { return 0.0 }
        var sum = 0.0
        for i in 0..<n {
            let a = verts[ring[i]]
            let b = verts[ring[(i + 1) % n]]
            sum += a.x * b.y - b.x * a.y
        }
        return sum
    }

    @inline(__always)
    static func isFilled(_ wn: Int32, _ rule: FillRule) -> Bool {
        switch rule {
        case .nonZero: return wn != 0
        case .evenOdd: return (wn & 1) != 0
        }
    }

    /// Dan Sunday's half-open horizontal ray rule (`a.y <= q.y < b.y`).
    static func windingNumber(_ poly: [Point2D], _ q: Point2D) -> Int32 {
        let n = poly.count
        guard n >= 3 else { return 0 }
        var wn: Int32 = 0
        for i in 0..<n {
            let a = poly[i]
            let b = poly[(i + 1) % n]
            if a.y <= q.y {
                if b.y > q.y && cross2(a, b, q) > 0.0 {
                    wn &+= 1
                }
            } else if b.y <= q.y && cross2(a, b, q) < 0.0 {
                wn &-= 1
            }
        }
        return wn
    }

    static func windingNumberIndexed(_ verts: [Point2D], _ ring: [Int], _ q: Point2D) -> Int32 {
        let n = ring.count
        guard n >= 3 else { return 0 }
        var wn: Int32 = 0
        for i in 0..<n {
            let a = verts[ring[i]]
            let b = verts[ring[(i + 1) % n]]
            if a.y <= q.y {
                if b.y > q.y && cross2(a, b, q) > 0.0 {
                    wn &+= 1
                }
            } else if b.y <= q.y && cross2(a, b, q) < 0.0 {
                wn &-= 1
            }
        }
        return wn
    }

    private struct Seg {
        let a: Point2D
        let b: Point2D
        let minX: Double
        let maxX: Double
        let minY: Double
        let maxY: Double
        let contour: Int
        let edge: Int
        let contourLen: Int
    }

    private static func buildSegs(_ contours: [[Point2D]]) -> [Seg] {
        let total = contours.reduce(0) { $0 + $1.count }
        var segs: [Seg] = []
        segs.reserveCapacity(total)
        for (ci, c) in contours.enumerated() {
            let n = c.count
            for ei in 0..<n {
                let a = c[ei]
                let b = c[(ei + 1) % n]
                segs.append(Seg(
                    a: a,
                    b: b,
                    minX: min(a.x, b.x),
                    maxX: max(a.x, b.x),
                    minY: min(a.y, b.y),
                    maxY: max(a.y, b.y),
                    contour: ci,
                    edge: ei,
                    contourLen: n
                ))
            }
        }
        return segs
    }

    static func scaleEps(_ contours: [[Point2D]]) -> Double {
        var x0 = Double.greatestFiniteMagnitude
        var y0 = Double.greatestFiniteMagnitude
        var x1 = -Double.greatestFiniteMagnitude
        var y1 = -Double.greatestFiniteMagnitude
        for c in contours {
            for p in c {
                x0 = min(x0, p.x)
                y0 = min(y0, p.y)
                x1 = max(x1, p.x)
                y1 = max(y1, p.y)
            }
        }
        let span = max(max(x1 - x0, y1 - y0), 1.0)
        return span * 1e-6
    }

    static func hasIntersectionsOrTouches(_ contours: [[Point2D]], eps: Double) -> Bool {
        let segs = buildSegs(contours)
        var order = Array(0..<segs.count)
        order.sort { totalCmp(segs[$0].minX, segs[$1].minX) }

        for idxA in 0..<order.count {
            let i = order[idxA]
            let si = segs[i]
            if idxA + 1 >= order.count { break }
            for idxB in (idxA + 1)..<order.count {
                let j = order[idxB]
                let sj = segs[j]
                if sj.minX > si.maxX + eps {
                    break
                }
                if sj.minY > si.maxY + eps || si.minY > sj.maxY + eps {
                    continue
                }
                if si.contour == sj.contour {
                    let n = si.contourLen
                    let adj = (si.edge + 1) % n == sj.edge || (sj.edge + 1) % n == si.edge
                    if adj {
                        if adjacentFoldBack(si, sj, eps: eps) {
                            return true
                        }
                        continue
                    }
                }
                if segmentsTouchOrCross(si.a, si.b, sj.a, sj.b, eps: eps) {
                    return true
                }
            }
        }
        return false
    }

    private static func adjacentFoldBack(_ s1: Seg, _ s2: Seg, eps: Double) -> Bool {
        let shared: Point2D
        let other1: Point2D
        let other2: Point2D
        if (s1.edge + 1) % s1.contourLen == s2.edge {
            shared = s1.b
            other1 = s1.a
            other2 = s2.b
        } else {
            shared = s2.b
            other1 = s2.a
            other2 = s1.b
        }
        let v1x = other1.x - shared.x
        let v1y = other1.y - shared.y
        let v2x = other2.x - shared.x
        let v2y = other2.y - shared.y
        let l1 = hypot(v1x, v1y)
        let l2 = hypot(v2x, v2y)
        if l1 <= eps || l2 <= eps {
            return true
        }
        let dot = v1x * v2x + v1y * v2y
        let cross = abs(v1x * v2y - v1y * v2x)
        return dot > 0.0 && cross <= eps * max(l1, l2)
    }

    private static func segmentsTouchOrCross(
        _ a1: Point2D,
        _ b1: Point2D,
        _ a2: Point2D,
        _ b2: Point2D,
        eps: Double
    ) -> Bool {
        let d1x = b1.x - a1.x
        let d1y = b1.y - a1.y
        let d2x = b2.x - a2.x
        let d2y = b2.y - a2.y
        let l1 = hypot(d1x, d1y)
        let l2 = hypot(d2x, d2y)
        if l1 <= eps || l2 <= eps {
            return true
        }
        let denom = d1x * d2y - d1y * d2x
        if abs(denom) > 1e-12 * l1 * l2 {
            let diffX = a2.x - a1.x
            let diffY = a2.y - a1.y
            let t1 = (diffX * d2y - diffY * d2x) / denom
            let t2 = (diffX * d1y - diffY * d1x) / denom
            let dt1 = eps / l1
            let dt2 = eps / l2
            if t1 >= -dt1 && t1 <= 1.0 + dt1 && t2 >= -dt2 && t2 <= 1.0 + dt2 {
                return true
            }
        }
        let eps2 = eps * eps
        return pointSegDist2(a2, a1, b1) <= eps2
            || pointSegDist2(b2, a1, b1) <= eps2
            || pointSegDist2(a1, a2, b2) <= eps2
            || pointSegDist2(b1, a2, b2) <= eps2
    }

    private static func pointSegDist2(_ p: Point2D, _ a: Point2D, _ b: Point2D) -> Double {
        let abx = b.x - a.x
        let aby = b.y - a.y
        let len2 = abx * abx + aby * aby
        if len2 == 0.0 {
            let dx = p.x - a.x
            let dy = p.y - a.y
            return dx * dx + dy * dy
        }
        let t = max(0.0, min(1.0, ((p.x - a.x) * abx + (p.y - a.y) * aby) / len2))
        let projX = a.x + abx * t
        let projY = a.y + aby * t
        let dx = p.x - projX
        let dy = p.y - projY
        return dx * dx + dy * dy
    }

    // Each cell points into a single array of links, one link per vertex.
    // Newest first also fixes how an equal-distance snap is resolved.
    private struct VertexPool {
        var verts: [Point2D] = []
        private var next: [Int] = []
        private var grid: [GridCell: Int] = [:]
        let cell: Double
        let eps2: Double

        init(eps: Double, capacity: Int) {
            cell = max(eps * 2.0, 1e-12)
            eps2 = eps * eps
            verts.reserveCapacity(capacity)
            next.reserveCapacity(capacity)
            grid.reserveCapacity(capacity)
        }

        private func coordinate(_ value: Double) -> Int64 {
            let index = floor(value / cell)
            if index >= Double(Int64.max) { return .max }
            if index <= Double(Int64.min) { return .min }
            return index.isNaN ? 0 : Int64(index)
        }

        mutating func intern(_ p: Point2D) -> Int {
            let gx = coordinate(p.x)
            let gy = coordinate(p.y)
            var bestIdx: Int?
            var bestDist = Double.greatestFiniteMagnitude
            for dx in Int64(-1)...Int64(1) {
                for dy in Int64(-1)...Int64(1) {
                    var index = grid[GridCell(gx: gx &+ dx, gy: gy &+ dy)] ?? -1
                    while index >= 0 {
                        let q = verts[index]
                        let rx = p.x - q.x, ry = p.y - q.y
                        let distance = rx * rx + ry * ry
                        if distance <= eps2 && (bestIdx == nil || distance < bestDist) {
                            bestIdx = index
                            bestDist = distance
                        }
                        index = next[index]
                    }
                }
            }
            if let bestIdx { return bestIdx }
            let index = verts.count
            verts.append(p)
            next.append(grid.updateValue(index, forKey: GridCell(gx: gx, gy: gy)) ?? -1)
            return index
        }
    }

    private struct SweepEdge {
        let index: Int
        let minY: Double
        let maxY: Double
        let maxX: Double
        let a: Point2D
        let b: Point2D
        let weight: Int32
    }

    static func extractBoundaryLoops(_ contours: [[Point2D]], rule: FillRule, eps: Double) -> Loops {
        let segs = buildSegs(contours)
        var splits: [(segment: Int, t: Double)] = []

        var order = Array(0..<segs.count)
        order.sort { totalCmp(segs[$0].minX, segs[$1].minX) }

        let eps2 = eps * eps
        for idxA in 0..<order.count {
            let i = order[idxA]
            let si = segs[i]
            let d1x = si.b.x - si.a.x
            let d1y = si.b.y - si.a.y
            let l1 = hypot(d1x, d1y)
            if l1 <= eps { continue }
            let dt1 = min(eps / l1, 0.49)

            if idxA + 1 >= order.count { break }
            for idxB in (idxA + 1)..<order.count {
                let j = order[idxB]
                let sj = segs[j]
                if sj.minX > si.maxX + eps { break }
                if sj.minY > si.maxY + eps || si.minY > sj.maxY + eps { continue }
                let d2x = sj.b.x - sj.a.x
                let d2y = sj.b.y - sj.a.y
                let l2 = hypot(d2x, d2y)
                if l2 <= eps { continue }
                let dt2 = min(eps / l2, 0.49)

                let denom = d1x * d2y - d1y * d2x
                if abs(denom) > 1e-12 * l1 * l2 {
                    let diffX = sj.a.x - si.a.x
                    let diffY = sj.a.y - si.a.y
                    let t1 = (diffX * d2y - diffY * d2x) / denom
                    let t2 = (diffX * d1y - diffY * d1x) / denom
                    if t1 >= -dt1 && t1 <= 1.0 + dt1 && t2 >= -dt2 && t2 <= 1.0 + dt2 {
                        if t1 > dt1 && t1 < 1.0 - dt1 {
                            splits.append((i, t1))
                        }
                        if t2 > dt2 && t2 < 1.0 - dt2 {
                            splits.append((j, t2))
                        }
                    }
                } else {
                    for p in [sj.a, sj.b] {
                        if pointSegDist2(p, si.a, si.b) <= eps2 {
                            let t = ((p.x - si.a.x) * d1x + (p.y - si.a.y) * d1y) / (l1 * l1)
                            if t > dt1 && t < 1.0 - dt1 {
                                splits.append((i, t))
                            }
                        }
                    }
                    for p in [si.a, si.b] {
                        if pointSegDist2(p, sj.a, sj.b) <= eps2 {
                            let t = ((p.x - sj.a.x) * d2x + (p.y - sj.a.y) * d2y) / (l2 * l2)
                            if t > dt2 && t < 1.0 - dt2 {
                                splits.append((j, t))
                            }
                        }
                    }
                }
            }
        }

        // Group all cuts in one sorted stream. Most edges need no storage.
        splits.sort { a, b in
            a.segment == b.segment ? totalCmp(a.t, b.t) : a.segment < b.segment
        }
        var pool = VertexPool(eps: eps, capacity: segs.count + splits.count / 2)
        var edgeMult: [EdgeKey: Int32] = [:]
        edgeMult.reserveCapacity(segs.count + splits.count)
        var cursor = 0

        for (i, seg) in segs.enumerated() {
            let start = cursor
            while cursor < splits.count && splits[cursor].segment == i { cursor += 1 }
            let len = hypot(seg.b.x - seg.a.x, seg.b.y - seg.a.y)
            if len <= eps { continue }
            let dt = min(eps / len, 0.49)

            var prevT = 0.0
            var prevV = pool.intern(seg.a)
            for (_, t) in splits[start..<cursor] {
                if t <= prevT + dt || t >= 1.0 - dt { continue }
                let p = Point2D(
                    seg.a.x + (seg.b.x - seg.a.x) * t,
                    seg.a.y + (seg.b.y - seg.a.y) * t
                )
                let v = pool.intern(p)
                if v != prevV {
                    addDirectedEdge(&edgeMult, prevV, v)
                    prevV = v
                    prevT = t
                }
            }
            let endV = pool.intern(seg.b)
            if endV != prevV {
                addDirectedEdge(&edgeMult, prevV, endV)
            }
        }

        let verts = pool.verts
        var edges: [(u: Int, v: Int, k: Int32)] = []
        edges.reserveCapacity(edgeMult.count)
        for (key, m) in edgeMult where m != 0 {
            edges.append((key.u, key.v, m))
        }
        edges.sort { $0.u == $1.u ? $0.v < $1.v : $0.u < $1.u }

        if edges.isEmpty {
            return Loops(vertices: verts, outers: [], holes: [])
        }

        // Each midpoint only sees non-horizontal crossings in its half-open
        // Y band. Exclude the edge itself when computing its two windings.
        var queries: [(y: Double, index: Int)] = []
        var sweep: [SweepEdge] = []
        queries.reserveCapacity(edges.count)
        sweep.reserveCapacity(edges.count)
        for (index, edge) in edges.enumerated() {
            let a = verts[edge.u], b = verts[edge.v]
            queries.append(((a.y + b.y) * 0.5, index))
            if a.y != b.y {
                sweep.append(SweepEdge(index: index, minY: min(a.y, b.y), maxY: max(a.y, b.y),
                                       maxX: max(a.x, b.x), a: a, b: b, weight: edge.k))
            }
        }
        sweep.sort { totalCmp($0.minY, $1.minY) }
        queries.sort { totalCmp($0.y, $1.y) }

        var active: [SweepEdge] = []
        var next = 0
        var dirEdges: [(Int, Int)] = []
        dirEdges.reserveCapacity(edges.count)
        for (y, index) in queries {
            active.removeAll { $0.maxY <= y }
            while next < sweep.count && sweep[next].minY <= y {
                if sweep[next].maxY > y { active.append(sweep[next]) }
                next += 1
            }

            let edge = edges[index]
            let a = verts[edge.u], b = verts[edge.v]
            let m = Point2D((a.x + b.x) * 0.5, y)
            var wOther: Int32 = 0
            for other in active where other.index != index && other.maxX >= m.x {
                if other.a.y <= y {
                    if cross2(other.a, other.b, m) > 0.0 { wOther &+= other.weight }
                } else if cross2(other.a, other.b, m) < 0.0 {
                    wOther &-= other.weight
                }
            }

            let wLeft: Int32
            let wRight: Int32
            if a.y == b.y {
                if a.x < b.x {
                    wLeft = wOther
                    wRight = wOther &- edge.k
                } else {
                    wLeft = wOther &+ edge.k
                    wRight = wOther
                }
            } else if a.y < b.y {
                wLeft = wOther &+ edge.k
                wRight = wOther
            } else {
                wLeft = wOther
                wRight = wOther &- edge.k
            }

            let fl = isFilled(wLeft, rule)
            let fr = isFilled(wRight, rule)
            if fl && !fr {
                dirEdges.append((edge.u, edge.v))
            } else if !fl && fr {
                dirEdges.append((edge.v, edge.u))
            }
        }

        if dirEdges.isEmpty {
            return Loops(vertices: verts, outers: [], holes: [])
        }

        let loops = traceCycles(verts, dirEdges)
        var outers: [[Int]] = []
        var holes: [[Int]] = []
        let minArea2 = eps * eps
        for ring in loops where ring.count >= 3 {
            let area2 = loopArea2(verts, ring)
            if area2 > minArea2 {
                outers.append(ring)
            } else if area2 < -minArea2 {
                holes.append(ring)
            }
        }
        return Loops(vertices: verts, outers: outers, holes: holes)
    }

    private static func addDirectedEdge(_ map: inout [EdgeKey: Int32], _ u: Int, _ v: Int) {
        if u < v {
            map[EdgeKey(u: u, v: v), default: 0] &+= 1
        } else {
            map[EdgeKey(u: v, v: u), default: 0] &-= 1
        }
    }

    private static func traceCycles(_ verts: [Point2D], _ dirEdges: [(Int, Int)]) -> [[Int]] {
        let eCount = dirEdges.count
        // Store both incident rays contiguously per vertex. The usual
        // degree-two case pairs them directly without sorting.
        var offsets = Array(repeating: 0, count: verts.count + 1)
        for (u, v) in dirEdges {
            offsets[u + 1] += 1
            offsets[v + 1] += 1
        }
        for i in verts.indices { offsets[i + 1] += offsets[i] }
        var cursor = offsets
        typealias Ray = (isOut: Bool, edgeIdx: Int, angle: Double)
        var rays = [Ray](repeating: (false, 0, 0), count: 2 * eCount)
        for (ei, (u, v)) in dirEdges.enumerated() {
            let pu = verts[u], pv = verts[v]
            rays[cursor[v]] = (false, ei, atan2(pu.y - pv.y, pu.x - pv.x))
            rays[cursor[u]] = (true, ei, atan2(pv.y - pu.y, pv.x - pu.x))
            cursor[v] += 1
            cursor[u] += 1
        }

        var nextEdge: [Int?] = Array(repeating: nil, count: eCount)
        var taken: [Bool] = []
        for v in verts.indices {
            let start = offsets[v], end = offsets[v + 1]
            let count = end - start
            guard count > 1 else { continue }
            if count == 2 {
                let a = rays[start], b = rays[start + 1]
                if a.isOut != b.isOut {
                    nextEdge[a.isOut ? b.edgeIdx : a.edgeIdx] = a.isOut ? a.edgeIdx : b.edgeIdx
                }
                continue
            }
            // The next outgoing ray clockwise from each incoming ray
            // bounds its filled wedge. Break angular ties deterministically.
            rays[start..<end].sort { a, b in
                if a.angle.bitPattern != b.angle.bitPattern { return totalCmp(b.angle, a.angle) }
                if a.isOut != b.isOut { return !a.isOut }
                return a.edgeIdx < b.edgeIdx
            }
            taken.removeAll(keepingCapacity: true)
            taken.append(contentsOf: repeatElement(false, count: count))
            for i in 0..<count where !rays[start + i].isOut {
                for step in 1..<count {
                    let pos = (i + step) % count
                    let candidate = rays[start + pos]
                    if candidate.isOut && !taken[pos] {
                        taken[pos] = true
                        nextEdge[rays[start + i].edgeIdx] = candidate.edgeIdx
                        break
                    }
                }
            }
        }

        var visited = Array(repeating: false, count: eCount)
        var out: [[Int]] = []
        for start in 0..<eCount {
            if visited[start] { continue }
            var cycle: [Int] = []
            var cur = start
            var closed = false
            while !visited[cur] {
                visited[cur] = true
                cycle.append(dirEdges[cur].0)
                guard let nxt = nextEdge[cur] else { break }
                if nxt == start {
                    closed = true
                    break
                }
                cur = nxt
            }
            if closed && cycle.count >= 3 {
                out.append(cycle)
            }
        }
        return out
    }
}
