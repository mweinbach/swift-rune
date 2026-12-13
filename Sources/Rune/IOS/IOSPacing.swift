import Foundation

// Pure, clock-injected `CADisplayLink` pacing for `RuneIOSView`
// (`crates/rune/src/platform/ios/pacing.rs`, upstream 67ce84d6d + 7587a9ef8):
//
// 1. Simulator fallback watchdog (`IOSPacer`): on headless iOS simulators where `CADisplayLink`
//    never delivers callbacks, arms a short watchdog (`watchdogTimeout`) when the link unpauses,
//    falls back to chained 60 Hz deadlines (`fallbackPeriod`) if `CADisplayLink` stays silent,
//    preserves the next eligible 60 Hz deadline across short pause/resume cycles, and yields back
//    to `CADisplayLink` immediately if a native callback ever arrives.
// 2. Target-timestamp pacer (`IOSTargetPacer`) and touch latency math: converts
//    `CADisplayLink.targetTimestamp` and `UITouch.timestamp` (both `CACurrentMediaTime` seconds)
//    onto `IOSInstant` with monotonic clamping across steady frames, clock jitter, wrap/jump
//    glitches, pause/resume cycles, and fallback timer ticks.
//
// Free of UIKit and libdispatch so every transition runs headless with a deterministic clock.

/// A monotonic instant (`crate::time::Instant`): an exact offset from an arbitrary origin.
public struct IOSInstant: Sendable, Hashable, Comparable, CustomStringConvertible {
    public var sinceOrigin: Duration

    public init(_ sinceOrigin: Duration) { self.sinceOrigin = sinceOrigin }

    public init(seconds: Double) { self.sinceOrigin = .seconds(seconds) }

    /// Read the same monotonic clock as the host's frame pipeline.
    public static func now() -> IOSInstant { IOSInstant(.nanoseconds(RuneExecutionContext.uptimeNanoseconds)) }

    public static func < (lhs: IOSInstant, rhs: IOSInstant) -> Bool { lhs.sinceOrigin < rhs.sinceOrigin }
    public static func + (lhs: IOSInstant, rhs: Duration) -> IOSInstant { IOSInstant(lhs.sinceOrigin + rhs) }
    public static func - (lhs: IOSInstant, rhs: Duration) -> IOSInstant { IOSInstant(lhs.sinceOrigin - rhs) }

    /// `Instant::saturating_duration_since`: zero when `earlier` is later than `self`.
    public func saturatingDurationSince(_ earlier: IOSInstant) -> Duration {
        let d = sinceOrigin - earlier.sinceOrigin
        return d < .zero ? .zero : d
    }

    /// Seconds since the origin.
    public var seconds: Double {
        let c = sinceOrigin.components
        return Double(c.seconds) + Double(c.attoseconds) * 1e-18
    }

    public var description: String { "IOSInstant(\(seconds)s)" }
}

/// Pacing constants and helpers (`pacing.rs` free functions).
public enum IOSPacing {
    /// How long an unpaused `CADisplayLink` may stay silent before simulator fallback engages.
    public static let watchdogTimeout: Duration = .milliseconds(250)
    /// Target frame interval for main-queue fallback pacing (60 Hz).
    public static let fallbackPeriod: Duration = .nanoseconds(1_000_000_000 / 60)
    /// Maximum forward lead accepted from `targetTimestamp - CACurrentMediaTime()`. Covers every
    /// real refresh rate down to 10 Hz ProMotion LTPO while clamping bogus forward jumps.
    public static let maxTargetLeadSecs: Double = 0.100
    /// Maximum backward age accepted when mapping `UITouch.timestamp` onto `IOSInstant`.
    public static let maxTouchAgeSecs: Double = 5.0

    /// Rust `Duration::from_secs_f64`: nearest whole nanosecond.
    @inlinable
    public static func duration(seconds: Double) -> Duration {
        .nanoseconds(Int64((seconds * 1e9).rounded(.toNearestOrEven)))
    }

    /// Resolves a usable presentation target from a `CADisplayLink` callback: prefers
    /// `targetTimestamp`, falls back to `timestamp + duration` when that is unavailable/zero, and
    /// returns `nil` when neither is valid (for example on simulators reporting all zeros).
    public static func resolveDisplayLinkTarget(targetTimestamp: Double, timestamp: Double, duration: Double) -> Double? {
        if targetTimestamp.isFinite && targetTimestamp > 0 { return targetTimestamp }
        if timestamp.isFinite && timestamp > 0 && duration.isFinite && duration > 0 {
            let sum = timestamp + duration
            if sum.isFinite && sum > 0 { return sum }
        }
        return nil
    }

