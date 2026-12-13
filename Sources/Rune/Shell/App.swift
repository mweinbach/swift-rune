import Foundation
#if canImport(Dispatch)
import Dispatch
#endif

// MARK: - App Window / Activation Request Coalescing (app.rs)

private final class WindowRequestOrderCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var nextValue: UInt64 = 1

    func next() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        let value = nextValue
        nextValue &+= 1
        return value
    }
}

private let windowRequestOrderCounter = WindowRequestOrderCounter()

/// Monotonic modification-order tag used to compare UI-thread `Tx.minimize()` calls
/// against mutex-published `AppHandle` restore/cancel calls (`app::requests::window_request_order`).
internal func windowRequestOrder() -> UInt64 {
    windowRequestOrderCounter.next()
}

/// Window visibility / lifecycle command queued via `AppHandle` (`rune::app::WindowRequest`).
public enum AppWindowRequest: Equatable, Sendable {
    case none
    case open
    case show
    case hide
    case close
}

/// Window focus / minimization / app activation queued via `AppHandle` (`rune::app::Activation`).
public enum AppActivation: Equatable, Sendable {
    case none
    case focus
    case activate
    case minimize
}

/// Result of draining coalesced requests from `AppShared`.
public struct AppDrainedRequests<State> {
    internal var lastCancelOrder: UInt64 = 0
    public var window: AppWindowRequest = .none
    public var openToken: String? = nil
    public var position: Vec2? = nil
    public var logicalPosition: (Double, Double)? = nil
    public var place: PlaceRequest? = nil
    public var activation: AppActivation = .none
    public var quit: Bool = false
    public var relaunch: Bool = false
    public var dockIcon: AppIcon? = nil
    public var dockIconVisible: Bool? = nil
    public var colorScheme: ColorScheme? = nil
    public var urgent: Bool = false
    public var hotDidDrain: Bool = false
    internal var woken = false
    internal var changedByUpdates = false
    internal var hotActions: [(Runtime<State>, Double) -> Void] = []
    internal var shares: [SharedContent] = []
    public var updates: [(_ state: inout State, _ tx: inout Tx) -> Void] = []
    public var updateIfs: [(_ state: inout State, _ tx: inout Tx) -> Bool] = []
    internal var orderedUpdates: [(_ state: inout State, _ tx: inout Tx) -> Bool] = []

    /// A producer explicitly asking for a poll is different from an
    /// update that used the same native wake to deliver its closure.
    internal var onlyUpdates: Bool {
        !woken && !urgent && window == .none && activation == .none &&
            position == nil && logicalPosition == nil && place == nil
    }

    /// Records the cancel order and strips a pending `.minimize` (`Requests::cancel_minimize`).
    internal mutating func cancelMinimize() {
        lastCancelOrder = windowRequestOrder()
        if activation == .minimize {
            activation = .none
        }
    }

    public var isEmpty: Bool {
        window == .none
            && position == nil
            && logicalPosition == nil
            && place == nil
            && activation == .none
            && !quit
            && !relaunch
            && dockIcon == nil
            && dockIconVisible == nil
            && colorScheme == nil
            && !urgent
            && !woken
            && hotActions.isEmpty
            && shares.isEmpty
            && updates.isEmpty
            && updateIfs.isEmpty
    }
}

/// Thread-safe shared command queue backing `AppHandle` (`rune::app::Shared<S>`).
public final class AppShared<State>: @unchecked Sendable {
    let deferredOverlays = DeferredOverlays()
    private let lock = NSLock()
    private weak var minimizedWindow: WindowHandle?

    func bindMinimizedWindow(_ window: WindowHandle) {
        lock.withLock { if !closed { minimizedWindow = window } }
    }

    var isMinimized: Bool? {
        let window: WindowHandle? = lock.withLock { closed ? nil : minimizedWindow }
        return window?.isMinimized
    }

    private var sharedWindowState: SharedState<State>?

    // Only the slot lookup crosses threads. The model itself is UI-thread
    // state. Owning the slot here also releases it with the app handle.
    func sharedWindowSlot(create: Bool) -> SharedState<State>? {
        lock.withLock {
            if sharedWindowState == nil && create { sharedWindowState = SharedState() }
            return sharedWindowState
        }
    }

    private var waker: Waker
    private var visibleFlag: Bool
    #if os(Windows) || os(Linux)
    private var lastHiddenAt: UInt64?
    internal var reopenHiddenAt: UInt64? { lock.withLock { lastHiddenAt } }
    #endif
    private var errorMessage: String?
    private var lossLatch: GpuLossLatch?
    private var lossNotice: GpuLossWakeGuard?

    var gpuLossLatch: GpuLossLatch? { lock.withLock { lossLatch } }

    /// App handles already handed to setup code share this slot. A weak
    /// publication hook lets the latch outlive a host without retaining it.
    func setGpuLossPolicy(_ policy: GpuLossPolicy) {
        let replaced = lock.withLock { () -> GpuLossWakeGuard? in
            guard (lossLatch != nil) != (policy == .terminal) else { return nil }
            let old = lossNotice
            if policy == .terminal {
                let latch = GpuLossLatch()
                lossNotice = latch.addWakeGuard { [weak self] reason in self?.setWindowError(reason) }
                lossLatch = latch
            } else {
                lossNotice = nil
                lossLatch = nil
            }
            return old
        }
        replaced?.cancel()
    }
    private var pending = AppDrainedRequests<State>()
    private var closed = false
    var isClosed: Bool { lock.withLock { closed } }

    /// A browser canvas may be waiting on fonts or a device, without a frame
    /// available to drain its application queue. Observe shutdown in place.
    var hasPendingClose: Bool {
        lock.withLock { closed || pending.quit || pending.relaunch || pending.window == .close }
    }

    /// A released host cannot accept work. Preserve the last window error
    /// and release user captures only after unlocking, including the waker.
    func closeHost() {
        lock.lock()
        guard !closed else { lock.unlock(); return }
        closed = true
        visibleFlag = false
        let old = (pending, waker)
        let slot = sharedWindowState
        pending = AppDrainedRequests<State>()
        waker = Waker()
        lock.unlock()
        slot?.closeHandleOpens()
        deferredOverlays.close()
        withExtendedLifetime(old) {}
    }

    func queueSharedWindow(_ spec: SharedWindowSpec<State>, handle: WindowHandle) {
        lock.lock()
        guard !closed else {
            lock.unlock()
            handle.markClosed("parent window is closed")
            return
        }
        let slot = sharedWindowState ?? SharedState<State>()
        sharedWindowState = slot
        slot.queueOpen(spec, handle: handle)
        let current = waker
        lock.unlock()
        current.wake()
    }
    public let shortcuts = ShortcutHub<State>()
    internal let menuState = AppMenuState<State>()

    public init(waker: Waker = Waker(), isVisible: Bool = false) {
        self.waker = waker
        self.visibleFlag = isVisible
    }

    /// Includes state updates enqueued since the last frame's drain, before
    /// they have had a chance to dirty the runtime.
    internal var headlessPending: Bool {
        lock.lock()
        defer { lock.unlock() }
        return !closed && !pending.isEmpty
    }

    public func setWaker(_ newWaker: Waker) {
        lock.lock()
        guard !closed else { lock.unlock(); return }
        waker = newWaker
        let shouldWake = !pending.isEmpty || deferredOverlays.hasPending
        lock.unlock()
        if shouldWake {
            newWaker.wake()
        }
    }

    /// Installs the event loop waker and wakes immediately (`Shared::connect`).
    public func connect(_ newWaker: Waker) {
        lock.lock()
        guard !closed else { lock.unlock(); return }
        waker = newWaker
        lock.unlock()
        newWaker.wake()
    }

    public var isVisible: Bool {
        lock.lock()
        defer { lock.unlock() }
        return visibleFlag
    }

    public func setVisible(_ visible: Bool) {
        lock.lock()
        guard !closed else { lock.unlock(); return }
        #if os(Windows) || os(Linux)
        if visibleFlag && !visible { lastHiddenAt = DesktopReopen.stamp() }
        #endif
        visibleFlag = visible
        lock.unlock()
    }

    public var windowError: String? {
        lock.lock()
        defer { lock.unlock() }
        return errorMessage
    }

    public func setWindowError(_ error: String?) {
        lock.lock()
        guard !closed else { lock.unlock(); return }
        errorMessage = error
        lock.unlock()
    }

    public func wake() {
        lock.lock()
        guard !closed else { lock.unlock(); return }
        let w = waker
        lock.unlock()
        w.wake()
    }

    public func requestOpen() {
        mutateAndWake { req in
            req.window = .open
            req.openToken = nil
            req.cancelMinimize()
        }
    }

    public func requestShow() {
        mutateAndWake { req in
            if req.window != .open {
                req.window = .show
            }
        }
    }

    public func requestHide() {
        mutateAndWake { req in
            req.window = .hide
            req.openToken = nil
            req.cancelMinimize()
        }
    }

    public func requestFocus() {
        mutateAndWake { req in
            req.cancelMinimize()
            switch req.activation {
            case .none, .minimize:
                req.activation = .focus
            case .focus, .activate:
                break
            }
        }
    }

    public func requestActivate(_ token: String? = nil) {
        mutateAndWake { req in
            req.cancelMinimize()
            if let token {
                // An explicit activation token belongs to this particular open
                // request. Keep any independently queued focus request intact.
                req.window = .open
                req.openToken = token.isEmpty ? nil : token
            } else {
                req.activation = .activate
            }
        }
    }

    /// Initial visible creation may consume the token from an explicit
    /// activate without draining unrelated placement, update or quit work.
    func takeActivationToken() -> String? {
        lock.withLock {
            guard pending.window == .open, let token = pending.openToken, !token.isEmpty else { return nil }
            pending.window = .none
            pending.openToken = nil
            return token
        }
    }

    public func requestPosition(_ point: Vec2) {
        mutateAndWake { req in
            req.position = point
            req.logicalPosition = nil
            req.place = nil
        }
    }

    public func requestLogicalPosition(_ point: (Double, Double)) {
        mutateAndWake { req in
            req.logicalPosition = point
            req.position = nil
            req.place = nil
        }
    }

    public func requestPlace(_ place: PlaceRequest) {
        mutateAndWake { req in
            req.place = place
            req.position = nil
            req.logicalPosition = nil
        }
    }

    public func requestClose() {
        mutateAndWake { req in
            req.window = .close
            req.openToken = nil
            req.cancelMinimize()
        }
    }

    public func requestMinimize() {
        mutateAndWake { req in
            req.activation = .minimize
        }
    }

    public func requestQuit() {
        mutateAndWake { req in
            req.quit = true
        }
    }

    public func requestRelaunch() {
        mutateAndWake { req in
            req.relaunch = true
            req.quit = true
        }
    }

    public func requestDockIcon(_ icon: AppIcon) {
        mutateAndWake { req in
            req.dockIcon = icon
        }
    }

    public func requestDockIconVisible(_ visible: Bool) {
        mutateAndWake { req in
            req.dockIconVisible = visible
        }
    }

    public func requestColorScheme(_ scheme: ColorScheme) {
        mutateAndWake { req in
            req.colorScheme = scheme
        }
    }

    /// Consume the pre-launch appearance without draining window requests or
    /// updates that still need a live runtime.
    func takeColorScheme() -> ColorScheme? {
        lock.withLock {
            defer { pending.colorScheme = nil }
            return pending.colorScheme
        }
    }

    internal func wakeApp() {
        mutateAndWake { $0.woken = true }
    }

    /// Setup receives a producer waker. Preserve the host callback even
    /// before the first native window is installed in the shared queue.
    internal func setupWaker(_ host: Waker) -> Waker {
        Waker { [weak self] in
            if let self {
                let open = self.lock.withLock {
                    guard !self.closed else { return false }
                    self.pending.woken = true
                    return true
                }
                guard open else { return }
            }
            host.wake()
        }
    }

    public func wakeUrgent() {
        mutateAndWake { req in
            req.woken = true
            req.urgent = true
        }
    }

    public func enqueueUrgentUpdate(_ update: @escaping (_ state: inout State, _ tx: inout Tx) -> Void) {
        // Tie admission to the transaction that actually applies the change.
        // An update enqueued during this drain belongs to the following one.
        enqueueUpdate { state, tx in
            update(&state, &tx)
            tx.requestUrgentFrame()
        }
    }

    public func enqueueUpdate(_ update: @escaping (_ state: inout State, _ tx: inout Tx) -> Void) {
        mutateAndWake { req in
            req.updates.append(update)
            req.orderedUpdates.append { s, tx in
                update(&s, &tx)
                return true
            }
        }
    }

    public func enqueueUpdateIf(_ updateIf: @escaping (_ state: inout State, _ tx: inout Tx) -> Bool) {
        mutateAndWake { req in
            req.updateIfs.append(updateIf)
            req.orderedUpdates.append(updateIf)
        }
    }

    internal func pushShare(_ content: SharedContent) {
        guard !content.isEmpty else { return }
        mutateAndWake { $0.shares.append(content) }
    }

    internal func takeShares() -> [SharedContent] {
        lock.withLock {
            let shares = pending.shares
            pending.shares.removeAll(keepingCapacity: true)
            return shares
        }
    }

    public func enqueueHotAction(_ action: @escaping (Runtime<State>, Double) -> Void) {
        mutateAndWake { req in
            req.urgent = true
            req.hotActions.append(action)
        }
    }

    /// Queues an `update` without waking the loop (`Shared::queue_update`).
    internal func queueUpdateWithoutWake(_ update: @escaping (_ state: inout State, _ tx: inout Tx) -> Void) {
        lock.lock()
        guard !closed else { lock.unlock(); return }
        pending.updates.append(update)
        pending.orderedUpdates.append { s, tx in
            update(&s, &tx)
            return true
        }
        lock.unlock()
    }

    /// Queues a conditional `updateIf` without waking the loop (`Shared::queue_update`).
    internal func queueUpdateIfWithoutWake(_ updateIf: @escaping (_ state: inout State, _ tx: inout Tx) -> Bool) {
        lock.lock()
        guard !closed else { lock.unlock(); return }
        pending.updateIfs.append(updateIf)
        pending.orderedUpdates.append(updateIf)
        lock.unlock()
    }

    /// A browser can receive state updates before there is a drawable. Leave
    /// any window and quit requests for the host's first lifecycle drain.
    internal func takeStartupUpdates() -> [(inout State, inout Tx) -> Bool] {
        lock.withLock {
            let updates = pending.orderedUpdates
            pending.orderedUpdates.removeAll()
            pending.updates.removeAll()
            pending.updateIfs.removeAll()
            return updates
        }
    }

    /// A hidden window may receive an open request before it has a runtime.
    /// Take its shell requests now and preserve updates until the state exists.
    internal func takeUnstartedWindowRequests() -> AppDrainedRequests<State> {
        lock.withLock {
            var requests = pending
            pending = AppDrainedRequests<State>()
            swap(&requests.updates, &pending.updates)
            swap(&requests.updateIfs, &pending.updateIfs)
            swap(&requests.orderedUpdates, &pending.orderedUpdates)
            swap(&requests.hotActions, &pending.hotActions)
            swap(&requests.shares, &pending.shares)
            return requests
        }
    }

    /// Takes all coalesced requests atomically without holding the lock across user callbacks (`Shared::take`).
    public func take() -> AppDrainedRequests<State> {
        drain()
    }

    /// Atomically takes and clears any pending `place` request (`Shared::take_place`).
    public func takePlace() -> PlaceRequest? {
        lock.lock()
        defer { lock.unlock() }
        let out = pending.place
        pending.place = nil
        return out
    }

    /// Takes all coalesced requests atomically without holding the lock across user callbacks.
    public func drain() -> AppDrainedRequests<State> {
        lock.lock()
        let out = pending
        pending = AppDrainedRequests<State>()
        lock.unlock()
        return out
    }

