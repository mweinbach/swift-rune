import Foundation
import RuneMotion

/// How whole mouse-wheel notches ease to their target when wheel glide is enabled
/// (`App.wheelGlide`, `Tx.setWheelGlide`) — upstream `runtime/scroll/wheel.rs::WheelCurve`
/// (a32871137). Default `.chromium`; configured at launch by `App.wheelCurve` /
/// `ConfiguredOverlay.wheelCurve` and while running by `Tx.setWheelCurve`.
public enum WheelCurve: Sendable, Equatable, Hashable {
    /// Chromium's `kInverseDelta` ease-in-out (`cubic-bezier(0.42, 0, 0.58, 1)` over 100–200 ms,
    /// shortening as distance grows). Matches Chrome on macOS, Windows, and Linux.
    case chromium
    /// Fast-starting critically damped spring (`Spring(duration: 0.24, bounce: 0)`): reaches 10%
    /// of a notch in ~21 ms and halfway in ~65 ms while keeping peak per-frame steps near Chromium's.
    case fastStart
    /// Custom cubic Bézier timing function `cubic-bezier(x1, y1, x2, y2)` over Chromium's
    /// distance-scaled duration (100–200 ms). `x1` and `x2` are clamped to `[0, 1]`; non-finite
    /// parameters fall back to `.chromium`.
    case cubicBezier(Float, Float, Float, Float)
    /// Custom analytic spring. Retargeted notches keep velocity without overshooting when sent
    /// nearer; invalid parameters fall back to `.fastStart`.
    case spring(Spring)

    /// The default curve (`WheelCurve::default()`).
    public static let `default`: WheelCurve = .chromium

    /// The critically damped spring backing `.fastStart` (`WheelCurve::FAST_START_SPRING`).
    public static let fastStartSpring = Spring(duration: 0.24, bounce: 0.0)
}

/// One notched wheel's ease from `from` to `to` (offsets in points), `t` seconds into its current
/// segment — upstream `runtime/scroll/wheel.rs::WheelEase` (renamed from the earlier `WheelCurve`
/// struct in a32871137), matching Chromium's `ScrollOffsetAnimationCurve`
/// (`cc/animation/scroll_offset_animation_curve.cc`, `kInverseDelta`) for `.chromium` (`#1150`).
///
/// Each notch updates the target; a notch that arrives mid-motion retargets from the current
/// position while keeping velocity, so stacked notches flow as one motion. Bézier eases last
/// 200 ms (up to 120 device px) down to 100 ms (480+ device px); spring eases settle within
/// `springLand`. Rendered offsets snap to whole device pixels.
public struct WheelEase: Sendable, Equatable {
    public static let longestFrames: Double = 12.0
    public static let shortestFrames: Double = 6.0
    public static let rampStartDevicePx: Double = 120.0
    public static let rampEndDevicePx: Double = 480.0
    public static let epsilonDevicePx: Double = 0.01
    /// Displacement (points) within which a spring wheel ease lands (velocity under 40× that),
    /// matching `ScrollGlide.land` (`SPRING_LAND`).
    public static let springLand: Float = 0.1
    /// Hard time cap (seconds) so a degenerate spring ease can never spin forever (`SPRING_MAX_T`).
    public static let springMaxT: Double = 120.0
    /// Chromium's default ease-in-out control points (`CHROMIUM_BEZIER`).
    public static let chromiumBezier = CubicBezier(0.42, 0.0, 0.58, 1.0)

    /// Active curve mechanics for one ease (`CurveKind`).
    public enum Kind: Sendable, Equatable {
        /// `base` is the curve for fresh segments from rest; `ease` the active segment curve
        /// (its initial tangent adjusted on retarget); `duration` the segment's seconds.
        case bezier(base: CubicBezier, ease: CubicBezier, duration: Double)
        /// `v0` is the initial velocity at `t = 0` of this segment (points per second);
        /// `landed` is set once settled within `springLand` or landed immediately.
        case spring(spring: Spring, v0: Double, landed: Bool)

        /// The public curve this kind follows (`CurveKind::curve`).
        public var curve: WheelCurve {
            switch self {
            case .bezier(let base, _, _):
                return base == WheelEase.chromiumBezier ? .chromium : .cubicBezier(base.x1, base.y1, base.x2, base.y2)
            case .spring(let spring, _, _):
                return .spring(spring)
            }
        }
    }

