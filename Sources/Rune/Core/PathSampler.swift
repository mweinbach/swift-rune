import Foundation
import RuneMotion

/// A point on a flattened path. The unit tangent and its clockwise angle in
/// radians follow the path forward in screen coordinates.
public struct PathSample: Sendable, Equatable {
    public let point: Vec2
    public let tangent: Vec2
    public let angle: Float

    public init(point: Vec2, tangent: Vec2, angle: Float) {
        self.point = point
        self.tangent = tangent
        self.angle = angle
    }
}

private struct PathSegment: Sendable {
    let a: Vec2
    let b: Vec2
    let tangent: Vec2
    let angle: Float
    let start: Double
    let end: Double
    let length: Double

    init(_ a: Vec2, _ b: Vec2, start: Double, length: Double) {
        self.a = a
        self.b = b
        self.start = start
        self.end = start + length
        self.length = length
        let dx = Double(b.x) - Double(a.x), dy = Double(b.y) - Double(a.y)
        tangent = Vec2(Float(dx / length), Float(dy / length))
        angle = Float(atan2(dy, dx))
    }

    func sample(_ distance: Double) -> PathSample {
        let t = Float(min(1, max(0, (distance - start) / length)))
        func lerp(_ x: Float, _ y: Float) -> Float {
            let delta = y - x
            if delta.isFinite { return x + delta * t }
            return Float(Double(x) + (Double(y) - Double(x)) * Double(t))
        }
        return PathSample(point: Vec2(lerp(a.x, b.x), lerp(a.y, b.y)), tangent: tangent, angle: angle)
    }
}

/// A cumulative segment table for repeated O(log n) distance queries. Applying
/// the view-box transform first keeps tangents and distances in drawn pixels.
public struct PathSampler: Sendable {
    private let segments: [PathSegment]
    public let length: Float

    public init() {
        segments = []
        length = 0
    }

    fileprivate init(_ path: Path, origin: Vec2, scale: Vec2) {
        var rows: [PathSegment] = []
        var total: Double = 0
        rows.reserveCapacity(path.subpaths.reduce(0) { $0 + $1.points.count })
        path.forEachSegment(origin: origin, scale: scale) { a, b, len in
            rows.append(PathSegment(a, b, start: total, length: len))
            total += len
        }
        segments = rows
        length = Path.finiteLength(total)
    }

    /// A shared vertex belongs to the segment ending there.
    public func sampleAt(_ distance: Float) -> PathSample? {
        guard distance.isFinite, distance >= 0, length > 0, distance <= length else { return nil }
        let d = Double(distance)
        var lower = 0, upper = segments.count - 1
        while lower < upper {
            let mid = lower + (upper - lower) / 2
            if segments[mid].end < d { lower = mid + 1 } else { upper = mid }
        }
        return segments[lower].sample(d)
    }
}

public extension Path {
    /// Builds an open circular arc with angles in radians, positive clockwise.
    /// Subdivision caps chord error at a quarter point for ordinary radii and
    /// limits work to 4,096 segments for extreme values and multiple turns.
    static func arc(center: Vec2, radius: Float, startAngle: Float, endAngle: Float) -> Path {
        guard center.x.isFinite, center.y.isFinite, radius.isFinite, radius > 0,
              startAngle.isFinite, endAngle.isFinite, endAngle != startAngle else { return Path() }
        let start = Double(startAngle), sweep = Double(endAngle) - start
        let r = Double(radius)
        let maxStep = Double.pi / 36
        let chordStep = r > 0.25 ? 2 * acos(1 - 0.25 / r) : maxStep
        let step = max(0.001, min(chordStep, maxStep))
        let count = Int(min(4096, max(1, ceil(abs(sweep) / step))))
        var points: [Vec2] = []
        points.reserveCapacity(count + 1)
        for i in 0...count {
            let angle = i == count ? Double(endAngle) : start + sweep * (Double(i) / Double(count))
            let x = Float(Double(center.x) + r * cos(angle)), y = Float(Double(center.y) + r * sin(angle))
            guard x.isFinite && y.isFinite else { return Path() }
            points.append(Vec2(x, y))
        }
        return Path(subpaths: [Subpath(points: points, closed: false)])
    }

    static func arc(center: [Float], radius: Float, startAngle: Float, endAngle: Float) -> Path {
        guard center.count >= 2 else { return Path() }
        return arc(center: Vec2(center[0], center[1]), radius: radius, startAngle: startAngle, endAngle: endAngle)
    }

    static func arc(_ center: Vec2, _ radius: Float, _ startAngle: Float, _ endAngle: Float) -> Path {
        arc(center: center, radius: radius, startAngle: startAngle, endAngle: endAngle)
    }

