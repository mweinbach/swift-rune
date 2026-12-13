import Foundation
#if os(Android)
import Android
#endif
import RuneMotion

/// Constants for timeline row growth (`rune::growth`).
public enum Growth {
    /// `timeline.growth`: 0.32 s, bounce 0 (`growth::GROWTH`).
    public static let spring = Spring(duration: 0.32, bounce: 0.0)
    /// The farthest a whole row glides in the spring's own duration (`growth::WHOLE_REACH`).
    public static let wholeReach: Float = 300.0
    /// Fixed integrator substep (`1 / 240` s; `growth::SUBSTEP`).
    public static let substep: Float = 1.0 / 240.0
    static let settle: Float = 1.0 / 16.0
    static let settleVelocity: Float = 1.5
    static let foldFeatherGrow: Float = 600.0

    /// Speed limits in points per second (`growth::caps`).
    public enum Caps {
        public static let start: Float = 1.875 * 60.0
        /// Ramp factor per second (`ln(1.6) * 60`).
        public static let rampPerSecond: Float = 28.2
        public static let max: Float = 11.5 * 60.0
        public static let maxLong: Float = 16.0 * 60.0
        public static let longDistance: Float = 240.0
        public static let carryingTail: Float = 7.5 * 60.0
        public static let near: Float = 36.0
        public static let maskGrow: Float = 5.0 * 60.0
        public static let maxDecel: Float = 1800.0
        public static let approach: Float = 14.0
        public static let approachMin: Float = 3.0
    }

    /// A streaming row's C^2 jerk-limited climb (`El.streaming`, `growth::pace`):
    /// a 3-state (h, v, a) plant with a 2-pole arrival rate estimator, rate-adaptive cushion
    /// C_0(r) (C_0(0) = 0 on pauses and 1-line replies), and a lookahead jerk-limited
    /// zero-overshoot braking barrier v_stop(d_stop).
    public enum Pace {
        /// 1st-pole arrival-rate time constant (s); unit DC gain into `rawRate`.
        public static let tauRate: Float = 0.50
        /// 2nd-pole smoothing time constant (s) from `rawRate` into `rate`.
        public static let tauSmooth: Float = 0.14
        /// Legacy alias kept for external readers.
        public static let window: Float = tauRate
        /// Base rate-adaptive cushion (pt) at moderate-to-high token rates.
        public static let cBase: Float = 7.5
        /// Scale on the braking stopping-envelope cushion term.
        public static let kEnv: Float = 0.48
        /// Half-saturation rate (pt/s) for the C_0(r) cushion (ensures C_0(0) = 0).
        public static let r0: Float = 6.0
        /// Maximum steady-state cushion (pt).
        public static let cCap: Float = 28.8
        /// Proportional cushion gain while streaming (1/s).
        public static let kPStream: Float = 4.8
        /// Proportional gain with a trailing cushion (1/s).
        public static let kPTrail: Float = 3.2
        /// Proportional landing gain once the stream ends (1/s).
        public static let kPLand: Float = 60.0
        /// Smoothstep blend duration into landing gain once streaming ends (s).
        public static let landRamp: Float = 0.03
        /// Velocity-to-acceleration feedback gain (1/s).
        public static let kV: Float = 40.0
        /// Acceleration limits (pt/s^2): upward pickup and downward braking.
        public static let aUp: Float = 5200.0
        public static let aBrake: Float = 7200.0
        /// Jerk limits (pt/s^3): C^2 smooth pickup and responsive braking.
        public static let jUp: Float = 180_000.0
        public static let jBrake: Float = 320_000.0
        /// Streaming velocity ceiling (pt/s; covers ~450 tok/s without saturation).
        public static let vMax: Float = 960.0
        /// Seconds without a new word that make the next one a restart rather than a steady creep.
        public static let restartAfter: Float = 0.4
        /// Legacy alias kept for internal restart bookkeeping.
        public static let restartDecay: Float = 0.25

