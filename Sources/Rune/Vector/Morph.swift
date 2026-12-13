import Foundation
#if os(Android)
import Android
#endif
import RuneMotion

private let maxMorphSamples = 512

public func ellipsePath(_ center: Vec2, _ radius: Vec2) -> Path {
    let cx = center.x, cy = center.y, rx = radius.x, ry = radius.y
    guard cx.isFinite, cy.isFinite, rx.isFinite, ry.isFinite, rx > 0, ry > 0 else { return Path() }
    let kx = rx * 0.5522848, ky = ry * 0.5522848
    return Path().moveTo(cx, cy - ry)
        .cubicTo(Vec2(cx + kx, cy - ry), Vec2(cx + rx, cy - ky), Vec2(cx + rx, cy))
        .cubicTo(Vec2(cx + rx, cy + ky), Vec2(cx + kx, cy + ry), Vec2(cx, cy + ry))
        .cubicTo(Vec2(cx - kx, cy + ry), Vec2(cx - rx, cy + ky), Vec2(cx - rx, cy))
        .cubicTo(Vec2(cx - rx, cy - ky), Vec2(cx - kx, cy - ry), Vec2(cx, cy - ry))
        .close()
}

public func circlePath(_ center: Vec2, _ radius: Float) -> Path {
    ellipsePath(center, Vec2(radius, radius))
}

public func roundedRectPath(_ rect: SIMD4<Float>, _ radii: SIMD4<Float>) -> Path {
    let pts = Shape.roundedRectPoints([rect.x, rect.y, rect.z, rect.w], radii: [radii.x, radii.y, radii.z, radii.w])
    return pts.count >= 3 ? Path().polygon(pts) : Path()
}

public func regularPolygonPath(_ center: Vec2, _ radius: Float, _ sides: Int, _ startAngle: Float = 0) -> Path {
    guard sides >= 3, center.x.isFinite, center.y.isFinite, radius.isFinite, radius > 0, startAngle.isFinite
    else { return Path() }
    let n = min(sides, maxMorphSamples)
    return Path().polygon((0..<n).map { i -> Vec2 in
        let angle = startAngle + 2 * Float.pi * (Float(i) / Float(n))
        return Vec2(center.x + radius * cos(angle), center.y + radius * sin(angle))
    })
}

public func starPath(_ center: Vec2, _ outerRadius: Float, _ innerRadius: Float,
                     _ points: Int, _ startAngle: Float = -.pi / 2) -> Path {
    guard points >= 2, center.x.isFinite, center.y.isFinite, outerRadius.isFinite, innerRadius.isFinite,
          outerRadius > 0, innerRadius >= 0 else { return Path() }
    let start = startAngle.isFinite ? startAngle : -.pi / 2
    let n = min(points, maxMorphSamples / 2) * 2
    return Path().polygon((0..<n).map { i -> Vec2 in
        let angle = start + 2 * Float.pi * (Float(i) / Float(n))
        let r = i.isMultiple(of: 2) ? outerRadius : innerRadius
        return Vec2(center.x + r * cos(angle), center.y + r * sin(angle))
    })
}

public func transformPath(_ path: Path, _ affine: Affine2) -> Path {
    guard affine.isFinite, !affine.isIdentity else { return path }
    return Path(subpaths: path.subpaths.map { .init(points: $0.points.map(affine.transformPoint), closed: $0.closed) })
}

extension Path.Subpath {
    var vectorLength: Float {
        guard points.count >= 2 else { return 0 }
        var total: Float = 0
        for i in 1..<points.count { total += Path.dist(points[i - 1], points[i]) }
        if closed && points.count > 2 { total += Path.dist(points[points.count - 1], points[0]) }
        return total
    }

    fileprivate var centroid: Vec2 {
        var x = 0.0, y = 0.0, n = 0.0
        for point in points where point.x.isFinite && point.y.isFinite {
            x += Double(point.x)
            y += Double(point.y)
            n += 1
        }
        return n == 0 ? .zero : Vec2(Float(x / n), Float(y / n))
    }