    static func arc(_ center: [Float], _ radius: Float, _ startAngle: Float, _ endAngle: Float) -> Path {
        arc(center: center, radius: radius, startAngle: startAngle, endAngle: endAngle)
    }

    var isEmpty: Bool { subpaths.isEmpty }

    /// Bounding box of finite points as [x, y, width, height].
    var bounds: SIMD4<Float>? {
        var left = Float.infinity, right = -Float.infinity
        var top = Float.infinity, bottom = -Float.infinity
        for subpath in subpaths {
            for p in subpath.points where p.x.isFinite && p.y.isFinite {
                left = min(left, p.x)
                top = min(top, p.y)
                right = max(right, p.x)
                bottom = max(bottom, p.y)
            }
        }
        guard left <= right && top <= bottom else { return nil }
        return SIMD4(left, top, right - left, bottom - top)
    }

    var length: Float {
        var total = 0.0
        forEachSegment { _, _, len in total += len }
        return Self.finiteLength(total)
    }

    /// A single pass needs no segment table. Use transformedSampler for a
    /// sequence of samples from the same path.
    func sampleAt(_ distance: Float) -> PathSample? {
        guard distance.isFinite && distance >= 0 else { return nil }
        let d = Double(distance)
        var total = 0.0
        var hit: PathSample?
        var last: (Vec2, Vec2, Double)?
        forEachSegment { a, b, len in
            if hit == nil && d <= total + len {
                hit = PathSegment(a, b, start: total, length: len).sample(d)
            }
            last = (a, b, len)
            total += len
        }
        if let hit { return hit }
        // Conversion of the accumulated length back to Float may round up.
        guard let (a, b, len) = last, distance <= Self.finiteLength(total) else { return nil }
        return PathSegment(a, b, start: 0, length: len).sample(len)
    }

    func transformedSampler(origin: Vec2, scale: Vec2) -> PathSampler {
        guard origin.x.isFinite, origin.y.isFinite, scale.x.isFinite, scale.y.isFinite,
              scale.x != 0 || scale.y != 0 else { return PathSampler() }
        return PathSampler(self, origin: origin, scale: scale)
    }

    fileprivate static func finiteLength(_ value: Double) -> Float {
        let length = Float(value)
        return length.isFinite && length > 0 ? length : 0
    }

    fileprivate func forEachSegment(
        origin: Vec2 = .zero, scale: Vec2 = Vec2(1, 1), _ visit: (Vec2, Vec2, Double) -> Void
    ) {
        func transformed(_ p: Vec2) -> Vec2 {
            Vec2(origin.x + p.x * scale.x, origin.y + p.y * scale.y)
        }
        func emit(_ a: Vec2, _ b: Vec2) {
            guard a.x.isFinite, a.y.isFinite, b.x.isFinite, b.y.isFinite else { return }
            let len = hypot(Double(b.x) - Double(a.x), Double(b.y) - Double(a.y))
            if len > 0 && len.isFinite { visit(a, b, len) }
        }
        for subpath in subpaths where subpath.points.count >= 2 {
            let first = transformed(subpath.points[0])
            var previous = first
            for p in subpath.points.dropFirst() {
                let next = transformed(p)
                emit(previous, next)
                previous = next
            }
            if subpath.closed { emit(previous, first) }
        }
    }
}

extension Path {
    static func mixBits(_ h: UInt64, _ value: UInt64) -> UInt64 {
        (((h << 5) | (h >> 59)) ^ value) &* 0x517c_c1b7_2722_0a95
    }

    static func bits(_ point: Vec2) -> UInt64 {
        UInt64(point.x.bitPattern) | UInt64(point.y.bitPattern) << 32
    }

    func hashBits() -> UInt64 {
        var h = Self.mixBits(0, UInt64(subpaths.count))
        for subpath in subpaths {
            h = Self.mixBits(h, subpath.closed ? 1 : 0)
            h = Self.mixBits(h, UInt64(subpath.points.count))
            for p in subpath.points { h = Self.mixBits(h, Self.bits(p)) }
        }
        return h
    }

    func eqBits(_ other: Self) -> Bool {
        subpaths.elementsEqual(other.subpaths) { lhs, rhs in
            lhs.closed == rhs.closed && lhs.points.elementsEqual(rhs.points) { Self.bits($0) == Self.bits($1) }
        }
    }

    var retainedBytes: Int {
        subpaths.reduce(subpaths.capacity * MemoryLayout<Subpath>.stride) {
            $0 + $1.points.capacity * MemoryLayout<Vec2>.stride
        }
    }
}
