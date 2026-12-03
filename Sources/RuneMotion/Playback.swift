// Port of upstream `crates/rune-motion/src/playback.rs` (upstream 2ba27b264):
// renderer-agnostic interactive playback controls and timeline cursor for animated vector
// graphics (such as monochrome SMIL SVG icons).
//
// Composes cleanly with `AnimRate`: `AnimPlayback` declares how a clip plays, pauses, loops,
// reverses, restarts, or seeks to an explicit progress/timestamp, while `PlaybackClock` advances
// per-instance clip time continuously across mid-flight transitions.

/// How clock-driven playback repeats at clip boundaries (`rune_motion::AnimLoop`).
public enum AnimLoop: Sendable, Hashable {
    /// Play once to the target endpoint (`duration` when forward, `0.0` when reversed) and hold.
    case once
    /// Repeat continuously, wrapping modulo `duration` in either direction.
    case loop
    /// Alternate forward and reverse continuously (`0 -> duration -> 0 -> ...`).
    case pingPong

    /// `AnimLoop::default()` (`Once`).
    public static let `default`: AnimLoop = .once
}

/// Internal playback mode (`playback.rs` `PlaybackMode`).
@usableFromInline
internal enum AnimPlaybackMode: Sendable {
    /// Default clip behavior: indefinite clips run lockstep on the runtime clock; finite clips run
    /// once from mount time; reduced motion holds the resting `t = 0` pose.
    case auto
    /// Clock-driven playback at `speed` under `loopMode`.
    case play
    /// Hold the current playback position (or `0.0` if never started).
    case pause
    /// Hold at an explicit normalized progress in `0.0...1.0` of clip duration.
    case progress(Float)
    /// Hold at an explicit timestamp in seconds (`>= 0.0`).
    case seconds(Float)

    @inline(__always)
    var disc: UInt8 {
        switch self {
        case .auto: return 0
        case .play: return 1
        case .pause: return 2
        case .progress: return 3
        case .seconds: return 4
        }
    }

    @inline(__always)
    var payloadBits: UInt32 {
        switch self {
        case .progress(let v), .seconds(let v): return v.bitPattern
        case .auto, .play, .pause: return 0
        }
    }
}

@inline(__always)
private func playbackNormZero(_ v: Float) -> Float {
    v == 0.0 ? 0.0 : v
}

@inline(__always)
private func playbackNormProgress(_ p: Float) -> Float {
    if !p.isFinite {
        return (p.sign == .plus && !p.isNaN) ? 1.0 : 0.0
    } else if p <= 0.0 {
        return 0.0
    } else if p >= 1.0 {
        return 1.0
    }
    return p
}

@inline(__always)
private func playbackNormSeconds(_ s: Float) -> Float {
    (s.isFinite && s > 0.0) ? s : 0.0
}

@inline(__always)
private func playbackNormSpeed(_ speed: Float) -> Float {
    speed.isFinite ? playbackNormZero(speed) : 1.0
}

/// Rust `f64::rem_euclid`.
@inline(__always)
private func playbackRemEuclid(_ a: Double, _ b: Double) -> Double {
    let r = a.truncatingRemainder(dividingBy: b)
    return r < 0.0 ? r + abs(b) : r
}

@inline(__always)
private func playbackClamp(_ v: Double, _ lo: Double, _ hi: Double) -> Double {
    max(lo, min(hi, v))
}

/// Application-controlled playback configuration for an animated vector clip (such as a
/// monochrome SMIL SVG icon) (`rune_motion::AnimPlayback`).
///
/// Value-semantic and zero-cost when left at `AnimPlayback.auto` (the default). Compose with
/// `AnimRate` to control sampling frequency and with `El.liveIconProgress` for 120 Hz
/// zero-rebuild scrubbing via `Live<Float>`.
public struct AnimPlayback: Sendable, Hashable, CustomStringConvertible {
    @usableFromInline internal var mode: AnimPlaybackMode
    @usableFromInline internal var speedValue: Float
    @usableFromInline internal var loopOverride: AnimLoop?
    @usableFromInline internal var restartValue: UInt64
    @usableFromInline internal var reducedMotionSnap: Bool

    @inline(__always)
    private init(mode: AnimPlaybackMode) {
        self.mode = mode
        self.speedValue = 1.0
        self.loopOverride = nil
        self.restartValue = 0
        self.reducedMotionSnap = false
    }