    /// Executes queued state updates FIRST without holding the lock, then drains the coalesced
    /// window/activation/quit requests so any `open()`/`close()`/`quit()` issued inside an
    /// `update` returns in the very same drain (`Shared::drain` + `Shared::drain_window` in `app/requests.rs`).
    @discardableResult
    public func applyStateUpdates(
        to runtime: Runtime<State>,
        at now: Double,
        afterUpdate: ((Bool) -> Void)? = nil
    ) -> AppDrainedRequests<State> {
        #if !os(WASI)
        if deferredOverlays.hasWork && !runtime.browserOwnsOverlays && !runtime.headlessPoolOwnsOverlays {
            deferredOverlays.drain(runtime.urlOpener.headless ? .headless : .desktop, runtime: runtime, at: now)
        }
        #endif
        lock.lock()
        let updates = pending.updates
        let updateIfs = pending.updateIfs
        let orderedUpdates = pending.orderedUpdates
        let hotActions = pending.hotActions
        pending.updates.removeAll(keepingCapacity: true)
        pending.updateIfs.removeAll(keepingCapacity: true)
        pending.orderedUpdates.removeAll(keepingCapacity: true)
        pending.hotActions.removeAll(keepingCapacity: true)
        lock.unlock()

        for hotAction in hotActions {
            hotAction(runtime, now)
        }

        var changedByUpdates = false
        var batchMinimizeOrder: UInt64 = 0
        for fn in orderedUpdates {
            let (changed, minOrder) = runtime.updateIfOrdered(at: now, fn)
            if let minOrder, minOrder > batchMinimizeOrder {
                batchMinimizeOrder = minOrder
            }
            changedByUpdates = changedByUpdates || changed || minOrder != nil
            afterUpdate?(changed)
        }

        // Updates queued before this turn run first. Shares received by
        // those updates still belong to this drain and can issue requests.
        let shares = takeShares()
        if let hook = runtime.onShare {
            for content in shares {
                let (changed, order) = runtime.updateIfOrdered(at: now) { state, tx in
                    hook(&state, content, &tx)
                    return true
                }
                if let order { batchMinimizeOrder = max(batchMinimizeOrder, order) }
                changedByUpdates = changedByUpdates || changed || order != nil
                afterUpdate?(changed)
            }
        }

        lock.lock()
        var out = pending
        out.updates = updates
        out.shares = shares
        out.updateIfs = updateIfs
        out.orderedUpdates = orderedUpdates
        out.hotDidDrain = !hotActions.isEmpty
        out.changedByUpdates = changedByUpdates
        pending.lastCancelOrder = 0
        pending.window = .none
        pending.openToken = nil
        pending.position = nil
        pending.logicalPosition = nil
        pending.place = nil
        pending.activation = .none
        pending.quit = false
        pending.relaunch = false
        pending.dockIcon = nil
        pending.dockIconVisible = nil
        pending.colorScheme = nil
        pending.woken = false
        pending.urgent = false
        pending.hotDidDrain = false
        lock.unlock()

        if let scheme = out.colorScheme {
            setAppColorSchemeState(scheme)
            runtime.dirtyCaptionForSchemeChange()
        }
        if batchMinimizeOrder > out.lastCancelOrder {
            _ = runtime.minimizeStep(.asked)
        }
        return out
    }

    /// A failed keep-running startup waits for an explicit new request.
    /// Retain queued model updates until a runtime is available to apply them.
    func takeCreationRetry() -> WindowCreationRetry {
        lock.withLock {
            if closed || pending.quit { return .quit }
            guard pending.window == .open || pending.window == .show ||
                  pending.activation == .focus || pending.activation == .activate else { return .wait }
            pending.window = .none
            pending.activation = .none
            return .retry
        }
    }

    private func mutateAndWake(_ body: (inout AppDrainedRequests<State>) -> Void) {
        lock.lock()
        guard !closed else { lock.unlock(); return }
        body(&pending)
        let w = waker
        lock.unlock()
        w.wake()
    }
}

/// Thread-safe handle to a running `App` (`rune::AppHandle<S>`).
public final class AppHandle<State>: @unchecked Sendable {
    public let shared: AppShared<State>

    public init(shared: AppShared<State> = AppShared<State>()) {
        self.shared = shared
    }

    public func wake() { shared.wakeApp() }
    public func wakeUrgent() { shared.wakeUrgent() }
    public func open() { shared.requestOpen() }
    public func show() { shared.requestShow() }
    public func hide() { shared.requestHide() }
    public func focus() { shared.requestFocus() }
    public func setPosition(_ point: Vec2) { shared.requestPosition(point) }
    public func setLogicalPosition(_ point: (Double, Double)) { shared.requestLogicalPosition(point) }
    public func place(_ request: PlaceRequest) { shared.requestPlace(request) }
    public func place(_ display: DisplayTarget, placement: OverlayPlacement) {
        shared.requestPlace(PlaceRequest(display: display, placement: placement))
    }
    public func activate() { shared.requestActivate() }
    public func activate(_ token: String) { shared.requestActivate(token) }
    public func close() { shared.requestClose() }
    public func minimize() { shared.requestMinimize() }
    public func quit() { shared.requestQuit() }
    public func relaunch() { shared.requestRelaunch() }
    public func setDockIcon(_ icon: AppIcon) { shared.requestDockIcon(icon) }
    /// Switch the running macOS app between regular and accessory policy.
    public func setDockIcon(_ visible: Bool) { shared.requestDockIconVisible(visible) }
    public func setDockIconVisible(_ visible: Bool) { shared.requestDockIconVisible(visible) }
    public func setColorScheme(_ scheme: ColorScheme) { shared.requestColorScheme(scheme) }

    public var isVisible: Bool { shared.isVisible }

    /// The backing desktop window's current minimized state, or nil while
    /// hidden, closed, uncreated or running on an unsupported backend.
    public var isMinimized: Bool? { shared.isMinimized }
    public var windowError: String? { shared.windowError }

    public func update(_ body: @escaping (_ state: inout State, _ tx: inout Tx) -> Void) {
        shared.enqueueUpdate(body)
    }

    public func updateUrgent(_ body: @escaping (_ state: inout State, _ tx: inout Tx) -> Void) {
        shared.enqueueUrgentUpdate(body)
    }

    public func updateIf(_ body: @escaping (_ state: inout State, _ tx: inout Tx) -> Bool) {
        shared.enqueueUpdateIf(body)
    }

    /// Hot-swaps the running app's view closure (and optional hooks) from any thread.
    public func hotSwap(
        view: Runtime<State>.ViewFn? = nil,
        globalOnKey: Runtime<State>.KeyHandlerFn?? = nil,
        onKeyCapture: Runtime<State>.KeyHandlerFn?? = nil,
        onKeyUpCapture: Runtime<State>.KeyHandlerFn?? = nil,
        poll: Runtime<State>.PollFn?? = nil,
        options: HotSwapOptions = HotSwapOptions()
    ) {
        shared.enqueueHotAction { runtime, now in
            runtime.hotSwap(
                view: view,
                globalOnKey: globalOnKey,
                onKeyCapture: onKeyCapture,
                onKeyUpCapture: onKeyUpCapture,
                poll: poll,
                options: options,
                at: now
            )
        }
    }

    /// Updates the live runtime theme (`cx.theme()`) from any thread.
    public func setTheme(_ theme: JsonTheme?, animateColors spring: Spring? = nil) {
        shared.enqueueHotAction { runtime, now in
            runtime.setTheme(theme, animateColors: spring, at: now)
        }
    }

    /// Shows or clears the non-destructive hot-reload status/error overlay from any thread.
    public func setHotOverlay(_ status: HotOverlayStatus, onRetry: (() -> Void)? = nil) {
        shared.enqueueHotAction { runtime, now in
            runtime.setHotOverlayStatus(status, onRetry: onRetry, at: now)
        }
    }

    /// Applies a registered `App.scene(...)` preset live without restarting.
    public func applyScene(_ name: String) {
        shared.enqueueHotAction { runtime, now in
            _ = runtime.applyScene(name, at: now)
        }
    }

    /// Applies a selective `HotResetMask` from any thread.
    public func hotReset(_ mask: HotResetMask) {
        shared.enqueueHotAction { runtime, now in
            runtime.hotReset(mask, at: now)
        }
    }

    /// Captures a `RuntimeUISnapshot` on the UI thread and delivers it to `completion`.
    public func captureUISnapshot(_ completion: @escaping @Sendable (RuntimeUISnapshot) -> Void) {
        shared.enqueueHotAction { runtime, _ in
            completion(runtime.captureUISnapshot())
        }
    }

    /// Restores a previously captured `RuntimeUISnapshot` on the UI thread.
    public func restoreUISnapshot(_ snapshot: RuntimeUISnapshot) {
        shared.enqueueHotAction { runtime, now in
            runtime.restoreUISnapshot(snapshot, at: now)
        }
    }

    /// Registers a global shortcut while the app is running (`AppHandle::register_shortcut`).
    @discardableResult
    public func registerShortcut(
        _ shortcut: ParsedShortcut,
        _ handler: @escaping @Sendable (_ state: inout State, _ tx: inout Tx) -> Void
    ) -> Result<UInt32, ShortcutError> {
        shared.shortcuts.register(shortcut, handler: handler)
    }

    /// Unregisters a previously registered global shortcut (`AppHandle::unregister_shortcut`).
    @discardableResult
    public func unregisterShortcut(_ id: UInt32) -> Result<Void, ShortcutError> {
        shared.shortcuts.unregister(id)
    }

    /// Returns the name of the owner holding `shortcut` in this process or OS (`AppHandle::shortcut_owner`).
    public func shortcutOwner(_ shortcut: ParsedShortcut) -> String? {
        shared.shortcuts.owner(of: shortcut)
    }

    /// Takes errors recorded while registering startup `App.globalShortcut` declarations (`AppHandle::take_shortcut_errors`).
    public func takeShortcutErrors() -> [ShortcutError] {
        shared.shortcuts.takeErrors()
    }

    /// Request a URL scheme on this app's next UI turn. Passing `headless: true`
    /// preserves the immediate standalone recorder used by Swift tooling.
    public func registerUrlScheme(_ scheme: String, headless: Bool = false) -> RegisterUrlScheme {
        if headless { return UrlSchemeRegistry.register(scheme: scheme, headless: true) }
        let reply = RegisterUrlScheme(scheme: scheme)
        switch UrlSchemeRegistry.validateScheme(scheme) {
        case .failure(let error): reply.resolve(.failure(error))
        case .success(let normalized):
            let request = PendingUrlScheme(normalized, reply: reply)
            updateIf { _, tx in
                tx.runtimeActions[PendingUrlScheme.key] = request
                return false
            }
        }
        return reply
    }

    /// App-attributed GPU warmup (`AppHandle::warm_gpu_with`, `#2350`).
    /// No-op on macOS/iOS/web; runs `prepare` when GPU warmup is active and not latched lost.
    public func warmGpuWith(prepare: @escaping @Sendable () -> Void) {
        warmGpuWith([]) { _ in prepare() }
    }
}

// MARK: - Multi-Window Specs (window/spec.rs)

/// Strongly-typed window specification (`rune::WindowSpec<S>`).
/// Named `AppWindowSpec` to coexist cleanly with `DesktopIntegration.WindowSpec`.
public struct AppWindowSpec<State> {
    internal var headlessOverlay: HeadlessOverlay<State>?
    internal var headlessAttachments: (() -> [AnyWindowSpec])?
    // Repeated requests from one pending desktop spec can focus the same
    // window. An independently constructed spec still owns its own handle.
    internal var pendingOpenIdentity = PendingWindowIdentity()
    internal var browserConfig = WebAppConfig()
    internal var webRedrawKey: ((State) -> Int)?
    internal var browserHasOverlays = false
    internal var browserHasPlayground = false
    public var key: String
    public var appSpec: AppSpec<State>
    public var options: WindowOptions
    public var macosWindow: MacWindowOptions
    public var windowsWindow: WindowsWindowOptions = .default
    public var chrome: Chrome
    public var titlebar: Titlebar?
    public var openAs: OpenAs
    public var openInactive: Bool
    public var inactive: Bool {
        get { openInactive }
        set { openInactive = newValue }
    }
    public var keepRunning: Bool
    public var releasesGpuWhenClosed = false
    public var onCreated: ((WindowHandle) -> Void)?
    public var onWindow: ((WindowHandle) -> Void)? = nil
    public var onWindowReleased: ((WindowHandle) -> Void)? = nil
    public var onReady: ((WindowHandle) -> Void)?
    public var onOpenFailed: ((inout State, String, inout Tx) -> Void)?
    public var onClose: ((inout State, inout Tx) -> Bool)?
    public var onQuit: ((inout State, inout Tx) -> Void)?
    public var onQuitRequest: ((inout State, inout Tx) -> QuitResponse)? = nil
    var onQuitCleanupHook: QuitCleanupHook<State>?
    var keepVisibleDuringQuitCleanupEnabled = false
    public var onQuitRequestWithReason: ((inout State, QuitReason, inout Tx) -> QuitResponse)? = nil
    public var onCloseRequest: ((inout State, inout Tx) -> CloseResponse)? = nil
    public var onPower: ((inout State, PowerEvent, inout Tx) -> Void)? = nil
    public var onClipboardChange: ((inout State, inout Tx) -> Void)?
    var serviceHandlers = ServiceHandlers<State>()
    public var onActiveTrim: ((inout State, inout Tx) -> Bool)?
    public var onRest: ((inout State, inout Tx) -> Bool)?
    public var onMemoryWarning: ((inout State, inout Tx) -> Bool)?
    public var inWindowPopupMenusEnabled = false
    public var onPopupMenu: ((inout State, PopupMenuRequest, inout Tx) -> Void)? = nil
    public var onFieldMenu: ((inout State, FieldMenuRequest, inout Tx) -> Void)? = nil
    public var onOpenFiles: ((inout State, [URL], inout Tx) -> Void)? = nil
    /// `WindowSpec::transient_for` / `WindowSpec::modal` (upstream 5c98fb07e).
    public var transient: TransientSpec = TransientSpec()
    public var onWindowGeometry: ((WindowGeometry) -> Void)? = nil
    public var onWindowGeometryUpdate: ((inout State, WindowGeometry, inout Tx) -> Bool)? = nil
    public var onPlacement: ((inout State, WindowPlacement, inout Tx) -> Bool)? = nil
    public var placementConfig: AppWindowPlacementConfig = AppWindowPlacementConfig()
    public var logicalPositionValue: (Double, Double)? {
        get { placementConfig.logicalPosition }
        set { placementConfig.logicalPosition = newValue }
    }
    public var initialPlacement: WindowPlacement? {
        get { placementConfig.initialPlacement }
        set { placementConfig.initialPlacement = newValue }
    }
    public var isCentered: Bool {
        get { placementConfig.centered }
        set { placementConfig.centered = newValue }
    }
    /// Resolved initial window creation placement (`WindowCreationPlacement`, `#3055`).
    public var creationPlacement: WindowCreationPlacement {
        var resolved = placementConfig
        resolved.physicalPosition = options.position
        return resolved.creationPlacement
    }
    public var excludeFromCaptureValue: Bool? = nil
    public var keepAwakeValue: Bool = false
    public internal(set) var flashWaitValue: Duration?
    public var resizeAnchorValue: ResizeAnchor {
        get { options.resizeAnchor }
        set { options.resizeAnchor = newValue }
    }
    public var onFramePresented: ((FramePresented) -> Void)? = nil
    public var onFrameStage: ((FrameStageEvent) -> Void)? = nil
    public var onFrameStageGate: FrameGate?
    public var onFrameObservationGate: FrameGate?
    public var onFrameObservation: ((FrameObservation) -> Void)?
    public var onFrameLanded: ((inout State, FrameLanded, inout Tx) -> Void)?
    public var devStateHooks: DevStateHooks<State>?
    public var ambientFpsValue: Float?
    public var unfocusedFpsValue: Float?
    public var resizeEdgesValue: ResizeEdges = .auto
    public var onWindowKey: ((WindowKeyEvent) -> Void)? = nil
    public var onWindowFocus: ((WindowFocusEvent) -> Void)? = nil
    public var onWindowEvent: WindowEventHandler<State>?
    public var pointerMap: PointerMap<State>?
    internal var initialKeymap: Keymap?
    public var onEdrHeadroom: EdrHeadroomHandler<State>?
    public var onGpuFallback: ((GpuFallback) -> Void)? = nil
    public var onReopen: ((inout State, Bool, inout Tx) -> Bool)?
    public var onShareHook: IncomingShareHandler<State>?
    public var onOpenUrl: ((inout State, String, inout Tx) -> Void)?
    internal var savedStateHooks = SavedStateHooks<State>()
    public var onFrameEncoded: ((FrameEncoded) -> Void)?
    public var onFrameDrawn: ((Runtime<State>) -> Void)?
    public var windowless: Bool
    public var fitContentHeight: Bool
    public var mediaKeys: Bool = false
    public var vsync: Bool = true
    public var appId: String? = nil
    public var gpuMemoryPolicy: GpuMemoryPolicy = .default
    public var gpuLossPolicy: GpuLossPolicy = .default
    public var prewarmEffects: PrewarmEffects = .none
    public internal(set) var prewarmShaderSpecs: [ShaderSpec] = []
    public var cpuFirst: CpuFirst = .default
    public var resizeSync: ResizeSync = .default
    public var keyboardDispatch: KeyboardDispatch = .default
    public var pointerDispatch: PointerDispatch = .default
    public var colorScheme: ColorScheme = .default
    public var windowBackdrop: WindowBackdrop = .default
    public var wideColor: Bool = false
    public var wideColorBlend: WideColorBlend = .linear
    public var wideColorDepth: WideColorDepth = .float16
    public var systemChrome = SystemChrome()
    public var frameLatency: UInt32?
    public var textDisplayPolicy: TextDisplayPolicy = .default
    public var maxNativeMaterials: Int = 4
    public var trimHeapAtRest: Bool = HeapTrimSettings.platformDefault
    public var trimCHeapAtRest: Bool = false
    public var menuItems: [NativeMenuItem<State>]
    public var appShared: AppShared<State>?
    public var childWindows: [AnyWindowSpec]
    public var args: [String]?
    internal var configureRuntime: ((AnyObject) -> Void)?
    internal var compositor: AnyCompositor<State>?
    internal var frameDrawnUpdate: ((inout State, FrameEncoded, inout Tx) -> Void)?
    #if canImport(Metal)
    /// App-owned GPU set by `withGpu(_:)` (`WindowSpec::with_gpu`, `e698c68d8`).
    public var externalGpu: ExternalGpu? = nil
    #endif
    private let runAction: (@MainActor ([String]?) throws -> Void)?
    // Keep options that live on the application builder across mapApp,
    // including when a window is mounted in a browser or headless host.
    internal var desktopBuilder: App<State>?

