import Foundation
import RuneMotion

// =============================================================================
// Caret Blink State Machine (`runtime/selection/blink.rs`, commit `7c3ebc0fd`)
// =============================================================================

/// Lightweight O(1) fingerprint of an active caret so focus switches, edits, caret moves, and
/// selection changes restart the blink cycle to visible without scanning long drafts.
public struct CaretFingerprint: Sendable, Equatable, Hashable {
    public var node: NodeId
    public var anchor: Int
    public var focus: Int
    public var upstream: Bool
    public var textLen: Int
    public var aroundHash: UInt64
    public var extraHash: UInt64

    public init(
        node: NodeId,
        anchor: Int,
        focus: Int,
        upstream: Bool,
        textLen: Int,
        aroundHash: UInt64,
        extraHash: UInt64
    ) {
        self.node = node
        self.anchor = anchor
        self.focus = focus
        self.upstream = upstream
        self.textLen = textLen
        self.aroundHash = aroundHash
        self.extraHash = extraHash
    }

    /// Fingerprint for a focused `textInput` node.
    public static func forInput(node: NodeId, edit: TextEdit) -> CaretFingerprint {
        let utf8Count = edit.text.utf8.count
        let focus = min(max(0, edit.cursor), utf8Count)
        let lo = max(0, focus - 8)
        let hi = min(utf8Count, focus + 8)
        var around: UInt64 = 14695981039346656037
        if lo < hi {
            let bytes = edit.text.utf8
            let start = bytes.index(bytes.startIndex, offsetBy: lo)
            let end = bytes.index(start, offsetBy: hi - lo)
            for byte in bytes[start..<end] {
                around ^= UInt64(byte)
                around &*= 1099511628211
            }
        }
        var extra: UInt64 = 0
        if !edit.secondaryCaretsStorage.isEmpty {
            extra = 14695981039346656037
            for c in edit.secondaryCarets() {
                extra ^= UInt64(bitPattern: Int64(c.anchor))
                extra &*= 1099511628211
                extra ^= UInt64(bitPattern: Int64(c.focus))
                extra &*= 1099511628211
                extra ^= (c.affinity == .upstream ? 1 : 0)
                extra &*= 1099511628211
            }
        }
        return CaretFingerprint(
            node: node,
            anchor: edit.anchor,
            focus: edit.cursor,
            upstream: edit.caretAffinity == .upstream,
            textLen: utf8Count,
            aroundHash: around,
            extraHash: extra
        )
    }

    /// Fingerprint for a collapsed `El.caretBrowsing(true)` caret.
    public static func forBrowse(node: NodeId, byte: Int, affinity: TextAffinity) -> CaretFingerprint {
        CaretFingerprint(
            node: node,
            anchor: byte,
            focus: byte,
            upstream: affinity == .upstream,
            textLen: 0,
            aroundHash: 0,
            extraHash: 0
        )
    }
}

/// Explicit phase of the caret blink state machine (`blink.rs::BlinkState`).
public enum CaretBlinkPhase: Sendable, Equatable {
    /// No blinking caret is active (unfocused, reduced motion, OS blink disabled,
    /// `El.caretBlink(false)`, range selection, IME composing, or caret clipped out of view).
    case inactive
    /// Caret is painted visible; flips to `.hidden` (or `.resting`) at `due`.
    case visible(target: CaretFingerprint, started: Double, attempt: UInt64, due: Double)
    /// Caret is hidden in the off phase; flips to `.visible` (or `.resting`) at `due`.
    case hidden(target: CaretFingerprint, started: Double, attempt: UInt64, due: Double)
    /// Caret was idle for `CaretBlinkMachine.idleTimeoutSeconds` and rests solid with zero wakes
    /// until `target` changes or explicit activity arrives.
    case pulsing(target: CaretFingerprint, started: Double, period: Double, alpha: Float)
    case resting(target: CaretFingerprint)
}

/// Inputs to `CaretBlinkMachine.step(_:)` (`blink.rs::BlinkEvent`).
public enum CaretBlinkEvent: Sendable, Equatable {
    /// User or focus activity (typing, caret navigation, click, focus move, window refocus).
    case activity
    /// Window lost focus, hid, or no blinking-eligible caret was painted this frame.
    case deactivate
    /// A blinking-eligible caret is being painted at `now` with `target` and `timing`.
    case observe(target: CaretFingerprint, timing: CaretBlinkTiming, now: Double)
    case pulse(target: CaretFingerprint, period: Double, now: Double)
    /// Frame clock reached `now` for the armed timer `attempt`.
    case tick(attempt: UInt64, now: Double, timing: CaretBlinkTiming)
}

