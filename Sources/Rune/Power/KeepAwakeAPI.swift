import Foundation

// =============================================================================
// keep_awake public API (`el/tx/window.rs`, `window/handle.rs`, `runtime/window_requests.rs`,
// `runtime/system_settings.rs`, `window/host/lifecycle.rs`, commit `38695c064`)
// =============================================================================

// MARK: - Tx (`Tx::set_keep_awake`)

extension Tx {
    /// `runtimeActions` key carrying `Tx.setKeepAwake` (merged last-wins by `Tx.merge`).
    internal static let keepAwakeKey = "keepAwake"

    /// Requests (`true`) or releases (`false`) display idle inhibition while this window is shown
    /// (last call in a turn wins; retained across native window recreation)
    /// (`Tx::set_keep_awake`).
    ///
    /// See ``KeepAwake`` for platform backends; read the current requested state with
    /// `Cx.keepAwake()` or ``WindowHandle/keepsAwake()``.
    public mutating func setKeepAwake(_ keepAwake: Bool) {
        runtimeActions[Tx.keepAwakeKey] = keepAwake
    }

    /// The keep-awake toggle requested in this turn, if any (`TxCold::keep_awake`).
    public var keepAwakeRequest: Bool? {
        runtimeActions[Tx.keepAwakeKey] as? Bool
    }
}

// MARK: - Runtime host state (`HostState::keep_awake`, `window_keep_awake`)

/// Per-runtime keep-awake state (`HostState::keep_awake` / `window_keep_awake`,
/// `RuntimeCore::set_keep_awake`). The runtime latches `Tx.setKeepAwake` into it during
/// `applyTx`, `Cx.keepAwake()` reports ``requested``, and the window host drains
/// ``takeWindowRequest()`` after each update.
public struct KeepAwakeRuntimeState: Sendable, Equatable {
    /// Active keep-awake request for this window, reported by `Cx.keepAwake()`.
    public private(set) var requested: Bool = false
    /// Per-window update requested via `Tx.setKeepAwake`, taken by the host.
    public private(set) var windowRequest: Bool? = nil

    public init(requested: Bool = false) {
        self.requested = requested
    }

    /// Latches `tx`'s keep-awake request (`frame/latch.rs`); returns `true` when `tx` carried one.
    @discardableResult
    public mutating func latch(_ tx: Tx) -> Bool {
        guard let keepAwake = tx.keepAwakeRequest else { return false }
        requested = keepAwake
        windowRequest = keepAwake
        return true
    }

    /// Updates ``requested`` from the host (`App.keepAwake`, `WindowHandle.setKeepAwake`); returns
    /// `true` when it changed so the caller marks the view dirty (`RuntimeCore::set_keep_awake`).
    @discardableResult
    public mutating func setRequested(_ keepAwake: Bool) -> Bool {
        guard requested != keepAwake else { return false }
        requested = keepAwake
        return true
    }

    /// Takes the pending `Tx.setKeepAwake` update (`window_keep_awake.take()`).
    public mutating func takeWindowRequest() -> Bool? {
        defer { windowRequest = nil }
        return windowRequest
    }
}

// MARK: - WindowHandle (`WindowHandle::set_keep_awake`, `keeps_awake`)

/// Thread-safe side table backing `WindowHandle` keep-awake state without editing
/// `FrameStatsAndEncoded.swift` (`NativeWindow::keep_awake` atomic + `WakeEvent::KeepAwake`).
internal final class KeepAwakeHandleStore: @unchecked Sendable {
    static let shared = KeepAwakeHandleStore()

    private final class Entry {
        weak var handle: WindowHandle?
        /// 0 = unset, 1 = off, 2 = on (`NativeWindow::keep_awake`).
        var encoded: UInt8 = 0
        var queued: [Bool] = []
        var dispatch: (@Sendable (Bool) -> Void)?

        init(handle: WindowHandle) { self.handle = handle }
    }

    private let lock = NSLock()
    private var entries: [ObjectIdentifier: Entry] = [:]

    private func entryLocked(_ handle: WindowHandle) -> Entry {
        let key = ObjectIdentifier(handle)
        if let existing = entries[key], existing.handle === handle { return existing }
        if entries.count > 64 { entries = entries.filter { $0.value.handle != nil } }
        let entry = Entry(handle: handle)
        entries[key] = entry
        return entry
    }

    func set(_ keepAwake: Bool, for handle: WindowHandle) {
        let dispatch: (@Sendable (Bool) -> Void)? = lock.withLock {
            let entry = entryLocked(handle)
            entry.encoded = keepAwake ? 2 : 1
            if let dispatch = entry.dispatch { return dispatch }
            entry.queued.append(keepAwake)
            return nil
        }
        dispatch?(keepAwake)
    }

