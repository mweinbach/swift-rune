import Foundation

/// Compound polygon triangulation with holes, nested islands, Eberly visibility bridges,
/// and planar arrangement resolution (`crates/rune-core/src/shape/triangulate.rs`).
public enum ShapeTriangulate {
    public typealias Triangle = (indices: [Int], aaMask: UInt8)

    private typealias Point2D = ShapePlanar.Point2D
    private typealias EdgeKey = ShapePlanar.EdgeKey

    /// Triangulates one or more closed contours together under `rule`, supporting transparent holes,
    /// nested islands, and self-intersecting or overlapping subpaths.
    ///
    /// Returns the vertex buffer and a list of `(triangleIndices, aaEdgeMask)` pairs where only true
    /// filled/unfilled contour edges are marked in bits 0, 1, 2 (`a->b`, `b->c`, `c->a`).
    public static func triangulateCompound(
        _ contours: [[Vec2]],
        rule: FillRule
    ) -> (vertices: [Vec2], triangles: [Triangle]) {
        let clean = sanitizeContours(contours)
        guard !clean.isEmpty else { return ([], []) }

        let eps = ShapePlanar.scaleEps(clean)
        let loops: ShapePlanar.Loops
        if !ShapePlanar.hasIntersectionsOrTouches(clean, eps: eps) {
            if clean.count == 1 {
                guard abs(ShapePlanar.signedArea2(clean[0])) > eps * eps else { return ([], []) }
                let pts = clean[0].map { Vec2(Float($0.x), Float($0.y)) }
                let tris = Shape.triangulate(pts)
                return (pts, tris)
            }
            loops = classifyDisjointContours(clean, rule: rule, eps2: eps * eps)
        } else {
            loops = ShapePlanar.extractBoundaryLoops(clean, rule: rule, eps: eps)
        }

        if loops.outers.isEmpty {
            return ([], [])
        }

        let outerAreas = loops.outers.map { ShapePlanar.loopArea2(loops.vertices, $0) }
        let outerBoxes = loops.outers.map { loopBBox(loops.vertices, $0) }
        var holesOf: [[[Int]]] = Array(repeating: [], count: loops.outers.count)

        for hole in loops.holes where hole.count >= 3 {
            let a = loops.vertices[hole[0]]
            let b = loops.vertices[hole[1]]
            let mid = Point2D((a.x + b.x) * 0.5, (a.y + b.y) * 0.5)
            var parentIdx: Int? = nil
            var parentArea = Double.greatestFiniteMagnitude
            for (oi, outer) in loops.outers.enumerated() {
                let bb = outerBoxes[oi]
                if mid.x < bb.0 - eps || mid.x > bb.2 + eps || mid.y < bb.1 - eps || mid.y > bb.3 + eps {
                    continue
                }
                if ShapePlanar.windingNumberIndexed(loops.vertices, outer, mid) != 0 {
                    let area = outerAreas[oi]
                    if parentIdx == nil || area < parentArea {
                        parentIdx = oi
                        parentArea = area
                    }
                }
            }
            if let oi = parentIdx {
                holesOf[oi].append(hole)
            }
        }

        var triangles: [Triangle] = []
        for (oi, outer) in loops.outers.enumerated() {
            var boundaryEdges = Set<EdgeKey>()
            insertLoopEdges(&boundaryEdges, outer)
            let holes = holesOf[oi]
            for h in holes {
                insertLoopEdges(&boundaryEdges, h)
            }
            let hasHoles = !holes.isEmpty
            var ring = outer
            if hasHoles {
                stitchHoles(loops.vertices, &ring, holes, eps: eps)
            }
            earClipRing(loops.vertices, ring, &boundaryEdges, hasBridges: hasHoles, eps: eps, out: &triangles)
        }

        let verts = loops.vertices.map { Vec2(Float($0.x), Float($0.y)) }
        return (verts, triangles)
    }