    public var from: Double
    public var to: Double
    public var t: Double
    public var kind: Kind
    /// Set since a notch began from rest until its first non-catch-up frame: time a frame
    /// catches up for motion that was already running is none of its.
    public var fresh: Bool
    /// The last offset this curve wrote to the viewport (for `follow(offset:)` adjustments).
    public var appliedOffset: Double
    /// True when a notch aimed at the viewport's end (`stickBottom` follows growth).
    public var toEnd: Bool

    /// An ease from `from` to `to`, `scale` device pixels to a point, following `curve`.
    public init(from: Double, to: Double, scale: Double, curve: WheelCurve = .chromium) {
        self.from = from
        self.to = to
        self.t = 0.0
        switch curve {
        case .chromium:
            kind = .bezier(base: Self.chromiumBezier, ease: Self.chromiumBezier, duration: Self.duration(delta: to - from, scale: scale))
        case .cubicBezier(let x1, let y1, let x2, let y2):
            let base = Self.sanitizeBezier(x1, y1, x2, y2)
            kind = .bezier(base: base, ease: base, duration: Self.duration(delta: to - from, scale: scale))
        case .fastStart:
            kind = .spring(spring: WheelCurve.fastStartSpring, v0: 0.0, landed: false)
        case .spring(let s):
            kind = .spring(spring: Self.sanitizeSpring(s), v0: 0.0, landed: false)
        }
        self.fresh = true
        self.appliedOffset = from
        self.toEnd = false
    }

    private init(from: Double, to: Double, kind: Kind, fresh: Bool, appliedOffset: Double) {
        self.from = from
        self.to = to
        self.t = 0.0
        self.kind = kind
        self.fresh = fresh
        self.appliedOffset = appliedOffset
        self.toEnd = false
    }

    /// No ease, at rest at `offset`: where a notch's ease starts from when none is running. It is
    /// finished, so a notch that sends it nowhere new moves nothing (`WheelEase::still`).
    public static func still(at offset: Double, curve: WheelCurve = .chromium) -> WheelEase {
        let kind: Kind
        switch curve {
        case .chromium:
            kind = .bezier(base: chromiumBezier, ease: chromiumBezier, duration: 0.0)
        case .cubicBezier(let x1, let y1, let x2, let y2):
            let base = sanitizeBezier(x1, y1, x2, y2)
            kind = .bezier(base: base, ease: base, duration: 0.0)
        case .fastStart:
            kind = .spring(spring: WheelCurve.fastStartSpring, v0: 0.0, landed: true)
        case .spring(let s):
            kind = .spring(spring: sanitizeSpring(s), v0: 0.0, landed: true)
        }
        return WheelEase(from: offset, to: offset, kind: kind, fresh: false, appliedOffset: offset)
    }

    /// Non-finite control points fall back to Chromium's (`sanitize_bezier`).
    static func sanitizeBezier(_ x1: Float, _ y1: Float, _ x2: Float, _ y2: Float) -> CubicBezier {
        if x1.isFinite && y1.isFinite && x2.isFinite && y2.isFinite {
            return CubicBezier(x1, y1, x2, y2)
        }
        return chromiumBezier
    }

    /// Degenerate springs fall back to `WheelCurve.fastStartSpring` (`sanitize_spring`).
    static func sanitizeSpring(_ s: Spring) -> Spring {
        if s.duration.isFinite && s.duration > 0 && s.duration < 1e4
            && s.bounce.isFinite && s.bounce > -1 && s.bounce < 1 {
            return s
        }
        return WheelCurve.fastStartSpring
    }

    /// Bézier segment duration in seconds, or `nil` for a spring ease.
    public var duration: Double? {
        if case .bezier(_, _, let duration) = kind { return duration }
        return nil
    }

    /// Shifts start and target by any external offset change since `appliedOffset` (`ApplyAdjustment`).
    public mutating func follow(offset: Double) {
        let moved = offset - appliedOffset
        if moved != 0.0 {
            from += moved
            to += moved
            appliedOffset = offset
        }
    }

