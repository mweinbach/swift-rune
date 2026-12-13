#if os(Linux) || os(Windows)
import Foundation
#if os(Linux)
import CRuneLinux
import CRuneLinuxA11y
#else
import CRuneWin32
#endif

struct DesktopWindowError: LocalizedError, CustomStringConvertible {
    let description: String
    var errorDescription: String? { description }
    init(_ description: String) { self.description = description }

    static func eventLoop(_ cause: String) -> Self { Self("event loop: \(cause)") }

    static func run(_ cause: String, displayError: String? = nil) -> Self {
        if let displayError, !displayError.isEmpty {
            return Self("run: the display connection failed: \(displayError)")
        }
        return Self("run: \(cause)")
    }
}

@MainActor
protocol DesktopWindowSession: AnyObject {
    associatedtype State
    var window: OpaquePointer { get }
    var windowFrame: DesktopWindowFrame { get }
    var payloadRouter: DesktopPayloadRouter? { get set }
    var payloadClock: Double { get }
    func requestPayloadDraw()
    var runtime: Runtime<State> { get }
    var app: App<State> { get }
    var placementDelivery: WindowPlacementDelivery { get }
    var closesWindowGroup: (() -> Bool)? { get set }
    func runSessionQuitHook()
    func cancelSessionMenus()
    var closedForCleanup: Bool { get set }
    var shared: AppShared<State> { get }
    var inspection: InspectionWindow? { get set }
    var inspectionCompositor: AnyCompositor<State>? { get }
    func requestInspectionDraw()
    var running: Bool { get }
    var firstFrame: Bool { get }
    var requestedApplicationQuit: Bool { get set }
    var failure: (any Error)? { get }
    func attachDisplays(_ displayRun: DesktopDisplayRun)
    func start()
    func vanishForExit()
    func releaseSessionWindow()
    func finish(deliverQuit: Bool)
    func reconcileParkedGpu()
    func applyHandle(_ request: WindowHandleRequest)
    func applyReopenRequests()
    #if os(Linux)
    var waylandFlash: WaylandFlashWindow<LinuxFlashWire> { get }
    var waylandGeometryWatch: OpaquePointer? { get }
    func waylandGeometry() -> WindowGeometry?
    var launchActivation: String? { get set }
    func reveal(_ action: WindowReveal, token: String?)
    var terminalGpuFailure: Bool { get }
    func pollWaylandFlash() -> Int32?
    func turn(redraw: Bool) throws -> Int32
    func handleNativeEvent(_ event: RuneLinuxEvent) -> Bool
    #else
    var startupWorkOwed: Bool { get }
    var windowScriptDeadline: Double? { get }
    func endRedrawTurn() -> Bool
    func performStartupTurn()
    func cancelSessionQuit()
    func endSession()
    #endif
}

@MainActor
private protocol DesktopWindowFactory {
    #if os(Linux)
    var servesApplicationBus: Bool { get }
    #endif
    func openDesktopWindow(parsed: ToolingArgs, dynamic: Bool, bindings: WindowLaunchBindings) throws -> (any DesktopWindowSession, [AnyObject])
    func waitForCreationRetry(_ wake: @escaping @Sendable () -> Void)
    func takeCreationRetry() -> WindowCreationRetry
}

// Desktop shells and single-instance handoffs use the same process inbox.
private final class DesktopURLGlue: IncomingURLGlue {
    func handledElsewhere() -> Bool { false }
    func install() -> Bool { true }
    func remove() {}
}

struct DesktopLaunchListeners {
    var urls: IncomingURLInbox.Listening?
    var files: IncomingFilesInbox.Listening?
    var arguments: IncomingArgsInbox.Listening?

    func cancel() {
        urls?.cancel()
        files?.cancel()
        arguments?.cancel()
    }
}

extension DesktopWindowSession {
    func collectPendingInteractions() { runtime.interactionFlush(wait: false) }

    fileprivate func applyHandleExtension(_ request: WindowHandleExtendedRequest, place: PlaceRequest?) {
        switch request {
        case .activate(let token):
            #if os(Linux)
            if !terminalGpuFailure { reveal(.open, token: token) }
            #else
            applyHandle(.open)
            #endif
        case .setLogicalPosition(let x, let y):
            if let (px, py) = WindowPlacementPolicy.physicalPosition((x, y), scale: Double(runtime.windowScale())) {
                applyHandle(.setPosition(x: px, y: py))
            }
        case .setResizeAnchor(let anchor):
            runtime.setFitResizeAnchor(anchor)
            windowFrame.anchor = anchor
        case .setSizeLimits(let limits): windowFrame.setLimits(limits, window: window)
        case .setAspectRatio(let width, let height): windowFrame.setAspectRatio((width, height), window: window)
        case .clearAspectRatio: windowFrame.setAspectRatio(nil, window: window)
        case .setWindowBackdrop(let backdrop): runtime.sync2921.pendingWindowBackdrop = backdrop
        case .setSystemChrome(let chrome): runtime.setSystemChrome(chrome)
        case .setColorScheme(let scheme):
            runtime.setColorScheme(scheme)
        case .setFullScreen(let fullScreen):
            runtime.applyDesktopFullScreen(window, explicit: .set(fullScreen))
        case .setExcludeFromCapture(let exclude):
            #if os(Windows)
            _ = rune_win_overlay_exclude(window, exclude ? 1 : 0)
            #else
            _ = exclude
            #endif
        case .placeDisplay(let target, let placement):
            windowFrame.place(on: target, placement: placement, request: place, window: window, runtime: runtime)
        }
    }

    fileprivate var initialVisible: Bool { app.windowOptionsValue.visible && !app.isWindowless }

    fileprivate func flushPlacement(_ handle: WindowHandle) {
        #if os(Linux)
        if let waylandGeometryWatch, rune_linux_geometry_changed(waylandGeometryWatch) {
            placementDelivery.markDirty()
        }
        placementDelivery.flush(app: app, runtime: runtime, fallbackGeometry: waylandGeometry, sample: handle.placement)
        #else
        placementDelivery.flush(app: app, runtime: runtime, sample: handle.placement)
        #endif
    }

    fileprivate func takeSharedWindows() -> [AnyWindowSpec] {
        runtime.takeNativeSharedWindows()
    }

    fileprivate func devStatePayload() -> [UInt8]? {
        app.devStateHooks?.save(runtime.state)
    }

    fileprivate func titleRequest() -> @Sendable (String) -> Void {
        let shared = self.shared
        return { title in
            shared.enqueueUpdateIf { _, tx in
                tx.setTitle(title)
                return false
            }
        }
    }

