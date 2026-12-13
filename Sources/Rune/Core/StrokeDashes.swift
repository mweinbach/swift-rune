import Foundation

extension StrokeExpansion {
    struct Piece {
        var points: [Point]
        var closed: Bool
        var direction = Point(1, 0)
    }

    /// Enumerate the pattern in arc-length space, then materialize only the
    /// portions covered by ink. A zero-length on interval still paints its cap.
    static func dashPieces(
        _ points: [Point], closed: Bool, style: StrokeStyle, scratch: StrokeExpansionScratch? = nil
    ) -> [Piece] {
        let solid = Piece(points: points, closed: closed)
        guard style.isDashed else { return [solid] }
        let dashes = style.dashArray.map(Double.init)
        let period = dashes.reduce(0, +)
        guard period > 0, period.isFinite else { return [solid] }
        let onSlots = stride(from: 0, to: dashes.count, by: 2)
        if style.cap == .butt && onSlots.allSatisfy({ dashes[$0] == 0 }) { return [] }

        let epsilon = 1e-12
        var line: [Point] = []
        var offsets: [Double] = []
        var intervals: [(start: Double, end: Double)] = []
        if let scratch {
            swap(&line, &scratch.dashLine)
            swap(&offsets, &scratch.offsets)
            swap(&intervals, &scratch.intervals)
        }
        defer {
            if let scratch {
                swap(&line, &scratch.dashLine)
                swap(&offsets, &scratch.offsets)
                swap(&intervals, &scratch.intervals)
            }
        }
        line.append(points[0])
        offsets.append(0)
        var length: Double = 0
        for i in 1..<(points.count + (closed ? 1 : 0)) {
            let p = points[i % points.count], d = p - line.last!
            let l = hypot(d.x, d.y)
            if l <= epsilon { continue }
            length += l
            line.append(p)
            offsets.append(length)
        }
        let slots = dashes.count / 2
        guard length / period * Double(slots) <= Double(StrokeStyle.maxDashSegments) else { return [solid] }
        let remainder = Double(style.dashOffset).truncatingRemainder(dividingBy: period)
        let phase = remainder < 0 ? remainder + period : remainder
        var cycle = -phase
        // Bounding the iteration count also handles subnormal entries where
        // adding the period to a large accumulated offset may not advance.
        let cycles = Int(ceil((length + phase) / period)) + 1
        for _ in 0..<cycles {
            var start = cycle
            for slot in onSlots {
                let end = start + dashes[slot]
                let lo = max(0, start), hi = min(length, end)
                let dot = dashes[slot] == 0 && style.cap != .butt && start >= 0 && start <= length
                if hi > lo || dot || (length == 0 && style.cap != .butt && start <= 0 && end > 0) {
                    if let previous = intervals.last, abs(previous.end - lo) <= epsilon {
                        intervals[intervals.count - 1].end = max(previous.end, hi)
                    } else {
                        guard intervals.count < StrokeStyle.maxDashSegments else { return [solid] }
                        intervals.append((lo, hi))
                    }
                }
                start = end + dashes[slot + 1]
            }
            cycle += period
            if cycle > length { break }
        }
        guard let first = intervals.first else { return [] }
        if length == 0 || (first.start == 0 && first.end == length) { return [solid] }

        var result: [Piece] = []
        result.reserveCapacity(intervals.count)
        var edge = 0
        func sample(_ distance: Double) -> Point {
            let interval = offsets[edge + 1] - offsets[edge]
            let t = max(0, min(1, (distance - offsets[edge]) / interval))
            return line[edge] + (line[edge + 1] - line[edge]) * t
        }
        for interval in intervals {
            while edge + 2 < offsets.count && offsets[edge + 1] <= interval.start { edge += 1 }
            let direction = (line[edge + 1] - line[edge]) / (offsets[edge + 1] - offsets[edge])
            var piece = [sample(interval.start)]
            while edge + 2 < offsets.count && offsets[edge + 1] < interval.end {
                edge += 1
                piece.append(line[edge])
            }
            if interval.end > interval.start { piece.append(sample(interval.end)) }
            result.append(Piece(points: piece, closed: false, direction: direction))
        }
        if closed, result.count > 1, first.start == 0, intervals.last?.end == length {
            // A run straddling the seam has an ordinary join at the seam.
            var combined = result.removeLast()
            combined.points.append(contentsOf: result[0].points.dropFirst())
            result[0] = combined
        }
        return result
    }

