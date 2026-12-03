import Foundation
import RuneRef

// Dynamic `RuneMultiWindow.openWindow` and multi-window hosting for non-`--desktop` headless runs
// (`crates/rune/src/tooling/headless/windows.rs`, upstream `d4cf8549d`).

// MARK: - Opened-window guard (`OpenedGuard`)

/// Clears stale `RuneMultiWindow.openWindow` specs on entry and on exit so tests and sequential
/// headless runs on the same thread never leak specs across runs (`tooling::OpenedGuard`).
internal final class HeadlessOpenedGuard {
    init() { _ = RuneMultiWindow.takeOpened() }
    deinit { _ = RuneMultiWindow.takeOpened() }
}

/// Windows queued by `RuneMultiWindow.openWindow`, buffered so a run can ask whether any wait
/// without losing them (`windows::has_opened` + `take_opened`).
internal struct HeadlessOpenedQueue {
    private var stash: [AnyWindowSpec] = []

    /// `windows::has_opened`.
    mutating func hasOpened() -> Bool {
        stash.append(contentsOf: RuneMultiWindow.takeOpened())
        return !stash.isEmpty
    }

    /// `windows::flatten(windows::take_opened())`.
    mutating func take() -> [AnyWindowSpec] {
        stash.append(contentsOf: RuneMultiWindow.takeOpened())
        let out = stash
        stash.removeAll()
        return RuneMultiWindow.flatten(out)
    }
}

// MARK: - Hosted window (`HostedWindow`)

/// What one window asked of the pool while draining its requests (`WindowChanges`).
internal struct HeadlessWindowChanges {
    var front = false
    var keys = false
    var place: PlaceRequest? = nil
}

/// How a hosted window is built (`HostedWindow::from_app` arguments).
internal struct HeadlessPoolWindowConfig {
    var args: ToolingArgs
    /// `--window KEY` selects this window: `--size` applies to it.
    var selected: Bool
    /// This window takes `--scene` / `--playground` / `--variant`.
    var applyScene: Bool
    var scale: Float
    var dark: Bool
    var wake: HeadlessWakeSignal
}

/// One hosted window inside a non-`--desktop` headless run, whether initial (`"main"`, a
/// `runWindows` factory window, an `App.window` child) or opened dynamically via
/// `RuneMultiWindow.openWindow` (`tooling::HostedWindow`).
internal protocol HeadlessPoolWindow: AnyObject {
    var key: String { get }
    var life: DesktopWindowLife { get }
    var onTop: Bool { get }
    var clickThrough: Bool { get }
    var openedOnFrame: Int? { get set }
    var hasOnReady: Bool { get }
    /// The window's viewport in points (`HostedWindow::size`, tracking resizes).
    var viewport: Vec2 { get }
    func startOnDesktop(_ desktop: VirtualDesktop)
    func drainRequests(desktop: VirtualDesktop, t: Double, isCapture: Bool) -> HeadlessWindowChanges
    var pending: Bool { get }
    /// Steps the window `dt` seconds and builds its frame (`HeadlessApp::frame` / `step_background`).
    func step(dt: Double, desktop: VirtualDesktop, realT: Double)
    func windowFocus(_ focused: Bool)
    func close()
    func closeRequested()
    func runReopen()
    func runPower(_ event: PowerEvent)
    func runQuitRequest(_ reason: QuitReason) -> QuitResponse
    func runOpenUrl(_ url: String)
    func runOpenFiles(_ urls: [URL])
    func runOnReady()
    func fireShortcut(_ chord: Chord) -> Bool
    var popupOpen: Bool { get }
    var fileDialogOpen: Bool { get }
    func resolvePopup(_ picked: String?) throws
    func resolveFileDialog(_ url: URL?) throws
    func resolveFileDialogFiles(_ urls: [URL]) throws
    /// `find(key).is_some()`: the element exists, shown or not.
    func hasKey(_ key: String) -> Bool
    /// `find_shown(key).is_ok()`.
    func hasShownKey(_ key: String) -> Bool
    /// `script_point`: where `step` lands in this window's view, tracking its last press and drag.
    func scriptPoint(_ step: ScriptStep) throws -> Vec2
    /// `script_input` on this window's runtime.
    func scriptInput(_ step: ScriptStep, at point: Vec2, scale: Float)
    /// Binds (or unbinds) the offscreen renderer this window captures with (`rebind_capture_target`).
    func bindCapture(_ gpu: OffscreenGPURenderer?)
    func capture() throws -> Frame
    func treeJSONData(realTime: Double, settle: HeadlessRunner.SettleOutcome?) throws -> Data
    func settlePasses(at realT: Double)
    func finishRun(standardError: FileHandle)
    /// `Tx.openSharedWindow` / `AppHandle.openSharedWindow` queued windows over this window's state
    /// (`HeadlessApp::has_pending_shared_windows`, `b7c08e2ae`).
    var hasPendingSharedWindows: Bool { get }
    func takePendingSharedWindows() -> [AnyWindowSpec]
    /// A shared-state write from another window left this one dirty (`needs_commit`, `b7c08e2ae`).
    var needsCatchUp: Bool { get }
}

extension HeadlessPoolWindow {
    var visible: Bool { life.isShown }
    var finished: Bool { life.isFinished }
    /// Keyboard focus may land here (`HostedWindow::can_key`).
    var canKey: Bool { life.isShown && !clickThrough }
}

/// Builds a pool window from a type-erased host entry (`AnyWindowSpec::into_headless`).
internal protocol HeadlessPoolHostable {
    func makeHeadlessPoolWindow(_ config: HeadlessPoolWindowConfig) -> any HeadlessPoolWindow
}

extension TypedHostedWindowEntry: HeadlessPoolHostable {
    func makeHeadlessPoolWindow(_ config: HeadlessPoolWindowConfig) -> any HeadlessPoolWindow {
        HeadlessHostedWindow(spec: spec, handle: handle, secondary: secondary, config: config)
    }
}

extension AnyWindowSpec {
    /// This window as a hosted window inside a non-`--desktop` headless run
    /// (`AnyWindowSpec::into_headless`); `nil` for a spec without an `AppWindowSpec`.
    internal func intoHeadless(_ config: HeadlessPoolWindowConfig) -> (any HeadlessPoolWindow)? {
        guard let hostable = nativeHostEntry as? HeadlessPoolHostable else { return nil }
        return hostable.makeHeadlessPoolWindow(config)
    }
}

/// `inherited_headless_args`: only the selected window takes `--size`, and only the scene window
/// takes `--scene`, `--playground` and `--variant`.
internal func inheritedHeadlessArgs(_ args: ToolingArgs, selected: Bool, applyScene: Bool) -> ToolingArgs {
    var inherited = args
    if !selected {
        inherited.viewportOverride = nil
    }
    if !applyScene {
        inherited.sceneName = nil
        inherited.hasPlayground = false
        inherited.playgroundName = nil
        inherited.playgroundVariant = nil
    }
    return inherited
}