    /// Default automatic playback: indefinite clips run lockstep on the runtime clock, finite
    /// clips run once from mount time, and reduced motion holds `t = 0` (`AnimPlayback::AUTO`).
    public static let auto = AnimPlayback(mode: .auto)

    /// `AnimPlayback::default()` (`AUTO`).
    public init() {
        self.init(mode: .auto)
    }

    /// Play forward at `1.0x` speed using the clip's natural loop behavior (`loop` for
    /// indefinite clips, `once` for finite clips) (`AnimPlayback::play`).
    public static func play() -> AnimPlayback {
        AnimPlayback(mode: .play)
    }

    /// Pause playback, holding the current sample position (or `0.0` if newly mounted)
    /// (`AnimPlayback::paused`).
    public static func paused() -> AnimPlayback {
        AnimPlayback(mode: .pause)
    }

    /// Hold the animation at normalized `progress` in `0.0...1.0` of the clip's duration.
    /// Honored even under reduced motion (`AnimPlayback::progress`).
    public static func progress(_ progress: Float) -> AnimPlayback {
        AnimPlayback(mode: .progress(playbackNormProgress(progress)))
    }

    /// Hold the animation at an explicit timestamp `seconds` (`>= 0.0`).
    /// Honored even under reduced motion (`AnimPlayback::seconds`).
    public static func seconds(_ seconds: Float) -> AnimPlayback {
        AnimPlayback(mode: .seconds(playbackNormSeconds(seconds)))
    }

    @inline(__always)
    private mutating func promoteAuto() {
        if case .auto = mode { mode = .play }
    }

    /// Toggle between playing and paused while preserving speed, loop mode, restart token, and
    /// reduced-motion settings (`AnimPlayback::playing`).
    public func playing(_ playing: Bool) -> AnimPlayback {
        var copy = self
        copy.mode = playing ? .play : .pause
        return copy
    }

    /// Playback speed multiplier (default `1.0`). Negative values play in reverse; `0.0` holds
    /// the current frame; non-finite values fall back to `1.0` (`AnimPlayback::speed`).
    public func speed(_ speed: Float) -> AnimPlayback {
        var copy = self
        copy.speedValue = playbackNormSpeed(speed)
        copy.promoteAuto()
        return copy
    }

    /// Play in reverse at the current speed magnitude (or `-1.0` if speed was `0.0`)
    /// (`AnimPlayback::reverse`).
    public func reverse() -> AnimPlayback {
        var copy = self
        let mag: Float = speedValue == 0.0 ? 1.0 : abs(speedValue)
        copy.speedValue = -mag
        copy.promoteAuto()
        return copy
    }

    /// Set playback direction: `true` plays in reverse (negative speed), `false` plays forward
    /// (positive speed), preserving speed magnitude (`AnimPlayback::reversed`).
    public func reversed(_ reversed: Bool) -> AnimPlayback {
        var copy = self
        let mag: Float
        if speedValue == 0.0 {
            mag = reversed ? 1.0 : 0.0
        } else {
            mag = abs(speedValue)
        }
        copy.speedValue = reversed ? -mag : mag
        copy.promoteAuto()
        return copy
    }

    /// Override how clock-driven playback behaves at clip boundaries (`AnimPlayback::loop_mode`).
    public func loopMode(_ mode: AnimLoop) -> AnimPlayback {
        var copy = self
        copy.loopOverride = mode
        copy.promoteAuto()
        return copy
    }

    /// Play once to the target endpoint and hold (`AnimLoop.once`).
    public func once() -> AnimPlayback { loopMode(.once) }

    /// Repeat continuously (`AnimLoop.loop`).
    public func looping() -> AnimPlayback { loopMode(.loop) }

    /// Alternate forward and reverse continuously (`AnimLoop.pingPong`).
    public func pingPong() -> AnimPlayback { loopMode(.pingPong) }

    /// Restart token: whenever `token` changes from the previous frame, playback resets to its
    /// starting endpoint (`0.0` when forward, `duration` when reversed) without remounting
    /// (`AnimPlayback::restart`).
    public func restart(_ token: UInt64) -> AnimPlayback {
        var copy = self
        copy.restartValue = token
        copy.promoteAuto()
        return copy
    }

    /// Under reduced motion, snap one-shot state-change playback (`AnimLoop.once`) to its
    /// target endpoint (`duration` when forward, `0.0` when reversed) instead of holding `0.0`.
    /// Decorative animations leave this `false` (the default) so reduced motion keeps the
    /// resting `t = 0` pose. Explicit progress/seconds seeks are always honored
    /// (`AnimPlayback::snap_on_reduced_motion`).
    public func snapOnReducedMotion(_ snap: Bool) -> AnimPlayback {
        var copy = self
        copy.reducedMotionSnap = snap
        return copy
    }

