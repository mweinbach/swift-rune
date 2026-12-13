import Foundation

/// Animation clock supporting real display timestamps, slow-motion scaling, pause/resume,
/// and deterministic fixed-rate manual stepping for tests and headless scripts.
///
/// - Display mode: call `frame(host:)` / `sample(realNow:)` with the display link's target
///   presentation timestamp.
/// - Manual mode: prefer `ManualClock` for tests and offline renders so stepping a display clock
///   is rejected at compile time rather than trapping at runtime.
public struct Clock: Sendable {
    fileprivate enum Mode: Sendable {
        case display(anchorReal: Double?, anchorAnim: Double)
        case manual(hz: Double)
    }

    private var mode: Mode
    private var currentAnimTime: Double
    public private(set) var scale: Double
    public private(set) var isPaused: Bool
    public private(set) var frameCount: UInt64 = 0
    private var pausedRealTime: Double?

    fileprivate init(
        mode: Mode,
        currentAnimTime: Double,
        scale: Double,
        isPaused: Bool,
        frameCount: UInt64,
        pausedRealTime: Double?
    ) {
        self.mode = mode
        self.currentAnimTime = currentAnimTime
        self.scale = scale
        self.isPaused = isPaused
        self.frameCount = frameCount
        self.pausedRealTime = pausedRealTime
    }

    /// Creates a manual-mode snapshot from a `ManualClock` (`From<ManualClock> for Clock`).
    public init(_ manual: ManualClock) {
        self = manual.toClock()
    }

    /// Creates a real-time display clock. If `now` is `nil`, anchors on the first sampled frame.
    public static func display(now: Double? = nil) -> Clock {
        Clock(
            mode: .display(anchorReal: now, anchorAnim: 0.0),
            currentAnimTime: 0.0,
            scale: 1.0,
            isPaused: false,
            frameCount: 0,
            pausedRealTime: nil
        )
    }

    /// Creates a deterministic manual clock stepping at `1 / hz` seconds per `step()`.
    ///
    /// Prefer `ManualClock(hz:)` when stepping manually so calling `step()` on a display clock
    /// is rejected at compile time.
    ///
    /// - Precondition: `hz` must be finite and greater than `0.0`.
    public static func manual(hz: Double = 60.0) -> Clock {
        ManualClock(hz: hz).toClock()
    }

    /// Current animation time in seconds.
    public var now: Double { currentAnimTime }

    /// The manual frame interval `1 / hz`, or `nil` in display mode.
    public var frameInterval: Double? {
        if case let .manual(hz) = mode { return 1.0 / hz }
        return nil
    }

    /// Animation time for a host timestamp without advancing `now` or `frameCount`.
    public func timeAt(realNow: Double) -> Double {
        switch mode {
        case let .display(anchorReal, anchorAnim):
            guard let anchorReal, !isPaused else { return anchorAnim }
            let elapsed = max(0.0, realNow - anchorReal)
            return anchorAnim + elapsed * scale
        case .manual:
            return currentAnimTime
        }
    }

    /// Jumps animation time directly to `t` (for scrubbing or deterministic tests).
    public mutating func seek(to t: Double) {
        currentAnimTime = t
        if case .display = mode {
            // Re-anchor on next sample
            mode = .display(anchorReal: nil, anchorAnim: t)
        }
    }

    /// Samples the display clock at host timestamp `realNow` (seconds), updating `now`.
    @discardableResult
    public mutating func sample(realNow: Double) -> Double {
        frameCount &+= 1
        switch mode {
        case let .display(anchorReal, anchorAnim):
            if anchorReal == nil {
                mode = .display(anchorReal: realNow, anchorAnim: anchorAnim)
            }
            if isPaused {
                currentAnimTime = anchorAnim
                return currentAnimTime
            }
            currentAnimTime = timeAt(realNow: realNow)
            return currentAnimTime
        case .manual:
            return currentAnimTime
        }
    }

    /// Upstream alias for `sample(realNow:)`.
    @discardableResult
    public mutating func frame(host: Double) -> Double {
        sample(realNow: host)
    }

    /// Advances a manual clock by one frame (`scale / hz`) and returns the new timestamp.
    ///
    /// - Precondition: Must be called on a manual clock (`Clock.manual(hz:)`). Prefer `ManualClock`.
    @available(*, deprecated, message: "use `ManualClock(hz:)` and `ManualClock.step()` so stepping a display clock is a compile error")
    @discardableResult
    public mutating func step() -> Double {
        stepManual()
    }