        /// Smoothly hand acceleration back to the configured cap after mount.
        public static func mountBoost(_ height: Float, _ boost: Float) -> Float {
            let u = Swift.min(1, Swift.max(0, (height - 24) / 24))
            return boost * (1 - u * u * (3 - 2 * u))
        }

        /// Legacy aliases kept for compatibility.
        public static let trail: Float = 5.2
        public static let min: Float = 10.0
        public static let steady: Float = 3.0
        public static let land: Float = 18.0
        public static let landMin: Float = 8.0
        public static let max: Float = 40.0
        public static let accel: Float = aUp
    }
}

/// The time slices for one displayed frame, including its final partial slice.
internal struct GrowthSteps: RandomAccessCollection {
    private let whole: Int
    private let remainder: Float

    init(duration: Float) {
        let duration = Swift.max(0, Swift.min(1, duration.isNaN ? 0 : duration))
        whole = Int(floor(duration / Growth.substep + 1e-4))
        let left = duration - Float(whole) * Growth.substep
        remainder = left > 1e-6 ? left : 0
    }

    var startIndex: Int { 0 }
    var endIndex: Int { whole + (remainder > 0 ? 1 : 0) }
    var duration: Float { Float(whole) * Growth.substep + remainder }

    subscript(index: Int) -> Float {
        precondition(indices.contains(index))
        return index < whole ? Growth.substep : remainder
    }
}

/// Fold spring and moving-edge feather depth (`growth::FoldGlide`).
public struct FoldGlide: Sendable, Hashable {
    public var spring: Spring
    public var feather: Float?

    public init(spring: Spring, feather: Float? = nil) {
        self.spring = spring
        self.feather = feather
    }
}

/// Height tracker matching `rune::growth::GrowTrack` (`growth.rs:232-573`).
public struct GrowTrack: Sendable, Equatable {
    enum Motion: Sendable, Equatable {
        case spring
        case fold(spring: Spring, feather: Float?, limit: Float, shut: Bool)
    }

    enum Pace: Sendable, Equatable {
        case rest
        /// Climbing on the arrival rate: from a row's first streaming frame until it rests off the
        /// stream. `ended` counts the seconds since the stream stopped feeding it, and `restart`
        /// says this climb is the first word after a pause (see `Growth.Pace.restartAfter`).
        case climbing(ended: Float, restart: Float, active: Float, superseded: Bool)
    }

    enum Stage: Sendable, Equatable {
        case free
        case stopAt(Float)
        case rideTo(Float)

        func aim(_ target: Float) -> Float {
            switch self {
            case .free: return target
            case .stopAt(let at), .rideTo(let at): return at
            }
        }

        var isSet: Bool {
            self != .free
        }
    }

    enum Lift: Sendable, Equatable {
        case none
        /// Only `GrowTrack.hideAbove` cuts a fold to `.riding`; a computed slope is `.easing` however it lands.
        case riding(pinned: Float)
        case easing(a: Float, b: Float)
    }

    public var h: Float
    public var v: Float
    public var target: Float
    public var age: Float
    internal var linearEdge = false
    public var mask: Float
    public var streaming: Bool
    public var whole: Bool
    public var duration: Float
    var span: Float
    var motion: Motion
    var stage: Stage
    var lift: Lift
    var restore: Float
    var give: Float?
    var pace: Pace
    /// Points per second the target has been rising at (2nd-pole smoothed rate r_hat).
    var rate: Float
    /// 1st-pole arrival-rate impulse accumulator q (pt/s).
    var rawRate: Float = 0
    /// Current vertical acceleration a (pt/s^2) for C^2 jerk-limited streaming climbs.
    var a: Float = 0
    /// Whether this track was moving on the previous frame (`El.onGrowthSettled` edge detection).
    public var wasMoving: Bool = false
    /// Elapsed time at the target. Time spent actively climbing is excluded.
    internal private(set) var restAge: Float = 0
    /// Runtime clock of the most recent resting frame, for 0-Hz sleep.
    public var restedAt: Double?
    private var quietAge: Float = 0
    private var preciseHeight: Double

