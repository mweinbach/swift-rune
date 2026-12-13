import Foundation

/// How a periodic `LoopSpec` repeats across cycles.
public enum LoopMode: Sendable, Hashable {
    /// Repeats `0 -> 1` continuously.
    case wrap
    /// Alternates `0 -> 1 -> 0` each period.
    case pingPong
    /// Plays `count` periods then holds phase `1.0`.
    case count(Int)

    /// Maps non-negative elapsed time `elapsed` over `period` into normalized phase `[0, 1]`.
    public func phase(elapsed: Double, period: Double) -> Double {
        guard period > 0, elapsed >= 0 else { return 0 }
        let raw = elapsed / period
        switch self {
        case .wrap:
            let frac = raw.truncatingRemainder(dividingBy: 1.0)
            return frac < 0 ? frac + 1.0 : frac
        case .pingPong:
            let cycle = raw.truncatingRemainder(dividingBy: 2.0)
            let pos = cycle < 0 ? cycle + 2.0 : cycle
            return pos <= 1.0 ? pos : (2.0 - pos)
        case .count(let n):
            guard n > 0 else { return 1.0 }
            if raw >= Double(n) { return 1.0 }
            let frac = raw.truncatingRemainder(dividingBy: 1.0)
            return frac < 0 ? frac + 1.0 : frac
        }
    }
}

/// What a `LoopTrack` drives (`looping.rs`).
public enum LoopKind: Sendable, Equatable {
    case opacity(low: Float, high: Float)
    /// Piecewise-linear, wall-clock opacity sampled at display rate or a fixed cadence.
    case opacityCycle(Cycle)
    /// Smooth pulsing scale between `low` and `high` (eased triangle wave) (`LoopKind::Scale`).
    case scale(low: Float, high: Float)
    /// A `scale` loop sampled on its own timer at `fps` Hz (`LoopSpec.fps(_:)`).
    case scalePaced(low: Float, high: Float, fps: Float)
    /// Finite or repeating opacity/scale/translate/rotate choreography.
    case sequence(MotionSequence)
    /// Finite or repeating box-shadow keyframe sequence (offset, blur, spread, alpha)
    /// (`LoopKind::Shadow`).
    case shadow(ShadowSequence)
    case rotation
    /// A `rotation` sampled on its own timer at `fps` Hz (`LoopSpec.fps(_:)`).
    case rotationPaced(fps: Float)
    /// Clockwise conic start-angle sweep, in radians.
    case conicAngle
    case conicAnglePaced(fps: Float)
    /// One complete dash-plus-gap cycle per period.
    case dashPhase
    case dashPhasePaced(fps: Float)
    /// An eased one-way sweep that wraps, in fractions of the node's own size.
    case slide(from: Vec2, to: Vec2)
    /// A `slide` swept along `easing` instead of ease-in-out.
    case slideEased(from: Vec2, to: Vec2, easing: Easing)
    /// A slide sampled on its own timer, retaining its authored easing.
    case slidePaced(from: Vec2, to: Vec2, easing: Easing, fps: Float)
}

/// Specification for clock-driven periodic or finite looping motion (`looping.rs`).
public struct LoopSpec: Sendable, Equatable {
    public var period: Double
    public var delay: Double
    public var mode: LoopMode
    public var kind: LoopKind
    public var essential: Bool
    public var followClock: Bool = false

    /// Let a finite animation catch up to its deadline after late or missed frames.
    public func followClock(_ on: Bool = true) -> Self {
        var copy = self
        copy.followClock = on
        return copy
    }

    public init(period: Double, delay: Double = 0.0, mode: LoopMode = .wrap, kind: LoopKind, essential: Bool = false) {
        self.period = max(period, 1e-6)
        self.delay = max(0.0, delay)
        self.mode = mode
        self.kind = kind
        self.essential = essential
    }

    /// Keep an essential progress cue running under reduced motion.
    /// For a paired slide, opt in both halves together.
    public func essential(_ on: Bool = true) -> Self {
        var copy = self
        copy.essential = on
        return copy
    }

    public func held(_ reducedMotion: Bool) -> Bool { reducedMotion && !essential }

    public static func sequence(_ frames: MotionSequence) -> LoopSpec {
        LoopSpec(period: max(frames.duration, 1e-6), delay: frames.delay, kind: .sequence(frames))
    }