/// A `Runtime<State>` hosted by the headless window pool (`HostedWindow` + `TypedHeadlessApp`).
internal final class HeadlessHostedWindow<State>: HeadlessPoolWindow {
    let key: String
    let runtime: Runtime<State>
    private let spec: AppWindowSpec<State>
    private let handle: WindowHandle?
    private(set) var life: DesktopWindowLife
    private let keepRunning: Bool
    private(set) var onTop: Bool
    let clickThrough: Bool
    private var onReady: ((WindowHandle) -> Void)?
    var openedOnFrame: Int?
    private var lastDown: Vec2 = .zero
    private var dragTarget: Vec2? = nil
    private var resizeFrom: Vec2
    private var limits: ((Float, Float), (Float, Float)?)
    private let scale: Float
    private var shortcutGuard: ShortcutGuard?
    private let onCloseRequestHook: ((inout State, inout Tx) -> CloseResponse)?
    private let onQuitRequestHook: ((inout State, QuitReason, inout Tx) -> QuitResponse)?
    private let onPowerHook: ((inout State, PowerEvent, inout Tx) -> Void)?
    private let onOpenFilesHook: ((inout State, [URL], inout Tx) -> Void)?
    private weak var gpu: OffscreenGPURenderer?
    private var ownedGPU: OffscreenGPURenderer?
    private var lastScene: RefScene?
    private var lastRenderFrame: RenderFrame?
    private var surfaces: Result<[RefSurfaceDraw], any Error> = .success([])
    private var origin: Vec2 = .zero

    init(spec: AppWindowSpec<State>, handle: WindowHandle?, secondary: Bool, config: HeadlessPoolWindowConfig) {
        let args = config.args
        let own = spec.resolveArgs { inheritedHeadlessArgs(args, selected: config.selected, applyScene: config.applyScene) }
        let scale = max(0.5, config.scale)
        let physical: Vec2? = spec.options.physicalSize.map { Vec2(Float($0.0) / scale, Float($0.1) / scale) }
        let size: Vec2 = config.selected
            ? (own.viewportOverride ?? physical ?? spec.appSpec.size)
            : (physical ?? spec.appSpec.size)
        self.key = spec.key
        self.spec = spec
        self.handle = handle
        self.scale = scale
        self.keepRunning = spec.keepRunning || secondary
        self.onTop = spec.options.alwaysOnTop
        self.clickThrough = spec.options.clickThrough
        // `app.on_ready.take().filter(|_| args.realtime)`.
        self.onReady = args.realtime ? spec.onReady : nil
        self.onCloseRequestHook = spec.onCloseRequest
        self.onQuitRequestHook = spec.effectiveOnQuitRequest
        self.onPowerHook = spec.onPower
        self.onOpenFilesHook = spec.onOpenFiles
        HeadlessRunner.registerFonts(spec.appSpec.fonts)

        let wake = config.wake
        let waker = Waker { wake.notify() }
        var initTx = Tx()
        let appSpec = spec.appSpec
        let (initial, sceneSetup) = withSceneSetup {
            withSceneClock(SceneClock(now: 0.0, dt: 0.0)) { () -> State in
                var s = appSpec.makeState()
                if let name = own.sceneName, let apply = appSpec.scenes[name] {
                    apply(&s, &initTx)
                }
                return s
            }
        }
        let rt = Runtime<State>(
            state: initial,
            viewport: size,
            pixelScale: scale,
            systemDark: own.darkOverride ?? appSpec.dark ?? config.dark,
            reducedMotion: own.reducedMotion,
            waker: waker,
            onKey: appSpec.onKey,
            view: appSpec.view
        )
        rt.windowTitle = appSpec.title
        rt.srgbBlend = appSpec.srgbBlend
        rt.poll = appSpec.poll
        rt.onAppFileDrop = appSpec.onFileDrop
        rt.onFileDrop = appSpec.onFileDropPhase
        rt.fitHeight = spec.fitContentHeight
        rt.applyCapturePresets()
        rt.applyTx(initTx, at: 0.0, markDirtyIfNotLiveOnly: false)
        spec.configureRuntime?(rt)
        // `b7c08e2ae`: a primary app with `App.sharedWindow` windows shares its state with them.
        rt.linkPrimarySharedState(owner: spec.appShared, waker: waker)
        rt.textDisplayPolicy = own.applyingTextDisplayOverrides(to: spec.textDisplayPolicy)
        if let mode = own.fontSmoothing ?? args.fontSmoothing {
            rt.fontSmoothing = mode
        }
        if let onQuit = spec.onQuit { rt.onQuit = onQuit }
        if let onReopen = spec.onReopen { rt.onReopen = onReopen }
        if let onOpenUrl = spec.onOpenUrl { rt.onOpenUrl = onOpenUrl }
        rt.windowResting = true
        rt.mergeSceneSetup(sceneSetup)
        self.runtime = rt
        if let appShared = spec.appShared {
            AppMenuBridge.attach(spec.menuItems, to: appShared, headless: true)
            shortcutGuard = ShortcutGuard.attach(shared: appShared, wake: waker, headless: true)
            appShared.setWaker(waker)
        }
        let ((), setupSceneSetup) = withSceneSetup {
            withSceneClock(SceneClock(now: 0.0, dt: 0.0)) {
                appSpec.setup?(waker)
            }
        }
        rt.mergeSceneSetup(setupSceneSetup)
        self.limits = spec.options.sizeLimits(appMin: appSpec.minSize.map { ($0.x, $0.y) })
        if rt.fitHeight {
            let fitted = WindowFrame.clampSize((size.x, rt.contentHeight()), min: limits.0, max: limits.1)
            rt.setViewport(Vec2(fitted.0, fitted.1), pixelScale: scale)
        }
        self.resizeFrom = rt.viewport
        self.life = spec.options.visible ? .shown : .unopened
    }

    var hasOnReady: Bool { onReady != nil }
    var viewport: Vec2 { runtime.viewport }

    func startOnDesktop(_ desktop: VirtualDesktop) {
        let opened = desktop.openAt(position: spec.options.position, size: (runtime.viewport.x, runtime.viewport.y))
        origin = Vec2(opened[0], opened[1])
        _ = runtime.setWindowOrigin(origin)
    }

    private func show() {
        guard !life.isShown, life.show() else { return }
        runtime.settleReveal()
    }

    private func hide() {
        guard life.isShown else { return }
        life.hide()
        _ = runtime.keysLost(at: runtime.currentTime)
        runtime.cancelPopups()
        runtime.cancelFileDialogs(at: runtime.currentTime)
        runtime.cancelPointer(at: runtime.currentTime)
    }

    func closeRequested() {
        guard life.closes(keepRunning: keepRunning, headless: true) else { return }
        var decision: CloseResponse = .close
        if let hook = onCloseRequestHook {
            runtime.update(at: runtime.currentTime) { s, tx in decision = hook(&s, &tx) }
        }
        if decision == .close {
            finishClose(runHook: true)
        }
    }

    func close() {
        guard life.closes(keepRunning: keepRunning, headless: true) else { return }
        finishClose(runHook: true)
    }

