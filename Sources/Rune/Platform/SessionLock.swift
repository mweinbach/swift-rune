import Foundation

// =============================================================================
// Cross-platform session lock API (`crates/rune/src/session_lock.rs`,
// `AppHandle::lock_session` / `unlock_session` in `app/handle.rs`, and
// `WaylandSurface` in `overlay/options.rs`), upstream 918f497da.
// =============================================================================
//
// Call `AppHandle.lockSession(_:)` to lock the desktop session, then open one
// `WaylandSurface.sessionLock` overlay per connected display (and for any display announced
// later by `App.onDisplays`). Call `AppHandle.unlockSession()` or `SessionLockHandle.unlock()`
// once the user has authenticated, and wait for `SessionLockEvent.unlocked` before exiting.
//
// Dropping a `SessionLockHandle`, closing a lock overlay, crashing, or exiting without calling
// unlock leaves the session locked (fail-closed by protocol design).

/// Lifecycle events delivered to the callback passed to `AppHandle.lockSession(_:)`.
public enum SessionLockEvent: Sendable, Equatable, Hashable {
    /// The compositor confirmed the session is locked (`ext_session_lock_v1.locked`).
    ///
    /// Normal windows are hidden and only lock surfaces created for this lock are shown.
    /// Watch `App.onDisplays` to create lock overlays for any output hot-plugged while locked.
    case locked
    /// The compositor processed `ext_session_lock_v1.unlock_and_destroy` and answered the
    /// follow-up `wl_display.sync` roundtrip; it is now safe to close lock surfaces or exit.
    case unlocked
    /// The compositor refused the lock or ended a previously confirmed lock.
    case finished
    /// The Wayland connection failed. The compositor may still hold the lock even
    /// though this client can no longer control it and the handle reports false.
    /// Keep any durable record of the lock until an unlock is actually confirmed.
    case connectionLost
    /// Session locking is unavailable on this platform or compositor (for example off Wayland or
    /// when the compositor does not advertise `ext_session_lock_manager_v1`), or another session
    /// lock is already active in this app.
    case unsupported(String)
}

/// Wayland surface role requested by an overlay (`ConfiguredOverlay::wayland`).
public enum WaylandSurface: Sendable, Equatable, Hashable {
    /// Default `zwlr_layer_shell_v1` overlay surface (falling back to XWayland or a toplevel when
    /// layer-shell is unavailable).
    case layer
    /// `ext_session_lock_surface_v1` bound to the app's active `AppHandle.lockSession(_:)` lock
    /// on the targeted output. Never falls back to XWayland, a toplevel, or an ordinary window.
    case sessionLock

    /// `WaylandSurface::default()`.
    public static var `default`: WaylandSurface { .layer }
}

/// Reason strings shared by every session-lock path (verbatim from upstream).
public enum SessionLockReason {
    /// Non-Wayland platforms (Windows, macOS, X11, Android, wasm) or a dead Wayland display.
    public static let requiresWayland = "session lock requires Wayland (ext_session_lock_v1)"
    /// Wayland compositor without `ext_session_lock_manager_v1`.
    public static let noManager = "compositor does not advertise ext_session_lock_manager_v1"
    /// A second `lockSession` while another lock is `locking`, `locked`, or `unlocking`.
    public static let alreadyActive = "a session lock is already active"
    /// The Wayland display connection is already fatal when locking.
    public static let displayFailed = "the Wayland display connection failed"
}

/// Shared locked flag behind every clone of one `SessionLockHandle` (`session_lock::HandleState`).
final class SessionLockHandleState: @unchecked Sendable {
    private let lock = NSLock()
    private var locked = false

    init() {}

    func setLocked(_ value: Bool) {
        lock.lock()
        locked = value
        lock.unlock()
    }

    var isLocked: Bool {
        lock.lock()
        defer { lock.unlock() }
        return locked
    }
}

/// Handle returned by `AppHandle.lockSession(_:)`.
///
/// Dropping this handle **never** unlocks the session; only an explicit `unlock()` or
/// `AppHandle.unlockSession()` unlocks once `SessionLockEvent.locked` has been received.
/// Copies share one lock-state (`#[derive(Clone)]` over `Arc<HandleState>`).
public struct SessionLockHandle: Sendable {
    let state: SessionLockHandleState
    /// Hub that `unlock()` enqueues on; `nil` for disconnected handles (wasm/android/off-Linux).
    let hub: SessionLockHub?

    init(state: SessionLockHandleState, hub: SessionLockHub?) {
        self.state = state
        self.hub = hub
    }

    /// Returns a disconnected handle whose `isLocked` is always `false`.
    static func disconnected() -> SessionLockHandle {
        SessionLockHandle(state: SessionLockHandleState(), hub: nil)
    }

    /// True while this lock attempt has been confirmed `SessionLockEvent.locked` by the
    /// compositor and has not yet ended or started unlocking.
    public var isLocked: Bool { state.isLocked }

    /// Requests unlocking the session for this lock handle.
    ///
    /// Has effect only while this lock is actively held (`locked`); an old handle from a
    /// previous lock cycle cannot unlock a later lock (identity fencing in
    /// `SessionLockController`), and calling unlock before `SessionLockEvent.locked` is ignored.
    public func unlock() {
        hub?.pushUnlock(state)
    }
}

/// Whether the running display session supports Wayland `ext_session_lock_v1` screen locking.
///
/// Returns `true` on Linux/Unix Wayland once the event loop has connected to a compositor that
/// advertises `ext_session_lock_manager_v1`. Returns `false` on Windows, macOS, X11, Android,
/// wasm, headless runs, and Wayland compositors without `ext_session_lock_manager_v1`.
public func sessionLockSupported() -> Bool {
    SessionLockHub.shared.isSupported
}