    /// A box-shadow keyframe sequence (`ShadowSequence`) driving offset, blur, spread and alpha
    /// (`LoopSpec::shadow`).
    public static func shadow(_ frames: ShadowSequence) -> LoopSpec {
        LoopSpec(period: max(frames.duration, 1e-6), delay: frames.delay, kind: .shadow(frames))
    }

    /// Smoothly pulse scale between `low` and `high` over `period` seconds (eased triangle wave)
    /// (`LoopSpec::scale`). Under Reduce Motion it holds `low`; removing it cools smoothly toward `1.0`.
    public static func scale(period: Double, delay: Double = 0.0, low: Float, high: Float) -> LoopSpec {
        LoopSpec(period: period, delay: delay, kind: .scale(low: low, high: high))
    }

    public static func cycle(_ cycle: Cycle) -> LoopSpec {
        LoopSpec(period: Double(cycle.period), delay: 0.0, kind: .opacityCycle(cycle))
    }

    public static func opacity(period: Double, delay: Double = 0.0, low: Float, high: Float) -> LoopSpec {
        LoopSpec(period: period, delay: delay, kind: .opacity(low: low, high: high))
    }

    public static func rotation(period: Double) -> LoopSpec {
        LoopSpec(period: period, delay: 0.0, kind: .rotation)
    }

    public static func conicAngle(period: Double) -> Self {
        LoopSpec(period: period, kind: .conicAngle)
    }

    public static func dashPhase(period: Double) -> Self {
        LoopSpec(period: period, kind: .dashPhase)
    }

    /// Reduced motion holds the sweep's midpoint; removal cools it back to no offset.
    public static func slide(period: Double, from: Vec2, to: Vec2) -> LoopSpec {
        LoopSpec(period: period, delay: 0.0, kind: .slide(from: from, to: to))
    }

    /// Sets the easing curve for `slide` specs; other kinds are unchanged.
    public func easing(_ easing: Easing) -> LoopSpec {
        var copy = self
        switch kind {
        case let .slide(from, to), let .slideEased(from, to, _):
            copy.kind = .slideEased(from: from, to: to, easing: easing)
        case let .slidePaced(from, to, _, fps):
            copy.kind = .slidePaced(from: from, to: to, easing: easing, fps: fps)
        default:
            break
        }
        return copy
    }

    /// Sets the loop repetition mode (`wrap`, `pingPong`, `count`).
    public func mode(_ mode: LoopMode) -> LoopSpec {
        var copy = self
        copy.mode = mode
        return copy
    }

    /// Sample rate in Hz for a rotation, slide, scale, opacity cycle, `MotionSequence` or `ShadowSequence`,
    /// defaulting to `Cycle.DISPLAY_RATE` (`0.0`, every display frame). Positive finite values clamp
    /// to `>= 1.0` Hz and wake on their own timer (`LoopTrack.frameInterval()`); `Cycle.DISPLAY_RATE`,
    /// non-positive, or non-finite values return to display-rate sampling. Other loop kinds keep theirs.
    public func fps(_ fps: Float) -> LoopSpec {
        var copy = self
        let hz = normalizeFps(fps)
        switch copy.kind {
        case .rotation, .rotationPaced:
            copy.kind = (hz == Cycle.DISPLAY_RATE) ? .rotation : .rotationPaced(fps: hz)
        case .conicAngle, .conicAnglePaced:
            copy.kind = hz == Cycle.DISPLAY_RATE ? .conicAngle : .conicAnglePaced(fps: hz)
        case .dashPhase, .dashPhasePaced:
            copy.kind = hz == Cycle.DISPLAY_RATE ? .dashPhase : .dashPhasePaced(fps: hz)
        case let .slide(from, to):
            if hz != Cycle.DISPLAY_RATE {
                copy.kind = .slidePaced(from: from, to: to, easing: .easeInOut, fps: hz)
            }
        case let .slideEased(from, to, easing), let .slidePaced(from, to, easing, _):
            if hz != Cycle.DISPLAY_RATE {
                copy.kind = .slidePaced(from: from, to: to, easing: easing, fps: hz)
            } else if case .slidePaced = kind {
                copy.kind = easing == .easeInOut ? .slide(from: from, to: to) : .slideEased(from: from, to: to, easing: easing)
            }
        case .opacityCycle(var cycle):
            cycle.fps = hz
            copy.kind = .opacityCycle(cycle)
        case let .scale(low, high), let .scalePaced(low, high, _):
            copy.kind = (hz == Cycle.DISPLAY_RATE) ? .scale(low: low, high: high) : .scalePaced(low: low, high: high, fps: hz)
        case .sequence(var seq):
            seq.fps = hz
            copy.kind = .sequence(seq)
        case .shadow(var seq):
            seq.fps = hz
            copy.kind = .shadow(seq)
        default:
            break
        }
        return copy
    }
}