    /// Preview and regular paint advance from the same precise offset. At
    /// fractional display scales the Float projection of an applied pixel
    /// can be a few ulps away, which must not retarget an easing curve.
    mutating func sampledOffset(from offset: Double, limit: Double, scale: Double,
                               followsBottom: Bool = false, dt: Double, catchUp: Bool) -> Double {
        follow(offset: offset)
        if target > limit || (followsBottom && limit > target) {
            _ = retarget(to: limit, scale: scale)
            aimedAtEnd(followsBottom)
        }
        advance(dt: dt, catchUp: catchUp)
        // Keep the Double curve continuous while moving. RigidGlide applies
        // the presentation shift, so quantize the offset only at rest.
        let raw = min(max(0, value), limit)
        let next: Double
        if followsBottom && (limit - raw) * scale <= 1.0 / 64.0 {
            next = limit
        } else if isDone {
            next = Self.onGridOrEnd(raw, max: limit, scale: scale)
        } else {
            next = raw
        }
        applied(next)
        return next
    }

    /// Records the offset this curve just applied to the viewport.
    public mutating func applied(_ offset: Double) {
        appliedOffset = offset
    }

    /// Destination offset in logical points.
    public var target: Double { to }

    /// Marks whether the current target was clamped to the viewport's end.
    public mutating func aimedAtEnd(_ atEnd: Bool) {
        toEnd = atEnd
    }

    /// Current eased offset in logical points.
    public var value: Double {
        switch kind {
        case .bezier(_, let ease, let duration):
            if duration <= 0.0 || t >= duration { return to }
            let (y, _) = ease.evalWithSlope(Float(t / duration))
            return from + (to - from) * Double(y)
        case .spring(let spring, let v0, let landed):
            if landed { return to }
            if t <= 0.0 { return from }
            let (d, _) = spring.sample(from: Float(from - to), velocity: Float(v0), target: 0, at: Float(t))
            return to + Double(d)
        }
    }

    /// Current velocity in points per second.
    public var velocity: Double {
        switch kind {
        case .bezier(_, let ease, let duration):
            if duration <= 0.0 || t >= duration { return 0.0 }
            let (_, slope) = ease.evalWithSlope(Float(t / duration))
            return Double(slope) * (to - from) / duration
        case .spring(let spring, let v0, let landed):
            if landed { return 0.0 }
            if t <= 0.0 { return v0 }
            let (_, v) = spring.sample(from: Float(from - to), velocity: Float(v0), target: 0, at: Float(t))
            return Double(v)
        }
    }

    /// True once the curve has reached its target.
    public var isDone: Bool {
        switch kind {
        case .bezier(_, _, let duration): return t >= duration
        case .spring(_, _, let landed): return landed
        }
    }

    /// Advances the curve by `dt` seconds: a frame's own step, or (`catchUp`) the time a frame
    /// charges to motion already running, which a notch that came since then doesn't take.
    /// Infinite `dt` lands immediately.
    public mutating func advance(dt: Double, catchUp: Bool = false) {
        // Landing at once (reduced motion, or an app that turned the glide off) lands whatever.
        if dt.isInfinite {
            fresh = false
            switch kind {
            case .bezier(_, _, let duration): t = max(duration, 0.0)
            case .spring(let spring, let v0, _): kind = .spring(spring: spring, v0: v0, landed: true)
            }
            return
        }
        // A step of nothing (a commit's `step_scroll(0.0)`) isn't the first frame.
        if dt == 0.0 { return }
        // A Bézier ease from rest starts at its first frame, as Chromium's does (the first frame
        // after a notch draws where it was and the next frame moves). A spring ease skips
        // pre-notch catch-up time and steps immediately on its first real frame.
        if fresh {
            if catchUp { return }
            fresh = false
            if case .bezier = kind { return }
        }
        switch kind {
        case .bezier(_, _, let duration):
            t = min(t + dt, max(duration, 0.0))
        case .spring(let spring, let v0, let landed):
            if landed { return }
            t += dt
            let (d, v) = spring.sample(from: Float(from - to), velocity: Float(v0), target: 0, at: Float(t))
            if (abs(d) < Self.springLand && abs(v) < 40.0 * Self.springLand) || t >= Self.springMaxT {
                kind = .spring(spring: spring, v0: v0, landed: true)
            }
        }
    }