    public init(
        app: App<State>,
        key: String? = nil,
        options: WindowOptions? = nil,
        macosWindow: MacWindowOptions? = nil,
        openInactive: Bool? = nil,
        onCreated: ((WindowHandle) -> Void)? = nil
    ) {
        self.key = key ?? app.title
        if app.hasAttachedOverlays {
            self.headlessAttachments = {
                app.buildAttachedOverlays(target: .headlessPool).compactMap { $0.headlessWindowSpec() }
            }
        }
        self.desktopBuilder = app
        self.appSpec = app.intoSpec()
        var resolvedOptions = options?.inheritingWindowConstraints(from: app.windowOptionsValue) ?? app.windowOptionsValue
        if app.isWindowless && options == nil {
            resolvedOptions.visible = false
        }
        self.options = resolvedOptions
        self.appSpec.inspectInputDenied = resolvedOptions.inspectDenyInput
        self.macosWindow = macosWindow ?? app.macosWindowValue
        self.windowsWindow = app.windowsWindowValue
        self.chrome = app.chromeStyle
        self.titlebar = app.customTitlebar
        self.openAs = app.openAs
        self.openInactive = openInactive ?? app.isOpenInactive
        self.keepRunning = app.keepsRunning || app.isWindowless
        self.releasesGpuWhenClosed = app.releasesGpuWhenClosed
        self.onCreated = onCreated
        self.onWindow = app.onWindowHook
        self.onWindowReleased = app.onWindowReleasedHook
        self.onReady = app.onReadyHook
        self.onOpenFailed = app.onOpenFailedHook
        self.onClose = app.onCloseHook
        self.onQuit = app.onQuitHook
        self.onQuitRequest = app.onQuitRequestHook
        self.onQuitRequestWithReason = app.onQuitRequestWithReasonHook
        self.onQuitCleanupHook = app.onQuitCleanupHook
        self.keepVisibleDuringQuitCleanupEnabled = app.keepVisibleDuringQuitCleanupEnabled
        self.onCloseRequest = app.onCloseRequestHook
        self.onPower = app.onPowerHook
        self.onClipboardChange = app.onClipboardChangeHook
        self.serviceHandlers = app.serviceHandlers
        self.onActiveTrim = app.onActiveTrimHook
        self.onRest = app.onRestHook
        self.onMemoryWarning = app.onMemoryWarningHook
        self.inWindowPopupMenusEnabled = app.inWindowPopupMenusEnabled
        self.onPopupMenu = app.onPopupMenuHook
        self.onFieldMenu = app.onFieldMenuHook
        self.onOpenFiles = app.onOpenFilesHook
        self.transient = app.transientSpec
        self.onWindowGeometry = app.onWindowGeometryHook
        self.onWindowGeometryUpdate = app.onWindowGeometryUpdateHook
        self.onPlacement = app.onPlacementHook
        var resolvedPlacement = app.placementConfig
        if let options {
            resolvedPlacement.physicalPosition = options.position
            resolvedPlacement.overrideFromOptions(position: options.position)
        } else {
            resolvedPlacement.physicalPosition = resolvedOptions.position
        }
        self.placementConfig = resolvedPlacement
        self.excludeFromCaptureValue = app.excludeFromCaptureValue
        self.keepAwakeValue = app.keepAwakeValue
        self.flashWaitValue = app.flashWaitValue
        self.onFramePresented = app.onFramePresentedHook
        self.onFrameStage = app.onFrameStageHook
        self.onFrameStageGate = app.onFrameStageGate
        self.onFrameObservationGate = app.onFrameObservationGate
        self.onFrameObservation = app.onFrameObservationHook
        self.onFrameLanded = app.onFrameLandedHook
        self.devStateHooks = app.devStateHooks
        self.ambientFpsValue = app.ambientFpsValue
        self.unfocusedFpsValue = app.unfocusedFpsValue
        self.resizeEdgesValue = app.resizeEdgesValue
        self.onWindowKey = app.onWindowKeyHook
        self.onWindowFocus = app.onWindowFocusHook
        self.onWindowEvent = app.onWindowEventHook
        self.pointerMap = app.pointerMapHook
        self.initialKeymap = app.initialKeymap
        self.onEdrHeadroom = app.onEdrHeadroomHook
        self.onGpuFallback = app.onGpuFallbackHook
        self.onReopen = app.onReopenHook
        self.onShareHook = app.onShareHook
        self.onOpenUrl = app.onOpenUrlHook
        self.savedStateHooks = app.savedStateHooks
        self.savedStateHooks.rebind(key ?? app.title)
        self.onFrameEncoded = app.onFrameEncodedHook
        self.onFrameDrawn = app.onFrameInspectHook
        self.compositor = app.compositorValue
        self.frameDrawnUpdate = app.onFrameDrawnHook
        #if canImport(Metal)
        self.externalGpu = app.externalGpuValue
        #endif
        self.browserConfig = app.webAppConfig
        self.webRedrawKey = app.webRedrawKey
        self.browserHasOverlays = app.hasAttachedOverlays
        self.browserHasPlayground = app.playgroundHost != nil
        self.windowless = app.isWindowless
        self.fitContentHeight = app.isFitContentHeight
        self.mediaKeys = app.mediaKeysEnabled
        self.vsync = app.vsyncEnabled
        self.appId = app.appIdValue
        self.gpuMemoryPolicy = app.gpuMemoryPolicyValue
        self.gpuLossPolicy = app.gpuLossPolicyValue
        self.prewarmEffects = app.prewarmEffectsValue
        self.prewarmShaderSpecs = app.prewarmShaderSpecs
        self.cpuFirst = app.cpuFirstMode
        self.resizeSync = app.resizeSyncMode
        self.keyboardDispatch = app.keyboardDispatchMode
        self.pointerDispatch = app.pointerDispatchMode
        self.colorScheme = app.colorSchemeValue
        self.windowBackdrop = app.windowBackdropValue
        self.wideColor = app.wideColorEnabled
        self.wideColorBlend = app.wideColorBlendValue
        self.wideColorDepth = app.wideColorDepthValue
        self.systemChrome = app.systemChromeValue
        self.frameLatency = app.frameLatencyValue
        self.textDisplayPolicy = app.textDisplayPolicyValue
        self.maxNativeMaterials = app.maxNativeMaterialsValue
        self.trimHeapAtRest = app.trimHeapAtRestEnabled
        self.trimCHeapAtRest = app.trimCHeapAtRestEnabled
        self.menuItems = app.menuItems
        self.appShared = app.sharedHandle.shared
        self.childWindows = app.childWindows
        self.args = app.runOptions.arguments
        let capturedApp = app
        self.configureRuntime = { rtObj in
            guard let rt = rtObj as? Runtime<State> else { return }
            AppRuntimeConfigurer.configure(app: capturedApp, into: rt)
        }
        nonisolated(unsafe) let localApp = app
        self.runAction = { arguments in
            try localApp.run(arguments: arguments)
        }
    }

    public init(key: String, app: AppSpec<State>) {
        self.key = key
        self.maxNativeMaterials = clampMaxNativeMaterials(app.maxNativeMaterials)
        self.frameLatency = app.frameLatency
        self.gpuLossPolicy = app.gpuLossPolicy
        self.wideColor = app.wideColor
        self.wideColorBlend = app.wideColorBlend
        self.wideColorDepth = app.wideColorDepth
        self.systemChrome = app.systemChrome
        self.colorScheme = app.colorScheme
        self.desktopBuilder = nil
        self.appSpec = app
        self.ambientFpsValue = app.ambientFpsValue
        self.unfocusedFpsValue = app.unfocusedFpsValue
        self.onRest = app.onRest
        self.onActiveTrim = app.onActiveTrim
        self.options = .default.inspectDenyInput(app.inspectInputDenied)
        self.macosWindow = MacWindowOptions()
        self.chrome = .default
        self.titlebar = nil
        self.openAs = .normal
        self.openInactive = false
        self.keepRunning = false
        self.onCreated = nil
        self.onReady = nil
        self.onQuit = nil
        self.onReopen = nil
        self.onOpenUrl = nil
        self.savedStateHooks.rebind(key)
        self.onFrameEncoded = nil
        self.onFrameDrawn = nil
        self.windowless = false
        self.fitContentHeight = false
        self.menuItems = []
        self.appShared = AppShared<State>()
        self.childWindows = []
        self.args = nil
        self.configureRuntime = nil
        self.runAction = nil
    }

    public var appHandle: AppHandle<State> {
        AppHandle(shared: appShared ?? AppShared<State>())
    }

    public static func fromApp(_ app: App<State>, key: String? = nil) -> AppWindowSpec<State> {
        AppWindowSpec(app: app, key: key)
    }

    public static func fromApp(_ key: String, _ app: App<State>) -> AppWindowSpec<State> {
        AppWindowSpec(app: app, key: key)
    }

    public func args(_ arguments: [String]) -> AppWindowSpec<State> {
        var copy = self
        copy.args = arguments
        return copy
    }

    /// Resolves this window's CLI args: explicit per-window args never inspect `inherited`.
    public func resolveArgs(inherited: () -> ToolingArgs = { ToolingArgs() }) -> ToolingArgs {
        RuneMultiWindow.windowArgs(explicit: args, inherited: inherited)
    }

    public func options(_ options: WindowOptions) -> AppWindowSpec<State> {
        var copy = self
        copy.options = options.inheritingWindowConstraints(from: self.options)
        copy.appSpec.inspectInputDenied = copy.options.inspectDenyInput
        copy.macosWindow = MacWindowOptions()
        copy.windowsWindow = .default
        copy.placementConfig.physicalPosition = options.position
        copy.placementConfig.overrideFromOptions(position: options.position)
        #if os(Windows) || os(Linux) || os(macOS)
        if var builder = copy.desktopBuilder {
            builder.windowOptionsValue = copy.options
            builder.macosWindowValue = MacWindowOptions()
            builder.windowsWindowValue = .default
            builder.placementConfig = copy.placementConfig
            copy.desktopBuilder = builder
        }
        #endif
        return copy
    }

    @_disfavoredOverload
    public func options(_ options: ConfiguredWindowOptions) -> AppWindowSpec<State> {
        configuredOptions(options)
    }

    public func configuredOptions(_ options: ConfiguredWindowOptions) -> AppWindowSpec<State> {
        var copy = self
        copy.options = options.options.inheritingWindowConstraints(from: self.options)
        copy.appSpec.inspectInputDenied = copy.options.inspectDenyInput
        copy.macosWindow = options.native
        copy.windowsWindow = options.windows
        copy.transient.merge(from: options.transient)
        if let edges = options.resizeEdgesOverride { copy.resizeEdgesValue = edges }
        copy.placementConfig.physicalPosition = options.options.position
        copy.placementConfig.overrideFromOptions(position: options.options.position)
        #if os(Windows) || os(Linux) || os(macOS)
        if var builder = copy.desktopBuilder {
            builder.windowOptionsValue = copy.options
            builder.macosWindowValue = options.native
            builder.windowsWindowValue = options.windows
            builder.transientSpec.merge(from: options.transient)
            builder.resizeEdgesValue = copy.resizeEdgesValue
            builder.placementConfig = copy.placementConfig
            copy.desktopBuilder = builder
        }
        #endif
        return copy
    }

    public func macosWindow(_ options: MacWindowOptions) -> AppWindowSpec<State> {
        var copy = self
        copy.macosWindow = options
        #if os(Windows) || os(Linux) || os(macOS)
        copy.desktopBuilder?.macosWindowValue = options
        #endif
        return copy
    }

    public func resizeSync(_ mode: ResizeSync) -> AppWindowSpec<State> {
        var copy = self
        copy.resizeSync = mode
        #if os(Windows) || os(Linux) || os(macOS)
        copy.desktopBuilder?.resizeSyncMode = mode
        #endif
        return copy
    }

    public func windowsWindow(_ options: WindowsWindowOptions) -> AppWindowSpec<State> {
        var copy = self
        copy.windowsWindow = options
        #if os(Windows) || os(Linux) || os(macOS)
        copy.desktopBuilder?.windowsWindowValue = options
        #endif
        return copy
    }

    public func onWindow(_ body: @escaping (WindowHandle) -> Void) -> AppWindowSpec<State> {
        var copy = self
        copy.onWindow = body
        return copy
    }

    public func onWindowReleased(_ body: @escaping (WindowHandle) -> Void) -> AppWindowSpec<State> {
        var copy = self
        copy.onWindowReleased = body
        return copy
    }

    public func chrome(_ chrome: Chrome) -> AppWindowSpec<State> {
        var copy = self
        copy.chrome = chrome
        return copy
    }

    public func titlebar(_ titlebar: Titlebar) -> AppWindowSpec<State> {
        var copy = self
        copy.titlebar = titlebar
        return copy
    }

    public func openInactive(_ on: Bool = true) -> AppWindowSpec<State> {
        var copy = self
        copy.openInactive = on
        return copy
    }

    public func inactive(_ on: Bool = true) -> AppWindowSpec<State> {
        openInactive(on)
    }

    public func maximized(_ on: Bool) -> AppWindowSpec<State> {
        var copy = self
        copy.openAs = copy.openAs.maximized(on)
        return copy
    }

    public func fullScreen(_ on: Bool) -> AppWindowSpec<State> {
        var copy = self
        copy.openAs = copy.openAs.fullScreen(on)
        return copy
    }

    public func keepRunning(_ on: Bool = true) -> AppWindowSpec<State> {
        var copy = self
        copy.keepRunning = on
        return copy
    }

    /// Give back graphics resources when an explicitly hidden window
    /// stays alive. Its state is retained for the next show.
    public func releaseGpuWhenClosed(_ on: Bool = true) -> Self {
        var copy = self
        copy.releasesGpuWhenClosed = on
        return copy
    }

    public func onCreated(_ body: @escaping (WindowHandle) -> Void) -> AppWindowSpec<State> {
        var copy = self
        copy.onCreated = body
        return copy
    }

    public func onReady(_ body: @escaping (WindowHandle) -> Void) -> AppWindowSpec<State> {
        var copy = self
        copy.onReady = body
        return copy
    }

    public func onQuit(_ body: @escaping (inout State, inout Tx) -> Void) -> AppWindowSpec<State> {
        var copy = self
        copy.onQuit = body
        return copy
    }

