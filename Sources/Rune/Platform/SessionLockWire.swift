import Foundation

// =============================================================================
// Wayland `ext_session_lock_v1` wire driver decisions
// (`crates/rune/src/platform/session_lock.rs`) and the lock-surface role
// (`platform/layer_shell/role.rs` `LockRole` + `LayerSurface::can_present`), upstream 918f497da.
//
// SessionLockLinux.swift connects this reducer to a private Wayland event queue on the GTK
// display. The transport boundary also permits deterministic request-order tests on other hosts.
// =============================================================================

/// Outcome returned by `SessionLockWireDriver` calls to `SessionLockController`
/// (`platform::session_lock::WireOutcome`).
public enum SessionLockWireOutcome: Sendable, Equatable {
    /// An event for the currently active lock's callback.
    case active(SessionLockEvent)
    /// A duplicate `lockSession` call was rejected; notify only the new caller.
    case duplicate(String)

    var isDuplicate: Bool {
        if case .duplicate = self { return true }
        return false
    }
}

/// Event-loop-thread driver for `ext_session_lock_v1` consumed by `SessionLockController`.
public protocol SessionLockWireDriver: AnyObject {
    /// True while the compositor advertises `ext_session_lock_manager_v1` and the display is alive.
    var isSupported: Bool { get }
    /// True while a lock is `locking`, `locked`, or `unlocking` and the connection is alive.
    var needsWaylandWake: Bool { get }
    /// Syscall-free check for queued lock/sync events or a deferred flush retry.
    var hasPendingEvents: Bool { get }
    /// True while `unlock_and_destroy` has been sent and `wl_display.sync` is still pending.
    var isUnlocking: Bool { get }
    /// Requests a new `ext_session_lock_v1` lock.
    func requestLock() -> [SessionLockWireOutcome]
    /// Requests unlocking the currently held `locked` session.
    func requestUnlock() -> [SessionLockWireOutcome]
    /// Dispatches queued Wayland events without blocking on the socket.
    func dispatch() -> [SessionLockWireOutcome]
    /// Waits for an in-flight `unlock_and_destroy` + `wl_display.sync` roundtrip before exit.
    func waitForUnlockSync(timeout: TimeInterval) -> [SessionLockWireOutcome]
}

/// Compositor events queued on the private session-lock queue (`QueuedWireEvent`).
public enum SessionLockQueuedWireEvent: Sendable, Equatable {
    /// `ext_session_lock_v1.locked` for the tagged lock.
    case locked(lockId: UInt64)
    /// `ext_session_lock_v1.finished` for the tagged lock.
    case finished(lockId: UInt64)
    /// `wl_callback.done` for the `wl_display.sync` sent after `unlock_and_destroy`.
    case unlockSyncDone(lockId: UInt64)
}

/// Result of flushing the Wayland socket.
public enum SessionLockFlushResult: Sendable, Equatable {
    case ok
    /// `WaylandError::Io(WouldBlock)`: retry later.
    case wouldBlock
    /// Any other flush error.
    case failed
}

/// Result of waiting for the display socket during `waitForUnlockSync`.
public enum SessionLockPollResult: Sendable, Equatable {
    /// The socket was readable (or hung up) and has been read into the queue.
    case read
    /// `poll` returned without readable data (e.g. only `POLLOUT`), or `EINTR`/`WouldBlock`.
    case retry
    /// The deadline elapsed.
    case timedOut
    /// `poll` or `read` failed fatally.
    case failed
}

/// Wayland request-order seam standing in for `SharedGlobals`, the private `EventQueue`, and the
/// `ext_session_lock_v1` proxies. A real Wayland host implements these with `wayland-client`;
/// tests implement them with a recording fake.
public protocol SessionLockTransport: AnyObject {
    /// `globals.has_session_lock_manager()`: advertised without binding.
    var hasSessionLockManager: Bool { get }
    /// `globals.session_lock_manager()`: binds `ext_session_lock_manager_v1` once and reports
    /// whether it exists.
    func bindSessionLockManager() -> Bool
    /// `display_is_fatal(None, None)`: the display connection already carries a fatal error.
    var isConnectionFatal: Bool { get }
    /// `globals.output(output_id).is_some()`.
    func hasOutput(_ outputId: UInt32) -> Bool
    /// Syscall-free check for already-buffered events (`prepare_read().is_none()` / drain gen).
    var hasBufferedEvents: Bool { get }