    /// Sends it on to `newTarget` from where it is now, keeping its current curve kind and speed.
    /// Returns `false` when it's already there and nothing is left to move.
    @discardableResult
    public mutating func retarget(to newTarget: Double, scale: Double) -> Bool {
        retarget(to: newTarget, scale: scale, curve: kind.curve)
    }

    /// Sends it on to `newTarget` from where it is now on `curve`, keeping its speed
    /// (`retarget_with`, Chromium's `UpdateTarget`). Returns `false` when it's already there.
    @discardableResult
    public mutating func retarget(to newTarget: Double, scale: Double, curve: WheelCurve) -> Bool {
        // What it last put the viewport at stays: a new segment starts from there.
        let savedApplied = appliedOffset
        let moving = sendTo(newTarget, scale: scale, curve: curve)
        appliedOffset = savedApplied
        return moving
    }

    private mutating func land(at target: Double) {
        from = target
        to = target
        t = 0.0
        switch kind {
        case .bezier(let base, let ease, _): kind = .bezier(base: base, ease: ease, duration: 0.0)
        case .spring(let spring, _, _): kind = .spring(spring: spring, v0: 0.0, landed: true)
        }
    }

    private mutating func sendTo(_ newTarget: Double, scale: Double, curve: WheelCurve) -> Bool {
        if abs((to - newTarget) * scale) < Self.epsilonDevicePx {
            to = newTarget
            return !isDone
        }
        let at = value
        let delta = newTarget - at
        if abs(delta * scale) < Self.epsilonDevicePx {
            land(at: newTarget)
            return false
        }
        if isDone {
            self = WheelEase(from: at, to: newTarget, scale: scale, curve: curve)
            return true
        }
        switch curve {
        case .chromium, .cubicBezier:
            let base: CubicBezier
            if case .cubicBezier(let x1, let y1, let x2, let y2) = curve {
                base = Self.sanitizeBezier(x1, y1, x2, y2)
            } else {
                base = Self.chromiumBezier
            }
            if fresh && t == 0.0 {
                from = at
                to = newTarget
                t = 0.0
                kind = .bezier(base: base, ease: base, duration: Self.duration(delta: delta, scale: scale))
                return true
            }
            let v = velocity
            // At this speed it would get there in this long, with room to ease out: a long
            // segment after a fast one would make it rubber-band (`VelocityBasedDurationBound`).
            // Heading the other way, there's no bound.
            let rawBound = (v != 0.0) ? (delta / v * 2.5) : Double.infinity
            let bound = (abs(v * scale) < Self.epsilonDevicePx || rawBound < 0.0) ? Double.infinity : rawBound
            let nextDuration = min(Self.duration(delta: delta, scale: scale), bound)
            if nextDuration < Self.epsilonDevicePx {
                land(at: newTarget)
                return false
            }
            // The new segment starts at the old one's speed (`EaseInOutWithInitialSlope`). It
            // keeps whether its first frame has come.
            let slope = Float(min(1000.0, max(-1000.0, v * nextDuration / delta)))
            let rx1: Float = base.x1 > 1e-3 ? base.x1 : 0.1
            let ease = CubicBezier(rx1, min(1000, max(-1000, rx1 * slope)), base.x2, base.y2)
            from = at
            to = newTarget
            t = 0.0
            kind = .bezier(base: base, ease: ease, duration: nextDuration)
            return true
        case .fastStart, .spring:
            let spring: Spring
            if case .spring(let s) = curve { spring = Self.sanitizeSpring(s) } else { spring = WheelCurve.fastStartSpring }
            let v = (fresh && t == 0.0) ? 0.0 : velocity
            let v0 = Double(ScrollAxisHelper.retargetV(spring: spring, offset: at, v: Float(v), to: newTarget))
            from = at
            to = newTarget
            t = 0.0
            kind = .spring(spring: spring, v0: v0, landed: false)
            return true
        }
    }

    /// Rounds `offset` points onto the nearest whole device pixel (`scale` device px per pt).
    public static func devicePixel(_ offset: Double, scale: Double) -> Double {
        scale > 0.0 ? (offset * scale).rounded() / scale : offset
    }

    /// Snaps `offset` to the device grid, letting `max` win when within 1 device pixel of the end.
    public static func onGridOrEnd(_ offset: Double, max limit: Double, scale: Double) -> Double {
        let snapped = devicePixel(offset, scale: scale)
        if (limit - snapped) * scale < 1.0 { return limit }
        return min(max(0.0, snapped), limit)
    }

