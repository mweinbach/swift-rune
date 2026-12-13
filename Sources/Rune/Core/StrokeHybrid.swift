import Foundation
import RuneMotion

extension StrokeExpansion {
    /// Perpendicular cross section in a clean segment. Both runs use the
    /// identical Float endpoints, including after the planar patch resolves.
    struct Cut {
        let center: Point
        let right: Vec2
        let left: Vec2
    }

    private struct Segment {
        let direction: Point
        let length: Double
        var start = Point.zero
        var end = Point.zero
        var cut: Cut?
        var bad = false
        var patch = false
    }

    private struct Run {
        let start: Int
        let count: Int
        let patch: Bool
    }

    struct Hybrid {
        var vertices: [Vec2] = []
        var triangles: [Triangle] = []
        let mode: StrokeExpansionMode
    }

    /// Keep long simple runs as strips. Resolve sharp reversals and coincident
    /// caps in bounded local arrangements. Neither partial geometry nor a
    /// speculative seam can escape when a global verification fails.
    func hybrid(_ piece: Piece, padScale: Double) -> Hybrid? {
        let points = piece.points, closed = piece.closed
        let n = points.count - (closed ? 0 : 1)
        guard n >= 16 else { return nil }
        func point(_ i: Int) -> Point { points[i % points.count] }
        var segments: [Segment] = []
        segments.reserveCapacity(n)
        for i in 0..<n {
            let delta = point(i + 1) - point(i)
            let length = hypot(delta.x, delta.y)
            guard length > Self.epsilon else { return nil }
            segments.append(Segment(direction: delta / length, length: length))
        }

        // Distances occupied by the two sides of each join on a segment.
        if !closed && style.cap == .square {
            segments[0].start = Point(repeating: -radius)
            segments[n - 1].end = Point(repeating: -radius)
        }
        for i in (closed ? 0 : 1)..<n {
            let prev = (i + n - 1) % n
            let a = segments[prev].direction, b = segments[i].direction
            let cross = Self.cross(a, b), dot = Self.dot(a, b)
            if dot >= 0 && (abs(cross) <= Self.epsilon || radius * abs(cross) <= 1e-5) { continue }
            let tangent = radius * abs(cross) / (1 + dot)
            guard 1 + dot > 1e-12, tangent < 0.99 * min(segments[i].length, segments[prev].length) else {
                segments[i].bad = true
                segments[prev].bad = true
                continue
            }
            let limit = Double(style.miterLimit)
            let outer = style.join == .miter && (1 + dot) * limit * limit >= 2 ? -tangent : 0
            let distances = cross > 0 ? Point(outer, tangent) : Point(tangent, outer)
            segments[prev].end = distances
            segments[i].start = distances
        }
        for i in 0..<n where !segments[i].bad {
            let seg = segments[i]
            let gap = max(seg.length * 1e-3, Self.epsilon)
            let right = seg.length - seg.end.x, left = seg.length - seg.end.y
            if right - seg.start.x <= gap || left - seg.start.y <= gap {
                segments[i].bad = true
                continue
            }
            let lower = max(seg.start.x, seg.start.y), upper = min(right, left)
            if upper - lower > 2 * gap {
                let midpoint = point(i) + seg.direction * ((lower + upper) * 0.5)
                let normal = Self.right(seg.direction) * radius
                let r = world(midpoint + normal), l = world(midpoint - normal)
                if r != l { segments[i].cut = Cut(center: midpoint, right: r, left: l) }
            }
        }
        let ends = point(0) - point(n), overlap = 2.5 * radius * padScale
        let mergeEnds = !closed && Self.dot(ends, ends) <= overlap * overlap
        if mergeEnds {
            segments[0].bad = true
            segments[n - 1].bad = true
        }
        let maxPatched = min(256, n / 3)
        let padding = min(padScale, 4) * radius + 1e-3
        var patched = 0
        func mark(_ i: Int) {
            if !segments[i].patch {
                segments[i].patch = true
                patched += 1
            }
        }
        for i in 0..<n where segments[i].bad {
            mark(i)
            let start = point(i), end = point(i + 1)
            func inside(_ p: Point) -> Bool {
                p.x >= min(start.x, end.x) - padding && p.x <= max(start.x, end.x) + padding
                && p.y >= min(start.y, end.y) - padding && p.y <= max(start.y, end.y) + padding
            }
            for step in [-1, 1] {
                var distance = 0.0, steps = 0, j = i
                while true {
                    if !closed && !(0..<n).contains(j + step) { break }
                    j = (j + step + n) % n
                    if steps >= 2, distance >= radius * 2.5, segments[j].cut != nil,
                       !inside(point(j)), !inside(point(j + 1)) { break }
                    mark(j)
                    steps += 1
                    distance += segments[j].length
                    if steps >= 96 || patched > maxPatched { return nil }
                }
            }
        }
        guard patched > 0 else { return nil }
        var pending = (0..<n).filter { segments[$0].patch }
        while let i = pending.popLast() {
            for step in [-1, 1] {
                if !closed && !(0..<n).contains(i + step) { continue }
                let j = (i + step + n) % n
                if segments[j].patch { continue }
                let beyond = (j + step + n) % n
                if segments[j].cut == nil || ((closed || (0..<n).contains(j + step)) && segments[beyond].patch) {
                    mark(j)
                    if patched > maxPatched { return nil }
                    pending.append(j)
                }
            }
        }
        var first = 0
        if closed {
            guard let start = (0..<n).first(where: {
                !segments[$0].patch && segments[($0 + n - 1) % n].patch
            }) else { return nil }
            first = start
        }
        var runs: [Run] = []
        var cursor = first
        while cursor < first + n {
            let start = cursor, patch = segments[start % n].patch
            repeat { cursor += 1 } while cursor < first + n && segments[cursor % n].patch == patch
            if patch && cursor - start > 96 { return nil }
            runs.append(Run(start: start, count: cursor - start, patch: patch))
        }
        guard runs.filter(\.patch).count <= 16 else { return nil }
        var result = Hybrid(mode: .hybrid(directSegments: n - patched, patchSegments: patched))
        var seams: [Int: (right: Int, left: Int)] = [:]
        for run in runs where !run.patch {
            let start = run.start, end = start + run.count
            let firstCut = closed || start != 0 ? segments[start % n].cut : nil
            let lastCut = closed || end != n ? segments[(end - 1) % n].cut : nil
            var line = [firstCut?.center ?? point(start)]
            for i in (start + 1)..<end { line.append(point(i)) }
            line.append(lastCut?.center ?? point(end))
            let band = ribbon(Piece(points: line, closed: false), direct: true, startCut: firstCut, endCut: lastCut)
            let base = result.vertices.count
            guard band.appendSimple(vertices: &result.vertices, triangles: &result.triangles,
                                    cutStart: firstCut != nil, cutEnd: lastCut != nil) else { return nil }
            if firstCut != nil { seams[start % n] = (base, base + band.right.count) }
            if lastCut != nil {
                seams[(end - 1) % n] = (base + band.right.count - 1, base + band.right.count + band.left.count - 1)
            }
        }
        var patches = runs.filter(\.patch).map { [$0] }
        if mergeEnds && patches.count > 1 {
            let last = patches.removeLast()
            patches[0].append(contentsOf: last)
        }
        for group in patches {
            var contours: [[Vec2]] = []
            var expected: [SIMD2<Int>] = []
            for run in group {
                let start = run.start, end = start + run.count
                let before = (start + n - 1) % n, after = end % n
                let firstCut = closed || start != 0 ? segments[before].cut : nil
                let lastCut = closed || end != n ? segments[after].cut : nil
                var line: [Point] = []
                if let firstCut {
                    guard let edge = seams[before] else { return nil }
                    expected.append(SIMD2(edge.left, edge.right))
                    line.append(firstCut.center)
                }
                for i in start...end { line.append(point(i)) }
                if let lastCut {
                    guard let edge = seams[after] else { return nil }
                    expected.append(SIMD2(edge.right, edge.left))
                    line.append(lastCut.center)
                }
                let patch = ribbon(Piece(points: line, closed: false), direct: false,
                                   startCut: firstCut, endCut: lastCut)
                contours.append(contentsOf: patch.contours)
            }
            if !result.weld(triangulateSnapped(contours), expected: expected) { return nil }
        }
        guard StrokeBoundary.verifies(result.vertices, result.triangles) else { return nil }
        return result
    }
}