    func requestApplicationQuit(relaunch: Bool, terminateOpen: Bool = false, fromUser: Bool = false) {
        let request = PendingQuit(after: relaunch ? .relaunch : .exit, reason: quitReason() ?? .user,
                                  terminateOpen: terminateOpen)
        let cleanup = QuitCleanupRegistry.shared
        #if os(Linux)
        if let group = waylandFlash.group,
           group.deferQuit(request, unless: fromUser || terminalGpuFailure || !running
                           || QuitLifecycle.isQuitting || cleanup.isActive || cleanup.hasPendingQuit) {
            runtime.quitRequested = false
            runtime.relaunchRequested = false
            return
        }
        #endif
        if cleanup.isActive || cleanup.hasHooks || terminateOpen {
            runtime.quitRequested = false
            runtime.relaunchRequested = false
            if !cleanup.isActive || relaunch || request.reason.isSessionEnd { cleanup.queue(request) }
            return
        }
        requestedApplicationQuit = true
        QuitLifecycle.send(.start(ending: false, after: request.after), reason: request.reason)
    }

    fileprivate var hasCleanupHook: Bool { app.onQuitCleanupHook != nil }

    fileprivate func cleanupParticipant() -> NativeCleanupHost {
        let hook = app.onQuitCleanupHook
        return NativeCleanupHost(
            timeout: hook?.timeout,
            keepVisible: app.keepVisibleDuringQuitCleanupEnabled,
            hide: { [self] in vanishForExit() },
            quit: { [self] in runSessionQuitHook() },
            cleanup: { [self] token in
                runtime.runNativeQuitCleanup(hook, token: token, at: runtime.currentTime)
                requestInspectionDraw()
            },
            cancel: { [self] in cancelSessionMenus() }
        )
    }

    fileprivate func terminateIfOpen() {
        guard !closedForCleanup, running else { return }
        closedForCleanup = true
        _ = runtime.dispatchClose()
    }

    fileprivate func userAllowsQuit(_ reason: QuitReason) -> Bool {
        guard let hook = app.effectiveOnQuitRequestHook else { return true }
        var response = QuitResponse.quit
        QuitLifecycle.withScopedQuit(.request(reason)) {
            runtime.update { state, tx in response = hook(&state, reason, &tx) }
        }
        if runtime.quitRequested || runtime.relaunchRequested {
            requestApplicationQuit(relaunch: runtime.relaunchRequested)
            return true
        }
        return response == .quit
    }

    fileprivate func takeFocus() -> (order: UInt64, key: String)? { runtime.takeFocusWindow() }

    fileprivate func focusIfShown() -> Bool {
        guard running, inspection?.backgroundLocked != true else { return false }
        #if os(Linux)
        return rune_linux_focus_shown(window)
        #else
        return rune_win_focus_shown(window) != 0
        #endif
    }

    fileprivate func attachInspection(_ session: InspectionSession, key: String, options: WindowOptions) {
        inspection = session.attachNative(key: key, runtime: runtime, shared: shared, options: options,
            compositor: inspectionCompositor,
            restoreContext: { [weak self] in
                guard let self else { return }
                #if os(Linux)
                _ = rune_linux_make_current(self.window)
                #else
                _ = rune_win_make_current(self.window)
                #endif
            },
            redraw: { [weak self] in self?.requestInspectionDraw() },
            resize: { [weak self] size in
                self?.applyHandle(.resize(width: size.x, height: size.y, animate: false))
            }, foreground: { [weak self] in self?.applyHandle(.focus) })
    }

    fileprivate func countSurfaceTurn(woke: Bool, waited: Bool) {
        runtime.surfaceMeter?.turn(woke: woke, waited: waited)
    }

    fileprivate var textIdleOwed: Bool { !firstFrame && runtime.textIdleOwed }

    fileprivate func prepareIdleText() {
        _ = runtime.textIdleTurn()
    }

    fileprivate var observesPower: Bool { app.onPowerHook != nil }

    fileprivate func deliverClockChange(_ kind: ClockChangeKind) {
        guard running else { return }
        runtime.notifyClockChange(kind)
        applyReopenRequests()
        if running { runtime.waker.wake() }
    }

    fileprivate func deliverPower(_ event: PowerEvent) {
        guard running, let hook = app.onPowerHook else { return }
        runtime.update(at: payloadClock) { state, tx in hook(&state, event, &tx) }
        // Like a reopen hook, this can request shell work while hidden.
        applyReopenRequests()
        if running { runtime.waker.wake() }
    }

    fileprivate func runReopenHook(visible: Bool) -> Bool {
        runtime.dispatchReopen(hasVisibleWindows: visible)
    }

    fileprivate func reopenCandidate(reopenable: Bool, minimized: Bool, main: Bool) -> DesktopReopenCandidate {
        DesktopReopenCandidate(reopenable: reopenable && running, visible: shared.isVisible && !minimized,
                               minimized: minimized, hiddenAt: shared.reopenHiddenAt, main: main)
    }

    /// Match startup replay order even when multiple payload types were
    /// received before any window was ready to listen.
    func listenForLaunches() -> DesktopLaunchListeners {
        var listeners = DesktopLaunchListeners()
        listeners.urls = listenForURLs()
        #if os(Linux)
        listeners.files = listenForFiles()
        #endif
        listeners.arguments = listenForArgs(hook: app.onOpenArgsHook)
        return listeners
    }

    fileprivate func listenForURLs() -> IncomingURLInbox.Listening? {
        guard let hook = runtime.onOpenUrl else { return nil }
        let shared = self.shared
        nonisolated(unsafe) let callback = hook
        let enqueue: IncomingURLInbox.ListenerSink = { [shared] url in
            shared.enqueueUpdate { [weak shared] state, tx in
                callback(&state, url, &tx)
                if InstanceLaunches.shared.launchesWaiting && shared?.isVisible == true { InstanceLaunches.shared.served() }
            }
        }
        return IncomingURLInbox.shared.listen(glue: DesktopURLGlue(), sink: enqueue)
    }

    #if os(Linux)
    fileprivate func listenForFiles() -> IncomingFilesInbox.Listening? {
        guard let hook = app.onOpenFilesHook else { return nil }
        let shared = self.shared
        nonisolated(unsafe) let callback = hook
        return IncomingFilesInbox.shared.listen(glue: DesktopURLGlue()) { [weak shared] files in
            shared?.enqueueUpdate { [weak shared] state, tx in
                callback(&state, files, &tx)
                if InstanceLaunches.shared.launchesWaiting && shared?.isVisible == true { InstanceLaunches.shared.served() }
            }
        }
    }
    #endif

    /// Forwarded secondary-launch payloads for `App.onOpenArgs`, through the ordered update queue.
    fileprivate func listenForArgs(hook: ((inout State, LaunchArgs, inout Tx) -> Void)?) -> IncomingArgsInbox.Listening? {
        let shared = self.shared
        return IncomingArgsInbox.shared.listen(hook: hook, shared: shared, glue: DesktopArgsGlue()) { [weak shared] in
            if InstanceLaunches.shared.launchesWaiting && shared?.isVisible == true { InstanceLaunches.shared.served() }
        }
    }
}