    /// Bézier easing duration in seconds for `delta` logical points at `scale` device pixels per point.
    public static func duration(delta: Double, scale: Double) -> Double {
        let slope = (shortestFrames - longestFrames) / (rampEndDevicePx - rampStartDevicePx)
        let raw = longestFrames - rampStartDevicePx * slope + abs(delta * scale) * slope
        let frames = min(longestFrames, max(shortestFrames, raw))
        return frames / 60.0
    }
}

extension Runtime {
    /// Enables or disables Chromium-style notched mouse wheel gliding (`Runtime::set_wheel_glide`, `#1150`).
    /// Reduced motion always lands notched wheel scrolls immediately regardless of this flag.
    public func setWheelGlide(_ enabled: Bool) {
        wheelGlideEnabled = enabled
        if !enabled {
            landAllWheelCurves()
        }
    }

    /// Whether notched wheel events currently glide (`wheelGlideEnabled && !reducedMotion`).
    public var wheelGlides: Bool {
        wheelGlideEnabled && !reducedMotion
    }

    /// Whether mouse-wheel notch easing is on for this runtime (`Runtime::wheel_glide`).
    public var wheelGlide: Bool { wheelGlideEnabled }

    /// Easing curve used for whole mouse-wheel notches when wheel glide is enabled (default
    /// `.chromium`, configured by `App.wheelCurve` or `ConfiguredOverlay.wheelCurve`;
    /// `Runtime::wheel_curve`, a32871137).
    public var wheelCurve: WheelCurve { wheelCurveSetting }

    /// Sets the easing curve used for whole mouse-wheel notches on this runtime
    /// (`Runtime::set_wheel_curve`). Subsequent notches, including one retargeting an in-flight
    /// ease, use `curve`.
    public func setWheelCurve(_ curve: WheelCurve) {
        wheelCurveSetting = curve
    }

    internal var hasActiveWheelGlides: Bool {
        !wheelCurvesY.isEmpty || !wheelCurvesX.isEmpty
    }

    /// A wheel carries content beneath a stationary pointer. Keep entries
    /// deferred until the last hand-scroll sample has settled. Explicit
    /// hand-driven app glides retain their separate release behavior.
    internal func wheelEaseBegan(path: String, at now: Double) {
        scrollRequestsState.stepCancel()
        dismissHelpOnScroll(at: now)
        if let scrollIdx = nodeByPath[path] {
            cancelPressedOnScrollIfNeeded(scrollNodeIndex: scrollIdx, at: now)
        }
    }

    internal func wheelTargetY64(for path: String) -> Double {
        wheelCurvesY[path]?.target ?? preciseScrollOffset(path: path).y
    }

    internal func wheelTargetX64(for path: String) -> Double {
        wheelCurvesX[path]?.target ?? preciseScrollOffset(path: path).x
    }

    internal func wheelTargetY(for path: String) -> Float { Float(wheelTargetY64(for: path)) }

    internal func wheelTargetX(for path: String) -> Float { Float(wheelTargetX64(for: path)) }

    internal func cancelWheelGlides(for path: String, vertical: Bool = true, horizontal: Bool = true) {
        if vertical { wheelCurvesY.removeValue(forKey: path) }
        if horizontal { wheelCurvesX.removeValue(forKey: path) }
    }

    internal func landAllWheelCurves() {
        for (path, curve) in wheelCurvesY {
            var next = preciseScrollOffset(path: path)
            next.y = min(max(0, curve.target), preciseScrollMax(path: path).y)
            storePreciseScrollOffset(next, path: path)
        }
        for (path, curve) in wheelCurvesX {
            var next = preciseScrollOffset(path: path)
            next.x = min(max(0, curve.target), preciseScrollMax(path: path).x)
            storePreciseScrollOffset(next, path: path)
        }
        wheelCurvesY.removeAll(keepingCapacity: true)
        wheelCurvesX.removeAll(keepingCapacity: true)
    }

    @discardableResult
    internal func startOrRetargetWheelNotchY(path: String, dy: Float, at now: Double) -> Bool {
        startOrRetargetWheelNotchY(path: path, dy: dy, at: now, scheduleWake: true)
    }