    /// `ext_session_lock_manager_v1.lock` tagged with `lockId`.
    func sendLock(lockId: UInt64)
    /// `ext_session_lock_v1.destroy` (only for locks that never received `locked`).
    func sendDestroy(lockId: UInt64)
    /// `ext_session_lock_v1.unlock_and_destroy` (only for locks that received `locked`).
    func sendUnlockAndDestroy(lockId: UInt64)
    /// `ext_session_lock_v1.get_lock_surface(surface, output)` for the overlay's `wl_surface`.
    func sendGetLockSurface(lockId: UInt64, surfaceId: UInt64, outputId: UInt32)
    /// `wl_display.sync` tagged with `lockId`.
    func sendSync(lockId: UInt64)
    /// `backend.destroy_object` on an unanswered local `wl_callback` (no wire request).
    func destroyLocalCallback(lockId: UInt64)
    /// `queue.flush()`.
    func flush() -> SessionLockFlushResult
    /// `move_inner_queue` + `dispatch_pending`: returns the queued compositor events and whether
    /// dispatch failed.
    func dispatchPending() -> (events: [SessionLockQueuedWireEvent], failed: Bool)
    /// `prepare_read` + `poll(POLLIN | POLLOUT?)` + `guard.read()` for up to `timeout` seconds.
    func pollRead(timeout: TimeInterval, wantWrite: Bool) -> SessionLockPollResult
}

/// Lock-guarded shared boolean (`Arc<AtomicBool>`).
public final class SessionLockFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Bool

    public init(_ value: Bool) {
        self.value = value
    }

    public func load() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    public func store(_ newValue: Bool) {
        lock.lock()
        value = newValue
        lock.unlock()
    }
}

/// Why attaching a lock surface to the shared active lock failed (`AttachError`).
public enum SessionLockAttachError: Error, Sendable, Equatable {
    /// No active `locking` or `locked` session lock exists on this display.
    case noActiveLock
    /// The targeted `wl_output` already has a lock surface on this lock (`duplicate_output`).
    case duplicateOutput
    /// The targeted `wl_output` global is no longer advertised.
    case outputGone
}

/// Per-surface lock binding returned to an overlay created with `WaylandSurface.sessionLock`
/// (`AttachedLockSurface`).
public struct SessionLockAttachedSurface: Sendable {
    public let surfaceId: UInt64
    public let outputId: UInt32
    /// Flips to `false` the instant the owning lock ends (`unlock_and_destroy`, `finished`, or
    /// fatal display error) so the overlay stops presenting immediately.
    public let alive: SessionLockFlag
    /// Flips to `true` when `finished` arrived before `locked` (compositor refused the lock),
    /// telling unconfigured lock surfaces not to send `ext_session_lock_surface_v1.destroy`.
    public let refused: SessionLockFlag
}

/// Per-display shared session-lock state (`SharedSessionLock` on `SharedGlobals`).
///
/// Lock ordering invariant: never call into the transport while holding `lock`.
public final class SharedSessionLock: @unchecked Sendable {
    struct ActiveWireLock {
        let lockId: UInt64
        let alive: SessionLockFlag
        let refused: SessionLockFlag
    }

    private let lock = NSLock()
    private var state: SessionLockMachine.State = .idle
    private var nextLockId: UInt64 = 1
    private var nextSurfaceId: UInt64 = 1
    private var active: ActiveWireLock?

    public init() {}

