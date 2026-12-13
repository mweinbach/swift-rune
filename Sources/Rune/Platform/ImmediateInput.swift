// SPDX-License-Identifier: MIT
// Immediate off-draw input dispatch and short presentation holds.
import Foundation

extension KeyboardDispatch {
    public static let environmentVariable = "RUNE_KEYBOARD_DISPATCH"

    public func resolve(_ override: String?) -> Self {
        override.flatMap(Self.parseEnv) ?? self
    }
}

extension PointerDispatch {
    public static let environmentVariable = "RUNE_POINTER_DISPATCH"

    public func resolve(_ override: String?) -> Self {
        override.flatMap(Self.parseEnv) ?? self
    }
}

extension AppWindowSpec {
    public func keyboardDispatch(_ mode: KeyboardDispatch) -> Self {
        var copy = self
        copy.keyboardDispatch = mode
        return copy
    }

    public func pointerDispatch(_ mode: PointerDispatch) -> Self {
        var copy = self
        copy.pointerDispatch = mode
        return copy
    }
}

extension OverlaySpec {
    public func keyboardDispatch(_ mode: KeyboardDispatch) -> ConfiguredOverlay<State> {
        ConfiguredOverlay(spec: self).keyboardDispatch(mode)
    }

    public func pointerDispatch(_ mode: PointerDispatch) -> ConfiguredOverlay<State> {
        ConfiguredOverlay(spec: self).pointerDispatch(mode)
    }
}

/// Motion, wheel, preedit and hover samples stay paced. Only a button,
/// touch edge, key or IME commit can trigger a separate dispatch.
internal enum NativeInputEdge: Equatable {
    case keyboard
    case pointer
    case injectedPointer
}

internal struct NativeInputDispatch {
    var keyboard: KeyboardDispatch = .default
    var pointer: PointerDispatch = .default
    var stepping = false
    private(set) var hold = FrameHoldState.idle

    mutating func configure(
        keyboard: KeyboardDispatch, pointer: PointerDispatch,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) {
        self.keyboard = keyboard.resolve(environment[KeyboardDispatch.environmentVariable])
        self.pointer = pointer.resolve(environment[PointerDispatch.environmentVariable])
    }

    func permits(_ edge: NativeInputEdge) -> Bool {
        switch edge {
        case .keyboard: keyboard == .immediate
        case .pointer, .injectedPointer: pointer == .immediate
        }
    }

    @discardableResult
    mutating func arm(_ duration: Double?, canHold: Bool, at wall: Double) -> Bool {
        stepFrameHold(state: &hold, event: .arm(asked: duration, canHold: canHold, now: wall))
        return hold.isHolding
    }

    @discardableResult
    mutating func release() -> Bool {
        !stepFrameHold(state: &hold, event: .release).isEmpty
    }

    /// A hold is on the host's monotonic clock, independent of animation
    /// time scaling. The host still services work while a frame is held.
    mutating func remaining(at wall: Double) -> Double? {
        stepFrameHold(state: &hold, event: .tick(now: wall))
        return hold.deadline.map { max(0, $0 - wall) }
    }
}

internal protocol ImmediateInputRuntime: AnyObject {
    func beginNativeInput()
    func takeUrgentFrame() -> Bool
    @discardableResult func releaseInputHold() -> Bool
    func inputHoldRemaining(at wall: Double) -> Double?
    @discardableResult func dispatchImmediate(
        _ edge: NativeInputEdge, at now: Double, compositing: Bool, canHold: Bool
    ) -> Bool
}

extension Runtime: ImmediateInputRuntime {
    internal func setInputDispatch(keyboard: KeyboardDispatch, pointer: PointerDispatch) {
        sync2921.inputDispatch.configure(keyboard: keyboard, pointer: pointer)
    }

    /// Drop a stale hold from a batched draw before Swift's synchronous
    /// handlers run. A new event must explicitly ask for another hold.
    internal func beginNativeInput() {
        releaseInputHold()
        if !sync2921.inputDispatch.stepping { _ = takeHoldFrame() }
    }

    @discardableResult
    internal func releaseInputHold() -> Bool {
        sync2921.inputDispatch.release()
    }

    internal func inputHoldRemaining(at wall: Double) -> Double? {
        sync2921.inputDispatch.remaining(at: wall)
    }

    /// Commits handler changes and bounded follow-ups without acquiring a
    /// drawable or advancing motion. Swift's synchronous callbacks leave
    /// a stamped arrival or an input-caused commit instead of a queued action.
    @discardableResult
    internal func stepImmediateInput(
        _ edge: NativeInputEdge, at now: Double, compositing: Bool = false, clock: FrameClock? = nil
    ) -> Bool {
        guard sync2921.inputDispatch.permits(edge),
              !sync2921.inputDispatch.stepping, !insideFramePollOrInput, inputDispatchDepth == 0,
              hasPendingDispatch || queuedInputWaiting || frameInputCauseSinceLastFrame
        else { return false }
        sync2921.inputDispatch.stepping = true
        defer { sync2921.inputDispatch.stepping = false }
        enterWindowTurn()
        defer { leaveWindowTurn() }
        let wasAnimating = isAnimating || compositing
        let priorTarget = cxSettings.scaledTime(at: now)
        hiddenTimerFrame(at: now)
        drainHiddenInput(at: timerWake.takenPolledAt ?? currentTime)
        if !wasAnimating && isAnimating {
            // A spring just started. Its first sample must not pay for a
            // possibly long stretch in which the window was idle.
            clock?.hold(at: now)
        } else if wasAnimating && priorTarget > lastScaledAnimNow {
            // A split-zero frame rebases Swift's implicit clock. Restore
            // the elapsed time for tracks already in flight, for next draw.
            cxSettings.setSplitAnchor(hostTime: now, animTime: priorTarget)
        }
        return true
    }

    @discardableResult
    internal func dispatchImmediate(
        _ edge: NativeInputEdge, at now: Double, compositing: Bool, canHold: Bool
    ) -> Bool {
        let running = isAnimating || compositing
        guard stepImmediateInput(edge, at: now, compositing: compositing) else { return false }
        armInputHold(canHold: canHold && !running)
        return true
    }

    @discardableResult
    internal func armInputHold(canHold: Bool, at wall: Double = RuneExecutionContext.hostUptime) -> Bool {
        let asked = takeHoldFrame()
        return sync2921.inputDispatch.arm(
            asked, canHold: canHold && !isAnimating && !windowEffects.hasWork, at: wall
        )
    }
}

#if os(macOS)
import AppKit

extension NativeInputEdge {
    @MainActor
    init?(_ kind: HostInputKind, event: NSEvent?) {
        switch kind {
        case .keyPress, .keyRelease: self = .keyboard
        case .pointer:
            switch event?.type {
            case .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp,
                 .otherMouseDown, .otherMouseUp: self = .pointer
            default: return nil
            }
        default: return nil
        }
    }
}

extension ImeEvent {
    var dispatchesImmediately: Bool {
        if case .commit = self { return true }
        return false
    }
}
#endif
