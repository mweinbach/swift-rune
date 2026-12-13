// crates/rune/src/window/state/opacity.rs
import RuneMotion

/// A native window fade. The target is always a valid unit opacity.
public struct WindowOpacityRequest: Sendable, Equatable {
    public let target: Float
    public let spring: Spring?

    public init(_ opacity: Float, spring: Spring? = nil) {
        target = WindowOpacity.clamp(opacity)
        self.spring = spring == Spring.none ? nil : spring
    }

    static func resolveSpring(snaps: Bool, reducedMotion: Bool, motion: Spring?, colorMotion: Spring?) -> Spring? {
        guard !snaps, !reducedMotion else { return nil }
        let spring = motion ?? colorMotion ?? MotionTokens.DEFAULT
        return spring == .none ? nil : spring
    }
}

/// The window's alpha is independent of the view tree. Keep the unclipped
/// position and velocity on the track so a reversal during overshoot is smooth.
final class WindowOpacity {
    static let epsilon: Float = 1 / 1024
    static let wakeFloor: Float = 1 / 1024

    static func clamp(_ value: Float) -> Float {
        if value.isNaN || value >= 1 { return 1 }
        return value <= 0 ? 0 : value
    }

    static func alpha(_ value: Float) -> UInt8 { UInt8((clamp(value) * 255).rounded()) }
    static func encode(_ value: Float) -> UInt32 { clamp(value).bitPattern ^ Float(1).bitPattern }
    static func decode(_ raw: UInt32) -> Float { clamp(Float(bitPattern: raw ^ Float(1).bitPattern)) }

    static func shouldLandOnOcclude(current: Float, target: Float, animating: Bool) -> Bool {
        animating && !(current <= wakeFloor && target > current)
    }

    private struct Track {
        let start: Double
        let end: Double
        let from: Float
        let to: Float
        let velocity: Float
        let curve: Curve

        init?(_ anim: Anim<Float>, now: Double, from: Float, velocity: Float, to: Float) {
            let epsilon = anim.restWithin.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? WindowOpacity.epsilon
            self.start = now + (anim.delay.isFinite && anim.delay > 0 ? Double(anim.delay) : 0)
            self.from = from
            self.to = to
            self.velocity = velocity.isFinite ? velocity : 0
            switch anim.curve {
            case .spring(let spring):
                guard spring != .none else { return nil }
                let duration = spring.settlingDuration(from: from, velocity: self.velocity, target: to, epsilon: epsilon)
                guard duration > 0 else { return nil }
                end = start + Double(duration)
                curve = anim.curve
            case .tween(let duration, _), .hermite(let duration, _):
                guard duration.isFinite, duration > 0, abs(from - to) > epsilon else { return nil }
                end = start + Double(duration)
                if case .hermite = anim.curve {
                    curve = .tween(duration: duration, easing: .easeInOut)
                } else {
                    curve = anim.curve
                }
            case .decay, .instant: return nil
            }
        }

        func sample(_ now: Double) -> (Float, Float) {
            guard now < end else { return (to, 0) }
            switch curve {
            case .spring(let spring):
                guard now > start else { return (from, velocity) }
                return spring.sample(from: from, velocity: velocity, target: to, at: Float(now - start))
            case .tween(let duration, let easing):
                guard now > start else { return (from, 0) }
                let progress = Float(now - start) / duration
                guard progress < 1 else { return (to, 0) }
                let (unit, slope) = easing.evalWithSlope(progress)
                return (from + (to - from) * unit, (to - from) * slope / duration)
            default: return (to, 0)
            }
        }
    }

    private final class BoundOpacity {
        let value: Binding<Float>
        let start: Double
        let wake: LiveWake?
        let subscription: LiveSubscription?
        var seen: (UInt64, UInt32)?
        var pulse: (due: Double, rest: Float)?
        var tweenActive = false

        init(_ value: Binding<Float>, now: Double, wake: LiveWake?) {
            self.value = value
            self.start = now
            self.wake = wake
            self.subscription = wake.map { value.live.subscribe($0) }
        }

        deinit { subscription?.isActive = false }