    /// True when using default automatic SMIL playback.
    public var isAuto: Bool {
        if case .auto = mode { return true }
        return false
    }

    /// True when clock-driven playback is active (not paused, auto, or explicitly seeked).
    public var isPlaying: Bool {
        if case .play = mode { return true }
        return false
    }

    /// True when explicitly paused.
    public var isPaused: Bool {
        if case .pause = mode { return true }
        return false
    }

    /// True when holding an explicit normalized progress or timestamp.
    public var isExplicitSeek: Bool {
        switch mode {
        case .progress, .seconds: return true
        default: return false
        }
    }

    /// Configured signed speed multiplier (`AnimPlayback::speed_factor`).
    public var speedFactor: Float { speedValue }

    /// Explicitly configured loop mode, or `nil` to follow the clip's natural loop behavior.
    public var configuredLoopMode: AnimLoop? { loopOverride }

    /// Effective loop mode for a clip whose tracks are `isIndefinite` (`AnimPlayback::resolve_loop`).
    public func resolveLoop(isIndefinite: Bool) -> AnimLoop {
        if let loopOverride { return loopOverride }
        return isIndefinite ? .loop : .once
    }

    /// Restart token set via `restart(_:)`.
    public var restartToken: UInt64 { restartValue }

    /// Whether one-shot playback snaps to its target endpoint under reduced motion.
    public var snapsOnReducedMotion: Bool { reducedMotionSnap }

    /// Explicit normalized progress if constructed with `AnimPlayback.progress(_:)`.
    public var explicitProgress: Float? {
        if case .progress(let p) = mode { return p }
        return nil
    }

    /// Explicit timestamp in seconds if constructed with `AnimPlayback.seconds(_:)`.
    public var explicitSeconds: Float? {
        if case .seconds(let s) = mode { return s }
        return nil
    }

    public static func == (lhs: AnimPlayback, rhs: AnimPlayback) -> Bool {
        lhs.mode.disc == rhs.mode.disc
            && lhs.mode.payloadBits == rhs.mode.payloadBits
            && lhs.speedValue.bitPattern == rhs.speedValue.bitPattern
            && lhs.loopOverride == rhs.loopOverride
            && lhs.restartValue == rhs.restartValue
            && lhs.reducedMotionSnap == rhs.reducedMotionSnap
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(mode.disc)
        hasher.combine(mode.payloadBits)
        hasher.combine(speedValue.bitPattern)
        hasher.combine(loopOverride)
        hasher.combine(restartValue)
        hasher.combine(reducedMotionSnap)
    }

    public var description: String {
        "AnimPlayback(mode: \(mode), speed: \(speedValue), loop: \(loopOverride.map { "\($0)" } ?? "nil"), restart: \(restartValue), snap: \(reducedMotionSnap))"
    }
}

/// Output of sampling a `PlaybackClock` at a runtime timestamp (`rune_motion::PlaybackSample`).
public struct PlaybackSample: Sendable, Equatable {
    /// Sample timestamp in seconds within the clip (`>= 0.0`).
    public var sampleT: Double
    /// True while the playback cursor is advancing over time (requires future frames or timer wakes).
    public var advancing: Bool
    /// Effective signed playback rate `d(sampleT) / d(runtimeT)` (`0.0` when not advancing).
    public var velocity: Double
    /// True when sampling an explicit end boundary (`progress(1.0)`, finished forward `once`,
    /// `pingPong` apex, or reverse `loop` start at `duration`), so indefinite tracks evaluate
    /// their final keyframe instead of wrapping to `0.0`.
    public var holdEnd: Bool

    public init(sampleT: Double, advancing: Bool, velocity: Double, holdEnd: Bool) {
        self.sampleT = sampleT
        self.advancing = advancing
        self.velocity = velocity
        self.holdEnd = holdEnd
    }
}

/// Per-instance playback cursor advancing a clip of known duration under `AnimPlayback`
/// (`rune_motion::PlaybackClock`).
///
/// Pure and renderer-agnostic: preserves clip time across mid-flight play, pause, speed, and
/// reverse transitions without jumping or remounting.
public struct PlaybackClock: Sendable, Equatable {
    private var clipT: Double = 0.0
    private var pingReverseLeg: Bool = false
    private var lastT: Double = 0.0
    private var lastRestart: UInt64 = 0
    private var lastPlayback: AnimPlayback = .auto
    private var initialized: Bool = false