private func normalizeFps(_ fps: Float) -> Float {
    if fps.isFinite && fps > 0.0 {
        return fps < 1.0 ? 1.0 : fps
    } else {
        return Cycle.DISPLAY_RATE
    }
}

/// A non-repeating `MotionSequence` or `ShadowSequence`: plays out once and rests.
private func isOneShotKind(_ kind: LoopKind) -> Bool {
    switch kind {
    case .sequence(let frames): return !frames.isRepeating
    case .shadow(let frames): return !frames.isRepeating
    default: return false
    }
}

private func supportsTimes(_ kind: LoopKind) -> Bool {
    switch kind {
    case .slide, .slideEased, .slidePaced, .conicAngle, .conicAnglePaced, .dashPhase, .dashPhasePaced:
        return true
    default: return false
    }
}

/// Live clock-driven loop track with smooth cooling (`setEnabled(_:at:)`) and phase-preserving `retime`.
public struct LoopTrack: Sendable {
    private enum PhaseState: Sendable, Equatable {
        case playing(since: Double)
        /// A finite track that played out: it holds its end pose, and enabling it again leaves
        /// it there. It does not replay.
        case done
    }

    public private(set) var spec: LoopSpec
    /// Finite count for slides, angle sweeps and dash cycles. `nil` repeats forever.
    public private(set) var times: UInt32?
    private var phaseState: PhaseState
    private var phase0: Double
    private var amplitude: Animated<Float>

    public init(spec: LoopSpec, now: Double) {
        precondition(spec.period.isFinite && spec.period > 0.0, "LoopTrack period must be finite and positive")
        precondition(spec.delay.isFinite && spec.delay >= 0.0, "LoopTrack delay must be finite and non-negative")
        self.spec = spec
        self.times = nil
        self.phaseState = .playing(since: now + spec.delay)
        self.phase0 = 0.0
        var amp = Animated<Float>(1.0, propClass: .opacity)
        amp.set(1.0)
        self.amplitude = amp
    }

    /// Starts a slide, conic-angle or dash-phase loop that plays `times` periods and then
    /// rests at its end pose (`to`), matching CSS `animation-iteration-count` with
    /// `animation-fill-mode: forwards`. Other kinds ignore `times`.
    public init(spec: LoopSpec, times: UInt32, now: Double) {
        precondition(spec.period.isFinite && spec.period > 0.0, "LoopTrack period must be finite and positive")
        precondition(spec.delay.isFinite && spec.delay >= 0.0, "LoopTrack delay must be finite and non-negative")
        self.spec = spec
        let effectiveTimes: UInt32? = supportsTimes(spec.kind) ? times : nil
        self.times = effectiveTimes
        self.phaseState = (effectiveTimes == 0) ? .done : .playing(since: now + spec.delay)
        self.phase0 = 0.0
        var amp = Animated<Float>(1.0, propClass: .opacity)
        amp.set(1.0)
        self.amplitude = amp
    }

    /// Static constructor matching `LoopTrack::with_times`.
    public static func withTimes(_ spec: LoopSpec, times: UInt32, now: Double) -> LoopTrack {
        LoopTrack(spec: spec, times: times, now: now)
    }

    /// Whether this track has an end: a one-shot `MotionSequence` or a slide with a finite `times`
    /// count plays out and then rests.
    public var isFinite: Bool {
        if isOneShotKind(spec.kind) {
            return true
        }
        return supportsTimes(spec.kind) && times != nil
    }

    private var totalDuration: Double {
        if let n = times, supportsTimes(spec.kind) {
            return spec.period * Double(n)
        }
        return spec.period
    }