    /// Snapshot of the machine state (tests / diagnostics).
    public var machineState: SessionLockMachine.State {
        withLock { state }
    }

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    /// Attaches a new `ext_session_lock_surface_v1` on `outputId` to the active lock. Enforces at
    /// most one lock surface per output.
    public func attachSurface(
        transport: any SessionLockTransport,
        outputId: UInt32
    ) -> Result<SessionLockAttachedSurface, SessionLockAttachError> {
        // Resolve `wl_output` BEFORE locking to preserve strict lock ordering.
        guard transport.hasOutput(outputId) else { return .failure(.outputGone) }
        let decision: Result<(UInt64, SessionLockAttachedSurface), SessionLockAttachError> = withLock {
            let surfaceId = nextSurfaceId
            nextSurfaceId = max(nextSurfaceId &+ 1, 1)
            let effects = SessionLockMachine.step(&state, .attachSurface(outputId: outputId, surfaceId: surfaceId))
            for effect in effects {
                switch effect {
                case .createLockSurface(let lockId, _, _):
                    guard let current = active, current.lockId == lockId else {
                        _ = SessionLockMachine.step(&state, .surfaceDropped(surfaceId: surfaceId))
                        return .failure(.noActiveLock)
                    }
                    return .success((lockId, SessionLockAttachedSurface(
                        surfaceId: surfaceId,
                        outputId: outputId,
                        alive: current.alive,
                        refused: current.refused
                    )))
                case .rejectSurface(_, .duplicateOutput):
                    return .failure(.duplicateOutput)
                case .rejectSurface(_, .noActiveLock):
                    return .failure(.noActiveLock)
                default:
                    break
                }
            }
            return .failure(.noActiveLock)
        }
        switch decision {
        case .success(let (lockId, attached)):
            transport.sendGetLockSurface(lockId: lockId, surfaceId: attached.surfaceId, outputId: outputId)
            return .success(attached)
        case .failure(let error):
            return .failure(error)
        }
    }

    /// Records `ext_session_lock_surface_v1.configure(serial, width, height)` in the state
    /// machine and returns `true` when the caller should send `ack_configure(serial)`.
    public func noteConfigured(surfaceId: UInt64, serial: UInt32, width: UInt32, height: UInt32) -> Bool {
        withLock {
            SessionLockMachine.step(
                &state,
                .surfaceConfigured(surfaceId: surfaceId, serial: serial, width: width, height: height)
            ).contains { effect in
                if case .ackConfigure = effect { return true }
                return false
            }
        }
    }

    /// Removes `surfaceId` from the active lock's surface list when a lock overlay drops.
    /// Never unlocks or ends the session lock.
    public func detachSurface(_ surfaceId: UInt64) {
        withLock { _ = SessionLockMachine.step(&state, .surfaceDropped(surfaceId: surfaceId)) }
    }

    /// Removes any surface entry tracking `outputId` when `wl_registry.global_remove` fires.
    public func noteOutputRemoved(_ outputId: UInt32) {
        withLock { _ = SessionLockMachine.step(&state, .outputRemoved(outputId: outputId)) }
    }

    func allocLockId() -> UInt64 {
        withLock {
            let id = nextLockId
            nextLockId = max(nextLockId &+ 1, 1)
            return id
        }
    }

    var isActive: Bool { withLock { state.isActive } }
    var isUnlocking: Bool { withLock { state.isUnlocking } }

    func step(_ event: SessionLockMachine.Event) -> Effects<SessionLockMachine.Effect> {
        withLock { SessionLockMachine.step(&state, event) }
    }

    func setActive(lockId: UInt64) {
        withLock {
            active = ActiveWireLock(lockId: lockId, alive: SessionLockFlag(true), refused: SessionLockFlag(false))
        }
    }

    func activeFlags(lockId: UInt64) -> ActiveWireLock? {
        withLock { active.flatMap { $0.lockId == lockId ? $0 : nil } }
    }

    func takeActive(lockId: UInt64) -> ActiveWireLock? {
        withLock {
            guard let current = active, current.lockId == lockId else { return nil }
            active = nil
            return current
        }
    }