    /// Converts a `UITouch.timestamp` (`touchMediaSecs`, `CACurrentMediaTime` seconds) into a
    /// monotonic instant anchored at `(now, mediaNow)`. Non-positive / non-finite timestamps and
    /// timestamps at or ahead of `mediaNow` fall back to `now`; ages beyond `maxTouchAgeSecs`
    /// clamp to `now - maxTouchAgeSecs`.
    public static func touchInstant(now: IOSInstant, mediaNow: Double, touchMediaSecs: Double) -> IOSInstant {
        guard mediaNow.isFinite, mediaNow >= 0, touchMediaSecs.isFinite, touchMediaSecs > 0 else { return now }
        let age = mediaNow - touchMediaSecs
        guard age.isFinite, age > 0 else { return now }
        return now - duration(seconds: Swift.min(age, maxTouchAgeSecs))
    }

    /// Touch-to-frame latency from a touch's arrival to a frame's presentation instant.
    public static func touchToFrameLatency(touchAt: IOSInstant, frameTarget: IOSInstant) -> Duration {
        frameTarget.saturatingDurationSince(touchAt)
    }
}

/// Which native frame deadline elapsed before the fallback timer took over.
public enum IOSWatchdogReason: String, Sendable, Hashable, CustomStringConvertible {
    case initialStart = "initial_start"
    case postForeground = "post_foreground"
    public var description: String { rawValue }
}

public struct IOSWatchdogReport: Sendable, Equatable {
    public let reason: IOSWatchdogReason
    public let attempt: AttemptToken
    public let timeout: Duration
    public let elapsed: Duration
    public let hadNativeTick: Bool
    public let tripCount: UInt32

    private func milliseconds(_ value: Duration) -> Int128 {
        let parts = value.components
        return Int128(parts.seconds) * 1_000 + Int128(parts.attoseconds / 1_000_000_000_000_000)
    }

    public func diagnosticMessage() -> String {
        "display-link watchdog tripped (\(reason); elapsed=\(milliseconds(elapsed))ms, " +
        "timeout=\(milliseconds(timeout))ms, had_native_tick=\(hadNativeTick), " +
        "trip=\(tripCount)): falling back to 60 Hz timer pacing"
    }

    public func emitDiagnostic(window: String? = nil) {
        Diagnostic.emit(.surface, .degraded, .displayLinkWatchdogTripped,
                        window: window, message: diagnosticMessage())
    }
}

/// Explicit pacing mode of the display link (`pacing::State`).
public enum IOSPacerState: Sendable, Equatable {
    /// Paused; `CADisplayLink` has neither ticked nor timed out into fallback pacing.
    case paused
    /// A reattached or foregrounded link must arm a fresh watchdog when resumed.
    case pausedPostForeground
    /// Unpaused; waiting up to `watchdogTimeout` for the first `CADisplayLink` tick.
    case watching(attempt: AttemptToken, due: IOSInstant)
    /// `CADisplayLink` delivered at least one native tick and is driving frames.
    case nativeRunning
    /// `CADisplayLink` delivered a native tick earlier and is currently paused.
    case nativePaused
    /// `CADisplayLink` stayed silent past the watchdog; main-queue timers pace at 60 Hz.
    case fallback(attempt: AttemptToken, due: IOSInstant)
    /// Fallback pacing is paused; `nextDue` preserves the next eligible 60 Hz frame time.
    case fallbackPaused(nextDue: IOSInstant)
    /// The link was invalidated on teardown; terminal.
    case invalidated
}

/// Inputs driving `IOSPacer.step` (`pacing::Event`).
public enum IOSPacerEvent: Sendable, Equatable {
    /// The link was unpaused at `now`.
    case resume(now: IOSInstant)
    /// A new layer was attached or the scene returned from the background.
    case foreground(now: IOSInstant)
    /// The link was paused.
    case pause
    /// A real `CADisplayLink` callback fired.
    case nativeTick
    /// A timer scheduled by `.scheduleTimer` fired at `now`.
    case timerFired(attempt: AttemptToken, now: IOSInstant)
    /// The link was invalidated during teardown.
    case invalidate
}