    /// Respect direct writes to h while retaining spring increments smaller
    /// than the Float spacing between adjacent layout coordinates.
    internal var exactH: Double {
        Float(preciseHeight) == h ? preciseHeight : Double(h)
    }

    private mutating func setExactH(_ height: Double) {
        preciseHeight = height
        h = Float(height)
    }

    public func arrivalRates() -> (rawRate: Float, rate: Float) { (rawRate, rate) }

    public init(
        h: Float = 0,
        v: Float = 0,
        target: Float = 0,
        age: Float = 0,
        mask: Float = 0,
        streaming: Bool = false,
        whole: Bool = false,
        duration: Float = 0
    ) {
        self.h = h
        self.preciseHeight = Double(h)
        self.v = v
        self.target = target
        self.age = age
        self.mask = mask
        self.streaming = streaming
        self.whole = whole
        self.duration = duration
        self.span = 0
        self.motion = .spring
        self.stage = .free
        self.lift = .none
        self.restore = 0
        self.give = nil
        self.pace = .rest
        self.rate = 0
    }

    public static func settled(_ h: Float) -> GrowTrack {
        GrowTrack(h: h, v: 0, target: h)
    }

    public var moving: Bool {
        !atRest(remaining: Float(Double(target) - exactH)) || mask > 0.01
    }

    func atRest(remaining: Float) -> Bool {
        if isPaced {
            return streaming
                ? abs(remaining) <= Growth.settle && abs(v) <= Growth.settleVelocity && abs(a) <= 10.0
                : abs(remaining) <= 1.0 / 32.0 && abs(v) <= 0.75 && abs(a) <= 25.0
        }
        let (distance, speed): (Float, Float) = (duration > 0.0 || target == 0.0)
            ? (1.0 / 128.0, 0.5)
            : (Growth.settle, Growth.settleVelocity)
        return abs(remaining) <= distance && abs(v) <= speed
    }

    public mutating func retarget(_ newTarget: Float) {
        guard abs(newTarget - target) > 1e-4 else { return }
        let prevLift = currentLift()
        let wasMovingNow = moving
        let restart = streaming && !wasMovingNow && restAge > Growth.Pace.restartAfter
        restAge = 0
        restedAt = nil
        if !wasMovingNow {
            age = 0.0
        }
        if streaming {
            let dtH = Swift.max(0.0, newTarget - target)
            if dtH > 1e-4 {
                let freshMount = h <= 1e-4 && rate <= 1e-4
                rawRate += dtH / Growth.Pace.tauRate
                if freshMount { rate = min(rawRate, 220) }
                quietAge = 0
            }
            if restart, case .climbing(let ended, _, _, let waiting) = pace {
                pace = .climbing(ended: ended, restart: Growth.Pace.restartDecay, active: 0, superseded: waiting)
            }
        }
        target = newTarget
        span = abs(target - h)
        stage = .free
        give = nil
        if case .fold(let spring, let feather, let limit, _) = motion {
            let newShut = target < h
            if target < h && h > limit {
                setExactH(Double(Swift.max(limit, target)))
            } else if target > h && target > limit {
                stage = .stopAt(Swift.max(limit, h))
            }
            motion = .fold(spring: spring, feather: feather, limit: limit, shut: newShut)
            span = abs(target - h)
        }
        let d = target - h
        if prevLift > 1.0 / 64.0 && abs(d) > 1.0 / 64.0 {
            lift = .easing(a: prevLift * target / d, b: -prevLift / d)
        } else {
            lift = .none
        }
    }

    public func currentLift() -> Float {
        switch lift {
        case .none:
            return 0.0
        case .riding(let pinned):
            return Swift.max(0.0, pinned - h)
        case .easing(let a, let b):
            return Swift.max(0.0, a + b * h)
        }
    }