    private func finishClose(runHook: Bool) {
        if runHook, !runtime.dispatchClose(at: runtime.currentTime) {
            runtime.clearShellRequests()
            return
        }
        hide()
        if !keepRunning {
            runtime.cancelPopups()
            runtime.cancelFileDialogs(at: runtime.currentTime)
            life.finish()
            shortcutGuard?.close()
            shortcutGuard = nil
            // A closed shared window drops only itself, never the shared state (`b7c08e2ae`).
            runtime.unlinkSharedState()
        }
        runtime.clearShellRequests()
    }

    private func request(_ req: AppWindowRequest, _ changes: inout HeadlessWindowChanges) {
        switch req {
        case .open where life.isFinished, .show where life.isFinished:
            break
        case .open:
            show()
            changes.front = true
            changes.keys = true
        case .show:
            show()
            changes.front = true
        case .hide:
            hide()
        case .close:
            close()
        case .none:
            break
        }
    }

    private func applyPlace(_ desktop: VirtualDesktop, _ place: PlaceRequest, t: Double) {
        let (display, frame) = desktop.place(request: place, size: (runtime.viewport.x, runtime.viewport.y))
        origin = Vec2(frame[0], frame[1])
        _ = runtime.setWindowOrigin(origin)
        RuneStandardIO.output("rune-placed {\"display\":\(display),\"frame\":[\(frame.map { "\($0)" }.joined(separator: ","))],\"t\":\(t)}\n")
    }

    func drainRequests(desktop: VirtualDesktop, t: Double, isCapture: Bool) -> HeadlessWindowChanges {
        var changes = HeadlessWindowChanges()
        if let appShared = spec.appShared {
            shortcutGuard?.drain()
            let drained = if let shortcutGuard {
                shortcutGuard.withReceiving { appShared.applyStateUpdates(to: runtime, at: runtime.currentTime) }
            } else {
                appShared.applyStateUpdates(to: runtime, at: runtime.currentTime)
            }
            if let p = drained.position {
                origin = p
                _ = runtime.setWindowOrigin(p)
            }
            if let (x, y) = drained.logicalPosition {
                origin = Vec2(Float(x), Float(y))
                _ = runtime.setWindowOrigin(origin)
            }
            request(drained.window, &changes)
            if drained.activation == .focus || drained.activation == .activate, life.isShown {
                changes.front = true
                changes.keys = true
            }
            if let place = drained.place {
                if isCapture { changes.place = place } else { applyPlace(desktop, place, t: t) }
            }
        }
        for queued in handle?.takeHeadless() ?? [] {
            switch queued.request {
            case .open: request(.open, &changes)
            case .show: request(.show, &changes)
            case .hide: request(.hide, &changes)
            case .close: request(.close, &changes)
            case .focus where life.isShown:
                changes.front = true
                changes.keys = true
            case let .setPosition(x, y):
                origin = Vec2(Float(x), Float(y))
                _ = runtime.setWindowOrigin(origin)
            case .setAlwaysOnTop(let on):
                onTop = on
            case let .resize(width, height, animate):
                runtime.queueWindowHandleFrame(WindowFrameRequest(size: (width, height), animate: animate))
            case .setTitle(let title):
                runtime.windowTitle = title
            default:
                break
            }
        }
        // `Shell::Close` closes without asking; `Shell::Quit | Relaunch` end nothing headless.
        if runtime.closeWindowRequested {
            close()
            runtime.clearShellRequests()
        }
        if !life.isShown {
            runtime.cancelPopups()
        }
        return changes
    }

    var pending: Bool {
        runtime.closeWindowRequested || (handle?.headlessPending ?? false)
    }

    func step(dt: Double, desktop: VirtualDesktop, realT: Double) {
        guard !life.isFinished else { return }
        let now = runtime.currentTime + max(0.0, dt)
        if let gpu {
            lastRenderFrame = try? gpu.frame(runtime, at: now)
            lastScene = nil
        } else {
            let scene = runtime.frame(at: now)
            lastScene = scene
            lastRenderFrame = nil
            surfaces = Result { try NativeSurfaceReference.capture(runtime.surfaces, srgbBlend: scene.srgbBlend) }
        }
        applyWindowFrame()
    }

    private func applyWindowFrame() {
        if let req = runtime.takeWindowFrameRequest(), let reqSize = req.size {
            let clamped = WindowFrame.clampSize(reqSize, min: limits.0, max: limits.1)
            runtime.stepViewport(Vec2(max(1, clamped.0), max(1, clamped.1)), pixelScale: scale)
        } else if runtime.fitHeight {
            let clamped = WindowFrame.clampSize((runtime.viewport.x, runtime.contentHeight()), min: limits.0, max: limits.1)
            if abs(clamped.1 - runtime.viewport.y) > 0.5 {
                runtime.stepViewport(Vec2(runtime.viewport.x, clamped.1), pixelScale: scale)
            }
        }
    }

    func settlePasses(at realT: Double) {
        var passes = 0
        while passes < HeadlessRunner.settlePasses && (runtime.hasPendingCommit || runtime.hasPendingActions) {
            step(dt: 0.0, desktop: VirtualDesktop.single(scale: Double(scale)), realT: realT)
            passes += 1
        }
    }

    func windowFocus(_ focused: Bool) {
        runtime.dispatchFocus(focused, at: runtime.currentTime)
    }

    func runReopen() {
        _ = runtime.dispatchReopen(hasVisibleWindows: true, at: runtime.currentTime)
    }

    func runPower(_ event: PowerEvent) {
        guard let hook = onPowerHook else { return }
        runtime.update(at: runtime.currentTime) { s, tx in hook(&s, event, &tx) }
    }

    func runQuitRequest(_ reason: QuitReason) -> QuitResponse {
        var decision: QuitResponse = .quit
        QuitLifecycle.withScopedQuit(.request(reason)) {
            if let hook = onQuitRequestHook {
                runtime.update(at: runtime.currentTime) { s, tx in decision = hook(&s, reason, &tx) }
            }
        }
        if decision == .quit {
            QuitLifecycle.withScopedQuit(.quitting(reason)) {
                runtime.dispatchQuit(at: runtime.currentTime)
            }
        }
        return decision
    }

    func runOpenUrl(_ url: String) {
        runtime.dispatchOpenUrl(url, at: runtime.currentTime)
    }

    func runOpenFiles(_ urls: [URL]) {
        guard !urls.isEmpty, let hook = onOpenFilesHook else { return }
        runtime.update(at: runtime.currentTime) { s, tx in hook(&s, urls, &tx) }
    }

    func runOnReady() {
        guard let ready = onReady else { return }
        onReady = nil
        ready(handle ?? WindowHandle(key: key))
    }

    func fireShortcut(_ chord: Chord) -> Bool {
        guard runtime.activeModalPath == nil, let registry = runtime.shortcutRegistry else { return false }
        let event = KeyEvent(key: chord.key, mods: chord.mods)
        guard registry.dispatch(event) != .unhandled else { return false }
        runtime.dirtyCommit(at: runtime.currentTime, why: CommitWhy.input)
        return true
    }