    /// Creates an uninitialized playback cursor (`PlaybackClock::new`).
    public init() {}

    /// Current clip time in seconds (`PlaybackClock::position`).
    public var position: Double { clipT }

    /// Pure lookahead evaluation at runtime timestamp `now` without mutating `self`
    /// (`PlaybackClock::peek`).
    public func peek(
        _ playback: AnimPlayback,
        duration: Double,
        isIndefinite: Bool,
        now: Double,
        reducedMotion: Bool
    ) -> PlaybackSample {
        var copy = self
        return copy.advance(playback, duration: duration, isIndefinite: isIndefinite, now: now, reducedMotion: reducedMotion)
    }

    /// Whether playback will still advance after runtime timestamp `now` (`PlaybackClock::is_live`).
    public func isLive(
        _ playback: AnimPlayback,
        duration: Double,
        isIndefinite: Bool,
        now: Double,
        reducedMotion: Bool
    ) -> Bool {
        peek(playback, duration: duration, isIndefinite: isIndefinite, now: now, reducedMotion: reducedMotion).advancing
    }

    /// Advances the playback cursor to runtime timestamp `now` under `playback` and returns the
    /// resulting sample time, advancing status, and effective velocity (`PlaybackClock::advance`).
    @discardableResult
    public mutating func advance(
        _ playback: AnimPlayback,
        duration: Double,
        isIndefinite: Bool,
        now nowIn: Double,
        reducedMotion: Bool
    ) -> PlaybackSample {
        let dur = (duration.isFinite && duration > 0.0) ? duration : 0.0
        let now = nowIn.isFinite ? nowIn : lastT

        // Explicit seek overrides position immediately (honored even under reduced motion).
        switch playback.mode {
        case .progress(let p):
            let sampleT = Double(p) * dur
            clipT = sampleT
            pingReverseLeg = false
            lastT = now
            lastRestart = playback.restartValue
            lastPlayback = playback
            initialized = true
            return PlaybackSample(sampleT: sampleT, advancing: false, velocity: 0.0, holdEnd: p >= 1.0 && dur > 0.0)
        case .seconds(let s):
            let sampleT = Double(s)
            clipT = sampleT
            pingReverseLeg = false
            lastT = now
            lastRestart = playback.restartValue
            lastPlayback = playback
            initialized = true
            return PlaybackSample(
                sampleT: sampleT,
                advancing: false,
                velocity: 0.0,
                holdEnd: dur > 0.0 && abs(sampleT - dur) <= 1e-9
            )
        case .auto, .play, .pause:
            break
        }

        // Catch up elapsed time under the previous playback configuration before applying a
        // mid-flight transition (e.g. Play -> Pause or forward -> reverse), unless restarting.
        let restarting = initialized && playback.restartValue != lastRestart
        if initialized && !restarting && playback != lastPlayback && now > lastT {
            let prev = lastPlayback
            _ = stepSteady(prev, dur: dur, isIndefinite: isIndefinite, now: now, reducedMotion: reducedMotion)
        }

        if restarting {
            lastRestart = playback.restartValue
            lastT = now
            pingReverseLeg = false
            clipT = playback.speedValue < 0.0 ? dur : 0.0
        }

        let sample = stepSteady(playback, dur: dur, isIndefinite: isIndefinite, now: now, reducedMotion: reducedMotion)
        lastPlayback = playback
        return sample
    }

    private mutating func markInitialized(_ playback: AnimPlayback, now: Double, clip: Double) {
        clipT = clip
        pingReverseLeg = false
        lastT = now
        lastRestart = playback.restartValue
        initialized = true
    }