    /// Computes a 3-bit antialiased outer-edge mask for ready-made triangles (`Op::Tris`) so shared
    /// internal edges are cut hard (`0`) and only unshared outer edges are antialiased (`1`).
    public static func outerEdgeMasks(forTrianglePoints points: [Vec2]) -> [UInt8] {
        let count = points.count / 3
        guard count > 0 else { return [] }
        struct QuantEdge: Hashable {
            let ax: UInt32, ay: UInt32, bx: UInt32, by: UInt32
            init(_ a: Vec2, _ b: Vec2) {
                let ax0 = a.x == 0 ? 0 : a.x.bitPattern
                let ay0 = a.y == 0 ? 0 : a.y.bitPattern
                let bx0 = b.x == 0 ? 0 : b.x.bitPattern
                let by0 = b.y == 0 ? 0 : b.y.bitPattern
                if ax0 < bx0 || (ax0 == bx0 && ay0 <= by0) {
                    ax = ax0; ay = ay0; bx = bx0; by = by0
                } else {
                    ax = bx0; ay = by0; bx = ax0; by = ay0
                }
            }
        }
        var edgeCounts: [QuantEdge: Int] = [:]
        edgeCounts.reserveCapacity(count * 3)
        for t in 0..<count {
            let p0 = points[t * 3]
            let p1 = points[t * 3 + 1]
            let p2 = points[t * 3 + 2]
            edgeCounts[QuantEdge(p0, p1), default: 0] += 1
            edgeCounts[QuantEdge(p1, p2), default: 0] += 1
            edgeCounts[QuantEdge(p2, p0), default: 0] += 1
        }
        var masks: [UInt8] = []
        masks.reserveCapacity(count)
        for t in 0..<count {
            let p0 = points[t * 3]
            let p1 = points[t * 3 + 1]
            let p2 = points[t * 3 + 2]
            let b0: UInt8 = (edgeCounts[QuantEdge(p0, p1)] ?? 0) == 1 ? 1 : 0
            let b1: UInt8 = (edgeCounts[QuantEdge(p1, p2)] ?? 0) == 1 ? 2 : 0
            let b2: UInt8 = (edgeCounts[QuantEdge(p2, p0)] ?? 0) == 1 ? 4 : 0
            masks.append(b0 | b1 | b2)
        }
        return masks
    }

    private static func sanitizeContours(_ contours: [[Vec2]]) -> [[Point2D]] {
        var raw: [[Point2D]] = []
        raw.reserveCapacity(contours.count)
        for c in contours {
            if c.count < 3 || c.contains(where: { !$0.x.isFinite || !$0.y.isFinite }) {
                continue
            }
            raw.append(c.map { Point2D(Double($0.x), Double($0.y)) })
        }
        guard !raw.isEmpty else { return [] }
        let eps = ShapePlanar.scaleEps(raw)
        let eps2 = eps * eps
        var out: [[Point2D]] = []
        out.reserveCapacity(raw.count)
        for pts in raw {
            var dedup: [Point2D] = []
            dedup.reserveCapacity(pts.count)
            for p in pts {
                if let prev = dedup.last, dist2(prev, p) <= eps2 {
                    continue
                }
                dedup.append(p)
            }
            while dedup.count >= 2, let last = dedup.last, dist2(dedup[0], last) <= eps2 {
                dedup.removeLast()
            }
            if dedup.count >= 3 && !isCollinear(dedup, eps: eps) {
                out.append(dedup)
            }
        }
        return out
    }

    // A bowtie can have zero signed area but still enclose two filled lobes.
    // Test the distance to a long baseline, independent of the first edge's length.
    private static func isCollinear(_ points: [Point2D], eps: Double) -> Bool {
        let a = points[0]
        guard let b = points.dropFirst().max(by: { dist2(a, $0) < dist2(a, $1) }),
              let c = points.max(by: { dist2(b, $0) < dist2(b, $1) }) else { return true }
        let length = hypot(c.x - b.x, c.y - b.y)
        return length <= eps || points.allSatisfy { abs(ShapePlanar.cross2(b, c, $0)) <= eps * length }
    }