    public func onReopen(_ body: @escaping (inout State, Bool, inout Tx) -> Bool) -> AppWindowSpec<State> {
        var copy = self
        copy.onReopen = body
        return copy
    }

    public func onOpenUrl(_ body: @escaping (inout State, String, inout Tx) -> Void) -> AppWindowSpec<State> {
        var copy = self
        copy.onOpenUrl = body
        return copy
    }

    public func onFrameEncoded(_ body: @escaping (FrameEncoded) -> Void) -> AppWindowSpec<State> {
        var copy = self
        copy.onFrameEncoded = body
        return copy
    }

    public func onFrameDrawn(_ body: @escaping (Runtime<State>) -> Void) -> AppWindowSpec<State> {
        var copy = self
        copy.onFrameDrawn = body
        return copy
    }

    public func onCloseRequest(_ body: @escaping (inout State, inout Tx) -> CloseResponse) -> AppWindowSpec<State> {
        var copy = self; copy.onCloseRequest = body; return copy
    }

    public func onQuitRequest(_ body: @escaping (inout State, inout Tx) -> QuitResponse) -> AppWindowSpec<State> {
        var copy = self; copy.onQuitRequest = body; copy.onQuitRequestWithReason = nil; return copy
    }

    /// Like `onQuitRequest`, passing the synchronously captured `QuitReason` (`WindowSpec::on_quit_request_with_reason`, `#2926`).
    public func onQuitRequestWithReason(_ body: @escaping (inout State, QuitReason, inout Tx) -> QuitResponse) -> AppWindowSpec<State> {
        var copy = self; copy.onQuitRequestWithReason = body; copy.onQuitRequest = nil; return copy
    }

    internal var effectiveOnQuitRequest: ((inout State, QuitReason, inout Tx) -> QuitResponse)? {
        if let withReason = onQuitRequestWithReason { return withReason }
        if let simple = onQuitRequest { return { state, _, tx in simple(&state, &tx) } }
        return nil
    }

    public func onPower(_ body: @escaping (inout State, PowerEvent, inout Tx) -> Void) -> AppWindowSpec<State> {
        var copy = self; copy.onPower = body; return copy
    }

    public func onPopupMenu(_ body: @escaping (inout State, PopupMenuRequest, inout Tx) -> Void) -> AppWindowSpec<State> {
        var copy = self; copy.onPopupMenu = body; return copy
    }

    public func onFieldMenu(_ body: @escaping (inout State, FieldMenuRequest, inout Tx) -> Void) -> AppWindowSpec<State> {
        var copy = self; copy.onFieldMenu = body; return copy
    }

    public func onOpenFiles(_ body: @escaping (inout State, [URL], inout Tx) -> Void) -> AppWindowSpec<State> {
        var copy = self; copy.onOpenFiles = body; return copy
    }

    public func onWindowGeometry(_ body: @escaping (WindowGeometry) -> Void) -> AppWindowSpec<State> {
        var copy = self; copy.onWindowGeometry = body; return copy
    }

    public func onWindowGeometry(_ body: @escaping (inout State, WindowGeometry, inout Tx) -> Bool) -> AppWindowSpec<State> {
        var copy = self
        copy.onWindowGeometryUpdate = body
        return copy
    }

    public func onPlacement(_ body: @escaping (inout State, WindowPlacement, inout Tx) -> Bool) -> AppWindowSpec<State> {
        var copy = self; copy.onPlacement = body; return copy
    }

    public func logicalPosition(_ position: (Double, Double)) -> AppWindowSpec<State> {
        var copy = self
        copy.options.position = nil
        copy.placementConfig.setLogicalPosition(position)
        #if os(Windows) || os(Linux) || os(macOS)
        if let builder = copy.desktopBuilder {
            copy.desktopBuilder = builder.logicalPosition(position)
        }
        #endif
        return copy
    }

    /// Opens this window centered on its screen without an initial jump, like `App.centered()`
    /// (`WindowSpec::centered`, `#3055`).
    public func centered() -> AppWindowSpec<State> {
        var copy = self
        copy.options.position = nil
        copy.placementConfig.setCentered()
        #if os(Windows) || os(Linux) || os(macOS)
        if let builder = copy.desktopBuilder {
            copy.desktopBuilder = builder.centered()
        }
        #endif
        return copy
    }

    public func windowPlacement(_ placement: WindowPlacement) -> AppWindowSpec<State> {
        var copy = self
        copy.options.position = nil
        let size = placement.restore?.1 ?? placement.contentSize
        if size.0 > 0 && size.1 > 0 {
            copy.options.physicalSize = nil
        }
        copy.placementConfig.physicalPosition = nil
        copy.placementConfig.setWindowPlacement(placement)
        copy.openAs = OpenAs.normal.maximized(placement.maximized).fullScreen(placement.fullScreen)
        #if os(Windows) || os(Linux) || os(macOS)
        if let builder = copy.desktopBuilder {
            copy.desktopBuilder = builder.windowPlacement(placement)
        }
        #endif
        return copy
    }

    public func resizeAnchor(_ anchor: ResizeAnchor) -> AppWindowSpec<State> {
        var copy = self
        copy.resizeAnchorValue = anchor
        copy.desktopBuilder?.resizeAnchorValue = anchor
        return copy
    }

    public func excludeFromCapture(_ exclude: Bool) -> AppWindowSpec<State> {
        var copy = self
        copy.excludeFromCaptureValue = exclude
        #if os(Windows) || os(Linux) || os(macOS)
        copy.desktopBuilder?.excludeFromCaptureValue = exclude
        #endif
        return copy
    }

    public func onFramePresented(_ body: @escaping (FramePresented) -> Void) -> AppWindowSpec<State> {
        var copy = self; copy.onFramePresented = body; return copy
    }

    public func onFrameStage(_ body: @escaping (FrameStageEvent) -> Void) -> AppWindowSpec<State> {
        var copy = self
        copy.onFrameStage = body
        copy.onFrameStageGate = nil
        return copy
    }

    /// Emit stage callbacks only for turns beginning with the gate enabled.
    public func onFrameStageWhen(_ gate: FrameGate, _ body: @escaping (FrameStageEvent) -> Void) -> Self {
        var copy = self
        copy.onFrameStage = body
        copy.onFrameStageGate = gate
        return copy
    }

    public func onFrameObservationWhen(_ gate: FrameGate, _ body: @escaping (FrameObservation) -> Void) -> Self {
        var copy = self
        copy.onFrameObservation = body
        copy.onFrameObservationGate = gate
        return copy
    }

    public func onFrameLanded(_ body: @escaping (inout State, FrameLanded, inout Tx) -> Void) -> Self {
        var copy = self
        copy.onFrameLanded = body
        return copy
    }

    public func ambientFps(_ fps: Float) -> Self {
        var copy = self
        copy.ambientFpsValue = fps
        return copy
    }

    public func unfocusedFps(_ fps: Float) -> Self {
        var copy = self
        copy.unfocusedFpsValue = fps
        return copy
    }

    public func onWindowKey(_ body: @escaping (WindowKeyEvent) -> Void) -> AppWindowSpec<State> {
        var copy = self; copy.onWindowKey = body; return copy
    }

    public func onWindowEvent(_ body: @escaping WindowEventHandler<State>) -> Self {
        var copy = self
        copy.onWindowEvent = body
        return copy
    }

    /// Convert logical window points to view coordinates for pointer, wheel,
    /// and touch input. Return nil outside the presented surface. The map
    /// replaces the normal zoom conversion for positions, not wheel deltas.
    public func mapPointer(_ transform: @escaping PointerMap<State>) -> Self {
        var copy = self
        copy.pointerMap = transform
        return copy
    }

    /// Runs on a headroom change immediately before the next native frame.
    public func onEdrHeadroom(_ body: @escaping EdrHeadroomHandler<State>) -> Self {
        var copy = self
        copy.onEdrHeadroom = body
        return copy
    }

    public func onWindowFocus(_ body: @escaping (WindowFocusEvent) -> Void) -> AppWindowSpec<State> {
        var copy = self; copy.onWindowFocus = body; return copy
    }

    public func onGpuFallback(_ body: @escaping (GpuFallback) -> Void) -> AppWindowSpec<State> {
        var copy = self; copy.onGpuFallback = body; return copy
    }

    public func mediaKeys(_ enabled: Bool = true) -> AppWindowSpec<State> {
        var copy = self; copy.mediaKeys = enabled; return copy
    }

    public func vsync(_ enabled: Bool) -> AppWindowSpec<State> {
        var copy = self; copy.vsync = enabled; return copy
    }

    public func appId(_ id: String) -> AppWindowSpec<State> {
        var copy = self; copy.appId = normalizeAppId(id); return copy
    }

    public func colorScheme(_ scheme: ColorScheme) -> AppWindowSpec<State> {
        var copy = self; copy.colorScheme = scheme; copy.options.colorScheme = scheme; return copy
    }

    public func windowBackdrop(_ backdrop: WindowBackdrop) -> AppWindowSpec<State> {
        var copy = self; copy.windowBackdrop = backdrop; copy.options.windowBackdrop = backdrop; return copy
    }

    public func wideColor(_ enabled: Bool) -> AppWindowSpec<State> {
        var copy = self; copy.wideColor = enabled; return copy
    }

    public func gpuLossPolicy(_ policy: GpuLossPolicy) -> AppWindowSpec<State> {
        var copy = self
        copy.gpuLossPolicy = policy
        copy.appSpec.gpuLossPolicy = policy
        copy.appShared?.setGpuLossPolicy(policy)
        return copy
    }

    public func maxNativeMaterials(_ count: Int) -> AppWindowSpec<State> {
        var copy = self
        copy.maxNativeMaterials = clampMaxNativeMaterials(count)
        copy.appSpec.maxNativeMaterials = copy.maxNativeMaterials
        return copy
    }

    public func wideColorBlend(_ blend: WideColorBlend) -> AppWindowSpec<State> {
        var copy = self; copy.wideColorBlend = blend; return copy
    }

    public func frameLatency(_ frames: UInt32) -> AppWindowSpec<State> {
        var copy = self; copy.frameLatency = min(2, max(1, frames)); return copy
    }

    public func textDisplayPolicy(_ policy: TextDisplayPolicy) -> AppWindowSpec<State> {
        var copy = self; copy.textDisplayPolicy = policy; return copy
    }

    public func aspectRatio(_ width: Float, _ height: Float) -> AppWindowSpec<State> {
        var copy = self
        copy.options.aspectRatio = sanitizeAspectRatio((width, height))
        return copy
    }

    public func maxSize(_ width: Float, _ height: Float) -> AppWindowSpec<State> {
        var copy = self
        copy.options.maxSize = Vec2(width, height)
        return copy
    }

    public func fitContentHeight(_ on: Bool = true) -> AppWindowSpec<State> {
        var copy = self; copy.fitContentHeight = on; return copy
    }

    public func trimHeapAtRest(_ enabled: Bool) -> AppWindowSpec<State> {
        var copy = self; copy.trimHeapAtRest = enabled; return copy
    }

    public func trimCHeapAtRest(_ enabled: Bool) -> AppWindowSpec<State> {
        var copy = self; copy.trimCHeapAtRest = enabled; return copy
    }

    public func window<Child>(_ spec: AppWindowSpec<Child>) -> (AppWindowSpec<State>, WindowHandle) {
        let handle = WindowHandle(key: spec.key)
        var copy = self
        var child = spec
        child.key = spec.key
        child.keepRunning = true
        copy.childWindows.append(AnyWindowSpec.secondary(child, handle: handle))
        return (copy, handle)
    }

    public func boxed() -> AnyWindowSpec {
        if let runAction {
            return AnyWindowSpec(self, handle: WindowHandle(key: key), secondary: false, runner: runAction)
        }
        return AnyWindowSpec(self, handle: nil, secondary: false)
    }
}

/// Type-erased window specification returned by `App.window(_:)` or `AppWindowSpec.boxed()` (`rune::AnyWindowSpec`).
public struct AnyWindowSpec {
    public var key: String
    public var title: String
    public var size: Vec2
    public var dark: Bool?
    public let handle: WindowHandle
    public let secondary: Bool
    private var childWindows: [AnyWindowSpec]
    let serviceMessages: [String]
    internal let nativeHostEntry: NativeHostedWindowEntry?
    private let runner: @MainActor ([String]?) throws -> Void

    public init(
        title: String,
        size: Vec2 = Vec2(800, 600),
        dark: Bool? = nil,
        runner: @escaping @MainActor ([String]?) throws -> Void
    ) {
        self.key = title
        self.title = title
        self.size = size
        self.dark = dark
        self.handle = WindowHandle(key: title)
        self.secondary = false
        self.childWindows = []
        self.nativeHostEntry = nil
        self.serviceMessages = []
        self.runner = runner
    }

    public init<State>(
        _ spec: AppWindowSpec<State>,
        handle: WindowHandle? = nil,
        secondary: Bool = false,
        runner: (@MainActor ([String]?) throws -> Void)? = nil
    ) {
        let h = handle ?? WindowHandle(key: spec.key)
        let entry = TypedHostedWindowEntry(spec: spec, handle: h, secondary: secondary)
        self.key = spec.key
        self.title = spec.appSpec.title
        self.size = spec.appSpec.size
        self.dark = spec.appSpec.dark
        self.handle = h
        self.secondary = secondary
        self.childWindows = spec.childWindows
        self.nativeHostEntry = entry
        self.serviceMessages = spec.serviceMessages
        nonisolated(unsafe) let capturedEntry = entry
        self.runner = runner ?? { arguments in
            let parsed = arguments.map { ToolingArgs.parse($0) } ?? ToolingArgs.parse()
            _ = try capturedEntry.runHeadless(args: parsed)
        }
    }

    public static func secondary<State>(
        _ spec: AppWindowSpec<State>,
        handle: WindowHandle
    ) -> AnyWindowSpec {
        AnyWindowSpec(spec, handle: handle, secondary: true)
    }

    public func makeHostEntry() -> HostedWindowEntry {
        requireNativeHostEntry()
    }

    /// A user-provided runner has no window metadata. Treat it as a visible
    /// launch, just as we would an ordinary window with default options.
    var opensAtLaunch: Bool {
        nativeHostEntry?.opensAtLaunch != false || childWindows.contains { $0.opensAtLaunch }
    }

    internal func requireNativeHostEntry() -> NativeHostedWindowEntry {
        guard let nativeHostEntry else {
            preconditionFailure("AnyWindowSpec created without an AppWindowSpec has no HostedWindowEntry")
        }
        return nativeHostEntry
    }

    public mutating func takeChildWindows() -> [AnyWindowSpec] {
        let children = childWindows
        childWindows.removeAll()
        return children
    }

    @MainActor
    public func run(arguments: [String]? = nil) throws {
        try runner(arguments)
    }
}

// MARK: - Declarative App Builder (app.rs)

/// Full declarative application builder matching `rune::App<S>` (`crates/rune/src/app.rs`).
/// Preserves full compatibility with `AppSpec<State>` while exposing `AppHandle`, lifecycle hooks,
/// `poll(t)` / `setup(Waker)`, window options, compositor attachment, and `srgbBlend = true` default.
public struct App<State> {
    internal var webRedrawKey: ((State) -> Int)?
    public var title: String
    public var size: Vec2
    public var minSize: Vec2?
    public var dark: Bool?
    public var makeState: () -> State
    /// A custom app initializer runs once per launch. Playground scenes continue
    /// to use the original specification's factory for each fresh staged state.
    internal var needsStateFactory = false
    internal var playgroundStateFactory: (() -> State)?
    public var view: (State, inout Cx<State>) -> El<State>
    var sceneRegistry = SceneRegistry<State>()
    /// Swift dictionary view of the named presets. Use `scene(_:_:)` and
    /// `sceneOrder` for names with distinct but canonically equivalent UTF-8.
    public var scenes: [String: (inout State, inout Tx) -> Void] {
        get { sceneRegistry.dictionary }
        set { sceneRegistry.dictionary = newValue }
    }
    public var sceneOrder: [String] {
        get { sceneRegistry.order }
        set { sceneRegistry.order = newValue }
    }