    var popupOpen: Bool { runtime.popupJSON() != nil }
    var fileDialogOpen: Bool { runtime.fileDialogJSON() != nil || runtime.hasOpenFilesDialog() }

    func resolvePopup(_ picked: String?) throws {
        try runtime.resolvePopup(picked)
    }

    func resolveFileDialog(_ url: URL?) throws {
        if runtime.hasOpenFilesDialog() {
            try runtime.resolveFileDialogFiles(url.map { [$0] }, at: runtime.currentTime)
        } else if let pending = runtime.takeFileDialog() {
            runtime.answerFileDialog(pending.id, .success(url))
        } else {
            try runtime.resolveFileDialog(url)
        }
    }

    func resolveFileDialogFiles(_ urls: [URL]) throws {
        try runtime.resolveFileDialogFiles(urls, at: runtime.currentTime)
    }

    func hasKey(_ key: String) -> Bool { runtime.find(key) != nil }
    func hasShownKey(_ key: String) -> Bool { (try? runtime.findShown(key)) != nil }

    func scriptPoint(_ step: ScriptStep) throws -> Vec2 {
        if case .down = step.action { dragTarget = nil }
        let point: Vec2
        switch step.position {
        case .key(let k):
            point = try runtime.findShown(k)
        case let .toward(k, fraction):
            if dragTarget == nil {
                dragTarget = try runtime.findShown(k)
            }
            let target = dragTarget ?? lastDown
            point = Vec2(lastDown.x + (target.x - lastDown.x) * fraction, lastDown.y + (target.y - lastDown.y) * fraction)
        case let .xy(x, y):
            let zoom = runtime.zoom()
            point = Vec2(x / zoom, y / zoom)
        case .relative where step.action.usesCurrentPointer:
            point = runtime.pointer() ?? .zero
        case let .relative(dx, dy):
            point = Vec2(lastDown.x + dx, lastDown.y + dy)
        }
        switch step.action {
        case .down: lastDown = point
        case .up: dragTarget = nil
        default: break
        }
        return point
    }

    func scriptInput(_ step: ScriptStep, at p: Vec2, scale: Float) {
        // Input reaches the clock of the window's last drawn frame (`script_input`).
        let now = runtime.currentTime
        switch step.action {
        case .move:
            runtime.pointerMove(to: p, at: now)
        case let .down(button, mods):
            runtime.pointerDown(at: p, button: button, mods: mods, at: now)
        case let .up(button, mods):
            runtime.pointerUp(at: p, button: button, mods: mods, at: now)
        case let .pointerMotion(dx, dy):
            let targetIdx: Int? = {
                if let pp = runtime.pressedPath, let i = runtime.nodeByPath[pp], runtime.flatNodes[i].el.handlers.pointerLockHandler != nil {
                    return i
                }
                if let f = runtime.focusedPath, let i = runtime.nodeByPath[f], runtime.flatNodes[i].el.handlers.pointerLockHandler != nil {
                    return i
                }
                return runtime.flatNodes.firstIndex(where: { $0.el.handlers.pointerLockHandler != nil })
            }()
            if let targetIdx, let handler = runtime.flatNodes[targetIdx].el.handlers.pointerLockHandler {
                runtime.update(at: now) { state, tx in handler(&state, Vec2(dx, dy), &tx) }
            }
        case .keyDown(let ev):
            runtime.keyDown(ev, at: now)
        case .keyRepeat(let ev):
            runtime.keyDown(ev, isRepeat: true, at: now)
        case .keyUp(let ev):
            _ = runtime.keyUp(ev, at: now)
        case .physical(let phys):
            _ = runtime.physicalInput(phys, at: now)
        case let .physicalKey(phys, fallback, baseChar):
            _ = runtime.physicalInput(phys, fallbackKey: fallback, baseChar: baseChar, at: now)
        case .paste(let clip):
            runtime.paste(clip, at: now)
        case .ime(let ev):
            _ = runtime.ime(ev, at: now)
        case let .scroll(dx, dy):
            let zoom = runtime.zoom()
            runtime.wheelXY(p.x, p.y, dx / zoom, dy / zoom, now: now)
        case .wheel(let ev):
            runtime.wheel(ev, at: p, now: now)
        case .magnify(let ev):
            runtime.magnify(ev, at: p, now: now)
        case .rotate(let ev):
            runtime.rotate(ev, at: p, now: now)
        case .smartMagnify:
            runtime.smartMagnify(at: p, now: now)
        case let .fling(vx, vy):
            let zoom = runtime.zoom()
            runtime.fling(vx: vx / zoom, vy: vy / zoom, at: p, now: now)
        case .resize(let size):
            resizeFrom = size
            runtime.setViewport(size, pixelScale: scale)
        case let .resizeDelta(dw, dh):
            if dw == 0.0 && dh == 0.0 { resizeFrom = runtime.windowViewport() }
            runtime.setViewport(Vec2(max(1.0, resizeFrom.x + dw), max(1.0, resizeFrom.y + dh)), pixelScale: scale)
        case .windowFocus(let focused):
            runtime.windowFocused = focused
        case let .focusKey(key, ring):
            runtime.scriptFocusKey(key, ring: ring, at: now)
        case .dragFiles(let urls):
            runtime.dragFiles(urls, at: p, at: now)
        case .dropFiles(let urls):
            runtime.dropFiles(urls, at: p, at: now)
        case .dragFilesLeave:
            runtime.fileDrop(.exited, at: now)
        case .shortcut, .mark, .awaitKey, .reopen, .power, .closeRequest, .quitRequest, .quitRequestWithReason,
             .openUrl, .openFiles, .popupPick, .fileDialogAnswer, .fileDialogFiles, .selectWindow:
            // Pool-level events (`run_headless_pool`): never reach one window's input.
            break
        }
    }

    func bindCapture(_ renderer: OffscreenGPURenderer?) {
        ownedGPU = renderer
        gpu = renderer
    }

    func capture() throws -> Frame {
        if let gpu {
            let frame = try lastRenderFrame ?? gpu.frame(runtime, at: runtime.currentTime)
            return try gpu.renderOffscreen(frame)
        }
        if lastScene == nil {
            let scene = runtime.frame(at: runtime.currentTime)
            lastScene = scene
            surfaces = Result { try NativeSurfaceReference.capture(runtime.surfaces, srgbBlend: scene.srgbBlend) }
        }
        guard let scene = lastScene else { throw OffscreenRenderError.capture("Missing hosted window scene") }
        return try RuneRef.render(scene, surfaces: surfaces.get())
    }

    func treeJSONData(realTime: Double, settle: HeadlessRunner.SettleOutcome?) throws -> Data {
        try runtime.enrichedTreeJSONData(pretty: true, realTime: realTime, settle: settle, applyHook: true)
    }