    private static func classifyDisjointContours(_ contours: [[Point2D]], rule: FillRule, eps2: Double) -> ShapePlanar.Loops {
        let areas = contours.map { ShapePlanar.signedArea2($0) }
        var vertices: [Point2D] = []
        var outers: [[Int]] = []
        var holes: [[Int]] = []

        for (i, c) in contours.enumerated() where abs(areas[i]) > eps2 {
            let probe = c[0]
            var wOut: Int32 = 0
            for (j, other) in contours.enumerated() where j != i {
                wOut &+= ShapePlanar.windingNumber(other, probe)
            }
            let sign: Int32 = areas[i] > 0.0 ? 1 : -1
            let fOut = ShapePlanar.isFilled(wOut, rule)
            let fIn = ShapePlanar.isFilled(wOut &+ sign, rule)
            if fOut == fIn { continue }
            let base = vertices.count
            vertices.append(contentsOf: c)
            var ring = Array(base..<(base + c.count))
            if !fOut && fIn {
                if areas[i] < 0.0 { ring.reverse() }
                outers.append(ring)
            } else {
                if areas[i] > 0.0 { ring.reverse() }
                holes.append(ring)
            }
        }
        return ShapePlanar.Loops(vertices: vertices, outers: outers, holes: holes)
    }

    private static func stitchHoles(_ verts: [Point2D], _ ring: inout [Int], _ holes: [[Int]], eps: Double) {
        var keyed: [(x: Double, y: Double, mIdx: Int, hole: [Int])] = holes.map { h in
            let (mi, mp) = rightmostVertex(verts, h)
            return (mp.x, mp.y, mi, h)
        }
        keyed.sort { a, b in
            if a.x != b.x { return ShapePlanar.totalCmp(b.x, a.x) }
            return ShapePlanar.totalCmp(a.y, b.y)
        }

        for item in keyed {
            let mIdx = item.mIdx
            let hole = item.hole
            let mVert = hole[mIdx]
            let hLen = hole.count
            let hNext = verts[hole[(mIdx + 1) % hLen]]
            guard let rIdx = findBridgeVertex(verts, ring, mVert: mVert, holeNext: hNext, eps: eps) else {
                continue
            }
            let pVert = ring[rIdx]
            var splice: [Int] = []
            splice.reserveCapacity(hLen + 2)
            if pVert == mVert || dist2(verts[pVert], verts[mVert]) <= eps * eps {
                for step in 1...hLen {
                    splice.append(hole[(mIdx + step) % hLen])
                }
            } else {
                for step in 0...hLen {
                    splice.append(hole[(mIdx + step) % hLen])
                }
                splice.append(pVert)
            }
            ring.insert(contentsOf: splice, at: rIdx + 1)
        }
    }

    private static func rightmostVertex(_ verts: [Point2D], _ hole: [Int]) -> (Int, Point2D) {
        var bestI = 0
        var bestP = verts[hole[0]]
        for i in 1..<hole.count {
            let p = verts[hole[i]]
            if p.x > bestP.x || (p.x == bestP.x && p.y < bestP.y) {
                bestI = i
                bestP = p
            }
        }
        return (bestI, bestP)
    }