    public var srgbBlendEnabled: Bool = true
    public var fontSmoothingMode: FontSmoothing = .systemDefault
    public var textDisplayPolicyValue: TextDisplayPolicy = .default
    public var displayRenderingInfoValue: DisplayRenderingInfo? = nil
    /// Full-size content under the native controls. Use `.chrome(.standard)` for a titled window.
    public var chromeStyle: Chrome = .default
    public var customTitlebar: Titlebar? = nil
    public var windowOptionsValue: WindowOptions = WindowOptions()
    var inspectSocketEndpoint: String?
    public var macosWindowValue: MacWindowOptions = MacWindowOptions()
    public var isFitContentHeight: Bool = false
    public var isFloatOnOpen: Bool = false
    public var isOpenInactive: Bool = false
    public var openAs: OpenAs = .normal
    public var sendsModifierKeys: Bool = false
    public var tabVisitsControlsEnabled: Bool = false
    public var runOptions: RunOptions = RunOptions()
    public var isWindowless: Bool = false
    public var keepsRunning: Bool = false
    public var releasesGpuWhenClosed: Bool = false
    public var gpuBackendPreference: GpuBackend = .auto
    public var gpuMemoryPolicyValue: GpuMemoryPolicy = .default
    public var gpuLossPolicyValue: GpuLossPolicy = .default
    public var prewarmEffectsValue: PrewarmEffects = .none
    public internal(set) var prewarmShaderSpecs: [ShaderSpec] = []
    public var cpuFirstMode: CpuFirst = .default
    public var resizeSyncMode: ResizeSync = .default
    public var keyboardDispatchMode: KeyboardDispatch = .default
    public var pointerDispatchMode: PointerDispatch = .default
    public var colorSchemeValue: ColorScheme = .default
    public var windowBackdropValue: WindowBackdrop = .default
    public var windowsWindowValue: WindowsWindowOptions = .default
    /// Interior resize bands in Wayland `DecorationMode::Server` (`App::resize_edges`, `28d905ac6`).
    public var resizeEdgesValue: ResizeEdges = .auto
    public var appIdValue: String? = nil
    public var emojiFamilyName: String? = nil
    public var maxNativeMaterialsValue: Int = 4
    public var wideColorEnabled: Bool = false
    public var wideColorBlendValue: WideColorBlend = .linear
    public var wideColorDepthValue: WideColorDepth = .float16
    public var systemChromeValue = SystemChrome()
    public var vsyncEnabled: Bool = true
    public var mediaKeysEnabled: Bool = false
    public var wheelGlideEnabled: Bool = true
    public var wheelCurveSetting: WheelCurve = .chromium
    public var wheelLinePoints: Float? = nil
    public var trackpadMomentumEnabled: Bool? = nil
    /// Validated `App.testIdAttribute` name, default `"data-testid"` (`RuntimeConfig::test_id_attribute`, 320e59160).
    public var testIdAttributeName: String = "data-testid"
    internal var strictKeysOverride: Bool?
    public var revealFpsValue: Float? = nil
    public var ambientFpsValue: Float? = nil
    public var unfocusedFpsValue: Float? = nil
    public var frameLatencyValue: UInt32? = nil
    public var trimHeapAtRestEnabled: Bool = HeapTrimSettings.platformDefault
    public var trimCHeapAtRestEnabled: Bool = false
    public var contentAspectRatioValue: (Float, Float)? {
        get { sanitizeAspectRatio(windowOptionsValue.aspectRatio) }
        set { windowOptionsValue.aspectRatio = sanitizeAspectRatio(newValue) }
    }
    public var layoutSeedValue: LayoutSeed? = nil
    public var layoutSeedSaver: ((LayoutSeed) -> Void)? = nil
    public var settleReadyHook: (() -> Bool)? = nil
    internal var settleStateHook: ((State) -> Bool)?
    internal var settleTimeout: Double?
    internal var frameSinkHook: (any FrameSink)? = nil
    internal var gpuFrameSinkHook: (any GpuFrameSink)? = nil
    internal var specFileDrop: ((inout State, [URL], inout Tx) -> Void)?
    internal var specFileDropPhase: ((inout State, FileDropPhase, inout Tx) -> Void)?
    public var isAccessory: Bool = false
    public var usesStandardMenus: Bool = false

    public var fontData: [Data] = []
    internal var scriptFallbackMap: ScriptFallbackMap = [:]
    internal var lazyPUAFontBatches: [[Data]] = []
    public var fontFamilies: [String] = []
    public internal(set) var familyFeatureDefaults: FamilyFeatureMap = [:]
    public var hotStateCodecValue: HotStateCodec<State>? = nil
    public var menuItems: [NativeMenuItem<State>] = []
    private enum AttachedOverlay {
        case spec(OverlaySpec<State>, (OverlayHandle<State>) -> Void)
        case configured(prewarm: Bool, (HostedOverlayTarget, GpuLossLatch?, OverlayDefaults) -> any HostedOverlay)
    }
    private var attachedOverlays: [AttachedOverlay] = []
    var hasAttachedOverlays: Bool { !attachedOverlays.isEmpty }
    /// Reading launch policy must never create an overlay, start its state
    /// factory, or deliver a receiver before the enclosing app is attached.
    var prewarmsAttachedOverlay: Bool {
        attachedOverlays.contains {
            switch $0 {
            case let .spec(spec, _): spec.options.prewarm
            case let .configured(prewarm, _): prewarm
            }
        }
    }
    var opensAtLaunch: Bool {
        (!isWindowless && windowOptionsValue.visible) || prewarmsAttachedOverlay ||
            childWindows.contains { $0.opensAtLaunch }
    }
    var hasPendingHeadlessOverlays: Bool {
        hasAttachedOverlays || sharedHandle.shared.deferredOverlays.hasPending
    }
    public var overlayReceivers: [(OverlaySpec<State>, (OverlayHandle<State>) -> Void)] {
        get { attachedOverlays.compactMap { if case let .spec(spec, receive) = $0 { (spec, receive) } else { nil } } }
        set {
            var incoming = newValue[...]
            attachedOverlays = attachedOverlays.compactMap { attachment in
                guard case .spec = attachment else { return attachment }
                return incoming.popFirst().map { .spec($0.0, $0.1) }
            }
            attachedOverlays.append(contentsOf: incoming.map { .spec($0.0, $0.1) })
        }
    }
    public var windowFactory: ((String) -> AnyWindowSpec?)? = nil
    public var childWindows: [AnyWindowSpec] = []
    public var compositorValue: AnyCompositor<State>? = nil
    #if canImport(Metal)
    /// App-owned GPU set by `withGpu(_:)` (`App::with_gpu`, `e698c68d8`).
    public var externalGpuValue: ExternalGpu? = nil
    #endif
    public var playgroundHost: PlaygroundHost<State>? = nil

    public var setupHook: ((Waker) -> Void)? = nil
    public var setupStateHook: ((inout State, Waker) -> Void)? = nil

    internal var nativeStateSetup: ((inout State, Waker) -> Void)? {
        guard let setupStateHook else { return nil }
        let shared = sharedHandle.shared
        return { state, wake in setupStateHook(&state, shared.setupWaker(wake)) }
    }

    internal var nativeSetup: ((Waker) -> Void)? {
        guard let setupHook else { return nil }
        let shared = sharedHandle.shared
        return { setupHook(shared.setupWaker($0)) }
    }

    public var pollHook: ((inout State, Double, inout Tx) -> Bool)? = nil
    public var onKeyHook: ((inout State, KeyEvent, inout Tx) -> Bool)? = nil
    public var onKeyCaptureHook: ((inout State, KeyEvent, inout Tx) -> Bool)? = nil
    public var onKeyUpCaptureHook: ((inout State, KeyEvent, inout Tx) -> Bool)? = nil
    public var onFocusHook: ((inout State, Bool, inout Tx) -> Void)? = nil
    public var onModifiersHook: ((inout State, Mods, inout Tx) -> Void)? = nil
    public var onVisibilityHook: ((inout State, Bool, inout Tx) -> Void)? = nil
    public var onNetworkChangeHook: NetworkChangeHandler<State>?
    public var onClockChangeHook: ClockChangeHandler<State>?
    public var onURLChangeHook: UrlChangeHandler<State>?
    internal var confirmLeaveEnabled = false
    public var onBackGestureHook: BackGestureHandler<State>?
    public var onMagicTapHook: MagicTapHandler<State>?
    /// `App.onFileDrag` (`App::on_file_drag`, upstream 08dee131e).
    public var onFileDragHook: ((inout State, Bool, inout Tx) -> Void)? = nil
    public var onRestHook: ((inout State, inout Tx) -> Bool)? = nil
    public var onClipboardChangeHook: ((inout State, inout Tx) -> Void)? = nil
    public var onRemoteNotificationTokenHook: ((inout State, RemoteNotificationToken, inout Tx) -> Void)?
    public var onRemoteNotificationHook: ((inout State, String, RemoteNotificationCompletion, inout Tx) -> Void)?
    var serviceHandlers = ServiceHandlers<State>()
    public var onActiveTrimHook: ((inout State, inout Tx) -> Bool)? = nil
    /// `App::on_memory_warning` (`e130c780c`): runs on a platform memory warning after Rune trims caches.
    public var onMemoryWarningHook: ((inout State, inout Tx) -> Bool)? = nil
    /// `App::recover_panics` / `recover_panics_with` / `on_panic` (builders in `PanicRecovery.swift`).
    public var panicRecoveryConfig = PanicRecoveryConfig<State>()
    public var onImeHook: ((inout State, Ime, inout Tx) -> Bool)? = nil
    public var onCloseHook: ((inout State, inout Tx) -> Bool)? = nil
    public var onCloseRequestHook: ((inout State, inout Tx) -> CloseResponse)? = nil
    public var onQuitHook: ((inout State, inout Tx) -> Void)? = nil
    public var onQuitRequestHook: ((inout State, inout Tx) -> QuitResponse)? = nil
    var onQuitCleanupHook: QuitCleanupHook<State>?
    var keepVisibleDuringQuitCleanupEnabled = false
    public var onQuitRequestWithReasonHook: ((inout State, QuitReason, inout Tx) -> QuitResponse)? = nil
    public var onPowerHook: ((inout State, PowerEvent, inout Tx) -> Void)? = nil
    public var inWindowPopupMenusEnabled = false
    public var onPopupMenuHook: ((inout State, PopupMenuRequest, inout Tx) -> Void)? = nil
    public var onFieldMenuHook: ((inout State, FieldMenuRequest, inout Tx) -> Void)? = nil
    public var onOpenFilesHook: ((inout State, [URL], inout Tx) -> Void)? = nil
    /// `App::on_open_args`: raw args + caller cwd of every secondary launch (upstream 239089f70).
    public var onOpenArgsHook: ((inout State, LaunchArgs, inout Tx) -> Void)? = nil
    /// `App::single_instance_dbus`: whether Linux serves `org.freedesktop.Application` (default on).
    public var singleInstanceDbusEnabled: Bool = true
    public var onDisplayCloseHook: (() -> Void)? = nil
    public var onDisplaysHook: ((inout State, [DisplayEvent], inout Tx) -> Void)? = nil
    public var onWindowGeometryHook: ((WindowGeometry) -> Void)? = nil
    public var onWindowGeometryUpdateHook: ((inout State, WindowGeometry, inout Tx) -> Bool)? = nil
    public var onPlacementHook: ((inout State, WindowPlacement, inout Tx) -> Bool)? = nil
    public var placementConfig: AppWindowPlacementConfig = AppWindowPlacementConfig()
    public var logicalPositionValue: (Double, Double)? {
        get { placementConfig.logicalPosition }
        set { placementConfig.logicalPosition = newValue }
    }
    public var initialPlacementValue: WindowPlacement? {
        get { placementConfig.initialPlacement }
        set { placementConfig.initialPlacement = newValue }
    }
    public var isCentered: Bool {
        get { placementConfig.centered }
        set { placementConfig.centered = newValue }
    }
    /// Resolved initial window creation placement (`WindowCreationPlacement`, `#3055`).
    public var creationPlacement: WindowCreationPlacement {
        var resolved = placementConfig
        resolved.physicalPosition = windowOptionsValue.position
        return resolved.creationPlacement
    }
    public var excludeFromCaptureValue: Bool? = nil
    public var keepAwakeValue: Bool = false
    public internal(set) var flashWaitValue: Duration?
    public var resizeAnchorValue: ResizeAnchor {
        get { windowOptionsValue.resizeAnchor }
        set { windowOptionsValue.resizeAnchor = newValue }
    }
    public var onFramePresentedHook: ((FramePresented) -> Void)? = nil
    /// `App::transient_for` / `App::modal` (upstream 5c98fb07e).
    public var transientSpec: TransientSpec = TransientSpec()
    public var onFrameStageHook: ((FrameStageEvent) -> Void)? = nil
    public var onFrameStageGate: FrameGate?
    public var onFrameObservationGate: FrameGate?
    public var onFrameObservationHook: ((FrameObservation) -> Void)?
    public var onFrameLandedHook: ((inout State, FrameLanded, inout Tx) -> Void)?
    public var onWindowKeyHook: ((WindowKeyEvent) -> Void)? = nil
    public var onWindowFocusHook: ((WindowFocusEvent) -> Void)? = nil
    public var onWindowEventHook: WindowEventHandler<State>?
    public var pointerMapHook: PointerMap<State>?
    internal var initialKeymap: Keymap?
    public var onEdrHeadroomHook: EdrHeadroomHandler<State>?
    public var onGpuFallbackHook: ((GpuFallback) -> Void)? = nil
    public var turnScopeHook: ((inout State, (inout State) -> Void) -> Void)? = nil
    internal var turnHooks: WindowTurnHooks<State>?
    public var onReopenHook: ((inout State, Bool, inout Tx) -> Bool)? = nil
    /// `App::dev_state` save/restore hooks (`51014376e`); set via `devState(save:restore:)`.
    public var devStateHooks: DevStateHooks<State>? = nil
    internal var initialDevSnapshot: [UInt8]?
    public var onShareHook: IncomingShareHandler<State>?
    public var onOpenUrlHook: ((inout State, String, inout Tx) -> Void)? = nil
    internal var savedStateHooks = SavedStateHooks<State>()
    public var sameTabRouterHook: ((String) -> Bool)? = nil
    public var onWindowHook: ((WindowHandle) -> Void)? = nil
    public var onWindowReleasedHook: ((WindowHandle) -> Void)? = nil
    public var onReadyHook: ((WindowHandle) -> Void)? = nil
    public var onOpenFailedHook: ((inout State, String, inout Tx) -> Void)? = nil
    public var onFrameEncodedHook: ((FrameEncoded) -> Void)? = nil
    public var onFrameDrawnHook: ((inout State, FrameEncoded, inout Tx) -> Void)? = nil
    public var onFrameInspectHook: ((Runtime<State>) -> Void)? = nil
    public var devStatsReceiver: ((SurfaceStats) -> Void)? = nil
    internal var devStatsSummary: (() -> String)?
    public var globalShortcuts: [AppGlobalShortcutEntry<State>] = []
    public var allowUnmodifiedShortcutsEnabled: Bool = false
    public var webCanvasID: String?
    public var usesFullViewport = false
    public var isWebDocument: Bool = false
    public var isClickThroughEmpty: Bool = false
    public internal(set) var preservesHostFocus: Bool = false
    internal var onFocusExitHook: ((inout State, FocusExit, inout Tx) -> Void)?
    /// `App.webAutomation(_:)` (upstream efdfd97e1); builder in A11y/WebA11yTestId.swift.
    public var isWebAutomation: Bool = false
    public var fontURLStrings: [String] = []
    public var lateFontURLStrings: [String] = []
    internal var onDemandFonts: [LazyFont] = []

    public let sharedHandle: AppHandle<State>

    /// A spec created directly from an AppSpec already owns a handle which can have queued work.
    internal init(windowSpec spec: AppSpec<State>, shared: AppShared<State>?) {
        title = spec.title
        size = spec.size
        minSize = spec.minSize
        dark = spec.dark
        makeState = spec.makeState
        playgroundStateFactory = spec.playgroundStateFactory
        view = spec.view
        turnHooks = spec.turnHooks
        onClockChangeHook = spec.onClockChange
        ambientFpsValue = spec.ambientFpsValue
        unfocusedFpsValue = spec.unfocusedFpsValue
        onRestHook = spec.onRest
        onActiveTrimHook = spec.onActiveTrim
        sharedHandle = AppHandle(shared: shared ?? AppShared())
        inspectSocketEndpoint = spec.inspectSocketEndpoint
        windowOptionsValue.inspectDenyInput = spec.inspectInputDenied
        gpuLossPolicyValue = spec.gpuLossPolicy
        frameLatencyValue = spec.frameLatency
    }