    /// `handle_connection_failed`: stops presenting the active lock and steps `connectionFailed`.
    func connectionFailed() -> Effects<SessionLockMachine.Effect> {
        withLock {
            active?.alive.store(false)
            return SessionLockMachine.step(&state, .connectionFailed)
        }
    }
}

/// Event-loop-thread driver for `ext_session_lock_v1` on the shared `wl_display`
/// (`SessionLockWire`).
///
/// Releasing this object while a lock is held intentionally sends **neither**
/// `unlock_and_destroy` nor `destroy`, preserving the protocol's fail-closed security guarantee.
public final class SessionLockWire: SessionLockWireDriver {
    public let transport: any SessionLockTransport
    public let shared: SharedSessionLock
    private var unlockSync: UInt64?
    private var flushPending = false
    private(set) var dead = false

    /// Connects to the display's shared globals without binding `ext_session_lock_manager_v1`.
    public init(transport: any SessionLockTransport, shared: SharedSessionLock = SharedSessionLock()) {
        self.transport = transport
        self.shared = shared
    }

    /// The display owner has disconnected the borrowed Wayland connection.
    /// Drop local bookkeeping without making any further protocol calls.
    func markDead() {
        dead = true
        flushPending = false
        unlockSync = nil
        _ = shared.connectionFailed()
        (transport as? BorrowedSessionLockTransport)?.forgetClosedDisplay()
    }

    deinit {
        // Fail-closed: NEVER send `unlock_and_destroy` or `destroy` on a held lock. Only destroy
        // any unanswered local `wl_callback` proxy so the queue releases cleanly.
        if !dead, let callback = unlockSync {
            transport.destroyLocalCallback(lockId: callback)
        }
    }

    public var isSupported: Bool {
        !dead && transport.hasSessionLockManager
    }

    public var needsWaylandWake: Bool {
        !dead && shared.isActive
    }

    public var hasPendingEvents: Bool {
        needsWaylandWake && (flushPending || transport.hasBufferedEvents)
    }

    public var isUnlocking: Bool {
        !dead && shared.isUnlocking
    }

    public func requestLock() -> [SessionLockWireOutcome] {
        if dead { return [.active(.connectionLost)] }
        if transport.isConnectionFatal {
            let events = handleConnectionFailed()
            return events.isEmpty ? [.active(.connectionLost)] : events
        }
        let supported = transport.bindSessionLockManager()
        let lockId = shared.allocLockId()
        let effects = shared.step(.requestLock(lockId: lockId, supported: supported))
        var out: [SessionLockWireOutcome] = []
        for effect in effects {
            switch effect {
            case .createLock(let lockId):
                guard supported else {
                    out.append(.active(.unsupported(SessionLockReason.noManager)))
                    continue
                }
                transport.sendLock(lockId: lockId)
                shared.setActive(lockId: lockId)
                if !flushOrDefer() {
                    out.append(contentsOf: handleConnectionFailed())
                }
            case .rejectDuplicate:
                out.append(.duplicate(SessionLockReason.alreadyActive))
            case .emitConnectionLost:
                out.append(.active(.connectionLost))
            case .emitUnsupported:
                out.append(.active(.unsupported(SessionLockReason.noManager)))
            default:
                break
            }
        }
        return out
    }

    public func requestUnlock() -> [SessionLockWireOutcome] {
        if dead { return [] }
        if transport.isConnectionFatal { return handleConnectionFailed() }
        return applyEffects(shared.step(.requestUnlock))
    }

