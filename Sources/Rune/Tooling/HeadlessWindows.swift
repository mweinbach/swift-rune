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
        return RuneMultiWindow.flattenWithOverlays(out)
    }
}

// MARK: - Hosted window (`HostedWindow`)

/// What one window asked of the pool while draining its requests (`WindowChanges`).
internal struct HeadlessWindowChanges {
    var front = false
    var keys = false
    var quit = false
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
    #if canImport(Metal)
    var initialGpu: ExternalGpu? { get }
    #endif
    #if !os(WASI)
    func makeInspectionWindow() -> InspectionWindow
    var inspectionWake: InspectionWake? { get }
    #endif
    var key: String { get }
    var frameSink: (any FrameSink)? { get }
    var hasCompositor: Bool { get }
    var skipsRender: Bool { get }
    var gpuFrameSink: (any GpuFrameSink)? { get }
    var life: DesktopWindowLife { get }
    var onTop: Bool { get }
    var zRank: Int { get }
    var clickThrough: Bool { get }
    var openedOnFrame: Int? { get set }
    var hasOnReady: Bool { get }
    /// The window's viewport in points (`HostedWindow::size`, tracking resizes).
    var viewport: Vec2 { get }
    func startOnDesktop(_ desktop: VirtualDesktop)
    func drainRequests(desktop: VirtualDesktop, t: Double, isCapture: Bool) -> HeadlessWindowChanges
    var pending: Bool { get }
    var idle: Bool { get }
    var textIdleOwed: Bool { get }
    func runTextIdleTurn()
    /// Steps the window `dt` seconds and builds its frame (`HeadlessApp::frame` / `step_background`).
    func step(dt: Double, desktop: VirtualDesktop, realT: Double)
    func sample(dt: Double, offset: Double, desktop: VirtualDesktop, realT: Double, presenting: Bool)
    func windowFocus(_ focused: Bool)
    func close()
    func closeRequested()
    func runReopen()
    func runPower(_ event: PowerEvent)
    var quitWindow: HeadlessQuitWindow { get }
    func runOpenUrl(_ url: String)
    func runOpenFiles(_ urls: [URL])
    func runShare(_ content: SharedContent)
    func runClipboardChange()
    func runService(_ message: String, input: ServiceInput)
    func applyPreferences(_ patch: HeadlessLivePreferences)
    func runOnReady()
    func fireShortcut(_ chord: Chord) -> Bool
    func fireMenu(_ selector: String) throws
    var popupOpen: Bool { get }
    var fileDialogOpen: Bool { get }
    var userPresenceOpen: Bool { get }
    func resolveUserPresence(_ answer: UserPresenceEvent) throws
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
    var recordingRenderer: OffscreenGPURenderer? { get }
    func prepareCapture(_ args: ToolingArgs, canDefer: Bool, sink: (any GpuFrameSink)?, driver: GpuSinkDriver?) throws -> GpuSinkDriver?
    func beginGPUFrame(_ capture: HeadlessGpuCapture) throws
    func drawGPUFrame(_ capture: HeadlessGpuCapture, shutter: Bool, last: Bool,
                      exposure: inout ShutterAccumulator) throws -> GpuFrameOutput
    func endGPUFrame()
    func resolveCaptureRects(args: ToolingArgs, hasSink: Bool, clip: inout HeadlessClip,
                             trace: ToolingTraceWriter?, snapshot: Bool) throws -> CapturePixelRect?
    func paintCPU(at index: Int, snapshot: Bool, updateNs: UInt64) throws
    func captureGPU(_ pixels: Frame) throws
    func trace(_ trace: ToolingTraceWriter, time: Double, cpuMs: Double)
    func snapshotRect(_ frame: Frame, args: ToolingArgs) throws -> CapturePixelRect?
    func chromeLights() -> [[Float]]?
    func chromeOverlaps(lights: [[Float]], standardError: FileHandle) -> [String]
    var surfaceDark: Bool { get }
    var srgbBlend: Bool { get }
    func capture() throws -> Frame
    func snapshotCrop(_ frame: Frame, args: ToolingArgs) throws -> Frame
    func lockClipCrop(_ frame: Frame, args: ToolingArgs, hasSink: Bool, clip: inout HeadlessClip,
                      trace: ToolingTraceWriter?) throws
    func treeJSONData(realTime: Double, settle: HeadlessRunner.SettleOutcome?) throws -> Data
    func settle(at realT: Double, desktop: VirtualDesktop, wake: HeadlessWakeSignal,
                waitReady: Bool, presenting: Bool, drain: () -> Void) -> HeadlessRunner.SettleOutcome?
    func finishRun(standardError: FileHandle)
    /// `Tx.openSharedWindow` / `AppHandle.openSharedWindow` queued windows over this window's state
    /// (`HeadlessApp::has_pending_shared_windows`, `b7c08e2ae`).
    var hasPendingSharedWindows: Bool { get }
    func takePendingSharedWindows() -> [AnyWindowSpec]
    /// A shared-state write from another window left this one dirty (`needs_commit`, `b7c08e2ae`).
    var needsCatchUp: Bool { get }
    func beginProfile(_ profile: HeadlessFrameProfile)
    func finishProfile(_ profile: HeadlessFrameProfile, frame: Int, events: Int, moving: Bool)
    var hasDragTarget: Bool { get }
}

extension HeadlessPoolWindow {
    var zRank: Int { onTop ? 1 : 0 }
    var visible: Bool { life.isShown }
    var finished: Bool { life.isFinished }
    /// Keyboard focus may land here (`HostedWindow::can_key`).
    var canKey: Bool { life.isShown && !clickThrough }
}

/// Builds a pool window from a type-erased host entry (`AnyWindowSpec::into_headless`).
internal protocol HeadlessPoolHostable {
    func makeHeadlessPoolWindow(_ config: HeadlessPoolWindowConfig) throws -> any HeadlessPoolWindow
}

extension TypedHostedWindowEntry: HeadlessPoolHostable {
    func makeHeadlessPoolWindow(_ config: HeadlessPoolWindowConfig) throws -> any HeadlessPoolWindow {
        var own = try spec.tryResolveArgs {
            inheritedHeadlessArgs(config.args, selected: config.selected, applyScene: config.applyScene)
        }
        if !config.selected { own.stageSize = nil }
        if own.sceneName != nil {
            let names = spec.appSpec.sceneRegistry.names
            try RuneStartup.validateScene(own, names: names)
        }
        let hosted = HeadlessHostedWindow(spec: spec, handle: handle, secondary: secondary,
                                          config: config, resolvedArgs: own)
        try hosted.runtime.attachWindowPlayground(spec, args: own, windowed: false)
        return hosted
    }
}

extension AnyWindowSpec {
    /// This window as a hosted window inside a non-`--desktop` headless run
    /// (`AnyWindowSpec::into_headless`); `nil` for a spec without an `AppWindowSpec`.
    internal func intoHeadless(_ config: HeadlessPoolWindowConfig) throws -> (any HeadlessPoolWindow)? {
        guard let hostable = nativeHostEntry as? HeadlessPoolHostable else { return nil }
        return try hostable.makeHeadlessPoolWindow(config)
    }
}