/// Declarative side effects of `IOSPacer.step` (`pacing::Effect`).
public enum IOSPacerEffect: Sendable, Equatable {
    /// Schedule a one-shot main-queue timer after `delay` carrying fencing token `attempt`.
    /// Always emitted before `.deliverTick` so the next 60 Hz tick stays armed even if
    /// delivering the current frame fails (matching `CADisplayLink` retrying next vsync).
    case scheduleTimer(attempt: AttemptToken, delay: Duration)
    /// Deliver a display-link tick to the view.
    case watchdogTripped(IOSWatchdogReport)
    case deliverTick
}

/// Watchdog + 60 Hz simulator fallback pacer (`pacing::Pacer`).
public struct IOSPacer: Sendable, Equatable {
    public private(set) var state: IOSPacerState = .paused
    private var seq = Seq()
    public private(set) var hadNativeTick = false
    public private(set) var tripCount: UInt32 = 0
    public private(set) var watchdogReason: IOSWatchdogReason?
    private var armedAt: IOSInstant?

    public init() {}

    private static func nextDeadline(_ due: IOSInstant, now: IOSInstant) -> IOSInstant {
        let next = due + IOSPacing.fallbackPeriod
        return next > now ? next : now + IOSPacing.fallbackPeriod
    }

    public mutating func step(_ event: IOSPacerEvent) -> [IOSPacerEffect] {
        stepWithWindow(event, window: nil)
    }

    public mutating func stepWithWindow(_ event: IOSPacerEvent, window: String?) -> [IOSPacerEffect] {
        let effects = stepPure(event)
        for case .watchdogTripped(let report) in effects { report.emitDiagnostic(window: window) }
        return effects
    }

    private mutating func arm(_ reason: IOSWatchdogReason, at now: IOSInstant) -> [IOSPacerEffect] {
        let attempt = seq.nextAttempt()
        let due = now + IOSPacing.watchdogTimeout
        watchdogReason = reason
        armedAt = now
        state = .watching(attempt: attempt, due: due)
        return [.scheduleTimer(attempt: attempt, delay: due.saturatingDurationSince(now))]
    }

    /// Pure transition for hosts which emit diagnostics after unlocking.
    public mutating func stepPure(_ event: IOSPacerEvent) -> [IOSPacerEffect] {
        if state == .invalidated { return [] }
        if case .nativeTick = event { hadNativeTick = true }
        defer {
            if case .watching = state {} else {
                watchdogReason = nil
                armedAt = nil
            }
        }
        switch (state, event) {
        case (_, .invalidate):
            state = .invalidated
            return []
        case let (.paused, .resume(now)):
            return arm(.initialStart, at: now)
        case let (.pausedPostForeground, .resume(now)),
             let (.nativeRunning, .foreground(now)), let (.fallback, .foreground(now)):
            return arm(.postForeground, at: now)
        case (.nativePaused, .foreground), (.fallbackPaused, .foreground):
            state = .pausedPostForeground
            return []
        case (.paused, .foreground), (.pausedPostForeground, .foreground),
             (.watching, .foreground), (.pausedPostForeground, .nativeTick),
             (.pausedPostForeground, .pause):
            return []
        case (.nativePaused, .resume):
            state = .nativeRunning
            return []
        case let (.fallbackPaused(nextDue), .resume(now)):
            let attempt = seq.nextAttempt()
            let due = Swift.max(nextDue, now)
            state = .fallback(attempt: attempt, due: due)
            return [.scheduleTimer(attempt: attempt, delay: due.saturatingDurationSince(now))]
        case (.watching, .resume), (.nativeRunning, .resume), (.fallback, .resume):
            return []
        case (.watching, .pause):
            state = watchdogReason == .postForeground ? .pausedPostForeground : .paused
            return []
        case (.nativeRunning, .pause):
            state = .nativePaused
            return []
        case let (.fallback(_, due), .pause):
            state = .fallbackPaused(nextDue: due)
            return []
        case (.paused, .pause), (.nativePaused, .pause), (.fallbackPaused, .pause):
            return []
        case (.watching, .nativeTick), (.fallback, .nativeTick):
            state = .nativeRunning
            return []
        case (.paused, .nativeTick), (.fallbackPaused, .nativeTick):
            state = .nativePaused
            return []
        case (.nativeRunning, .nativeTick), (.nativePaused, .nativeTick):
            return []
        case let (.watching(attempt, due), .timerFired(fired, now)) where fired == attempt,
             let (.fallback(attempt, due), .timerFired(fired, now)) where fired == attempt:
            if now < due {
                let next = seq.nextAttempt()
                let delay = due.saturatingDurationSince(now)
                if case .watching = state {
                    state = .watching(attempt: next, due: due)
                } else {
                    state = .fallback(attempt: next, due: due)
                }
                return [.scheduleTimer(attempt: next, delay: delay)]
            }
            let nextDue = Self.nextDeadline(due, now: now)
            let next = seq.nextAttempt()
            state = .fallback(attempt: next, due: nextDue)
            let timer = IOSPacerEffect.scheduleTimer(attempt: next, delay: nextDue.saturatingDurationSince(now))
            if let reason = watchdogReason, let armedAt {
                if tripCount < .max { tripCount += 1 }
                let report = IOSWatchdogReport(reason: reason, attempt: fired, timeout: IOSPacing.watchdogTimeout,
                                               elapsed: now.saturatingDurationSince(armedAt),
                                               hadNativeTick: hadNativeTick, tripCount: tripCount)
                return [timer, .watchdogTripped(report), .deliverTick]
            }
            return [timer, .deliverTick]
        case (_, .timerFired):
            return []
        case (.invalidated, _):
            return []
        }
    }
}