    func finishRun(standardError: FileHandle) {
        shortcutGuard?.close()
        shortcutGuard = nil
        if let appShared = spec.appShared {
            AppMenuBridge.markRunning(appShared, running: false, headless: false)
        }
        for req in runtime.urlOpener.takeRequests() {
            standardError.write(Data("rune: open_url \(req.url) (headless: not opened)\n".utf8))
        }
        runtime.unlinkSharedState()
    }

    var hasPendingSharedWindows: Bool { !life.isFinished && runtime.hasPendingSharedWindows }

    func takePendingSharedWindows() -> [AnyWindowSpec] { runtime.takePendingSharedWindows() }

    var needsCatchUp: Bool { !life.isFinished && life.isShown && runtime.hasPendingCommit }
}

// MARK: - Window pool (`WindowPool`)

/// Bound on cross-window drain passes within one frame (`PASSES`).
private let headlessPoolPasses = 8

/// Manages all windows in a non-`--desktop` headless run: the initial window(s) plus any windows
/// opened dynamically through `RuneMultiWindow.openWindow` (`tooling::WindowPool`).
internal final class HeadlessWindowPool {
    var windows: [any HeadlessPoolWindow]
    var z: [Int]
    var active: Int?
    var pointerCaptured: Int?
    var capture: Int?
    let targetKey: String?
    let scale: Float
    let dark: Bool
    let wake: HeadlessWakeSignal
    var opened = HeadlessOpenedQueue()
    let standardError: FileHandle

    init(
        windows initial: [any HeadlessPoolWindow],
        args: ToolingArgs,
        desktop: VirtualDesktop,
        scale: Float,
        dark: Bool,
        wake: HeadlessWakeSignal,
        standardError: FileHandle = .standardError
    ) {
        for w in initial { w.startOnDesktop(desktop) }
        self.windows = initial
        self.targetKey = args.windowName
        self.scale = scale
        self.dark = dark
        self.wake = wake
        self.standardError = standardError
        if let key = args.windowName {
            capture = initial.firstIndex { !$0.finished && $0.key == key }
        } else {
            capture = initial.isEmpty ? nil : 0
        }
        var order = Array(initial.indices)
        order.sort { !initial[$0].onTop && initial[$1].onTop }
        z = order
        let cap = capture.flatMap { initial[$0].canKey ? $0 : nil }
        active = cap ?? order.reversed().first { initial[$0].canKey }
        pointerCaptured = nil
        // Drain any windows opened during initial state creation (`init`, `--scene`, `setup`).
        _ = drainOpened(args: args, desktop: desktop, currentFrame: nil, startup: true)
        // When `--window KEY` matched a window opened during startup, it starts active.
        if let cap = capture, windows[cap].canKey {
            bringToFront(cap)
            active = cap
        }
    }

    private func sortZ() {
        let ws = windows
        // A stable sort keeps the stack order within each level (`sort_by_key(on_top)`).
        z = z.enumerated().sorted { a, b in
            let (ta, tb) = (ws[a.element].onTop, ws[b.element].onTop)
            return ta != tb ? (!ta && tb) : a.offset < b.offset
        }.map(\.element)
    }

    func bringToFront(_ i: Int) {
        z.removeAll { $0 == i }
        z.append(i)
        sortZ()
    }

    func focus(_ next: Int?) {
        if active == next { return }
        let hadMultiple = windows.count > 1 || active != nil
        if let old = active {
            if pointerCaptured == old { pointerCaptured = nil }
            if hadMultiple { windows[old].windowFocus(false) }
        }
        if let new = next, hadMultiple {
            windows[new].windowFocus(true)
        }
        active = next
    }

    private func topmostVisible() -> Int? {
        z.reversed().first { windows[$0].canKey }
    }

    func settleActive() {
        if let pc = pointerCaptured, !windows[pc].visible {
            pointerCaptured = nil
        }
        if let a = active, windows[a].canKey { return }
        let next = topmostVisible()
        if next != active { focus(next) }
    }

    /// Hosts windows queued by `RuneMultiWindow.openWindow`; `true` when at least one was added
    /// (`WindowPool::drain_opened`).
    @discardableResult
    func drainOpened(args: ToolingArgs, desktop: VirtualDesktop, currentFrame: Int?, startup: Bool) -> Bool {
        var added = false
        while hasPendingOpens() {
            var specs = opened.take()
            // `b7c08e2ae`: shared windows a window's `Tx` / `AppHandle` opened join the same queue.
            for w in windows where w.hasPendingSharedWindows {
                specs.append(contentsOf: RuneMultiWindow.flatten(w.takePendingSharedWindows()))
            }
            if specs.isEmpty { break }
            for spec in specs {
                if spec.key.isEmpty {
                    standardError.write(Data("rune: empty window key\n".utf8))
                    continue
                }
                if windows.contains(where: { !$0.finished && $0.key == spec.key }) {
                    standardError.write(Data("rune: a window keyed \"\(spec.key)\" is already open\n".utf8))
                    continue
                }
                let isTarget = targetKey == spec.key
                let config = HeadlessPoolWindowConfig(args: args, selected: isTarget, applyScene: false,
                                                      scale: scale, dark: dark, wake: wake)
                guard let win = spec.intoHeadless(config) else {
                    standardError.write(Data("rune: window \"\(spec.key)\" has no AppWindowSpec to host headless\n".utf8))
                    continue
                }
                win.startOnDesktop(desktop)
                win.openedOnFrame = currentFrame
                let idx = windows.count
                let visible = win.visible
                let canKey = win.canKey
                windows.append(win)
                z.append(idx)
                sortZ()
                if isTarget { capture = idx }
                if visible {
                    bringToFront(idx)
                    if !startup && canKey {
                        focus(idx)
                    } else if startup && isTarget && canKey {
                        active = idx
                    }
                }
                if currentFrame != nil {
                    windows[idx].step(dt: 0.0, desktop: desktop, realT: 0.0)
                }
                added = true
            }
        }
        return added
    }

    /// Drains every window's requests until no window asks anything of another
    /// (`WindowPool::drain_all`); returns a place request the capture window made.
    @discardableResult
    func drainAll(args: ToolingArgs, desktop: VirtualDesktop, t: Double, currentFrame: Int?) -> PlaceRequest? {
        var capturePlace: PlaceRequest? = nil
        for _ in 0..<headlessPoolPasses {
            drainOpened(args: args, desktop: desktop, currentFrame: currentFrame, startup: false)
            var i = 0
            while i < windows.count {
                let isCapture = capture == i
                let changes = windows[i].drainRequests(desktop: desktop, t: t, isCapture: isCapture)
                if isCapture, let p = changes.place { capturePlace = p }
                if changes.front && windows[i].visible { bringToFront(i) }
                if changes.keys && windows[i].canKey { focus(i) }
                i += 1
            }
            settleActive()
            if !hasPendingOpens() && !windows.contains(where: \.pending) { break }
        }
        return capturePlace
    }

    /// `WindowPool::has_pending_opens`.
    func hasPendingOpens() -> Bool {
        opened.hasOpened() || windows.contains { $0.hasPendingSharedWindows }
    }

