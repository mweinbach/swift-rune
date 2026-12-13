// =============================================================================
// Wayland `ext_session_lock_v1` state machine
// (`crates/rune/src/platform/session_lock_machine.rs`, upstream 918f497da).
// =============================================================================

/// Explicit cross-platform state machine for Wayland `ext_session_lock_v1` session locks.
///
/// Models the protocol lifecycle (`idle` -> `locking` -> `locked` -> `unlocking` / `finished`),
/// per-output lock surface registration (at most one lock surface per `wl_output`, preventing the
/// fatal `duplicate_output` error), `configure(serial, width, height)` acks, output hotplug and
/// removal while locked, and the protocol's fail-closed security rules:
///
/// - `ext_session_lock_v1.unlock_and_destroy` is emitted only once `locked` has been received
///   (never while `locking`, which would raise `invalid_unlock`).
/// - `ext_session_lock_v1.destroy` is emitted only when `finished` arrives before `locked`
///   (never after `locked`, which would raise `invalid_destroy`).
/// - Dropping or closing a lock surface never unlocks or ends the session lock.
/// - `unlocked` is emitted only after the post-`unlock_and_destroy` `wl_display.sync` completes.
public enum SessionLockMachine {
    /// Why attaching a lock surface to a `wl_output` was refused.
    public enum SurfaceReject: Sendable, Equatable, Hashable {
        /// No active `locking` or `locked` session lock exists.
        case noActiveLock
        /// This `wl_output` already has a lock surface on the active lock (`duplicate_output`).
        case duplicateOutput
    }

    /// Configured lock surface size in surface-local pixels.
    public struct Size: Sendable, Equatable, Hashable {
        public var width: UInt32
        public var height: UInt32

        public init(width: UInt32, height: UInt32) {
            self.width = width
            self.height = height
        }
    }

    /// One output's `ext_session_lock_surface_v1` tracked under an active lock.
    public struct SurfaceEntry: Sendable, Equatable, Hashable {
        public var outputId: UInt32
        public var surfaceId: UInt64
        public var configured: Bool
        public var lastSerial: UInt32?
        public var size: Size?

        public init(
            outputId: UInt32,
            surfaceId: UInt64,
            configured: Bool = false,
            lastSerial: UInt32? = nil,
            size: Size? = nil
        ) {
            self.outputId = outputId
            self.surfaceId = surfaceId
            self.configured = configured
            self.lastSerial = lastSerial
            self.size = size
        }
    }

    /// Explicit phase of a Wayland `ext_session_lock_v1` session lock.
    public enum State: Sendable, Equatable {
        /// No lock is held or pending.
        case idle
        /// `ext_session_lock_manager_v1.lock` was sent; waiting for `locked` or `finished`.
        /// Lock surfaces attach in this phase so their first frame lands before `locked`.
        case locking(lockId: UInt64, surfaces: [SurfaceEntry])
        /// The compositor confirmed `ext_session_lock_v1.locked`. Only an explicit
        /// `requestUnlock` (or compositor `finished` / display failure) leaves this state.
        case locked(lockId: UInt64, surfaces: [SurfaceEntry])
        /// `ext_session_lock_v1.unlock_and_destroy` was sent; waiting for the follow-up
        /// `wl_display.sync` (`wl_callback.done`) before reporting `unlocked`.
        case unlocking(lockId: UInt64)
        /// The compositor rejected or ended the lock. A fresh cycle may start.
        /// `refused` is true when
        /// `finished` arrived before `locked` (compositor refused the lock).
        case finished(lockId: UInt64, refused: Bool)
        /// The display is permanently lost. Ownership of any held lock is unknown.
        case connectionLost

        /// `State::default()`.
        public static var `default`: State { .idle }

        /// True while a lock is `locking`, `locked`, or `unlocking`.
        public var isActive: Bool {
            switch self {
            case .locking, .locked, .unlocking: return true
            case .idle, .finished, .connectionLost: return false
            }
        }