    internal func startOrRetargetWheelNotchY(path: String, dy: Float, at now: Double, scheduleWake: Bool) -> Bool {
        guard scrollMaxExtents[path] != nil else { return false }
        let limitD = preciseScrollMax(path: path).y
        let curOffset = preciseScrollOffset(path: path).y
        let scale = Double(inputScale())
        let curveCfg = wheelCurveSetting
        var curve = wheelCurvesY[path] ?? WheelEase.still(at: curOffset, curve: curveCfg)
        curve.follow(offset: curOffset)
        let rawTarget = curve.target - Double(dy)
        let clamped = min(max(0.0, rawTarget), limitD)
        let raw = WheelEase.onGridOrEnd(clamped, max: limitD, scale: scale)
        let target = snapOffset(path: path, horizontal: false, raw: raw, start: curve.target, direction: -Double(dy))
        let sticks = nodeByPath[path].map { flatNodes[$0].el.layout.stickBottom } ?? false
        let moving = curve.retarget(to: target, scale: scale, curve: curveCfg)
        curve.aimedAtEnd(sticks && limitD > 0.5 && (limitD - target) * scale < 1.0)
        if !moving {
            if wheelCurvesY[path] != nil {
                wheelCurvesY.removeValue(forKey: path)
            }
            return false
        }
        if !wheelGlides {
            wheelCurvesY.removeValue(forKey: path)
            var next = preciseScrollOffset(path: path)
            if target != curOffset {
                next.y = target
                scrollCommands.store(next, path: path)
                applyManualScroll(path: path, to: Vec2(Float(next.x), Float(next.y)), at: now)
            }
            if sticks && dy > 0 && target >= limitD - 0.5 { detachAtShrinkingEnd(path) }
            else if curve.toEnd { armAtScrollEnd(path) }
            else { wasPinnedToBottom.remove(path) }
            return target != curOffset
        }
        wheelCurvesY[path] = curve
        scrollGlidingPaths.remove(path)
        if !curve.toEnd { wasPinnedToBottom.remove(path) }
        wheelEaseBegan(path: path, at: now)
        if scheduleWake { wakeAt(now) }
        return true
    }

    @discardableResult
    internal func startOrRetargetWheelNotchX(path: String, dx: Float, at now: Double) -> Bool {
        guard scrollMaxExtents[path] != nil else { return false }
        let limitD = preciseScrollMax(path: path).x
        let curOffset = preciseScrollOffset(path: path).x
        let isRtl = nodeByPath[path].map { flatNodes[$0].flow == .rtl } ?? false
        let signDx = isRtl ? -Double(dx) : Double(dx)
        let scale = Double(inputScale())
        let curveCfg = wheelCurveSetting
        var curve = wheelCurvesX[path] ?? WheelEase.still(at: curOffset, curve: curveCfg)
        curve.follow(offset: curOffset)
        let rawTarget = curve.target - signDx
        let clamped = min(max(0.0, rawTarget), limitD)
        let raw = WheelEase.onGridOrEnd(clamped, max: limitD, scale: scale)
        let target = snapOffset(path: path, horizontal: true, raw: raw, start: curve.target, direction: -signDx)
        let moving = curve.retarget(to: target, scale: scale, curve: curveCfg)
        if !moving {
            wheelCurvesX.removeValue(forKey: path)
            return false
        }
        if !wheelGlides {
            wheelCurvesX.removeValue(forKey: path)
            var next = preciseScrollOffset(path: path)
            if target != curOffset {
                next.x = target
                scrollCommands.store(next, path: path)
                applyManualScroll(path: path, to: Vec2(Float(next.x), Float(next.y)), at: now)
            }
            return target != curOffset
        }
        wheelCurvesX[path] = curve
        slice2State.scrollHorizontalVelocities.removeValue(forKey: path)
        scrollGlidingPaths.remove(path)
        wheelEaseBegan(path: path, at: now)
        wakeAt(now)
        return true
    }