extension TypedHostedWindowEntry: DesktopWindowFactory {
    #if os(Linux)
    fileprivate var servesApplicationBus: Bool { spec.desktopBuilder?.singleInstanceDbusEnabled ?? true }
    #endif

    @MainActor
    fileprivate func waitForCreationRetry(_ wake: @escaping @Sendable () -> Void) {
        handle.waitForCreationRetry(wake)
        spec.appShared?.setWaker(Waker(wake))
    }

    fileprivate func takeCreationRetry() -> WindowCreationRetry {
        let app = spec.appShared?.takeCreationRetry() ?? .wait
        if app == .quit { return .quit }
        return handle.takeCreationRetry() || app == .retry ? .retry : .wait
    }

    @MainActor
    fileprivate func openDesktopWindow(parsed: ToolingArgs, dynamic: Bool, bindings: WindowLaunchBindings) throws -> (any DesktopWindowSession, [AnyObject]) {
        let source = spec.appSpec
        let args = spec.resolveArgs { parsed }
        var app = spec.windowApp()
        if let scheme = app.sharedHandle.shared.takeColorScheme() { setAppColorSchemeState(scheme) }
        app.initialDevSnapshot = initialDevSnapshot
        initialDevSnapshot = nil
        app.sharedHandle.shared.setGpuLossPolicy(spec.gpuLossPolicy)
        app.keepsRunning = app.keepsRunning || secondary
        if let created = spec.onCreated {
            let onWindow = app.onWindowHook
            app.onWindowHook = { handle in
                created(handle)
                onWindow?(handle)
            }
        }
        if let saved = spec.placementConfig.initialPlacement {
            let bounds = saved.reopenBounds(macos: false, wayland: DesktopShortcutDriver.usesWayland)
            if parsed.viewportOverride == nil && app.windowOptionsValue.physicalSize == nil {
                switch bounds.size {
                case .logical(let w, let h): app.size = Vec2(w, h)
                case .physical(let w, let h): app.windowOptionsValue.physicalSize = (w, h)
                case nil: break
                }
            }
            if case .restored = spec.creationPlacement {
                let fallback = parsed.viewportOverride ?? app.size
                let size = app.windowOptionsValue.physicalSize.map { RestoredWindowSize.physical($0.0, $0.1) }
                    ?? .logical(fallback.x, fallback.y)
                if case .physical(let x, let y) = WindowPlacementVisibility.restoredOrigin(
                    bounds.position, size: size, fullScreen: spec.openAs.fullScreens, macOS: false
                ) {
                    app.windowOptionsValue.position = (x, y)
                }
            }
        }
        let shared = app.sharedHandle.shared
        if !bindings.attached { AppMenuBridge.attach(app.menuItems, to: shared) }
        var openedRuntime: Runtime<State>?
        func created(_ runtime: Runtime<State>) {
            openedRuntime = runtime
            runtime.setWindowKey(spec.key)
            // Shared and raw specs must join the model before a host's
            // first fit measurement can invoke their views.
            if spec.desktopBuilder == nil { spec.configureRuntime?(runtime) }
            runtime.linkPrimarySharedState(owner: spec.appShared, waker: runtime.waker)
            runtime.onAppFileDrop = source.onFileDrop
            runtime.onFileDrop = source.onFileDropPhase
        }
        do {
            #if os(Linux)
            let session = try LinuxWindowSession(app: app, parsed: args, handle: handle, bindings: bindings, created: created)
            #else
            let session = try Win32App.openSession(app: app, parsed: args, handle: handle, bindings: bindings, created: created)
            #endif
            finishCreation(error: nil, dynamic: dynamic)
            return (session, app.createAttachedOverlays())
        } catch {
            AppMenuBridge.markRunning(shared, running: false)
            finishCreation(error: error.localizedDescription, dynamic: dynamic, runtimeObj: openedRuntime)
            throw error
        }
    }
}

/// Handles may send requests from any thread. Only the event loop touches a native window.
private final class WindowRequests: @unchecked Sendable {
    private let lock = NSLock()
    private let wakeGate = WakeGate()
    private let wake: @Sendable () -> Void
    enum Event {
        case window(Int, WindowHandleRequest)
        case extended(Int, WindowHandleExtendedRequest, PlaceRequest?)
        case reopen
        case power(PowerEvent)
        case clock(ClockChangeKind)
    }
    private var pending: [Event] = []
    private var ended = false
    init(wake: @escaping @Sendable () -> Void) { self.wake = wake }
    private func postWake() {
        wakeGate.wake {
            wake()
            return true
        }
    }
    func send(_ id: Int, _ request: WindowHandleRequest) {
        lock.withLock { pending.append(.window(id, request)) }
        postWake()
    }
    func sendExtended(_ id: Int, _ request: WindowHandleExtendedRequest, place: PlaceRequest? = nil) {
        lock.withLock { pending.append(.extended(id, request, place)) }
        postWake()
    }
    func power(_ event: PowerEvent) { post(.power(event)) }
    func clock(_ kind: ClockChangeKind) { post(.clock(kind)) }
    private func post(_ event: Event) {
        let accepts = lock.withLock {
            guard !ended else { return false }
            pending.append(event)
            return true
        }
        if accepts { postWake() }
    }
    func reopen() -> Bool {
        let accepts = lock.withLock {
            guard !ended else { return false }
            pending.append(.reopen)
            return true
        }
        if accepts { postWake() }
        return accepts
    }
    func close() {
        lock.withLock { ended = true }
        wakeGate.clear()
    }
    func drain() -> [Event] {
        // Clear pending wake BEFORE draining the queue so concurrent senders never lose a wake (#2968).
        wakeGate.clear()
        return lock.withLock {
            let out = pending
            pending.removeAll(keepingCapacity: true)
            return out
        }
    }
}

#if os(Windows)
/// A window procedure can service worker requests while a native menu owns the event loop.
private final class WindowsGroupWake: @unchecked Sendable {
    private let lock = NSLock()
    private var native: OpaquePointer?
    @MainActor var drain: (@MainActor () -> Void)?
    @MainActor var onSession: (@MainActor (RuneWinSessionEvent) -> Void)?
    @MainActor private var pendingSession: [RuneWinSessionEvent] = []
    @MainActor private var deliveringSession = false

    @MainActor func drainSession() {
        guard !deliveringSession, let onSession else { return }
        deliveringSession = true
        defer { deliveringSession = false }
        while !pendingSession.isEmpty { onSession(pendingSession.removeFirst()) }
    }

