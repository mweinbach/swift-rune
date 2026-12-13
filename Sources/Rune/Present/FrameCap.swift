// RunePresent pacing/frame_cap and Rune window/surface/frame_cap.
// Instants and periods are monotonic wall-clock seconds throughout this file.

public typealias Steering = DisplayLinkSteering
public typealias SteeringEvent = DisplayLinkSteeringEvent
public typealias SteeredRun = DisplayLinkSteeredRun
public enum SteeringEffect: Sendable {}

public let STEERED_IDLE = DisplayLinkConstants.steeredIdle
public let STEERED_RUN_GAP = DisplayLinkConstants.steeredRunGap
public let STEERED_RUN_MAX = DisplayLinkConstants.steeredRunMax

@discardableResult
public func stepSteering(state: inout Steering, event: SteeringEvent) -> Effects<SteeringEffect> {
    stepDisplayLinkSteering(state: &state, event: event)
    return .none
}

internal func normalizeFpsCap(_ fps: Float) -> Float {
    fps.isFinite && fps > 0 ? max(1, fps) : 0
}

internal func ambientPeriodFromFps(_ fps: Float?) -> Double? {
    guard let fps else { return nil }
    let hz = normalizeFpsCap(fps)
    guard hz > 0 else { return nil }
    // Match Duration::from_secs_f64 including rates whose period rounds to zero.
    let nanos = (1_000_000_000 / Double(hz)).rounded(.toNearestOrEven)
    return nanos > 0 ? nanos * 1e-9 : nil
}

public enum FrameCapDecision: Equatable, Sendable {
    case allow
    case `defer`(until: Double)
}

/// One independent cap per window. A window being actively steered can run at
/// display rate. Otherwise the slower of the applicable opt-in limits wins.
public struct FrameCap: Equatable, Sendable {
    private let ambientPeriod: Double?
    private let unfocusedPeriod: Double?
    public private(set) var focused: Bool
    public private(set) var steering: Steering = .ambient
    private var lastFrame: Double?
    public private(set) var deferred = false
    private var urgent = false

    public init(ambientPeriod: Double? = nil, unfocusedPeriod: Double? = nil, focused: Bool = true) {
        self.ambientPeriod = ambientPeriod.flatMap { $0 > 0 && $0.isFinite ? $0 : nil }
        self.unfocusedPeriod = unfocusedPeriod.flatMap { $0 > 0 && $0.isFinite ? $0 : nil }
        self.focused = focused
    }

    public init(ambientFps: Float?, unfocusedFps: Float?, focused: Bool = true) {
        self.init(ambientPeriod: ambientPeriodFromFps(ambientFps),
                  unfocusedPeriod: ambientPeriodFromFps(unfocusedFps), focused: focused)
    }

    public var enabled: Bool { ambientPeriod != nil || unfocusedPeriod != nil }

    public func capPeriod(at now: Double) -> Double? {
        guard !steering.isSteered(at: now) else { return nil }
        if !focused, let unfocusedPeriod { return max(unfocusedPeriod, ambientPeriod ?? 0) }
        return ambientPeriod
    }

    public func nextAllowed(at now: Double) -> Double? {
        guard !urgent, let lastFrame, let period = capPeriod(at: now) else { return nil }
        let due = lastFrame + period
        return due > now && due.isFinite ? due : nil
    }

    public mutating func request(at now: Double) -> FrameCapDecision {
        defer { urgent = false }
        if let until = nextAllowed(at: now) {
            deferred = true
            return .defer(until: until)
        }
        deferred = false
        return .allow
    }

    public func deadline(_ now: Double) -> Double? {
        deferred ? nextAllowed(at: now) ?? now : nil
    }

    public mutating func takeDue(_ now: Double) -> Bool {
        guard deferred, nextAllowed(at: now) == nil else { return false }
        deferred = false
        return true
    }

    /// True when the caller must wake a previously deferred redraw.
    @discardableResult
    public mutating func noteInput(at now: Double) -> Bool {
        stepSteering(state: &steering, event: .input(at: now))
        defer { deferred = false }
        return deferred
    }

    @discardableResult
    public mutating func setFocused(_ focused: Bool) -> Bool {
        let gained = !self.focused && focused
        self.focused = focused
        if !focused {
            urgent = false
            stepSteering(state: &steering, event: .focusLost)
        }
        return gained && admitOnce()
    }

    @discardableResult
    public mutating func admitOnce() -> Bool {
        guard enabled else { return false }
        urgent = true
        defer { deferred = false }
        return deferred
    }

    public mutating func armUrgent() {
        if enabled { urgent = true }
    }

    public mutating func notePresented(frameStart: Double, submitted: Double) {
        guard enabled else { return }
        urgent = false
        deferred = false
        // Keep fractional phase through ordinary scheduling jitter. After a
        // missed tick reanchor to the actual frame to avoid a catch-up burst.
        if let previous = lastFrame, let period = capPeriod(at: frameStart),
           frameStart >= previous + period, frameStart - (previous + period) <= period / 4 {
            lastFrame = previous + period
        } else {
            lastFrame = frameStart
        }
        stepSteering(state: &steering, event: .presented(at: submitted))
    }

    public mutating func clearDeferred() { deferred = false }

    public mutating func resetTiming() {
        lastFrame = nil
        deferred = false
        urgent = false
    }

    /// Preserve slow timers until a redraw has actually been deferred. Frame
    /// motion and polls faster than the display never need to wake it early.
    public func clampRuntimeDeadline(
        now: Double, poll: (polled: Double?, due: Double)?, pollDeadline: Double?,
        motionDeadline: Double?, subFrameThreshold: Double
    ) -> Double? {
        var earliest = pollDeadline
        let allowed = nextAllowed(at: now)
        if let pollDeadline, let allowed {
            let subFrame: Bool
            if let poll, let polled = poll.polled {
                subFrame = max(0, poll.due - polled) < subFrameThreshold
            } else { subFrame = false }
            if deferred || subFrame { earliest = max(pollDeadline, allowed) }
        }
        if let motionDeadline {
            let deadline = max(motionDeadline, allowed ?? motionDeadline)
            earliest = min(deadline, earliest ?? deadline)
        }
        return earliest
    }
}