/// Session-lock event callback (`OnSessionLockEvent`).
public typealias OnSessionLockEvent = @Sendable (SessionLockEvent) -> Void

/// Command queued by `lockSession` / `unlockSession` for the event-loop controller.
enum SessionLockHubCommand {
    case lock(onEvent: OnSessionLockEvent, handle: SessionLockHandleState)
    /// `target` is non-nil when requested via a specific `SessionLockHandle`; `nil` for
    /// `AppHandle.unlockSession()`.
    case unlock(target: SessionLockHandleState?)

    var isLock: Bool {
        if case .lock = self { return true }
        return false
    }

    var isUnlock: Bool {
        if case .unlock = self { return true }
        return false
    }
}

/// Process-wide queue between `AppHandle` and the event-loop `SessionLockController`
/// (`session_lock::Hub`).
final class SessionLockHub: @unchecked Sendable {
    private let lock = NSLock()
    private var supported = false
    private var wake: (@Sendable () -> Void)?
    private var pending: [SessionLockHubCommand] = []

    /// `static HUB: OnceLock<Hub>`.
    static let shared = SessionLockHub()

    init() {}

    var isSupported: Bool {
        lock.lock()
        defer { lock.unlock() }
        return supported
    }

    func setSupported(_ value: Bool) {
        lock.lock()
        supported = value
        lock.unlock()
    }

    /// True once an event loop has connected its wake closure.
    var isConnected: Bool {
        lock.lock()
        defer { lock.unlock() }
        return wake != nil
    }

    /// Installs the event-loop wake and wakes immediately when commands are already queued.
    func connect(_ newWake: @escaping @Sendable () -> Void) {
        lock.lock()
        wake = newWake
        let shouldWake = !pending.isEmpty
        lock.unlock()
        if shouldWake {
            newWake()
        }
    }

    /// Clears support, wake, and any pending commands (event-loop exit).
    func disconnect() {
        lock.lock()
        supported = false
        wake = nil
        pending.removeAll()
        lock.unlock()
    }

    @discardableResult
    func pushLock(_ onEvent: @escaping OnSessionLockEvent) -> SessionLockHandle {
        let state = SessionLockHandleState()
        lock.lock()
        pending.append(.lock(onEvent: onEvent, handle: state))
        let wake = self.wake
        lock.unlock()
        wake?()
        return SessionLockHandle(state: state, hub: self)
    }

    func pushUnlock(_ target: SessionLockHandleState?) {
        lock.lock()
        pending.append(.unlock(target: target))
        let wake = self.wake
        lock.unlock()
        wake?()
    }

    func drain() -> [SessionLockHubCommand] {
        lock.lock()
        defer { lock.unlock() }
        let out = pending
        pending.removeAll()
        return out
    }
}

/// Outside a running desktop event loop, requests receive an immediate
/// `SessionLockEvent.unsupported` just as they do on non-Wayland hosts.
final class SessionLockDetachedPump: @unchecked Sendable {
    /// Recursive: a callback may call `lockSession` / `unlockSession` re-entrantly.
    private let lock = NSRecursiveLock()
    private let controller: SessionLockController

    static let shared = SessionLockDetachedPump(hub: .shared)

    init(hub: SessionLockHub) {
        controller = SessionLockController(hub: hub)
    }

    /// Processes queued commands when `hub` has no event-loop driver; returns whether it pumped.
    @discardableResult
    func pumpIfDetached() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !controller.hub.isConnected else { return false }
        controller.drainCommands()
        return true
    }
}

extension AppHandle {
    /// Requests a Wayland `ext_session_lock_v1` screen lock on this app's display session.
    ///
    /// Create one `WaylandSurface.sessionLock` overlay per connected display immediately after
    /// calling this method so the compositor receives the first locked frame before sending
    /// `SessionLockEvent.locked`, and watch `App.onDisplays` to cover displays hot-plugged while
    /// locked.
    ///
    /// Dropping the returned `SessionLockHandle`, closing lock overlays, crashing, or exiting
    /// without calling `unlockSession()` or `SessionLockHandle.unlock()` leaves the session
    /// locked (fail-closed). On platforms without Wayland `ext_session_lock_v1` (Windows, macOS,
    /// X11, Android, wasm) or compositors without `ext_session_lock_manager_v1`, `onEvent`
    /// receives `SessionLockEvent.unsupported`.
    @discardableResult
    public func lockSession(_ onEvent: @escaping OnSessionLockEvent) -> SessionLockHandle {
        #if os(Linux)
        let handle = SessionLockHub.shared.pushLock(onEvent)
        wake()
        SessionLockDetachedPump.shared.pumpIfDetached()
        return handle
        #else
        onEvent(.unsupported(SessionLockReason.requiresWayland))
        return .disconnected()
        #endif
    }

    /// Unlocks the currently held Wayland session lock (`ext_session_lock_v1.unlock_and_destroy`)
    /// and waits for a `wl_display.sync` roundtrip before delivering `SessionLockEvent.unlocked`.
    ///
    /// Has effect only while the session is confirmed `locked`; calling it before `locked` or
    /// when no lock is active is a no-op.
    public func unlockSession() {
        #if os(Linux)
        SessionLockHub.shared.pushUnlock(nil)
        wake()
        SessionLockDetachedPump.shared.pumpIfDetached()
        #endif
    }
}

extension ConfiguredOverlay {
    /// Wayland surface role (defaults to `.layer`); `.sessionLock` binds
    /// `ext_session_lock_surface_v1` to the active `AppHandle.lockSession` lock, never falling
    /// back (`OverlayOptions::wayland`, `918f497da`).
    public func wayland(_ surface: WaylandSurface) -> Self {
        var copy = self
        copy.waylandSurface = surface
        return copy
    }
}