/// Effects returned by `CaretBlinkMachine.step(_:)` (`blink.rs::BlinkEffect`).
public enum CaretBlinkEffect: Sendable, Equatable {
    /// Ask the runtime to wake at logical clock `due` without rebuilding the view.
    case wakeAt(Double)
}

/// Focused-caret blink state machine (`runtime/selection/blink.rs::CaretBlink`).
public struct CaretBlinkMachine: Sendable, Equatable {
    /// Seconds of caret inactivity after which blinking rests solid so a forgotten window stops waking.
    public static let idleTimeoutSeconds: Double = 60.0
    public static let pulseMinAlpha: Float = 0.15

    public static func pulseAlpha(elapsed: Double, period: Double) -> Float {
        guard elapsed.isFinite, period.isFinite, period > 0 else { return 1 }
        let phase = max(elapsed, 0).truncatingRemainder(dividingBy: period) / period
        let wave = 0.5 * (1 + cos(phase * (2 * .pi)))
        return pulseMinAlpha + (1 - pulseMinAlpha) * Float(wave)
    }
    private static let eps: Double = 1e-9

    private var seq: UInt64 = 0
    public private(set) var phase: CaretBlinkPhase = .inactive

    /// Preview a recorded pulse without advancing the machine. When any of
    /// these inputs have changed a full paint must observe the new phase.
    func peekPulseAlpha(target: CaretFingerprint, started: Double, period: Double, now: Double) -> Float? {
        guard now.isFinite, period.isFinite, period > 0,
              case .pulsing(let current, let start, let prior, _) = phase,
              target == current, abs(start - started) <= Self.eps,
              abs(period - prior) <= Self.eps, now + Self.eps >= start else { return nil }
        let elapsed = max(0, now - start)
        guard elapsed + Self.eps < Self.idleTimeoutSeconds else { return nil }
        return Self.pulseAlpha(elapsed: elapsed, period: period)
    }

    public init() {}

    private enum SampledPhase {
        case visible(due: Double)
        case hidden(due: Double)
        case resting
    }

    private static func samplePhase(started: Double, now: Double, timing: CaretBlinkTiming) -> SampledPhase {
        let elapsed = max(0.0, now - started)
        if elapsed + eps >= idleTimeoutSeconds {
            return .resting
        }
        let period = timing.on + timing.off
        let idleAt = started + idleTimeoutSeconds
        let cycles = floor((elapsed + eps) / period)
        let cycleStart = started + cycles * period
        let pos = max(0.0, now - cycleStart)
        if pos + eps < timing.on {
            return .visible(due: min(cycleStart + timing.on, idleAt))
        } else {
            return .hidden(due: min(cycleStart + period, idleAt))
        }
    }

    private mutating func nextAttempt() -> UInt64 {
        seq &+= 1
        if seq == 0 { seq = 1 }
        return seq
    }

    /// Pure state transition returning wake effects instead of performing them directly.
    @discardableResult
    public mutating func step(_ event: CaretBlinkEvent) -> [CaretBlinkEffect] {
        switch event {
        case .activity, .deactivate:
            phase = .inactive
            return []
        case let .pulse(target, period, now):
            guard now.isFinite, period.isFinite, period > 0 else {
                phase = .inactive
                return []
            }
            switch phase {
            case .resting(let previous) where previous == target:
                return []
            case let .pulsing(previous, started, was, _)
                where previous == target && abs(was - period) <= Self.eps && now + Self.eps >= started:
                let elapsed = max(0, now - started)
                if elapsed + Self.eps >= Self.idleTimeoutSeconds {
                    phase = .resting(target: target)
                } else {
                    phase = .pulsing(target: target, started: started, period: period,
                                     alpha: Self.pulseAlpha(elapsed: elapsed, period: period))
                }
            default:
                phase = .pulsing(target: target, started: now, period: period, alpha: 1)
            }
            return []
        case let .observe(target, timing, now):
            guard now.isFinite, timing.on.isFinite, timing.off.isFinite, timing.on > 0.0, timing.off > 0.0 else {
                phase = .inactive
                return []
            }
            switch phase {
            case .resting(let prev) where prev == target:
                return []
            case let .visible(prev, started, attempt, due) where prev == target && now + Self.eps >= started:
                return advanceTo(target: target, started: started, now: now, timing: timing, existing: (true, attempt, due))
            case let .hidden(prev, started, attempt, due) where prev == target && now + Self.eps >= started:
                return advanceTo(target: target, started: started, now: now, timing: timing, existing: (false, attempt, due))
            default:
                return startVisible(target: target, now: now, timing: timing)
            }
        case let .tick(attempt, now, timing):
            guard now.isFinite, timing.on.isFinite, timing.off.isFinite, timing.on > 0.0, timing.off > 0.0 else {
                return []
            }
            switch phase {
            case let .visible(target, started, a, due) where a == attempt && now + Self.eps >= due:
                return advanceTo(target: target, started: started, now: now, timing: timing, existing: nil)
            case let .hidden(target, started, a, due) where a == attempt && now + Self.eps >= due:
                return advanceTo(target: target, started: started, now: now, timing: timing, existing: nil)
            default:
                return []
            }
        }
    }

