import Foundation

// =============================================================================
// Cross-platform display idle inhibition (`keep_awake`)
// (`platform/idle_inhibit.rs`, `platform/idle_inhibit/machine.rs`, commit `38695c064`)
// =============================================================================

/// Cross-platform display idle inhibition (`keep_awake`) for native windows
/// (`platform/idle_inhibit.rs`).
///
/// Backed by an explicit state machine (``KeepAwake/State``) that acquires the platform hold only
/// while the window is shown and keep-awake is enabled, and releases it cleanly on disable, hide,
/// close, native window recreation, or drop:
/// - **macOS:** IOKit `IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep)`
///   (``MacKeepAwakeBackend``).
/// - **Windows:** `SetThreadExecutionState(ES_CONTINUOUS | ES_DISPLAY_REQUIRED | ES_SYSTEM_REQUIRED)`
///   with per-thread refcounting across multiple windows (`Win32KeepAwakeBackend`).
/// - **Linux Wayland:** `zwp_idle_inhibit_manager_v1.create_inhibitor(wl_surface)` through a
///   host-supplied ``KeepAwakeWaylandSurface`` (reusing ``WaylandIdleInhibitSurface``).
/// - **Linux X11:** D-Bus `org.freedesktop.ScreenSaver.Inhibit` / `UnInhibit`, one refcounted
///   hold per process on a background worker (`X11KeepAwakeBackend`).
/// - **iOS / web:** plugged in by those hosts through the shared seam below.
///
/// ## Plugging in another platform (iOS `isIdleTimerDisabled`, web Screen Wake Lock, …)
///
/// Every host drives a per-window ``KeepAwakeController``; the controller talks to the platform
/// only through ``KeepAwakeBackend``. A host for a platform without a built-in backend registers
/// one once at startup:
///
/// ```swift
/// struct IdleTimerBackend: KeepAwakeBackend {
///     static let shared = KeepAwakeRefCount(
///         engage: { DispatchQueue.main.async { UIApplication.shared.isIdleTimerDisabled = true }; return true },
///         disengage: { DispatchQueue.main.async { UIApplication.shared.isIdleTimerDisabled = false } }
///     )
///     func acquire(_ request: KeepAwakeRequest) -> Result<any KeepAwakeHold, KeepAwakeError> {
///         Self.shared.acquire()
///     }
/// }
/// KeepAwake.setBackend(IdleTimerBackend())
/// ```
///
/// ``KeepAwakeRefCount`` provides the shared `0 -> 1` engage / `1 -> 0` disengage semantics used by
/// process- or thread-scoped OS holds. The public API surface is `App.keepAwake(_:)`,
/// `AppWindowSpec.keepAwake(_:)`, ``Tx/setKeepAwake(_:)``, ``WindowHandle/setKeepAwake(_:)``,
/// ``WindowHandle/keepsAwake()``, and `Cx.keepAwake()`.
public enum KeepAwake {
    // MARK: Per-window machine (`machine::State`, `Event`, `Effect`, `step`)

    /// Lifecycle state of one window's idle-inhibit request (`machine::State`).
    public enum State: Sendable, Equatable, Hashable {
        /// Window is not shown (unopened, hidden, closed, or detached from its native surface).
        /// No platform hold is active; `requested` is remembered for the next show.
        case hidden(requested: Bool)
        /// Window is shown, and no platform hold is active (either `requested` is false, or
        /// acquiring the platform hold failed softly).
        case shownIdle(requested: Bool)
        /// Window is shown and holds an active platform idle-inhibit guard.
        case inhibiting

        /// `State::default()`: hidden, not requested.
        public static let `default`: State = .hidden(requested: false)

        /// Initial state for a window built with `App.keepAwake(requested)` (`State::new`).
        public init(requested: Bool) {
            self = .hidden(requested: requested)
        }

        /// Whether keep-awake is currently requested for this window.
        public var requested: Bool {
            switch self {
            case .hidden(let requested), .shownIdle(let requested): return requested
            case .inhibiting: return true
            }
        }

        /// Whether a platform idle-inhibit hold is currently active.
        public var isInhibiting: Bool { self == .inhibiting }