extension StrokeExpansion.Hybrid {
    /// Every expected cut must be a single exposed patch edge, directed
    /// opposite its strip edge. Reject split cuts and unpaired internal edges.
    mutating func weld(_ patch: ExpandedTriangles, expected: [SIMD2<Int>]) -> Bool {
        var targets: [Vec2: Int] = [:]
        var remaining = Set(expected)
        var balance: [SIMD2<Int>: Int] = [:]
        func add(_ a: Int, _ b: Int) {
            let edge = SIMD2(min(a, b), max(a, b))
            balance[edge, default: 0] += a < b ? 1 : -1
        }
        for edge in expected {
            targets[vertices[edge.x]] = edge.x
            targets[vertices[edge.y]] = edge.y
            add(edge.y, edge.x)
        }
        guard targets.count == expected.count * 2 else { return false }
        var remap: [Int] = []
        remap.reserveCapacity(patch.vertices.count)
        for p in patch.vertices {
            if let index = targets[p] { remap.append(index) }
            else {
                remap.append(vertices.count)
                vertices.append(p)
            }
        }
        for (indices, mask) in patch.triangles {
            let mapped = indices.map { remap[$0] }
            var exposed = mask
            for i in 0..<3 {
                let a = mapped[i], b = mapped[(i + 1) % 3]
                let bit = UInt8(1 << i)
                if expected.contains(SIMD2(a, b)) {
                    guard mask & bit != 0, remaining.remove(SIMD2(a, b)) != nil else { return false }
                    exposed &= ~bit
                } else if expected.contains(SIMD2(b, a)) { return false }
                if exposed & bit == 0 { add(a, b) }
            }
            triangles.append((mapped, exposed))
        }
        return remaining.isEmpty && balance.values.allSatisfy { $0 == 0 }
    }
}
