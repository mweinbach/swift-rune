// rune-core/src/vector/lottie/compose.rs
import Foundation
import RuneMotion

private struct LottieTimeline {
    var points: [(Float, TrackEasing)] = []
    var animated = 0
    var singleTrack: [(Float, TrackEasing)] = []

    init(capacity: Int) {
        points.reserveCapacity(capacity)
    }

    mutating func include<T: Equatable>(_ track: Track<T>) {
        if !track.isConstant {
            animated += 1
            if animated == 1 {
                singleTrack = track.keys.map { ($0.time, $0.easing) }
                points.append(contentsOf: singleTrack)
                return
            }
        }
        for key in track.keys { points.append((key.time, key.easing)) }
    }
}

extension LottieLowering {
    /// Merge animated components at their distinct times. Preserve the original easing
    /// when only one component moves, and resample overlapping curves in eight steps.
    private func compose<T>(_ timeline: LottieTimeline, sample: (Double) -> T) throws -> Track<T> {
        guard timeline.animated > 0 else { return Track(sample(0)) }
        let keys: [TrackKey<T>]
        if timeline.animated == 1 {
            keys = timeline.singleTrack.map { TrackKey($0.0, sample(Double($0.0)), easing: $0.1) }
        } else {
            let times = mergedTimes(timeline.points.map { Double($0.0) },
                                    subdivide: timeline.points.contains { $0.1 != .linear })
            try countKeys(max(0, times.count - timeline.points.count))
            keys = times.map { TrackKey(Float($0), sample($0)) }
        }
        return Track.tryFromKeys(keys) ?? Track(sample(0))
    }

    private func mergedTimes(_ times: [Double], subdivide: Bool) -> [Double] {
        var result: [Double] = []
        var previous: Double?
        for t in times.filter(\.isFinite).sorted() {
            let next = max(0, t)
            if let previous {
                let span = next - previous
                guard span > 1e-4 else { continue }
                if subdivide, result.count + 8 < limits.maxKeyframes {
                    for index in 1..<8 { result.append(previous + span * (Double(index) / 8)) }
                }
            }
            result.append(next)
            previous = next
        }
        return result
    }

    func combine(_ x: Track<Float>, _ y: Track<Float>) throws -> Track<Vec2> {
        var timeline = LottieTimeline(capacity: x.keyCount + y.keyCount)
        timeline.include(x)
        timeline.include(y)
        return try compose(timeline) { Vec2(x.sample($0), y.sample($0)) }
    }

    func transform(_ property: LottieJSON?, _ time: LottieTimeMap) throws -> (Track<VectorTransform2D>, Track<Float>) {
        guard let ks = property?.object else { return (Track(.identity), Track(1)) }
        let radians = Float.pi / 180
        let anchor = try vec(ks["a"], .zero, 1, time)
        let position = try vec(ks["p"], .zero, 1, time)
        let scale = try vec(ks["s"], Vec2(100, 100), 0.01, time)
        let rotation = try scalar(ks["r"] ?? ks["rz"], 0, radians, time)
        let skew = try scalar(ks["sk"], 0, radians, time)
        let axis = try scalar(ks["sa"], 0, radians, time)
        let opacity = try scalar(ks["o"], 100, 0.01, time)
        let count = anchor.keyCount + position.keyCount + scale.keyCount
            + rotation.keyCount + skew.keyCount + axis.keyCount
        var timeline = LottieTimeline(capacity: count)
        timeline.include(anchor)
        timeline.include(position)
        timeline.include(scale)
        timeline.include(rotation)
        timeline.include(skew)
        timeline.include(axis)
        let values = try compose(timeline) { t in
            let a = anchor.sample(t), p = position.sample(t)
            let sk = skew.sample(t), sa = axis.sample(t)
            let skew2D = abs(sk) > 1e-5 ? Vec2(-sk * cosf(sa), -sk * sinf(sa)) : .zero
            return VectorTransform2D(translate: Vec2(p.x - a.x, p.y - a.y), scale: scale.sample(t),
                                     rotate: rotation.sample(t), skew: skew2D, pivot: a)
        }
        return (values, opacity)
    }

    static func stopUnits(_ count: Int) -> Int { count > 2 ? (count + 3) / 4 : 0 }

