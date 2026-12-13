import Foundation

/// The Wayland driver only times stalls when the socket has unread input.
/// If the loop advances, drains the socket, or has secure focus, it keeps
/// the exclusive hold. Hosts without a socket retain the two-stage probe.
public enum LayerShellKeyWatchdog {
    /// Maximum time an overlay's event loop may stop turning while holding `.exclusive` keys
    /// before Rune releases exclusive keyboard interactivity back to the compositor.
    public static let stallTimeout: TimeInterval = 2.0

    public enum State: Sendable, Equatable {
        /// Not monitoring: the surface does not hold exclusive keyboard interactivity.
        case disarmed
        /// Park until unread input, a control wake, or shutdown.
        case monitoring(turn: UInt64)
        /// The socket became readable at this heartbeat.
        case timing(turn: UInt64)
        /// First half-interval elapsed with no progress; the loop was woken to probe liveness.
        case probing(turn: UInt64)
        /// Full stall elapsed: exclusive keys were released, pending focus reconciliation.
        case released
        /// Surface closed or dropping; the watchdog thread must exit.
        case stopped
    }

    public enum Event: Sendable, Equatable {
        /// Exclusive keyboard interactivity is now held at heartbeat `turn`.
        case arm(turn: UInt64)
        /// Exclusive keyboard interactivity was released or replaced by a non-exclusive mode.
        case disarm
        case inputReadable(turn: UInt64)
        case timingElapsed(turn: UInt64, timedOut: Bool, inputReadable: Bool, secureFocus: Bool)

        public static func waitElapsed(
            turn: UInt64, timedOut: Bool, inputReadable: Bool, secureFocus: Bool
        ) -> Self {
            .timingElapsed(turn: turn, timedOut: timedOut, inputReadable: inputReadable, secureFocus: secureFocus)
        }
        /// A half-interval wait ended (or was checked after waking) observing heartbeat `turn`.
        case waitElapsed(turn: UInt64, timedOut: Bool)
        /// The resumed loop checked whether the watchdog had released keys.
        case acknowledgeRelease
        /// The surface closed or is dropping.
        case stop
    }

    public enum Effect: Sendable, Equatable {
        /// Notify the watchdog condition so its thread re-evaluates its wait.
        case notifyWatchdog
        /// Wake the overlay event loop outside the watchdog lock to probe liveness.
        case probeLoop
        /// Release exclusive keyboard interactivity under the watchdog lock, then wake the loop.
        case releaseExclusive
        /// Step keyboard focus to `.released`, stop key repeat, and reset compose on resume.
        case syncFocusReleased
    }

    public static func step(state: inout State, event: Event) -> Effects<Effect> {
        switch (state, event) {
        case (.stopped, _):
            return .none
        case (_, .stop):
            state = .stopped
            return .one(.notifyWatchdog)
        case (_, .arm(let turn)):
            state = .monitoring(turn: turn)
            return .one(.notifyWatchdog)
        case (.disarmed, .disarm):
            return .none
        case (.timing, .disarm), (.monitoring, .disarm), (.probing, .disarm), (.released, .disarm):
            state = .disarmed
            return .one(.notifyWatchdog)
        case (.released, .acknowledgeRelease):
            state = .disarmed
            return .one(.syncFocusReleased)
        case (.timing, .acknowledgeRelease), (.disarmed, .acknowledgeRelease), (.monitoring, .acknowledgeRelease), (.probing, .acknowledgeRelease):
            return .none
        case (.monitoring(let started), .inputReadable(let turn)):
            state = started == turn ? .timing(turn: turn) : .monitoring(turn: turn)
            return .none
        case (.timing(let started), .timingElapsed(let turn, let timedOut, let readable, let secure)):
            if turn != started {
                state = .monitoring(turn: turn)
            } else if timedOut {
                guard readable && !secure else {
                    state = .monitoring(turn: turn)
                    return .none
                }
                state = .released
                return .one(.releaseExclusive)
            }
            return .none
        case (_, .inputReadable), (_, .timingElapsed), (.timing, .waitElapsed):
            return .none
        case (.monitoring(let started), .waitElapsed(let turn, let timedOut)):
            if turn != started {
                state = .monitoring(turn: turn)
                return .none
            } else if timedOut {
                state = .probing(turn: turn)
                return .one(.probeLoop)
            }
            return .none
        case (.probing(let started), .waitElapsed(let turn, let timedOut)):
            if turn != started {
                state = .monitoring(turn: turn)
                return .none
            } else if timedOut {
                state = .released
                return .one(.releaseExclusive)
            }
            return .none
        case (.disarmed, .waitElapsed), (.released, .waitElapsed):
            return .none
        }
    }
}