    func setState(_ keepAwake: Bool, for handle: WindowHandle) {
        lock.withLock { entryLocked(handle).encoded = keepAwake ? 2 : 1 }
    }

    func seed(_ keepAwake: Bool, for handle: WindowHandle) {
        lock.withLock {
            let entry = entryLocked(handle)
            if entry.encoded == 0 { entry.encoded = keepAwake ? 2 : 1 }
        }
    }

    func keepsAwake(_ handle: WindowHandle) -> Bool {
        lock.withLock { entries[ObjectIdentifier(handle)].map { $0.handle === handle && $0.encoded == 2 } ?? false }
    }

    func bind(_ handle: WindowHandle, dispatch: @escaping @Sendable (Bool) -> Void) {
        let replay: [Bool] = lock.withLock {
            let entry = entryLocked(handle)
            entry.dispatch = dispatch
            defer { entry.queued.removeAll() }
            return entry.queued
        }
        for keepAwake in replay { dispatch(keepAwake) }
    }

    func unbind(_ handle: WindowHandle) {
        lock.withLock { entryLocked(handle).dispatch = nil }
    }

    func takeHeadless(_ handle: WindowHandle) -> [Bool] {
        lock.withLock {
            let entry = entryLocked(handle)
            defer { entry.queued.removeAll() }
            return entry.queued
        }
    }
}

extension WindowHandle {
    /// Requests (`true`) or releases (`false`) display idle inhibition while this window is shown,
    /// retained across native window recreation and overriding any creation-time
    /// `App.keepAwake` option (`WindowHandle::set_keep_awake`).
    ///
    /// Safe to call from any thread; requests made before the window starts apply once it
    /// shows. Read the latest requested state immediately with ``keepsAwake()``.
    public func setKeepAwake(_ keepAwake: Bool) {
        KeepAwakeHandleStore.shared.set(keepAwake, for: self)
    }

    /// Whether display idle inhibition is currently requested for this window
    /// (`App.keepAwake`, ``setKeepAwake(_:)``, or ``Tx/setKeepAwake(_:)``)
    /// (`WindowHandle::keeps_awake`).
    public func keepsAwake() -> Bool {
        KeepAwakeHandleStore.shared.keepsAwake(self)
    }

    /// Seeds the creation-time `App.keepAwake` value without clobbering an earlier explicit
    /// ``setKeepAwake(_:)`` (`WindowHandle::seed_keep_awake`).
    public func seedKeepAwake(_ keepAwake: Bool) {
        KeepAwakeHandleStore.shared.seed(keepAwake, for: self)
    }

    /// Records the host-applied state without queueing an event (`set_keep_awake_state`).
    public func setKeepAwakeState(_ keepAwake: Bool) {
        KeepAwakeHandleStore.shared.setState(keepAwake, for: self)
    }

    /// Routes ``setKeepAwake(_:)`` calls to the window host, replaying requests queued while
    /// unbound (`WakeEvent::KeepAwake`).
    public func bindKeepAwake(_ dispatch: @escaping @Sendable (Bool) -> Void) {
        KeepAwakeHandleStore.shared.bind(self, dispatch: dispatch)
    }

    /// Detaches the host route; later requests queue until rebound.
    public func unbindKeepAwake() {
        KeepAwakeHandleStore.shared.unbind(self)
    }

    /// Drains keep-awake requests queued while unbound/headless (`take_headless`).
    public func takeKeepAwakeHeadless() -> [Bool] {
        KeepAwakeHandleStore.shared.takeHeadless(self)
    }
}

// MARK: - Host glue (`Host::set_keep_awake`, `sync_keep_awake`, `apply_tx_keep_awake`)

/// One window host's keep-awake wiring: owns the ``KeepAwakeController``, the
/// ``WindowHandle`` route, and the runtime round trip, so a host needs one line per lifecycle
/// point. Drive it from the host thread.
///
/// ```swift
/// let keepAwake = KeepAwakeWindow(handle: handle, requested: spec.keepAwakeValue, reason: title)
/// runtime.setKeepAwake(spec.keepAwakeValue)        // Cx.keepAwake() seed
/// keepAwake.bind { on in hostQueue.async { keepAwake.set(on, runtime: runtime.setKeepAwake) } }
/// keepAwake.sync(shown: true)                      // on show / hide / native recreate
/// keepAwake.apply(runtime.takeWindowKeepAwake())   // after each update / frame
/// keepAwake.close()                                // before dropping the native window
/// ```
public final class KeepAwakeWindow {
    public let handle: WindowHandle
    public let controller: KeepAwakeController

    public init(
        handle: WindowHandle,
        requested: Bool,
        reason: String,
        appId: String = "rune",
        backend: (any KeepAwakeBackend)? = nil
    ) {
        self.handle = handle
        handle.seedKeepAwake(requested)
        self.controller = KeepAwakeController(
            requested: handle.keepsAwake(),
            reason: reason,
            appId: appId,
            backend: backend
        )
    }