        /// Whether the state machine considers the window currently shown.
        public var isShown: Bool {
            switch self {
            case .hidden: return false
            case .shownIdle, .inhibiting: return true
            }
        }
    }

    /// Inputs driving ``step(state:event:)`` for one window (`machine::Event`).
    public enum Event: Sendable, Equatable, Hashable {
        /// Caller updated keep-awake via `Tx.setKeepAwake` or `WindowHandle.setKeepAwake`.
        case setRequested(Bool)
        /// Window became shown with a live native surface.
        case shown
        /// Window hid, closed, or is about to drop/replace its native surface.
        case hidden
        /// Platform acquisition failed softly after ``Effect/acquire``; no hold is active.
        case acquireFailed
        /// Window host is dropping permanently.
        case drop
    }

    /// Side effect emitted by ``step(state:event:)`` (`machine::Effect`).
    public enum Effect: Sendable, Equatable, Hashable {
        /// Acquire a platform idle-inhibit hold for this window.
        case acquire
        /// Release the currently held platform idle-inhibit guard for this window.
        case release
    }

    /// Advances `state` on `event` and returns the platform effect to carry out, if any
    /// (`machine::step`).
    public static func step(state: inout State, event: Event) -> Effects<Effect> {
        switch (state, event) {
        case (.hidden, .setRequested(let requested)):
            state = .hidden(requested: requested)
            return .none
        case (.hidden(requested: true), .shown):
            state = .inhibiting
            return .one(.acquire)
        case (.hidden(requested: false), .shown):
            state = .shownIdle(requested: false)
            return .none
        case (.hidden, .hidden), (.hidden, .acquireFailed):
            return .none
        case (.hidden, .drop):
            state = .hidden(requested: false)
            return .none

        case (.shownIdle(requested: false), .setRequested(true)):
            state = .inhibiting
            return .one(.acquire)
        case (.shownIdle(requested: true), .setRequested(true)):
            return .none
        case (.shownIdle, .setRequested(false)):
            state = .shownIdle(requested: false)
            return .none
        case (.shownIdle, .shown), (.shownIdle, .acquireFailed):
            return .none
        case (.shownIdle(let requested), .hidden):
            state = .hidden(requested: requested)
            return .none
        case (.shownIdle, .drop):
            state = .hidden(requested: false)
            return .none

        case (.inhibiting, .setRequested(true)), (.inhibiting, .shown):
            return .none
        case (.inhibiting, .setRequested(false)):
            state = .shownIdle(requested: false)
            return .one(.release)
        case (.inhibiting, .hidden):
            state = .hidden(requested: true)
            return .one(.release)
        case (.inhibiting, .acquireFailed):
            state = .shownIdle(requested: true)
            return .none
        case (.inhibiting, .drop):
            state = .hidden(requested: false)
            return .one(.release)
        }
    }

    // MARK: Shared refcount machine (`machine::RefCountState`, `step_refcount`)

    /// Shared reference-counting state for thread- or process-scoped keep-awake APIs
    /// (Windows `SetThreadExecutionState`, Linux X11 `org.freedesktop.ScreenSaver`, iOS idle
    /// timer) (`machine::RefCountState`).
    public enum RefCountState: Sendable, Equatable, Hashable {
        /// No window currently holds an active request.
        case idle
        /// `count >= 1` windows currently hold an active request.
        case active(count: Int)

        /// Current number of active holds.
        public var count: Int {
            switch self {
            case .idle: return 0
            case .active(let count): return count
            }
        }
    }

    /// Inputs driving ``stepRefCount(state:event:)`` (`machine::RefCountEvent`).
    public enum RefCountEvent: Sendable, Equatable, Hashable {
        /// One window acquired a hold.
        case acquire
        /// One window released a previously acquired hold.
        case release
        /// The OS call triggered by ``RefCountEffect/engage`` failed; roll back the increment.
        case acquireFailed
    }

    /// OS-level transition emitted by ``stepRefCount(state:event:)`` (`machine::RefCountEffect`).
    public enum RefCountEffect: Sendable, Equatable, Hashable {
        /// Transitioned `0 -> 1`: engage the shared OS hold.
        case engage
        /// Transitioned `1 -> 0`: disengage the shared OS hold.
        case disengage
    }