    public func dispatch() -> [SessionLockWireOutcome] {
        if dead { return [] }
        let (events, dispatchFailed) = transport.dispatchPending()
        var out: [SessionLockWireOutcome] = []
        for event in events {
            let machineEvent: SessionLockMachine.Event
            switch event {
            case .locked(let lockId):
                machineEvent = .compositorLocked(lockId: lockId)
            case .finished(let lockId):
                machineEvent = .compositorFinished(lockId: lockId)
            case .unlockSyncDone(let lockId):
                if unlockSync == lockId {
                    unlockSync = nil
                }
                machineEvent = .unlockSyncDone(lockId: lockId)
            }
            out.append(contentsOf: applyEffects(shared.step(machineEvent)))
        }

        var flushFailed = false
        if flushPending || !out.isEmpty {
            switch transport.flush() {
            case .ok: flushPending = false
            case .wouldBlock: flushPending = true
            case .failed:
                flushPending = false
                flushFailed = true
            }
        }

        if dispatchFailed || flushFailed || transport.isConnectionFatal {
            out.append(contentsOf: handleConnectionFailed())
        }
        return out
    }

    public func waitForUnlockSync(timeout: TimeInterval) -> [SessionLockWireOutcome] {
        var out: [SessionLockWireOutcome] = []
        guard isUnlocking else { return out }
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while true {
            out.append(contentsOf: dispatch())
            if !isUnlocking || dead { break }
            let wantWrite: Bool
            switch transport.flush() {
            case .ok:
                flushPending = false
                wantWrite = false
            case .wouldBlock:
                flushPending = true
                wantWrite = true
            case .failed:
                out.append(contentsOf: handleConnectionFailed())
                return out
            }
            if transport.isConnectionFatal {
                out.append(contentsOf: handleConnectionFailed())
                break
            }
            if transport.hasBufferedEvents { continue }
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            if remaining <= 0 { break }
            switch transport.pollRead(timeout: remaining, wantWrite: wantWrite) {
            case .read, .retry:
                continue
            case .timedOut:
                return out
            case .failed:
                out.append(contentsOf: handleConnectionFailed())
                return out
            }
        }
        return out
    }

    private func applyEffects(_ effects: Effects<SessionLockMachine.Effect>) -> [SessionLockWireOutcome] {
        var out: [SessionLockWireOutcome] = []
        var needFlush = false
        for effect in effects {
            switch effect {
            case .stopPresenting(let lockId):
                shared.activeFlags(lockId: lockId)?.alive.store(false)
            case .destroyUnheldLock(let lockId):
                if let current = shared.takeActive(lockId: lockId) {
                    current.alive.store(false)
                    current.refused.store(true)
                    transport.sendDestroy(lockId: lockId)
                    needFlush = true
                }
            case .unlockAndDestroyLock(let lockId):
                if let current = shared.takeActive(lockId: lockId) {
                    current.alive.store(false)
                    transport.sendUnlockAndDestroy(lockId: lockId)
                    needFlush = true
                }
            case .sendUnlockSync(let lockId):
                if let previous = unlockSync {
                    transport.destroyLocalCallback(lockId: previous)
                    unlockSync = nil
                }
                transport.sendSync(lockId: lockId)
                unlockSync = lockId
                needFlush = true
            case .emitLocked:
                out.append(.active(.locked))
            case .emitFinished:
                out.append(.active(.finished))
            case .emitUnlocked:
                out.append(.active(.unlocked))
            case .emitConnectionLost:
                out.append(.active(.connectionLost))
            case .emitUnsupported:
                out.append(.active(.unsupported(SessionLockReason.noManager)))
            case .rejectDuplicate:
                out.append(.duplicate(SessionLockReason.alreadyActive))
            case .createLock, .createLockSurface, .rejectSurface, .ackConfigure, .detachOutputSurface:
                break
            }
        }
        if needFlush && !flushOrDefer() {
            out.append(contentsOf: handleConnectionFailed())
        }
        return out
    }

    private func flushOrDefer() -> Bool {
        switch transport.flush() {
        case .ok:
            flushPending = false
            return true
        case .wouldBlock:
            flushPending = true
            return true
        case .failed:
            flushPending = false
            return false
        }
    }

    private func handleConnectionFailed() -> [SessionLockWireOutcome] {
        dead = true
        flushPending = false
        if let callback = unlockSync {
            transport.destroyLocalCallback(lockId: callback)
            unlockSync = nil
        }
        var out: [SessionLockWireOutcome] = []
        for effect in shared.connectionFailed() where effect == .emitConnectionLost {
            out.append(.active(.connectionLost))
        }
        return out
    }
}