    /// Switches the active script window to the live window keyed `key` (`select_window`).
    @discardableResult
    func selectWindow(_ key: String) throws -> Int {
        guard let idx = windows.lastIndex(where: { !$0.finished && $0.key == key }) else {
            throw ToolingError.invalidArgument("script: no open window with key \"\(key)\"")
        }
        if windows[idx].visible { bringToFront(idx) }
        focus(idx)
        return idx
    }

    /// Active window first, then the rest front to back (`probe_order`).
    func probeOrder() -> [Int] {
        var order: [Int] = []
        order.reserveCapacity(windows.count)
        if let a = active { order.append(a) }
        for i in z.reversed() where i != active { order.append(i) }
        return order
    }

    func defaultTarget() -> Int { active ?? capture ?? 0 }

    /// Which window and view point a script event targets (`resolve_script_target`).
    func resolveScriptTarget(_ step: ScriptStep) throws -> (Int, Vec2) {
        let isDown: Bool = if case .down = step.action { true } else { false }
        let isUp: Bool = if case .up = step.action { true } else { false }
        let isMove: Bool = if case .move = step.action { true } else { false }
        if isDown { pointerCaptured = nil }
        let target: Int
        switch step.position {
        case .key(let key):
            target = probeOrder().first { windows[$0].visible && windows[$0].hasShownKey(key) } ?? defaultTarget()
        case .toward(let key, _):
            if let cap = pointerCaptured {
                target = cap
            } else {
                target = probeOrder().first { windows[$0].visible && windows[$0].hasShownKey(key) } ?? defaultTarget()
            }
        default:
            target = (isMove || isUp) ? (pointerCaptured ?? defaultTarget()) : defaultTarget()
        }
        if isDown && active != target && windows[target].canKey {
            bringToFront(target)
            focus(target)
        }
        let point = try windows[target].scriptPoint(step)
        if isDown { pointerCaptured = target }
        if isUp { pointerCaptured = nil }
        return (target, point)
    }

    /// `any_has_key`: some visible window holds an element keyed `key`.
    func anyHasKey(_ key: String) -> Bool {
        probeOrder().contains { windows[$0].visible && windows[$0].hasKey(key) }
    }
}

// MARK: - Pool runner (`run_headless_pool`)

internal enum HeadlessWindows {
    /// Whether a run needs the multi-window pool: `--window KEY` names no static window, the
    /// script switches windows, or `--list-windows` lists windows a `--scene` opens.
    static func wantsPool(_ args: ToolingArgs, staticKeys: [String], hasShared: Bool = false) throws -> Bool {
        guard args.desktopPath == nil, args.htmlPath == nil else { return false }
        if args.listWindows { return args.sceneName != nil }
        // `b7c08e2ae` `run_headless_windows_selected`: windows sharing state run together.
        if hasShared && staticKeys.count > 1 && !args.listScenes { return true }
        if let key = args.windowName, !staticKeys.contains(key) { return true }
        return try scriptSteps(args).contains { if case .selectWindow = $0.action { true } else { false } }
    }

    static func scriptSteps(_ args: ToolingArgs) throws -> [ScriptStep] {
        guard let scriptArg = args.scriptArg else { return [] }
        let trimmed = scriptArg.trimmingCharacters(in: .whitespacesAndNewlines)
        let data = trimmed.hasPrefix("[") || trimmed.hasPrefix("{")
            ? Data(trimmed.utf8)
            : try Data(contentsOf: URL(fileURLWithPath: scriptArg))
        return try HeadlessRunner.parseScript(jsonData: data)
    }

    /// `try_headless` for one `App`: the pool hosts `"main"` plus any `openWindow` windows
    /// (`headless_window_spec_keyed` / `list_windows_with_scene`).
    static func routeApp<State>(_ app: App<State>, args: ToolingArgs) throws -> HeadlessRunner.Output? {
        guard app.childWindows.isEmpty, try wantsPool(args, staticKeys: ["main"]) else { return nil }
        let main = AnyWindowSpec(AppWindowSpec.fromApp("main", app))
        return try runPool([main], args: args) {
            ToolingError.unknownWindow(name: args.windowName ?? "", available: ["main"])
        }
    }

    /// `headless_window` for `runWindows` factories (`run_headless_windows`, `list_windows_with_scene`):
    /// returns `nil` when the static window runner handles `args`. Windows the factory itself opened
    /// with `openWindow` join the static ones.
    static func routeMultiWindow(_ flat: [AnyWindowSpec], args: ToolingArgs) throws -> HeadlessRunner.Output? {
        // `--desktop` hosts opened windows itself (`virtual_desktop::Desk::drain_opened`).
        guard args.desktopPath == nil else { return nil }
        // `windows.extend(flatten(take_opened()))`: windows the factory opened are selectable too.
        let factoryOpened = RuneMultiWindow.flatten(RuneMultiWindow.takeOpened())
        let openedGuard = HeadlessOpenedGuard()
        defer { withExtendedLifetime(openedGuard) {} }
        let all = flat + factoryOpened
        try RuneMultiWindow.validate(all)
        let staticKeys = all.map(\.key)
        guard try !factoryOpened.isEmpty || wantsPool(args, staticKeys: staticKeys, hasShared: all.contains(where: \.isShared)) else { return nil }
        if args.listWindows && args.sceneName == nil {
            for key in staticKeys { print(key) }
            return HeadlessRunner.Output(
                finalFrame: Frame(width: 1, height: 1, rgba: [0, 0, 0, 255]),
                treeJSON: Data("{}".utf8),
                windowKeys: staticKeys
            )
        }
        return try runPool(all, args: args) {
            MultiWindowError.unknownWindow(key: args.windowName ?? "", available: staticKeys)
        }
    }

