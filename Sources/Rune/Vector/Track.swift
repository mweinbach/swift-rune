import RuneMotion

/// Float key times are compared against a Double playback clock.
func vectorTimeEpsilon(_ time: Double) -> Double { max(1e-7, abs(time) * 1e-7) }

public enum TrackEasing: Sendable, Hashable {
    case hold
    case linear
    case curve(Easing)
    case spring(Spring)

    public init(_ easing: Easing) { self = easing == .linear ? .linear : .curve(easing) }
    public init(_ spring: Spring) { self = .spring(spring) }

    public func eval(_ fraction: Double, _ duration: Double) -> Float {
        let u = fraction.isFinite ? min(1, max(0, fraction)) : 0
        switch self {
        case .hold: return u >= 1 ? 1 : 0
        case .linear: return Float(u)
        case .curve(let curve): return curve.sample(Float(u))
        case .spring(let spring):
            if u <= 0 { return 0 }
            if u >= 1 || !duration.isFinite || duration <= 0 { return 1 }
            return spring.sample(from: 0, velocity: 0, target: 1, at: Float(u * duration)).position
        }
    }
}

public struct TrackKey<Value: Sendable>: Sendable {
    public var time: Float
    public var value: Value
    /// Interpolation to the next key.
    public var easing: TrackEasing

    public init(_ time: Float, _ value: Value, easing: TrackEasing = .linear) {
        self.time = time.isFinite ? max(0, time) : time
        self.value = value
        self.easing = easing
    }

    public static func withEasing(_ time: Float, _ value: Value, _ easing: TrackEasing) -> Self {
        Self(time, value, easing: easing)
    }
}

extension TrackKey: Equatable where Value: Equatable {}
extension TrackKey: Hashable where Value: Hashable {}

/// Whether another sample in the current direction can change the picture.
public enum TrackActivity: Equatable, Sendable {
    case `static`
    case holdUntil(Double)
    case changing

    public func merge(_ other: Self, forward: Bool) -> Self {
        switch (self, other) {
        case (.changing, _), (_, .changing): .changing
        case let (.holdUntil(a), .holdUntil(b)): .holdUntil(forward ? min(a, b) : max(a, b))
        case (.static, _): other
        case (_, .static): self
        }
    }
}

/// A constant has no allocation for keys. Keyed tracks preserve insertion
/// order at coincident times, so the last key wins at an instantaneous cut.
public struct Track<Value: Sendable>: Sendable {
    private var initial: Value
    public private(set) var keys: [TrackKey<Value>]

    public init(_ value: Value) {
        initial = value
        keys = []
    }

    public static func constant(_ value: Value) -> Self { Self(value) }

    public static func at(_ time: Float, _ value: Value) -> Self {
        var track = Self(value)
        track.keys = [TrackKey(time.isFinite ? time : 0, value)]
        return track
    }

    public static func tryFromKeys<S: Sequence>(_ input: S) -> Self? where S.Element == TrackKey<Value> {
        var keys = input.filter { $0.time.isFinite }
        for index in keys.indices where keys[index].time < 0 { keys[index].time = 0 }
        keys.sort { $0.time < $1.time }
        guard let first = keys.first else { return nil }
        var track = Self(first.value)
        track.keys = keys
        return track
    }

    public consuming func to(_ time: Float, _ value: Value, _ easing: TrackEasing) -> Self {
        let key = TrackKey(time.isFinite ? time : 0, value)
        if keys.isEmpty { keys.append(TrackKey(0, initial)) }
        let i = duration <= key.time ? keys.endIndex : upperBound(Double(key.time), tolerance: false)
        if i > 0 { keys[i - 1].easing = easing } else { initial = value }
        keys.insert(key, at: i)
        return self
    }

    public consuming func linear(_ time: Float, _ value: Value) -> Self { to(time, value, .linear) }
    public consuming func eased(_ time: Float, _ value: Value, _ easing: Easing) -> Self {
        to(time, value, TrackEasing(easing))
    }
    public consuming func spring(_ time: Float, _ value: Value, _ spring: Spring) -> Self {
        to(time, value, .spring(spring))
    }
    public consuming func hold(_ time: Float, _ value: Value) -> Self { to(time, value, .hold) }
    public var asConstant: Value? { keys.isEmpty ? initial : nil }
    public var keyCount: Int { keys.count }
    public var duration: Float { keys.last?.time ?? 0 }

    func upperBound(_ time: Double, tolerance: Bool = true) -> Int {
        var lo = 0, hi = keys.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            let keyTime = Double(keys[mid].time)
            if keyTime <= time + (tolerance ? vectorTimeEpsilon(keyTime) : 0) { lo = mid + 1 }
            else { hi = mid }
        }
        return lo
    }
}

extension Track: Equatable where Value: Equatable {}
extension Track: Hashable where Value: Hashable {}

extension Track where Value: Equatable {
    public var isConstant: Bool { keys.dropFirst().allSatisfy { $0.value == initial } }

    public func activityAt(_ seconds: Double, forward: Bool = true) -> TrackActivity {
        guard keys.count > 1, !isConstant else { return .static }
        let t = seconds.isFinite ? max(0, seconds) : 0
        let start = Double(keys[0].time), end = Double(duration)
        if forward {
            if t + vectorTimeEpsilon(start) < start { return .holdUntil(start) }
            if t + vectorTimeEpsilon(end) >= end { return .static }
            let segment = max(0, upperBound(t) - 1)
            for j in segment..<(keys.count - 1) {
                let a = keys[j], b = keys[j + 1]
                if a.value == b.value { continue }
                if a.easing == .hold { return .holdUntil(Double(b.time)) }
                if j > segment { return .holdUntil(Double(a.time)) }
                let span = Double(b.time) - Double(a.time)
                if case .curve(let easing) = a.easing, span > 1e-9,
                   let next = easing.flatSegmentEnd(min(1, max(0, (t - Double(a.time)) / span))) {
                    return .holdUntil(Double(a.time) + next * span)
                }
                return .changing
            }
        } else {
            if t > end + vectorTimeEpsilon(end) { return .holdUntil(end) }
            if t <= start + vectorTimeEpsilon(start) { return .static }
            var i = keys.count - 2
            while i > 0 {
                let key = Double(keys[i].time)
                if key < t - vectorTimeEpsilon(key) { break }
                i -= 1
            }
            let a = keys[i], b = keys[i + 1]
            if a.value != b.value {
                let boundary = Double(b.time)
                if a.easing != .hold || abs(t - boundary) <= vectorTimeEpsilon(boundary) { return .changing }
            }
            while i > 0 {
                if keys[i - 1].value != a.value { return .holdUntil(Double(keys[i].time)) }
                i -= 1
            }
        }
        return .static
    }
}

extension Track where Value: VectorLerp {
    public func sample(_ seconds: Double) -> Value {
        guard keys.count > 1 else { return initial }
        let t = seconds.isFinite ? max(0, seconds) : 0
        let first = Double(keys[0].time)
        if t + vectorTimeEpsilon(first) <= first { return initial }
        let index = max(1, upperBound(t))
        guard index < keys.count else { return keys[keys.count - 1].value }
        let a = keys[index - 1], b = keys[index]
        let span = Double(b.time) - Double(a.time)
        guard span > 1e-9 else { return b.value }
        return a.value.lerp(b.value, a.easing.eval((t - Double(a.time)) / span, span))
    }
}