    public init(
        title: String = "Rune",
        size: Vec2 = Vec2(800, 600),
        minSize: Vec2? = nil,
        dark: Bool? = nil,
        state: @autoclosure @escaping () -> State,
        view: @escaping (State, inout Cx<State>) -> El<State>
    ) {
        self.title = title
        self.size = size
        self.minSize = minSize
        self.dark = dark
        self.makeState = state
        self.view = view
        self.sharedHandle = AppHandle<State>()
        self.sharedHandle.shared.shortcuts.named(title)
        if let minSize {
            self.windowOptionsValue.minSize = minSize
        }
    }

    public init(
        _ title: String = "Rune",
        size: Vec2 = Vec2(800, 600),
        init makeState: @escaping () -> State,
        view: @escaping (State, inout Cx<State>) -> El<State>
    ) {
        self.title = title
        self.size = size
        self.minSize = nil
        self.dark = nil
        self.makeState = makeState
        self.view = view
        self.sharedHandle = AppHandle<State>()
        self.sharedHandle.shared.shortcuts.named(title)
    }

    public func handle() -> AppHandle<State> {
        sharedHandle
    }

    // MARK: - Builder Modifiers

    public func srgbBlend(_ enabled: Bool) -> App<State> {
        var copy = self
        copy.srgbBlendEnabled = enabled
        return copy
    }

    public func fontSmoothing(_ mode: FontSmoothing) -> App<State> {
        var copy = self
        copy.fontSmoothingMode = mode
        return copy
    }

    public func textDisplayPolicy(_ policy: TextDisplayPolicy) -> App<State> {
        var copy = self
        copy.textDisplayPolicyValue = policy
        return copy
    }

    public func displayRenderingInfo(_ info: DisplayRenderingInfo?) -> App<State> {
        var copy = self
        copy.displayRenderingInfoValue = info
        return copy
    }

    public func chrome(_ chrome: Chrome) -> App<State> {
        var copy = self
        copy.chromeStyle = chrome
        return copy
    }

    public func titlebar(_ titlebar: Titlebar) -> App<State> {
        var copy = self
        copy.customTitlebar = titlebar
        return copy
    }

    public func windowOptions(_ options: WindowOptions) -> App<State> {
        var copy = self
        copy.windowOptionsValue = options.inheritingWindowConstraints(from: windowOptionsValue)
        copy.macosWindowValue = MacWindowOptions()
        copy.windowsWindowValue = .default
        copy.placementConfig.physicalPosition = options.position
        copy.placementConfig.overrideFromOptions(position: options.position)
        if let minSize = options.minSize {
            copy.minSize = minSize
        }
        return copy
    }

    @_disfavoredOverload
    public func windowOptions(_ options: ConfiguredWindowOptions) -> App<State> {
        configuredOptions(options)
    }

    public func configuredOptions(_ options: ConfiguredWindowOptions) -> App<State> {
        var copy = self
        copy.windowOptionsValue = options.options.inheritingWindowConstraints(from: windowOptionsValue)
        copy.placementConfig.physicalPosition = options.options.position
        copy.placementConfig.overrideFromOptions(position: options.options.position)
        copy.macosWindowValue = options.native
        copy.windowsWindowValue = options.windows
        copy.transientSpec.merge(from: options.transient)
        if let edges = options.resizeEdgesOverride { copy.resizeEdgesValue = edges }
        if let minSize = options.options.minSize {
            copy.minSize = minSize
        }
        return copy
    }

    public func macosWindow(_ options: MacWindowOptions) -> App<State> {
        var copy = self
        copy.macosWindowValue = options
        return copy
    }

    public func fitContentHeight(_ on: Bool = true) -> App<State> {
        var copy = self
        copy.isFitContentHeight = on
        return copy
    }

    public func floatOnOpen(_ on: Bool = true) -> App<State> {
        var copy = self
        copy.isFloatOnOpen = on
        return copy
    }

    public func openInactive(_ on: Bool = true) -> App<State> {
        var copy = self
        copy.isOpenInactive = on
        return copy
    }

    public func maximized(_ on: Bool) -> App<State> {
        var copy = self
        copy.openAs = copy.openAs.maximized(on)
        return copy
    }

    public func fullScreen(_ on: Bool) -> App<State> {
        var copy = self
        copy.openAs = copy.openAs.fullScreen(on)
        return copy
    }

    public func modifierKeys(_ on: Bool = true) -> App<State> {
        var copy = self
        copy.sendsModifierKeys = on
        return copy
    }

    public func tabVisitsControls(_ on: Bool) -> App<State> {
        var copy = self
        copy.tabVisitsControlsEnabled = on
        return copy
    }

    public func dark(_ dark: Bool?) -> App<State> {
        var copy = self
        copy.dark = dark
        return copy
    }

    public func size(_ width: Float, _ height: Float) -> App<State> {
        var copy = self
        copy.size = Vec2(width, height)
        return copy
    }

    public func minSize(_ width: Float, _ height: Float) -> App<State> {
        var copy = self
        let v = Vec2(width, height)
        copy.minSize = v
        copy.windowOptionsValue.minSize = v
        return copy
    }

    public func initState(_ make: @escaping () -> State) -> App<State> {
        var copy = self
        // A spec made without an initializer has no independent reset
        // factory. Let the supplied closure also seed playground resets.
        copy.playgroundStateFactory = playgroundStateFactory ?? (needsStateFactory ? make : makeState)
        copy.needsStateFactory = false
        copy.makeState = make
        return copy
    }

    public func args(_ options: RunOptions) -> App<State> {
        var copy = self
        copy.runOptions = options
        return copy
    }

    public func args(_ arguments: [String]) -> App<State> {
        var copy = self
        copy.runOptions.arguments = arguments
        return copy
    }

    public func windowless(_ on: Bool = true) -> App<State> {
        var copy = self
        copy.isWindowless = on
        if on {
            copy.keepsRunning = true
        }
        return copy
    }

    public func keepRunning(_ on: Bool = true) -> App<State> {
        var copy = self
        copy.keepsRunning = on
        return copy
    }

    public func releaseGpuWhenClosed(_ on: Bool = true) -> App<State> {
        var copy = self
        copy.releasesGpuWhenClosed = on
        return copy
    }

    public func gpuBackend(_ backend: GpuBackend) -> App<State> {
        chooseGpuBackend(backend)
        var copy = self
        copy.gpuBackendPreference = backend
        return copy
    }

    public func accessory(_ on: Bool = true) -> App<State> {
        var copy = self
        copy.isAccessory = on
        return copy
    }

    public func standardMenus(_ on: Bool) -> App<State> {
        var copy = self
        copy.usesStandardMenus = on
        return copy
    }

    public func menuItem(_ item: NativeMenuItem<State>) -> App<State> {
        var copy = self
        copy.menuItems.append(item)
        return copy
    }

    public func overlay(
        _ spec: OverlaySpec<State>,
        receiver: @escaping (OverlayHandle<State>) -> Void
    ) -> App<State> {
        var copy = self
        copy.attachedOverlays.append(.spec(spec, receiver))
        return copy
    }

    public func overlay<Child>(_ spec: OverlaySpec<Child>, receiver: @escaping (OverlayHandle<Child>) -> Void) -> Self {
        overlay(ConfiguredOverlay(spec: spec), receiver: receiver)
    }

    public func overlay<Child>(_ spec: ConfiguredOverlay<Child>, receiver: @escaping (OverlayHandle<Child>) -> Void) -> Self {
        var copy = self
        copy.attachedOverlays.append(.configured(prewarm: spec.options.prewarm) { target, owner, defaults in
            var configured = spec
            defaults.inherit(&configured)
            let handle = OverlayHandle<Child>(pending: ())
            handle.connect(configured, to: target, gpuLossLatch: owner)
            receiver(handle)
            return handle
        })
        return copy
    }

    func createAttachedOverlays(inCanvas: Bool = false) -> [AnyObject] {
        buildAttachedOverlays(target: inCanvas ? .canvas : .desktop).map { $0 }
    }

    internal func buildAttachedOverlays(target: HostedOverlayTarget) -> [any HostedOverlay] {
        let owner = sharedHandle.shared.gpuLossLatch
        let defaults = OverlayDefaults(from: self)
        return attachedOverlays.map {
            switch $0 {
            case let .spec(spec, receive):
                var configured = ConfiguredOverlay(spec: spec)
                defaults.inherit(&configured)
                let handle = OverlayHandle<State>(pending: ())
                handle.connect(configured, to: target, gpuLossLatch: owner)
                receive(handle)
                return handle
            case let .configured(_, create): return create(target, owner, defaults)
            }
        }
    }

    public func window(_ factory: @escaping (String) -> AnyWindowSpec?) -> App<State> {
        var copy = self
        copy.windowFactory = factory
        return copy
    }

    /// Attaches a secondary typed-state window to this `App`, returning its `AppHandle` and `WindowHandle`
    /// so callers can update its state or request opening before running (`App::window`).
    public mutating func window<Child>(_ spec: AppWindowSpec<Child>) -> (AppHandle<Child>, WindowHandle) {
        let handle = WindowHandle(key: spec.key)
        var child = spec
        child.key = spec.key
        child.keepRunning = true
        let shared = child.appShared ?? AppShared<Child>()
        child.appShared = shared
        childWindows.append(AnyWindowSpec.secondary(child, handle: handle))
        return (AppHandle(shared: shared), handle)
    }

    public func setup(_ hook: @escaping (Waker) -> Void) -> App<State> {
        var copy = self
        copy.setupHook = hook
        copy.setupStateHook = nil
        return copy
    }

    /// Configure the initialized state after a dev restore and before the first view.
    public func setup(_ hook: @escaping (inout State, Waker) -> Void) -> App<State> {
        var copy = self
        copy.setupHook = nil
        copy.setupStateHook = hook
        return copy
    }

    public func poll(_ hook: @escaping (inout State, Double, inout Tx) -> Bool) -> App<State> {
        var copy = self
        copy.pollHook = hook
        return copy
    }

    public func onKey(_ hook: @escaping (inout State, KeyEvent, inout Tx) -> Bool) -> App<State> {
        var copy = self
        copy.onKeyHook = hook
        return copy
    }

    /// Window-wide capture-phase keymap: hears every key down before anything that has focus
    /// (fields, `El.onKeyPreview`, `El.onKey`, focus navigation, or modal Escape), except keys
    /// mid-IME-composition (`App::on_key_capture`, `#2983`). Return `true` to consume the key;
    /// `tx.textFocused()` reports whether an editable text field holds focus.
    public func onKeyCapture(_ hook: @escaping (inout State, KeyEvent, inout Tx) -> Bool) -> App<State> {
        var copy = self
        copy.onKeyCaptureHook = hook
        return copy
    }

    /// Observe logical key releases after physical input and IME filtering.
    /// Return true to consume a release before it reaches the key layer or a control.
    public func onKeyUpCapture(_ hook: @escaping (inout State, KeyEvent, inout Tx) -> Bool) -> App<State> {
        var copy = self
        copy.onKeyUpCaptureHook = hook
        return copy
    }

    public func onFocus(_ hook: @escaping (inout State, Bool, inout Tx) -> Void) -> App<State> {
        var copy = self
        copy.onFocusHook = hook
        return copy
    }

    public func onModifiers(_ hook: @escaping (inout State, Mods, inout Tx) -> Void) -> App<State> {
        var copy = self
        copy.onModifiersHook = hook
        return copy
    }

    /// Called for browser Back, Forward and fragment changes. Programmatic history
    /// updates synchronize currentURL without firing this hook.
    public func onURLChange(_ hook: @escaping UrlChangeHandler<State>) -> App<State> {
        var copy = self
        copy.onURLChangeHook = hook
        return copy
    }

    public func onUrlChange(_ hook: @escaping UrlChangeHandler<State>) -> App<State> {
        onURLChange(hook)
    }

    /// Set the initial browser leave prompt. Use Tx.setConfirmLeave when edits are saved.
    public func confirmLeave(_ enabled: Bool) -> App<State> {
        var copy = self
        copy.confirmLeaveEnabled = enabled
        return copy
    }

    public func onNetworkChange(_ hook: @escaping NetworkChangeHandler<State>) -> App<State> {
        var copy = self
        copy.onNetworkChangeHook = hook
        return copy
    }

    /// Receive clock, time-zone and significant sleep or wake events on the UI thread.
    public func onClockChange(_ hook: @escaping ClockChangeHandler<State>) -> App<State> {
        var copy = self
        copy.onClockChangeHook = hook
        return copy
    }

    public func onBackGesture(_ hook: @escaping BackGestureHandler<State>) -> App<State> {
        var copy = self
        copy.onBackGestureHook = hook
        return copy
    }

    public func onVisibility(_ hook: @escaping (inout State, Bool, inout Tx) -> Void) -> App<State> {
        var copy = self
        copy.onVisibilityHook = hook
        return copy
    }

    /// Called once when a file drag from another app enters the window (`true`) and once when it
    /// leaves or drops (`false`) (`App::on_file_drag`); see `Runtime.onFileDrag`.
    public func onFileDrag(_ hook: @escaping (inout State, Bool, inout Tx) -> Void) -> App<State> {
        var copy = self
        copy.onFileDragHook = hook
        return copy
    }

    /// Runs when a window rests after drawing stops or it becomes hidden/minimized/occluded (`App::on_rest`).
    public func onRest(_ hook: @escaping (inout State, inout Tx) -> Bool) -> App<State> {
        var copy = self
        copy.onRestHook = hook
        return copy
    }

    /// Runs on desktop and mobile memory warnings after Rune trims its caches and calls
    /// `onRest`. Return whether visible state changed (`App::on_memory_warning`, `e130c780c`).
    public func onMemoryWarning(_ hook: @escaping (inout State, inout Tx) -> Bool) -> App<State> {
        var copy = self
        copy.onMemoryWarningHook = hook
        return copy
    }

    public func onIme(_ hook: @escaping (inout State, Ime, inout Tx) -> Bool) -> App<State> {
        var copy = self
        copy.onImeHook = hook
        return copy
    }

    public func onClose(_ hook: @escaping (inout State, inout Tx) -> Bool) -> App<State> {
        var copy = self
        copy.onCloseHook = hook
        return copy
    }

    public func onCloseRequest(_ hook: @escaping (inout State, inout Tx) -> CloseResponse) -> App<State> {
        var copy = self
        copy.onCloseRequestHook = hook
        return copy
    }

    public func onQuit(_ hook: @escaping (inout State, inout Tx) -> Void) -> App<State> {
        var copy = self
        copy.onQuitHook = hook
        return copy
    }

    public func onQuitRequest(_ hook: @escaping (inout State, inout Tx) -> QuitResponse) -> App<State> {
        var copy = self
        copy.onQuitRequestHook = hook
        copy.onQuitRequestWithReasonHook = nil
        return copy
    }

    /// Like `onQuitRequest`, passing the synchronously captured `QuitReason` so the hook can
    /// distinguish interactive user quits (`.user`) from OS session end (`.sessionEnd`) (`App::on_quit_request_with_reason`, `#2926`).
    public func onQuitRequestWithReason(_ hook: @escaping (inout State, QuitReason, inout Tx) -> QuitResponse) -> App<State> {
        var copy = self
        copy.onQuitRequestWithReasonHook = hook
        copy.onQuitRequestHook = nil
        return copy
    }

    internal var effectiveOnQuitRequestHook: ((inout State, QuitReason, inout Tx) -> QuitResponse)? {
        if let withReason = onQuitRequestWithReasonHook { return withReason }
        if let simple = onQuitRequestHook { return { state, _, tx in simple(&state, &tx) } }
        return nil
    }

    public func onPower(_ hook: @escaping (inout State, PowerEvent, inout Tx) -> Void) -> App<State> {
        var copy = self
        copy.onPowerHook = hook
        return copy
    }

    public func onPopupMenu(_ hook: @escaping (inout State, PopupMenuRequest, inout Tx) -> Void) -> App<State> {
        var copy = self
        copy.onPopupMenuHook = hook
        return copy
    }

    public func onFieldMenu(_ hook: @escaping (inout State, FieldMenuRequest, inout Tx) -> Void) -> App<State> {
        var copy = self
        copy.onFieldMenuHook = hook
        return copy
    }