    /// Runs a headless session over `windows` (window 0 takes `--scene`), hosting windows opened
    /// with `openWindow` and capturing the one `--window KEY` selects (`run_headless_pool`).
    static func runPool(
        _ windows: [AnyWindowSpec],
        args: ToolingArgs,
        standardError: FileHandle = .standardError,
        missingWindow: @escaping () -> any Error
    ) throws -> HeadlessRunner.Output {
        let openedGuard = HeadlessOpenedGuard()
        defer { withExtendedLifetime(openedGuard) {} }
        try args.checkCaptureArguments()
        if args.htmlPath != nil || args.listScenes {
            throw missingWindow()
        }
        for (flag, set) in [("--video", args.videoPath != nil), ("--strip", args.stripPath != nil),
                            ("--trace", args.tracePath != nil), ("--cpu-boot", args.cpuBootDirectory != nil)] where set {
            throw ToolingError.invalidArgument("\(flag) is not supported while headless hosts windows opened with openWindow")
        }
        let scale = max(0.5, args.pixelScale)
        let dark = args.darkOverride ?? true
        let steps = try scriptSteps(args)
        let wake = HeadlessWakeSignal()
        let desktop = VirtualDesktop.single(scale: Double(scale))
        // `run_headless_windows_selected`: the selected window takes `--scene` unless it shares
        // another window's state, when window 0 (its primary) does.
        let selectedIndex = args.windowName.flatMap { key in windows.firstIndex { $0.key == key } }
        let sceneIndex = selectedIndex.map { windows[$0].isShared ? 0 : $0 } ?? 0
        let initial: [any HeadlessPoolWindow] = windows.enumerated().compactMap { i, w in
            let config = HeadlessPoolWindowConfig(args: args, selected: args.windowName.map { $0 == w.key } ?? (i == 0),
                                                  applyScene: i == sceneIndex, scale: scale, dark: dark, wake: wake)
            return w.intoHeadless(config)
        }
        let pool = HeadlessWindowPool(windows: initial, args: args, desktop: desktop, scale: scale, dark: dark,
                                      wake: wake, standardError: standardError)
        defer { for w in pool.windows { w.finishRun(standardError: standardError) } }
        if args.listWindows {
            for w in pool.windows { print(w.key) }
            return HeadlessRunner.Output(
                finalFrame: Frame(width: 1, height: 1, rgba: [0, 0, 0, 255]),
                treeJSON: Data("{}".utf8),
                windowKeys: pool.windows.map(\.key)
            )
        }
        return try HeadlessPoolLoop(pool: pool, args: args, steps: steps, desktop: desktop, scale: scale,
                                    standardError: standardError, missingWindow: missingWindow).run()
    }
}

/// The frame loop of a pool run (`run_headless_pool` body + `capture.rs` output sink).
private struct HeadlessPoolLoop {
    let pool: HeadlessWindowPool
    let args: ToolingArgs
    let steps: [ScriptStep]
    let desktop: VirtualDesktop
    let scale: Float
    let standardError: FileHandle
    let missingWindow: () -> any Error