    /// Normalized phase in `[0, 1]` at `now`.
    public func phase(at now: Double) -> Double {
        let since: Double
        switch phaseState {
        case .playing(let s): since = s
        case .done: return 1.0
        }
        if isFinite {
            if supportsTimes(spec.kind) {
                let n = times ?? 0
                if n == 0 { return 1.0 }
                let elapsed = now - since
                if elapsed <= 0.0 { return 0.0 }
                let total = spec.period * Double(n)
                if elapsed >= total { return 1.0 }
                let raw = elapsed / spec.period
                let frac = raw.truncatingRemainder(dividingBy: 1.0)
                return frac < 0 ? frac + 1.0 : frac
            }
            return min(max((now - since) / spec.period, 0.0), 1.0)
        }
        let elapsed = max(0.0, now - since)
        if spec.mode == .wrap {
            let raw = phase0 + elapsed / spec.period
            let frac = raw.truncatingRemainder(dividingBy: 1.0)
            return frac < 0 ? frac + 1.0 : frac
        }
        return spec.mode.phase(elapsed: phase0 * spec.period + elapsed, period: spec.period)
    }

    /// Preserves the presented phase when changing speed; an unchanged spec is a no-op.
    public mutating func retime(spec newSpec: LoopSpec, at now: Double) {
        retimeWithTimes(spec: newSpec, times: times, at: now)
    }

    /// Like `retime`, also updating a slide's finite repetition count (`nil` for infinite).
    /// An unchanged `(spec, times)` is a no-op; switching to, from, or between finite specs
    /// restarts the track from `now`.
    public mutating func retimeWithTimes(spec newSpec: LoopSpec, times newTimes: UInt32?, at now: Double) {
        retimeWithTimesAt(spec: newSpec, times: newTimes, at: now, start: now)
    }

    /// Restart a finite track at presentation time while retaining a periodic loop's phase at now.
    public mutating func retimeWithTimesAt(
        spec newSpec: LoopSpec, times newTimes: UInt32?, at now: Double, start: Double
    ) {
        precondition(newSpec.period.isFinite && newSpec.period > 0.0, "LoopTrack period must be finite and positive")
        let effectiveTimes: UInt32? = supportsTimes(newSpec.kind) ? newTimes : nil
        if spec == newSpec && times == effectiveTimes { return }
        let newFinite = isOneShotKind(newSpec.kind) || effectiveTimes != nil
        if isFinite || newFinite {
            if let n = effectiveTimes {
                self = LoopTrack(spec: newSpec, times: n, now: start)
            } else {
                self = LoopTrack(spec: newSpec, now: start)
            }
            return
        }
        phase0 = phase(at: now)
        if case let .playing(since) = phaseState {
            phaseState = .playing(since: max(now, since))
        }
        spec = newSpec
        times = nil
    }

    /// Cools to rest without stopping or resetting phase. Reversal inherits envelope velocity.
    /// A finite track that cooled mid-play carries on from where its phase had reached; one
    /// that played out stays `.done` and does not replay.
    public mutating func setEnabled(_ enabled: Bool, at now: Double, snap: Bool = false) {
        if snap {
            amplitude.set(enabled ? 1 : 0)
            return
        }
        amplitude.animateTo(enabled ? 1.0 : 0.0, anim: Anim(curve: .spring(Spring(duration: 0.18, bounce: 0.0))), at: now)
    }

    /// Moves the track onto a clock reading `delta` more, at the same place.
    public mutating func shift(by delta: Double) {
        if case let .playing(since) = phaseState {
            phaseState = .playing(since: since + delta)
        }
        amplitude.shift(delta)
    }

    /// Advances periodic and clock-following finite tracks across missed time.
    public mutating func advance(by dt: Double) {
        if !isFinite || spec.followClock, case let .playing(since) = phaseState {
            phaseState = .playing(since: since - dt)
        }
    }

    /// Explicit settle/reduced motion lands finite tracks; periodic loops keep their phase.
    public mutating func finish() {
        if isFinite {
            phaseState = .done
        }
    }

    /// True while the track needs frames at `now`.
    public func held(_ reducedMotion: Bool) -> Bool { spec.held(reducedMotion) }

    /// A held loop may still be easing home after its element dropped it.
    /// Only kinds whose calm pose uses the envelope need those frames.
    public func heldStill(at now: Double, reducedMotion: Bool) -> Bool {
        guard held(reducedMotion) else { return false }
        switch spec.kind {
        case .opacityCycle, .rotation, .rotationPaced, .conicAngle, .conicAnglePaced,
             .dashPhase, .dashPhasePaced, .opacity:
            return true
        case .sequence(let s) where !s.isRepeating: return true
        case .shadow(let s) where !s.isRepeating: return true
        default: return amplitude.isSettled(at: now)
        }
    }