    /// Advances `state` on `event` and returns the shared OS transition to perform, if any
    /// (`machine::step_refcount`).
    public static func stepRefCount(state: inout RefCountState, event: RefCountEvent) -> Effects<RefCountEffect> {
        switch (state, event) {
        case (.idle, .acquire):
            state = .active(count: 1)
            return .one(.engage)
        case (.active(let count), .acquire):
            let (next, overflow) = count.addingReportingOverflow(1)
            state = .active(count: overflow ? Int.max : next)
            return .none
        case (.idle, .release), (.idle, .acquireFailed):
            return .none
        case (.active(let count), .release):
            if count <= 1 {
                state = .idle
                return .one(.disengage)
            }
            state = .active(count: count - 1)
            return .none
        case (.active(let count), .acquireFailed):
            state = count <= 1 ? .idle : .active(count: count - 1)
            return .none
        }
    }

    // MARK: Win32 execution-state flags (`idle_inhibit/win32.rs`)

    /// Win32 `ES_SYSTEM_REQUIRED` (`0x0000_0001`).
    public static let esSystemRequired: UInt32 = 0x0000_0001
    /// Win32 `ES_DISPLAY_REQUIRED` (`0x0000_0002`).
    public static let esDisplayRequired: UInt32 = 0x0000_0002
    /// Win32 `ES_CONTINUOUS` (`0x8000_0000`).
    public static let esContinuous: UInt32 = 0x8000_0000

    /// Returns the `EXECUTION_STATE` flags passed to `SetThreadExecutionState`
    /// (`win32::execution_state_flags`).
    public static func executionStateFlags(_ keepAwake: Bool) -> UInt32 {
        keepAwake ? (esContinuous | esDisplayRequired | esSystemRequired) : esContinuous
    }

    // MARK: Backend registration

    /// Default hold name used when a window has no title (`macos.rs`).
    public static let defaultAssertionName = "Rune keep awake"
    /// Default D-Bus reason used when a window has no title (`x11.rs`).
    public static let defaultReason = "Keeping display awake"

    private static let registry = KeepAwakeBackendRegistry()

    /// The backend new ``KeepAwakeController``s use when none is injected: the one registered with
    /// ``setBackend(_:)``, or this platform's built-in backend.
    public static var backend: any KeepAwakeBackend {
        registry.current ?? builtInBackend
    }

    /// Registers the process-wide backend (iOS, web, custom embedders); `nil` restores the
    /// built-in platform backend. Affects controllers created afterwards.
    public static func setBackend(_ backend: (any KeepAwakeBackend)?) {
        registry.current = backend
    }

    /// This platform's built-in backend (no-op where Rune has none).
    public static var builtInBackend: any KeepAwakeBackend {
        #if os(macOS) && canImport(IOKit)
        return MacKeepAwakeBackend()
        #elseif os(Windows)
        return Win32KeepAwakeBackend()
        #elseif os(Linux)
        return LinuxKeepAwakeBackend()
        #else
        return NoopKeepAwakeBackend()
        #endif
    }
}

