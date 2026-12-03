import Foundation

/// A single pose at elapsed seconds along a `MotionSequence`.
public struct Beat: Sendable, Equatable {
    public var at: Double
    public var opacity: Float
    public var scale: Float
    /// Offset in points from where layout put the element, like CSS `translate`.
    public var translate: Vec2
    /// Clockwise radians about the element's origin, like CSS `rotate`.
    public var rotate: Float
    public var easing: Easing

    public init(
        at: Double,
        opacity: Float = 1.0,
        scale: Float = 1.0,
        translate: Vec2 = .zero,
        rotate: Float = 0.0,
        easing: Easing = .easeInOut
    ) {
        self.at = at
        self.opacity = opacity
        self.scale = max(0, scale)
        self.translate = translate
        self.rotate = rotate
        self.easing = easing
    }

    public func opacity(_ value: Float) -> Beat {
        var copy = self
        copy.opacity = value
        return copy
    }

    public func scale(_ value: Float) -> Beat {
        var copy = self
        copy.scale = max(0, value)
        return copy
    }

    /// Move the element by `(x, y)` points, like CSS `translate: x y`, on top of its `El.offset`.
    public func translate(_ x: Float, _ y: Float) -> Beat {
        var copy = self
        copy.translate = Vec2(x, y)
        return copy
    }

    /// Move the element by `offset` points, like CSS `translate`, on top of its `El.offset`.
    public func translate(_ offset: Vec2) -> Beat {
        var copy = self
        copy.translate = offset
        return copy
    }

    /// Turn the element `radians` clockwise about its origin, like CSS `rotate`, on top of its `El.rotate`.
    public func rotate(_ radians: Float) -> Beat {
        var copy = self
        copy.rotate = radians
        return copy
    }

    public func easing(_ value: Easing) -> Beat {
        var copy = self
        copy.easing = value
        return copy
    }
}

internal enum SequenceMode: Sendable, Equatable {
    /// One-shot that holds its first beat during `delay` and its last beat after ending.
    case hold
    /// One-shot that leaves the element at its own pose when not playing (CSS `animation-fill-mode: none`).
    case release
    /// Loops continuously until removed (CSS `animation-iteration-count: infinite`).
    case repeating
}

/// An opacity/scale/translate/rotate keyframe sequence: one-shot holding its final pose by
/// default, releasing back to the element's own pose with `release()`, or looping continuously
/// with `repeating()`.
public struct MotionSequence: Sendable, Equatable {
    public var frames: [Beat]
    public var delay: Double
    internal var mode: SequenceMode
    /// Sample cadence in Hz (`Sequence::fps`); `Cycle.DISPLAY_RATE` samples every display frame.
    public internal(set) var fps: Float

    public init(frames: [Beat], delay: Double = 0.0) {
        self.frames = frames.sorted { $0.at < $1.at }
        self.delay = max(0.0, delay)
        self.mode = .hold
        self.fps = Cycle.DISPLAY_RATE
    }

    /// Sample cadence in Hz, defaulting to `Cycle.DISPLAY_RATE` (`0.0`, every display frame,
    /// still respecting window `ambient_fps`). Positive finite values clamp to `>= 1.0` Hz;
    /// non-positive or non-finite values return to display-rate sampling (`Sequence::fps`).
    public func fps(_ fps: Float) -> MotionSequence {
        var copy = self
        copy.fps = normalizeSequenceFps(fps)
        return copy
    }

    public func delay(_ seconds: Double) -> MotionSequence {
        precondition(seconds.isFinite && seconds >= 0.0, "sequence delay must be finite and non-negative")
        var copy = self
        copy.delay = seconds
        return copy
    }

    /// Return the element to its own opacity, scale, offset and rotation when this one-shot isn't
    /// playing (before a `delay`, after the last beat, under Reduce Motion, or on settle),
    /// instead of holding its beats (like CSS `animation-fill-mode: none`).
    public func release() -> MotionSequence {
        var copy = self
        copy.mode = .release
        return copy
    }

    /// Loop the sequence continuously instead of holding its final pose (like CSS
    /// `animation-iteration-count: infinite`).
    public func repeating() -> MotionSequence {
        var copy = self
        copy.mode = .repeating
        return copy
    }

    public var isRepeating: Bool {
        mode == .repeating
    }

    public var isReleasing: Bool {
        mode == .release
    }

    public var duration: Double {
        frames.last?.at ?? 0.0
    }

    /// Whether any beat moves the element (a translate or a rotate), so the runtime drives
    /// its offset and rotation from this sequence.
    public var moves: Bool {
        frames.contains { $0.translate != .zero || $0.rotate != 0.0 }
    }