/// `inherited_headless_args`: only the selected window takes `--size`, and only the scene window
/// takes `--scene`, `--playground` and `--variant`.
internal func inheritedHeadlessArgs(_ args: ToolingArgs, selected: Bool, applyScene: Bool) -> ToolingArgs {
    var inherited = args
    if !selected {
        inherited.viewportOverride = nil
    }
    if !selected || !applyScene { inherited.stageSize = nil }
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
    #if !os(WASI)
    let inspectionWake: InspectionWake?
    private let inspectDenyInput: Bool

    func makeInspectionWindow() -> InspectionWindow {
        let window = InspectionWindow(key: key, target: runtime, inputDenied: inspectDenyInput, headless: true)
        let surface = InspectionSurface(runtime, compositor: paint.compositor, gpu: gpu)
        window.compositorAnimating = { surface.animating }
        window.drawSurface = { [weak self] now, dt, readback in
            guard let self else { throw CaptureError.windowClosed }
            self.runtime.applyOffscreenAppearance()
            self.stepWindowFrame(at: now)
            let pixels = try surface.draw(at: now, dt: dt, readback: readback,
                                          reportingTo: self.paint, key: self.key)
            self.takeWindowFrame(at: now, dt: Double(dt))
            return pixels
        }
        window.fireMenu = { [weak self] item in
            guard let self else { throw MenuError.notRunning }
            try self.fireMenu(item)
        }
        window.onEvent = { [weak self, weak window] step in
            guard let self, let window else { throw InspectionFailure("window closed", code: .window) }
            switch step.action {
            case .reopen: self.runReopen()
            case .power(let event): self.runPower(event)
            case .clipboardChange: self.runClipboardChange()
            case .openUrl(let url): self.runOpenUrl(url)
            case .openFiles(let files): self.runOpenFiles(files)
            case .share(let content): self.runShare(content)
            case let .service(message, input): self.runService(message, input: input)
            case .closeRequest:
                self.closeRequested()
                window.visible = self.visible
                if self.finished { window.finish() }
            default: return false
            }
            return true
        }
        return window
    }
    #endif
    let key: String
    let runtime: Runtime<State>
    // Keep only the settings used after startup. Retaining the factory
    // would keep a closed child's compositor alive for the whole pool.
    private let appShared: AppShared<State>?
    private let initialPosition: (Int32, Int32)?
    private let settleState: ((State) -> Bool)?
    private let settleTimeout: Double
    let frameSink: (any FrameSink)?
    let gpuFrameSink: (any GpuFrameSink)?
    #if canImport(Metal)
    let initialGpu: ExternalGpu?
    #endif
    private var captureAttempt: FrameRedraw<State>?
    private let paint: HeadlessWindowPaint<State>
    private let overlayHost: HeadlessOverlay<State>?
    private var reports: FrameReports<State>? { paint.reports }
    private let handle: WindowHandle?
    private(set) var life: DesktopWindowLife
    private let keepRunning: Bool
    private let releasesGpuWhenClosed: Bool
    private(set) var onTop: Bool
    private let windowClickThrough: Bool
    var clickThrough: Bool { overlayHost?.clickThrough ?? windowClickThrough }
    var zRank: Int { overlayHost?.zRank ?? (onTop ? 1 : 0) }
    private var onReady: ((WindowHandle) -> Void)?
    var openedOnFrame: Int?
    private var pointer: ScriptPointer
    private var limits: ((Float, Float), (Float, Float)?)
    private var frameMotion = HeadlessWindowFrameMotion()
    private let scale: Float
    private var shortcutGuard: ShortcutGuard?
    private let onCloseRequestHook: ((inout State, inout Tx) -> CloseResponse)?
    let quitWindow: HeadlessQuitWindow
    private let onPowerHook: ((inout State, PowerEvent, inout Tx) -> Void)?
    private let onOpenFilesHook: ((inout State, [URL], inout Tx) -> Void)?
    private weak var gpu: OffscreenGPURenderer?
    private var ownedGPU: OffscreenGPURenderer?
    private var deferredGPU: ToolingArgs?
    var hasCompositor: Bool { paint.compositor != nil }
    var skipsRender: Bool { deferredGPU != nil }
    private var lastScene: RefScene?
    private var lastRenderFrame: RenderFrame?
    private var surfaces: Result<[RefSurfaceDraw], any Error> = .success([])
    private var origin: Vec2 = .zero
    private var placement = HeadlessPlacement()
    private var exposureOffset: Double = 0
    private var cpuBoot: CpuBootCapture?
    private let chrome: Chrome
    private let titlebar: Titlebar?
    private let borderless: Bool

    init(spec: AppWindowSpec<State>, handle: WindowHandle?, secondary: Bool,
         config: HeadlessPoolWindowConfig, resolvedArgs: ToolingArgs? = nil) {
        let args = config.args
        let own = resolvedArgs ?? spec.resolveArgs {
            inheritedHeadlessArgs(args, selected: config.selected, applyScene: config.applyScene)
        }
        let scale = max(0.5, config.scale)
        let physical: Vec2? = spec.options.physicalSize.map { Vec2(Float($0.0) / scale, Float($0.1) / scale) }
        let size: Vec2 = config.selected
            ? (own.viewportOverride ?? physical ?? spec.appSpec.size)
            : (physical ?? spec.appSpec.size)
        self.key = spec.key
        self.appShared = spec.appShared
        self.initialPosition = spec.options.position
        self.chrome = spec.chrome
        self.titlebar = spec.titlebar
        self.borderless = spec.options.borderless || spec.chrome.borderless
        self.settleState = spec.appSpec.settleState
        self.settleTimeout = spec.appSpec.settleTimeout ?? 2
        self.frameSink = spec.appSpec.frameSink
        self.gpuFrameSink = spec.appSpec.gpuFrameSink
        #if canImport(Metal)
        self.initialGpu = spec.externalGpu
        #endif
        self.paint = HeadlessWindowPaint(spec: spec, key: spec.key)
        self.overlayHost = spec.headlessOverlay
        self.handle = handle
        self.scale = scale
        self.keepRunning = spec.keepRunning || secondary
        self.releasesGpuWhenClosed = spec.releasesGpuWhenClosed && !spec.macosWindow.launcher
        self.onTop = spec.options.alwaysOnTop
        self.windowClickThrough = spec.options.clickThrough
        // An inspection controlled by a duration can start without --realtime.
        let live = args.realtime || (args.inspectSocket != nil && args.isHeadlessRequested)
        self.onReady = live ? spec.onReady : nil
        self.onCloseRequestHook = spec.onCloseRequest
        self.onPowerHook = spec.onPower
        self.onOpenFilesHook = spec.onOpenFiles
        HeadlessRunner.registerFonts(spec.appSpec.fonts)

        let wake = config.wake
        #if !os(WASI)
        let signal = args.inspectSocket.map { _ in InspectionWake() }
        self.inspectionWake = signal
        self.inspectDenyInput = spec.options.inspectDenyInput
        let waker = Waker { signal?.signal(); wake.notify() }
        #else
        let waker = Waker { wake.notify() }
        #endif
        var initTx = Tx()
        Credentials.noteHeadlessRuntime()
        let appSpec = spec.appSpec
        let (initial, sceneSetup, sceneWindows) = withSceneSetupWindows {
            withSceneClock(SceneClock(now: 0.0, dt: 0.0)) { () -> State in
                var s = appSpec.makeState()
                if let name = own.sceneName, let apply = appSpec.sceneRegistry[name] {
                    apply(&s, &initTx)
                }
                return s
            }
        }
        let rt = spec.headlessOverlay?.runtime ?? Runtime<State>(
            state: initial,
            viewport: size,
            pixelScale: scale,
            systemDark: own.darkOverride ?? appSpec.dark ?? config.dark,
            reducedMotion: own.reducedMotion,
            waker: waker,
            onKey: appSpec.onKey,
            view: appSpec.view
        )
        if spec.headlessOverlay != nil {
            rt.state = initial
            rt.setViewport(spec.appSpec.size, pixelScale: scale)
            rt.setSystemDark(own.darkOverride ?? config.dark)
            rt.reducedMotion = own.reducedMotion
        }
        // The pool elects the key window after all startup windows exist.
        // Other windows start inactive and receive no synthetic blur.
        rt.windowFocused = false
        rt.kitHooks.windowFocused = false
        rt.headlessPoolOwnsOverlays = true
        rt.seedWindowAppearance(spec.colorScheme, override: own.darkOverride)
        if spec.headlessOverlay == nil {
            rt.setHeadlessChrome(spec.chrome, titlebar: spec.titlebar,
                                 borderless: spec.options.borderless || spec.chrome.borderless)
        }
        rt.windowTitle = appSpec.title
        rt.srgbBlend = appSpec.srgbBlend
        rt.configureFamilyFeatures(appSpec.familyFeatureDefaults)
        rt.registeredScenes = appSpec.sceneRegistry
        rt.setMaxNativeMaterials(spec.maxNativeMaterials)
        rt.gpuLossPolicy = spec.gpuLossPolicy
        if let strictKeys = appSpec.strictKeys { rt.setStrictKeys(strictKeys) }
        rt.poll = appSpec.poll
        rt.setOnClockChange(appSpec.onClockChange)
        rt.prepareForHeadlessFrames()
        if args.tracePath != nil && rt.traceChannels == nil { rt.traceChannels = [:] }
        if config.selected && args.treePath != nil { rt.enableKeyWarnings() }
        rt.turnHooks = appSpec.turnHooks
        rt.setWindowKey(spec.key)
        rt.onAppFileDrop = appSpec.onFileDrop
        rt.onFileDrop = appSpec.onFileDropPhase
        rt.fitHeight = spec.fitContentHeight
        rt.fitWindowState.anchor = spec.options.resizeAnchor
        rt.applyCapturePresets()
        rt.sharedWindowOwner = spec.appShared
        rt.applyTx(initTx, at: 0.0, markDirtyIfNotLiveOnly: false)
        spec.configureRuntime?(rt)
        rt.sharedWindowSettings = SharedWindowSettings(spec)
        rt.seedSystemChrome(spec.systemChrome)
        if let handle { rt.attachSystemChromeHandle(handle) }
        if let hook = spec.onClose { rt.onClose = hook }
        rt.onWindowEvent = spec.onWindowEvent
        rt.installPointerMap(spec.pointerMap)
        rt.installPopupMenus(from: spec)
        if let keymap = spec.initialKeymap { rt.setKeymap(keymap) }
        rt.onEdrHeadroom = spec.onEdrHeadroom
        // `b7c08e2ae`: a primary app with `App.sharedWindow` windows shares its state with them.
        rt.linkPrimarySharedState(owner: spec.appShared, waker: waker)
        rt.textDisplayPolicy = own.applyingTextDisplayOverrides(to: spec.textDisplayPolicy)
        if let mode = own.fontSmoothing ?? args.fontSmoothing {
            rt.fontSmoothing = mode
        }
        if let onQuit = spec.onQuit { rt.onQuit = onQuit }
        if let onReopen = spec.onReopen { rt.onReopen = onReopen }
        rt.onShare = spec.onShareHook
        if let onOpenUrl = spec.onOpenUrl { rt.onOpenUrl = onOpenUrl }
        if let hook = spec.onClipboardChange { rt.onClipboardChange = hook }
        if let hook = spec.onFrameLanded { rt.onFrameLanded = hook }
        rt.serviceHandlers = spec.serviceHandlers
        own.initialPreferences(inheriting: args).apply(to: rt)
        rt.windowResting = true
        rt.mergeSceneSetup(sceneSetup)
        rt.mergeSceneWindows(sceneWindows)
        self.runtime = rt
        quitWindow = HeadlessQuitWindow(rt, request: spec.effectiveOnQuitRequest,
                                       cleanup: spec.onQuitCleanupHook,
                                       keepVisible: spec.keepVisibleDuringQuitCleanupEnabled)
        rt.windowEffects.transparent = spec.options.transparent
        if let appShared {
            AppMenuBridge.attach(spec.menuItems, to: appShared, headless: true)
            shortcutGuard = ShortcutGuard.attach(shared: appShared, wake: waker, headless: true)
            appShared.setWaker(waker)
        }
        let ((), setupSceneSetup, setupWindows) = withSceneSetupWindows {
            withSceneClock(SceneClock(now: 0.0, dt: 0.0)) {
                rt.runInitialSetup(appSpec.setupState, then: appSpec.setup, waker: waker)
            }
        }
        rt.mergeSceneSetup(setupSceneSetup)
        rt.mergeSceneWindows(setupWindows)
        // Headless windows have no native minimum. Only application-specified
        // constraints participate in the virtual frame and content-fit math.
        self.limits = spec.options.sizeLimits(appMin: appSpec.minSize.map { ($0.x, $0.y) } ?? (0, 0))
        if rt.fitHeight {
            let fitted = WindowFrame.clampSize((size.x, rt.contentHeight()), min: limits.0, max: limits.1)
            rt.setViewport(Vec2(fitted.0, fitted.1), pixelScale: scale)
        }
        self.pointer = ScriptPointer(resizeFrom: rt.viewport)
        self.life = spec.options.visible ? .shown : .unopened
        quitWindow.pauseHost = { [weak self] keepVisible in
            self?.onReady = nil
            if !keepVisible { self?.hide() }
        }
        quitWindow.finishHost = { [weak self] in
            guard let self, !self.life.isFinished else { return }
            self.hide()
            self.finishHost()
        }
        if let overlay = spec.headlessOverlay {
            overlay.prepare(selected: config.selected, area: config.selected ? own.viewportOverride : nil, wake: waker)
            syncOverlayLife(overlay)
        }
    }

    private func syncOverlayLife(_ overlay: HeadlessOverlay<State>) {
        if overlay.finished {
            life.hide()
            life.finish()
        } else if overlay.drawing {
            life.show()
        } else {
            life.hide()
        }
    }

    var hasOnReady: Bool { onReady != nil }
    var viewport: Vec2 { runtime.viewport }

    func startOnDesktop(_ desktop: VirtualDesktop) {
        if let overlayHost {
            overlayHost.resolve(desktop, at: 0, scale: scale)
            origin = runtime.windowOrigin
            pointer = ScriptPointer(resizeFrom: runtime.viewport)
            return
        }
        let opened = desktop.openAt(position: initialPosition, size: (runtime.viewport.x, runtime.viewport.y))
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
        runtime.cancelAfterPresented()
        _ = runtime.keysLost(at: runtime.currentTime)
        runtime.cancelPopups()
        runtime.cancelFileDialogs(at: runtime.currentTime)
        runtime.cancelShares(at: runtime.currentTime)
        runtime.cancelUserPresence()
        runtime.cancelPointer(at: runtime.currentTime)
        if releasesGpuWhenClosed {
            lastScene = nil
            lastRenderFrame = nil
            surfaces = .success([])
            paint.releaseHidden()
            runtime.releaseHidden()
        } else {
            runtime.dropImages()
        }
    }

    func closeRequested() {
        if overlayHost != nil || quitWindow.closing { return }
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
        guard !quitWindow.closing else { return }
        if let overlayHost {
            overlayHost.handle.close()
            syncOverlayLife(overlayHost)
            return
        }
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
            runtime.cancelShares(at: runtime.currentTime)
            runtime.cancelUserPresence()
            runtime.closeFrameCaptureHost()
            runtime.cancelAfterPresented()
            finishHost()
        }
        runtime.clearShellRequests()
    }

    private func finishHost() {
        handle?.markClosed()
        appShared?.closeHost()
        onReady = nil
        life.finish()
        shortcutGuard?.close()
        shortcutGuard = nil
        paint.close()
        // Only this window detaches. The shared application state can outlive it.
        runtime.unlinkSharedState()
    }

    private func request(_ req: AppWindowRequest, _ changes: inout HeadlessWindowChanges) {
        switch req {
        case .open where life.isFinished || quitWindow.closing, .show where life.isFinished || quitWindow.closing:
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
        if let point = placement.apply(runtime, desktop: desktop, latest: place, at: t) { origin = point }
    }

    func drainRequests(desktop: VirtualDesktop, t: Double, isCapture: Bool) -> HeadlessWindowChanges {
        var changes = HeadlessWindowChanges()
        guard !finished else { return changes }
        defer { runtime.publishHeadlessSystemChrome(to: handle) }
        if let overlayHost {
            let requests = overlayHost.drain(desktop, at: t, scale: scale)
            origin = runtime.windowOrigin
            syncOverlayLife(overlayHost)
            if !life.isShown {
                runtime.cancelPopups()
                runtime.refuseFileDialog(OverlayFileDialogs.hiddenReason, at: t)
            }
            changes.front = requests.front
            changes.keys = requests.keys
            return changes
        }
        if let appShared {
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
        for request in handle?.takeExtendedHeadless() ?? [] {
            switch request {
            case .setLogicalPosition(let x, let y):
                origin = Vec2(Float(x), Float(y))
                _ = runtime.setWindowOrigin(origin)
            case .setSizeLimits(let newLimits): limits = newLimits.asTuple
            case .setSystemChrome(let chrome): runtime.setSystemChrome(chrome)
            case .setColorScheme(let scheme):
                runtime.setColorScheme(scheme)
            case .setWindowBackdrop(let backdrop): runtime.setWindowBackdrop(backdrop)
            case .placeDisplay(let target, let placement):
                let place = PlaceRequest(display: target, placement: placement)
                if isCapture { changes.place = place } else { applyPlace(desktop, place, t: t) }
            default: break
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
            case let .setOuterFrame(x, y, width, height):
                frameMotion.replace(runtime)
                origin = Vec2(Float(x), Float(y))
                let size = WindowFrame.clampSize((width, height), min: limits.0, max: limits.1)
                runtime.setWindowViewport(Vec2(size.0, size.1), pixelScale: scale)
                _ = runtime.setWindowOrigin(origin)
            case .setAlwaysOnTop(let on):
                onTop = on
            case .opacity(let request):
                handle?.setOpacityState(request.target)
            case .bindOpacity(let binding):
                if let initial = binding.peekF32() { handle?.setOpacityState(initial) }
            case .setTransparent(let on):
                runtime.windowEffects.pendingTransparent = on
            case .setFrame(let request):
                runtime.queueWindowHandleFrame(request)
            case .center:
                runtime.queueWindowHandleFrame(WindowFrameRequest(center: true))
            case let .resize(width, height, animate):
                runtime.queueWindowHandleFrame(WindowFrameRequest(size: (width, height), animate: animate))
            case .setTitle(let title):
                runtime.windowTitle = title
            default:
                break
            }
        }
        // A shell quit belongs to the whole pool. A relaunch cannot start an
        // external process in a scripted run and does not close the window.
        let userClose = runtime.takeUserCloseRequest()
        switch runtime.takeHeadlessShell() {
        case .quit: changes.quit = true
        case .close: close()
        case .relaunch: break
        case nil: if userClose { closeRequested() }
        }
        if !life.isShown {
            runtime.cancelPopups()
            runtime.refuseShare("cannot open a share sheet while the window is hidden")
            runtime.refuseUserPresence()
        }
        if let place = changes.place { placement.pending = place }
        return changes
    }

    var textIdleOwed: Bool { runtime.textIdleOwed }
    func runTextIdleTurn() { runtime.performHeadlessTextIdle(reports?.host) }

    var idle: Bool {
        !pending && !frameMotion.moving && !runtime.hasPendingWindowFrame && !paint.animating
            && overlayHost?.fading != true && runtime.headlessIdle
    }

    var pending: Bool {
        !finished && (runtime.closeWindowRequested || runtime.quitRequested || runtime.userCloseRequested
            || (handle?.headlessPending ?? false) || (appShared?.headlessPending ?? false)
            || hasPendingSharedWindows || (overlayHost?.pending ?? false)
        )
    }

    func step(dt: Double, desktop: VirtualDesktop, realT: Double) {
        sample(dt: dt, offset: 0, desktop: desktop, realT: realT, presenting: true)
    }

    func sample(dt: Double, offset: Double, desktop: VirtualDesktop, realT: Double, presenting: Bool) {
        guard !life.isFinished else { return }
        defer { runtime.publishHeadlessSystemChrome(to: handle) }
        if let overlayHost {
            overlayHost.tick(at: realT)
            syncOverlayLife(overlayHost)
        }
        // The public clock advances one frame. The runtime clock is already
        // partway into that interval after the preceding exposure.
        let delta = max(0, dt + offset - exposureOffset)
        if dt != 0 || offset != 0 { exposureOffset = offset }
        let now = runtime.currentTime + delta
        runtime.applyOffscreenAppearance()
        let attempt = paint.begin(runtime, presenting: presenting)
        defer { attempt?.end() }
        stepWindowFrame(at: now)
        runtime.setCaptureHosted(true)
        prepareDeferredCapture()
        if let gpu {
            lastRenderFrame = try? FrameStageEmitter.withStage(.runtime) { try gpu.frame(runtime, at: now) }
            lastScene = nil
        } else {
            let scene = FrameStageEmitter.withStage(.runtime) { runtime.referenceCaptureFrame(at: now) }
            lastScene = scene
            lastRenderFrame = nil
            prepareDeferredCapture()
            if let gpu, let repainted = try? gpu.repaint(runtime) {
                lastScene = nil
                lastRenderFrame = repainted
            } else if deferredGPU?.returnsFinalImage == false {
                surfaces = .success([])
            } else {
                surfaces = Result { try NativeSurfaceReference.capture(runtime.surfaces, srgbBlend: scene.srgbBlend) }
            }
        }
        takeWindowFrame(at: now, dt: delta)
        if let point = placement.apply(runtime, desktop: desktop, latest: appShared?.takePlace(), at: realT) {
            origin = point
        }
        guard life.isShown, presenting else { return }
        paint.finish(attempt, runtime: runtime, key: key, at: now, renderer: gpu,
                     rendered: lastRenderFrame, scene: lastScene, skipsRender: skipsRender) { try self.capture() }
    }

    private func stepWindowFrame(at now: Double) {
        frameMotion.take(runtime, at: now, limits: &limits, scale: scale)
        if frameMotion.step(runtime, at: now, scale: scale) != nil { origin = runtime.windowOrigin }
        runtime.windowResting = !frameMotion.moving && !runtime.hasPendingWindowFrame
    }

    private func takeWindowFrame(at now: Double, dt: Double) {
        // Bare headless captures do not composite a desktop. A fade cannot
        // affect those pixels and must not keep the capture loop awake.
        _ = runtime.takeWindowOpacityRequest()
        let shown = runtime.hasPendingWindowFrame && runtime.takeFitWindowHeld() ? 0.0 : dt
        frameMotion.take(runtime, at: now - shown, limits: &limits, scale: scale)
    }

    func settle(
        at realT: Double, desktop: VirtualDesktop, wake: HeadlessWakeSignal,
        waitReady: Bool, presenting: Bool, drain: () -> Void
    ) -> HeadlessRunner.SettleOutcome? {
        func settleLayout() {
            for _ in 0..<HeadlessRunner.settlePasses {
                guard runtime.layoutSettlePending else { break }
                sample(dt: 0, offset: 0, desktop: desktop, realT: realT, presenting: presenting)
            }
        }
        settleLayout()
        guard waitReady, let check = settleState else { return nil }
        return HeadlessRunner.waitUntilReady(
            { runtime.withTurnRead(check) }, timeout: settleTimeout, wake: wake, drain: drain
        ) {
            sample(dt: 0, offset: 0, desktop: desktop, realT: realT, presenting: presenting)
            settleLayout()
        }
    }

    func windowFocus(_ focused: Bool) {
        reports?.host?.reportFocus(focused)
        overlayHost?.handle.deliverFocus(focused)
        if !focused { reports?.clearInput() }
        runtime.windowFocus(focused, at: runtime.currentTime)
    }

    func runReopen() {
        _ = runtime.dispatchReopen(hasVisibleWindows: true, at: runtime.currentTime)
    }

    func runPower(_ event: PowerEvent) {
        guard let hook = onPowerHook else { return }
        runtime.update(at: runtime.currentTime) { s, tx in hook(&s, event, &tx) }
    }

    func runOpenUrl(_ url: String) {
        runtime.dispatchOpenUrl(url, at: runtime.currentTime)
    }

    func runClipboardChange() {
        _ = runtime.dispatchClipboardChange(at: runtime.currentTime)
    }

    func runService(_ message: String, input: ServiceInput) {
        runtime.dispatchService(message, input: input, at: runtime.currentTime)
    }

    func applyPreferences(_ patch: HeadlessLivePreferences) {
        patch.apply(to: runtime)
    }

    func runShare(_ content: SharedContent) {
        runtime.dispatchShare(content, at: runtime.currentTime)
    }

    func runOpenFiles(_ urls: [URL]) {
        guard !urls.isEmpty, let hook = onOpenFilesHook else { return }
        runtime.update(at: runtime.currentTime) { s, tx in hook(&s, urls, &tx) }
    }

    func runOnReady() {
        guard let ready = onReady else { return }
        onReady = nil
        guard handle?.isClosed != true else { return }
        ready(handle ?? WindowHandle(key: key))
    }

    func fireShortcut(_ chord: Chord) -> Bool {
        guard runtime.activeModalPath == nil, let registry = runtime.shortcutRegistry else { return false }
        let event = KeyEvent(key: chord.key, mods: chord.mods)
        guard registry.dispatch(event) != .unhandled else { return false }
        runtime.dirtyCommit(at: runtime.currentTime, why: CommitWhy.input)
        return true
    }

    func fireMenu(_ selector: String) throws {
        guard let shared = appShared else { throw MenuError.notRunning }
        try AppMenuBridge.fire(selector, for: shared)
    }

    var popupOpen: Bool { runtime.popupJSON() != nil }
    var fileDialogOpen: Bool { runtime.fileDialogJSON() != nil || runtime.hasOpenFilesDialog() }
    var userPresenceOpen: Bool { runtime.userPresence != nil }
    func resolveUserPresence(_ answer: UserPresenceEvent) throws { try runtime.resolveUserPresence(answer.result) }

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
    var hasDragTarget: Bool { pointer.dragTarget != nil }

    func scriptPoint(_ step: ScriptStep) throws -> Vec2 {
        try pointer.point(in: runtime, step)
    }

    func scriptInput(_ step: ScriptStep, at point: Vec2, scale: Float) {
        reports?.note(step.action, focused: runtime.windowFocused)
        pointer.input(in: runtime, step, at: point, scale: scale, scriptTime: step.t)
    }

    private func prepareDeferredCapture() {
        guard let args = deferredGPU, runtime.hasPendingFrameCaptures else { return }
        do { bindCapture(try HeadlessGPUSelection.select(args)) }
        catch {
            bindCapture(nil)
            runtime.cancelFrameCaptures(.failed(String(describing: error)))
        }
    }

    func bindCapture(_ renderer: OffscreenGPURenderer?) {
        deferredGPU = nil
        ownedGPU = renderer
        gpu = renderer
        cpuBoot = nil
    }

    var recordingRenderer: OffscreenGPURenderer? { overlayHost == nil ? gpu : nil }

    func prepareCapture(_ args: ToolingArgs, canDefer: Bool, sink: (any GpuFrameSink)?, driver: GpuSinkDriver?) throws -> GpuSinkDriver? {
        // The pool owns a single capture device. A consumer can lend the
        // same texture again after a script changes the selected window.
        if let driver {
            try driver.drain()
            let renderer = driver.device.renderer
            try renderer.giveBack(all: true)
            renderer.releaseDamageCopy()
            bindCapture(renderer)
        } else if canDefer {
            bindCapture(nil)
            deferredGPU = args
        } else {
            bindCapture(try HeadlessGPUSelection.select(args))
        }
        if let directory = args.cpuBootDirectory {
            guard let gpu else { throw OffscreenRenderError.unavailable("--cpu-boot needs an offscreen GPU") }
            try gpu.setLayerCacheBudget(0)
            cpuBoot = try CpuBootCapture(directory: directory, threads: args.cpuBootThreads,
                                         adapter: gpu.adapter, atlas: runtime.textSystem.glyphAtlas)
        }
        guard let sink else { return nil }
        guard let gpu else { throw OffscreenRenderError.unavailable("GpuFrameSink needs an offscreen GPU renderer") }
        let consumer = try driver ?? GpuSinkDriver(sink, renderer: gpu, srgbBlend: runtime.srgbBlend)
        try consumer.reblend(runtime)
        return consumer
    }

    func beginGPUFrame(_ capture: HeadlessGpuCapture) throws {
        try capture.reblend(runtime)
        captureAttempt = paint.begin(runtime)
    }

    func endGPUFrame() {
        captureAttempt?.end()
        captureAttempt = nil
    }

    func resolveCaptureRects(args: ToolingArgs, hasSink: Bool, clip: inout HeadlessClip,
                             trace: ToolingTraceWriter?, snapshot: Bool) throws -> CapturePixelRect? {
        guard let width = lastRenderFrame?.width ?? lastScene?.width,
              let height = lastRenderFrame?.height ?? lastScene?.height else {
            throw OffscreenRenderError.capture("Missing hosted window frame")
        }
        try clip.lockCrop(width: width, height: height, runtime: runtime, args: args,
                          hasSink: hasSink, trace: trace)
        return snapshot ? try HeadlessRunner.snapshotRect(runtime: runtime, args: args,
                                                         width: width, height: height) : nil
    }

    func drawGPUFrame(_ capture: HeadlessGpuCapture, shutter: Bool, last: Bool,
                      exposure: inout ShutterAccumulator) throws -> GpuFrameOutput {
        guard let frame = lastRenderFrame else { throw OffscreenRenderError.capture("Missing hosted window frame") }
        return try paint.drawGPU(frame, capture: capture, runtime: runtime, key: key, attempt: captureAttempt,
                                 shutter: shutter, last: last, exposure: &exposure)
    }

    func paintCPU(at index: Int, snapshot: Bool, updateNs: UInt64) throws {
        guard let cpuBoot, let frame = lastRenderFrame else { return }
        let atlas = runtime.textSystem.glyphAtlas
        try cpuBoot.paint(frame, smoothing: runtime.fontSmoothing, atlasResets: Int(clamping: atlas.resets),
                          frameIndex: index, updateNs: updateNs, snapshot: snapshot, fills: atlas.outlineFillStats)
    }

    func captureGPU(_ pixels: Frame) throws { try cpuBoot?.gpu(pixels) }

    func trace(_ trace: ToolingTraceWriter, time: Double, cpuMs: Double) {
        trace.recordFrame(runtime: runtime, tMs: time * 1000, cpuMs: cpuMs)
    }

    func beginProfile(_ profile: HeadlessFrameProfile) { profile.begin(runtime) }

    func finishProfile(_ profile: HeadlessFrameProfile, frame: Int, events: Int, moving: Bool) {
        profile.finish(runtime, frame: frame, events: events, animating: moving || runtime.isAnimating)
    }

    func snapshotRect(_ frame: Frame, args: ToolingArgs) throws -> CapturePixelRect? {
        try HeadlessRunner.snapshotRect(runtime: runtime, args: args, width: frame.width, height: frame.height)
    }

    func chromeLights() -> [[Float]]? {
        let resolved = Chrome.resolvedHeadless(base: chrome, titlebar: titlebar, borderless: borderless,
                                               override: runtime.cxSettings.titlebarOverride)
        return resolved.trafficLightRectsIn(width: runtime.viewport.x, rtl: RuneLabels.shared.isRTL)
    }

    func chromeOverlaps(lights: [[Float]], standardError: FileHandle) -> [String] {
        HeadlessRunner.findTrafficLightOverlaps(runtime: runtime, lights: lights, standardError: standardError)
    }

    var surfaceDark: Bool { runtime.surfaceDark() }
    var srgbBlend: Bool { runtime.srgbBlend }

    func snapshotCrop(_ frame: Frame, args: ToolingArgs) throws -> Frame {
        try HeadlessRunner.snapshotCrop(frame, runtime: runtime, args: args)
    }

    func lockClipCrop(_ frame: Frame, args: ToolingArgs, hasSink: Bool, clip: inout HeadlessClip,
                      trace: ToolingTraceWriter?) throws {
        try clip.lockCrop(frame, runtime: runtime, args: args, hasSink: hasSink, trace: trace)
    }

    func capture() throws -> Frame {
        if let pixels = paint.pixels { return try pixels.get() }
        let frame = try captureUnfaded()
        return paint.compositor == nil ? overlayHost?.faded(frame) ?? frame : frame
    }

    private func captureUnfaded() throws -> Frame {
        if let gpu {
            let frame = try lastRenderFrame ?? gpu.frame(runtime, at: runtime.currentTime)
            return try paint.render(frame, using: gpu, runtime: runtime)
        }
        if lastScene == nil {
            let scene = runtime.frame(at: runtime.currentTime)
            lastScene = scene
            surfaces = Result { try NativeSurfaceReference.capture(runtime.surfaces, srgbBlend: scene.srgbBlend) }
        }
        guard let scene = lastScene else { throw OffscreenRenderError.capture("Missing hosted window scene") }
        return try paint.render(scene, surfaces: surfaces.get(), runtime: runtime)
    }

    func treeJSONData(realTime: Double, settle: HeadlessRunner.SettleOutcome?) throws -> Data {
        try runtime.headlessTreeJSONData(pretty: true, realTime: realTime, placed: overlayHost?.placed ?? placement.record,
                                         settle: settle, applyHook: true)
    }

    func finishRun(standardError: FileHandle) {
        runtime.interactionFlush(wait: false)
        runtime.closeFrameCaptureHost()
        runtime.cancelAfterPresented()
        shortcutGuard?.close()
        shortcutGuard = nil
        if let appShared {
            AppMenuBridge.markRunning(appShared, running: false, headless: false)
        }
        for req in runtime.urlOpener.takeRequests() {
            standardError.write(Data("rune: open_url \(req.logURL) (headless: not opened)\n".utf8))
        }
        runtime.unlinkSharedState()
    }

    var hasPendingSharedWindows: Bool {
        !life.isFinished && (runtime.hasPendingSharedWindows || appShared?.deferredOverlays.hasPending == true)
    }

    func takePendingSharedWindows() -> [AnyWindowSpec] {
        let overlays = appShared?.deferredOverlays.takeHeadless(OverlayDefaults(from: runtime)) ?? []
        return runtime.takePendingSharedWindows() + overlays
    }

    var needsCatchUp: Bool { !life.isFinished && life.isShown && runtime.hasPendingCommit }
}

// MARK: - Window pool (`WindowPool`)

/// Bound on cross-window drain passes within one frame (`PASSES`).
private let headlessPoolPasses = 8

/// Manages all windows in a non-`--desktop` headless run: the initial window(s) plus any windows
/// opened dynamically through `RuneMultiWindow.openWindow` (`tooling::WindowPool`).
internal final class HeadlessWindowPool {
    private var preferences = HeadlessLivePreferences()
    let quitCoordinator: HeadlessQuitCoordinator

    /// Open requests also arrive inside nonthrowing settle and host callbacks.
    /// Preserve the first failure until the driver regains control.
    private var openedError: (any Error)?

    func checkOpened() throws {
        if let openedError { throw openedError }
    }

    /// A script may switch capture to another member later. Its textures
    /// must stay on the device chosen for the initial capture.
    func withInitialGpu<Result>(_ body: () throws -> Result) rethrows -> Result {
        #if canImport(Metal)
        if let gpu = capture.flatMap({ windows[$0].initialGpu }) ?? windows.lazy.compactMap(\.initialGpu).first {
            return try HeadlessExternalGpu.$current.withValue(gpu, operation: body)
        }
        #endif
        return try body()
    }

    func applyPreferences(_ patch: HeadlessLivePreferences) {
        preferences.merge(patch)
        for window in windows where !window.finished { window.applyPreferences(patch) }
    }

    /// An erased request belongs to the active window's state. Don't let a
    /// sibling claim it while the active window is waiting for first layout.
    func runTextIdleTurns(_ ready: (Int) -> Bool) -> Bool {
        var ran = false
        if let active, !windows[active].finished, windows[active].textIdleOwed {
            guard ready(active) else { return false }
            windows[active].runTextIdleTurn()
            ran = true
        }
        for i in windows.indices where i != active && !windows[i].finished && windows[i].textIdleOwed && ready(i) {
            windows[i].runTextIdleTurn()
            ran = true
        }
        return ran
    }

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
        self.quitCoordinator = HeadlessQuitCoordinator(wake: wake)
        self.standardError = standardError
        if let key = args.windowName {
            capture = initial.firstIndex { !$0.finished && TextUTF8Key.equalBytes($0.key, key) }
        } else {
            capture = initial.isEmpty ? nil : 0
        }
        var order = Array(initial.indices)
        order.sort { initial[$0].zRank < initial[$1].zRank }
        z = order
        let cap = capture.flatMap { initial[$0].canKey ? $0 : nil }
        active = cap ?? order.reversed().first { initial[$0].canKey }
        pointerCaptured = nil
        // Drain any windows opened during initial state creation (`init`, `--scene`, `setup`).
        _ = drainOpened(args: args, desktop: desktop, currentFrame: nil, startup: true)
        // When `--window KEY` matched a window opened during startup, it starts active.
        if let cap = capture, canScriptWindow(cap) {
            if windows[cap].visible { bringToFront(cap) }
            active = cap
        }
        if !args.listWindows, let initial = active {
            active = nil
            focus(initial)
        }
    }

    private func sortZ() {
        let ws = windows
        // A stable sort keeps the stack order within each level (`sort_by_key(on_top)`).
        z = z.enumerated().sorted { a, b in
            let (ta, tb) = (ws[a.element].zRank, ws[b.element].zRank)
            return ta != tb ? ta < tb : a.offset < b.offset
        }.map(\.element)
    }

    func bringToFront(_ i: Int) {
        z.removeAll { $0 == i }
        z.append(i)
        sortZ()
    }

    func focus(_ next: Int?) {
        if active == next { return }
        if let old = active {
            if pointerCaptured == old { pointerCaptured = nil }
            windows[old].windowFocus(false)
        }
        if let new = next {
            windows[new].windowFocus(true)
        }
        active = next
    }

    private func topmostVisible() -> Int? {
        z.reversed().first { windows[$0].canKey }
    }

    private func canScriptWindow(_ index: Int) -> Bool {
        windows[index].canKey || (targetKey != nil && capture == index && !windows[index].finished)
    }

    func settleActive() {
        if let pc = pointerCaptured, !canScriptWindow(pc) {
            pointerCaptured = nil
        }
        if let a = active, canScriptWindow(a) { return }
        let next = topmostVisible() ?? capture.flatMap { canScriptWindow($0) ? $0 : nil }
        if next != active { focus(next) }
    }

    /// Hosts windows queued by `RuneMultiWindow.openWindow`; `true` when at least one was added
    /// (`WindowPool::drain_opened`).
    @discardableResult
    func drainOpened(args: ToolingArgs, desktop: VirtualDesktop, currentFrame: Int?, startup: Bool) -> Bool {
        guard openedError == nil else { return false }
        var added = false
        var openedTarget: Int?
        var lastFocusable: Int?
        while hasPendingOpens() {
            var specs = opened.take()
            // `b7c08e2ae`: shared windows a window's `Tx` / `AppHandle` opened join the same queue.
            for w in windows where w.hasPendingSharedWindows {
                specs.append(contentsOf: RuneMultiWindow.flattenWithOverlays(w.takePendingSharedWindows()))
            }
            if specs.isEmpty { break }
            for spec in specs {
                let taken = windows.contains { !$0.finished && TextUTF8Key.equalBytes($0.key, spec.key) }
                guard spec.admitOpen(keyTaken: taken) else {
                    if let reason = spec.handle.failure() { standardError.write(Data("rune: \(reason)\n".utf8)) }
                    continue
                }
                let isTarget = targetKey.map { TextUTF8Key.equalBytes($0, spec.key) } == true
                let config = HeadlessPoolWindowConfig(args: args, selected: isTarget, applyScene: false,
                                                      scale: scale, dark: dark, wake: wake)
                let launched: (any HeadlessPoolWindow)?
                do {
                    launched = try spec.intoHeadless(config)
                } catch {
                    spec.reject(error.localizedDescription)
                    openedError = error
                    return added
                }
                guard let win = launched else {
                    spec.reject("window has no AppWindowSpec to host headless")
                    standardError.write(Data("rune: window \"\(spec.key)\" has no AppWindowSpec to host headless\n".utf8))
                    continue
                }
                win.applyPreferences(preferences)
                win.startOnDesktop(desktop)
                win.openedOnFrame = currentFrame
                let idx = windows.count
                let visible = win.visible
                let canKey = win.canKey
                windows.append(win)
                z.append(idx)
                sortZ()
                if isTarget {
                    capture = idx
                    openedTarget = idx
                }
                if visible {
                    bringToFront(idx)
                    if !startup && canKey { lastFocusable = idx }
                }
                if currentFrame != nil {
                    windows[idx].step(dt: 0.0, desktop: desktop, realT: 0.0)
                }
                added = true
            }
        }
        // A transaction can open the requested target and several siblings.
        // Choose once, after all their nested opens, so an inactive sibling
        // never receives an artificial focus/blur pair.
        if let index = openedTarget, !windows[index].finished {
            if windows[index].visible { bringToFront(index) }
            if startup { active = index } else { focus(index) }
        } else if let index = lastFocusable, windows[index].canKey {
            focus(index)
        }
        return added
    }

    /// Drains every window's requests until no window asks anything of another
    /// (`WindowPool::drain_all`); returns a place request the capture window made.
    @discardableResult
    func drainAll(args: ToolingArgs, desktop: VirtualDesktop, t: Double, currentFrame: Int?) -> PlaceRequest? {
        guard !exited, !pollQuitCleanup(at: t) else { return nil }
        var capturePlace: PlaceRequest? = nil
        for _ in 0..<headlessPoolPasses {
            drainOpened(args: args, desktop: desktop, currentFrame: currentFrame, startup: false)
            guard openedError == nil else { return capturePlace }
            var i = 0
            while i < windows.count {
                let isCapture = capture == i
                let changes = windows[i].drainRequests(desktop: desktop, t: t, isCapture: isCapture)
                if isCapture, let p = changes.place { capturePlace = p }
                if changes.front && windows[i].visible { bringToFront(i) }
                if changes.keys && windows[i].canKey { focus(i) }
                if changes.quit {
                    beginQuit(.user, at: t)
                    if exited { return capturePlace }
                }
                i += 1
            }
            if pollQuitCleanup(at: t) { return capturePlace }
            settleActive()
            if !hasPendingOpens() && !windows.contains(where: \.pending) { break }
        }
        return capturePlace
    }

    /// `WindowPool::has_pending_opens`.
    func hasPendingOpens() -> Bool {
        !quitting && (opened.hasOpened() || windows.contains { $0.hasPendingSharedWindows })
    }

    /// Switches the active script window to the live window keyed `key` (`select_window`).
    @discardableResult
    func selectWindow(_ key: String) throws -> Int {
        guard let idx = windows.lastIndex(where: { !$0.finished && TextUTF8Key.equalBytes($0.key, key) }) else {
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

    // A live --window target scopes key lookups to the current script window. A missing
    // or clipped key must not silently redirect an event to a different application window.
    private var scopedKeyWindow: Int? {
        guard targetKey != nil, let capture, !windows[capture].finished else { return nil }
        let index = defaultTarget()
        return windows[index].finished ? nil : index
    }

    private func keyWindow(_ key: String) -> Int {
        if let scopedKeyWindow { return scopedKeyWindow }
        return probeOrder().first { windows[$0].visible && windows[$0].hasShownKey(key) } ?? defaultTarget()
    }

    /// Which window and view point a script event targets (`resolve_script_target`).
    func resolveScriptTarget(_ step: ScriptStep) throws -> (Int, Vec2) {
        let isDown: Bool = if case .down = step.action { true } else { false }
        let isUp: Bool = if case .up = step.action { true } else { false }
        let isMove: Bool = if case .move = step.action { true } else { false }
        if isDown { pointerCaptured = nil }
        let target: Int
        switch step.position {
        case .key(let key):
            target = keyWindow(key)
        case .toward(let key, _):
            if let cap = pointerCaptured, windows[cap].hasDragTarget {
                target = cap
            } else {
                target = keyWindow(key)
            }
        default:
            target = (isMove || isUp) ? (pointerCaptured ?? defaultTarget()) : defaultTarget()
        }
        if isDown && active != target && canScriptWindow(target) {
            if windows[target].visible { bringToFront(target) }
            focus(target)
        }
        let point = try windows[target].scriptPoint(step)
        if isDown { pointerCaptured = target }
        if isUp { pointerCaptured = nil }
        return (target, point)
    }

    /// `any_has_key`: some visible window holds an element keyed `key`.
    func anyHasKey(_ key: String) -> Bool {
        if let scopedKeyWindow { return windows[scopedKeyWindow].hasKey(key) }
        return probeOrder().contains { windows[$0].visible && windows[$0].hasKey(key) }
    }
}

// MARK: - Pool runner (`run_headless_pool`)

internal enum HeadlessWindows {
    /// Whether a run needs the multi-window pool: `--window KEY` names no static window, the
    /// script switches windows, or `--list-windows` lists windows a `--scene` opens.
    static func wantsPool(_ args: ToolingArgs, staticKeys: [String], hasShared: Bool = false) throws -> Bool {
        guard args.desktopPath == nil, args.htmlPath == nil, args.planPath == nil, args.snapOnPatch == nil,
              !args.listStories else { return false }
        if args.inspectSocket != nil { return true }
        if args.listWindows { return args.sceneName != nil }
        if args.sceneName != nil && !args.listScenes { return true }
        // `b7c08e2ae` `run_headless_windows_selected`: windows sharing state run together.
        if hasShared && staticKeys.count > 1 && !args.listScenes { return true }
        if let key = args.windowName, !staticKeys.contains(where: { TextUTF8Key.equalBytes($0, key) }) { return true }
        return try scriptSteps(args).contains { if case .selectWindow = $0.action { true } else { false } }
    }

    static func scriptSteps(_ args: ToolingArgs) throws -> [ScriptStep] {
        try scriptAndDesktop(args).steps
    }

    static func scriptData(_ source: String) throws -> Data {
        let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasPrefix("[") || trimmed.hasPrefix("{")
            ? Data(trimmed.utf8)
            : try Data(contentsOf: URL(fileURLWithPath: source))
    }

    static func scriptAndDesktop(_ args: ToolingArgs) throws -> (steps: [ScriptStep], desktop: VirtualDesktop) {
        let scale = Double(args.pixelScale)
        guard let scriptArg = args.scriptArg else { return ([], .single(scale: scale)) }
        if let cached = StartupScope.current?.script, TextUTF8Key.equalBytes(cached.source, scriptArg),
           let desktop = StartupScope.current?.scriptDesktop {
            return (cached.steps, desktop)
        }
        let data = try scriptData(scriptArg)
        return try (HeadlessRunner.parseScript(jsonData: data), VirtualDesktop.fromScript(jsonData: data, scale: scale))
    }

    /// `try_headless` for one `App`: the pool hosts `"main"` plus any `openWindow` windows
    /// (`headless_window_spec_keyed` / `list_windows_with_scene`).
    static func routeApp<State>(_ app: App<State>, args: ToolingArgs) throws -> HeadlessRunner.Output? {
        guard app.childWindows.isEmpty, !app.hasPendingHeadlessOverlays,
              try wantsPool(args, staticKeys: ["main"]) else { return nil }
        let main = AnyWindowSpec(AppWindowSpec.fromApp("main", app))
        return try runPool([main], args: args) {
            ToolingError.unknownWindow(name: args.windowName ?? "", available: ["main"])
        }
    }

    /// `headless_window` for `runWindows` factories (`run_headless_windows`, `list_windows_with_scene`):
    /// returns `nil` when the static window runner handles `args`. Windows the factory itself opened
    /// with `openWindow` join the static ones.
    static func routeMultiWindow(
        _ flat: [AnyWindowSpec], args: ToolingArgs, hasFactoryWindows: Bool = false
    ) throws -> HeadlessRunner.Output? {
        // `--desktop` hosts opened windows itself (`virtual_desktop::Desk::drain_opened`).
        guard args.desktopPath == nil, args.planPath == nil, args.snapOnPatch == nil, !args.listStories else { return nil }
        // `windows.extend(flatten(take_opened()))`: windows the factory opened are selectable too.
        let factoryOpened = RuneMultiWindow.flattenWithOverlays(RuneMultiWindow.takeOpened())
        let openedGuard = HeadlessOpenedGuard()
        defer { withExtendedLifetime(openedGuard) {} }
        let all = flat + factoryOpened
        try RuneMultiWindow.validate(all)
        let staticKeys = all.map(\.key)
        let hostOverlays = !args.listScenes && args.htmlPath == nil && all.contains(where: \.isHeadlessOverlay)
        let hostFactoryWindows = !args.listScenes && args.htmlPath == nil && (hasFactoryWindows || !factoryOpened.isEmpty)
        guard try hostOverlays || hostFactoryWindows ||
                wantsPool(args, staticKeys: staticKeys, hasShared: all.contains(where: \.isShared)) else { return nil }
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
        try args.validateVideoOutput()
        if !args.listWindows && args.inspectSocket == nil { HeadlessRunner.waitForProfiler() }
        var firstPixels = HeadlessFirstPixels()
        let scale = max(0.5, args.pixelScale)
        let dark = args.darkOverride ?? true
        let (steps, desktop) = try scriptAndDesktop(args)
        let wake = HeadlessWakeSignal()
        // `run_headless_windows_selected`: the selected window takes `--scene` unless it shares
        // another window's state, when window 0 (its primary) does.
        let selectedIndex = args.windowName.flatMap { key in windows.firstIndex { TextUTF8Key.equalBytes($0.key, key) } }
        let sceneIndex = selectedIndex.map { windows[$0].isShared ? 0 : $0 } ?? 0
        let timeline = try HeadlessTimeline.forRunner(args, steps: steps)
        let fallback = selectedIndex.map { windows[$0].size } ?? windows.first?.size ?? Vec2(800, 600)
        let report = timeline.report(args, steps: steps, scale: scale, size: args.viewportOverride ?? fallback)
        if !args.listWindows, args.inspectSocket == nil { HeadlessRun.publish(report) }
        let initial: [any HeadlessPoolWindow] = try windows.enumerated().compactMap { i, w in
            let config = HeadlessPoolWindowConfig(args: args, selected: args.windowName.map { TextUTF8Key.equalBytes($0, w.key) } ?? (i == 0),
                                                  applyScene: i == sceneIndex, scale: scale, dark: dark, wake: wake)
            return try w.intoHeadless(config)
        }
        firstPixels.stateReady()
        let pool = HeadlessWindowPool(windows: initial, args: args, desktop: desktop, scale: scale, dark: dark,
                                      wake: wake, standardError: standardError)
        defer {
            for w in pool.windows { w.finishRun(standardError: standardError) }
            InteractionOutbox.flush()
        }
        try pool.checkOpened()
        if let socket = args.inspectSocket {
            #if os(WASI)
            throw ToolingError.invalidArgument("--inspect-socket requires a native host")
            #else
            return try pool.withInitialGpu {
                try InspectionHeadless.run(socket: socket, pool: pool, desktop: desktop, args: args)
            }
            #endif
        }
        if args.listWindows {
            for w in pool.windows { print(w.key) }
            return HeadlessRunner.Output(
                finalFrame: Frame(width: 1, height: 1, rgba: [0, 0, 0, 255]),
                treeJSON: Data("{}".utf8),
                windowKeys: pool.windows.map(\.key)
            )
        }
        firstPixels.runtimeReady()
        if let capture = pool.capture { report.size = pool.windows[capture].viewport }
        return try pool.withInitialGpu {
            try HeadlessPoolLoop(pool: pool, args: args, steps: steps, timeline: timeline, startup: firstPixels,
                                 desktop: desktop, scale: scale,
                                 standardError: standardError, missingWindow: missingWindow).run()
        }
    }
}

/// The frame loop of a pool run (`run_headless_pool` body + `capture.rs` output sink).
private struct HeadlessPoolLoop {
    let pool: HeadlessWindowPool
    let args: ToolingArgs
    let steps: [ScriptStep]
    let timeline: HeadlessTimeline
    let startup: HeadlessFirstPixels
    let desktop: VirtualDesktop
    let scale: Float
    let standardError: FileHandle
    let missingWindow: () -> any Error

    private func drain(at time: Double, frame: Int?) throws {
        pool.drainAll(args: args, desktop: desktop, t: time, currentFrame: frame)
        try pool.checkOpened()
    }

    private func openPending(frame: Int) throws {
        pool.drainOpened(args: args, desktop: desktop, currentFrame: frame, startup: false)
        try pool.checkOpened()
    }

    private func writeData(_ data: Data, to path: String) throws {
        let url = URL(fileURLWithPath: path)
        let dir = url.deletingLastPathComponent()
        if !dir.path.isEmpty {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try data.write(to: url, options: .runeOutput)
    }

    func run() throws -> HeadlessRunner.Output {
        try InputTime.withVirtualInput(true) { try runOnVirtualClock() }
    }

    private func runOnVirtualClock() throws -> HeadlessRunner.Output {
        let marks = timeline.marks
        let fps = timeline.fps
        let dt = timeline.dt
        let atTime = timeline.atTime
        let treeFrames = timeline.treeFrames
        let startFrame = timeline.startFrame
        let dumpDir = args.outDir ?? args.framesDir
        let frames = timeline.frames
        let snapFrame = timeline.snapFrame
        let maxTree = treeFrames.map(\.frame).max() ?? 0
        let lastFrame = timeline.lastFrame
        let profile = HeadlessFrameProfile(frames: min(lastFrame, FrameProfileLog.maxPreallocatedRows) + 1)
        defer { profile?.report(to: standardError) }
        if let dumpDir {
            try FileManager.default.createDirectory(atPath: dumpDir, withIntermediateDirectories: true)
        }

        let sink = pool.capture.flatMap { pool.windows[$0].frameSink } ?? pool.windows.lazy.compactMap(\.frameSink).first
        var gpuSink = pool.capture.flatMap { pool.windows[$0].gpuFrameSink } ?? pool.windows.lazy.compactMap(\.gpuFrameSink).first
        var driver: GpuSinkDriver?
        let outputs = try HeadlessOutputs(args: args, viewport: nil, sink: sink)
        var recording: HeadlessRecording?
        var clip = HeadlessClip()
        var overlay = HeadlessInputOverlay()
        var firstPixels = startup
        var boundCapture: Int? = nil
        func rebindCapture() throws {
            guard boundCapture != pool.capture else { return }
            if let old = boundCapture {
                try recording?.deliver(clip: &clip, finish: true)
                recording = nil
                pool.windows[old].bindCapture(nil)
                overlay = HeadlessInputOverlay()
            }
            if let cap = pool.capture {
                firstPixels.preparingGPU()
                if gpuSink == nil { gpuSink = pool.windows[cap].gpuFrameSink }
                let canDefer = args.skipsGPUUpfront(
                    hasFrameSink: outputs.frameWriter != nil || pool.windows[cap].frameSink != nil,
                    hasGPUSink: gpuSink != nil, hasCompositor: pool.windows.contains(where: \.hasCompositor)
                )
                driver = try pool.windows[cap].prepareCapture(args, canDefer: canDefer, sink: gpuSink, driver: driver)
                firstPixels.gpuReady()
                try outputs.bindTrace(pool.windows[cap].viewport)
                if outputs.frameWriter == nil { outputs.frameWriter = pool.windows[cap].frameSink.map(HeadlessFrameWriter.init) }
                recording = try HeadlessRecording.make(pool.windows[cap].recordingRenderer, outputs: outputs,
                                                        driver: driver)
            }
            boundCapture = pool.capture
        }
        try rebindCapture()

        // Events at t = 0 find keys and hit elements in a laid-out first frame.
        if HeadlessTimeline.requiresInitialLayout(steps) {
            try drain(at: 0.0, frame: nil)
            for w in pool.windows where !w.finished { w.step(dt: 0.0, desktop: desktop, realT: 0.0) }
            // The first poll may have opened the script's target. Give it a
            // zero-time layout before resolving even the very first key.
            try openPending(frame: 0)
        }

        var next = 0
        var snapshot: Frame? = nil
        var snapTree: Data? = nil
        var treeAtPaths: [String] = []
        var dumped = 0
        var queuedFrameIndex: Int?
        var exposure = ShutterAccumulator()
        var overlaps: [String] = []
        var lastFramePixels: Frame?
        var samples: [Double] = []
        var lastTime = 0.0
        var lastSettle: HeadlessRunner.SettleOutcome?
        #if !os(WASI)
        let wallStart = RuneExecutionContext.hostUptime
        #endif
        framesLoop: for k in 0...lastFrame {
            if pool.exited { break }
            let realT = Double(k) * dt
            #if !os(WASI)
            if args.realtime {
                guard let bounded = HeadlessRunner.boundedDurationSeconds(realT) else {
                    throw ToolingError.invalidArgument("--realtime frame \(k): \(realT) s is beyond the clock")
                }
                pool.waitRealtimeFrame(k, until: bounded, since: wallStart, args: args, desktop: desktop)
                if pool.exited { break }
            }
            #endif
            var frameStart = RuneExecutionContext.hostUptime
            let inputStart = next
            lastTime = realT
            if pool.pollQuitCleanup(at: realT) { break }
            while next < steps.count && steps[next].t <= realT + 1e-9 {
                let step = steps[next]
                next += 1
                if case .selectWindow(let key) = step.action {
                    try pool.selectWindow(key)
                    continue
                }
                if case let .awaitKey(key, waitS) = step.action {
                    let waited = try awaitKey(key, waitS: waitS, realT: realT, k: k)
                    if pool.exited { break framesLoop }
                    if waited { frameStart = RuneExecutionContext.hostUptime }
                    continue
                }
                let (target, point) = try pool.resolveScriptTarget(step)
                overlay.note(step, point: point, time: realT)
                switch step.action {
                case .mark(let name):
                    if args.realtime { RuneStandardIO.output("rune-mark \(name) \(step.t)\n") }
                case .reopen:
                    if !pool.quitting {
                        for w in pool.windows where !w.finished { w.runReopen() }
                    }
                case .power(let ev):
                    for w in pool.windows where !w.finished { w.runPower(ev) }
                case .closeRequest:
                    if !pool.quitting { pool.windows[target].closeRequested() }
                case .quitRequest, .quitRequestWithReason:
                    let reason: QuitReason = if case .quitRequestWithReason(let r) = step.action { r } else { .user }
                    pool.handleQuitRequest(reason, at: realT)
                    if pool.exited { break framesLoop }
                case .openUrl(let url):
                    pool.windows[target].runOpenUrl(url)
                case .clipboardChange:
                    for window in pool.windows where !window.finished { window.runClipboardChange() }
                case let .service(message, input):
                    pool.windows[target].runService(message, input: input)
                case .prefer(let value):
                    pool.applyPreferences(.init(prefer: value))
                case .textScale(let value):
                    pool.applyPreferences(.init(textScale: value))
                case .share(let content):
                    pool.windows[target].runShare(content)
                case .openFiles(let urls):
                    pool.windows[target].runOpenFiles(urls)
                case .shortcut(let chord):
                    for i in pool.probeOrder() where pool.windows[i].fireShortcut(chord) { break }
                case .menu(let selector):
                    try fireScriptMenu(selector, through: pool.probeOrder().map { pool.windows[$0].fireMenu })
                case .popupPick(let picked):
                    let i = pool.probeOrder().first { pool.windows[$0].popupOpen } ?? target
                    try pool.windows[i].resolvePopup(picked)
                case .fileDialogAnswer(let url):
                    let i = pool.probeOrder().first { pool.windows[$0].fileDialogOpen } ?? target
                    try pool.windows[i].resolveFileDialog(url)
                case .fileDialogFiles(let urls):
                    let i = pool.probeOrder().first { pool.windows[$0].fileDialogOpen } ?? target
                    try pool.windows[i].resolveFileDialogFiles(urls)
                case .userPresence(let answer):
                    let i = pool.probeOrder().first { pool.windows[$0].userPresenceOpen } ?? target
                    try pool.windows[i].resolveUserPresence(answer)
                default:
                    pool.windows[target].scriptInput(step, at: point, scale: scale)
                }
                try openPending(frame: k)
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
            if ranReady {
                try openPending(frame: k)
            }

            try drain(at: realT, frame: k)
            if pool.exited { break }
            if steps[inputStart..<next].allSatisfy(\.allowsIdleText),
               pool.runTextIdleTurns({ k > (pool.windows[$0].openedOnFrame ?? 0) }) {
                frameStart = RuneExecutionContext.hostUptime
            }
            var bg = 0
            while bg < pool.windows.count {
                if pool.capture != bg {
                    let w = pool.windows[bg]
                    let step = (k == 0 || w.openedOnFrame == k) ? 0.0 : dt
                    w.step(dt: step, desktop: desktop, realT: realT)
                }
                bg += 1
            }
            try drain(at: realT, frame: k)
            if pool.exited { break }
            try rebindCapture()

            guard let cap = pool.capture else {
                if (k == snapFrame && (args.snapPath != nil || args.treePath != nil)) || treeFrames.contains(where: { $0.frame == k }) {
                    throw missingWindow()
                }
                continue
            }
            let win = pool.windows[cap]
            if let profile { win.beginProfile(profile) }
            let firstFrame = k == 0 || win.openedOnFrame == k
            let isSnap = k == snapFrame
            let treeIndices = treeFrames.filter { $0.frame == k }.map(\.index)
            let inRange = k >= startFrame && dumped < frames
            let sample = dumped.isMultiple(of: max(1, args.stripEvery ?? 1))
            let hasSink = outputs.frameWriter != nil
            let deliver = inRange && (hasSink || args.videoPath != nil ||
                (sample && (dumpDir != nil || args.stripPath != nil)))
            let takeSnapshot = isSnap && args.snapPath != nil
            var capture = inRange ? driver.map {
                HeadlessGpuCapture(driver: $0, args: args, scale: scale, index: dumped, time: realT,
                                   sample: sample, cpuSink: hasSink, snapshot: takeSnapshot,
                                   first: k == 0, preview: args.returnsFinalImage && k == lastFrame && snapshot == nil,
                                   overlay: overlay)
            } : nil
            if let recording, deliver {
                capture = recording.capture(capture, scale: scale, index: dumped, time: realT, sample: sample,
                                            snapshot: takeSnapshot, first: k == 0, overlay: overlay)
                if capture?.deferred != true { try recording.deliver(clip: &clip, finish: true) }
            }
            if let capture { try win.beginGPUFrame(capture) }
            defer { if capture != nil { win.endGPUFrame() } }
            var sinkOutput: GpuFrameOutput?
            let settling = timeline.shouldSettle(
                frame: k, args: args, hasSink: capture != nil || hasSink, extraTree: !treeIndices.isEmpty
            )
            let wantsPixels = capture != nil || (isSnap && !win.skipsRender) || deliver || (args.firstPixels && k == 0) ||
                (args.untilIdle != nil && args.snapPath != nil)
            let shutter = wantsPixels ? args.shutter ?? Shutter() : Shutter()
            var snapRect: CapturePixelRect?
            var lights: [[Float]]?
            var movingDuringExposure = false
            var settleOutcome: HeadlessRunner.SettleOutcome?
            exposure.clear()
            for sub in 0..<shutter.samples {
                let first = sub == 0
                let last = sub + 1 == shutter.samples
                let offset = shutter.isActive ? shutter.sampleTime(from: 0, sampleIndex: sub, fps: fps) : 0
                let elapsed = first && !firstFrame ? dt : 0
                let before = RuneExecutionContext.uptimeNanoseconds
                let presenting = last && capture == nil
                win.sample(dt: elapsed * args.timeScale, offset: offset * args.timeScale,
                           desktop: desktop, realT: realT, presenting: presenting)
                if settling {
                    let result = win.settle(at: realT, desktop: desktop, wake: pool.wake,
                                            waitReady: first, presenting: presenting) {
                        pool.drainAll(args: args, desktop: desktop, t: realT, currentFrame: k)
                    }
                    try pool.checkOpened()
                    if first { settleOutcome = result }
                    if pool.exited { break framesLoop }
                }
                if args.cpuBootDirectory != nil {
                    profile?.encodeBegin()
                    try win.paintCPU(at: k, snapshot: takeSnapshot, updateNs: RuneExecutionContext.uptimeNanoseconds - before)
                    profile?.encodeEnd()
                }
                if first && args.chromeOverlay { lights = win.chromeLights() }
                if first {
                    if k >= startFrame, args.captureCropRequested, !clip.cropLocked {
                        _ = try win.resolveCaptureRects(args: args, hasSink: hasSink, clip: &clip,
                                                        trace: outputs.trace, snapshot: false)
                    }
                    overlay.advance(viewport: win.viewport, args: args, at: realT, dark: win.surfaceDark,
                                    srgbBlend: win.srgbBlend)
                }
                if var capture {
                    capture.lights = lights
                    if first && capture.readback {
                        snapRect = try win.resolveCaptureRects(args: args, hasSink: hasSink, clip: &clip,
                                                               trace: outputs.trace, snapshot: takeSnapshot)
                    }
                    profile?.encodeBegin()
                    let output = try win.drawGPUFrame(capture, shutter: shutter.isActive, last: last, exposure: &exposure)
                    profile?.encodeEnd()
                    movingDuringExposure = movingDuringExposure || !win.idle
                    if last {
                        win.endGPUFrame()
                        sinkOutput = output
                    }
                } else if shutter.isActive {
                    profile?.encodeBegin()
                    let pixels = try win.capture()
                    profile?.encodeEnd()
                    if first && deliver {
                        try win.lockClipCrop(pixels, args: args, hasSink: hasSink, clip: &clip, trace: outputs.trace)
                    }
                    if first && takeSnapshot { snapRect = try win.snapshotRect(pixels, args: args) }
                    exposure.accumulate(pixels)
                    movingDuringExposure = movingDuringExposure || !win.idle
                }
            }
            let cpuMs = (RuneExecutionContext.hostUptime - frameStart) * 1000
            profile?.updated(ms: cpuMs)
            clip.record(settleOutcome, frame: k, time: realT, standardError: standardError)
            if args.clipOut != nil { samples.append(cpuMs) }
            if let trace = outputs.trace, !args.captureCropRequested || clip.cropLocked {
                win.trace(trace, time: realT, cpuMs: cpuMs)
            }
            lastSettle = settleOutcome
            if isSnap || !treeIndices.isEmpty {
                let data = try win.treeJSONData(realTime: realT, settle: settleOutcome)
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
            if isSnap, let lights { overlaps = win.chromeOverlaps(lights: lights, standardError: standardError) }
            lastFramePixels = nil
            queuedFrameIndex = capture?.deferred == true ? dumped : nil
            if queuedFrameIndex != nil { try recording?.deliver(clip: &clip) }
            if wantsPixels && (capture == nil || sinkOutput?.frame != nil) {
                let before = RuneExecutionContext.hostUptime
                profile?.encodeBegin()
                let raw = try sinkOutput?.frame ?? (shutter.isActive ? exposure.frame() : win.capture())
                profile?.encodeEnd()
                if k == 0, args.firstPixels {
                    firstPixels.report(bytes: raw.rgba.count, frameCpuMs: cpuMs, readbackStarted: before)
                }
                let input = sinkOutput == nil ? try overlay.paint(raw) : raw
                if takeSnapshot { try win.captureGPU(input) }
                let pixels = lights.map { HeadlessRunner.paintTrafficLights(input, scale: scale, lights: $0) } ?? input
                lastFramePixels = pixels
                if takeSnapshot {
                    snapshot = shutter.isActive ? (snapRect?.crop(pixels) ?? pixels)
                        : try win.snapshotCrop(pixels, args: args)
                }
                if deliver {
                    try win.lockClipCrop(pixels, args: args, hasSink: hasSink, clip: &clip, trace: outputs.trace)
                    try outputs.deliver(pixels, clip: &clip, index: dumped, time: realT, sample: sample,
                                        capture: sinkOutput, lights: lights)
                }
            }
            if inRange { dumped += 1 }
            if let profile {
                win.finishProfile(profile, frame: k, events: next - inputStart, moving: movingDuringExposure)
            }
            try drain(at: realT, frame: k)
            if pool.exited { break }
            // `b7c08e2ae`: catch up visible windows the capture window dirtied through shared state.
            for _ in 0..<4 {
                var stepped = false
                for (i, w) in pool.windows.enumerated() where pool.capture != i && w.needsCatchUp {
                    w.step(dt: 0.0, desktop: desktop, realT: realT)
                    stepped = true
                }
                if !stepped { break }
                try drain(at: realT, frame: k)
                if pool.exited { break framesLoop }
            }
            if args.untilIdle != nil || args.clipOut != nil {
                let idle = !pool.cleanupWaiting && !movingDuringExposure && pool.windows.allSatisfy { $0.finished || $0.idle }
                let stop = clip.canStop(frame: k, dt: dt, idle: idle, scriptDone: next == steps.count, tail: args.untilIdle)
                if stop && k >= startFrame && k >= maxTree && (atTime == nil || k >= snapFrame) { break }
            }
        }

        guard let cap = pool.capture else { throw missingWindow() }
        let win = pool.windows[cap]
        if let recording {
            try recording.deliver(clip: &clip, finish: true)
            if let index = queuedFrameIndex { lastFramePixels = recording.pixels(at: index) }
        }
        let finalFrame: Frame
        if let snapshot { finalFrame = snapshot }
        else if (driver != nil || win.skipsRender) && !args.returnsFinalImage && args.snapPath == nil {
            finalFrame = Frame(width: 0, height: 0, rgba: [])
        }
        else {
            let pixels = try lastFramePixels ?? win.capture()
            if args.snapPath == nil, let crop = clip.crop { finalFrame = crop.crop(pixels) }
            else { finalFrame = try win.snapshotCrop(pixels, args: args) }
        }
        let treeData: Data
        if let snapTree {
            treeData = snapTree
        } else {
            treeData = try win.treeJSONData(realTime: lastTime, settle: lastSettle)
            if let path = args.treePath { try writeData(treeData, to: path) }
        }
        if let snapPath = args.snapPath {
            try finalFrame.writePNG(to: URL(fileURLWithPath: snapPath))
        }
        try outputs.finish()
        try driver?.finish()
        let written = outputs.requested && driver == nil ? clip.written : dumped
        try clip.write(args: args, steps: steps, frames: written, size: win.viewport, pixels: finalFrame,
                       samples: samples, standardError: standardError)
        return HeadlessRunner.Output(
            finalFrame: finalFrame,
            treeJSON: treeData,
            frameCount: dumped,
            marks: marks,
            windowKeys: pool.windows.map(\.key),
            tracePath: args.tracePath,
            videoPath: args.videoPath,
            chromeOverlaps: overlaps,
            treeAtPaths: treeAtPaths,
            settleOutcome: lastSettle
        )
    }

    /// Waits up to `waitS` wall seconds for an element keyed `key` in any visible window, pumping
    /// zero-dt frames with the clock stopped (`await_key_in_pool`).
    private func awaitKey(_ key: String, waitS: Double, realT: Double, k: Int) throws -> Bool {
        try HeadlessRunner.awaitKey(key, seconds: waitS, wake: pool.wake, mounted: { pool.anyHasKey(key) }) {
            try drain(at: realT, frame: k)
            if pool.exited { return false }
            for w in pool.windows where !w.finished { w.step(dt: 0.0, desktop: desktop, realT: realT) }
            try openPending(frame: k)
            return !pool.exited
        }
    }
}