    fileprivate func resampled(count: Int) -> [Vec2] {
        guard let first = points.first, count > 0 else { return [] }
        let total = vectorLength
        guard points.count > 1, count > 1, total.isFinite, total > 1e-6 else {
            return Array(repeating: first, count: count)
        }
        let segments = closed ? points.count : points.count - 1
        let denominator = Float(closed ? count : count - 1)
        var out = [Vec2]()
        out.reserveCapacity(count)
        var index = 0, distance: Float = 0
        var a = first, b = points[1], length = Path.dist(a, b)
        for i in 0..<count {
            let target = total * (Float(i) / denominator)
            while index + 1 < segments && distance + length < target {
                distance += length
                index += 1
                a = points[index]
                b = points[(index + 1) % points.count]
                length = Path.dist(a, b)
            }
            let u = length > 1e-6 ? min(1, max(0, (target - distance) / length)) : 0
            out.append(a.lerp(b, u))
        }
        return out
    }
}

private struct AlignedContour: Sendable, Equatable {
    var from: [Vec2]
    var to: [Vec2]
    var closed: Bool

    /// Match the starting vertex of closed contours without changing winding.
    /// On large paths, refine the best of 64 coarse candidates.
    private static func bestShift(_ a: [Vec2], _ b: [Vec2]) -> Int {
        let n = a.count
        guard n > 1, n == b.count else { return 0 }
        func cost(_ shift: Int) -> Double {
            var sum = 0.0
            for i in 0..<n {
                let origin = a[i], dest = b[(i + shift) % n]
                let dx = Double(origin.x - dest.x), dy = Double(origin.y - dest.y)
                sum += dx * dx + dy * dy
            }
            return sum
        }
        var best = 0, bestCost = cost(0)
        func consider(_ shift: Int) {
            let candidate = cost(shift)
            if candidate < bestCost { bestCost = candidate; best = shift }
        }
        let step = n <= 128 ? 1 : max(2, n / 64)
        for i in stride(from: step, to: n, by: step) { consider(i) }
        if step > 1 {
            let center = best
            for offset in 1...step {
                consider((center + offset) % n)
                consider((center + n - offset) % n)
            }
        }
        return best
    }

    static func align(_ from: Path, _ to: Path) -> [Self] {
        var result = [Self]()
        let lhs = from.subpaths, rhs = to.subpaths
        let empty = Path.Subpath(points: [], closed: false)
        for i in 0..<max(lhs.count, rhs.count) {
            let a = i < lhs.count ? lhs[i] : empty, b = i < rhs.count ? rhs[i] : empty
            let size = max(a.points.count, b.points.count)
            if size == 0 { continue }
            let closed = a.closed || b.closed
            let minimum = i < min(lhs.count, rhs.count) ? (closed ? 3 : 2) : 1
            let n = min(maxMorphSamples, max(size, minimum))
            let f = a.points.isEmpty ? Array(repeating: b.centroid, count: n) : a.resampled(count: n)
            var t = b.points.isEmpty ? Array(repeating: a.centroid, count: n) : b.resampled(count: n)
            if closed && i < min(lhs.count, rhs.count) {
                let shift = bestShift(f, t)
                if shift > 0 { t = Array(t[shift...] + t[..<shift]) }
            }
            result.append(Self(from: f, to: t, closed: closed))
        }
        return result
    }

    static func blend(_ aligned: [Self], _ t: Float) -> Path {
        let u = min(1.5, max(-0.5, t))
        return Path(subpaths: aligned.map { contour in
            let points = zip(contour.from, contour.to).map { $0.lerp($1, u) }
            return Path.Subpath(points: points, closed: contour.closed)
        })
    }
}

public func morphPaths(_ from: Path, _ to: Path, _ t: Float) -> Path {
    if !t.isFinite || t == 0 || from == to { return from }
    if t == 1 { return to }
    return AlignedContour.blend(AlignedContour.align(from, to), t)
}