    public mutating func hideAbove(_ above: Float) -> Float {
        let pinned = currentLift() + h
        let cut = Swift.max(0.0, Swift.min(above, h - target))
        setExactH(exactH - Double(cut))
        span = abs(target - h)
        lift = .riding(pinned: pinned)
        return cut
    }

    /// Shorten a shutting fold when an inner fold has already hidden and
    /// lifted its contents above a held header. The same lift applies once.
    @discardableResult
    public mutating func cutNestedAbove(_ points: Float) -> Float {
        let cut = Swift.max(0, Swift.min(points, h - target))
        setExactH(Swift.max(Double(target), exactH - Double(cut)))
        span = abs(target - h)
        lift = .none
        return cut
    }

    public mutating func rideUp(_ rise: Float) {
        rideUpWithin(rise, sweep: .infinity)
    }

    /// Animate the visible sweep and fill spare room below the fold before
    /// starting to lift its contents. A fold reopened in flight has no spare.
    public mutating func rideUpWithin(_ rise: Float, sweep: Float, spare: Float = 0) {
        let from = currentLift()
        let sweep = max(0, sweep)
        let spare: Float = from > 1.0 / 64.0 || sweep <= 1.0 / 64.0 ? 0 : max(0, spare)
        let travel = min(max(0, rise), spare + sweep)
        let stageAt = min(target, h + travel)
        let d = stageAt - h
        let end = target - stageAt
        let start = h + min(spare, max(0, d))
        let distance = stageAt - start
        let b: Float = distance > 1.0 / 64.0 ? (end - from) / distance : 0
        lift = .easing(a: distance > 1.0 / 64.0 ? from - b * start : end, b: b)
        stage = from <= 1.0 / 64.0 && sweep.isFinite ? .rideTo(stageAt) : .stopAt(stageAt)
        span = d
    }

    /// Whether the contents lift now or before the current glide lands.
    public var hasLift: Bool {
        switch lift {
        case .none: false
        case .riding(let pinned): pinned > min(h, target) + 1e-4
        case .easing(let a, let b): max(a + b * h, a + b * stage.aim(target)) > 1e-4
        }
    }

    public var isShuttingFold: Bool {
        if case .fold = motion { return h > target + 0.01 }
        return false
    }

    public var isShut: Bool {
        if case .fold(_, _, _, let shut) = motion { return shut }
        return false
    }

    var isRiding: Bool {
        if case .riding = lift { return true }
        return false
    }

    var isLiftedAtAll: Bool {
        lift != .none
    }

    public var isPaced: Bool {
        if case .climbing = pace { return true }
        return false
    }

    /// A finished stream accelerates its landing to reveal the waiting row below.
    public var superseded: Bool {
        if case .climbing(_, _, _, let waiting) = pace { return waiting }
        return false
    }

    public mutating func setSuperseded(_ waiting: Bool) {
        if case .climbing(let ended, let restart, let active, _) = pace {
            pace = .climbing(ended: ended, restart: restart, active: active, superseded: !streaming && waiting)
        }
    }

    public mutating func forgetFolded() {
        lift = .none
        if case .fold(let spring, let feather, let limit, _) = motion {
            motion = .fold(spring: spring, feather: feather, limit: limit, shut: false)
        }
    }

    public var glide: Spring? {
        if case .fold(let spring, _, _, _) = motion { return spring }
        return nil
    }

    public var feather: Float? {
        if case .fold(_, let feather, _, _) = motion { return feather }
        return nil
    }

    public var isStaged: Bool {
        stage.isSet
    }

    /// Where the glide stops when it stops short of its target (`Stage::StopAt`, `stop_at`).
    public var stopAt: Float? {
        stage.isSet ? stage.aim(target) : nil
    }