    private static func findBridgeVertex(
        _ verts: [Point2D],
        _ ring: [Int],
        mVert: Int,
        holeNext: Point2D,
        eps: Double
    ) -> Int? {
        let m = verts[mVert]
        let n = ring.count
        let eps2 = eps * eps

        var touchFallback: Int? = nil
        for i in 0..<n {
            if ring[i] == mVert || dist2(verts[ring[i]], m) <= eps2 {
                let prev = verts[ring[(i + n - 1) % n]]
                let curr = verts[ring[i]]
                let next = verts[ring[(i + 1) % n]]
                if inCone(prev, curr, next, holeNext) {
                    return i
                }
                touchFallback = i
            }
        }
        if let touchFallback {
            return touchFallback
        }

        var bestX = Double.infinity
        var bestEdge: (Int, Int)? = nil
        for i in 0..<n {
            let j = (i + 1) % n
            let a = verts[ring[i]]
            let b = verts[ring[j]]
            if a.y == m.y && b.y == m.y {
                let hiX = max(a.x, b.x)
                if hiX >= m.x - eps {
                    let xHit = max(min(a.x, b.x), m.x)
                    if xHit < bestX - eps {
                        bestX = xHit
                        bestEdge = (i, j)
                    }
                }
                continue
            }
            if a.y <= m.y && b.y >= m.y && a.y < b.y {
                let t = (m.y - a.y) / (b.y - a.y)
                let xHit = a.x + t * (b.x - a.x)
                if xHit >= m.x - eps && xHit < bestX - eps {
                    bestX = xHit
                    bestEdge = (i, j)
                }
            }
        }

        guard let (ei, ej) = bestEdge else { return nil }
        let a = verts[ring[ei]]
        let b = verts[ring[ej]]
        let hit = Point2D(bestX, m.y)

        if dist2(hit, a) <= eps2 {
            return pickConeOccurrence(verts, ring, fallback: ei, target: m, eps2: eps2)
        }
        if dist2(hit, b) <= eps2 {
            return pickConeOccurrence(verts, ring, fallback: ej, target: m, eps2: eps2)
        }

        let pIdx = a.x >= b.x ? ei : ej
        let p = verts[ring[pIdx]]

        var bestReflex: (k: Int, tan: Double, d2: Double)? = nil
        for k in 0..<n {
            let q = verts[ring[k]]
            if ring[k] == ring[pIdx] || dist2(q, p) <= eps2 || dist2(q, m) <= eps2 {
                continue
            }
            let prev = verts[ring[(k + n - 1) % n]]
            let next = verts[ring[(k + 1) % n]]
            if ShapePlanar.cross2(prev, q, next) > eps2 {
                continue
            }
            if !pointInTriangleAnyWinding(q, m, hit, p, eps: eps) {
                continue
            }
            if !inCone(prev, q, next, m) {
                continue
            }
            let dx = max(q.x - m.x, 0.0)
            let dy = abs(q.y - m.y)
            let tan = dx > 1e-12 ? dy / dx : Double.infinity
            let d2 = dist2(m, q)
            let better: Bool
            if let cur = bestReflex {
                better = tan < cur.tan - 1e-12 || (abs(tan - cur.tan) <= 1e-12 && d2 < cur.d2)
            } else {
                better = true
            }
            if better {
                bestReflex = (k, tan, d2)
            }
        }

        let chosen = bestReflex?.k ?? pIdx
        return pickConeOccurrence(verts, ring, fallback: chosen, target: m, eps2: eps2)
    }

    private static func pickConeOccurrence(
        _ verts: [Point2D],
        _ ring: [Int],
        fallback: Int,
        target: Point2D,
        eps2: Double
    ) -> Int {
        let n = ring.count
        let v = ring[fallback]
        let pv = verts[v]
        for i in 0..<n {
            if ring[i] == v || dist2(verts[ring[i]], pv) <= eps2 {
                let prev = verts[ring[(i + n - 1) % n]]
                let next = verts[ring[(i + 1) % n]]
                if inCone(prev, verts[ring[i]], next, target) {
                    return i
                }
            }
        }
        return fallback
    }

    private static func inCone(_ prev: Point2D, _ p: Point2D, _ next: Point2D, _ target: Point2D) -> Bool {
        if ShapePlanar.cross2(prev, p, next) >= 0.0 {
            return ShapePlanar.cross2(prev, p, target) >= 0.0 && ShapePlanar.cross2(p, next, target) >= 0.0
        } else {
            return !(ShapePlanar.cross2(next, p, target) > 0.0 && ShapePlanar.cross2(p, prev, target) > 0.0)
        }
    }