/// Aligns each moving pair of contours once so repeated samples only interpolate.
public struct MorphPath: Sendable, Equatable {
    private let track: Track<Path>
    private let segments: [[AlignedContour]]

    public init(_ track: Track<Path>) {
        self.track = track
        segments = zip(track.keys, track.keys.dropFirst()).map { a, b in
            a.easing == .hold || a.value == b.value ? [] : AlignedContour.align(a.value, b.value)
        }
    }

    public static func fromTrack(_ track: Track<Path>) -> Self { Self(track) }
    public static func between(_ from: Path, _ to: Path, duration: Float, easing: TrackEasing = .linear) -> Self {
        Self(Track.at(0, from).to(duration, to, easing))
    }
    public var duration: Float { track.duration }
    public var isConstant: Bool { track.isConstant }
    public func activityAt(_ seconds: Double, forward: Bool = true) -> TrackActivity {
        track.activityAt(seconds, forward: forward)
    }
    var keyCount: Int { track.keyCount }
    var vertexCount: Int {
        func vertices(_ path: Path) -> Int { path.subpaths.reduce(0) { $0 + $1.points.count } }
        var count = track.asConstant.map(vertices) ?? 0
        for key in track.keys { count += vertices(key.value) }
        for segment in segments {
            for pair in segment { count += pair.from.count + pair.to.count }
        }
        return count
    }

    public func sample(_ seconds: Double) -> Path {
        guard !segments.isEmpty else { return track.sample(seconds) }
        let t = seconds.isFinite ? max(0, seconds) : 0
        let first = Double(track.keys[0].time), last = Double(duration)
        if t <= first + vectorTimeEpsilon(first) || t + vectorTimeEpsilon(last) >= last { return track.sample(t) }
        let i = max(0, track.upperBound(t) - 1)
        let a = track.keys[i], b = track.keys[i + 1]
        let span = Double(b.time) - Double(a.time)
        guard span > 1e-9, !segments[i].isEmpty else { return track.sample(t) }
        let u = a.easing.eval((t - Double(a.time)) / span, span)
        if u == 0 || u == 1 { return track.sample(Double(u == 0 ? a.time : b.time)) }
        return AlignedContour.blend(segments[i], u)
    }
}

/// Cut a portion of the combined arc length, wrapping across the origin when
/// offset moves the end past one turn. Preserve complete closed contours.
public func trimPath(_ path: Path, _ start: Float, _ end: Float, _ offset: Float = 0) -> Path {
    let lo = start.isNaN ? 0 : min(1, max(0, start))
    let hi = end.isNaN ? 1 : min(1, max(0, end))
    let span = hi - lo
    guard span > 1e-6, !path.subpaths.isEmpty else { return Path() }
    if span >= 1 - 1e-6 { return path }
    let lengths = path.subpaths.map(\.vectorLength)
    let total = lengths.reduce(0, +)
    guard total.isFinite, total > 1e-6 else { return Path() }
    let phase = offset.isFinite ? offset - floor(offset) : 0
    let a = lo + phase - floor(lo + phase), b = a + span
    var result = [Path.Subpath]()
    func append(_ from: Float, _ to: Float) {
        guard to > from + 1e-6 else { return }
        var distance: Float = 0
        for (contour, length) in zip(path.subpaths, lengths) where length > 0 {
            let l = max(from, distance), h = min(to, distance + length)
            if l <= distance + 1e-6 && h >= distance + length - 1e-6 {
                result.append(contour)
            } else if h > l + 1e-6 {
                var ring = contour.points
                if contour.closed, let first = ring.first { ring.append(first) }
                let points = Shape.slicePolyline(ring, from: l - distance, to: h - distance)
                if points.count >= 2 { result.append(.init(points: points, closed: false)) }
            }
            distance += length
        }
    }
    append(a * total, min(1, b) * total)
    if b > 1 { append(0, (b - 1) * total) }
    return Path(subpaths: result)
}