    public func restarted(at newH: Float) -> GrowTrack {
        var copy = GrowTrack.settled(newH)
        copy.streaming = streaming
        copy.whole = whole
        if case .fold(let spring, let feather, let limit, _) = motion {
            copy.motion = .fold(spring: spring, feather: feather, limit: limit, shut: false)
        } else {
            copy.motion = motion
        }
        return copy
    }

    public mutating func setKind(streaming: Bool, whole: Bool, glide: (FoldGlide, Float)?) {
        self.streaming = streaming
        self.whole = whole
        if streaming {
            if pace == .rest {
                quietAge = 0
                let restart: Float = h <= 1e-4 ? Growth.Pace.restartDecay : 0
                pace = .climbing(ended: 0, restart: restart, active: 0, superseded: false)
            } else {
                setSuperseded(false)
            }
        }
        let filteredGlide = streaming ? nil : glide
        let shut = isShut
        if let (g, limit) = filteredGlide {
            motion = .fold(spring: g.spring, feather: g.feather, limit: limit, shut: shut)
        } else {
            stage = .free
            motion = .spring
        }
    }

    /// Advances one fixed `1/240` s substep (`GrowTrack::step`).
    public mutating func step(spring baseSpring: Spring, edge: StreamEdge, carryingTail: Bool) {
        step(by: Growth.substep, spring: baseSpring, edge: edge, carryingTail: carryingTail)
    }