    public func isActive(at now: Double) -> Bool {
        switch phaseState {
        case .done:
            return false
        case .playing(let since) where isFinite:
            return amplitude.target > 0.0 && now >= since && now < since + totalDuration
        case .playing(let since):
            if case let .count(n) = spec.mode, now >= since + Double(n) * spec.period {
                return !amplitude.isSettled(at: now)
            }
            return (amplitude.target > 0.0 && now >= since) || !amplitude.isSettled(at: now)
        }
    }

    /// The animation-clock instant to wake at; no frames are needed before it.
    public func pendingStart(at now: Double) -> Double? {
        if case let .playing(since) = phaseState, amplitude.target > 0.0, now < since {
            return since
        }
        return nil
    }

    /// Time until a piecewise slide starts moving again. A finite slide never
    /// sleeps beyond its last period. The envelope must already be at rest.
    public func dwellRemaining(at now: Double) -> Double? {
        let easing: Easing
        switch spec.kind {
        case let .slideEased(_, _, e), let .slidePaced(_, _, e, _): easing = e
        default: return nil
        }
        guard case .piecewise = easing, now.isFinite, isActive(at: now), amplitude.isSettled(at: now),
              case let .playing(since) = phaseState, now >= since, spec.mode == .wrap else { return nil }
        let phase = phase(at: now)
        guard let end = easing.flatSegmentEnd(phase) else { return nil }
        var delay = (end - phase) * spec.period
        let left = times == nil ? Double.infinity : totalDuration - (now - since)
        if end == 1, delay < left - spec.period * 1e-9, easing.sample(Float(phase)) == easing.sample(0),
           let headEnd = easing.flatSegmentEnd(0), headEnd < 1 {
            delay += headEnd * spec.period
        }
        delay = min(delay, left)
        return delay.isFinite && delay > max(1e-9, spec.period * 1e-12) ? delay : nil
    }

    /// A paced loop's timer interval. Continuous tracks use the host's frame request.
    public func frameInterval() -> Double? {
        switch spec.kind {
        case .opacityCycle(let c):
            return c.frameInterval()
        case .rotationPaced(let fps), .scalePaced(_, _, let fps), .slidePaced(_, _, _, let fps),
             .conicAnglePaced(let fps), .dashPhasePaced(let fps):
            let hz = normalizeFps(fps)
            return hz != Cycle.DISPLAY_RATE ? (1.0 / Double(hz)) : nil
        case .sequence(let s):
            let hz = normalizeSequenceFps(s.fps)
            return hz != Cycle.DISPLAY_RATE ? (1.0 / Double(hz)) : nil
        case .shadow(let s):
            let hz = normalizeSequenceFps(s.fps)
            return hz != Cycle.DISPLAY_RATE ? (1.0 / Double(hz)) : nil
        default:
            return nil
        }
    }

    /// Opacity multiplier or clockwise radians. Reduced motion uses the calm first pose.
    public func sample(at now: Double, reduced: Bool) -> Float {
        sampleAt(now: now, wall: now, reduced: reduced)
    }

    public func sampleAt(now: Double, wall: Double, reduced: Bool) -> Float {
        let reduced = held(reduced)
        let ph = reduced ? Float(0.0) : Float(phase(at: now))
        switch spec.kind {
        case .sequence:
            return pose(at: now, reduced: reduced)?.opacity ?? 1.0
        case .opacityCycle(let c):
            return reduced ? c.still : c.sample(at: wall)
        case .rotation, .rotationPaced, .conicAngle, .conicAnglePaced:
            return ph * (.pi * 2.0)
        case .dashPhase, .dashPhasePaced:
            return ph
        case .slide, .slideEased, .slidePaced, .scale, .scalePaced, .shadow:
            return 1.0
        case let .opacity(low, high):
            let triangle = ph < 0.5 ? ph * 2.0 : (1.0 - ph) * 2.0
            return low + (high - low) * Easing.easeInOut.sample(triangle) * amplitude.sample(at: now)
        }
    }