    public func onOpenFiles(_ hook: @escaping (inout State, [URL], inout Tx) -> Void) -> App<State> {
        var copy = self
        copy.onOpenFilesHook = hook
        return copy
    }

    /// Runs on the UI thread with the full raw command-line arguments and caller working directory
    /// (`LaunchArgs`) of every secondary process handed off by `SingleInstance.claim` (Linux,
    /// Windows, and unbundled macOS executables) (`App::on_open_args`).
    ///
    /// Preserves non-UTF-8 Unix filenames, arbitrary CLI flags, and relative paths alongside the
    /// invoking process's working directory. `onOpenUrl` keeps receiving matching links. When this
    /// hook handles a secondary launch, Rune does not fire `onReopen`; bringing a window forward is
    /// up to the hook. Never called on web or mobile.
    public func onOpenArgs(_ hook: @escaping (inout State, LaunchArgs, inout Tx) -> Void) -> App<State> {
        var copy = self
        copy.onOpenArgsHook = hook
        return copy
    }

    /// Controls whether `SingleInstance.claim` serves `org.freedesktop.Application` on the Linux
    /// session bus for the app's id (default `true`; `App::single_instance_dbus`). Socket handoff
    /// (`onOpenArgs`, `onOpenUrl`, `onReopen`) stays active either way.
    public func singleInstanceDbus(_ enabled: Bool) -> App<State> {
        var copy = self
        copy.singleInstanceDbusEnabled = enabled
        return copy
    }

    public func onDisplayClose(_ hook: @escaping () -> Void) -> App<State> {
        var copy = self
        copy.onDisplayCloseHook = hook
        return copy
    }

    public func onDisplays(_ hook: @escaping (inout State, [DisplayEvent], inout Tx) -> Void) -> App<State> {
        var copy = self
        copy.onDisplaysHook = hook
        return copy
    }

    public func onWindowGeometry(_ hook: @escaping (WindowGeometry) -> Void) -> App<State> {
        var copy = self
        copy.onWindowGeometryHook = hook
        return copy
    }

    /// Runs with the native content geometry after creation and whenever the
    /// applied size, scale, output or maximized/full-screen state changes.
    /// Return true if state read by the view changed.
    public func onWindowGeometry(_ hook: @escaping (inout State, WindowGeometry, inout Tx) -> Bool) -> App<State> {
        var copy = self
        copy.onWindowGeometryUpdateHook = hook
        return copy
    }

    /// Observes coalesced native window placement changes (`App::on_placement`, `#2582`).
    public func onPlacement(_ hook: @escaping (inout State, WindowPlacement, inout Tx) -> Bool) -> App<State> {
        var copy = self
        copy.onPlacementHook = hook
        return copy
    }

    /// Sets the initial outer position in logical desktop points (`App::logical_position`).
    public func logicalPosition(_ position: (Double, Double)) -> App<State> {
        var copy = self
        copy.windowOptionsValue.position = nil
        copy.placementConfig.setLogicalPosition(position)
        return copy
    }

    /// Opens the window centered on its screen without an initial jump, using Rune's centering
    /// rule (horizontally centered in the display's usable work area, a quarter of the spare
    /// height above, matching AppKit's `NSWindow.center`, `Tx.centerWindow()`, and
    /// `WindowHandle.center()`) (`App::centered`, `#3055`).
    ///
    /// Clears any prior `WindowOptions.position` or `logicalPosition`, and supersedes any prior
    /// `windowPlacement` position while preserving its presentation state (e.g. `openAs`).
    public func centered() -> App<State> {
        var copy = self
        copy.windowOptionsValue.position = nil
        copy.placementConfig.setCentered()
        return copy
    }

    /// Reopens the window at a previously saved `WindowPlacement` (`App::window_placement`).
    public func windowPlacement(_ placement: WindowPlacement) -> App<State> {
        var copy = self
        copy.windowOptionsValue.position = nil
        let size = placement.restore?.1 ?? placement.contentSize
        if size.0 > 0 && size.1 > 0 {
            copy.windowOptionsValue.physicalSize = nil
        }
        copy.placementConfig.physicalPosition = nil
        copy.placementConfig.setWindowPlacement(placement)
        copy.openAs = OpenAs.normal.maximized(placement.maximized).fullScreen(placement.fullScreen)
        return copy
    }

    /// Sets which edge or corner stays fixed when Rune resizes the window (`App::resize_anchor`).
    public func resizeAnchor(_ anchor: ResizeAnchor) -> App<State> {
        var copy = self
        copy.resizeAnchorValue = anchor
        return copy
    }

    /// Portable screen-capture exclusion override (`App::exclude_from_capture`).
    public func excludeFromCapture(_ exclude: Bool) -> App<State> {
        var copy = self
        copy.excludeFromCaptureValue = exclude
        return copy
    }

    public func onFramePresented(_ hook: @escaping (FramePresented) -> Void) -> App<State> {
        var copy = self
        copy.onFramePresentedHook = hook
        return copy
    }

    public func onFrameStage(_ hook: @escaping (FrameStageEvent) -> Void) -> App<State> {
        var copy = self
        copy.onFrameStageHook = hook
        copy.onFrameStageGate = nil
        return copy
    }

    /// Emit stage callbacks only for turns beginning with the gate enabled.
    public func onFrameStageWhen(_ gate: FrameGate, _ body: @escaping (FrameStageEvent) -> Void) -> Self {
        var copy = self
        copy.onFrameStageHook = body
        copy.onFrameStageGate = gate
        return copy
    }

    public func onFrameObservationWhen(_ gate: FrameGate, _ body: @escaping (FrameObservation) -> Void) -> Self {
        var copy = self
        copy.onFrameObservationHook = body
        copy.onFrameObservationGate = gate
        return copy
    }

    public func onFrameLanded(_ body: @escaping (inout State, FrameLanded, inout Tx) -> Void) -> Self {
        var copy = self
        copy.onFrameLandedHook = body
        return copy
    }

    public func onWindowKey(_ hook: @escaping (WindowKeyEvent) -> Void) -> App<State> {
        var copy = self
        copy.onWindowKeyHook = hook
        return copy
    }

    /// Observe desktop events before widget dispatch. Return true to handle
    /// consumable input directly. Focus and lifecycle events always continue.
    public func onWindowEvent(_ hook: @escaping WindowEventHandler<State>) -> Self {
        var copy = self
        copy.onWindowEventHook = hook
        return copy
    }

    /// Convert logical window points to view coordinates for pointer, wheel,
    /// and touch input. Return nil outside the presented surface. The map
    /// replaces the normal zoom conversion for positions, not wheel deltas.
    public func mapPointer(_ transform: @escaping PointerMap<State>) -> Self {
        var copy = self
        copy.pointerMapHook = transform
        return copy
    }

    /// Runs on a headroom change immediately before the next native frame.
    public func onEdrHeadroom(_ hook: @escaping EdrHeadroomHandler<State>) -> Self {
        var copy = self
        copy.onEdrHeadroomHook = hook
        return copy
    }

    public func onWindowFocus(_ hook: @escaping (WindowFocusEvent) -> Void) -> App<State> {
        var copy = self
        copy.onWindowFocusHook = hook
        return copy
    }

    public func onGpuFallback(_ hook: @escaping (GpuFallback) -> Void) -> App<State> {
        var copy = self
        copy.onGpuFallbackHook = hook
        return copy
    }

    public func mediaKeys(_ enabled: Bool = true) -> App<State> {
        var copy = self; copy.mediaKeysEnabled = enabled; return copy
    }

    public func vsync(_ enabled: Bool) -> App<State> {
        var copy = self; copy.vsyncEnabled = enabled; return copy
    }

    public func appId(_ id: String) -> App<State> {
        var copy = self; copy.appIdValue = normalizeAppId(id); return copy
    }

    public func gpuMemoryPolicy(_ policy: GpuMemoryPolicy) -> App<State> {
        setGpuMemoryPolicy(policy)
        var copy = self; copy.gpuMemoryPolicyValue = policy; return copy
    }

    /// Sets the process-wide high-resolution image budget. Pass nil to
    /// restore the default texture lifetime in every window and overlay.
    public func imageGpuBudget(_ budget: GpuBudget?) -> App<State> {
        ImageCache.setGpuBudget(budget)
        return self
    }

    public func gpuLossPolicy(_ policy: GpuLossPolicy) -> App<State> {
        sharedHandle.shared.setGpuLossPolicy(policy)
        var copy = self; copy.gpuLossPolicyValue = policy; return copy
    }

    public func prewarmEffects(_ effects: PrewarmEffects) -> App<State> {
        var copy = self; copy.prewarmEffectsValue = effects; return copy
    }

    public func cpuFirst(_ mode: CpuFirst) -> App<State> {
        var copy = self; copy.cpuFirstMode = mode; return copy
    }

    public func resizeSync(_ mode: ResizeSync) -> App<State> {
        var copy = self; copy.resizeSyncMode = mode; return copy
    }

    public func keyboardDispatch(_ mode: KeyboardDispatch) -> App<State> {
        var copy = self; copy.keyboardDispatchMode = mode; return copy
    }

    public func pointerDispatch(_ mode: PointerDispatch) -> App<State> {
        var copy = self; copy.pointerDispatchMode = mode; return copy
    }

    public func colorScheme(_ scheme: ColorScheme) -> App<State> {
        var copy = self; copy.colorSchemeValue = scheme; copy.windowOptionsValue.colorScheme = scheme; return copy
    }

    public func windowBackdrop(_ backdrop: WindowBackdrop) -> App<State> {
        var copy = self; copy.windowBackdropValue = backdrop; copy.windowOptionsValue.windowBackdrop = backdrop; return copy
    }

    public func windowsWindow(_ options: WindowsWindowOptions) -> App<State> {
        var copy = self; copy.windowsWindowValue = options; return copy
    }

    public func emojiFamily(_ family: String) -> App<State> {
        var copy = self; copy.emojiFamilyName = family; return copy
    }

    public func maxNativeMaterials(_ maxCount: Int) -> App<State> {
        var copy = self; copy.maxNativeMaterialsValue = clampMaxNativeMaterials(maxCount); return copy
    }

    public func wideColor(_ enabled: Bool) -> App<State> {
        var copy = self; copy.wideColorEnabled = enabled; return copy
    }

    /// Chooses the transfer function for wide-color blending on supported
    /// surfaces. Standard-gamut windows keep the existing sRGB preference.
    public func wideColorBlend(_ blend: WideColorBlend) -> App<State> {
        var copy = self; copy.wideColorBlendValue = blend; return copy
    }

    public func wheelGlide(_ on: Bool) -> App<State> {
        var copy = self; copy.wheelGlideEnabled = on; return copy
    }

    /// Synthesize rubber-banding and coasting on phased trackpad gestures.
    /// Defaults to on for Linux/BSD desktop windows and off for headless
    /// and platforms that provide their own momentum. Attached overlays
    /// inherit this value unless they specify their own.
    public func trackpadMomentum(_ on: Bool) -> Self {
        var copy = self
        copy.trackpadMomentumEnabled = on
        return copy
    }

    public func wheelLine(_ points: Float) -> App<State> {
        var copy = self
        copy.wheelLinePoints = points.isFinite && points > 0 ? points : nil
        return copy
    }

    public func revealFps(_ fps: Float) -> App<State> {
        var copy = self
        let rate = normalizeFpsCap(fps)
        copy.revealFpsValue = rate > 0 ? rate : nil
        return copy
    }

    public func ambientFps(_ fps: Float) -> App<State> {
        var copy = self; copy.ambientFpsValue = fps; return copy
    }

    public func unfocusedFps(_ fps: Float) -> App<State> {
        var copy = self; copy.unfocusedFpsValue = fps; return copy
    }

    /// Request one or two frames in flight. On macOS and iOS this selects
    /// two or three Metal drawables. The default is three drawables.
    public func frameLatency(_ frames: UInt32) -> App<State> {
        var copy = self; copy.frameLatencyValue = min(max(frames, 1), 2); return copy
    }

    public func aspectRatio(_ width: Float, _ height: Float) -> App<State> {
        var copy = self
        copy.contentAspectRatioValue = (width, height)
        return copy
    }

    public func maxSize(_ width: Float, _ height: Float) -> App<State> {
        var copy = self
        copy.windowOptionsValue.maxSize = Vec2(width, height)
        return copy
    }

    /// Controls process-wide glibc trimming on Linux. RUNE_MALLOC_TRIM=0
    /// always takes precedence, including over the explicit C-heap option.
    public func trimHeapAtRest(_ enabled: Bool) -> App<State> {
        #if os(Linux) && canImport(Glibc)
        HeapTrimSettings.setTrimEnabled(enabled)
        #endif
        var copy = self; copy.trimHeapAtRestEnabled = enabled; return copy
    }

    /// Allows glibc's C heap to be trimmed even if another allocator serves
    /// ordinary allocations. Has no effect when trimming is disabled.
    public func trimCHeapAtRest(_ enabled: Bool) -> App<State> {
        #if os(Linux) && canImport(Glibc)
        HeapTrimSettings.setTrimCHeap(enabled)
        #endif
        var copy = self; copy.trimCHeapAtRestEnabled = enabled; return copy
    }

    public func layoutSeed(_ seed: LayoutSeed?, keep: @escaping (LayoutSeed) -> Void) -> App<State> {
        var copy = self
        copy.layoutSeedValue = seed
        copy.layoutSeedSaver = keep
        return copy
    }

    public func settleReady(_ check: @escaping () -> Bool) -> App<State> {
        var copy = self
        copy.settleReadyHook = check
        copy.settleStateHook = nil
        copy.settleTimeout = nil
        return copy
    }

    /// Poll the current state before each settled capture without advancing the virtual clock.
    public func settleReady(timeout: Double = 2, _ check: @escaping (State) -> Bool) -> App<State> {
        var copy = self
        copy.settleReadyHook = nil
        copy.settleStateHook = check
        copy.settleTimeout = HeadlessRunner.boundedDurationSeconds(timeout) ?? 0
        return copy
    }

    public func turnScope(_ hook: @escaping (inout State, (inout State) -> Void) -> Void) -> App<State> {
        var copy = self
        copy.turnScopeHook = hook
        copy.turnHooks = nil
        return copy
    }

    public func onReopen(_ hook: @escaping (inout State, Bool, inout Tx) -> Bool) -> App<State> {
        var copy = self
        copy.onReopenHook = hook
        return copy
    }

    public func onOpenUrl(_ hook: @escaping (inout State, String, inout Tx) -> Void) -> App<State> {
        var copy = self
        copy.onOpenUrlHook = hook
        return copy
    }

    /// Web SPA same-origin router hook; stored for API parity and no-op on native (`App::same_tab_router`).
    public func sameTabRouter(_ route: @escaping (String) -> Bool) -> App<State> {
        var copy = self
        copy.sameTabRouterHook = route
        return copy
    }

    public func onWindow(_ hook: @escaping (WindowHandle) -> Void) -> App<State> {
        var copy = self
        copy.onWindowHook = hook
        return copy
    }

    /// Runs synchronously on the UI thread immediately before each native window is destroyed or
    /// released, symmetric 1:1 with `onWindow(_:)` (`App::on_window_released`, `#2970`).
    public func onWindowReleased(_ hook: @escaping (WindowHandle) -> Void) -> App<State> {
        var copy = self
        copy.onWindowReleasedHook = hook
        return copy
    }

    public func onReady(_ hook: @escaping (WindowHandle) -> Void) -> App<State> {
        var copy = self
        copy.onReadyHook = hook
        return copy
    }

    public func onFrameEncoded(_ hook: @escaping (FrameEncoded) -> Void) -> App<State> {
        var copy = self
        copy.onFrameEncodedHook = hook
        return copy
    }

    public func onFrameDrawn(_ hook: @escaping (inout State, FrameEncoded, inout Tx) -> Void) -> App<State> {
        var copy = self
        copy.onFrameDrawnHook = hook
        return copy
    }

    /// Unthrottled post-draw inspector reading the presented `Runtime` (`App::on_frame_drawn`).
    public func onFrameDrawn(_ hook: @escaping (Runtime<State>) -> Void) -> App<State> {
        var copy = self
        copy.onFrameInspectHook = hook
        return copy
    }

    public func compositor<C: Compositor>(_ compositor: C) -> App<State> where C.State == State {
        var copy = self
        copy.compositorValue = AnyCompositor(compositor)
        return copy
    }