    public mutating func step(
        by dt: Float, spring baseSpring: Spring, edge: StreamEdge, carryingTail: Bool, superseded: Bool = false
    ) {
        guard dt.isFinite && dt > 0 else { return }
        let prevH = h
        setSuperseded(superseded)
        let activeSpring = baseSpring.withDuration(
            Swift.max(baseSpring.duration, duration) * Swift.max(edge.duration, 0.05)
        )
        let aim = stage.aim(target)
        let h64 = exactH, aim64 = Double(aim), target64 = Double(target)
        let rem64 = aim64 - h64
        let rem = Float(rem64)

        // The last visual step includes both the spring and the lift carried
        // by it. A steep lift needs a proportionally finer landing threshold.
        var stageThreshold: Float = abs(target - aim) <= 1e-4 ? Growth.settle : 1
        if case .rideTo = stage, case .easing(_, let b) = lift {
            let base: Float = abs(target - aim) <= 1e-4 ? Growth.settle : 0.5
            stageThreshold = max(base / (1 + abs(b)), 1.0 / 128.0)
        }
        if stage.isSet && abs(rem) < stageThreshold {
            restore += currentLift()
            lift = .none
            setExactH(target64)
            v = 0
            a = 0
            restAge = 0
            stage = .free
        } else if !stage.isSet && atRest(remaining: rem) {
            setExactH(target64)
            v = 0
            a = 0
            decayRestStep(dt)
        } else if case .climbing = pace, rem > 0 {
            restAge = 0
            climb(dt: dt, edge: edge, superseded: superseded)
        } else if case .climbing = pace, rem <= 0 {
            brakeRewrap(dt: dt, spring: activeSpring, height: h64, target: target64)
        } else if !streaming, case .fold(let own, _, _, _) = motion {
            var own = own
            if case .rideTo = stage {
                own = own.withDuration(max(own.duration, Growth.spring.duration * sqrtf(span / Growth.wholeReach)))
            }
            sampleDisplacement(dt: dt, spring: own, remaining: rem64, aim: aim64)
        } else if whole {
            let scaled = activeSpring.withDuration(
                activeSpring.duration * Float.maximum(sqrtf(span / Growth.wholeReach), 1.0)
            )
            sampleDisplacement(dt: dt, spring: scaled, remaining: target64 - h64, aim: target64)
        } else {
            let remaining = target64 - h64
            let (offset, _) = activeSpring.sample(from: Float(-remaining), velocity: v, target: 0, at: dt)
            var cap = abs(rem) > Growth.Caps.longDistance ? Growth.Caps.maxLong : Growth.Caps.max
            if carryingTail {
                cap = Swift.min(cap, Growth.Caps.carryingTail)
            }
            cap = Swift.min(cap, Growth.Caps.start * expf(Growth.Caps.rampPerSecond * age))
            if streaming && rem > 0.0 && rem < Growth.Caps.near {
                cap = Swift.min(cap, (0.085 * rem + 0.65 * Swift.min(rem / 4.0, 1.0)) * 60.0 * edge.catchUp)
            }
            let braking = sqrtf(2.0 * Growth.Caps.maxDecel * abs(rem))
            cap = Swift.max(cap, Swift.min(abs(v) - Growth.Caps.maxDecel * dt, braking))
            cap = Swift.min(cap, Growth.Caps.approach * abs(rem) + Growth.Caps.approachMin)

            let lim = Double(cap * dt)
            let d = min(max(target64 + Double(offset) - h64, -lim), lim)
            let landed = (remaining >= 0 && d >= remaining) || (remaining <= 0 && d <= remaining)
            restAge = 0
            setExactH(landed ? target64 : h64 + d)
            v = landed ? 0 : Float(d / Double(dt))
            age += dt
        }

        let left = Swift.max(0.0, target - h)
        let aimMask: Float
        if streaming || isPaced {
            // Continuous zero-tail feather: covers incoming wraps smoothly and reaches 0.00 pt
            // on the exact frame h lands (so card bottom borders hit 100% alpha immediately).
            aimMask = left > 1.0 / 32.0 ? Swift.min(edge.maskMax, 2.0 * left) : 0.0
        } else if left > 0.25 {
            aimMask = Swift.min(edge.maskMax, Swift.max(edge.floor, 1.5 * left))
        } else {
            aimMask = 0.0
        }
        if !streaming, case .fold(_, let featherOpt, _, _) = motion {
            let foldLeft = abs(target - h)
            let riding: Bool
            if case .riding = lift { riding = true } else { riding = false }
            let depth = linearEdge ? 2.5 * foldLeft : 1.5 * foldLeft
            let foldAim: Float = (foldLeft > 0.25 && !riding)
                ? Swift.min(featherOpt ?? edge.maskMax, depth)
                : 0.0
            if foldAim <= mask || linearEdge {
                mask = foldAim
            } else {
                mask = Swift.min(mask + Growth.foldFeatherGrow * dt, foldAim)
            }
        } else if aimMask > mask {
            if streaming || isPaced {
                // Monotonic-alpha law: growing the bottom feather by at most dh = (h - prevH)
                // guarantees (h - mask) never moves upward, so already-visible text never flashes
                // or dims when a new line wraps below it.
                let dh = Swift.max(0.0, h - prevH)
                mask = Swift.min(mask + Swift.min(dh, Growth.Caps.maskGrow * dt), aimMask)
            } else {
                mask = linearEdge ? aimMask : Swift.min(mask + Growth.Caps.maskGrow * dt, aimMask)
            }
        } else {
            let shrink = streaming && left > 0.5 ? edge.shrink * 0.4 : edge.shrink
            mask = Swift.max(mask - shrink * dt, aimMask)
        }

        if case .climbing = pace {} else {
            rawRate *= expf(-dt / Growth.Pace.tauRate)
            rate += (rawRate - rate) * (1.0 - expf(-dt / Growth.Pace.tauSmooth))
        }
        if !moving {
            if stage.isSet {
                restore += currentLift()
                lift = .none
                stage = .free
            }
            setExactH(target64)
            v = 0
            a = 0
            if !isShut { lift = .none }
            if !streaming {
                pace = .rest
                rate = 0.0
                rawRate = 0
                a = 0
                restAge = 0
                quietAge = 0
                restedAt = nil
            }
        }
    }

    private mutating func sampleDisplacement(dt: Float, spring: Spring, remaining: Double, aim: Double) {
        let (offset, nextV) = spring.sample(from: Float(-remaining), velocity: v, target: 0, at: dt)
        let next = aim + Double(offset)
        let landed = (remaining >= 0 && next >= aim) || (remaining <= 0 && next <= aim)
        restAge = 0
        setExactH(landed ? aim : next)
        v = landed ? 0 : nextV
        age += dt
    }