    private mutating func startVisible(target: CaretFingerprint, now: Double, timing: CaretBlinkTiming) -> [CaretBlinkEffect] {
        let due = min(now + timing.on, now + Self.idleTimeoutSeconds)
        let attempt = nextAttempt()
        phase = .visible(target: target, started: now, attempt: attempt, due: due)
        return [.wakeAt(due)]
    }

    private mutating func advanceTo(
        target: CaretFingerprint,
        started: Double,
        now: Double,
        timing: CaretBlinkTiming,
        existing: (visible: Bool, attempt: UInt64, due: Double)?
    ) -> [CaretBlinkEffect] {
        switch Self.samplePhase(started: started, now: now, timing: timing) {
        case .visible(let due):
            let attempt: UInt64
            if let ex = existing, ex.visible, abs(ex.due - due) <= Self.eps {
                attempt = ex.attempt
            } else {
                attempt = nextAttempt()
            }
            phase = .visible(target: target, started: started, attempt: attempt, due: due)
            return [.wakeAt(due)]
        case .hidden(let due):
            let attempt: UInt64
            if let ex = existing, !ex.visible, abs(ex.due - due) <= Self.eps {
                attempt = ex.attempt
            } else {
                attempt = nextAttempt()
            }
            phase = .hidden(target: target, started: started, attempt: attempt, due: due)
            return [.wakeAt(due)]
        case .resting:
            phase = .resting(target: target)
            return []
        }
    }

    /// Whether the caret should be painted in the current state (`true` when solid, `.visible`,
    /// or `.resting`; `false` only during the `.hidden` blink phase).
    @inline(__always)
    public var alpha: Float {
        if case .pulsing(_, _, _, let amount) = phase { return amount }
        return isVisible ? 1 : 0
    }

    public var isPulsing: Bool {
        if case .pulsing = phase { return true }
        return false
    }

    @inline(__always)
    public var isVisible: Bool {
        if case .hidden = phase { return false }
        return true
    }

    /// Whether `node` is the currently tracked blinking caret target (so cached layers stay live).
    @inline(__always)
    public func isTargetNode(_ node: NodeId) -> Bool {
        switch phase {
        case .visible(let target, _, _, _), .hidden(let target, _, _, _), .pulsing(let target, _, _, _), .resting(let target):
            return target.node == node
        case .inactive:
            return false
        }
    }

    /// Currently armed timer `(attempt, due)`, or `nil` when inactive or resting.
    @inline(__always)
    public func due() -> (attempt: UInt64, due: Double)? {
        switch phase {
        case let .visible(_, _, attempt, due), let .hidden(_, _, attempt, due):
            return (attempt, due)
        case .inactive, .pulsing, .resting:
            return nil
        }
    }

    /// Resets any active or resting blink on user or focus activity.
    @inline(__always)
    public mutating func activity() {
        _ = step(.activity)
    }

    /// Deactivates blinking when no blinking-eligible caret is active.
    @inline(__always)
    public mutating func deactivate() {
        _ = step(.deactivate)
    }

    /// Advances an armed blink timer if `now` has reached its deadline.
    @inline(__always)
    public mutating func tickIfDue(now: Double, timing: CaretBlinkTiming?) {
        if let (attempt, deadline) = due(), let timing, now + Self.eps >= deadline {
            _ = step(.tick(attempt: attempt, now: now, timing: timing))
        }
    }
}

public extension CaretBlink {
    typealias Machine = CaretBlinkMachine
}

// MARK: - Runtime Caret Blink Integration

extension Runtime {
    /// Sets the host caret blink `(on, off)` durations in seconds, or `nil` when the OS disables
    /// caret blinking (steady caret). Non-positive or non-finite values disable blinking
    /// (`Runtime::set_system_caret_blink`).
    public func setSystemCaretBlink(_ period: (Double, Double)?) {
        let timing = period.flatMap { CaretBlinkTiming.fromSeconds(on: $0.0, off: $0.1) }
        setSystemCaretBlinkTiming(timing)
    }

    /// Sets the host caret blink timing directly (`RuntimeCore::set_system_caret_blink`).
    @discardableResult
    public func setSystemCaretBlinkTiming(_ timing: CaretBlinkTiming?) -> Bool {
        guard systemCaretBlinkTiming != timing else { return false }
        systemCaretBlinkTiming = timing
        if timing == nil {
            caretBlinkMachine.deactivate()
        }
        if focusedInputNodeIndex() != nil || caretBrowsingFocusedHostPath() != nil {
            dirtyCommit(at: currentTime, why: CommitWhy.dirty)
        }
        return true
    }