    /// Routes ``WindowHandle/setKeepAwake(_:)`` to `dispatch` (hop to the host thread there).
    public func bind(_ dispatch: @escaping @Sendable (Bool) -> Void) {
        handle.bindKeepAwake(dispatch)
    }

    /// `Host::set_keep_awake`: records the state on the handle, updates the runtime
    /// (`runtime` returns whether `Cx.keepAwake()` changed), and acquires/releases now if shown.
    public func set(_ keepAwake: Bool, runtime: ((Bool) -> Bool)? = nil) {
        handle.setKeepAwakeState(keepAwake)
        _ = runtime?(keepAwake)
        controller.setRequested(keepAwake)
    }

    /// `Host::apply_tx_keep_awake`: applies a drained `Tx.setKeepAwake` request.
    public func apply(_ txRequest: Bool?) {
        guard let keepAwake = txRequest else { return }
        handle.setKeepAwakeState(keepAwake)
        controller.setRequested(keepAwake)
    }

    /// `Host::sync_keep_awake`: shown/hidden or native surface changes.
    public func sync(shown: Bool, surface: KeepAwakeSurface? = .window) {
        controller.setShown(shown, surface: surface)
    }

    /// Releases any hold before the native window drops and detaches the handle route.
    public func close() {
        controller.release()
        handle.unbindKeepAwake()
    }
}

// MARK: - Runtime (`RuntimeCore::set_keep_awake`, `HostState::window_keep_awake`)

extension Runtime {
    /// Active keep-awake request for this window, reported by `Cx.keepAwake()`.
    public var keepAwake: Bool { sync2921.keepAwake.requested }

    /// Updates `Cx.keepAwake()` from the host (`App.keepAwake` seed, `WindowHandle.setKeepAwake`)
    /// and marks the view dirty when it changes; returns `true` when it changed
    /// (`RuntimeCore::set_keep_awake`).
    @discardableResult
    public func setKeepAwake(_ keepAwake: Bool) -> Bool {
        let changed = sync2921.keepAwake.setRequested(keepAwake)
        if changed { markNeedsCommit() }
        return changed
    }

    /// Takes the pending `Tx.setKeepAwake` update for the window host
    /// (`host.window_keep_awake.take()`); `nil` when none, or when ``onKeepAwakeRequest``
    /// already delivered it.
    public func takeWindowKeepAwake() -> Bool? {
        sync2921.keepAwake.takeWindowRequest()
    }

    /// Optional push route for `Tx.setKeepAwake`: called synchronously while the `Tx` applies,
    /// instead of the host polling ``takeWindowKeepAwake()`` (`Host::apply_tx_keep_awake`).
    public var onKeepAwakeRequest: ((Bool) -> Void)? {
        get { sync2921.keepAwakeSink }
        set { sync2921.keepAwakeSink = newValue }
    }

    /// Latches `Tx.setKeepAwake` during `applyTx` (`frame/latch.rs`).
    internal func latchKeepAwake(_ tx: Tx) {
        let before = sync2921.keepAwake.requested
        guard sync2921.keepAwake.latch(tx) else { return }
        if sync2921.keepAwake.requested != before { markNeedsCommit() }
        if let sink = sync2921.keepAwakeSink, let request = sync2921.keepAwake.takeWindowRequest() {
            sink(request)
        }
    }
}

extension Cx {
    /// Whether this window currently requests keeping the display awake (`App.keepAwake`,
    /// `Tx.setKeepAwake`, `WindowHandle.setKeepAwake`) (`Cx::keep_awake`).
    public func keepAwake() -> Bool { envState.keepAwake }
}

// MARK: - App / window spec options (`App::keep_awake`, `WindowSpec::keep_awake`)

extension App {
    /// Requests that the platform keep the display awake while this window is shown (default
    /// `false`). Toggle at runtime with `Tx.setKeepAwake` or `WindowHandle.setKeepAwake`
    /// (`App::keep_awake`). Held while shown and released on disable, hide, close, or drop; see
    /// ``KeepAwake`` for the per-platform backends. Fails soft if the platform is unavailable.
    public func keepAwake(_ keepAwake: Bool) -> App<State> {
        var copy = self
        copy.keepAwakeValue = keepAwake
        return copy
    }
}

extension AppWindowSpec {
    /// Keep the display awake while this window is shown, like `App.keepAwake`
    /// (`WindowSpec::keep_awake`).
    public func keepAwake(_ keepAwake: Bool) -> AppWindowSpec<State> {
        var copy = self
        copy.keepAwakeValue = keepAwake
        return copy
    }
}
