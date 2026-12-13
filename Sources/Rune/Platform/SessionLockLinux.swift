#if os(Linux)
import CRuneLinux
import Foundation

/// Private protocol queue sharing the GTK display that owns the overlay surfaces.
/// All calls originate in the desktop UI loop. GTK continues to own normal reads.
private final class LinuxSessionLockTransport: BorrowedSessionLockTransport {
    private var displayClosed = false
    func forgetClosedDisplay() { displayClosed = true }
    let connection: OpaquePointer
    private let display: UnsafeMutableRawPointer
    private var attaching: OpaquePointer?
    private var attached: OpaquePointer?

    init?() {
        guard let display = rune_overlay_lock_display(),
              let connection = rune_session_lock_open(display) else { return nil }
        self.display = display
        self.connection = connection
    }
    deinit {
        if displayClosed { rune_session_lock_forget(connection) }
        else { rune_session_lock_close(connection) }
    }

    var hasSessionLockManager: Bool { rune_session_lock_supported(connection) != 0 }
    var isConnectionFatal: Bool { rune_session_lock_failed(connection) != 0 }
    var hasBufferedEvents: Bool { rune_session_lock_pending(connection) != 0 }
    func bindSessionLockManager() -> Bool { hasSessionLockManager }
    func hasOutput(_ outputId: UInt32) -> Bool {
        guard let attaching, rune_overlay_wayland_display(attaching) == display else { return false }
        return outputId != 0 && rune_session_output_id(rune_overlay_lock_output(attaching)) == outputId
    }

    func sendLock(lockId: UInt64) {
        rune_session_lock_request(connection, lockId)
    }
    func sendDestroy(lockId: UInt64) {
        rune_session_lock_destroy(connection, lockId, 0)
    }
    func sendUnlockAndDestroy(lockId: UInt64) {
        rune_session_lock_destroy(connection, lockId, 1)
    }
    func sendSync(lockId: UInt64) {
        rune_session_lock_sync(connection, lockId)
    }
    func destroyLocalCallback(lockId: UInt64) {
        rune_session_lock_cancel_sync(connection, lockId)
    }

    /// Borrow the window only for the synchronous attach decision. Duplicate and
    /// missing outputs never reach get_lock_surface, which would be fatal on the wire.
    func attach(_ window: OpaquePointer, shared: SharedSessionLock) throws -> (SessionLockSurfaceRole, OpaquePointer) {
        guard attaching == nil, let output = rune_overlay_lock_output(window) else {
            throw DesktopWindowError("Session lock output is unavailable")
        }
        attaching = window
        defer { attaching = nil; attached = nil }
        switch SessionLockSurfaceRole.attach(shared: shared, transport: self,
                                            outputId: rune_session_output_id(output)) {
        case .failure(.outputGone): throw DesktopWindowError("Session lock output disappeared")
        case .failure(.noActiveLock): throw DesktopWindowError("No active session lock")
        case .failure(.duplicateOutput): throw DesktopWindowError("Output already has a session lock surface")
        case .success(let role):
            guard let attached else {
                _ = role.destroy(shared: shared)
                throw DesktopWindowError("Session lock surface is unavailable")
            }
            return (role, attached)
        }
    }
    func sendGetLockSurface(lockId: UInt64, surfaceId: UInt64, outputId: UInt32) {
        guard let attaching, hasOutput(outputId) else { return }
        attached = rune_session_surface_new(connection, lockId, rune_overlay_lock_surface(attaching),
                                            rune_overlay_lock_output(attaching))
    }

    func flush() -> SessionLockFlushResult {
        switch rune_session_lock_flush(connection) {
        case 0: .ok
        case 1: .wouldBlock
        default: .failed
        }
    }
    func dispatchPending() -> (events: [SessionLockQueuedWireEvent], failed: Bool) {
        let failed = rune_session_lock_dispatch(connection) == 0
        var events: [SessionLockQueuedWireEvent] = []
        var next = RuneSessionEvent()
        while rune_session_lock_next(connection, &next) != 0 {
            switch next.kind {
            case RuneSessionLocked: events.append(.locked(lockId: next.lock_id))
            case RuneSessionFinished: events.append(.finished(lockId: next.lock_id))
            case RuneSessionUnlocked: events.append(.unlockSyncDone(lockId: next.lock_id))
            default: return (events, true)
            }
        }
        return (events, failed)
    }
    func pollRead(timeout: TimeInterval, wantWrite: Bool) -> SessionLockPollResult {
        let ms = Int32(min(Double(Int32.max), max(0, (timeout * 1000).rounded(.up))))
        return switch rune_session_lock_read(connection, ms, wantWrite ? 1 : 0) {
        case RuneLockRead: .read
        case RuneLockRetry: .retry
        case RuneLockTimeout: .timedOut
        default: .failed
        }
    }
}