    /// The pose the sequence rests at when it isn't playing: a holding one-shot's last beat, a
    /// `release()` one-shot's neutral pose, or a repeating one's first beat.
    public func rest() -> Beat {
        switch mode {
        case .hold:
            return frames.last ?? Beat(at: duration)
        case .release:
            return Beat(at: duration)
        case .repeating:
            return frames.first ?? Beat(at: 0.0)
        }
    }

    public func sample(elapsed: Double) -> Beat {
        guard !frames.isEmpty else { return Beat(at: elapsed) }
        if elapsed <= frames[0].at { return frames[0] }
        for i in 1..<frames.count {
            let a = frames[i - 1]
            let b = frames[i]
            if elapsed < b.at {
                let span = b.at - a.at
                if span <= 1e-9 { return b }
                let t = b.easing.sample(Float((elapsed - a.at) / span))
                @inline(__always) func lerp(_ x: Float, _ y: Float) -> Float { x + (y - x) * t }
                return Beat(
                    at: elapsed,
                    opacity: lerp(a.opacity, b.opacity),
                    scale: max(0, lerp(a.scale, b.scale)),
                    translate: Vec2(lerp(a.translate.x, b.translate.x), lerp(a.translate.y, b.translate.y)),
                    rotate: lerp(a.rotate, b.rotate),
                    easing: b.easing
                )
            }
        }
        return frames[frames.count - 1]
    }
}

/// `normalize_sequence_fps`: positive finite rates clamp to `>= 1.0` Hz; anything else is
/// `Cycle.DISPLAY_RATE`.
internal func normalizeSequenceFps(_ fps: Float) -> Float {
    if fps.isFinite && fps > 0.0 {
        return fps < 1.0 ? 1.0 : fps
    }
    return Cycle.DISPLAY_RATE
}

/// A looping opacity curve sampled from wall clock time: `stops` are `(fraction 0...1, opacity)` pairs
/// interpolated linearly; this element is at `frac(t / period - phase)`. Every cycle with the same
/// period stays in phase. Reduced motion holds `still`. Use `Cycle.DISPLAY_RATE` for a continuous
/// sweep, or a positive `fps` for an intentionally stepped indicator (`cycle.rs`, #965).
public struct Cycle: Sendable, Equatable {
    /// Sample on the host's display frames, without arming an independent timer (`Cycle::DISPLAY_RATE`).
    public static let DISPLAY_RATE: Float = 0.0
    /// Swift-style alias of `DISPLAY_RATE`.
    public static var displayRate: Float { DISPLAY_RATE }


    public var period: Float
    public var phase: Float
    public var stops: [(fraction: Float, opacity: Float)]
    public var still: Float
    public var fps: Float

    public init(
        period: Float,
        phase: Float = 0.0,
        stops: [(fraction: Float, opacity: Float)],
        still: Float = 1.0,
        fps: Float = 30.0
    ) {
        self.period = max(period, 1e-4)
        self.phase = phase
        self.stops = stops
        self.still = still
        self.fps = fps
    }

    public static func == (lhs: Cycle, rhs: Cycle) -> Bool {
        lhs.period == rhs.period &&
            lhs.phase == rhs.phase &&
            lhs.still == rhs.still &&
            lhs.fps == rhs.fps &&
            lhs.stops.count == rhs.stops.count &&
            zip(lhs.stops, rhs.stops).allSatisfy { $0.fraction == $1.fraction && $0.opacity == $1.opacity }
    }

    /// A stepped cycle's timer interval (`Cycle::frame_interval`): `nil` at `DISPLAY_RATE`, so the
    /// cycle follows host frames, else `1 / max(fps, 1)` computed in `Float` as upstream does.
    public func frameInterval() -> Double? {
        guard fps != Self.DISPLAY_RATE else { return nil }
        return Double(Float(1.0) / max(fps, 1.0))
    }

    public func sample(at t: Double) -> Float {
        guard !stops.isEmpty else { return 1.0 }
        let raw = t / Double(period) - Double(phase)
        let x = Float(raw - floor(raw))
        for i in 0..<stops.count {
            if stops[i].fraction >= x {
                if i == 0 { return stops[0].opacity }
                let (x0, v0) = stops[i - 1]
                let (x1, v1) = stops[i]
                return v0 + (v1 - v0) * (x - x0) / max(x1 - x0, 1e-6)
            }
        }
        return stops.last?.opacity ?? 1.0
    }
}