/// Thread-safe holder for the registered ``KeepAwakeBackend``.
private final class KeepAwakeBackendRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: (any KeepAwakeBackend)?

    var current: (any KeepAwakeBackend)? {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

// MARK: - Backend seam

/// Why acquiring a platform keep-awake hold failed. Failures are soft: the controller settles in
/// ``KeepAwake/State/shownIdle(requested:)`` and logs once.
public struct KeepAwakeError: Error, Sendable, Equatable, CustomStringConvertible {
    public enum Kind: Sendable, Equatable { case unsupported, failed }

    public let kind: Kind
    public var message: String
    public var description: String { message }

    public init(_ message: String) {
        self.init(kind: .failed, message: message)
    }

    private init(kind: Kind, message: String) {
        self.kind = kind
        self.message = message
    }

    public static func unsupported(_ reason: String) -> Self {
        Self(kind: .unsupported, message: "keep_awake unsupported: \(reason)")
    }

    public static func failed(_ reason: String) -> Self {
        Self(kind: .failed, message: "keep_awake failed: \(reason)")
    }
}

/// What the window can offer the backend when a hold is acquired.
public enum KeepAwakeSurface {
    /// A native window whose platform hold is not tied to a surface (macOS, Windows, X11, iOS,
    /// web).
    case window
    /// A Linux Wayland window: the hold binds `zwp_idle_inhibitor_v1` on its `wl_surface`.
    case wayland(KeepAwakeWaylandSurface)
}

/// One acquisition request passed to ``KeepAwakeBackend/acquire(_:)``.
public struct KeepAwakeRequest {
    /// Human-readable reason (window title); backends substitute their default when empty.
    public var reason: String
    /// Application id for D-Bus `Inhibit(app, reason)` (`tooling::app_id`, default `"rune"`).
    public var appId: String
    /// The window's surface, when the backend needs one.
    public var surface: KeepAwakeSurface

    public init(reason: String, appId: String = "rune", surface: KeepAwakeSurface = .window) {
        self.reason = reason
        self.appId = appId
        self.surface = surface
    }
}

/// An active platform hold. `release()` must be idempotent; concrete holds also release on
/// deinit so dropping a hold never leaks the OS assertion (RAII `*Guard` in upstream).
public protocol KeepAwakeHold: AnyObject {
    func release()
}

/// Platform seam acquiring display idle-inhibit holds for ``KeepAwakeController``.
public protocol KeepAwakeBackend: Sendable {
    /// Acquires one hold for a shown window. Return `.failure` to fail soft.
    func acquire(_ request: KeepAwakeRequest) -> Result<any KeepAwakeHold, KeepAwakeError>
}

/// Hold that does nothing (platforms without a built-in backend, `PlatformGuard::None`).
public final class NoopKeepAwakeHold: KeepAwakeHold {
    public init() {}
    public func release() {}
}

/// Backend that succeeds without holding anything (`PlatformGuard::None`).
public struct NoopKeepAwakeBackend: KeepAwakeBackend {
    public init() {}
    public func acquire(_ request: KeepAwakeRequest) -> Result<any KeepAwakeHold, KeepAwakeError> {
        .success(NoopKeepAwakeHold())
    }
}

// MARK: - Shared refcounted hold

/// Shared refcounted OS hold for thread- or process-scoped keep-awake APIs: the first hold calls
/// `engage`, the last release calls `disengage` (Windows `SetThreadExecutionState`, X11 D-Bus,
/// iOS `isIdleTimerDisabled`).
public final class KeepAwakeRefCount: @unchecked Sendable {
    private let lock = NSLock()
    private var state: KeepAwake.RefCountState = .idle
    private let engage: @Sendable () -> Result<Void, KeepAwakeError>
    private let disengage: @Sendable () -> Void

    /// `engage` returns `false` when the OS call failed.
    public convenience init(
        engage: @escaping @Sendable () -> Bool,
        disengage: @escaping @Sendable () -> Void
    ) {
        self.init(
            engageResult: { engage() ? .success(()) : .failure(KeepAwakeError("keep-awake engage failed")) },
            disengage: disengage
        )
    }

    public init(
        engageResult: @escaping @Sendable () -> Result<Void, KeepAwakeError>,
        disengage: @escaping @Sendable () -> Void
    ) {
        self.engage = engageResult
        self.disengage = disengage
    }

    /// Current number of live holds.
    public var count: Int { lock.withLock { state.count } }

    /// Current refcount state.
    public var refCountState: KeepAwake.RefCountState { lock.withLock { state } }

    /// Takes one reference, engaging the OS hold on `0 -> 1`.
    public func acquire() -> Result<any KeepAwakeHold, KeepAwakeError> {
        let shouldEngage: Bool = lock.withLock {
            KeepAwake.stepRefCount(state: &state, event: .acquire).contains(.engage)
        }
        if shouldEngage, case .failure(let error) = engage() {
            lock.withLock { _ = KeepAwake.stepRefCount(state: &state, event: .acquireFailed) }
            return .failure(error)
        }
        return .success(Hold(owner: self))
    }

    fileprivate func releaseOne() {
        let shouldDisengage: Bool = lock.withLock {
            KeepAwake.stepRefCount(state: &state, event: .release).contains(.disengage)
        }
        if shouldDisengage { disengage() }
    }

    /// One reference into a ``KeepAwakeRefCount``; released once, on `release()` or deinit.
    public final class Hold: KeepAwakeHold {
        private var owner: KeepAwakeRefCount?

        fileprivate init(owner: KeepAwakeRefCount) { self.owner = owner }

        public var isActive: Bool { owner != nil }

        public func release() {
            guard let owner else { return }
            self.owner = nil
            owner.releaseOne()
        }

        deinit { release() }
    }
}

// MARK: - Per-window controller (`IdleInhibit`)

/// Per-window idle-inhibit controller owned by a window host (`idle_inhibit::IdleInhibit`).
///
/// Hosts call ``setShown(_:surface:)`` when the window shows, hides, closes, or recreates its
/// native surface, ``setRequested(_:)`` when `Tx.setKeepAwake` / `WindowHandle.setKeepAwake`
/// changes the request, and ``release()`` before destroying the native window. Dropping the
/// controller releases any hold. Not thread-safe: drive it from the window's host thread.
public final class KeepAwakeController {
    public private(set) var state: KeepAwake.State
    public let reason: String
    public let appId: String
    private let backend: any KeepAwakeBackend
    private var hold: (any KeepAwakeHold)?
    private var surface: KeepAwakeSurface?
    /// Whether the soft-failure message was already logged (logged once per controller).
    public private(set) var loggedFailure = false
    /// Last soft acquisition failure, if any.
    public private(set) var lastFailure: KeepAwakeError?
    /// Called once with the first soft failure; defaults to writing `rune: keep_awake unavailable`
    /// to stderr.
    public var onFailure: (KeepAwakeError) -> Void = { error in
        FileHandle.standardError.write(Data("rune: keep_awake unavailable: \(error)\n".utf8))
    }

    public init(
        requested: Bool,
        reason: String,
        appId: String = "rune",
        backend: (any KeepAwakeBackend)? = nil
    ) {
        self.state = KeepAwake.State(requested: requested)
        self.reason = reason
        self.appId = appId
        self.backend = backend ?? KeepAwake.backend
    }

    deinit {
        for effect in KeepAwake.step(state: &state, event: .drop) where effect == .release {
            releaseHold()
        }
    }

    /// Whether keep-awake is currently requested for this window.
    public var requested: Bool { state.requested }
    /// Whether a platform hold is live.
    public var isInhibiting: Bool { state.isInhibiting }
    /// Whether a backend hold object is currently held.
    public var hasHold: Bool { hold != nil }

    /// Updates whether keep-awake is requested, acquiring or releasing the platform hold
    /// immediately when the window is currently shown (`IdleInhibit::set_requested`).
    public func setRequested(_ requested: Bool) {
        apply(.setRequested(requested))
    }

    /// Synchronizes visibility / surface availability with the machine
    /// (`IdleInhibit::set_shown`). Pass `surface: nil` when the native window is unavailable.
    public func setShown(_ shown: Bool, surface: KeepAwakeSurface? = .window) {
        if shown, let surface {
            self.surface = surface
            apply(.shown)
        } else {
            apply(.hidden)
            self.surface = nil
        }
    }

    /// Releases any active platform hold while remembering `requested` for a future show. Call
    /// before destroying or replacing the native window (`IdleInhibit::release`).
    public func release() {
        apply(.hidden)
        surface = nil
    }

    private func apply(_ event: KeepAwake.Event) {
        for effect in KeepAwake.step(state: &state, event: event) {
            switch effect {
            case .acquire: acquire()
            case .release: releaseHold()
            }
        }
    }

    private func releaseHold() {
        let live = hold
        hold = nil
        live?.release()
    }

    private func acquire() {
        let request = KeepAwakeRequest(reason: reason, appId: appId, surface: surface ?? .window)
        switch backend.acquire(request) {
        case .success(let newHold):
            hold = newHold
        case .failure(let error):
            hold = nil
            _ = KeepAwake.step(state: &state, event: .acquireFailed)
            lastFailure = error
            if !loggedFailure {
                loggedFailure = true
                onFailure(error)
            }
        }
    }
}