    /// Advances all active notched wheel glide curves on the device pixel grid (`#1150`).
    /// Returns `true` when any viewport offset changed.
    @discardableResult
    internal func stepWheelGlides(dt: Double, catchUp: Bool = false, at now: Double, reposition: Bool = true) -> Bool {
        guard !wheelCurvesY.isEmpty || !wheelCurvesX.isEmpty else { return false }
        let scale = Double(inputScale())
        let stepDt = wheelGlides ? dt : Double.infinity
        var movedAny = false

        if !wheelCurvesY.isEmpty {
            let paths = Array(wheelCurvesY.keys)
            for path in paths {
                guard var curve = wheelCurvesY[path], scrollMaxExtents[path] != nil else {
                    wheelCurvesY.removeValue(forKey: path)
                    continue
                }
                let limitD = preciseScrollMax(path: path).y
                var cur = preciseScrollOffset(path: path)
                let sticks = nodeByPath[path].map { flatNodes[$0].el.layout.stickBottom } ?? false
                let followsBottom = sticks && curve.toEnd
                let beforeY = cur.y
                let nextY = curve.sampledOffset(from: cur.y, limit: limitD, scale: scale,
                                                followsBottom: followsBottom, dt: stepDt, catchUp: catchUp)
                if nextY != cur.y {
                    cur.y = nextY
                    storePreciseScrollOffset(cur, path: path)
                    frameMovedScrollPaths.insert(path)
                    markScrollMovedByHand(path: path, trackHover: false)
                    movedAny = true
                }
                let reachedEnd = sticks && curve.toEnd && nextY == limitD
                if stepDt > 0 && (!curve.isDone && !reachedEnd || abs(nextY - beforeY) > 1e-6) {
                    armHandScroll(path: path, at: now, fromFrame: true)
                }
                if curve.isDone || reachedEnd {
                    wheelCurvesY.removeValue(forKey: path)
                    if sticks && !curve.toEnd && nextY <= beforeY && nextY >= limitD - 0.5 {
                        detachAtShrinkingEnd(path)
                    } else if reachedEnd || (sticks && nextY >= limitD - 0.5) {
                        armAtScrollEnd(path)
                    }
                } else {
                    wheelCurvesY[path] = curve
                }
            }
        }

        if !wheelCurvesX.isEmpty {
            let paths = Array(wheelCurvesX.keys)
            for path in paths {
                guard var curve = wheelCurvesX[path], scrollMaxExtents[path] != nil else {
                    wheelCurvesX.removeValue(forKey: path)
                    continue
                }
                let limitD = preciseScrollMax(path: path).x
                var cur = preciseScrollOffset(path: path)
                let beforeX = cur.x
                let nextX = curve.sampledOffset(from: cur.x, limit: limitD, scale: scale,
                                                dt: stepDt, catchUp: catchUp)
                if nextX != cur.x {
                    cur.x = nextX
                    storePreciseScrollOffset(cur, path: path)
                    frameMovedScrollPaths.insert(path)
                    markScrollMovedByHand(path: path, trackHover: false)
                    movedAny = true
                }
                if stepDt > 0 && (!curve.isDone || abs(nextX - beforeX) > 1e-6) {
                    armHandScroll(path: path, at: now, fromFrame: true)
                }
                if curve.isDone {
                    wheelCurvesX.removeValue(forKey: path)
                } else {
                    wheelCurvesX[path] = curve
                }
            }
        }

        if movedAny {
            scrollMovedSinceLastFrame = true
            if scrollRequiresCommit {
                commitFor(why: scrollCommitWhy, at: now, cut: false)
            } else if reposition {
                updateScrollPositions(at: now)
            }
        }
        return movedAny
    }
}

// MARK: - App / overlay wheel curve builders (`app/config.rs`, `overlay/options.rs`, a32871137)

extension App {
    /// Sets the easing curve whole mouse-wheel notches use when `wheelGlide` is enabled for this
    /// app's window (default `.chromium`). `Tx.setWheelCurve` switches it while running
    /// (`App::wheel_curve`).
    ///
    /// ```swift
    /// App(spec).wheelCurve(.fastStart).run()
    /// ```
    public func wheelCurve(_ curve: WheelCurve) -> App<State> {
        var copy = self; copy.wheelCurveSetting = curve; return copy
    }
}

extension ConfiguredOverlay {
    /// Easing curve used for whole mouse-wheel notches in this overlay when wheel glide is
    /// enabled (`ConfiguredOverlay::wheel_curve`).
    public func wheelCurve(_ curve: WheelCurve) -> Self {
        var copy = self; copy.options.wheelCurve = curve; return copy
    }
}