        /// True once the compositor has sent `locked` and before unlock or `finished`.
        public var isLocked: Bool {
            if case .locked = self { return true }
            return false
        }

        /// True while `unlock_and_destroy` has been sent and `wl_display.sync` is still pending.
        public var isUnlocking: Bool {
            if case .unlocking = self { return true }
            return false
        }

        /// Active lock identifier, if any.
        public var lockId: UInt64? {
            switch self {
            case .locking(let id, _), .locked(let id, _), .unlocking(let id), .finished(let id, _):
                return id
            case .idle, .connectionLost:
                return nil
            }
        }

        /// Surfaces currently attached to the active `locking` or `locked` session lock.
        public var surfaces: [SurfaceEntry] {
            switch self {
            case .locking(_, let surfaces), .locked(_, let surfaces): return surfaces
            case .idle, .unlocking, .finished, .connectionLost: return []
            }
        }

        /// True when `outputId` already has an attached lock surface on the active lock.
        public func hasOutput(_ outputId: UInt32) -> Bool {
            surfaces.contains { $0.outputId == outputId }
        }

        /// Finds the tracked lock surface for `outputId`, if any.
        public func surfaceForOutput(_ outputId: UInt32) -> SurfaceEntry? {
            surfaces.first { $0.outputId == outputId }
        }
    }

    /// Inputs to `step`.
    public enum Event: Sendable, Equatable {
        /// The application requested a new session lock with `lockId`.
        case requestLock(lockId: UInt64, supported: Bool)
        /// The compositor sent `ext_session_lock_v1.locked`.
        case compositorLocked(lockId: UInt64)
        /// The compositor sent `ext_session_lock_v1.finished`.
        case compositorFinished(lockId: UInt64)
        /// The application explicitly called `unlockSession` or `SessionLockHandle.unlock`.
        case requestUnlock
        /// The `wl_display.sync` callback sent after `unlock_and_destroy` answered `done`.
        case unlockSyncDone(lockId: UInt64)
        /// The Wayland display connection failed fatally.
        case connectionFailed
        /// A lock overlay requested an `ext_session_lock_surface_v1` for `outputId`.
        case attachSurface(outputId: UInt32, surfaceId: UInt64)
        /// The compositor sent `ext_session_lock_surface_v1.configure(serial, width, height)`.
        case surfaceConfigured(surfaceId: UInt64, serial: UInt32, width: UInt32, height: UInt32)
        /// A new `wl_output` global appeared while locking or locked.
        case outputAdded(outputId: UInt32)
        /// `wl_registry.global_remove` removed `outputId`.
        case outputRemoved(outputId: UInt32)
        /// A lock overlay hid, closed, or dropped its own surface without unlocking the session.
        case surfaceDropped(surfaceId: UInt64)
    }

    /// Wire and notification effects returned by `step`.
    public enum Effect: Sendable, Equatable {
        /// Send `ext_session_lock_manager_v1.lock` for `lockId`.
        case createLock(lockId: UInt64)
        /// Reject a duplicate `requestLock` while another lock is active.
        case rejectDuplicate
        /// Reject `requestLock` because session locking is unsupported here.
        case emitUnsupported
        /// Deliver `SessionLockEvent.locked`.
        case emitLocked
        /// Deliver `SessionLockEvent.finished`.
        case emitFinished
        case emitConnectionLost
        /// Deliver `SessionLockEvent.unlocked`.
        case emitUnlocked
        /// Stop presenting to all lock surfaces of `lockId` immediately.
        case stopPresenting(lockId: UInt64)
        /// Send `ext_session_lock_v1.destroy()` for a lock that never received `locked`.
        case destroyUnheldLock(lockId: UInt64)
        /// Send `ext_session_lock_v1.unlock_and_destroy()` for a lock that received `locked`.
        case unlockAndDestroyLock(lockId: UInt64)
        /// Send `wl_display.sync` after `unlock_and_destroy` so `unlocked` waits for compositor ack.
        case sendUnlockSync(lockId: UInt64)
        /// Call `ext_session_lock_v1.get_lock_surface` for `(lockId, outputId, surfaceId)`.
        case createLockSurface(lockId: UInt64, outputId: UInt32, surfaceId: UInt64)
        /// Refuse attaching a lock surface (no active lock or duplicate output).
        case rejectSurface(surfaceId: UInt64, reason: SurfaceReject)
        /// Send `ext_session_lock_surface_v1.ack_configure(serial)` and record `(width, height)`.
        case ackConfigure(surfaceId: UInt64, serial: UInt32, width: UInt32, height: UInt32)
        /// Detach the lock surface on removed `outputId` without failing the session lock.
        case detachOutputSurface(surfaceId: UInt64, outputId: UInt32)
    }