    @MainActor init() throws {
        native = rune_win_group_wake_create(Unmanaged.passUnretained(self).toOpaque()) { context in
            guard let context else { return }
            let wake = Unmanaged<WindowsGroupWake>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { wake.drain?() }
        }
        guard let native else { throw DesktopWindowError.eventLoop("Windows could not create the event-loop wake window") }
        rune_win_group_observe_session(native) { context, event, idle in
            guard let context else { return }
            let wake = Unmanaged<WindowsGroupWake>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated {
                if event != RuneWinSessionCancelled, QuitLifecycle.currentState == .running {
                    QuitLifecycle.send(.start(ending: event == RuneWinSessionEnding, after: .exit), reason: .sessionEnd)
                }
                wake.pendingSession.append(event)
                if idle != 0 { wake.drainSession() }
            }
        }
    }

    func post() {
        lock.withLock {
            if let native { rune_win_group_wake_post(native) }
        }
    }

    @MainActor func close() {
        let target = lock.withLock {
            let target = native
            native = nil
            return target
        }
        drain = nil
        onSession = nil
        rune_win_group_wake_destroy(target)
    }
}
#endif

/// All windows in the application, including windows opened by a callback, share one native event queue.
@MainActor
enum DesktopWindowGroup {
    private enum Exit {
        case failure, application, lastWindow
    }

    @MainActor private struct Slot {
        let key: String
        let secondary: Bool
        let reopenable: Bool
        let session: any DesktopWindowSession
        let host: any NativeHostedWindowEntry
        let handle: WindowHandle
        let overlays: [AnyObject]
        let access: DesktopWindowAccess
        var listeners = DesktopLaunchListeners()

        var reopenCandidate: DesktopReopenCandidate {
            let minimized = access.placement()?.minimized == true
            return session.reopenCandidate(reopenable: reopenable, minimized: minimized, main: !secondary)
        }
        #if os(Linux)
        var id: UInt32 { rune_linux_id(session.window) }
        #endif
    }