    private static func pointInTriangleAnyWinding(
        _ q: Point2D,
        _ a: Point2D,
        _ b: Point2D,
        _ c: Point2D,
        eps: Double
    ) -> Bool {
        let area2 = ShapePlanar.cross2(a, b, c)
        let tol = eps * eps
        if abs(area2) <= tol {
            let minX = min(a.x, min(b.x, c.x)) - eps
            let maxX = max(a.x, max(b.x, c.x)) + eps
            let minY = min(a.y, min(b.y, c.y)) - eps
            let maxY = max(a.y, max(b.y, c.y)) + eps
            return q.x >= minX && q.x <= maxX && q.y >= minY && q.y <= maxY
        }
        let sign = area2 > 0.0 ? 1.0 : -1.0
        return ShapePlanar.cross2(a, b, q) * sign >= -tol
            && ShapePlanar.cross2(b, c, q) * sign >= -tol
            && ShapePlanar.cross2(c, a, q) * sign >= -tol
    }

    private static func earClipRing(
        _ verts: [Point2D],
        _ initialRing: [Int],
        _ boundaryEdges: inout Set<EdgeKey>,
        hasBridges: Bool,
        eps: Double,
        out: inout [Triangle]
    ) {
        var ring = initialRing
        let eps2 = eps * eps
        var misses = 0
        var i = 0

        while ring.count > 3 {
            let m = ring.count
            let idxPrev = (i + m - 1) % m
            let idxCurr = i % m
            let idxNext = (i + 1) % m
            let ia = ring[idxPrev]
            let ib = ring[idxCurr]
            let ic = ring[idxNext]

            if ia == ib || ib == ic || ia == ic {
                ring.remove(at: idxCurr)
                misses = 0
                i %= ring.count
                continue
            }

            let a = verts[ia]
            let b = verts[ib]
            let c = verts[ic]
            let area2 = ShapePlanar.cross2(a, b, c)
            let strictInside = misses < 2 * m

            let isEar: Bool
            if area2 > 0.0 {
                let noPointInside = ring.allSatisfy { k in
                    if k == ia || k == ib || k == ic { return true }
                    let p = verts[k]
                    if dist2(p, a) <= eps2 || dist2(p, b) <= eps2 || dist2(p, c) <= eps2 {
                        return true
                    }
                    if strictInside {
                        return !(ShapePlanar.cross2(a, b, p) >= 0.0
                            && ShapePlanar.cross2(b, c, p) >= 0.0
                            && ShapePlanar.cross2(c, a, p) >= 0.0)
                    } else {
                        return !(ShapePlanar.cross2(a, b, p) > eps2
                            && ShapePlanar.cross2(b, c, p) > eps2
                            && ShapePlanar.cross2(c, a, p) > eps2)
                    }
                }
                isEar = noPointInside && (!hasBridges || !diagonalCrossesRing(verts, ring, idxPrev, idxNext, eps2: eps2))
            } else {
                isEar = false
            }

            if isEar {
                out.append(([ia, ib, ic], edgeMask(boundaryEdges, ia, ib, ic)))
                ring.remove(at: idxCurr)
                misses = 0
                i %= ring.count
            } else if misses >= m && abs(area2) <= eps2 {
                if boundaryEdges.contains(canon(ia, ib)) && boundaryEdges.contains(canon(ib, ic)) {
                    boundaryEdges.insert(canon(ia, ic))
                }
                ring.remove(at: idxCurr)
                misses = 0
                i %= ring.count
            } else {
                misses += 1
                if misses > 3 * m {
                    for k in 1..<(ring.count - 1) {
                        let x = ring[0], y = ring[k], z = ring[k + 1]
                        if x != y && y != z && x != z && abs(ShapePlanar.cross2(verts[x], verts[y], verts[z])) > eps2 {
                            out.append(([x, y, z], edgeMask(boundaryEdges, x, y, z)))
                        }
                    }
                    return
                }
                i = (i + 1) % m
            }
        }

        if ring.count == 3 {
            let a = ring[0], b = ring[1], c = ring[2]
            if a != b && b != c && a != c && abs(ShapePlanar.cross2(verts[a], verts[b], verts[c])) > eps2 {
                out.append(([a, b, c], edgeMask(boundaryEdges, a, b, c)))
            }
        }
    }