    public func compositor(_ legacy: RuneCompositor) -> App<State> {
        var copy = self
        copy.compositorValue = AnyCompositor<State>.wrapping(legacy)
        return copy
    }

    /// Supply this window's application counters when its native trace closes.
    public func devStats(_ summary: @escaping () -> String) -> Self {
        var copy = self
        copy.devStatsSummary = summary
        return copy
    }

    /// Observe native frame statistics while the window presents frames.
    public func devStats(_ receiver: @escaping (SurfaceStats) -> Void) -> App<State> {
        var copy = self
        copy.devStatsReceiver = receiver
        return copy
    }

    /// Registers a state serialization codec for hot reloads and quiet respawns.
    public func stateCodec(_ codec: HotStateCodec<State>) -> App<State> {
        var copy = self
        copy.hotStateCodecValue = codec
        return copy
    }

    /// Registers an automatic `Codable` state codec for hot reloads and quiet respawns.
    public func codableState() -> App<State> where State: Codable {
        stateCodec(.codable())
    }

    public func playground(_ host: PlaygroundHost<State>) -> App<State> {
        var copy = self
        copy.playgroundHost = host
        return copy
    }

    public func scene(_ name: String, _ apply: @escaping (inout State, inout Tx) -> Void) -> App<State> {
        var copy = self
        copy.sceneRegistry.register(name, apply)
        return copy
    }

    public func font(_ data: Data) -> App<State> {
        var copy = self
        copy.fontData.append(data)
        return copy
    }

    public func fonts(_ fonts: [Data]) -> App<State> {
        var copy = self
        copy.fontData.append(contentsOf: fonts)
        return copy
    }

    public func family(_ name: String) -> App<State> {
        var copy = self
        copy.fontFamilies.append(name)
        return copy
    }

    public func families(_ names: [String]) -> App<State> {
        var copy = self
        copy.fontFamilies.append(contentsOf: names)
        return copy
    }

    // MARK: - Runtime / Spec Conversion & Execution

    /// Converts this `App` into an `AppSpec` carrying `setup`, `poll`, `fonts`, `families`,
    /// `onKey`, `scenes`, and shell defaults.
    public func intoSpec() -> AppSpec<State> {
        var spec = AppSpec<State>(
            title: title,
            size: size,
            minSize: minSize,
            dark: dark,
            state: makeState(),
            scenes: scenes,
            fonts: fontData,
            families: fontFamilies,
            setup: setupHook,
            setupState: setupStateHook,
            poll: pollHook,
            onClockChange: onClockChangeHook,
            onKey: onKeyHook,
            onFileDrop: specFileDrop,
            onFileDropPhase: specFileDropPhase,
            view: view
        )
        // Avoid retaining the complete App and every previous mapApp
        // override in AppSpec's autoclosure.
        spec.makeState = makeState
        spec.colorScheme = colorSchemeValue
        spec.needsStateFactory = needsStateFactory
        spec.playgroundStateFactory = playgroundStateFactory
        spec.turnHooks = turnHooks
        spec.sceneRegistry = sceneRegistry
        spec.srgbBlend = srgbBlendEnabled
        spec.wideColor = wideColorEnabled
        spec.wideColorBlend = wideColorBlendValue
        spec.wideColorDepth = wideColorDepthValue
        spec.systemChrome = systemChromeValue
        spec.inspectSocketEndpoint = inspectSocketEndpoint
        spec.inspectInputDenied = windowOptionsValue.inspectDenyInput
        spec.familyFeatureDefaults = familyFeatureDefaults
        spec.gpuLossPolicy = gpuLossPolicyValue
        spec.maxNativeMaterials = maxNativeMaterialsValue
        spec.frameLatency = frameLatencyValue
        spec.frameSink = frameSinkHook
        spec.gpuFrameSink = gpuFrameSinkHook
        spec.ambientFpsValue = ambientFpsValue
        spec.unfocusedFpsValue = unfocusedFpsValue
        spec.onRest = onRestHook
        spec.onActiveTrim = onActiveTrimHook
        spec.settleState = settleStateHook ?? settleReadyHook.map { check in { _ in check() } }
        spec.settleTimeout = settleTimeout
        spec.strictKeys = strictKeysOverride
        return spec
    }

    /// Creates a configured `Runtime<State>` reflecting this `App`'s `srgbBlend`, `fontSmoothing`,
    /// `poll`, lifecycle callbacks, and `setupHook`.
    public func makeRuntime(
        viewport: Vec2? = nil,
        pixelScale: Float = 2.0,
        systemDark: Bool? = nil,
        reducedMotion: Bool = false,
        waker: Waker = Waker(),
        sceneName: String? = nil
    ) -> Runtime<State> {
        var initTx = Tx()
        // `App::into_parts` (`da870c76f`): `sceneHover`/`sceneFocus` apply after the first layout.
        let (initial, sceneSetup, sceneWindows) = withSceneSetupWindows {
            withSceneClock(SceneClock(now: 0.0, dt: 0.0)) {
                var s = PerfLaunch.initialize(makeState)
                savedStateHooks.restoreInitial(&s)
                if let sceneName, let applyScene = sceneRegistry[sceneName] {
                    applyScene(&s, &initTx)
                }
                #if DEBUG
                if let initialDevSnapshot, let devStateHooks {
                    WindowTurnHooks.restore(&s, hooks: turnHooks) {
                        devStateHooks.restore(&$0, initialDevSnapshot)
                    }
                }
                #endif
                return s
            }
        }
        let runtime = Runtime<State>(
            state: initial,
            viewport: viewport ?? size,
            pixelScale: pixelScale,
            systemDark: systemDark ?? dark ?? true,
            reducedMotion: reducedMotion,
            waker: waker,
            onKey: onKeyHook,
            view: view
        )
        runtime.seedWindowAppearance(colorSchemeValue)
        runtime.windowTitle = title
        runtime.registeredScenes = sceneRegistry
        runtime.makeInitialState = makeState
        runtime.hotStateCodec = hotStateCodecValue
        runtime.srgbBlend = srgbBlendEnabled
        runtime.setMaxNativeMaterials(maxNativeMaterialsValue)
        runtime.gpuLossPolicy = gpuLossPolicyValue
        runtime.fontSmoothing = fontSmoothingMode
        runtime.setMediaKeys(mediaKeysEnabled)
        runtime.trimHeapAtRest = trimHeapAtRestEnabled
        runtime.trimCHeapAtRest = trimCHeapAtRestEnabled
        runtime.setSharedWindowSettings(self)
        runtime.textDisplayPolicy = textDisplayPolicyValue
        if let info = displayRenderingInfoValue {
            _ = runtime.setDisplayRenderingInfo(info)
        }
        runtime.poll = pollHook
        runtime.onAppFileDrop = specFileDrop
        runtime.onFileDrop = specFileDropPhase
        runtime.onWindowEvent = onWindowEventHook
        runtime.installPointerMap(pointerMapHook)
        if let initialKeymap { runtime.setKeymap(initialKeymap) }
        runtime.onEdrHeadroom = onEdrHeadroomHook
        runtime.edrHasCompositor = compositorValue != nil
        runtime.edrWideColor = wideColorEnabled
        runtime.onKeyCapture = onKeyCaptureHook
        runtime.onKeyUpCapture = onKeyUpCaptureHook
        runtime.installPopupMenus(from: self)
        runtime.onFocus = onFocusHook
        runtime.onFocusExit = onFocusExitHook
        runtime.onModifiers = onModifiersHook
        runtime.onVisibility = onVisibilityHook
        runtime.onNetworkChange = onNetworkChangeHook
        runtime.setOnClockChange(onClockChangeHook)
        runtime.onURLChange = onURLChangeHook
        runtime.webPage.confirmLeave = confirmLeaveEnabled
        runtime.onBackGesture = onBackGestureHook
        runtime.onMagicTap = onMagicTapHook
        runtime.onFileDrag = onFileDragHook
        runtime.onRest = onRestHook
        runtime.onMemoryWarning = onMemoryWarningHook
        runtime.onClipboardChange = onClipboardChangeHook
        runtime.onFrameLanded = onFrameLandedHook
        runtime.serviceHandlers = serviceHandlers
        runtime.onActiveTrim = onActiveTrimHook
        runtime.configurePanicRecovery(panicRecoveryConfig)
        runtime.onIme = onImeHook
        runtime.onClose = onCloseHook
        runtime.onQuit = onQuitHook
        runtime.turnScope = turnScopeHook
        runtime.motionNeedsCause = true
        runtime.turnHooks = turnHooks
        runtime.onReopen = onReopenHook
        runtime.onShare = onShareHook
        runtime.onOpenUrl = onOpenUrlHook
        runtime.tabVisitsControls = tabVisitsControlsEnabled
        if let strictKeysOverride { runtime.setStrictKeys(strictKeysOverride) }
        AppRuntimeConfigurer.configureShortcuts(
            runtime: runtime,
            entries: globalShortcuts,
            allowUnmodified: allowUnmodifiedShortcutsEnabled,
            sharedHandle: sharedHandle
        )
        runtime.setModifierKeys(sendsModifierKeys)
        runtime.sharedWindowOwner = sharedHandle.shared
        runtime.applyTx(initTx, at: 0.0, markDirtyIfNotLiveOnly: false)
        runtime.mergeSceneSetup(sceneSetup)
        runtime.mergeSceneWindows(sceneWindows, owner: sharedHandle.shared)
        sharedHandle.shared.setWaker(waker)
        let ((), setupSceneSetup, setupWindows) = withSceneSetupWindows {
            withSceneClock(SceneClock(now: 0.0, dt: 0.0)) {
                runtime.runInitialSetup(setupStateHook, then: setupHook, waker: waker)
            }
        }
        runtime.mergeSceneSetup(setupSceneSetup)
        runtime.mergeSceneWindows(setupWindows, owner: sharedHandle.shared)
        return runtime
    }

    /// Creates a headless `Runtime<State>` matching upstream `App::headless_runtime`,
    /// attaching `playgroundHost` if enabled without reading command-line flags.
    /// `processEnvironment`: where the capture presets are read (`RUNE_CONTRAST`,
    /// `RUNE_INCREASE_CONTRAST`), the process's own by default.
    public func headlessRuntime(
        size viewportSize: Vec2? = nil,
        env: Env = Env(),
        processEnvironment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Runtime<State> {
        buildHeadlessRuntime(size: viewportSize, env: env, processEnvironment: processEnvironment, runOnReady: false)
    }

    /// Run the primary window's ready callback once, after its first frame.
    /// Updates queued by the callback apply to the following frame.
    public func headlessRuntimeWithOnReady(
        size viewportSize: Vec2? = nil,
        env: Env = Env(),
        processEnvironment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Runtime<State> {
        buildHeadlessRuntime(size: viewportSize, env: env, processEnvironment: processEnvironment, runOnReady: true)
    }

    private func buildHeadlessRuntime(
        size viewportSize: Vec2?, env: Env, processEnvironment: [String: String], runOnReady: Bool
    ) -> Runtime<State> {
        Credentials.noteHeadlessRuntime()
        HeadlessRunner.registerFonts(fontData)
        let lifecycle = HeadlessLifecycle(self, runOnReady: runOnReady)
        let runtime = makeRuntime(
            viewport: viewportSize ?? size,
            pixelScale: env.scale,
            systemDark: dark ?? env.systemDark,
            reducedMotion: false,
            waker: lifecycle.waker
        )
        runtime.setWindowKey("main")
        runtime.windowFocused = false
        runtime.setLiveWaker(Waker())
        runtime.headlessLifecycle = lifecycle
        // `tooling::runtime_for` (which `App::headless_runtime` builds through): the capture
        // presets, never the machine's own settings, so runs stay reproducible (#981).
        runtime.applyCapturePresets(processEnvironment)
        runtime.setHeadlessChrome(chromeStyle, titlebar: customTitlebar,
                                  borderless: windowOptionsValue.borderless || chromeStyle.borderless)
        if let pg = playgroundHost {
            runtime.playgroundHost = pg
            _ = try? PlaygroundAttach.attach(
                runtime: runtime,
                host: pg,
                registry: sceneRegistry,
                makeState: playgroundStateFactory ?? makeState,
                windowed: false,
                forceAttach: true
            )
        }
        lifecycle.attach(runtime, startup: childWindows)
        return runtime
    }

    @MainActor
    public func run(arguments: [String]? = nil) throws {
        try RuneApp.run(self, arguments: arguments ?? runOptions.arguments)
    }

    @MainActor
    public func tryRun(arguments: [String]? = nil) throws {
        _ = try tryRunReport(arguments: arguments)
    }

    /// Run with call-local tooling state. Returns the report published by this
    /// invocation, or nil for native windows, help, HTML, and listing commands.
    @MainActor
    public func tryRunReport(arguments: [String]? = nil) throws -> HeadlessRun? {
        let supplied = arguments ?? runOptions.arguments
        guard let parsed = try RuneStartup.arguments(supplied) else { return nil }
        let scope = StartupScope(parsed)
        return try scope.run {
            try scope.prepare(parsed)
            try RuneApp.runConfigured(self, parsed: parsed)
        }
    }

    /// Runs until the app quits, reporting native launch, argument and check failures with exit codes 1, 2 and 3.
    @MainActor
    public func runOrExit(arguments: [String]? = nil) {
        RuneStartup.startApplication {
            try tryRun(arguments: arguments)
        }
    }
}

// MARK: - Tx Shell Extensions (el/tx.rs)

public extension Tx {
    /// Requests closing the active window (`Tx::close_window`).
    mutating func closeWindow() {
        runtimeActions["closeWindow"] = true
    }

    /// Requests minimizing the active window (`Tx::minimize`).
    mutating func minimize() {
        minimizeOrder = windowRequestOrder()
    }

    /// Requests quitting and relaunching the app (`Tx::relaunch`).
    mutating func relaunch() {
        runtimeActions["relaunchApp"] = true
        runtimeActions["relaunchRequested"] = true
        quit()
    }

    /// Switches sRGB blending dynamically (`Tx::set_srgb_blend`).
    mutating func setSrgbBlend(_ enabled: Bool) {
        runtimeActions["srgbBlend"] = enabled
    }

    /// Switches glyph font smoothing dynamically (`Tx::set_font_smoothing`).
    mutating func setFontSmoothing(_ mode: FontSmoothing) {
        runtimeActions["fontSmoothing"] = mode
    }

    /// Switches text display policy (subpixel layout, OLED mode, FIR filter, gamma/contrast) dynamically.
    mutating func setTextDisplayPolicy(_ policy: TextDisplayPolicy) {
        runtimeActions["textDisplayPolicy"] = policy
    }

    /// Sets the native window title (`Tx::set_window_title`).
    mutating func setWindowTitle(_ title: String) {
        windowTitle = title
    }

    /// Requests application quit (`Tx::quit`).
    mutating func requestQuit() {
        quit()
    }

    /// Forces a view rebuild even if no state closure reported mutation (`Tx::commit`).
    mutating func commit() {
        runtimeActions["forceCommit"] = true
    }

    internal var motionSpringRequest: Spring? {
        motionSource?.spring ?? (runtimeActions["motionSpring"] as? Spring)
    }

    internal var isCloseWindowRequested: Bool {
        (runtimeActions["closeWindow"] as? Bool) == true
    }

    internal var isMinimizeRequested: Bool {
        minimizeOrder != nil
    }

    internal var isRelaunchRequested: Bool {
        (runtimeActions["relaunchApp"] as? Bool) == true
    }

    internal var srgbBlendRequest: Bool? {
        runtimeActions["srgbBlend"] as? Bool
    }

    internal var fontSmoothingRequest: FontSmoothing? {
        runtimeActions["fontSmoothing"] as? FontSmoothing
    }

    internal var textDisplayPolicyRequest: TextDisplayPolicy? {
        runtimeActions["textDisplayPolicy"] as? TextDisplayPolicy
    }

    internal var wakeAfterSeconds: Double? {
        runtimeActions["wakeAfter"] as? Double
    }

    internal var wakeAfterSecondsList: [Double] {
        if let list = runtimeActions["wakeAfterList"] as? [Double] {
            return list
        }
        if let single = runtimeActions["wakeAfter"] as? Double {
            return [single]
        }
        return []
    }

    internal var isForceCommitRequested: Bool {
        (runtimeActions["forceCommit"] as? Bool) == true
    }
}