    /// Disjoint dash pieces can be triangulated independently. Only groups of
    /// potentially overlapping pieces require a shared winding calculation.
    static func clusters(_ pieces: [Piece], pad: Double) -> [[Int]] {
        guard pieces.count > 1 else { return pieces.isEmpty ? [] : [[0]] }
        var boxes: [SIMD4<Double>] = []
        boxes.reserveCapacity(pieces.count)
        for piece in pieces {
            let p = piece.points[0]
            var box = SIMD4(p.x, p.y, p.x, p.y)
            for point in piece.points.dropFirst() {
                box.x = min(box.x, point.x)
                box.y = min(box.y, point.y)
                box.z = max(box.z, point.x)
                box.w = max(box.w, point.y)
            }
            boxes.append(box + SIMD4(-pad, -pad, pad, pad))
        }
        let order = pieces.indices.sorted { boxes[$0].x < boxes[$1].x }
        var parents = Array(pieces.indices)
        func root(_ index: Int) -> Int {
            var r = index
            while parents[r] != r {
                parents[r] = parents[parents[r]]
                r = parents[r]
            }
            return r
        }
        var active: [Int] = []
        for i in order {
            let box = boxes[i]
            active.removeAll { boxes[$0].z < box.x }
            for j in active where boxes[j].w >= box.y && boxes[j].y <= box.w {
                let a = root(i), b = root(j)
                if a != b { parents[max(a, b)] = min(a, b) }
            }
            active.append(i)
        }
        var groups: [[Int]] = []
        var groupIndex = Array(repeating: -1, count: pieces.count)
        for index in pieces.indices {
            let r = root(index)
            if groupIndex[r] == -1 {
                groupIndex[r] = groups.count
                groups.append([])
            }
            groups[groupIndex[r]].append(index)
        }
        return groups
    }
}

extension StrokeExpansion {
    /// A two-point line is the common case for chart and grid dashes. Walk its
    /// ink intervals directly, without building per-dash point or vertex arrays.
    /// The general walker handles patterns close to the segment budget.
    static func straightDashes(_ a: Point, _ b: Point, style: StrokeStyle,
                               emit: (Point, Point) -> Void) -> Bool {
        let dash = style.dashArray
        let period = dash.reduce(0.0) { $0 + Double($1) }
        let delta = b - a, length = hypot(delta.x, delta.y)
        guard length > epsilon, period > 0 else { return false }
        let offset = Double(style.dashOffset).truncatingRemainder(dividingBy: period)
        let phase = offset < 0 ? offset + period : offset
        let cycles = ceil((length + phase) / period) + 1
        guard cycles * Double(dash.count / 2) <= Double(StrokeStyle.maxDashSegments) else { return false }
        var cycle = -phase
        var pending: (Double, Double)?
        func point(_ distance: Double) -> Point {
            if distance == 0 { return a }
            if distance == length { return b }
            return a + delta * (distance / length)
        }
        for _ in 0..<Int(cycles) {
            var start = cycle
            for i in stride(from: 0, to: dash.count, by: 2) {
                let end = start + Double(dash[i])
                let lo = max(0, start), hi = min(length, end)
                let dot = dash[i] == 0 && style.cap == .round && start >= 0 && start <= length
                if hi > lo || dot {
                    if let previous = pending, abs(previous.1 - lo) <= 1e-12 {
                        pending = (previous.0, hi)
                    } else {
                        if let previous = pending { emit(point(previous.0), point(previous.1)) }
                        pending = (lo, hi)
                    }
                }
                start = end + Double(dash[i + 1])
            }
            cycle += period
            if cycle > length { break }
        }
        if let pending { emit(point(pending.0), point(pending.1)) }
        return true
    }

    static func straightPiece(_ points: [Point]) -> Bool {
        guard points.count > 2, let first = points.first, let last = points.last else { return true }
        let delta = last - first, length = hypot(delta.x, delta.y)
        guard length > epsilon else { return false }
        let direction = delta / length
        var previous = first
        for point in points.dropFirst() {
            let d = point - previous, size = hypot(d.x, d.y)
            if size > epsilon && (abs(cross(direction, d / size)) > epsilon || dot(direction, d) <= 0) {
                return false
            }
            guard abs(cross(point - first, direction)) <= 1e-6 else { return false }
            previous = point
        }
        return true
    }
}