    /// Host caret blink `(on, off)` durations in seconds, or `nil` when OS blinking is disabled
    /// (`Runtime::system_caret_blink`).
    public func systemCaretBlinkPeriod() -> (Double, Double)? {
        systemCaretBlinkTiming?.secondsPair
    }

    /// Refreshes the runtime's caret blink timing from the live OS preference (`systemCaretBlink()`).
    @discardableResult
    public func refreshSystemCaretBlink() -> Bool {
        setSystemCaretBlinkTiming(systemCaretBlink())
    }

    internal func focusedInputNodeIndex() -> Int? {
        guard let fp = focusedPath, let idx = nodeByPath[fp], idx < flatNodes.count,
              flatNodes[idx].el.handlers.editLens != nil else { return nil }
        return idx
    }

    internal func caretBrowsingFocusedHostPath() -> String? {
        guard let fp = focusedPath, let idx = nodeByPath[fp], idx < flatNodes.count,
              flatNodes[idx].el.isCaretBrowsingHost, canFocusIndex(idx), isSelectionEnabledInSubtree(at: idx) else { return nil }
        return fp
    }

    /// Whether this runtime treats the window as active for drawing focused text carets and
    /// active selection styling: a regular or key-taking window unless natively blurred, or a
    /// non-activating (`KeyPolicy::None`) overlay that intentionally never takes OS focus
    /// (`RuntimeCore::caret_window_focused`, bf6616fc3).
    @inline(__always)
    internal var caretWindowFocused: Bool {
        nonactivatingOverlay || windowFocused
    }

    /// Whether this runtime's window and visibility state permit caret blinking: either natively
    /// focused (explicit `dispatchFocus(true)`) or a non-activating (`KeyPolicy::None`) overlay,
    /// while visible (`liveVisible`) with reduced motion off and positive time scale. Headless
    /// runtimes and unfocused regular/key-taking windows stay steady with zero wakes
    /// (`RuntimeCore::caret_blink_eligible`, bf6616fc3).
    internal var caretBlinkEligible: Bool {
        ((explicitWindowFocusForBlink == true && windowFocused) || nonactivatingOverlay)
            && liveVisible
            && !reducedMotion
            && cxSettings.viewTimeScale > 0.0
    }

    /// Steps the caret blink state machine for an on-screen caret and schedules its next wake when
    /// blinking is active. Returns whether the caret should paint this frame
    /// (`RuntimeCore::caret_blink_visible`).
    /// Headless runtimes with no explicit `dispatchFocus(true)` stay solid with zero wakes so
    /// deterministic captures never depend on blink timing.
    internal func caretBlinkVisible(target: CaretFingerprint, allowBlink: Bool) -> Bool {
        caretBlinkAlpha(target: target, allowBlink: allowBlink, pulse: nil) > 0
    }

    internal func caretBlinkAlpha(target: CaretFingerprint, allowBlink: Bool, pulse: Double?) -> Float {
        guard allowBlink, caretBlinkEligible, let timing = systemCaretBlinkTiming else { return 1 }
        caretBlinkSeenThisPaint = true
        let event: CaretBlinkEvent
        if let pulse, pulse > 0 {
            event = .pulse(target: target, period: pulse, now: currentTime)
        } else {
            event = .observe(target: target, timing: timing, now: currentTime)
        }
        let effects = caretBlinkMachine.step(event)
        for effect in effects {
            switch effect {
            case .wakeAt(let due):
                caretBlinkNextWake = caretBlinkNextWake.map { min($0, due) } ?? due
            }
        }
        return caretBlinkMachine.alpha
    }

    /// Next armed blink transition deadline, for wake scheduling.
    internal func caretBlinkWakeDeadline() -> Double? {
        guard caretBlinkEligible, systemCaretBlinkTiming != nil else { return nil }
        return caretBlinkMachine.due()?.due ?? caretBlinkNextWake
    }

    /// Begins a paint pass's caret blink tracking: ticks any due armed blink transition.
    internal func beginCaretBlinkPaintPass() {
        caretBlinkSeenThisPaint = false
        caretBlinkNextWake = nil
        if caretBlinkEligible {
            caretBlinkMachine.tickIfDue(now: currentTime, timing: systemCaretBlinkTiming)
        }
    }

    /// Ends a paint pass's caret blink tracking: deactivates if no blinking-eligible caret painted.
    internal func endCaretBlinkPaintPass() {
        if !caretBlinkSeenThisPaint {
            caretBlinkMachine.deactivate()
            caretBlinkNextWake = nil
        }
    }
}
