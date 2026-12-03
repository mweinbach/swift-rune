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

    /// A streaming row's C^2 jerk-limited climb (`El.streaming`, `growth::pace`, upstream 0fe180b4b):
    /// a 3-state (h, v, a) plant with a 2-pole arrival rate estimator, rate-adaptive cushion
    /// C_0(r) (C_0(0) = 0 on pauses and 1-line replies), and a lookahead jerk-limited
    /// zero-overshoot braking barrier v_stop(d_stop).
    public enum Pace {
        /// 1st-pole arrival-rate time constant (s); unit DC gain into `rawRate`.
        public static let tauRate: Float = 0.50
        /// 2nd-pole smoothing time constant (s) from `rawRate` into `rate`.
        public static let tauSmooth: Float = 0.12
        /// Legacy alias kept for external readers.
        public static let window: Float = tauRate
        /// Base rate-adaptive cushion (pt) at moderate-to-high token rates.
        public static let cBase: Float = 6.0
        /// Scale on the braking stopping-envelope cushion term.
        public static let kEnv: Float = 0.52
        /// Half-saturation rate (pt/s) for the C_0(r) cushion (ensures C_0(0) = 0).
        public static let r0: Float = 6.0
        /// Maximum steady-state cushion (pt).
        public static let cCap: Float = 28.8
        /// Proportional cushion gain while streaming (1/s).
        public static let kPStream: Float = 6.0
        /// Proportional landing gain once the stream ends (1/s).
        public static let kPLand: Float = 90.0
        /// Smoothstep blend duration into landing gain once streaming ends (s).
        public static let landRamp: Float = 0.02
        /// Velocity-to-acceleration feedback gain (1/s).
        public static let kV: Float = 25.0
        /// Acceleration limits (pt/s^2): upward pickup and downward braking.
        public static let aUp: Float = 6000.0
        public static let aBrake: Float = 8000.0
        /// Jerk limits (pt/s^3): C^2 smooth pickup and responsive braking.
        public static let jUp: Float = 300_000.0
        public static let jBrake: Float = 400_000.0
        /// Streaming velocity ceiling (pt/s; covers ~450 tok/s without saturation).
        public static let vMax: Float = 960.0
        /// Seconds without a new word that make the next one a restart rather than a steady creep.
        public static let restartAfter: Float = 0.4
        /// Legacy alias kept for internal restart bookkeeping.
        public static let restartDecay: Float = 0.25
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
        case climbing(ended: Float, restart: Float)
    }

    enum Stage: Sendable, Equatable {
        case free
        case stopAt(Float)

        func aim(_ target: Float) -> Float {
            switch self {
            case .free: return target
            case .stopAt(let at): return at
            }
        }

        var isSet: Bool {
            if case .stopAt = self { return true }
            return false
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
        !atRest(remaining: target - h) || mask > 0.01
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
        // `age` here is how long a resting row has waited: a word after a real pause gets
        // the higher floor; one in a steady slow stream keeps creeping.
        let wasMovingNow = moving
        let restart = streaming && !wasMovingNow && age > Growth.Pace.restartAfter
        if !wasMovingNow {
            age = 0.0
        }
        if streaming {
            let dtH = Swift.max(0.0, newTarget - target)
            if dtH > 1e-4 {
                rawRate += dtH / Growth.Pace.tauRate
            }
            if restart, case .climbing(let ended, _) = pace {
                pace = .climbing(ended: ended, restart: Growth.Pace.restartDecay)
            }
        }
        target = newTarget
        span = abs(target - h)
        stage = .free
        give = nil
        if case .fold(let spring, let feather, let limit, _) = motion {
            let newShut = target < h
            if target < h && h > limit {
                h = Swift.max(limit, target)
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
        h -= cut
        span = abs(target - h)
        lift = .riding(pinned: pinned)
        return cut
    }

    public mutating func rideUp(_ rise: Float) {
        rideUpWithin(rise, sweep: .infinity)
    }

    /// `rideUp`, with the spring's travel capped at `sweep` points: the rest lands at once out
    /// of view (`Stage.stopAt`), so opening a very tall fold at a pinned end never drags
    /// thousands of points of it across the viewport (`ride_up_within`, upstream 0fe180b4b).
    public mutating func rideUpWithin(_ rise: Float, sweep: Float) {
        let from = currentLift()
        let curH = h
        let full = Swift.max(0.0, rise)
        let capped = full > Swift.max(0.0, sweep)
        let travel = capped ? Swift.max(0.0, sweep) : full
        let stageAt = Swift.min(target, curH + travel)
        let d = stageAt - curH
        let end = target - stageAt
        let b: Float = d > 1.0 / 64.0 ? (end - from) / d : 0.0
        lift = .easing(a: d > 1.0 / 64.0 ? (from - b * curH) : end, b: b)
        stage = .stopAt(stageAt)
        span = d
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
        if case .stopAt(let at) = stage { return at }
        return nil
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
        if streaming && pace == .rest {
            pace = .climbing(ended: 0.0, restart: 0.0)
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

    internal mutating func step(by dt: Float, spring baseSpring: Spring, edge: StreamEdge, carryingTail: Bool) {
        let prevH = h
        let activeSpring = baseSpring.withDuration(
            Swift.max(baseSpring.duration, duration) * Swift.max(edge.duration, 0.05)
        )
        let aim = stage.aim(target)
        let rem = aim - h

        if stage.isSet && abs(rem) < 1.0 {
            restore += currentLift()
            lift = .none
            h = target
            v = 0.0
            a = 0.0
            stage = .free
        } else if atRest(remaining: rem) {
            h = target
            v = 0.0
            a = 0.0
            // Time still passes while a paced row rests, so a word after a pause can tell the
            // pause from a steady stream's next word; a retarget at rest clears it.
            if isPaced { age += dt }
        } else if case .climbing = pace, rem > 0.0 {
            climb(dt: dt)
        } else if case .climbing = pace, rem <= 0.0 {
            // Window-wider rewrap shrank target below h: reset streaming acceleration and fall through.
            a = 0.0
            let (x, _) = activeSpring.sample(from: h, velocity: v, target: target, at: dt)
            let lim = Growth.Caps.max * dt
            let d = Swift.min(Swift.max(x - h, -lim), lim)
            let landed = d <= rem
            h = landed ? target : h + d
            v = landed ? 0.0 : d / dt
            age += dt
        } else if !streaming, case .fold(let own, _, _, _) = motion {
            let (x, nextV) = own.sample(from: h, velocity: v, target: aim, at: dt)
            let landed = (rem >= 0.0 && x >= aim) || (rem <= 0.0 && x <= aim)
            h = landed ? aim : x
            v = landed ? 0.0 : nextV
            age += dt
        } else if whole {
            let scaled = activeSpring.withDuration(
                activeSpring.duration * Float.maximum(sqrtf(span / Growth.wholeReach), 1.0)
            )
            let (x, nextV) = scaled.sample(from: h, velocity: v, target: target, at: dt)
            let landed = (rem >= 0.0 && x >= target) || (rem <= 0.0 && x <= target)
            h = landed ? target : x
            v = landed ? 0.0 : nextV
            age += dt
        } else {
            let (x, _) = activeSpring.sample(from: h, velocity: v, target: target, at: dt)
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

            var d = x - h
            let lim = cap * dt
            d = Swift.min(Swift.max(d, -lim), lim)
            let landed = (rem >= 0.0 && d >= rem) || (rem <= 0.0 && d <= rem)
            if landed {
                d = rem
            }
            h += d
            v = landed ? 0.0 : (d / dt)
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
            mask = Swift.max(mask - edge.shrink * dt, aimMask)
        }

        if case .climbing = pace {} else {
            rawRate *= expf(-dt / Growth.Pace.tauRate)
            rate += (rawRate - rate) * (1.0 - expf(-dt / Growth.Pace.tauSmooth))
        }
        if !moving {
            if !stage.isSet {
                h = target
                v = 0.0
                a = 0.0
            }
            if !isShut { lift = .none }
            if !streaming {
                pace = .rest
                rate = 0.0
                rawRate = 0.0
                a = 0.0
            }
        }
    }

    /// One substep of the C^2 rate-adaptive cushion controller (`Pace::Climbing`, `climb`).
    private mutating func climb(dt: Float) {
        guard case .climbing(var ended, var restart) = pace else { return }
        typealias P = Growth.Pace
        // 1. 2-pole arrival rate filter (unit DC gain, 0 pt/s step on retarget).
        rawRate *= expf(-dt / P.tauRate)
        rate += (rawRate - rate) * (1.0 - expf(-dt / P.tauSmooth))
        // 2. C^1 smoothstep landing blend once streaming finishes.
        ended = streaming ? 0.0 : (ended + dt)
        let boost = Swift.min(Swift.max(restart / P.restartDecay, 0.0), 1.0)
        restart = Swift.max(restart - dt, 0.0)
        pace = .climbing(ended: ended, restart: restart)
        let u = Swift.min(Swift.max(ended / P.landRamp, 0.0), 1.0)
        let lambda = u * u * (3.0 - 2.0 * u)
        // 3. Global jerk-limited stopping envelope s_env(v) & inverse v_stop(d).
        let beta = (P.aBrake * P.aBrake) / P.jBrake
        let rc = Swift.min(rate, P.vMax)
        let sEnv = (rc * rc) / (2.0 * P.aBrake) + (rc * P.aBrake) / (2.0 * P.jBrake)
        // 4. Rate-adaptive cushion C_eff(r, lambda); C_0(0) = 0 on pauses & 1-line replies.
        let c0 = Swift.min(P.cBase * (rc / (rc + P.r0)) + P.kEnv * sEnv, P.cCap)
        let cEff = c0 * (1.0 - lambda)
        let vFF = rc * (1.0 - lambda)
        // 5. Lookahead zero-overshoot velocity reference.
        let hZ: Float
        if a > 0.0 {
            let t0 = a / P.jBrake
            hZ = h + v * t0 + (a * a * a) / (6.0 * P.jBrake * P.jBrake)
        } else {
            hZ = h
        }
        let rem = Swift.max(0.0, target - h)
        let dStop = Swift.max(0.0, target - hZ)
        let vStop = (sqrtf(beta * beta + 8.0 * P.aBrake * dStop) - beta) * 0.5
        let kFloor = 2.0 + (P.kPStream - 2.0) * boost
        let kStream = Swift.min(Swift.max(rc / 3.0, kFloor), P.kPStream)
        let vTrack: Float
        if rem >= cEff {
            let kP = kStream + (P.kPLand - kStream) * lambda
            vTrack = vFF + kP * (rem - cEff)
        } else {
            let creep = Swift.min(Swift.max(vFF / Swift.max(cEff, 1e-3), kFloor), Swift.max(kFloor, 3.6))
            let kP = creep + (P.kPLand - creep) * lambda
            vTrack = kP * rem
        }
        let vRef = Swift.min(Swift.min(vTrack, vStop), P.vMax)
        // 6. Jerk-limited C^2 integration (no post-integration velocity corners).
        let aCmd = Swift.min(Swift.max(P.kV * (vRef - v), -P.aBrake), P.aUp)
        a += Swift.min(Swift.max(aCmd - a, -P.jBrake * dt), P.jUp * dt)
        let vNext = v + a * dt
        if vNext <= 0.0 {
            v = 0.0
            a = 0.0
        } else {
            v = vNext
        }
        let nextH = h + v * dt
        if nextH >= target {
            h = target
            v = 0.0
            a = 0.0
        } else {
            h = nextH
        }
        age += dt
    }
}