    static func run(_ initial: [AnyWindowSpec], options: RunOptions, parsed: ToolingArgs,
                    initialDisplays: [DisplayInfo]? = nil) throws {
        let initial = RuneMultiWindow.flatten(initial)
        try RuneMultiWindow.validate(initial)
        guard !initial.isEmpty else { return }
        MediaPlaybackGate.enable()
        if initial.count == 1, initial[0].nativeHostEntry == nil {
            try initial[0].run(arguments: options.arguments)
            return
        }

        RelaunchController.waitForPrevious()
        OpenGLWarmup.shared.reopen()
        #if os(Linux)
        // libdecor can initialize GTK during SDL video startup on Wayland.
        // Publish Rune's root first so primary and overlay trees stay attached.
        _ = rune_ax_prepare(initial[0].title)
        let wakeType = rune_linux_group_begin()
        guard wakeType != 0 else { throw DesktopWindowError.eventLoop(String(cString: rune_linux_error())) }
        OpenGLWarmup.shared.setDisplay(true)
        defer {
            rune_linux_views_display_closing()
            LinuxOverlayPump.end()
            OpenGLWarmup.shared.setDisplay(false)
            rune_linux_group_end()
        }
        LinuxOverlayPump.begin(wakeType)
        let wake: @Sendable () -> Void = { rune_linux_wake(0, wakeType) }
        var redraw = Set<UInt32>()
        var nativeSlots: [UInt32: Int] = [:]
        #else
        WindowsMenuTheme.shared.setBase(.system)
        let groupWake = try WindowsGroupWake()
        let wake: @Sendable () -> Void = { groupWake.post() }
        let inspectionDeadline = InspectionWakeDeadline()
        let overlayDeadline = InspectionWakeDeadline()
        let cleanupDeadline = InspectionWakeDeadline()
        let scriptDeadline = InspectionWakeDeadline()
        #endif

        let displays = DesktopDisplayRun(initial: initialDisplays)
        let pointer = DesktopPointerHub.shared
        #if os(Linux)
        pointer.begin(wake: Waker(wake), wayland: rune_linux_is_wayland())
        #else
        pointer.begin(wake: Waker(wake))
        #endif
        pointer.updateDisplays(initialDisplays ?? (try? DesktopDisplays.connected()) ?? [])
        defer {
            pointer.shutdown()
            displays.finish()
        }
        let inspection = try InspectionSession.native(parsed, wake: wake)

        InstanceLaunches.shared.started()
        QuitLifecycle.beginWindowGroup()
        let cleanup = CleanupDriver.forProcess()
        let registry = QuitCleanupRegistry.shared
        #if os(Linux)
        let flashes = WaylandFlashGroup()
        #endif
        defer { cleanup.onExiting() }
        IncomingURLInbox.shared.beginWindowGroup()
        IncomingURLInbox.shared.prepare(glue: DesktopURLGlue())
        let incoming = SingleInstance.LaunchRoutes(parsed.extraArgs)
        IncomingURLInbox.shared.launched(incoming.links)
        IncomingArgsInbox.shared.beginWindowGroup()
        IncomingArgsInbox.shared.prepare(glue: DesktopArgsGlue())
        #if os(Linux)
        IncomingFilesInbox.shared.beginWindowGroup()
        IncomingFilesInbox.shared.prepare(glue: DesktopURLGlue())
        IncomingFilesInbox.shared.launched(incoming.files)
        SingleInstance.prepareRelaunch()
        let servesBus = initial.count > 1 ||
            (initial.first?.nativeHostEntry as? any DesktopWindowFactory)?.servesApplicationBus != false
        UnixInstance.startDBus(enabled: servesBus)
        #endif
        DesktopOverlayRegistry.shared.start(wake: wake)
        defer { DesktopOverlayRegistry.shared.finish() }
        let requests = WindowRequests(wake: wake)
        // Native callbacks can run off-thread or reenter the Win32 pump.
        // Deliver through the same ordered queue as other host events.
        let clock = ClockChangeObserver { [weak requests] kind in requests?.clock(kind) }
        defer { clock.invalidate() }
        let power = PowerWatch()
        let payloadRouter = DesktopPayloadRouter()
        var slots = [Int: Slot]()
        let devState = WindowDevState()
        func snapshotEntries() -> WindowDevState.Entries {
            slots.sorted { $0.key < $1.key }.compactMap { _, slot in
                guard let bytes = slot.session.devStatePayload() else { return nil }
                return (key: slot.key, payload: bytes)
            }
        }
        var retrying = [TextUTF8Key: AnyWindowSpec]()
        var nextSlot = 0
        var delivering: ArraySlice<WindowRequests.Event> = []
        func syncCleanup() {
            let live = slots.values.filter { $0.session.running }
            power.sync(needed: live.contains { $0.session.observesPower }) { [weak requests] event in
                requests?.power(event)
            }
            registry.setHooks(live.contains { $0.session.hasCleanupHook },
                              liveMainHosts: live.filter { !$0.secondary }.count)
        }
        var exitReason = Exit.failure
        func finishCleanup(_ exit: CleanupDriver.Exit?) -> Bool {
            guard let exit else { return false }
            exitReason = .application
            let ordered = slots.sorted { $0.key < $1.key }.map(\.value)
            if QuitLifecycle.shouldHideEarly(QuitLifecycle.currentReason ?? .unknown) {
                for slot in ordered { slot.session.vanishForExit() }
            }
            if exit.terminateOpen {
                for slot in ordered { slot.session.terminateIfOpen() }
            }
            for slot in ordered { slot.session.cancelSessionMenus() }
            return true
        }
        func beginCleanup(_ request: PendingQuit) -> Bool {
            let ordered = slots.sorted { $0.key < $1.key }.map { $0.value.session.cleanupParticipant() }
            return finishCleanup(cleanup.begin(request, hosts: ordered,
                                               now: RuneExecutionContext.hostUptime, wake: wake))
        }
        func reopenWindows() {
            #if os(Linux)
            defer { _ = InstanceLaunches.shared.takeToken() }
            #endif
            guard !QuitLifecycle.isQuitting, !cleanup.isActive, !registry.hasPendingQuit else { return }
            let ordered = slots.sorted { $0.key < $1.key }.map(\.value)
            let visible = DesktopReopen.hasVisible(ordered.map(\.reopenCandidate))
            var handled = false
            for slot in ordered where slot.session.running {
                if slot.session.runReopenHook(visible: visible) { handled = true }
            }
            if handled {
                if visible && InstanceLaunches.shared.launchesWaiting { InstanceLaunches.shared.served() }
                return
            }
            for slot in ordered where slot.session.running { slot.session.applyReopenRequests() }
            // Apply window handle requests posted by the hooks before choosing a target.
            for event in requests.drain() {
                switch event {
                case let .window(id, request): slots[id]?.session.applyHandle(request)
                case let .extended(id, request, place): slots[id]?.session.applyHandleExtension(request, place: place)
                case .reopen, .power, .clock: delivering.append(event)
                }
            }
            guard !ordered.contains(where: { $0.session.requestedApplicationQuit }) else { return }
            if let target = DesktopReopen.target(ordered.map(\.reopenCandidate)) {
                ordered[target].session.applyHandle(.open)
            }
            #if os(Windows)
            rune_win_instance_raise_front()
            #endif
        }
        func drainWindowRequests() {
            delivering.append(contentsOf: requests.drain())
            while let event = delivering.popFirst() {
                // A native window operation can reenter the wake procedure.
                switch event {
                case let .window(id, request): slots[id]?.session.applyHandle(request)
                case let .extended(id, request, place): slots[id]?.session.applyHandleExtension(request, place: place)
                case .reopen: reopenWindows()
                case .clock(let kind):
                    for (_, slot) in slots.sorted(by: { $0.key < $1.key }) {
                        slot.session.deliverClockChange(kind)
                    }
                    NativeOverlayClock.notify(kind)
                case .power(let event):
                    for (_, slot) in slots.sorted(by: { $0.key < $1.key }) {
                        slot.session.deliverPower(event)
                    }
                }
            }
            delivering = []
            let active = slots.values
            for slot in active { slot.access.drain() }
        }
        #if os(Windows)
        var sessionEnded = false
        groupWake.onSession = { event in
            if event == RuneWinSessionCancelled {
                guard case .quitting = QuitLifecycle.currentState else { return }
                QuitLifecycle.send(.cancel)
                for slot in slots.values { slot.session.cancelSessionQuit() }
                return
            }
            if cleanup.isActive {
                _ = cleanup.sessionEnd()
                sessionEnded = true
            }
            let effects = QuitLifecycle.send(.start(ending: event == RuneWinSessionEnding || sessionEnded, after: .exit), reason: .sessionEnd)
            if effects.contains(.runHooks) {
                for (_, slot) in slots.sorted(by: { $0.key < $1.key }) { slot.session.runSessionQuitHook() }
                QuitMarks.record("quit.hooks")
                QuitLifecycle.send(.hooksRan)
            }
            if effects.contains(.closeAndExit) {
                sessionEnded = true
                for (_, slot) in slots.sorted(by: { $0.key < $1.key }) { slot.session.endSession() }
                QuitLifecycle.send(.windowsClosed)
            }
        }
        groupWake.drain = drainWindowRequests
        #endif
        RuneMultiWindow.setOpenWake(wake)
        ReadySignal.runStarts()
        defer {
            devState?.finish(clean: !slots.values.contains { $0.session.failure != nil }, snapshotEntries)
            power.shutdown()
            let ordered = slots.sorted { $0.key < $1.key }.map(\.value)
            if exitReason != .failure {
                if !QuitLifecycle.isQuitting {
                    QuitLifecycle.send(.start(ending: false, after: .exit), reason: .user)
                }
                // A primary closed on this turn is still owed its quit hook.
                // Windows retired in previous turns no longer participate.
                for slot in ordered where !slot.session.running { slot.session.cancelSessionMenus() }
                if QuitLifecycle.shouldHideEarly(QuitLifecycle.currentReason ?? .unknown) {
                    for slot in ordered { slot.session.vanishForExit() }
                }
                for slot in ordered { slot.session.runSessionQuitHook() }
                QuitLifecycle.send(.hooksRan)
                if exitReason == .lastWindow {
                    for slot in ordered { slot.session.terminateIfOpen() }
                }
            }
            for slot in ordered { slot.session.cancelSessionMenus() }
            for slot in ordered { slot.session.releaseSessionWindow() }
            // All native handles and the display remain valid during their
            // release callbacks, including error exits and Windows fast exit.
            pointer.shutdown()
            displays.finish()
            for slot in ordered { slot.session.collectPendingInteractions() }
            InteractionOutbox.flush()
            inspection?.shutdown()
            requests.close()
            for pending in retrying.values {
                pending.handle.markClosed()
                pending.nativeHostEntry?.closeAppQueue(reason: nil)
            }
            #if os(Windows)
            let fastExit = QuitLifecycle.desktopFastExitHook(sessionEnded: sessionEnded)
            #else
            let fastExit = QuitLifecycle.desktopFastExitHook(sessionEnded: false)
            #endif
            if exitReason != .failure, let last = fastExit {
                // Release worker threads waiting for a window query before the GUI queue goes away.
                for slot in slots.values {
                    slot.access.drain(closing: true)
                    slot.handle.markClosed()
                    slot.host.closeAppQueue(reason: nil)
                    slot.handle.unbind()
                }
                #if os(Linux)
                QuitLifecycle.endFast(last) {
                    for slot in ordered { slot.session.vanishForExit() }
                }
                #else
                QuitLifecycle.endFast(last)
                #endif
            }
            Clipboard.shutdownNative()
            OpenGLWarmup.shared.cancel()
            InstanceLaunches.shared.ended()
            #if os(Windows)
            groupWake.close()
            #endif
            ReadySignal.clear()
            RuneMultiWindow.setOpenWake(nil)
            for slot in ordered {
                slot.access.drain(closing: true)
                slot.listeners.cancel()
                slot.handle.markClosed()
                slot.host.closeAppQueue(reason: nil)
                slot.handle.unbind()
                slot.session.finish(deliverQuit: false)
            }
            #if os(Linux)
            // All window registrations are now closed. Let the D-Bus worker
            // finish unregistering them before the desktop backend exits.
            rune_linux_menu_shutdown()
            #endif
            // WGL workers await a surface adoption or cancellation signal
            // sent by finish(). Joining them before that signal deadlocks.
            RuneStartup.shutdownWindowGPU()
            if QuitLifecycle.isQuitting {
                if exitReason == .failure { QuitLifecycle.send(.exited) }
                else { QuitLifecycle.finishOrderlyExit() }
            }
        }

        func open(_ spec: AnyWindowSpec, traced: Bool = false, dynamic: Bool = false,
                  prepared: WindowLaunchBindings? = nil) throws {
            let taken = retrying[TextUTF8Key(spec.key)] != nil || slots.values.contains { TextUTF8Key.equalBytes($0.key, spec.key) && $0.session.running }
            guard spec.admitOpen(keyTaken: taken) else { return }
            guard let host = spec.nativeHostEntry, let factory = host as? any DesktopWindowFactory else {
                throw DesktopWindowError("Window \(spec.key) has no AppWindowSpec to host")
            }
            var windowArgs = parsed
            if dynamic {
                windowArgs.sceneName = nil
                windowArgs.viewportOverride = nil
                windowArgs.stageSize = nil
            }
            if !traced {
                windowArgs.tracePath = nil
                windowArgs.frameCount = nil
            }
            let session: any DesktopWindowSession
            let overlays: [AnyObject]
            let bindings = prepared ?? WindowLaunchBindings(host)
            defer { bindings.cancel() }
            do {
                if !dynamic { host.initialDevSnapshot = devState?.take(spec.key) }
                (session, overlays) = try factory.openDesktopWindow(parsed: windowArgs, dynamic: dynamic, bindings: bindings)
            } catch {
                if spec.handle.isClosed {
                    throw error
                }
                retrying[TextUTF8Key(spec.key)] = spec
                factory.waitForCreationRetry(wake)
                return
            }
            let id = nextSlot
            nextSlot += 1
            let access = DesktopWindowAccess(window: session.window, wake: wake)
            let panel = spec.nativeHostEntry?.macosWindow
            let slot = Slot(key: spec.key, secondary: spec.secondary || spec.isShared,
                            reopenable: panel?.nonactivatingPanel != true && panel?.launcher != true, session: session, host: host, handle: spec.handle, overlays: overlays, access: access)
            slots[id] = slot
            payloadRouter.attach(session, slot: id)
            syncCleanup()
            if !options.accessory && !slot.secondary {
                session.closesWindowGroup = {
                    !slots.contains { otherID, other in otherID != id && !other.secondary && other.session.running }
                }
            }
            if spec.nativeHostEntry?.options.clickThrough == true { try access.setClickThrough(true).get() }
            let setTitle = session.titleRequest()
            spec.handle.attachOuterSizeProvider { access.outerSize() }
            spec.handle.bindPointerPositioner { try access.setPointerPosition(x: $0, y: $1) }
            WindowHandleExtensionStore.shared.bind(
                handle: spec.handle,
                displayProvider: { access.display() },
                scaleProvider: { access.placement()?.scale },
                hideNowHandler: { requests.send(id, .hide) },
                place: { request in
                    guard let display = request.nativeTarget, let placement = request.placement else { return }
                    requests.sendExtended(id, .placeDisplay(display, placement), place: request)
                }
            ) { request in
                // bindNative carries each activation with its own open event.
                if case .activate = request { return }
                requests.sendExtended(id, request)
            }
            #if os(Linux)
            let extractToken = session.initialVisible
            #else
            let extractToken = false
            #endif
            let startupToken = spec.handle.bindNative(slot: id, extractStartupToken: extractToken,
                                                       dispatch: { slot, request, token in
                if let token {
                    requests.sendExtended(slot, .activate(token: token))
                } else if case .setTitle(let title) = request {
                    // Use the same ordered queue as Tx.setTitle so a handle change from
                    // an event callback cannot overtake a later state update during the next turn.
                    setTitle(title)
                } else if case .setClickThrough(let enabled) = request {
                    // An unbound handle may already have queued a change to the initial hit-testing mode.
                    if case .failure(let error) = access.setClickThrough(enabled) {
                        FileHandle.standardError.write(Data("Rune click-through: \(error.localizedDescription)\n".utf8))
                    }
                } else {
                    requests.send(slot, request)
                }
            }, placementProvider: access.placement, clickThroughApplier: access.setClickThrough)
            spec.handle.attachNativeHandles { [weak access] in access?.nativeHandles() }
            #if os(Windows)
            spec.handle.attachConcealment(access.concealment)
            #endif
            #if os(Linux)
            session.launchActivation = startupToken
            session.waylandFlash.group = flashes
            redraw.insert(slot.id)
            nativeSlots[slot.id] = id
            #else
            _ = startupToken
            #endif
            slots[id]?.listeners = session.listenForLaunches()
            if let inspection, let host = spec.nativeHostEntry {
                session.attachInspection(inspection, key: spec.key, options: host.options)
            }
            session.start()
            session.attachDisplays(displays)
        }
        let traceKey = parsed.windowName ?? initial.first?.key
        var firstError: (any Error)?
        for (spec, bindings) in zip(initial, WindowLaunchBindings.prepare(initial)) {
            do { try open(spec, traced: traceKey.map { TextUTF8Key.equalBytes(spec.key, $0) } == true, prepared: bindings) }
            catch {
                if !spec.handle.isClosed { throw error }
                if firstError == nil { firstError = error }
            }
        }
        if let firstError, !slots.values.contains(where: { !$0.secondary }),
           !retrying.values.contains(where: { !$0.secondary && !$0.isShared }) { throw firstError }
        if slots.values.contains(where: { $0.host.hasDevState }) { devState?.start(wake: wake) }
        SingleInstance.onRelaunch { [weak requests] in requests?.reopen() ?? false }
        IncomingURLInbox.shared.settle(glue: DesktopURLGlue())
        IncomingArgsInbox.shared.settle(glue: DesktopArgsGlue())
        #if os(Linux)
        IncomingFilesInbox.shared.settle(glue: DesktopURLGlue())
        #endif
        #if os(Windows)
        // TrackPopupMenu's nested loop still pumps Win32 timers and incoming
        // messages. Flush the redraw requests they queued between those turns.
        let menuTurns = WindowsMenuTurns {
            pointer.drain()
            DesktopOverlayRegistry.shared.drain()
            drainWindowRequests()
            for slot in slots.values where slot.session.running {
                _ = slot.session.endRedrawTurn()
            }
        }
        defer { menuTurns.uninstall() }
        #endif
        var turnWoke = false
        var turnWaited = false
        while true {
            #if os(Linux)
            rune_linux_views_pump()
            #endif
            displays.drain()
            pointer.drain()
            if devState?.drain(snapshotEntries) == true { exitReason = .application; return }
            for slot in slots.values { slot.session.countSurfaceTurn(woke: turnWoke, waited: turnWaited) }
            #if os(Windows)
            groupWake.drainSession()
            if sessionEnded { exitReason = .application; return }
            #endif
            for spec in Array(retrying.values) {
                guard let factory = spec.nativeHostEntry as? any DesktopWindowFactory else { continue }
                switch factory.takeCreationRetry() {
                case .wait: break
                case .quit: exitReason = .application; return
                case .retry:
                    retrying.removeValue(forKey: TextUTF8Key(spec.key))
                    try open(spec, traced: traceKey.map { TextUTF8Key.equalBytes(spec.key, $0) } == true)
                }
            }
            var opened = RuneMultiWindow.takeOpened()
            for slot in slots.values where slot.session.running {
                opened.append(contentsOf: slot.session.takeSharedWindows())
            }
            for pending in opened {
                for spec in RuneMultiWindow.flatten([pending]) {
                    guard !cleanup.isActive, !registry.hasPendingQuit else {
                        spec.reject("application is quitting")
                        continue
                    }
                    do { try open(spec, dynamic: true) }
                    catch {
                        if !spec.handle.isClosed { throw error }
                        RuneStandardIO.error("rune: could not create the window \(spec.key): \(error.localizedDescription)\n")
                    }
                }
            }
            DesktopOverlayRegistry.shared.drain()
            if let shell = DesktopOverlayRegistry.shared.takeQuit(),
               let owner = slots.values.first(where: { $0.session.running }) {
                owner.session.requestApplicationQuit(relaunch: shell == .relaunch)
            }
            drainWindowRequests()
            for slot in slots.values where slot.session.running {
                slot.session.flushPlacement(slot.handle)
            }
            if let inspection {
                inspection.drain(at: RuneExecutionContext.hostUptime)
                if inspection.quitting, !cleanup.isActive {
                    guard let window = slots.values.first else { return }
                    window.session.requestApplicationQuit(relaunch: false)
                }
            }
            #if os(Linux)
            LinuxOverlayPump.pump()
            var wait: Int32 = LinuxOverlayPump.needsSessionRetry ? 1 : -1
            for slot in slots.values {
                let next = try slot.session.turn(redraw: redraw.remove(slot.id) != nil)
                if next >= 0 { wait = wait < 0 ? next : min(wait, next) }
                if let ms = slot.session.pollWaylandFlash() {
                    wait = wait < 0 ? ms : min(wait, ms)
                }
            }
            // A quit is process-wide. Keep every window mapped until the
            // last blocking activation has settled, then enter normal cleanup.
            if let request = flashes.takeIfReady() {
                if registry.hasHooks || registry.isActive || request.terminateOpen {
                    registry.queue(request)
                } else {
                    QuitLifecycle.send(.start(ending: false, after: request.after), reason: request.reason)
                    exitReason = .application
                    return
                }
            }
            #endif
            // Consume requests before removing a sender which closed this turn.
            if !cleanup.isActive, !registry.hasPendingQuit {
                NativeWindowFocus.apply(slots.values,
                    take: { $0.session.takeFocus() },
                    matches: { $0.session.running && TextUTF8Key.equalBytes($0.key, $1) },
                    activateIfShown: { $0.session.focusIfShown() })
            }
            if let request = registry.takePendingQuit(), beginCleanup(request) { return }
            if finishCleanup(cleanup.advance(now: RuneExecutionContext.hostUptime)) { return }
            if let failure = slots.values.first(where: { $0.session.failure != nil })?.session.failure { throw failure }
            if slots.values.contains(where: { $0.session.requestedApplicationQuit }) {
                exitReason = .application
                return
            }
            // Inspect the complete turn before discarding any finished host.
            // Every remaining window observes quit in registration order.
            if !cleanup.isActive, !options.accessory,
               !retrying.values.contains(where: { !$0.secondary && !$0.isShared }),
               !slots.values.contains(where: { !$0.secondary && $0.session.running }),
               slots.values.contains(where: { !$0.secondary }) || !slots.values.contains(where: { $0.session.running }) {
                exitReason = .lastWindow
                return
            }
            #if os(Windows)
            var forcedPaint = false
            #endif
            for (id, slot) in slots {
                #if os(Windows)
                if slot.session.endRedrawTurn() { forcedPaint = true }
                #endif
                if !slot.session.running {
                    #if os(Linux)
                    nativeSlots.removeValue(forKey: slot.id)
                    redraw.remove(slot.id)
                    #endif
                    slots.removeValue(forKey: id)
                    slot.listeners.cancel()
                    slot.handle.markClosed()
                    slot.host.closeAppQueue(reason: nil)
                    // Reject new requests while keeping native borrows and
                    // geometry available to this window's release callback.
                    slot.session.releaseSessionWindow()
                    slot.access.drain(closing: true)
                    slot.handle.unbind()
                    slot.session.inspection?.finish()
                    slot.session.collectPendingInteractions()
                    slot.session.finish(deliverQuit: false)
                    syncCleanup()
                }
            }
            if InstanceLaunches.shared.launchesWaiting,
               slots.values.contains(where: { let candidate = $0.reopenCandidate; return candidate.reopenable && candidate.visible }) {
                InstanceLaunches.shared.served()
            }
            // A hidden window must not keep its compiled context alive
            // after the last live sibling leaves or the adapter rotates.
            for slot in slots.values { slot.session.reconcileParkedGpu() }
            let idleWindow = slots.values.first { $0.session.textIdleOwed }?.session
            if let inspection {
                inspection.poll(at: RuneExecutionContext.hostUptime)
                #if os(Linux)
                if let deadline = inspection.nextDeadline {
                    let ms = ceil(max(0, deadline - RuneExecutionContext.hostUptime) * 1_000)
                    let timeout = Int32(min(ms, Double(Int32.max)))
                    wait = wait < 0 ? timeout : min(wait, timeout)
                }
                #else
                inspectionDeadline.schedule(inspection.nextDeadline, wake: wake)
                #endif
            }
            #if os(Windows)
            overlayDeadline.schedule(DesktopOverlayRegistry.shared.nextHiddenDeadline, wake: wake)
            #endif
            #if os(Linux)
            if let deadline = DesktopOverlayRegistry.shared.nextHiddenDeadline {
                let until = ceil(max(0, deadline - RuneExecutionContext.hostUptime) * 1_000)
                let timeout = Int32(min(until, Double(Int32.max)))
                wait = wait < 0 ? timeout : min(wait, timeout)
            }
            if let deadline = cleanup.deadline {
                let until = ceil(max(0, deadline - RuneExecutionContext.hostUptime) * 1_000)
                let timeout = Int32(min(until, Double(Int32.max)))
                wait = wait < 0 ? timeout : min(wait, timeout)
            }
            if rune_linux_is_wayland() {
                let watching = displays.aboutToWait(setWakeOnRead: rune_linux_display_wake_on_read) {
                    wait = 0
                }
                // An exhausted descriptor table must not strand a queue.
                if !watching { wait = wait < 0 ? 16 : min(16, wait) }
            }
            LaunchMarks.loopWaits()
            // Bound each batch so sustained pointer motion cannot starve animation or another window.
            let mayPrepare = idleWindow != nil && wait != 0
            if mayPrepare { wait = 0 }
            for index in 0..<64 {
                var event = RuneLinuxEvent()
                let result = rune_linux_next_event(wait, &event)
                if index == 0 {
                    turnWoke = result == 0
                    turnWaited = result == 0 && wait > 0
                }
                // SDL can report a broken Wayland connection as a quit event.
                // Preserve the compositor's reason before releasing the display.
                if result < 0 || (result > 0 && event.kind == RuneLinuxQuit) {
                    let cause = result < 0 ? String(cString: rune_linux_error()) : ""
                    if rune_linux_is_wayland() {
                        var error = [CChar](repeating: 0, count: 512)
                        for slot in slots.values where slot.session.running {
                            if rune_linux_display_error(slot.session.window, &error, 512) != 0 {
                                rune_linux_transient_mark_display_dead(slot.session.window)
                                let reason = error.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
                                throw DesktopWindowError.run(cause, displayError: reason)
                            }
                        }
                    }
                    if result < 0 { throw DesktopWindowError.run(cause) }
                }
                if result == 0 {
                    // A native event may have queued a redraw or state update. Give it the next turn.
                    if index == 0 && mayPrepare { idleWindow?.prepareIdleText() }
                    break
                }
                defer { rune_linux_free(event.text) }
                if event.kind == RuneLinuxDisplayChanged {
                    displays.markDirty()
                    wait = 0
                    continue
                }
                if event.kind == RuneLinuxQuit {
                    if !cleanup.isActive && !registry.hasPendingQuit {
                        let windows = slots.sorted { $0.key < $1.key }
                        var allow = true
                        for (_, slot) in windows where slot.session.running {
                            if !slot.session.userAllowsQuit(.user) { allow = false; break }
                            if registry.hasPendingQuit || slot.session.requestedApplicationQuit { break }
                        }
                        if allow && !registry.hasPendingQuit {
                            guard let first = windows.first else { return }
                            first.value.session.requestApplicationQuit(relaunch: false, terminateOpen: true, fromUser: true)
                        }
                    }
                    break
                }
                if let id = nativeSlots[event.windowID], let slot = slots[id] {
                    if slot.session.handleNativeEvent(event) { redraw.insert(event.windowID) }
                }
                wait = 0
            }
            #else
            cleanupDeadline.schedule(cleanup.deadline, wake: wake)
            if parsed.windowScriptPath != nil {
                scriptDeadline.schedule(slots.values.compactMap { $0.session.windowScriptDeadline }.min(), wake: wake)
            }
            let startupWindow = slots.values.first { $0.session.startupWorkOwed }?.session
            var painted: Int32 = 0
            LaunchMarks.loopWaits()
            let result = rune_win_pump_turn(startupWindow != nil || idleWindow != nil ? 1 : 0, &painted)
            turnWoke = result == RUNE_WIN_PUMP_IDLE || rune_win_turn_timer() != 0
            turnWaited = rune_win_turn_timer() != 0
            if result < 0 { throw DesktopWindowError.run("GetMessageW failed") }
            if result == 0 {
                if QuitLifecycle.isQuitting { exitReason = .application }
                return
            }
            // An input event gets its paint first. A continuously animating window can still
            // finish startup between presented frames when no keyboard or mouse input is waiting.
            if let startupWindow, startupWindow.running, !startupWindow.requestedApplicationQuit,
               rune_win_startup_may_run(painted != 0 || forcedPaint ? 1 : 0) != 0 {
                startupWindow.performStartupTurn()
            } else if startupWindow == nil, result == RUNE_WIN_PUMP_IDLE, let idleWindow, idleWindow.running {
                idleWindow.prepareIdleText()
            }
            #endif
        }
    }
}