    private mutating func stepSteady(
        _ playback: AnimPlayback,
        dur: Double,
        isIndefinite: Bool,
        now: Double,
        reducedMotion: Bool
    ) -> PlaybackSample {
        switch playback.mode {
        case .auto:
            if reducedMotion {
                markInitialized(playback, now: now, clip: 0.0)
                return PlaybackSample(sampleT: 0.0, advancing: false, velocity: 0.0, holdEnd: false)
            }
            if isIndefinite {
                let sampleT = max(now, 0.0)
                markInitialized(playback, now: now, clip: dur > 0.0 ? playbackRemEuclid(sampleT, dur) : 0.0)
                return PlaybackSample(sampleT: sampleT, advancing: true, velocity: 1.0, holdEnd: false)
            }
            if !initialized {
                markInitialized(playback, now: now, clip: 0.0)
            } else {
                let dt = max(now - lastT, 0.0)
                clipT = max(clipT + dt, 0.0)
                lastT = now
            }
            let advancing = dur > 0.0 && clipT < dur
            return PlaybackSample(sampleT: clipT, advancing: advancing, velocity: advancing ? 1.0 : 0.0, holdEnd: false)

        case .pause:
            if !initialized {
                clipT = 0.0
                pingReverseLeg = false
                lastRestart = playback.restartValue
                initialized = true
            }
            lastT = now
            return PlaybackSample(
                sampleT: clipT,
                advancing: false,
                velocity: 0.0,
                holdEnd: dur > 0.0 && abs(clipT - dur) <= 1e-9
            )

        case .play:
            let loopMode = playback.resolveLoop(isIndefinite: isIndefinite)
            let speed = Double(playback.speedValue)
            if reducedMotion {
                let sampleT: Double
                if playback.reducedMotionSnap && loopMode == .once && speed != 0.0 {
                    sampleT = speed > 0.0 ? dur : 0.0
                } else {
                    sampleT = 0.0
                }
                markInitialized(playback, now: now, clip: sampleT)
                return PlaybackSample(
                    sampleT: sampleT,
                    advancing: false,
                    velocity: 0.0,
                    holdEnd: dur > 0.0 && abs(sampleT - dur) <= 1e-9
                )
            }
            if !initialized {
                markInitialized(playback, now: now, clip: speed < 0.0 ? dur : 0.0)
            }
            if speed == 0.0 || dur <= 0.0 {
                lastT = now
                let clamped = playbackClamp(clipT, 0.0, dur)
                clipT = clamped
                return PlaybackSample(
                    sampleT: clamped,
                    advancing: false,
                    velocity: 0.0,
                    holdEnd: dur > 0.0 && abs(clamped - dur) <= 1e-9
                )
            }
            let dt = max(now - lastT, 0.0)
            lastT = now
            switch loopMode {
            case .once:
                let next = clipT + dt * speed
                if speed > 0.0 {
                    if next >= dur {
                        clipT = dur
                        return PlaybackSample(sampleT: dur, advancing: false, velocity: 0.0, holdEnd: true)
                    }
                    clipT = max(next, 0.0)
                    return PlaybackSample(sampleT: clipT, advancing: true, velocity: speed, holdEnd: false)
                } else if next <= 0.0 {
                    clipT = 0.0
                    return PlaybackSample(sampleT: 0.0, advancing: false, velocity: 0.0, holdEnd: false)
                } else {
                    let clamped = min(next, dur)
                    clipT = clamped
                    return PlaybackSample(
                        sampleT: clamped,
                        advancing: true,
                        velocity: speed,
                        holdEnd: abs(clamped - dur) <= 1e-9
                    )
                }
            case .loop:
                let raw = clipT + dt * speed
                let holdStartEnd = dt == 0.0 && abs(raw - dur) <= 1e-9 && speed < 0.0
                let wrapped = holdStartEnd ? dur : playbackRemEuclid(raw, dur)
                clipT = wrapped
                return PlaybackSample(sampleT: wrapped, advancing: true, velocity: speed, holdEnd: holdStartEnd)
            case .pingPong:
                let period = 2.0 * dur
                let clamped = playbackClamp(clipT, 0.0, dur)
                let phase = pingReverseLeg ? period - clamped : clamped
                let nextPhase = playbackRemEuclid(phase + dt * speed, period)
                let sampleT: Double
                let revLeg: Bool
                let velocity: Double
                if nextPhase <= dur {
                    if abs(nextPhase - dur) <= 1e-9 && speed > 0.0 {
                        velocity = -speed
                    } else if nextPhase <= 1e-9 && speed < 0.0 {
                        velocity = -speed
                    } else {
                        velocity = speed
                    }
                    sampleT = nextPhase
                    revLeg = false
                } else {
                    sampleT = period - nextPhase
                    revLeg = true
                    velocity = -speed
                }
                clipT = sampleT
                pingReverseLeg = revLeg
                return PlaybackSample(
                    sampleT: sampleT,
                    advancing: true,
                    velocity: velocity,
                    holdEnd: abs(sampleT - dur) <= 1e-9
                )
            }

        case .progress, .seconds:
            lastT = now
            return PlaybackSample(
                sampleT: clipT,
                advancing: false,
                velocity: 0.0,
                holdEnd: dur > 0.0 && abs(clipT - dur) <= 1e-9
            )
        }
    }
}