    @discardableResult
    internal mutating func stepManual() -> Double {
        guard case let .manual(hz) = mode else {
            Self.stepOnDisplayClock()
        }
        frameCount &+= 1
        if !isPaused {
            currentAnimTime += scale / hz
        }
        return currentAnimTime
    }

    @inline(never)
    private static func stepOnDisplayClock() -> Never {
        preconditionFailure(
            "Clock.step called on a display clock; use Clock.frame(host:) for display clocks or ManualClock(hz:) for manual stepping"
        )
    }

    /// Advances animation time directly by `dt * scale` seconds.
    @discardableResult
    public mutating func advance(by dt: Double) -> Double {
        if isPaused || dt <= 0 { return currentAnimTime }
        currentAnimTime += dt * scale
        if case let .display(anchorReal, _) = mode {
            mode = .display(anchorReal: anchorReal.map { $0 + dt }, anchorAnim: currentAnimTime)
        }
        return currentAnimTime
    }

    /// Changes slow-motion scale (`[0.02, 4.0]`) without jumping running tracks.
    public mutating func setScale(_ newScale: Double, realNow: Double? = nil) {
        let clamped = newScale.clamped(to: 0.02...4.0)
        if case let .display(anchorReal, _) = mode, anchorReal != nil, let r = realNow {
            let t = timeAt(realNow: r)
            currentAnimTime = t
            mode = .display(anchorReal: r, anchorAnim: t)
        }
        scale = clamped
    }

    public mutating func pause(realNow: Double? = nil) {
        guard !isPaused else { return }
        if case let .display(anchorReal, _) = mode {
            let t = realNow.map { timeAt(realNow: $0) } ?? currentAnimTime
            currentAnimTime = t
            mode = .display(anchorReal: anchorReal, anchorAnim: t)
        }
        if let r = realNow {
            pausedRealTime = r
        }
        isPaused = true
    }

    public mutating func resume(realNow: Double? = nil) {
        guard isPaused else { return }
        isPaused = false
        if case let .display(_, anchorAnim) = mode {
            let r = realNow ?? pausedRealTime
            mode = .display(anchorReal: r, anchorAnim: anchorAnim)
        }
        pausedRealTime = nil
    }
}

/// A manually stepped animation clock for deterministic tests and offline renders (`clock.rs::ManualClock`).
///
/// `ManualClock.step()` advances by `1 / hz` seconds * scale (or nothing while paused) and
/// `ManualClock.seek(to:)` jumps directly to a timestamp. Kept separate from `Clock` so stepping
/// a display clock is rejected at compile time rather than trapping at runtime.
public struct ManualClock: Sendable, Equatable {
    private var base: Double
    private var hz: Double
    public private(set) var scale: Double
    public private(set) var isPaused: Bool
    public private(set) var frameCount: UInt64
    public private(set) var now: Double

    /// Driven by `step()` at a fixed rate, starting at tau = 0.
    ///
    /// - Precondition: `hz` must be finite and greater than `0.0`.
    public init(hz: Double = 60.0) {
        precondition(hz.isFinite && hz > 0.0, "ManualClock.init requires a finite positive frame rate")
        self.base = 0.0
        self.hz = hz
        self.scale = 1.0
        self.isPaused = false
        self.frameCount = 0
        self.now = 0.0
    }

    /// Unlabeled convenience matching `ManualClock::new(hz)`.
    public init(_ hz: Double) {
        self.init(hz: hz)
    }

    /// Advances one frame (`1 / hz` seconds * scale, or nothing while paused) and returns tau.
    @discardableResult
    public mutating func step() -> Double {
        frameCount &+= 1
        if !isPaused {
            base += scale / hz
        }
        now = base
        return now
    }

    /// Jumps to tau = `t` (scrubbing, deterministic tests).
    public mutating func seek(to t: Double) {
        base = t
        now = t
    }

    /// Unlabeled alias for `seek(to:)`.
    public mutating func seek(_ t: Double) {
        seek(to: t)
    }

    /// Slow motion (< 1) or fast-forward (> 1), clamped to `[0.02, 4.0]`.
    public mutating func setScale(_ newScale: Double) {
        scale = newScale.clamped(to: 0.02...4.0)
    }

    public mutating func pause() {
        isPaused = true
    }

    public mutating func resume() {
        isPaused = false
    }

    /// The manual frame interval (`1 / hz` seconds).
    public var frameInterval: Double {
        1.0 / hz
    }

    /// Snapshot as a `Clock` in manual mode.
    public func toClock() -> Clock {
        Clock(
            mode: .manual(hz: hz),
            currentAnimTime: now,
            scale: scale,
            isPaused: isPaused,
            frameCount: frameCount,
            pausedRealTime: nil
        )
    }
}