#if os(Linux)
extension LinuxWindowSession: DesktopWindowSession {
    var shared: AppShared<State> { app.sharedHandle.shared }
    var inspectionCompositor: AnyCompositor<State>? { app.compositorValue }
    func requestInspectionDraw() { waker.wake() }
    var failure: (any Error)? { nil }
    func handleNativeEvent(_ event: RuneLinuxEvent) -> Bool {
        runtime.surfaceMeter?.noteWaited()
        var redraw = true
        handleEvent(event, at: now(), redraw: &redraw)
        return redraw
    }
    func applyHandle(_ request: WindowHandleRequest) {
        if terminalGpuFailure && LatchedWakeAction.classify(request) == .drop { return }
        switch request {
        case .close: requestClose(at: now())
        case .minimize: runtime.minimizeStep(.asked)
        case .open: reveal(.open)
        case .focus: focusShown()
        case .show: reveal(.show)
        case .hide: hide(at: now())
        case let .setPosition(x, y):
            runtime.cancelFirstFitCentering()
            rune_linux_set_position(window, x, y)
        case let .resize(w, h, animate): windowFrame.apply(WindowFrameRequest(size: (w, h), animate: animate), to: window, runtime: runtime)
        case .setFrame(let request): windowFrame.apply(request, to: window, runtime: runtime)
        case let .setOuterFrame(x, y, width, height):
            windowFrame.setOuterFrame((x, y), size: (width, height), window: window, runtime: runtime)
        case .zoom:
            guard running, app.windowOptionsValue.resizable, !runtime.isFullScreen(), runtime.liveVisible else { break }
            windowFrame.supersedeFrameMove()
            rune_linux_toggle_maximized(window)
        case .center: windowFrame.apply(WindowFrameRequest(center: true), to: window, runtime: runtime)
        case .setTitle(let value):
            runtime.windowTitle = value
            applyTitle()
        case .setAlwaysOnTop(let on): rune_linux_topmost(window, on)
        case .flash(let on): requestFlash(on)
        case .requestAttention(let attention): requestFlash(attention != nil)
        case .setClickThrough(let on): _ = rune_linux_click_through(window, on ? 1 : 0)
        case .opacity, .bindOpacity, .setTransparent:
            runtime.receiveWindowEffect(request, at: now(), painting: false)
        case .setTaskbar(let state): LinuxTaskbar.shared.set(UInt64(rune_linux_id(window)), state: state)
        }
    }
}
#endif

internal func nativeDimension(_ points: Float) -> Int32 {
    guard points.isFinite else { return 1 }
    return Int32(clamping: Int64(max(1, min(Double(Int32.max), Double(points).rounded()))))
}
#endif