/// Each output has an independent lock role. A GTK window cannot be reused for
/// another role, even after its previous session has been unlocked.
@MainActor final class LinuxSessionPanel {
    private weak var service: LinuxSessionLock?
    private(set) var role: SessionLockSurfaceRole
    private var surface: OpaquePointer?
    private let window: OpaquePointer
    private let shared: SharedSessionLock
    private let configure: (UInt32, UInt32) -> Void
    private let stopped: (String?) -> Void
    private var configuredSerial: UInt32?
    private var acknowledged = false

    fileprivate init(service: LinuxSessionLock, window: OpaquePointer,
                     role: SessionLockSurfaceRole, surface: OpaquePointer,
                     configure: @escaping (UInt32, UInt32) -> Void,
                     stopped: @escaping (String?) -> Void) {
        self.service = service
        self.window = window
        self.role = role
        self.surface = surface
        self.shared = service.shared
        self.configure = configure
        self.stopped = stopped
    }

    func detach() {
        guard let surface else { return }
        self.surface = nil
        service?.panels.removeValue(forKey: role.surfaceId)
        let teardown = role.destroy(shared: shared)
        rune_session_surface_destroy(surface, teardown == .localOnly ? 1 : 0)
    }

    fileprivate func poll() {
        guard let surface else { return }
        if !role.lockIsAlive {
            let reason = role.refused.load() ? "Compositor declined the session lock" : nil
            detach()
            stopped(reason)
            return
        }
        if rune_session_output_id(rune_overlay_lock_output(window)) != role.outputId {
            shared.noteOutputRemoved(role.outputId)
            detach()
            stopped("Session lock output disappeared")
            return
        }
        var size = RuneSessionConfigure()
        guard rune_session_surface_configure(surface, &size) != 0,
              configuredSerial != size.serial else { return }
        guard role.handleConfigure(serial: size.serial, width: size.width, height: size.height, shared: shared),
              rune_overlay_lock_size(window, size.width, size.height) != 0 else {
            detach()
            stopped("Invalid session lock surface size")
            return
        }
        configuredSerial = size.serial
        configure(size.width, size.height)
    }

    /// Acknowledge a resize only when GTK is rendering a matching buffer.
    /// Until that point an old-sized frame still belongs to the old configure.
    func prepareDraw(width: Int32, height: Int32) -> Bool {
        guard let surface, role.canPresent(), let size = role.size,
              width > 0, height > 0, size.width == UInt32(width), size.height == UInt32(height) else { return false }
        if let serial = configuredSerial {
            guard rune_session_surface_ack(surface, serial) != 0 else { return false }
            configuredSerial = nil
            acknowledged = true
        }
        return acknowledged
    }

    func presented() { role.notePresented() }
}

@MainActor final class LinuxSessionLock {
    fileprivate let shared = SharedSessionLock()
    fileprivate var panels: [UInt64: LinuxSessionPanel] = [:]
    private let controller = SessionLockController()
    private let transport: LinuxSessionLockTransport?
    private var waitingForFlush = false

    init(wake: @escaping @Sendable () -> Void) {
        transport = LinuxSessionLockTransport()
        controller.resumed(wake: wake, wire: transport.map { SessionLockWire(transport: $0, shared: shared) },
                           displayFailed: rune_overlay_wayland_session() != 0 && transport == nil)
    }

    var active: Bool { controller.needsWaylandWake }
    var needsRetry: Bool { waitingForFlush || controller.hasPendingWaylandEvents }

    func attach(_ window: OpaquePointer, configure: @escaping (UInt32, UInt32) -> Void,
                stopped: @escaping (String?) -> Void) throws -> LinuxSessionPanel {
        guard let transport else { throw DesktopWindowError("Session lock overlays require Wayland") }
        let (role, surface) = try transport.attach(window, shared: shared)
        let panel = LinuxSessionPanel(service: self, window: window, role: role,
                                      surface: surface, configure: configure, stopped: stopped)
        panels[role.surfaceId] = panel
        waitingForFlush = transport.flush() == .wouldBlock
        return panel
    }

    func poll() {
        controller.poll()
        if let transport {
            controller.hub.setSupported(transport.hasSessionLockManager)
            if waitingForFlush { waitingForFlush = transport.flush() == .wouldBlock }
        }
        for panel in panels.values { panel.poll() }
    }

    func finish() {
        for panel in panels.values { panel.detach() }
        controller.exiting()
        controller.releaseWayland()
    }
}
#endif
