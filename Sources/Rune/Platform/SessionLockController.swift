import Foundation

// =============================================================================
// Session-lock event-loop controller (`crates/rune/src/window/session_lock.rs`),
// upstream 918f497da.
// =============================================================================

/// Event-loop controller driving `SessionLockHub` requests through `SessionLockMachine` and (on
/// Wayland) a `SessionLockWireDriver`.
///
/// Owned by the event loop and touched only from the UI thread (upstream `SessionLockController`
/// owned by `Windows`). swift-rune's Linux host is SDL2 + C and attaches no wire driver yet, so
/// every lock request takes the non-Wayland path and reports `.unsupported`, exactly like
/// upstream on Windows, macOS, X11 and dead Wayland displays.
public final class SessionLockController {
    /// Maximum time an orderly exit waits for an in-flight `unlock_and_destroy` +
    /// `wl_display.sync` roundtrip before giving up on a frozen compositor
    /// (`UNLOCK_SYNC_EXIT_TIMEOUT`).
    public static let unlockSyncExitTimeout: TimeInterval = 5

    let hub: SessionLockHub
    /// Callback and handle for the currently active lock cycle.
    private(set) var active: (onEvent: OnSessionLockEvent, handle: SessionLockHandleState)?
    /// Cross-platform fallback state machine used when no Wayland wire driver is attached.
    private(set) var fallbackState: SessionLockMachine.State = .idle
    /// Wayland `ext_session_lock_v1` driver, when the display is Wayland.
    private(set) var wire: (any SessionLockWireDriver)?

    /// Controller on the process-wide hub used by `AppHandle.lockSession(_:)`.
    public convenience init() {
        self.init(hub: .shared)
    }

    init(hub: SessionLockHub) {
        self.hub = hub
    }

    /// Connects the session-lock hub to this event loop, attaches the Wayland wire driver (if
    /// any), publishes `sessionLockSupported()`, and drains lock requests queued before run.
    public func resumed(wake: @escaping @Sendable () -> Void, wire: (any SessionLockWireDriver)? = nil) {
        hub.connect(wake)
        self.wire = wire
        hub.setSupported(wire?.isSupported ?? false)
        poll()
    }

    /// Drains pending `lockSession` / `unlockSession` commands and dispatches Wayland events.
    public func poll() {
        if let wire {
            deliverWireOutcomes(wire.dispatch(), extra: nil)
        }
        drainCommands()
    }

    func drainCommands() {
        for command in hub.drain() {
            handleCommand(command)
        }
    }

    func handleCommand(_ command: SessionLockHubCommand) {
        switch command {
        case .lock(let onEvent, let handle):
            if let wire {
                let hadActive = active != nil
                let outcomes = wire.requestLock()
                if outcomes.contains(where: \.isDuplicate) {
                    for case .duplicate(let reason) in outcomes {
                        onEvent(.unsupported(reason))
                    }
                    return
                }
                if !hadActive {
                    active = (onEvent, handle)
                    deliverWireOutcomes(outcomes, extra: nil)
                } else {
                    deliverWireOutcomes(outcomes, extra: onEvent)
                }
                return
            }
            // Non-Wayland (Windows, macOS, X11, Android) or dead Wayland display.
            handleUnsupportedLock(onEvent, handle)

        case .unlock(let target):
            if let want = target, !(active.map { $0.handle === want } ?? false) {
                // Stale `SessionLockHandle` from a previous lock cycle: ignore.
                return
            }
            if let wire {
                deliverWireOutcomes(wire.requestUnlock(), extra: nil)
                return
            }
            _ = SessionLockMachine.step(&fallbackState, .requestUnlock)
        }
    }

    private func handleUnsupportedLock(_ onEvent: OnSessionLockEvent, _ handle: SessionLockHandleState) {
        _ = handle
        let effects = SessionLockMachine.step(&fallbackState, .requestLock(lockId: 1, supported: false))
        for effect in effects where effect == .emitUnsupported {
            onEvent(.unsupported(SessionLockReason.requiresWayland))
        }
    }

    private func deliverWireOutcomes(_ outcomes: [SessionLockWireOutcome], extra: OnSessionLockEvent?) {
        for outcome in outcomes {
            switch outcome {
            case .duplicate(let reason):
                extra?(.unsupported(reason))
            case .active(let event):
                let ended: Bool
                switch event {
                case .locked: ended = false
                case .unlocked, .finished, .unsupported: ended = true
                }
                if let (callback, handle) = active {
                    handle.setLocked(!ended)
                    callback(event)
                }
                if ended {
                    active = nil
                }
            }
        }
    }

    /// Whether the event loop should wake on Wayland display reads for this session lock.
    public var needsWaylandWake: Bool {
        wire?.needsWaylandWake ?? false
    }

    /// Syscall-free check for already-buffered Wayland events on the session-lock queue.
    public var hasPendingWaylandEvents: Bool {
        wire?.hasPendingEvents ?? false
    }

    /// Called on event-loop exit: waits for any in-flight `unlock_and_destroy` +
    /// `wl_display.sync` roundtrip so the compositor definitely unlocks before exit, while
    /// leaving any still-locked session untouched on the wire (fail-closed).
    public func exiting(timeout: TimeInterval = SessionLockController.unlockSyncExitTimeout) {
        // Drain any last-turn `unlockSession()` queued right before `quit()`.
        for command in hub.drain() where command.isUnlock {
            handleCommand(command)
        }
        if let wire, wire.isUnlocking {
            deliverWireOutcomes(wire.waitForUnlockSync(timeout: timeout), extra: nil)
        }
        hub.disconnect()
    }
}