public enum LayerShellWatchdogPoll: Sendable {
    case readable, woken, closed
}

/// Waits for display input without reading, draining or dispatching any of it.
public protocol LayerShellWatchdogInput: Sendable {
    func clearWake()
    func wake()
    func waitReadable() -> LayerShellWatchdogPoll
    func isReadableNow() -> Bool
}

#if canImport(Dispatch)
import Dispatch

/// Background-thread driver for the exclusive-keyboard stall watchdog
/// (`key_watchdog.rs::KeyWatchdog`, `d4c1ed6d1`).
///
/// `wake` is never called with the watchdog lock held; `release` always runs under it so a stall
/// release is strictly ordered against `armWith` (request keys), `disarmWith` (release keys) and
/// `stop()` / deinit (surface drop).
public final class LayerShellKeyWatchdogDriver: @unchecked Sendable {
    struct ReleaseDiagnostic: Sendable {
        let window: String?
        let message: String
    }

    /// State shared with the background thread (`key_watchdog.rs::Shared`).
    private final class Shared: @unchecked Sendable {
        let condition = NSCondition()
        var state: LayerShellKeyWatchdog.State = .disarmed
        /// Monotonic event-loop turn counter; its own lock so healthy turns never take `condition`.
        let turnLock = NSLock()
        var turns: UInt64 = 0
        var secureFocus = false
        let source: (any LayerShellWatchdogInput)?

        init(source: (any LayerShellWatchdogInput)?, secureFocus: Bool) {
            self.source = source
            self.secureFocus = secureFocus
        }

        func signalLocked() {
            condition.broadcast()
            source?.wake()
        }

        /// Mirror of `state == .released`, always written under `condition`.
        let pendingLock = NSLock()
        var releasedPending = false
        let exited = DispatchSemaphore(value: 0)

        func loadTurns() -> UInt64 {
            turnLock.withLock { turns }
        }

        func applyLocked(_ event: LayerShellKeyWatchdog.Event) -> Effects<LayerShellKeyWatchdog.Effect> {
            let effects = LayerShellKeyWatchdog.step(state: &state, event: event)
            let released = state == .released
            pendingLock.withLock { releasedPending = released }
            return effects
        }

        func run(
            firstHalf: TimeInterval,
            secondHalf: TimeInterval,
            wake: @Sendable () -> Void,
            release: @Sendable () -> ReleaseDiagnostic?
        ) {
            condition.lock()
            defer { condition.unlock() }
            while true {
                while state == .disarmed || state == .released {
                    condition.wait()
                }
                let snapshot = state
                let startedTurn: UInt64
                let waitDur: TimeInterval
                switch snapshot {
                case .stopped:
                    return
                case .monitoring(let turn):
                    if let source {
                        let current = loadTurns()
                        if current != turn {
                            _ = applyLocked(.inputReadable(turn: current))
                            continue
                        }
                        source.clearWake()
                        condition.unlock()
                        let poll = source.waitReadable()
                        condition.lock()
                        guard state == snapshot else { continue }
                        switch poll {
                        case .readable:
                            _ = applyLocked(.inputReadable(turn: loadTurns()))
                        case .woken:
                            break
                        case .closed:
                            _ = applyLocked(.stop)
                            return
                        }
                        continue
                    }
                    startedTurn = turn
                    waitDur = firstHalf
                case .timing(let turn):
                    startedTurn = turn
                    waitDur = firstHalf + secondHalf
                case .probing(let turn):
                    startedTurn = turn
                    waitDur = secondHalf
                case .disarmed, .released:
                    continue
                }

                let current = loadTurns()
                if current != startedTurn {
                    if source != nil {
                        _ = applyLocked(.waitElapsed(turn: current, timedOut: false,
                                                     inputReadable: false, secureFocus: false))
                    } else {
                        _ = applyLocked(.waitElapsed(turn: current, timedOut: false))
                    }
                    continue
                }

                let deadline = Date(timeIntervalSinceNow: waitDur)
                var timedOut = false
                while state == snapshot {
                    if !condition.wait(until: deadline) {
                        timedOut = true
                        break
                    }
                }
                if state != snapshot { continue }

                let observed = loadTurns()
                var wakeLoop = false
                var report: ReleaseDiagnostic?
                let event: LayerShellKeyWatchdog.Event
                if let source {
                    let readable = timedOut && observed == startedTurn && source.isReadableNow()
                    event = .waitElapsed(turn: observed, timedOut: timedOut, inputReadable: readable,
                                         secureFocus: turnLock.withLock { secureFocus })
                } else {
                    event = .waitElapsed(turn: observed, timedOut: timedOut)
                }
                for effect in applyLocked(event) {
                    switch effect {
                    case .probeLoop:
                        wakeLoop = true
                    case .releaseExclusive:
                        // Under the watchdog lock: ordered against request/release keys and stop.
                        report = release()
                        wakeLoop = true
                    case .notifyWatchdog, .syncFocusReleased:
                        break
                    }
                }
                if wakeLoop {
                    // Either callback can synchronously acknowledge the release.
                    condition.unlock()
                    if let report {
                        Diagnostic.emit(.overlay, .error, .overlayKeyboardWatchdogReleased,
                                        window: report.window, message: report.message)
                    }
                    wake()
                    condition.lock()
                }
            }
        }
    }