    /// Advances the `ext_session_lock_v1` state machine by one event and returns its effects.
    public static func step(_ state: inout State, _ event: Event) -> Effects<Effect> {
        switch (state, event) {
        case (.idle, .requestLock(let lockId, let supported)),
             (.finished, .requestLock(let lockId, let supported)):
            if !supported {
                state = .idle
                return .one(.emitUnsupported)
            }
            state = .locking(lockId: lockId, surfaces: [])
            return .one(.createLock(lockId: lockId))

        case (.connectionLost, .requestLock):
            return .one(.emitConnectionLost)

        case (.locking, .requestLock), (.locked, .requestLock), (.unlocking, .requestLock):
            return .one(.rejectDuplicate)

        case (.locking(let lockId, let surfaces), .compositorLocked(let evId)) where lockId == evId:
            state = .locked(lockId: lockId, surfaces: surfaces)
            return .one(.emitLocked)

        case (.locking(let lockId, _), .compositorFinished(let evId)) where lockId == evId:
            state = .finished(lockId: lockId, refused: true)
            var effects = Effects<Effect>.two(.stopPresenting(lockId: lockId), .destroyUnheldLock(lockId: lockId))
            effects.push(.emitFinished)
            return effects

        case (.locked(let lockId, _), .compositorFinished(let evId)) where lockId == evId:
            // Per ext-session-lock-v1: once `locked` has been received, `destroy` is a protocol
            // error (`invalid_destroy`); the client must destroy via `unlock_and_destroy`.
            state = .finished(lockId: lockId, refused: false)
            var effects = Effects<Effect>.two(.stopPresenting(lockId: lockId), .unlockAndDestroyLock(lockId: lockId))
            effects.push(.emitFinished)
            return effects

        case (.locked(let lockId, _), .requestUnlock):
            state = .unlocking(lockId: lockId)
            var effects = Effects<Effect>.two(.stopPresenting(lockId: lockId), .unlockAndDestroyLock(lockId: lockId))
            effects.push(.sendUnlockSync(lockId: lockId))
            return effects

        case (.unlocking(let lockId), .unlockSyncDone(let evId)) where lockId == evId:
            state = .idle
            return .one(.emitUnlocked)

        case (.locking(let lockId, _), .connectionFailed),
             (.locked(let lockId, _), .connectionFailed),
             (.unlocking(let lockId), .connectionFailed):
            state = .connectionLost
            return .two(.stopPresenting(lockId: lockId), .emitConnectionLost)

        case (.idle, .connectionFailed), (.finished, .connectionFailed), (.connectionLost, .connectionFailed):
            state = .connectionLost
            return .none

        case (.locking(let lockId, var surfaces), .attachSurface(let outputId, let surfaceId)):
            let effect = attachEntry(&surfaces, lockId: lockId, outputId: outputId, surfaceId: surfaceId)
            state = .locking(lockId: lockId, surfaces: surfaces)
            return .one(effect)

        case (.locked(let lockId, var surfaces), .attachSurface(let outputId, let surfaceId)):
            let effect = attachEntry(&surfaces, lockId: lockId, outputId: outputId, surfaceId: surfaceId)
            state = .locked(lockId: lockId, surfaces: surfaces)
            return .one(effect)

        case (.idle, .attachSurface(_, let surfaceId)),
             (.unlocking, .attachSurface(_, let surfaceId)),
             (.finished, .attachSurface(_, let surfaceId)),
             (.connectionLost, .attachSurface(_, let surfaceId)):
            return .one(.rejectSurface(surfaceId: surfaceId, reason: .noActiveLock))

        case (.locking(let lockId, var surfaces), .surfaceConfigured(let surfaceId, let serial, let width, let height)):
            let effects = configureEntry(&surfaces, surfaceId: surfaceId, serial: serial, width: width, height: height)
            state = .locking(lockId: lockId, surfaces: surfaces)
            return effects

        case (.locked(let lockId, var surfaces), .surfaceConfigured(let surfaceId, let serial, let width, let height)):
            let effects = configureEntry(&surfaces, surfaceId: surfaceId, serial: serial, width: width, height: height)
            state = .locked(lockId: lockId, surfaces: surfaces)
            return effects

        case (.locking(let lockId, var surfaces), .outputRemoved(let outputId)):
            let effects = removeOutputEntry(&surfaces, outputId: outputId)
            state = .locking(lockId: lockId, surfaces: surfaces)
            return effects

        case (.locked(let lockId, var surfaces), .outputRemoved(let outputId)):
            let effects = removeOutputEntry(&surfaces, outputId: outputId)
            state = .locked(lockId: lockId, surfaces: surfaces)
            return effects

        case (.locking(let lockId, var surfaces), .surfaceDropped(let surfaceId)):
            surfaces.removeAll { $0.surfaceId == surfaceId }
            state = .locking(lockId: lockId, surfaces: surfaces)
            return .none

        case (.locked(let lockId, var surfaces), .surfaceDropped(let surfaceId)):
            // Dropping a lock surface never unlocks or terminates a held session lock.
            surfaces.removeAll { $0.surfaceId == surfaceId }
            state = .locked(lockId: lockId, surfaces: surfaces)
            return .none

        case (_, .outputAdded):
            return .none

        default:
            return .none
        }
    }