    private static func diagonalCrossesRing(
        _ verts: [Point2D],
        _ ring: [Int],
        _ iaPos: Int,
        _ icPos: Int,
        eps2: Double
    ) -> Bool {
        let m = ring.count
        let ia = ring[iaPos]
        let ic = ring[icPos]
        let a = verts[ia]
        let c = verts[ic]
        let aPrev = verts[ring[(iaPos + m - 1) % m]]
        let aNext = verts[ring[(iaPos + 1) % m]]
        let cPrev = verts[ring[(icPos + m - 1) % m]]
        let cNext = verts[ring[(icPos + 1) % m]]
        if !inCone(aPrev, a, aNext, c) || !inCone(cPrev, c, cNext, a) {
            return true
        }
        for k in 0..<m {
            let k2 = (k + 1) % m
            let u = ring[k]
            let v = ring[k2]
            if u == ia || u == ic || v == ia || v == ic { continue }
            let pu = verts[u]
            let pv = verts[v]
            if dist2(pu, a) <= eps2 || dist2(pu, c) <= eps2 || dist2(pv, a) <= eps2 || dist2(pv, c) <= eps2 {
                continue
            }
            let d1 = ShapePlanar.cross2(a, c, pu)
            let d2 = ShapePlanar.cross2(a, c, pv)
            let d3 = ShapePlanar.cross2(pu, pv, a)
            let d4 = ShapePlanar.cross2(pu, pv, c)
            if ((d1 > eps2 && d2 < -eps2) || (d1 < -eps2 && d2 > eps2))
                && ((d3 > eps2 && d4 < -eps2) || (d3 < -eps2 && d4 > eps2))
            {
                return true
            }
        }
        return false
    }

    @inline(__always)
    private static func canon(_ a: Int, _ b: Int) -> EdgeKey {
        a < b ? EdgeKey(u: a, v: b) : EdgeKey(u: b, v: a)
    }

    private static func insertLoopEdges(_ set: inout Set<EdgeKey>, _ ring: [Int]) {
        let n = ring.count
        for i in 0..<n {
            set.insert(canon(ring[i], ring[(i + 1) % n]))
        }
    }

    private static func edgeMask(_ boundaryEdges: Set<EdgeKey>, _ a: Int, _ b: Int, _ c: Int) -> UInt8 {
        let b0: UInt8 = boundaryEdges.contains(canon(a, b)) ? 1 : 0
        let b1: UInt8 = boundaryEdges.contains(canon(b, c)) ? 2 : 0
        let b2: UInt8 = boundaryEdges.contains(canon(c, a)) ? 4 : 0
        return b0 | b1 | b2
    }

    private static func loopBBox(_ verts: [Point2D], _ ring: [Int]) -> (Double, Double, Double, Double) {
        var minX = Double.greatestFiniteMagnitude
        var minY = Double.greatestFiniteMagnitude
        var maxX = -Double.greatestFiniteMagnitude
        var maxY = -Double.greatestFiniteMagnitude
        for vi in ring {
            let p = verts[vi]
            minX = min(minX, p.x)
            minY = min(minY, p.y)
            maxX = max(maxX, p.x)
            maxY = max(maxY, p.y)
        }
        return (minX, minY, maxX, maxY)
    }

    @inline(__always)
    private static func dist2(_ a: Point2D, _ b: Point2D) -> Double {
        let dx = a.x - b.x
        let dy = a.y - b.y
        return dx * dx + dy * dy
    }
}