    /// Scale multiplier for a `scale`, `scalePaced` or `sequence` loop; `nil` for other kinds
    /// (`LoopTrack::scale`). Reduced motion holds the calm first pose; removing a periodic loop
    /// cools toward `1.0`.
    public func scale(at now: Double, reduced: Bool) -> Float? {
        let reduced = held(reduced)
        switch spec.kind {
        case let .scale(low, high), let .scalePaced(low, high, _):
            let ph = reduced ? Float(0.0) : Float(phase(at: now))
            let triangle = ph < 0.5 ? ph * 2.0 : (1.0 - ph) * 2.0
            let raw = max(0.0, low + (high - low) * Easing.easeInOut.sample(triangle))
            let a = amplitude.sample(at: now)
            return max(0.0, 1.0 + (raw - 1.0) * a)
        case .sequence:
            return pose(at: now, reduced: reduced)?.scale
        default:
            return nil
        }
    }

    /// Sampled box-shadow keyframe and cooling weight (`0.0...1.0`) for a `shadow` track; `nil`
    /// for other kinds or a `ShadowSequence.release()` track that isn't playing
    /// (`LoopTrack::shadow_pose`).
    public func shadowPose(at now: Double, reduced: Bool) -> (beat: ShadowBeat, weight: Float)? {
        let reduced = held(reduced)
        guard case let .shadow(frames) = spec.kind else { return nil }
        switch frames.mode {
        case .repeating:
            let atTime = reduced ? 0.0 : phase(at: now) * frames.duration
            let a = min(max(amplitude.sample(at: now), 0.0), 1.0)
            return (frames.sample(elapsed: atTime), a)
        case .release where reduced || !isActive(at: now):
            return nil
        case .hold, .release:
            let atTime = (reduced || phaseState == .done) ? frames.duration : phase(at: now) * frames.duration
            return (frames.sample(elapsed: atTime), 1.0)
        }
    }

    /// A `slide`'s offset in fractions of the node's own size.
    public func offset(at now: Double, reduced: Bool) -> Vec2? {
        let reduced = held(reduced)
        let from: Vec2
        let to: Vec2
        let easing: Easing
        switch spec.kind {
        case let .slide(f, t):
            from = f
            to = t
            easing = .easeInOut
        case let .slideEased(f, t, e), let .slidePaced(f, t, e, _):
            from = f
            to = t
            easing = e
        default:
            return nil
        }
        let t: Float
        if reduced {
            t = times != nil ? easing.sample(1.0) : 0.5
        } else {
            t = easing.sample(Float(phase(at: now)))
        }
        let a = amplitude.sample(at: now)
        return Vec2(
            x: (from.x + (to.x - from.x) * t) * a,
            y: (from.y + (to.y - from.y) * t) * a
        )
    }

    /// A moving `MotionSequence`'s translate (points) and rotate (radians) now; `nil` for other
    /// kinds and for sequences that only fade and scale. Once the element drops the sequence
    /// (`setEnabled(false, at:)`) it lets go at once, one-shot or repeating, so the element's
    /// own offset and rotation spring it home.
    public func motion(at now: Double, reduced: Bool) -> (translate: Vec2, rotate: Float)? {
        guard case let .sequence(frames) = spec.kind else { return nil }
        if !frames.moves || amplitude.target <= 0.0 { return nil }
        return pose(at: now, reduced: reduced).map { ($0.translate, $0.rotate) }
    }

    public func pose(at now: Double, reduced: Bool) -> Beat? {
        let reduced = held(reduced)
        guard case let .sequence(frames) = spec.kind else { return nil }
        switch frames.mode {
        case .repeating:
            let atTime = reduced ? 0.0 : phase(at: now) * frames.duration
            var p = frames.sample(elapsed: atTime)
            let a = amplitude.sample(at: now)
            if a < 1.0 {
                p.opacity = 1.0 + (p.opacity - 1.0) * a
                p.scale = max(0.0, 1.0 + (p.scale - 1.0) * a)
                p.translate = Vec2(p.translate.x * a, p.translate.y * a)
                p.rotate *= a
            }
            return p
        case .release where reduced || !isActive(at: now):
            return frames.rest()
        case .hold, .release:
            let atTime = (reduced || phaseState == .done) ? frames.duration : phase(at: now) * frames.duration
            return frames.sample(elapsed: atTime)
        }
    }
}
