import Foundation

/// One box-shadow keyframe at elapsed seconds (`rune_motion::ShadowBeat`, `sequence.rs`).
/// Easing belongs to the segment arriving here.
public struct ShadowBeat: Sendable, Equatable {
    public var at: Double
    /// Horizontal offset in points.
    public var x: Float
    /// Vertical offset in points.
    public var y: Float
    /// CSS blur radius in points (`2σ`, `>= 0.0`).
    public var blur: Float
    /// Spread radius in points (positive expands, negative contracts).
    public var spread: Float
    /// Multiplier on the authored shadow's alpha (`0.0...1.0`, default `1.0`).
    public var alpha: Float
    public var easing: Easing

    /// `ShadowBeat::new`: no offset, blur or spread, full alpha, ease-in-out arrival.
    public init(
        at: Double,
        x: Float = 0.0,
        y: Float = 0.0,
        blur: Float = 0.0,
        spread: Float = 0.0,
        alpha: Float = 1.0,
        easing: Easing = .easeInOut
    ) {
        self.at = at
        self.x = x
        self.y = y
        self.blur = blur
        self.spread = spread
        self.alpha = alpha
        self.easing = easing
    }

    /// `ShadowBeat::offset`.
    public func offset(_ x: Float, _ y: Float) -> ShadowBeat {
        var copy = self
        copy.x = x
        copy.y = y
        return copy
    }

    /// `ShadowBeat::x`.
    public func x(_ value: Float) -> ShadowBeat {
        var copy = self
        copy.x = value
        return copy
    }

    /// `ShadowBeat::y`.
    public func y(_ value: Float) -> ShadowBeat {
        var copy = self
        copy.y = value
        return copy
    }

    /// `ShadowBeat::blur`.
    public func blur(_ value: Float) -> ShadowBeat {
        var copy = self
        copy.blur = value
        return copy
    }

    /// `ShadowBeat::spread`.
    public func spread(_ value: Float) -> ShadowBeat {
        var copy = self
        copy.spread = value
        return copy
    }

    /// `ShadowBeat::alpha`.
    public func alpha(_ value: Float) -> ShadowBeat {
        var copy = self
        copy.alpha = value
        return copy
    }

    /// `ShadowBeat::easing`.
    public func easing(_ value: Easing) -> ShadowBeat {
        var copy = self
        copy.easing = value
        return copy
    }
}

/// A box-shadow keyframe sequence (offset, blur, spread and alpha multiplier)
/// (`rune_motion::ShadowSequence`): one-shot holding its final pose by default, returning to the
/// element's resting shadow with `release()`, or looping continuously with `repeating()` (for
/// example a ringing call avatar pulse).
public struct ShadowSequence: Sendable, Equatable {
    public private(set) var frames: [ShadowBeat]
    public internal(set) var delay: Double
    internal var mode: SequenceMode
    /// Sample cadence in Hz; `Cycle.DISPLAY_RATE` samples every display frame.
    public internal(set) var fps: Float

    /// `ShadowSequence::new`. Requires at least two poses starting at zero, strictly increasing
    /// finite times, finite offsets/spread, and non-negative finite blur and alpha.
    public init(frames: [ShadowBeat]) {
        precondition(frames.count >= 2 && frames[0].at == 0.0, "shadow keyframes need at least two poses, starting at zero")
        precondition(
            zip(frames, frames.dropFirst()).allSatisfy { $1.at.isFinite && $1.at > $0.at },
            "shadow keyframe times must increase"
        )
        precondition(
            frames.allSatisfy {
                $0.x.isFinite && $0.y.isFinite
                    && $0.blur.isFinite && $0.blur >= 0.0
                    && $0.spread.isFinite
                    && $0.alpha.isFinite && $0.alpha >= 0.0
            },
            "invalid shadow keyframe pose"
        )
        self.frames = frames
        self.delay = 0.0
        self.mode = .hold
        self.fps = Cycle.DISPLAY_RATE
    }

    public func delay(_ seconds: Double) -> ShadowSequence {
        precondition(seconds.isFinite && seconds >= 0.0, "shadow sequence delay must be finite and non-negative")
        var copy = self
        copy.delay = seconds
        return copy
    }

    /// Return the element to its resting `El.boxShadow` when this one-shot isn't playing.
    public func release() -> ShadowSequence {
        var copy = self
        copy.mode = .release
        return copy
    }

    /// Loop the shadow sequence continuously (like CSS `animation-iteration-count: infinite`).
    /// Under Reduce Motion it holds its calm first pose; removing it cools smoothly back to rest.
    public func repeating() -> ShadowSequence {
        var copy = self
        copy.mode = .repeating
        return copy
    }

    /// Sample cadence in Hz, defaulting to `Cycle.DISPLAY_RATE` (`0.0`, every display frame,
    /// still respecting window `ambient_fps`). Positive finite values clamp to `>= 1.0` Hz;
    /// non-positive or non-finite values return to display-rate sampling.
    public func fps(_ fps: Float) -> ShadowSequence {
        var copy = self
        copy.fps = normalizeSequenceFps(fps)
        return copy
    }

    public var isRepeating: Bool {
        mode == .repeating
    }

    public var isReleasing: Bool {
        mode == .release
    }

    public var duration: Double {
        frames[frames.count - 1].at
    }

    /// The shadow pose at rest: a holding one-shot's last beat, a `release()` one-shot's neutral
    /// beat, or a repeating one's first beat.
    public func rest() -> ShadowBeat {
        switch mode {
        case .hold:
            return frames[frames.count - 1]
        case .release:
            return ShadowBeat(at: duration)
        case .repeating:
            return frames[0]
        }
    }

    /// `ShadowSequence::sample`: the eased pose at `elapsed` seconds; blur clamps to `>= 0` and
    /// alpha to `0...1`.
    public func sample(elapsed: Double) -> ShadowBeat {
        if elapsed <= 0.0 { return frames[0] }
        for i in 1..<frames.count where elapsed < frames[i].at {
            let a = frames[i - 1]
            let b = frames[i]
            let t = b.easing.sample(Float((elapsed - a.at) / (b.at - a.at)))
            @inline(__always) func lerp(_ x: Float, _ y: Float) -> Float { x + (y - x) * t }
            return ShadowBeat(
                at: elapsed,
                x: lerp(a.x, b.x),
                y: lerp(a.y, b.y),
                blur: max(0.0, lerp(a.blur, b.blur)),
                spread: lerp(a.spread, b.spread),
                alpha: min(max(lerp(a.alpha, b.alpha), 0.0), 1.0),
                easing: b.easing
            )
        }
        return frames[frames.count - 1]
    }
}