        func read(_ now: Double) -> LiveOperation? {
            let source = value.live.source
            let (seq, stored, op) = source.readSnapshot()
            var lanes = stored
            if let linear = source.linearSpec {
                let elapsed = max(0, now - start)
                tweenActive = elapsed < linear.duration
                if tweenActive {
                    let t = Float(elapsed / linear.duration)
                    lanes.l0 = linear.from.l0 + (stored.l0 - linear.from.l0) * t
                }
            }
            let next = (seq, lanes.l0.bitPattern)
            if let seen, seen == next { return nil }
            let initial = seen == nil
            seen = next
            if initial || source.linearSpec != nil { return .snap(lanes) }
            // storeQuiet can change the payload without bumping the revision.
            switch op {
            case .set: return .set(lanes)
            case .snap: return .snap(lanes)
            case .moving(_, let velocity): return .moving(to: lanes, velocity: velocity)
            case .pulse(let active, _, let hold): return .pulse(active: active, rest: lanes, holdSeconds: hold)
            }
        }
    }

    private(set) var current: Float = 1
    private(set) var isTouched = false
    private var track: Track?
    private var binding: BoundOpacity?
    private var dirtyNative = false
    private var liveDirty = false

    var isZeroAlpha: Bool { current <= 0 }
    var target: Float { binding?.pulse?.rest ?? track?.to ?? current }
    var isAnimating: Bool { track != nil || binding?.pulse != nil || binding?.tweenActive == true }
    var hasPendingLive: Bool { liveDirty || binding?.wake?.isVisiblePending == true }

    @discardableResult
    func takeWake() -> Bool {
        guard binding?.wake?.takeVisible() == true else { return false }
        liveDirty = true
        return true
    }

    func setWakeVisible(_ visible: Bool) { binding?.wake?.visible(visible) }
    func markNativeDirty() { if isTouched { dirtyNative = true } }

    func takeNativeDirty() -> Bool {
        defer { dirtyNative = false }
        return dirtyNative
    }

    func set(_ request: WindowOpacityRequest, now: Double, reducedMotion: Bool, painting: Bool) {
        binding = nil
        liveDirty = false
        let prev = current
        let anim = request.spring.map { Anim<Float>(curve: .spring($0)) }
        apply(request.target, anim: anim, now: now, animate: painting && !reducedMotion)
        if !isTouched || prev != current { dirtyNative = true }
        isTouched = true
    }

    func bind(_ value: Binding<Float>, now: Double, reducedMotion: Bool, painting: Bool, wake: LiveWake? = nil) {
        binding = BoundOpacity(value, now: now, wake: wake)
        let prev = current
        poll(now: now, animate: painting && !reducedMotion)
        if !isTouched || prev != current { dirtyNative = true }
        isTouched = true
    }

    func step(now: Double, reducedMotion: Bool, painting: Bool) -> Float? {
        guard isTouched else { return nil }
        let prev = current
        let animate = painting && !reducedMotion
        poll(now: now, animate: animate)
        if let track {
            if !animate || now >= track.end {
                current = track.to
                self.track = nil
            } else {
                current = Self.clamp(track.sample(now).0)
            }
        }
        return takeNativeDirty() || prev != current ? current : nil
    }

    func land() -> Float? {
        let prev = current
        current = target
        binding?.pulse = nil
        track = nil
        return takeNativeDirty() || prev != current ? current : nil
    }

    func rawState(_ now: Double) -> (Float, Float) { track?.sample(now) ?? (current, 0) }

    private func apply(_ target: Float, anim: Anim<Float>?, now: Double, animate: Bool, velocity: Float? = nil) {
        let (from, previous) = rawState(now)
        let speed = velocity.flatMap { $0.isFinite ? $0 : nil } ?? previous
        track = animate ? anim.flatMap { Track($0, now: now, from: from, velocity: speed, to: target) } : nil
        current = track.map { Self.clamp($0.sample(now).0) } ?? target
    }

    private func poll(now: Double, animate: Bool) {
        liveDirty = false
        guard let binding else { return }
        let enter = binding.value.enter
        let leave = binding.value.leave ?? enter
        guard let op = binding.read(now) else {
            if let pulse = binding.pulse, now >= pulse.due || !animate {
                binding.pulse = nil
                apply(pulse.rest, anim: leave, now: now, animate: animate)
            }
            return
        }
        binding.pulse = nil
        switch op {
        case .snap(let value):
            track = nil
            current = Self.clamp(value.l0)
        case .set(let value), .moving(let value, _):
            let to = Self.clamp(value.l0)
            var velocity: Float?
            if case .moving(_, let v) = op { velocity = v.l0 }
            apply(to, anim: to < current ? leave : enter, now: now, animate: animate, velocity: velocity)
        case .pulse(let active, let rest, let hold):
            let target = Self.clamp(rest.l0)
            guard animate else {
                track = nil
                current = target
                return
            }
            apply(Self.clamp(active.l0), anim: enter, now: now, animate: true)
            binding.pulse = (now + (hold.isFinite && hold > 0 ? hold : 0), target)
        }
    }
}