    private func decodeStops(_ raw: [LottieJSON], _ count: Int) throws -> [(Float, Color)] {
        try walk(raw.count)
        let numbers = raw.compactMap(\.float)
        let colors = min(numbers.count / 4, count, 64)
        guard colors > 0 else { return [] }
        let start = min(numbers.count / 4, count) * 4
        let pairs = count > numbers.count / 4 ? 0 : min((numbers.count - start) / 2, 64)
        var alpha: [(Float, Float)] = []
        for j in 0..<pairs {
            let i = start + j * 2
            alpha.append((vectorAlpha(numbers[i]), vectorAlpha(numbers[i + 1])))
        }
        func opacity(_ position: Float) -> Float {
            guard let first = alpha.first, let last = alpha.last else { return 1 }
            if position <= first.0 { return first.1 }
            if position >= last.0 { return last.1 }
            for i in 1..<alpha.count where position <= alpha[i].0 {
                let a = alpha[i - 1], b = alpha[i], span = b.0 - a.0
                let u = span > 1e-6 ? vectorAlpha((position - a.0) / span) : 1
                return a.1 + (b.1 - a.1) * u
            }
            return last.1
        }
        var stops: [(Float, Color)] = []
        for i in stride(from: 0, to: colors * 4, by: 4) {
            let offset = vectorAlpha(numbers[i])
            let color = Color.srgb(vectorAlpha(numbers[i + 1]), vectorAlpha(numbers[i + 2]),
                                   vectorAlpha(numbers[i + 3]), opacity(offset))
            stops.append((offset, color))
        }
        return stops
    }

    func gradient(_ item: LottieObject, _ time: LottieTimeMap) throws -> Track<ShapeGradient> {
        typealias Stops = [(Float, Color)]
        let radial = item["t"]?.int == 2
        let start = try vec(item["s"], .zero, 1, time)
        let end = try vec(item["e"], Vec2(100, 0), 1, time)
        let fallback = Track(ShapeGradient.linear(.zero, Vec2(1, 0), Stops()))
        guard let g = item["g"]?.object, let property = g["k"]?.object else { return fallback }
        checkExpression(property)
        guard let value = property["k"] else { return fallback }
        let colorCount = max(0, g["p"]?.int ?? 0)
        var frames: [(time: Double, stops: Stops, easing: TrackEasing)] = []
        if property.isAnimated {
            guard let array = value.array else { return fallback }
            try checkTrack(array.count)
            for (i, entry) in array.enumerated() {
                guard let key = entry.object, let frame = key["t"]?.double else { continue }
                let raw = key["s"]?.array ?? array.element(i - 1)?.object?["e"]?.array ?? []
                frames.append((time.seconds(frame), try decodeStops(raw, colorCount), key.easing))
            }
        } else {
            frames.append((0, try decodeStops(value.array ?? [], colorCount), .linear))
        }
        func build(_ a: Vec2, _ b: Vec2, _ stops: Stops) -> ShapeGradient {
            radial ? .radial(a, radius: max(1e-4, hypotf(b.x - a.x, b.y - a.y)), stops) : .linear(a, b, stops)
        }
        let units = Self.stopUnits(frames.map { $0.stops.count }.max() ?? 0)
        if frames.count <= 1, start.isConstant, end.isConstant {
            try countKeys(units)
            return Track(build(start.sample(0), end.sample(0), frames.first?.stops ?? []))
        }
        var times = start.keys.map { Double($0.time) } + end.keys.map { Double($0.time) }
        times.append(contentsOf: frames.map(\.time).filter { $0 >= 0 })
        let merged = mergedTimes(times.isEmpty ? [0] : times, subdivide: true)
        let baseKeys = start.keyCount + end.keyCount + (property.isAnimated ? frames.count : 0)
        try countKeys(max(0, merged.count - baseKeys))
        try countKeys(units, copies: merged.count)
        var segment = 0
        func sample(_ t: Double) -> Stops {
            guard let first = frames.first, let last = frames.last else { return [] }
            if frames.count == 1 || t <= first.time + 1e-6 { return first.stops }
            if t >= last.time - 1e-6 { return last.stops }
            while segment + 1 < frames.count, frames[segment + 1].time <= t + 1e-6 { segment += 1 }
            guard segment + 1 < frames.count else { return last.stops }
            let a = frames[segment], b = frames[segment + 1], span = b.time - a.time
            if span <= 1e-6 { return b.stops }
            let eased = a.easing.eval((t - a.time) / span, span)
            let g0 = build(.zero, Vec2(1, 0), a.stops), g1 = build(.zero, Vec2(1, 0), b.stops)
            return g0.lerp(g1, eased).stops.map { ($0.offset, $0.color) }
        }
        let keys = merged.map { t in TrackKey(Float(t), build(start.sample(t), end.sample(t), sample(t))) }
        return Track.tryFromKeys(keys) ?? fallback
    }
}