    private let shared: Shared
    private let joinLock = NSLock()
    private var thread: Thread?

    /// Spawns a watchdog thread that wakes the loop after `stall / 2` without a turn and invokes
    /// `release` under the watchdog lock after `stall` without a turn, then disarms.
    public convenience init(
        stall: TimeInterval = LayerShellKeyWatchdog.stallTimeout,
        source: (any LayerShellWatchdogInput)? = nil,
        secureFocus: Bool = false,
        wake: @escaping @Sendable () -> Void,
        release: @escaping @Sendable () -> Void
    ) {
        self.init(stall: stall, source: source, secureFocus: secureFocus, wake: wake, releaseDiagnostic: {
            release()
            return nil
        })
    }

    init(
        stall: TimeInterval = LayerShellKeyWatchdog.stallTimeout,
        source: (any LayerShellWatchdogInput)? = nil,
        secureFocus: Bool = false,
        wake: @escaping @Sendable () -> Void,
        releaseDiagnostic: @escaping @Sendable () -> ReleaseDiagnostic?
    ) {
        self.shared = Shared(source: source, secureFocus: secureFocus)
        let firstHalf = stall / 2
        let secondHalf = max(stall - firstHalf, 0)
        let shared = self.shared
        let t = Thread {
            shared.run(firstHalf: firstHalf, secondHalf: secondHalf, wake: wake, release: releaseDiagnostic)
            shared.exited.signal()
        }
        t.name = "rune-layer-key-watchdog"
        thread = t
        t.start()
    }

    deinit {
        stop()
    }

    /// Counts a heartbeat turn, then runs `send` and arms the watchdog under its lock so an
    /// in-progress stall release always completes before a fresh exclusive-key request is queued.
    public func armWith(_ send: () -> Void) {
        let turn: UInt64 = shared.turnLock.withLock {
            shared.turns &+= 1
            return shared.turns
        }
        shared.condition.lock()
        send()
        if shared.applyLocked(.arm(turn: turn)).contains(.notifyWatchdog) {
            shared.signalLocked()
        }
        shared.condition.unlock()
    }

    /// Runs `send` and disarms under the lock so explicit key release or a switch away from
    /// exclusive interactivity never races an in-progress stall release.
    public func disarmWith(_ send: () -> Void) {
        shared.condition.lock()
        send()
        if shared.applyLocked(.disarm).contains(.notifyWatchdog) {
            shared.signalLocked()
        }
        shared.condition.unlock()
    }

    /// Records one event-loop turn without taking the watchdog lock.
    public func setSecureFocus(_ active: Bool) {
        shared.turnLock.withLock { shared.secureFocus = active }
    }

    public func recordTurn() {
        shared.turnLock.withLock { shared.turns &+= 1 }
    }

    /// Non-destructive check whether a stall release is pending acknowledgement.
    public var isReleasedPending: Bool {
        shared.pendingLock.withLock { shared.releasedPending }
    }

    /// Returns `true` once after the watchdog released exclusive keys during a stall, so the
    /// resuming event loop can step keyboard focus even when the compositor sent no `leave`.
    public func takeReleased() -> Bool {
        guard isReleasedPending else { return false }
        shared.condition.lock()
        defer { shared.condition.unlock() }
        return shared.applyLocked(.acknowledgeRelease).contains(.syncFocusReleased)
    }

    /// Waits for any release in progress, signals the thread to stop, and joins it before any
    /// Wayland proxies on the owning surface are destroyed (`impl Drop for KeyWatchdog`).
    public func stop() {
        shared.condition.lock()
        _ = shared.applyLocked(.stop)
        shared.signalLocked()
        shared.condition.unlock()
        let t: Thread? = joinLock.withLock {
            let t = thread
            thread = nil
            return t
        }
        if let t, t != Thread.current {
            shared.exited.wait()
        }
    }
}
#endif