    private func writeData(_ data: Data, to path: String) throws {
        let url = URL(fileURLWithPath: path)
        let dir = url.deletingLastPathComponent()
        if !dir.path.isEmpty {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try data.write(to: url, options: .runeOutput)
    }

    func run() throws -> HeadlessRunner.Output {
        var marks: [String: Double] = [:]
        for step in steps {
            if case .mark(let name) = step.action, !name.isEmpty, marks[name] == nil { marks[name] = step.t }
        }
        let fps = max(1.0, args.fps)
        let dt = 1.0 / fps
        let atTime: Double? = try {
            if let expr = args.atMarkExpr { return try ToolingArgs.resolveMarkTime(expr, marks: marks) }
            if let m = args.atMark {
                guard let base = marks[m.name] else {
                    throw ToolingError.unknownMark(name: m.name, known: marks.keys.sorted())
                }
                return max(0.0, base + m.offset)
            }
            return args.atTime
        }()
        let startTime: Double = try {
            if let expr = args.startMarkExpr { return try ToolingArgs.resolveMarkTime(expr, marks: marks) }
            if let m = args.startMark {
                guard let base = marks[m.name] else {
                    throw ToolingError.unknownMark(name: m.name, known: marks.keys.sorted())
                }
                return max(0.0, base + m.offset)
            }
            return args.startTime
        }()
        let treeFrames: [(frame: Int, index: Int)] = try args.treeAt.enumerated().map { idx, spec in
            let t: Double
            switch spec {
            case .seconds(let s): t = s
            case .mark(let expr): t = try ToolingArgs.resolveMarkTime(expr, marks: marks)
            }
            return (max(0, Int((t * fps).rounded())), idx)
        }
        // `Timeline::of`.
        let startFrame = max(0, Int((startTime * fps).rounded()))
        let scriptEnd = steps.last?.t ?? 0.0
        let dumpDir = args.outDir ?? args.framesDir
        let autoFrames = max(0, Int(((marks["end"] ?? (scriptEnd + 1.0)) * fps).rounded()) - startFrame) + 1
        let frames: Int = {
            if let n = args.frameCount { return n }
            if let d = args.durationOverride { return max(1, Int((d * fps).rounded())) }
            if args.durationAuto || dumpDir != nil { return autoFrames }
            return 0
        }()
        let snapT = atTime ?? (frames > 0 ? Double(startFrame + frames - 1) * dt : (steps.isEmpty ? 0.0 : scriptEnd + 1.0))
        let snapFrame = max(0, Int((snapT * fps).rounded()))
        let maxTree = treeFrames.map(\.frame).max() ?? 0
        let lastFrame = max(snapFrame, startFrame + max(frames, 1) - 1, maxTree)

        let fallbackSize = pool.capture.map { pool.windows[$0].viewport } ?? Vec2(800, 600)
        HeadlessRun.publish(HeadlessRun(
            scriptPath: args.scriptArg,
            events: HeadlessRunner.headlessEvents(from: steps),
            scale: scale,
            fps: Float(fps),
            size: fallbackSize,
            start: Double(startFrame) * dt,
            frames: frames,
            end: Double(lastFrame) * dt
        ))
        if let dumpDir {
            try FileManager.default.createDirectory(atPath: dumpDir, withIntermediateDirectories: true)
        }

        var boundCapture: Int? = nil
        func rebindCapture() throws {
            guard boundCapture != pool.capture else { return }
            if let old = boundCapture { pool.windows[old].bindCapture(nil) }
            if let cap = pool.capture {
                pool.windows[cap].bindCapture(try OffscreenGPURenderer.selected(for: args))
            }
            boundCapture = pool.capture
        }
        try rebindCapture()

        // Events at t = 0 find keys and hit elements in a laid-out first frame.
        if let first = steps.first(where: { step in
            switch step.action { case .mark, .selectWindow: false; default: true }
        }), first.t <= 1e-9 {
            pool.drainAll(args: args, desktop: desktop, t: 0.0, currentFrame: nil)
            for w in pool.windows where !w.finished { w.step(dt: 0.0, desktop: desktop, realT: 0.0) }
            pool.drainOpened(args: args, desktop: desktop, currentFrame: nil, startup: false)
        }

        var next = 0
        var snapshot: Frame? = nil
        var snapTree: Data? = nil
        var treeAtPaths: [String] = []
        var dumped = 0
        #if !os(WASI)
        let wallStart = Date()
        #endif
        for k in 0...lastFrame {
            let realT = Double(k) * dt
            #if !os(WASI)
            if args.realtime {
                guard let bounded = HeadlessRunner.boundedDurationSeconds(realT) else {
                    throw ToolingError.invalidArgument("--realtime frame \(k): \(realT) s is beyond the clock")
                }
                let deadline = wallStart.addingTimeInterval(bounded)
                while true {
                    let remaining = deadline.timeIntervalSinceNow
                    if remaining <= 0 { break }
                    if pool.wake.wait(timeout: remaining) {
                        pool.drainAll(args: args, desktop: desktop, t: realT, currentFrame: k)
                    }
                }
            }
            #endif
            while next < steps.count && steps[next].t <= realT + 1e-9 {
                let step = steps[next]
                next += 1
                if case .selectWindow(let key) = step.action {
                    try pool.selectWindow(key)
                    continue
                }
                if case let .awaitKey(key, waitS) = step.action {
                    try awaitKey(key, waitS: waitS, realT: realT, k: k)
                    continue
                }
                let (target, point) = try pool.resolveScriptTarget(step)
                switch step.action {
                case .mark(let name):
                    if args.realtime { RuneStandardIO.output("rune-mark \(name) \(step.t)\n") }
                case .reopen:
                    for w in pool.windows where !w.finished { w.runReopen() }
                case .power(let ev):
                    for w in pool.windows where !w.finished { w.runPower(ev) }
                case .closeRequest:
                    pool.windows[target].closeRequested()
                case .quitRequest, .quitRequestWithReason:
                    let reason: QuitReason = if case .quitRequestWithReason(let r) = step.action { r } else { .user }
                    for w in pool.windows where !w.finished {
                        if w.runQuitRequest(reason) == .defer { break }
                    }
                case .openUrl(let url):
                    pool.windows[target].runOpenUrl(url)
                case .openFiles(let urls):
                    pool.windows[target].runOpenFiles(urls)
                case .shortcut(let chord):
                    for i in pool.probeOrder() where pool.windows[i].fireShortcut(chord) { break }
                case .popupPick(let picked):
                    let i = pool.probeOrder().first { pool.windows[$0].popupOpen } ?? target
                    try pool.windows[i].resolvePopup(picked)
                case .fileDialogAnswer(let url):
                    let i = pool.probeOrder().first { pool.windows[$0].fileDialogOpen } ?? target
                    try pool.windows[i].resolveFileDialog(url)
                case .fileDialogFiles(let urls):
                    let i = pool.probeOrder().first { pool.windows[$0].fileDialogOpen } ?? target
                    try pool.windows[i].resolveFileDialogFiles(urls)
                default:
                    pool.windows[target].scriptInput(step, at: point, scale: scale)
                }
                pool.drainOpened(args: args, desktop: desktop, currentFrame: k, startup: false)
            }

            // Frame 0 has drawn: a window runs `on_ready` after its first frame.
            var ranReady = false
            for w in pool.windows where w.hasOnReady {
                let readyNow = w.openedOnFrame.map { k == $0 + 1 } ?? (k == 1)
                if readyNow {
                    w.runOnReady()
                    ranReady = true
                }
            }
            if ranReady { pool.drainOpened(args: args, desktop: desktop, currentFrame: k, startup: false) }

            pool.drainAll(args: args, desktop: desktop, t: realT, currentFrame: k)
            var bg = 0
            while bg < pool.windows.count {
                if pool.capture != bg {
                    let w = pool.windows[bg]
                    let step = (k == 0 || w.openedOnFrame == k) ? 0.0 : dt
                    w.step(dt: step, desktop: desktop, realT: realT)
                }
                bg += 1
            }
            pool.drainAll(args: args, desktop: desktop, t: realT, currentFrame: k)
            try rebindCapture()

            guard let cap = pool.capture else {
                if (k == snapFrame && (args.snapPath != nil || args.treePath != nil)) || treeFrames.contains(where: { $0.frame == k }) {
                    throw missingWindow()
                }
                continue
            }
            let win = pool.windows[cap]
            let firstFrame = k == 0 || win.openedOnFrame == k
            win.step(dt: firstFrame ? 0.0 : dt, desktop: desktop, realT: realT)
            let isSnap = k == snapFrame
            let treeIndices = treeFrames.filter { $0.frame == k }.map(\.index)
            if args.settle && (isSnap || !treeIndices.isEmpty) {
                win.settlePasses(at: realT)
            }
            if isSnap || !treeIndices.isEmpty {
                let data = try win.treeJSONData(realTime: realT, settle: nil)
                if isSnap {
                    snapTree = data
                    if let path = args.treePath { try writeData(data, to: path) }
                }
                if let base = args.treePath {
                    for idx in treeIndices {
                        let path = treeAtPath(base, index: idx)
                        try writeData(data, to: path)
                        treeAtPaths.append(path)
                    }
                }
            }
            if isSnap && args.snapPath != nil {
                snapshot = try win.capture()
            }
            if let dumpDir, k >= startFrame, dumped < frames {
                if dumped.isMultiple(of: max(1, args.stripEvery ?? 1)) {
                    let frame = try snapshot.flatMap { isSnap ? $0 : nil } ?? win.capture()
                    try frame.writePNG(to: URL(fileURLWithPath: dumpDir).appendingPathComponent(String(format: "frame_%04d.png", dumped)))
                }
                dumped += 1
            }
            pool.drainAll(args: args, desktop: desktop, t: realT, currentFrame: k)
            // `b7c08e2ae`: catch up visible windows the capture window dirtied through shared state.
            for _ in 0..<4 {
                var stepped = false
                for (i, w) in pool.windows.enumerated() where pool.capture != i && w.needsCatchUp {
                    w.step(dt: 0.0, desktop: desktop, realT: realT)
                    stepped = true
                }
                if !stepped { break }
                pool.drainAll(args: args, desktop: desktop, t: realT, currentFrame: k)
            }
        }

        guard let cap = pool.capture else { throw missingWindow() }
        let win = pool.windows[cap]
        let finalFrame = try snapshot ?? win.capture()
        let treeData: Data
        if let snapTree {
            treeData = snapTree
        } else {
            treeData = try win.treeJSONData(realTime: Double(lastFrame) * dt, settle: nil)
            if let path = args.treePath { try writeData(treeData, to: path) }
        }
        if let snapPath = args.snapPath {
            try finalFrame.writePNG(to: URL(fileURLWithPath: snapPath))
        }
        return HeadlessRunner.Output(
            finalFrame: finalFrame,
            treeJSON: treeData,
            frameCount: dumped,
            marks: marks,
            windowKeys: pool.windows.map(\.key),
            treeAtPaths: treeAtPaths
        )
    }

    /// Waits up to `waitS` wall seconds for an element keyed `key` in any visible window, pumping
    /// zero-dt frames with the clock stopped (`await_key_in_pool`).
    private func awaitKey(_ key: String, waitS: Double, realT: Double, k: Int) throws {
        if pool.anyHasKey(key) { return }
        let startNs = RuneExecutionContext.uptimeNanoseconds
        let deadlineNs = try HeadlessRunner.waitUntil(startNs: startNs, seconds: waitS)
        while true {
            pool.drainAll(args: args, desktop: desktop, t: realT, currentFrame: k)
            for w in pool.windows where !w.finished { w.step(dt: 0.0, desktop: desktop, realT: realT) }
            pool.drainOpened(args: args, desktop: desktop, currentFrame: k, startup: false)
            if pool.anyHasKey(key) { return }
            let nowNs = RuneExecutionContext.uptimeNanoseconds
            if nowNs >= deadlineNs {
                throw ToolingError.invalidArgument("script: no element with key \"\(key)\" after \(waitS) s")
            }
            pool.wake.wait(timeout: min(Double(deadlineNs - nowNs) / 1_000_000_000.0, 0.02))
        }
    }
}