/// Explicit phase of the `targetTimestamp -> IOSInstant` monotonic pacer (`TargetPhase`).
public enum IOSTargetPhase: Sendable, Equatable {
    /// No frame has been paced yet.
    case idle
    /// Actively pacing after reaching `lastTarget`; `lastMedia` records the previous
    /// `CADisplayLink` target in media seconds when the last tick came from the display link.
    case active(lastTarget: IOSInstant, lastMedia: Double?)
    /// Paused after reaching `lastTarget`; preserves the monotonic floor while dropping the
    /// media-clock anchor across the pause.
    case paused(lastTarget: IOSInstant)
}

/// Output of `IOSTargetPacer.nextTarget` for one rendered frame (`PacedFrame`).
public struct IOSPacedFrame: Sendable, Equatable {
    /// Monotonic presentation target for the frame clock.
    public var target: IOSInstant
    /// `true` when anchored from a valid `CADisplayLink` target timestamp; `false` when a
    /// fallback timer tick or invalid/zero timestamp fell back to `now`.
    public var fromDisplayLink: Bool
}

/// Monotonic `CADisplayLink.targetTimestamp -> IOSInstant` pacer for one view (`TargetPacer`).
public struct IOSTargetPacer: Sendable, Equatable {
    public private(set) var phase: IOSTargetPhase = .idle

    public init() {}

    /// Last monotonically clamped frame target emitted, if any.
    public var lastTarget: IOSInstant? {
        switch phase {
        case .idle: return nil
        case let .active(lastTarget, _), let .paused(lastTarget): return lastTarget
        }
    }

    /// Marks the display link paused (idle settle, backgrounding, or detach), preserving the
    /// monotonic floor while discarding any stale media-clock anchor.
    public mutating func pause() {
        if let last = lastTarget { phase = .paused(lastTarget: last) }
    }

    /// Computes the monotonic presentation instant for a frame arriving at `now` with
    /// `CACurrentMediaTime() == mediaNow` and optional display-link `targetTimestamp`.
    ///
    /// - A valid finite positive `targetTimestamp` (with finite non-negative `mediaNow`) maps
    ///   `lead = clamp(targetTimestamp - mediaNow, 0, maxTargetLeadSecs)` ahead of `now`.
    /// - Missing or invalid timestamps fall back to `now`.
    /// - Every returned target is clamped to `>= lastTarget`.
    public mutating func nextTarget(now: IOSInstant, mediaNow: Double, targetTimestamp: Double?) -> IOSPacedFrame {
        let previous = lastTarget
        let candidate: IOSInstant
        let fromLink: Bool
        let nextMedia: Double?
        if let ts = targetTimestamp, ts.isFinite, ts > 0, mediaNow.isFinite, mediaNow >= 0 {
            let rawLead = ts - mediaNow
            let lead = rawLead.isFinite ? Swift.min(Swift.max(rawLead, 0), IOSPacing.maxTargetLeadSecs) : 0
            candidate = now + IOSPacing.duration(seconds: lead)
            fromLink = true
            nextMedia = ts
        } else {
            candidate = now
            fromLink = false
            nextMedia = nil
        }
        let target = previous.map { Swift.max(candidate, $0) } ?? candidate
        phase = .active(lastTarget: target, lastMedia: nextMedia)
        return IOSPacedFrame(target: target, fromDisplayLink: fromLink)
    }
}
