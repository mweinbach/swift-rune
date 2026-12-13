// crates/rune/src/clock/mod.rs, runtime/frame/wakes.rs
import Foundation

/// Wall-clock events from the platform. These are independent of animation time.
public enum ClockChangeKind: Equatable, Hashable, Sendable {
    case timeZoneChanged
    case significantTimeChange
    case systemClockAdjusted
}

public typealias ClockChangeHandler<State> = (inout State, ClockChangeKind, inout Tx) -> Void

extension Runtime {
    public func setOnClockChange(_ handler: ClockChangeHandler<State>?) {
        clockChangeHandler = handler
    }

    public func onClockChange(_ handler: @escaping ClockChangeHandler<State>) {
        setOnClockChange(handler)
    }

    public func clockGeneration() -> UInt64 { wallWakes.view.generation }

    /// Rebase pending timers and invalidate views before calling the hook.
    /// The hook can replace a deadline even when the old one has just become due.
    public func notifyClockChange(_ kind: ClockChangeKind) {
        wallWakes.view.generation &+= 1
        markNeedsCommit()
        clearMemo()
        cancelTimerFrame()
        _ = syncOSHourCycle()
        if let hook = clockChangeHandler, !panicRecovery.isPanicked {
            performUpdate(at: nowClock(), phase: .handler) { state, tx in
                hook(&state, kind, &tx)
            }
        }
        schedulePendingWakes()
    }
}