    private static func attachEntry(
        _ surfaces: inout [SurfaceEntry],
        lockId: UInt64,
        outputId: UInt32,
        surfaceId: UInt64
    ) -> Effect {
        if surfaces.contains(where: { $0.outputId == outputId }) {
            return .rejectSurface(surfaceId: surfaceId, reason: .duplicateOutput)
        }
        surfaces.append(SurfaceEntry(outputId: outputId, surfaceId: surfaceId))
        return .createLockSurface(lockId: lockId, outputId: outputId, surfaceId: surfaceId)
    }

    private static func configureEntry(
        _ surfaces: inout [SurfaceEntry],
        surfaceId: UInt64,
        serial: UInt32,
        width: UInt32,
        height: UInt32
    ) -> Effects<Effect> {
        if width == 0 || height == 0 {
            return .none
        }
        guard let index = surfaces.firstIndex(where: { $0.surfaceId == surfaceId }) else {
            return .none
        }
        if surfaces[index].lastSerial == serial {
            return .none
        }
        surfaces[index].configured = true
        surfaces[index].lastSerial = serial
        surfaces[index].size = Size(width: width, height: height)
        return .one(.ackConfigure(surfaceId: surfaceId, serial: serial, width: width, height: height))
    }

    private static func removeOutputEntry(_ surfaces: inout [SurfaceEntry], outputId: UInt32) -> Effects<Effect> {
        guard let index = surfaces.firstIndex(where: { $0.outputId == outputId }) else {
            return .none
        }
        let removed = surfaces.remove(at: index)
        return .one(.detachOutputSurface(surfaceId: removed.surfaceId, outputId: outputId))
    }
}