    private mutating func decayRestStep(_ dt: Float) {
        guard case .climbing(_, _, let active, _) = pace else { return }
        restAge += dt
        quietAge = min(10, quietAge + dt)
        rawRate *= expf(-dt / Growth.Pace.tauRate)
        let bias = 1 - expf(-(active + 0.14) / Growth.Pace.tauRate)
        let unbiased = rawRate / max(0.24, bias)
        rate += (unbiased - rate) * (1 - expf(-dt / Growth.Pace.tauSmooth))
    }

    /// Apply the same fixed-rate decay after a sleeping window wakes. Bound
    /// the work for long suspensions to four seconds and one final sample.
    public mutating func advanceRest(_ idleSeconds: Float) {
        guard isPaced, !moving, idleSeconds.isFinite, idleSeconds > 0 else { return }
        let stepped = min(idleSeconds, 4)
        let whole = Int(floorf(stepped / Growth.substep + 1e-4))
        let remaining = stepped - Float(whole) * Growth.substep
        for _ in 0..<whole { decayRestStep(Growth.substep) }
        if remaining > 1e-6 { decayRestStep(remaining) }
        if idleSeconds > 4 { decayRestStep(idleSeconds - 4) }
    }

    /// Ease the existing acceleration back toward zero as a wider viewport
    /// lowers the target, avoiding a visible velocity corner during rewrap.
    private mutating func brakeRewrap(dt: Float, spring: Spring, height: Double, target: Double) {
        restAge = 0
        let remaining = target - height
        let (offset, _) = spring.sample(from: Float(-remaining), velocity: v, target: 0, at: dt)
        let limit = Double(Growth.Caps.max * dt)
        let delta = min(max(target + Double(offset) - height, -limit), limit)
        let landed = delta <= remaining
        setExactH(landed ? target : height + delta)
        v = landed ? 0 : Float(delta / Double(dt))
        let brake = Growth.Pace.jBrake * dt
        a = landed ? 0 : a + min(brake, max(-a, -brake))
        age += dt
    }