/// How a session-lock surface role tears down (`SurfaceRole::destroy`).
public enum SessionLockSurfaceTeardown: Sendable, Equatable {
    /// Send `ext_session_lock_surface_v1.destroy` on the wire.
    case wireDestroy
    /// The lock was refused before this surface was configured: some compositors (such as
    /// Hyprland) created no server-side object, so drop the client proxy locally only.
    case localOnly
}

/// Role-specific state for an `ext_session_lock_surface_v1` overlay (`role::LockRole` plus the
/// lock-only bits of `LayerSurface`: `lock_configured`, `can_present`, configure dispatch).
public struct SessionLockSurfaceRole: Sendable {
    public let surfaceId: UInt64
    public let outputId: UInt32
    public let alive: SessionLockFlag
    public let refused: SessionLockFlag
    /// Set once at least one buffer has been presented after the first `ack_configure`.
    public private(set) var presented = false
    /// True once `ext_session_lock_surface_v1.configure` was received and acked.
    public private(set) var configured = false
    /// Size from the last acked configure.
    public private(set) var size: SessionLockMachine.Size?

    public init(_ attached: SessionLockAttachedSurface) {
        surfaceId = attached.surfaceId
        outputId = attached.outputId
        alive = attached.alive
        refused = attached.refused
    }

    /// `LayerSurface::new_session_lock` decision: attach to the active lock on `outputId`.
    /// Per ext-session-lock-v1 the caller must NOT commit `wl_surface` before the first ack.
    public static func attach(
        shared: SharedSessionLock,
        transport: any SessionLockTransport,
        outputId: UInt32
    ) -> Result<SessionLockSurfaceRole, SessionLockAttachError> {
        shared.attachSurface(transport: transport, outputId: outputId).map(SessionLockSurfaceRole.init)
    }

    /// True while this surface's lock is still alive.
    public var lockIsAlive: Bool { alive.load() }

    /// True when a bufferless `wl_surface.commit()` is protocol-valid: lock surfaces forbid
    /// committing before the first `ack_configure` (`commit_before_first_ack`) and with a null
    /// buffer (`null_buffer`), so only after the first frame presented and while alive.
    public var canCommitBufferless: Bool {
        configured && presented && alive.load()
    }

    /// `LayerSurface::can_present`: false immediately once the lock ends.
    public func canPresent(closed: Bool = false, closing: Bool = false) -> Bool {
        !closed && !closing && lockIsAlive
    }

    public mutating func notePresented() {
        presented = true
    }

    /// `Dispatch<ExtSessionLockSurfaceV1>::event(Configure)`: returns `true` when the caller
    /// should send `ack_configure(serial)` and step readiness with `(width, height)`.
    public mutating func handleConfigure(
        serial: UInt32,
        width: UInt32,
        height: UInt32,
        shared: SharedSessionLock?,
        closed: Bool = false,
        closing: Bool = false
    ) -> Bool {
        if closed || closing { return false }
        if !alive.load() { return false }
        let ack: Bool
        if let shared {
            ack = shared.noteConfigured(surfaceId: surfaceId, serial: serial, width: width, height: height)
        } else {
            ack = width > 0 && height > 0
        }
        if ack {
            configured = true
            size = SessionLockMachine.Size(width: width, height: height)
        }
        return ack
    }

    /// Destroys the role: detaches the surface registration (never unlocking) and reports
    /// whether to send the wire `destroy` or drop the proxy locally.
    public func destroy(shared: SharedSessionLock) -> SessionLockSurfaceTeardown {
        shared.detachSurface(surfaceId)
        return refused.load() && !configured ? .localOnly : .wireDestroy
    }
}

/// For transports borrowing their display from a window system. Implementations
/// must not dereference a proxy after the owner has closed the connection.
protocol BorrowedSessionLockTransport: SessionLockTransport {
    func forgetClosedDisplay()
}