    /// One substep of the C^2 rate-adaptive cushion controller (`Pace::Climbing`, `climb`).
    private mutating func climb(dt: Float, edge: StreamEdge, superseded: Bool) {
        guard case .climbing(let oldEnded, let restart, let oldActive, _) = pace else { return }
        typealias P = Growth.Pace
        // Correct the startup bias in the two-pole arrival-rate estimate.
        let active = streaming ? min(oldActive + dt, 10) : oldActive
        if streaming { quietAge = min(quietAge + dt, 10) }
        let bias = 1 - expf(-(active + 0.14) / P.tauRate)
        rawRate *= expf(-dt / P.tauRate)
        let unbiased = rawRate / max(bias, 0.24)
        rate += (unbiased - rate) * (1 - expf(-dt / P.tauSmooth))
        let ended = streaming ? 0 : oldEnded + dt
        let boost = min(1, max(0, restart / P.restartDecay))
        let waiting = !streaming && superseded
        pace = .climbing(ended: ended, restart: max(restart - dt, 0), active: active, superseded: waiting)

        // Ease from reading speed into landing speed. A mounted successor
        // waits behind this row only while a significant part is still hidden.
        let ramp: Float = waiting ? 0.016 : P.landRamp
        let u = min(1, max(0, ended / ramp))
        let blend = u * u * (3 - 2 * u)
        let fullLine = !edge.lineLag && edge.clip && edge.maskMax > 0
        let trail = edge.trail > 0 ? edge.trail : (fullLine ? min(24, max(7.5, edge.maskMax * 0.75)) : 0)
        let accel = edge.accel > 0 ? edge.accel : (fullLine ? 1100 : 0)
        let mount = P.mountBoost(h, boost)
        let limited = !waiting && accel > 0
        let aUp = limited ? accel + max(3200 - accel, 0) * mount : P.aUp
        let aBrake = limited ? max(aUp * 1.6, 2200) : P.aBrake
        let jUp = limited ? min(aUp * 24, P.jUp) : P.jUp
        let jBrake = limited ? min(aBrake * 36, P.jBrake) : P.jBrake
        let aStop = aBrake * 0.72
        let beta = (aStop * aStop) / jBrake

        // Reserve enough distance for jerk-limited braking. A short reply
        // still reveals its first line before holding back a trailing cushion.
        let rc = min(rate, P.vMax)
        let envelope = (rc * rc) / (2 * aStop) + (rc * aStop) / (2 * jBrake)
        let base = trail > 0 ? trail : P.cBase
        let cap = max(P.cCap, base * 1.6)
        // With a default edge, let slow streams creep between arrivals.
        // Ease into the short-reply landing law after 305 ms without growth.
        let pause = min(1, max(0, (quietAge - 0.305) / 0.04))
        let useShort: Float = trail > 0 ? 1 : pause
        let shortCap = max(target - 16, target * 0.25)
        let rawCushion = min(base * (rc / (rc + P.r0)) + P.kEnv * envelope, cap)
        let c0 = rawCushion + (min(rawCushion, shortCap) - rawCushion) * useShort
        let cushion = c0 * (1 - blend)
        let feed = rc * (1 - blend)
        let brakingHeight: Float
        if a > 0 {
            let t0 = a / jBrake
            brakingHeight = h + v * t0 + (a * a * a) / (6 * jBrake * jBrake)
        } else {
            brakingHeight = h
        }
        let left = Float(max(Double(target) - exactH, 0))
        let distance = max(target - brakingHeight, 0)
        let parabola = (sqrtf(beta * beta + 8 * aStop * distance) - beta) * 0.5
        let approach: Float = waiting ? 20 : (accel > 0 ? 13.5 : 16 + 24 * blend)
        let stop = distance < 2 * aStop / (approach * approach)
            ? min(parabola, approach * distance + 0.5) : parabola

        // Both branches meet at the same speed at left == cushion, avoiding
        // chatter as a steady stream traverses the cushion boundary.
        let shortPull = (1 - min(1, max(0, (target - 22) / 18))) * useShort
        let maxGain = trail > 0 ? P.kPTrail : P.kPStream
        let gainFloor = 2 + (maxGain - 2) * max(boost, shortPull)
        let idlePull = (1 - min(1, max(0, rc / 18))) * useShort
        let shortGain: Float = trail > 0 ? 3 : 14
        let creep = (1.45 + (maxGain - 1.45) * boost) + 4.2 * idlePull * idlePull + shortGain * shortPull
        let gain = min(maxGain, max(gainFloor, rc / 5))
        let boundary = max(feed, creep * cushion)
        let whileReading = left >= cushion
            ? boundary + gain * (left - cushion)
            : (cushion > 1e-5 ? boundary * (left / cushion) : 0)
        let landing: Float
        if waiting {
            landing = max(26 * left, max(rc, v))
        } else if accel > 0 {
            landing = min(15 * left, max(max(rc, v), 9.5 * left))
        } else {
            landing = P.kPLand * left
        }
        let desired = whileReading * (1 - blend) + landing * blend
        let reference = min(min(desired, stop), P.vMax)
        let command = min(aUp, max(-aBrake, P.kV * (reference - v)))
        a += min(jUp * dt, max(-jBrake * dt, command - a))
        let vNext = v + a * dt
        if vNext <= 0.0 {
            v = 0.0
            a = 0.0
        } else {
            v = vNext
        }
        let nextH = exactH + Double(v) * Double(dt)
        if nextH >= Double(target) {
            setExactH(Double(target))
            v = 0
            a = 0
        } else {
            setExactH(nextH)
        }
        age += dt
    }
}
