import Foundation

// MARK: - Android In-Activity Page Stack (platform/android/stack.rs + page.rs)

/// Display, inset, and theme state shared across every page in the Android activity
/// (`platform::android::page::StackEnv`).
public struct AndroidStackEnv: Equatable, Sendable {
    public var viewport: Vec2
    public var scale: Float
    public var dark: Bool
    public var displayFeatures: [DisplayFeature]
    public var touchControls: Bool
    public var accent: SystemAccent?
    public var networkStatus: NetworkStatus?
    public var hourCycle: HourCycle?
    public var reducedTransparency: Bool
    public var reducedMotion: Bool
    public var increasedContrast: Bool
    public var textScale: Float
    public var hostVisible: Bool
    public var hostFocused: Bool
    /// Hardware system bars and display cutout insets `[top, right, bottom, left]` in logical dp.
    public var safeArea: SIMD4<Float>
    /// Software keyboard bottom overlap in logical dp.
    public var keyboardInset: Float
    /// System long-press timeout in seconds (`nil` uses Rune's 0.5 s default).
    public var touchLongPress: Double?

    public init(
        viewport: Vec2 = Vec2(360, 800),
        scale: Float = 1.0,
        dark: Bool = true,
        displayFeatures: [DisplayFeature] = [],
        touchControls: Bool = true,
        accent: SystemAccent? = nil,
        reducedTransparency: Bool = false,
        reducedMotion: Bool = false,
        increasedContrast: Bool = false,
        textScale: Float = AndroidMachine.defaultTextScale,
        hostVisible: Bool = false,
        hostFocused: Bool = false,
        safeArea: SIMD4<Float> = .zero,
        keyboardInset: Float = 0,
        touchLongPress: Double? = nil
    ) {
        self.viewport = viewport
        self.scale = scale
        self.dark = dark
        self.displayFeatures = displayFeatures.map { $0.sanitized() }
        self.touchControls = touchControls
        self.accent = accent
        self.reducedTransparency = reducedTransparency
        self.reducedMotion = reducedMotion
        self.increasedContrast = increasedContrast
        self.textScale = AndroidMachine.sanitizeTextScale(textScale)
        self.hostVisible = hostVisible
        self.hostFocused = hostFocused
        self.safeArea = safeArea
        self.keyboardInset = keyboardInset
        self.touchLongPress = touchLongPress
    }
}

/// Outcome of handling an Android system Back press on the top page
/// (`platform::android::stack::BackOutcome`).
public enum AndroidBackOutcome: Equatable, Sendable {
    /// Rune handled Back (consumed `Key.escape`, deferred close, or popped a stacked page).
    case consumed
    /// Root window did not consume `Key.escape`; the activity should finish / go back.
    case unhandled
}

/// Pending shell close action drained from a page's runtime (`platform::android::page::PageShellAction`).
public enum AndroidPageShellAction: Equatable, Sendable {
    case none
    case close
    case userCloseRequest
}

/// Coalesced requests drained from a page's `AppShared` (`platform::android::page::WindowRequests`).
public struct AndroidPageSharedBatch: Equatable, Sendable {
    public var woken: Bool
    public var window: AppWindowRequest
    public var activation: AppActivation
    public var colorScheme: ColorScheme?

    public init(
        woken: Bool = false,
        window: AppWindowRequest = .none,
        activation: AppActivation = .none,
        colorScheme: ColorScheme? = nil
    ) {
        self.woken = woken
        self.window = window
        self.activation = activation
        self.colorScheme = colorScheme
    }
}

@inline(__always)
private func androidEffectiveDark(scheme: ColorScheme, systemDark: Bool) -> Bool {
    switch scheme {
    case .system: return systemDark
    case .dark: return true
    case .light: return false
    }
}

/// Type-erased page runtime interface owned by `AndroidPageStack` (`platform::android::page::AndroidPage`).
public protocol AndroidPage: AnyObject {
    var key: String { get }
    var keepRunning: Bool { get }
    var startVisible: Bool { get }
    var transparent: Bool { get }
    var handle: WindowHandle { get }
    var srgbBlend: Bool { get }
    var mediaKeys: Bool { get }
    var imeWindow: AndroidImeWindow { get }
    var hasFocus: Bool { get }
    /// A touch in its initial press phase has not crossed gesture slop.
    var touchGestureActive: Bool { get }
    var runtimeViewport: Vec2? { get }
    var runtimePixelScale: Float? { get }
    var runtimeSystemDark: Bool? { get }
    var runtimeSafeArea: SIMD4<Float>? { get }
    var runtimeKeyboardInset: Float? { get }
    var runtimeTransparent: Bool? { get }
    var runtimeClearColor: Color? { get }
    var excludeFromCapture: Bool { get }
    func setExcludeFromCapture(_ exclude: Bool) -> Bool

    func setSystemChrome(_ chrome: SystemChrome) -> Bool

    func setEffectiveTransparent(_ transparent: Bool)
    func receiveFrameCaptures() -> Bool
    func cancelFrameCaptures(_ error: CaptureError)
    func notifyClockChange(_ kind: ClockChangeKind)
    func trimMemory(_ action: AndroidTrimMemoryAction) -> Bool

    func connectShared(wake: Waker)
    func ensureRuntime(env: AndroidStackEnv, wake: Waker)
    func syncEnv(_ env: AndroidStackEnv)
    func setColorScheme(_ scheme: ColorScheme, systemDark: Bool)
    func announceCreated()
    func setActive(_ active: Bool, env: AndroidStackEnv, wake: Waker)
    func setHostVisible(_ visible: Bool)
    func listenForURLs(_ links: AndroidLinks?)
    func setHostFocused(_ focused: Bool)
    func markClosed()
    func drainShared(env: AndroidStackEnv, wake: Waker) -> AndroidPageSharedBatch
    func takeShellAction() -> AndroidPageShellAction
    func dispatchEscape(env: AndroidStackEnv, wake: Waker) -> Bool
    func hasBackGestureHandler() -> Bool
    func dispatchBackGesture(_ event: BackGestureEvent, env: AndroidStackEnv, wake: Waker) -> Bool
    func runOnCloseRequest(env: AndroidStackEnv, wake: Waker) -> CloseResponse?
    func runOnQuit(env: AndroidStackEnv, wake: Waker)
    func runOnClose(env: AndroidStackEnv, wake: Waker)
    func touch(id: UInt64, phase: TouchPhase, x: Float, y: Float, timeSeconds: Double, env: AndroidStackEnv, wake: Waker)
    func pointer(id: UInt64, phase: TouchPhase, x: Float, y: Float, timeSeconds: Double, kind: PointerKind,
                 metrics: PointerMetrics?, env: AndroidStackEnv, wake: Waker)
    func hover(id: UInt64, at point: Vec2, kind: PointerKind, metrics: PointerMetrics?, env: AndroidStackEnv, wake: Waker)
    func leave()
    func mouseMove(id: UInt64, to point: Vec2, at time: Double)
    func mouseButton(id: UInt64, position: Vec2, button: PointerButton, pressed: Bool, at time: Double)
    func cancelMouse(at time: Double)
    func wheel(_ event: AndroidWheel, at time: Double)
    var currentCursor: Cursor { get }
    func takeDocumentPick() -> AndroidPickStep
    func deliverDocumentPick(_ id: UInt64, _ answer: AndroidPickAnswer) -> Bool
    func cancelFileDialogs()
    func takeUserPresence() -> (id: UInt64, options: UserPresenceOptions)?
    func deliverUserPresence(_ id: UInt64, _ result: UserPresenceResult) -> Bool
    func cancelUserPresence()
    func textInput(_ action: AndroidTextInputAction, env: AndroidStackEnv, wake: Waker) -> Bool
    func imeEdit(_ edit: AndroidImeEdit, env: AndroidStackEnv, wake: Waker) -> Bool
    func keyUp(_ event: KeyEvent, env: AndroidStackEnv, wake: Waker) -> Bool
    func finishComposition()
    func sampleEditor(fieldTapped: Bool) -> (AndroidEditorSnapshot, AndroidImeWindowSync)
    func clearImeWindow()
    func takeHaptics() -> [Haptic]
    /// Windows this page's `Tx.openSharedWindow` / `AppHandle.openSharedWindow` queued over its
    /// state (`AndroidPage::has_pending_shared_windows` / `take_pending_shared_windows`, b7c08e2ae).
    var hasPendingSharedWindows: Bool { get }
    func takePendingSharedWindows() -> [AnyWindowSpec]
    func stepHeadlessFrame(dt: Double, env: AndroidStackEnv, wake: Waker) -> Bool
    func tapKey(_ elementKey: String, env: AndroidStackEnv, wake: Waker) -> Bool
    func sendKey(_ event: KeyEvent, env: AndroidStackEnv, wake: Waker)
}

public extension AndroidPage {
    var touchGestureActive: Bool { false }
    func runOnQuit(env: AndroidStackEnv, wake: Waker) {}
    func hasBackGestureHandler() -> Bool { false }
    func dispatchBackGesture(_ event: BackGestureEvent, env: AndroidStackEnv, wake: Waker) -> Bool { false }
    func setHostVisible(_ visible: Bool) {}
    func listenForURLs(_ links: AndroidLinks?) {}
    func setHostFocused(_ focused: Bool) {}
    func takeDocumentPick() -> AndroidPickStep { .none }
    func deliverDocumentPick(_ id: UInt64, _ answer: AndroidPickAnswer) -> Bool { false }
    func takeUserPresence() -> (id: UInt64, options: UserPresenceOptions)? { nil }
    func deliverUserPresence(_ id: UInt64, _ result: UserPresenceResult) -> Bool { false }
    func cancelUserPresence() {}
    func pointer(id: UInt64, phase: TouchPhase, x: Float, y: Float, timeSeconds: Double, kind: PointerKind,
                 metrics: PointerMetrics?, env: AndroidStackEnv, wake: Waker) {
        touch(id: id, phase: phase, x: x, y: y, timeSeconds: timeSeconds, env: env, wake: wake)
    }
    func hover(id: UInt64, at point: Vec2, kind: PointerKind, metrics: PointerMetrics?, env: AndroidStackEnv, wake: Waker) {}
    func leave() {}
    func mouseMove(id: UInt64, to point: Vec2, at time: Double) {}
    func mouseButton(id: UInt64, position: Vec2, button: PointerButton, pressed: Bool, at time: Double) {}
    func cancelMouse(at time: Double) {}
    func wheel(_ event: AndroidWheel, at time: Double) {}
    var currentCursor: Cursor { .default }
    var hasPendingSharedWindows: Bool { false }
    func takePendingSharedWindows() -> [AnyWindowSpec] { [] }
    var transparent: Bool { false }
    var runtimeTransparent: Bool? { nil }
    var runtimeClearColor: Color? { nil }
    var excludeFromCapture: Bool { false }
    func setExcludeFromCapture(_ exclude: Bool) -> Bool { false }
    func setSystemChrome(_ chrome: SystemChrome) -> Bool { false }
    func setEffectiveTransparent(_ transparent: Bool) {}
    func receiveFrameCaptures() -> Bool { false }
    func cancelFrameCaptures(_ error: CaptureError) {}
    func notifyClockChange(_ kind: ClockChangeKind) {}
    func trimMemory(_ action: AndroidTrimMemoryAction) -> Bool { false }
}

/// Type-erased wrapper for an `AndroidPage` created from an `AppWindowSpec` or `AnyWindowSpec`.
public struct AndroidPageEntry {
    public let page: any AndroidPage

    public init(_ page: any AndroidPage) {
        self.page = page
    }

    public static func fromSpec<State>(
        _ spec: AppWindowSpec<State>,
        handle: WindowHandle? = nil,
        secondary: Bool = false
    ) -> AndroidPageEntry {
        let resolvedHandle = handle ?? WindowHandle(key: spec.key)
        return AndroidPageEntry(AndroidTypedPage(spec: spec, handle: resolvedHandle, secondary: secondary))
    }
}

/// Internal bridge allowing `AnyWindowSpec` to convert into an `AndroidPageEntry` without modifying
/// frozen `App.swift` or `WindowTypes.swift`.
internal protocol AndroidPageConvertible {
    func makeAndroidPageEntry() -> AndroidPageEntry
}

extension TypedHostedWindowEntry: AndroidPageConvertible {
    func makeAndroidPageEntry() -> AndroidPageEntry {
        AndroidPageEntry.fromSpec(spec, handle: handle, secondary: secondary)
    }
}

/// Root close and quit requests belong to the Activity. Closing an
/// additional page should only remove it from this stack.
internal final class AndroidActivityExit {
    var close = false
    var quit = false
    var rootQuitDelivered = false
    var rootCloseDelivered = false
    func take() -> (close: Bool, quit: Bool) {
        defer { close = false; quit = false }
        return (close, quit)
    }
}

private protocol AndroidActivityPage: AnyObject {
    var activityExit: AndroidActivityExit? { get set }
    func setFrameTime(_ time: Double)
    func finishActivityPage()
}

/// Concrete typed-state Android page backed by a lazily created `Runtime<State>`.
public final class AndroidTypedPage<State>: AndroidPage, AndroidActivityPage {
    public let key: String
    public let keepRunning: Bool
    public let startVisible: Bool
    public let transparent: Bool
    public let handle: WindowHandle

    private let spec: AppWindowSpec<State>
    private var savedHooks: SavedStateHooks<State>
    private var savedStateDelivered = false
    private var pendingState: State?
    private var colorScheme: ColorScheme
    private let shared: AppShared<State>
    private var runtime: Runtime<State>?
    private let documents = AndroidDocumentHost()
    private var incomingShares: IncomingShareInbox.Listening?
    private var incomingURLs: IncomingURLInbox.Listening?
    /// Override for tests or an embedder that supplies a custom provider.
    public var documentProvider: ((String) -> any FileHandleProvider)? = AndroidPicker.platformProvider
    private var effectiveTransparent: Bool
    private var onCreatedOnce: ((WindowHandle) -> Void)?
    private var onWindowHook: ((WindowHandle) -> Void)?
    private var onWindowReleasedHook: ((WindowHandle) -> Void)?
    private var readyNotified: Bool = false
    private var inspectionPresents: UInt64 = 0
    private var announced: Bool = false
    private var clockTime: Double = 0
    private var pageFocused = false
    internal var activityExit: AndroidActivityExit?

    internal func setFrameTime(_ time: Double) { clockTime = time }

    internal func finishActivityPage() {
        shared.closeHost()
        handle.markClosed()
    }

    internal func attachRoot(_ prepared: Runtime<State>) {
        precondition(runtime == nil)
        prepared.setWindowKey(spec.key)
        prepared.linkPrimarySharedState(owner: shared, waker: prepared.waker)
        prepared.setOsDrag(false)
        prepared.setPointerLockPolicy(.unsupported)
        runtime = prepared
        // The single Activity root ran App.makeRuntime before mounting.
        savedStateDelivered = savedHooks.initial != nil && savedHooks.restore != nil
    }

    internal var pageCompositor: AnyCompositor<State>? { spec.compositor }
    internal var pageShared: AppShared<State> { shared }
    internal var pageFonts: [Data] { spec.appSpec.fonts }
    private var appliedTouchControls: Bool?
    public private(set) var excludeFromCapture: Bool

    public func setSystemChrome(_ chrome: SystemChrome) -> Bool {
        runtime?.setSystemChrome(chrome) ?? false
    }

    @discardableResult
    public func setExcludeFromCapture(_ exclude: Bool) -> Bool {
        guard exclude != excludeFromCapture else { return false }
        excludeFromCapture = exclude
        return true
    }
    public private(set) var imeWindow: AndroidImeWindow = AndroidImeWindow()

    public init(spec: AppWindowSpec<State>, handle: WindowHandle, secondary: Bool = false) {
        self.spec = spec
        self.savedHooks = spec.savedStateHooks
        self.excludeFromCapture = spec.excludeFromCaptureValue ?? false
        self.key = spec.key
        self.handle = handle
        self.keepRunning = spec.keepRunning || secondary
        // Secondary windows attached via App.window(_:) start hidden until opened via WindowHandle/AppHandle.
        self.startVisible = !secondary && spec.options.visible && !spec.windowless
        self.transparent = spec.options.transparent
        self.effectiveTransparent = spec.options.transparent
        self.colorScheme = spec.colorScheme
        self.shared = spec.appShared ?? AppShared<State>()
        self.onCreatedOnce = spec.onCreated
        self.onWindowHook = spec.onWindow
        self.onWindowReleasedHook = spec.onWindowReleased
    }

    deinit {
        notifyReleased()
    }

    public var srgbBlend: Bool {
        runtime?.srgbBlend ?? spec.appSpec.srgbBlend
    }

    public var mediaKeys: Bool {
        spec.mediaKeys
    }

    public var hasFocus: Bool {
        runtime?.focusedPath != nil
    }

    public var touchGestureActive: Bool { runtime?.touchGestureActive == true }
    public var runtimeViewport: Vec2? { runtime?.viewport }
    public var runtimePixelScale: Float? { runtime?.pixelScale }
    public var runtimeSystemDark: Bool? { runtime?.systemDark }
    public var runtimeSafeArea: SIMD4<Float>? { runtime?.cxSettings.safeAreaInsets }
    public var runtimeKeyboardInset: Float? { runtime?.keyboardInset() }
    public var runtimeTransparent: Bool? { runtime != nil ? effectiveTransparent : nil }
    public var runtimeClearColor: Color? { runtime?.clearColor }

    public func setEffectiveTransparent(_ transparent: Bool) {
        effectiveTransparent = transparent
        if let rt = runtime {
            rt.clearColor = transparent ? Color(r: 0, g: 0, b: 0, a: 0) : Color(r: 0, g: 0, b: 0, a: 1)
        }
    }

    /// Direct typed access to the lazily constructed `Runtime<State>`, if instantiated.
    public var underlyingRuntime: Runtime<State>? { runtime }

    public func connectShared(wake: Waker) {
        shared.connect(wake)
    }

    public func listenForURLs(_ links: AndroidLinks?) {
        incomingURLs?.cancel()
        incomingURLs = links?.listen(shared: shared, hook: spec.onOpenUrl)
        incomingShares?.cancel()
        incomingShares = links?.shares.listen(shared: shared, hook: spec.onShareHook)
    }

    public func ensureRuntime(env: AndroidStackEnv, wake: Waker) {
        if runtime != nil { return }
        let dark = androidEffectiveDark(scheme: colorScheme, systemDark: env.dark)
        let rt = Runtime<State>(
            state: pendingState ?? spec.appSpec.makeState(),
            viewport: env.viewport,
            pixelScale: max(1.0, env.scale),
            systemDark: spec.appSpec.dark ?? dark,
            reducedMotion: env.reducedMotion,
            waker: wake,
            onKey: spec.appSpec.onKey,
            view: spec.appSpec.view
        )
        pendingState = nil
        rt.windowFocused = false
        rt.setMediaKeys(spec.mediaKeys)
        if let strictKeys = spec.appSpec.strictKeys { rt.setStrictKeys(strictKeys) }
        rt.setWindowKey(spec.key)
        rt.setOsDrag(false)
        rt.setPointerLockPolicy(.unsupported)
        rt.seedWindowAppearance(colorScheme)
        rt.onShare = spec.onShareHook
        rt.onOpenUrl = spec.onOpenUrl
        rt.onBackGesture = spec.desktopBuilder?.onBackGestureHook
        rt.onMagicTap = spec.desktopBuilder?.onMagicTapHook
        rt.onNetworkChange = spec.desktopBuilder?.onNetworkChangeHook
        rt.setOnClockChange(spec.desktopBuilder?.onClockChangeHook ?? spec.appSpec.onClockChange)
        rt.windowTitle = spec.appSpec.title
        rt.recordEvents = false
        rt.srgbBlend = spec.appSpec.srgbBlend
        rt.configureFamilyFeatures(spec.appSpec.familyFeatureDefaults)
        rt.setMaxNativeMaterials(spec.maxNativeMaterials)
        rt.gpuLossPolicy = spec.gpuLossPolicy
        rt.textDisplayPolicy = spec.textDisplayPolicy
        rt.clearColor = effectiveTransparent ? Color(r: 0, g: 0, b: 0, a: 0) : Color(r: 0, g: 0, b: 0, a: 1)
        rt.poll = spec.appSpec.poll
        rt.motionNeedsCause = true
        rt.turnHooks = spec.appSpec.turnHooks
        rt.onAppFileDrop = spec.appSpec.onFileDrop
        rt.onFileDrop = spec.appSpec.onFileDropPhase
        rt.fitHeight = spec.fitContentHeight
        spec.configureRuntime?(rt)
        rt.runInitialSetup(spec.appSpec.setupState, then: spec.appSpec.setup, waker: wake)
        rt.sharedWindowSettings = SharedWindowSettings(spec)
        rt.seedSystemChrome(spec.systemChrome)
        rt.attachSystemChromeHandle(handle)
        if let close = spec.onClose { rt.onClose = close }
        rt.onQuit = spec.onQuit
        rt.onActiveTrim = spec.onActiveTrim
        rt.onRest = spec.onRest
        rt.trimHeapAtRest = spec.trimHeapAtRest
        rt.trimCHeapAtRest = spec.trimCHeapAtRest
        rt.onClipboardChange = spec.onClipboardChange
        rt.onFrameLanded = spec.onFrameLanded
        rt.edrHasCompositor = spec.compositor != nil
        rt.edrWideColor = spec.wideColor
        rt.onWindowEvent = spec.onWindowEvent
        rt.installPointerMap(spec.pointerMap)
        rt.installPopupMenus(from: spec)
        if let keymap = spec.initialKeymap { rt.setKeymap(keymap) }
        rt.onEdrHeadroom = spec.onEdrHeadroom
        // b7c08e2ae: a primary app with `App.sharedWindow` pages shares its state with them
        // (shared secondaries link in `configureRuntime`).
        rt.linkPrimarySharedState(owner: shared, waker: wake)
        // Re-apply Android environment overrides after configureRuntime.
        rt.setViewport(env.viewport, pixelScale: max(1.0, env.scale))
        rt.setSystemDark(spec.appSpec.dark ?? dark)
        _ = rt.setSafeAreaInsets(env.safeArea)
        rt.setKeyboardInset(env.keyboardInset)
        syncPreferences(rt, env)
        rt.textMenus = true
        if let timeout = env.touchLongPress { rt.setTouchLongPress(timeout) }
        self.runtime = rt
    }

    private func syncPreferences(_ rt: Runtime<State>, _ env: AndroidStackEnv) {
        rt.setDisplayFeatures(env.displayFeatures)
        if appliedTouchControls != env.touchControls {
            appliedTouchControls = env.touchControls
            rt.setPrimaryPointer(env.touchControls ? .touch : .hover)
        }
        if let accent = env.accent { rt.setSystemAccent(accent) }
        rt.setSystemReducedTransparency(env.reducedTransparency)
        rt.setSystemReducedMotion(env.reducedMotion)
        rt.setSystemIncreasedContrast(env.increasedContrast)
        rt.setSystemTextScale(env.textScale)
        if let status = env.networkStatus { rt.setNetworkStatus(status) }
        if let cycle = env.hourCycle { rt.syncOSHourCycleEvent(cycle) }
    }

    public func syncEnv(_ env: AndroidStackEnv) {
        let dark = androidEffectiveDark(scheme: colorScheme, systemDark: env.dark)
        if let rt = runtime {
            rt.setViewport(env.viewport, pixelScale: max(1.0, env.scale))
            rt.setSystemDark(spec.appSpec.dark ?? dark)
            _ = rt.setSafeAreaInsets(env.safeArea)
            rt.setKeyboardInset(env.keyboardInset)
            rt.setTouchLongPress(env.touchLongPress ?? 0)
            syncPreferences(rt, env)
        }
        handle.setSurfaceScale(Double(env.scale))
    }

    public func setColorScheme(_ scheme: ColorScheme, systemDark: Bool) {
        colorScheme = scheme
        let dark = androidEffectiveDark(scheme: scheme, systemDark: systemDark)
        if let rt = runtime {
            rt.setColorScheme(scheme)
            rt.setSystemDark(dark)
        }
    }

    public func announceCreated() {
        guard !announced else { return }
        announced = true
        if let created = onCreatedOnce {
            onCreatedOnce = nil
            created(handle)
        }
        onWindowHook?(handle)
    }

    private func notifyReleased() {
        guard announced else { return }
        announced = false
        onWindowReleasedHook?(handle)
    }

    internal func notifyReadyAfterDraw() {
        inspectionPresents &+= 1
        guard !readyNotified else { return }
        readyNotified = true
        handle.setReady(true)
        spec.onReady?(handle)
    }

    public func receiveFrameCaptures() -> Bool {
        guard let runtime, runtime.hasCaptureAnswers else { return false }
        runtime.deliverCaptureAnswers(at: clockTime)
        return true
    }

    public func cancelFrameCaptures(_ error: CaptureError) {
        runtime?.cancelFrameCaptures(error)
    }

    public func notifyClockChange(_ kind: ClockChangeKind) {
        runtime?.notifyClockChange(kind)
    }

    public func trimMemory(_ action: AndroidTrimMemoryAction) -> Bool {
        guard let runtime else { return false }
        return runtime.androidTrimMemory(action, at: clockTime, warning: spec.onMemoryWarning)
    }

    private func releaseHiddenDamage() {
        // A retained copy belongs to the surface that just left the foreground.
        // Discard it before this page can render into the shared surface again.
        runtime?.companions.gpu.releaseDamage = true
    }

    public func setActive(_ active: Bool, env: AndroidStackEnv, wake: Waker) {
        let visible = active && env.hostVisible
        if !visible { releaseHiddenDamage() }
        shared.setVisible(visible)
        handle.updateVisibility(visible)
        if active {
            ensureRuntime(env: env, wake: wake)
            syncEnv(env)
            if let rt = runtime {
                rt.setLiveVisible(env.hostVisible, at: clockTime)
                setHostFocused(env.hostFocused)
                rt.imeReset = true
                rt.markNeedsCommit()
            }
        } else {
            handle.setSurfaceScale(nil)
            if let rt = runtime {
                rt.finishComposition(at: clockTime)
                setHostFocused(false)
                rt.setLiveVisible(false, at: clockTime)
            }
            imeWindow.clear()
        }
    }

    public func setHostVisible(_ visible: Bool) {
        if !visible { releaseHiddenDamage() }
        shared.setVisible(visible)
        handle.updateVisibility(visible)
        runtime?.setLiveVisible(visible, at: clockTime)
    }

    public func setHostFocused(_ focused: Bool) {
        guard focused != pageFocused, let runtime else { return }
        pageFocused = focused
        runtime.windowFocus(focused, at: clockTime)
    }

    public func markClosed() {
        releaseHiddenDamage()
        notifyReleased()
        handle.setSurfaceScale(nil)
        handle.updateVisibility(false)
        readyNotified = false
        handle.setReady(false)
        shared.setVisible(false)
        if let rt = runtime {
            setHostFocused(false)
            rt.setLiveVisible(false, at: clockTime)
        }
        imeWindow.clear()
    }

    public func drainShared(env: AndroidStackEnv, wake: Waker) -> AndroidPageSharedBatch {
        if runtime == nil {
            let drained = shared.take()
            if drained.quit || drained.relaunch { activityExit?.quit = true }
            if drained.isEmpty {
                return AndroidPageSharedBatch()
            }
            // If updates exist, instantiate runtime so updates apply immediately.
            if !drained.updates.isEmpty || !drained.updateIfs.isEmpty || !drained.orderedUpdates.isEmpty ||
                !drained.shares.isEmpty {
                ensureRuntime(env: env, wake: wake)
                if let rt = runtime {
                    for fn in drained.orderedUpdates {
                        _ = rt.updateIfOrdered(at: clockTime, fn)
                    }
                    for content in drained.shares { rt.dispatchShare(content, at: clockTime) }
                }
            }
            return AndroidPageSharedBatch(
                woken: !drained.isEmpty,
                window: drained.window,
                activation: drained.activation,
                colorScheme: drained.colorScheme
            )
        }
        guard let rt = runtime else {
            return AndroidPageSharedBatch()
        }
        let drained = shared.applyStateUpdates(to: rt, at: clockTime)
        if drained.quit || drained.relaunch { activityExit?.quit = true }
        let updated = rt.syncSharedStateRevision()
        return AndroidPageSharedBatch(
            woken: updated || drained.changedByUpdates || !drained.isEmpty,
            window: drained.window,
            activation: drained.activation,
            colorScheme: drained.colorScheme
        )
    }

    public func takeShellAction() -> AndroidPageShellAction {
        guard let rt = runtime else { return .none }
        if let activityExit, rt.quitRequested || rt.relaunchRequested {
            activityExit.quit = true
            rt.quitRequested = false
            rt.clearShellRequests()
        }
        let userClose = rt.takeUserCloseRequest()
        if rt.closeWindowRequested {
            rt.clearShellRequests()
            return .close
        }
        return userClose ? .userCloseRequest : .none
    }

    public func hasBackGestureHandler() -> Bool {
        runtime?.hasBackGestureHandler() ?? (spec.desktopBuilder?.onBackGestureHook != nil)
    }

    public func dispatchBackGesture(_ event: BackGestureEvent, env: AndroidStackEnv, wake: Waker) -> Bool {
        ensureRuntime(env: env, wake: wake)
        return runtime?.handleBackGesture(event) == true
    }

    public func dispatchEscape(env: AndroidStackEnv, wake: Waker) -> Bool {
        ensureRuntime(env: env, wake: wake)
        guard let rt = runtime else { return false }
        return AndroidMachine.dispatchBackEscape(to: rt, at: clockTime)
    }

    public func runOnCloseRequest(env: AndroidStackEnv, wake: Waker) -> CloseResponse? {
        guard let hook = spec.onCloseRequest else { return nil }
        ensureRuntime(env: env, wake: wake)
        guard let rt = runtime else { return nil }
        var response = CloseResponse.close
        rt.update(at: clockTime) { s, tx in
            response = hook(&s, &tx)
        }
        return response
    }

    private var quitDelivered = false

    public func runOnQuit(env: AndroidStackEnv, wake: Waker) {
        guard !quitDelivered, spec.onQuit != nil || runtime?.onQuit != nil else { return }
        quitDelivered = true
        ensureRuntime(env: env, wake: wake)
        runtime?.dispatchQuit(at: clockTime)
    }

    public func runOnClose(env: AndroidStackEnv, wake: Waker) {
        ensureRuntime(env: env, wake: wake)
        guard let rt = runtime else { return }
        _ = rt.dispatchClose(at: clockTime)
    }

    public func touch(
        id: UInt64,
        phase: TouchPhase,
        x: Float,
        y: Float,
        timeSeconds: Double,
        env: AndroidStackEnv,
        wake: Waker
    ) {
        ensureRuntime(env: env, wake: wake)
        guard let rt = runtime else { return }
        AndroidTouch.dispatch(
            to: rt,
            id: id,
            phase: phase,
            x: x,
            y: y,
            timeSeconds: timeSeconds,
            longPressSeconds: env.touchLongPress
        )
    }

    public func pointer(id: UInt64, phase: TouchPhase, x: Float, y: Float, timeSeconds: Double, kind: PointerKind,
                        metrics: PointerMetrics?, env: AndroidStackEnv, wake: Waker) {
        ensureRuntime(env: env, wake: wake)
        guard let runtime else { return }
        let point = runtime.inputPoint(fromWindow: Vec2(x, y))
        AndroidTouch.dispatch(to: runtime, id: id, phase: phase, x: point.x, y: point.y, timeSeconds: timeSeconds,
                              longPressSeconds: env.touchLongPress, kind: kind,
                              metrics: metrics?.dividingContactSize(by: runtime.zoom()))
    }

    public func hover(id: UInt64, at point: Vec2, kind: PointerKind, metrics: PointerMetrics?, env: AndroidStackEnv, wake: Waker) {
        ensureRuntime(env: env, wake: wake)
        guard let runtime else { return }
        let sample = PointerTelemetry(kind: kind, id: id, metrics: metrics?.dividingContactSize(by: runtime.zoom()))
        runtime.dispatchMappedHover(at: runtime.mapWindowPoint(point), time: clockTime, telemetry: sample)
    }

    public func leave() { runtime?.pointerLeave(at: clockTime) }

    public func takeUserPresence() -> (id: UInt64, options: UserPresenceOptions)? {
        runtime?.takeUserPresence()
    }

    public func deliverUserPresence(_ id: UInt64, _ result: UserPresenceResult) -> Bool {
        runtime?.answerUserPresence(id, result) ?? false
    }

    public func cancelUserPresence() {
        runtime?.cancelUserPresence()
    }

    public func takeDocumentPick() -> AndroidPickStep {
        guard let runtime else { return .none }
        return documents.take(runtime, at: clockTime)
    }

    public func deliverDocumentPick(_ id: UInt64, _ answer: AndroidPickAnswer) -> Bool {
        guard let runtime else { return false }
        return documents.deliver(to: runtime, id: id, answer: answer, at: clockTime, makeProvider: documentProvider)
    }

    public func cancelFileDialogs() {
        runtime?.cancelFileDialogs(at: clockTime)
        runtime?.cancelShares(at: clockTime)
    }

    public func textInput(_ action: AndroidTextInputAction, env: AndroidStackEnv, wake: Waker) -> Bool {
        ensureRuntime(env: env, wake: wake)
        guard let rt = runtime else { return false }
        return AndroidInput.applyTextInput(action, to: rt, at: clockTime)
    }

    public func imeEdit(_ edit: AndroidImeEdit, env: AndroidStackEnv, wake: Waker) -> Bool {
        ensureRuntime(env: env, wake: wake)
        guard let rt = runtime else { return false }
        return imeWindow.apply(edit, to: rt, at: clockTime)
    }

    public func keyUp(_ event: KeyEvent, env: AndroidStackEnv, wake: Waker) -> Bool {
        ensureRuntime(env: env, wake: wake)
        guard let rt = runtime else { return false }
        return rt.keyUp(event, at: clockTime)
    }

    public func finishComposition() {
        runtime?.finishComposition(at: clockTime)
    }

    public func sampleEditor(fieldTapped: Bool = false) -> (AndroidEditorSnapshot, AndroidImeWindowSync) {
        guard let rt = runtime else {
            imeWindow.clear()
            return (AndroidEditorSnapshot(), .none)
        }
        let editor = AndroidEditor.sample(from: rt, fieldTapped: fieldTapped)
        let sync = imeWindow.syncAfterFrame(from: rt, editor: editor)
        return (editor, sync)
    }

    public func clearImeWindow() {
        imeWindow.clear()
    }

    public var hasPendingSharedWindows: Bool {
        guard let runtime else { return false }
        // AppHandle may create the shared state slot after the first frame.
        return runtime.hasPendingSharedWindows || SharedStateRegistry.existingSlot(for: shared)?.hasPendingOpens == true
    }

    public func takePendingSharedWindows() -> [AnyWindowSpec] {
        runtime?.takeNativeSharedWindows() ?? []
    }

    public func takeHaptics() -> [Haptic] {
        // Upstream f3e914e86: drain the page runtime's host haptic queue (Tx::haptic requests
        // collected by `Runtime.takeHaptics`) instead of returning nothing.
        runtime?.takeHaptics() ?? []
    }

    public func stepHeadlessFrame(dt: Double, env: AndroidStackEnv, wake: Waker) -> Bool {
        ensureRuntime(env: env, wake: wake)
        guard let rt = runtime else { return false }
        clockTime += max(0, dt)
        _ = rt.frame(at: clockTime)
        notifyReadyAfterDraw()
        return rt.isAnimating
    }

    public func tapKey(_ elementKey: String, env: AndroidStackEnv, wake: Waker) -> Bool {
        ensureRuntime(env: env, wake: wake)
        guard let rt = runtime else { return false }
        if rt.viewCommitCount == 0 {
            _ = rt.frame(at: clockTime)
        }
        guard let pos = rt.find(elementKey) else { return false }
        rt.pointerMove(to: pos, at: clockTime)
        rt.pointerDown(at: pos, at: clockTime)
        rt.pointerUp(at: pos, at: clockTime)
        clockTime += 1.0 / 60.0
        _ = rt.frame(at: clockTime)
        return true
    }

    public func sendKey(_ event: KeyEvent, env: AndroidStackEnv, wake: Waker) {
        ensureRuntime(env: env, wake: wake)
        guard let rt = runtime else { return }
        if rt.viewCommitCount == 0 {
            _ = rt.frame(at: clockTime)
        }
        _ = rt.keyDown(event, isRepeat: false, at: clockTime)
        _ = rt.frame(at: clockTime)
    }
}

/// Thread-safe queue bridging `WindowHandle.bind` callbacks into `AndroidPageStack.pump()`.
private final class AndroidHandleEventQueue: @unchecked Sendable {
    private let lock = NSLock()
    enum Request {
        case window(WindowHandleRequest)
        case excludeFromCapture(Bool)
        case systemChrome(SystemChrome)
    }

    private var events: [(slot: Int, request: Request)] = []

    func push(slot: Int, request: Request) {
        lock.lock()
        events.append((slot, request))
        lock.unlock()
    }

    func drain() -> [(slot: Int, request: Request)] {
        lock.lock()
        let out = events
        events.removeAll(keepingCapacity: true)
        lock.unlock()
        return out
    }

    func clear() {
        lock.lock()
        events.removeAll()
        lock.unlock()
    }
}

/// Full-screen in-activity page stack for Android (`open_window`, `App.window`,
/// `WindowHandle`, Back navigation, `onCloseRequest`, and `onClose`).
///
/// Slot `0` is always the root window (pinned at `visibleStack[0]`). Windows added through
/// `App.window` or opened dynamically with `RuneMultiWindow.openWindow` get stable slot indices;
/// visible pages stack full-screen above slot `0`, while hidden or `keepRunning` pages stay
/// retained in `slots` until shown or closed (`platform/android/stack.rs`).
public final class AndroidPageStack {
    /// Maximum nested pump iterations per host turn (guards against re-entrant open/close loops).
    public static let maxPumpRounds: Int = 16

    private var slots: [(any AndroidPage)?] = []
    /// Bottom-to-top order of currently presented pages. Slot `0` (root) is always at index `0`.
    private var visibleStack: [Int] = []
    private var pendingSavedPages: [[UInt8]: [UInt8]] = [:]
    private var restoringOrder = false
    private var shuttingDown = false
    private var activityExit: AndroidActivityExit?

    /// The main runtime is already set up by App.makeRuntime and may include a
    /// scene or launch hooks. Reuse it instead of initializing a second state.
    internal func mountActivity<State>(_ app: App<State>, root: Runtime<State>, exit: AndroidActivityExit) {
        shutdown()
        activityExit = exit
        let page = AndroidTypedPage(spec: .fromApp("main", app), handle: WindowHandle(key: "main"))
        page.attachRoot(root)
        links.prepare()
        defer { links.settle() }
        beginRestoration(SavedStateScope.staged, root: page.key)
        addEntry(AndroidPageEntry(page), forceRoot: true)
        for spec in RuneMultiWindow.flatten(app.childWindows) {
            addSpec(spec, forceRoot: false)
        }
        finishRestoration(SavedStateScope.staged)
    }

    internal func setFrameTime(_ time: Double) {
        for case let p as any AndroidActivityPage in slots.compactMap({ $0 }) { p.setFrameTime(time) }
    }

    internal func containsPage(_ page: any AndroidPage) -> Bool {
        slots.contains { $0 === page }
    }
    // Prompt IDs are local to a Runtime. A separate bridge ID prevents a late
    // reply for a popped page from unlocking the next page with the same local ID.
    private var nextDocumentID: UInt64 = 0
    private var pendingDocument: (bridgeID: UInt64, localID: UInt64, slot: Int)?
    private var nextPresenceID: UInt64 = 0
    private var pendingPresence: (bridgeID: UInt64, localID: UInt64, slot: Int)?
    private let handleEvents = AndroidHandleEventQueue()
    private let waker: Waker
    public private(set) var env: AndroidStackEnv

    public let links: AndroidLinks

    public init(waker: Waker = Waker(), env: AndroidStackEnv = AndroidStackEnv(), links: AndroidLinks = AndroidLinks()) {
        self.waker = waker
        self.env = env
        self.links = links
    }

    public var depth: Int { visibleStack.count }

    /// A covered page still belongs to the window. A transparent sheet must
    /// never make the contents of the window underneath it capturable.
    public var excludeFromCapture: Bool {
        visibleStack.contains { slots[$0]?.excludeFromCapture == true }
    }

    public var topKey: String? {
        guard let slot = visibleStack.last, slot < slots.count else { return nil }
        return slots[slot]?.key
    }

    public var visibleKeys: [String] {
        visibleStack.compactMap { slot in
            guard slot < slots.count else { return nil }
            return slots[slot]?.key
        }
    }

    public func hasLiveKey(_ key: String) -> Bool {
        slots.contains { $0?.key.utf8.elementsEqual(key.utf8) == true }
    }

    public var topHasFocus: Bool {
        topPage?.hasFocus ?? false
    }

    public var topTouchGestureActive: Bool { topPage?.touchGestureActive == true }

    public var topPage: (any AndroidPage)? {
        guard let slot = visibleStack.last, slot < slots.count else { return nil }
        return slots[slot]
    }

    public var topImeWindow: AndroidImeWindow? {
        topPage?.imeWindow
    }

    public var topSrgbBlend: Bool {
        topPage?.srgbBlend ?? true
    }

    public var topTransparent: Bool {
        topPage?.transparent ?? false
    }

    public var topMediaKeys: Bool {
        topPage?.mediaKeys ?? false
    }

    /// Replaces the stack with the initial windows. The first window becomes the root page
    /// (slot `0`); any additional windows from `App.window` are registered behind or above it
    /// according to visibility.
    public func setInitial(_ specs: [AnyWindowSpec]) {
        installInitial(specs, bundle: SavedStateScope.staged)
    }

    public func setInitial(_ specs: [AnyWindowSpec], savedState: [UInt8]?) {
        installInitial(specs, bundle: savedState.flatMap(SavedStateBundle.decode))
    }

    private func installInitial(_ specs: [AnyWindowSpec], bundle: SavedStateBundle?) {
        shutdown()
        links.prepare()
        defer { links.settle() }
        let flat = RuneMultiWindow.flatten(specs)
        beginRestoration(bundle, root: flat.first?.key ?? "main")
        for (index, spec) in flat.enumerated() {
            _ = addSpec(spec, forceRoot: index == 0)
        }
        finishRestoration(bundle)
    }

    /// Convenience helper to seed the stack with pre-built `AndroidPageEntry` entries.
    public func setInitialEntries(_ entries: [AndroidPageEntry]) {
        shutdown()
        links.prepare()
        defer { links.settle() }
        for (index, entry) in entries.enumerated() {
            _ = addEntry(entry, forceRoot: index == 0)
        }
    }

    /// Pushes a typed `AppWindowSpec` directly onto the stack (equivalent to `openWindow` + `pump`).
    @discardableResult
    public func openPage<State>(_ spec: AppWindowSpec<State>) -> WindowHandle {
        let handle = WindowHandle(key: spec.key)
        let anySpec = AnyWindowSpec(spec, handle: handle, secondary: false)
        _ = addSpec(anySpec, forceRoot: slots.isEmpty)
        return handle
    }

    public func setViewport(_ viewport: Vec2, scale: Float) {
        env.viewport = viewport
        env.scale = scale
        topPage?.syncEnv(env)
    }

    public func setSafeArea(_ insets: SIMD4<Float>) {
        env.safeArea = insets
        topPage?.syncEnv(env)
    }

    public func setKeyboardInset(_ points: Float) {
        env.keyboardInset = points
        topPage?.syncEnv(env)
    }

    public func setDark(_ dark: Bool) {
        env.dark = dark
        topPage?.syncEnv(env)
    }

    public func setDisplayFeatures(_ features: [DisplayFeature]) {
        env.displayFeatures = features.map { $0.sanitized() }
        topPage?.syncEnv(env)
    }

    @discardableResult
    public func setNetworkStatus(_ status: NetworkStatus) -> Bool {
        let clean = status.sanitized()
        guard clean != env.networkStatus else { return false }
        env.networkStatus = clean
        topPage?.syncEnv(env)
        return true
    }

    @discardableResult
    public func setHourCycle(_ cycle: HourCycle) -> Bool {
        guard env.hourCycle != cycle else { return false }
        env.hourCycle = cycle
        topPage?.syncEnv(env)
        return true
    }

    public func setAccent(_ accent: SystemAccent) {
        env.accent = accent
        topPage?.syncEnv(env)
    }

    public func setReducedTransparency(_ reduced: Bool) {
        env.reducedTransparency = reduced
        topPage?.syncEnv(env)
    }

    public func setReducedMotion(_ reduced: Bool) {
        env.reducedMotion = reduced
        topPage?.syncEnv(env)
    }

    public func setIncreasedContrast(_ increased: Bool) {
        env.increasedContrast = increased
        topPage?.syncEnv(env)
    }

    public func setTextScale(_ raw: Float) {
        env.textScale = AndroidMachine.sanitizeTextScale(raw)
        topPage?.syncEnv(env)
    }

    public func setTouchControls(_ touch: Bool) {
        env.touchControls = touch
        topPage?.syncEnv(env)
    }

    public func setHostVisible(_ visible: Bool) {
        guard env.hostVisible != visible else { return }
        env.hostVisible = visible
        topPage?.setHostVisible(visible)
    }

    public func setHostFocused(_ focused: Bool) {
        guard env.hostFocused != focused else { return }
        env.hostFocused = focused
        topPage?.setHostFocused(focused)
    }

    public func setTouchLongPress(_ seconds: Double?) {
        env.touchLongPress = seconds
        topPage?.syncEnv(env)
    }

    public func touch(id: UInt64, phase: TouchPhase, x: Float, y: Float, timeSeconds: Double,
                      kind: PointerKind = .touch, metrics: PointerMetrics? = nil) {
        topPage?.pointer(id: id, phase: phase, x: x, y: y, timeSeconds: timeSeconds, kind: kind,
                         metrics: metrics, env: env, wake: waker)
    }

    public func hover(id: UInt64, at point: Vec2, kind: PointerKind, metrics: PointerMetrics? = nil) {
        topPage?.hover(id: id, at: point, kind: kind, metrics: metrics, env: env, wake: waker)
    }

    public func leave() { topPage?.leave() }

    @discardableResult
    public func textInput(_ action: AndroidTextInputAction) -> Bool {
        topPage?.textInput(action, env: env, wake: waker) ?? false
    }

    @discardableResult
    public func imeEdit(_ edit: AndroidImeEdit) -> Bool {
        topPage?.imeEdit(edit, env: env, wake: waker) ?? false
    }

    @discardableResult
    public func keyUp(_ event: KeyEvent) -> Bool {
        topPage?.keyUp(event, env: env, wake: waker) ?? false
    }

    public func finishComposition() {
        topPage?.finishComposition()
    }

    public func clearImeWindow() {
        for page in slots {
            page?.clearImeWindow()
        }
    }

    public func sampleEditor(fieldTapped: Bool = false) -> (AndroidEditorSnapshot, AndroidImeWindowSync) {
        topPage?.sampleEditor(fieldTapped: fieldTapped) ?? (AndroidEditorSnapshot(), .none)
    }

    private func keyIsOpen(_ key: String) -> Bool {
        hasLiveKey(key)
    }

    @discardableResult
    private func addSpec(_ spec: AnyWindowSpec, forceRoot: Bool) -> Bool {
        guard let convertible = spec.nativeHostEntry as? AndroidPageConvertible else {
            return false
        }
        return addEntry(convertible.makeAndroidPageEntry(), forceRoot: forceRoot)
    }

    @discardableResult
    private func addEntry(_ entry: AndroidPageEntry, forceRoot: Bool) -> Bool {
        guard !shuttingDown else { return false }
        let page = entry.page
        if keyIsOpen(page.key) {
            return false
        }
        (page as? any AndroidActivityPage)?.activityExit = activityExit
        let slot = slots.count
        let startVisible = forceRoot || (!restoringOrder && page.startVisible)
        let queue = handleEvents
        let wake = waker
        page.handle.bind(slot: slot) { boundSlot, request in
            queue.push(slot: boundSlot, request: .window(request))
            wake.wake()
        }
        page.handle.bindExtended { request in
            switch request {
            case .setExcludeFromCapture(let exclude):
                queue.push(slot: slot, request: .excludeFromCapture(exclude))
            case .setSystemChrome(let chrome):
                queue.push(slot: slot, request: .systemChrome(chrome))
            default: return
            }
            wake.wake()
        }
        page.connectShared(wake: waker)
        page.listenForURLs(links)
        slots.append(page)
        let pending = pendingSavedPages.removeValue(forKey: Array(page.key.utf8))
        (page as? any AndroidStatePage)?.restoreInitial(pending)
        if startVisible {
            pushVisible(slot)
            return true
        }
        // WindowHandle defaults to visible. A hidden keep-running page
        // has no initial push or pop to correct it.
        page.setActive(false, env: env, wake: waker)
        return false
    }

    private func pushVisible(_ slot: Int) {
        let prevTop = visibleStack.last
        if prevTop == slot { return }
        if let prev = prevTop, prev < slots.count, let prevPage = slots[prev] {
            prevPage.setActive(false, env: env, wake: waker)
        }
        if let existingPos = visibleStack.firstIndex(of: slot) {
            visibleStack.remove(at: existingPos)
        }
        visibleStack.append(slot)
        if slot < slots.count, let page = slots[slot] {
            page.setActive(true, env: env, wake: waker)
            page.announceCreated()
        }
    }

    @discardableResult
    private func showSlot(_ slot: Int) -> Bool {
        guard slot != 0, slot < slots.count, slots[slot] != nil else { return false }
        if visibleStack.last == slot { return false }
        pushVisible(slot)
        return true
    }

    @discardableResult
    private func focusSlot(_ slot: Int) -> Bool {
        guard slot != 0, visibleStack.contains(slot) else { return false }
        if visibleStack.last == slot { return false }
        pushVisible(slot)
        return true
    }

    @discardableResult
    private func hideSlot(_ slot: Int) -> Bool {
        guard slot != 0, let pos = visibleStack.firstIndex(of: slot) else { return false }
        let wasTop = pos + 1 == visibleStack.count
        visibleStack.remove(at: pos)
        if slot < slots.count, let page = slots[slot] {
            page.setActive(false, env: env, wake: waker)
        }
        if wasTop, let next = visibleStack.last, next < slots.count, let nextPage = slots[next] {
            nextPage.setActive(true, env: env, wake: waker)
        }
        return true
    }

    @discardableResult
    private func closeSlot(_ slot: Int) -> Bool {
        if slot == 0 { activityExit?.close = true; return false }
        guard slot < slots.count, let page = slots[slot] else { return false }
        let visiblePos = visibleStack.firstIndex(of: slot)
        let keep = page.keepRunning
        // Closing an already-hidden keepRunning page is a no-op (does not double-run onClose).
        if visiblePos == nil && keep {
            return false
        }
        let wasTop = visiblePos.map { $0 + 1 == visibleStack.count } ?? false
        if let pos = visiblePos {
            visibleStack.remove(at: pos)
        }
        page.cancelFrameCaptures(.windowClosed)
        if visiblePos != nil {
            page.runOnClose(env: env, wake: waker)
        }
        page.cancelFileDialogs()
        page.cancelUserPresence()
        if pendingDocument?.slot == slot { pendingDocument = nil }
        if pendingPresence?.slot == slot { pendingPresence = nil }
        page.markClosed()
        if !keep {
            page.handle.unbindExtended()
            if activityExit != nil { (page as? any AndroidActivityPage)?.finishActivityPage() }
            page.listenForURLs(nil)
            slots[slot] = nil
        }
        if wasTop, let next = visibleStack.last, next < slots.count, let nextPage = slots[next] {
            nextPage.setActive(true, env: env, wake: waker)
        }
        return true
    }

    @discardableResult
    private func requestCloseSlot(_ slot: Int) -> Bool {
        guard slot != 0, slot < slots.count, let page = slots[slot] else { return false }
        let response = page.runOnCloseRequest(env: env, wake: waker)
        switch response {
        case .some(.defer):
            if page.takeShellAction() == .close {
                return closeSlot(slot)
            }
            return true
        case .none, .some(.close):
            return closeSlot(slot)
        }
    }

    @discardableResult
    private func setSlotColorScheme(_ slot: Int, scheme: ColorScheme) -> Bool {
        guard slot < slots.count, let page = slots[slot] else { return false }
        page.setColorScheme(scheme, systemDark: env.dark)
        return visibleStack.last == slot
    }

    private func drainOpened() -> Bool {
        // b7c08e2ae `drain_opened`: windows a page's Tx / AppHandle opened over its shared state
        // join the process-wide opened queue.
        var raw = RuneMultiWindow.takeOpened()
        for page in slots.compactMap({ $0 }) where page.hasPendingSharedWindows {
            raw.append(contentsOf: page.takePendingSharedWindows())
        }
        let specs = RuneMultiWindow.flatten(raw)
        guard !specs.isEmpty else { return false }
        var changed = false
        for spec in specs {
            if addSpec(spec, forceRoot: slots.isEmpty) {
                changed = true
            }
        }
        return changed
    }

    private func drainHandleEvents() -> Bool {
        let events = handleEvents.drain()
        guard !events.isEmpty else { return false }
        var changed = false
        for (slot, event) in events {
            guard slots.indices.contains(slot), let page = slots[slot] else { continue }
            let request: WindowHandleRequest
            switch event {
            case .systemChrome(let chrome):
                if page.setSystemChrome(chrome), visibleStack.contains(slot) { changed = true }
                continue
            case .excludeFromCapture(let exclude):
                if page.setExcludeFromCapture(exclude), visibleStack.contains(slot) { changed = true }
                continue
            case .window(let window): request = window
            }
            switch request {
            case .open, .show:
                changed = showSlot(slot) || changed
            case .hide:
                changed = hideSlot(slot) || changed
            case .close:
                changed = closeSlot(slot) || changed
            case .focus:
                changed = focusSlot(slot) || changed
            default:
                break
            }
        }
        return changed
    }

    private func drainSharedRequests() -> Bool {
        var changed = false
        var slot = 0
        while slot < slots.count {
            guard let page = slots[slot] else {
                slot += 1
                continue
            }
            let batch = page.drainShared(env: env, wake: waker)
            if batch.woken {
                changed = true
            }
            if let scheme = batch.colorScheme {
                changed = setSlotColorScheme(slot, scheme: scheme) || changed
            }
            switch batch.window {
            case .open, .show:
                changed = showSlot(slot) || changed
            case .hide:
                changed = hideSlot(slot) || changed
            case .close:
                changed = closeSlot(slot) || changed
            case .none:
                break
            }
            if batch.activation == .focus || batch.activation == .activate {
                changed = focusSlot(slot) || changed
            }
            slot += 1
        }
        return changed
    }

    private func drainShellRequests() -> Bool {
        var changed = false
        // MobileWindowLifecycle handles the main page's user veto and quit barrier.
        var slot = activityExit == nil ? 0 : 1
        while slot < slots.count {
            guard let page = slots[slot] else {
                slot += 1
                continue
            }
            switch page.takeShellAction() {
            case .close:
                changed = closeSlot(slot) || changed
            case .userCloseRequest:
                changed = requestCloseSlot(slot) || changed
            case .none:
                break
            }
            slot += 1
        }
        return changed
    }

    /// Drains `openWindow`, `WindowHandle` events, `AppHandle`/`AppShared` requests, and
    /// `Tx.closeWindow()` requests until settled (bounded by `maxPumpRounds`).
    /// Returns whether the visible stack or top page changed and needs a redraw.
    @discardableResult
    public func pump() -> Bool {
        guard !shuttingDown else { return false }
        var any = false
        for _ in 0..<Self.maxPumpRounds {
            var round = false
            round = drainOpened() || round
            round = drainHandleEvents() || round
            round = drainSharedRequests() || round
            round = drainShellRequests() || round
            any = any || round
            if !round { break }
        }
        return any
    }

    /// A page may move off the top after the GPU readback. Dispatch each
    /// completed answer against the runtime that submitted it.
    @discardableResult
    public func receiveFrameCaptures() -> Bool {
        var received = false
        for page in slots where page?.receiveFrameCaptures() == true { received = true }
        return received
    }

    /// Notify initialized pages, including covered pages with local wall
    /// timers. A handler may open another page or close its current one.
    public func notifyClockChange(_ kind: ClockChangeKind) {
        for page in slots { page?.notifyClockChange(kind) }
        pump()
        waker.wake()
    }

    /// Trim initialized pages, including covered ones, without waking the
    /// Activity for a covered page's local state change alone.
    @discardableResult
    public func trimMemory(_ action: AndroidTrimMemoryAction) -> Bool {
        let top = visibleStack.last
        var stale = false
        for (slot, page) in slots.enumerated() {
            if page?.trimMemory(action) == true, top == slot { stale = true }
        }
        return pump() || stale
    }

    /// Handles Android system Back on the top page (`PageStack::handle_back`):
    /// 1. Offer a commit to the predictive navigation handler, then fall through to `Key.escape`.
    /// 2. Stay if `Key.escape` was consumed (or if its handler closed the page).
    /// 3. Otherwise, on a stacked page (`depth > 1`), consult `onCloseRequest`: stay on
    ///    `CloseResponse.defer`, or pop and run `onClose` on `CloseResponse.close` / `nil`.
    /// 4. On the root window (`depth == 1`), return `.unhandled` so the activity goes back.
    @discardableResult
    public func handleBack() -> AndroidBackOutcome { handleBackGesture(.committed) }

    /// Let Android animate back to Home when the root has nothing to intercept.
    public func hasBackGestureHandler() -> Bool {
        visibleStack.count > 1 || topPage?.hasBackGestureHandler() == true
    }

    @discardableResult
    public func handleBackGesture(_ sample: BackGestureEvent) -> AndroidBackOutcome {
        guard let event = sample.sanitized() else { return .unhandled }
        _ = pump()
        guard let topSlot = visibleStack.last,
              topSlot < slots.count,
              let top = slots[topSlot] else {
            return .unhandled
        }
        let handled = top.dispatchBackGesture(event, env: env, wake: waker)
        let action: AndroidPageShellAction = topSlot == 0 && activityExit != nil ? .none : top.takeShellAction()
        if !event.isCommit || handled {
            switch action {
            case .close where topSlot != 0: _ = closeSlot(topSlot)
            case .userCloseRequest where topSlot != 0: _ = requestCloseSlot(topSlot)
            default: break
            }
            _ = pump()
            return handled ? .consumed : .unhandled
        }
        let escapeConsumed = top.dispatchEscape(env: env, wake: waker)
        let shellAction: AndroidPageShellAction = topSlot == 0 && activityExit != nil ? .none : top.takeShellAction()

        let outcome: AndroidBackOutcome
        switch shellAction {
        case .close:
            if topSlot != 0 {
                _ = closeSlot(topSlot)
                outcome = .consumed
            } else {
                outcome = escapeConsumed ? .consumed : .unhandled
            }
        case .userCloseRequest where topSlot != 0:
            _ = requestCloseSlot(topSlot)
            outcome = .consumed
        default:
            if escapeConsumed {
                outcome = .consumed
            } else if visibleStack.count > 1 {
                _ = requestCloseSlot(topSlot)
                outcome = .consumed
            } else {
                outcome = .unhandled
            }
        }

        _ = pump()
        return outcome
    }

    /// Activity destruction, abandoned retained hosts and replacement run
    /// synchronous quit hooks in registration order. Only visible pages close,
    /// from the top down. Never start a cleanup barrier on the Android UI thread.
    public func shutdown() {
        guard !shuttingDown else { return }
        shuttingDown = true
        defer { shuttingDown = false }
        QuitLifecycle.withScopedQuit(.quitting(.unknown)) {
            for (slot, page) in slots.enumerated() {
                if slot == 0 && activityExit?.rootQuitDelivered == true { continue }
                page?.runOnQuit(env: env, wake: waker)
            }

            let visible = visibleStack
            visibleStack.removeAll()
            let closing = Set(visible)
            func finish(_ page: any AndroidPage, close: Bool) {
                page.cancelFrameCaptures(.windowClosed)
                page.cancelFileDialogs()
                page.cancelUserPresence()
                if close { page.runOnClose(env: env, wake: waker) }
                page.markClosed()
            }
            for slot in visible.reversed() {
                if slots.indices.contains(slot), let page = slots[slot] {
                    finish(page, close: slot != 0 || activityExit?.rootCloseDelivered != true)
                }
            }
            for (slot, page) in slots.enumerated() where !closing.contains(slot) {
                if let page { finish(page, close: false) }
            }
            pendingPresence = nil
            pendingDocument = nil
            for case let page? in slots {
                page.listenForURLs(nil)
                page.handle.unbindExtended()
                if activityExit != nil { (page as? any AndroidActivityPage)?.finishActivityPage() }
            }
            activityExit = nil
            slots.removeAll()
            pendingSavedPages.removeAll()
            restoringOrder = false
            handleEvents.clear()
        }
    }

    /// Start at most one system prompt. Retain its originating page even
    /// when a new page becomes visible before authentication completes.
    public func takeDocumentPick() -> AndroidPickStep {
        guard pendingDocument == nil, let slot = visibleStack.last, let topPage else { return .none }
        let step = topPage.takeDocumentPick()
        guard case .start(var request) = step else { return step }
        nextDocumentID &+= 1
        if nextDocumentID == 0 { nextDocumentID = 1 }
        pendingDocument = (nextDocumentID, request.id, slot)
        request.id = nextDocumentID
        return .start(request)
    }

    @discardableResult
    public func deliverDocumentPick(_ id: UInt64, _ answer: AndroidPickAnswer) -> Bool {
        guard let owner = pendingDocument, owner.bridgeID == id else { return false }
        pendingDocument = nil
        guard owner.slot < slots.count, let page = slots[owner.slot] else { return false }
        return page.deliverDocumentPick(owner.localID, answer)
    }

    public func takeUserPresence() -> AndroidPresenceRequest? {
        guard pendingPresence == nil, let slot = visibleStack.last,
              let request = topPage?.takeUserPresence() else { return nil }
        nextPresenceID &+= 1
        if nextPresenceID == 0 { nextPresenceID = 1 }
        pendingPresence = (nextPresenceID, request.id, slot)
        return AndroidPresenceRequest(id: nextPresenceID, options: request.options)
    }

    @discardableResult
    public func deliverUserPresence(_ id: UInt64, _ result: UserPresenceResult) -> Bool {
        guard let owner = pendingPresence, owner.bridgeID == id else { return false }
        pendingPresence = nil
        guard owner.slot < slots.count, let page = slots[owner.slot] else { return false }
        return page.deliverUserPresence(owner.localID, result)
    }

    /// Steps one headless frame on the top visible page and pumps any resulting window/close requests.
    @discardableResult
    public func stepTopFrame(dt: Double = 1.0 / 60.0) -> Bool {
        _ = pump()
        guard let top = topPage else { return false }
        var animating = top.stepHeadlessFrame(dt: dt, env: env, wake: waker)
        if pump() {
            animating = true
        }
        return animating
    }

    /// Taps an element by key on the top visible page and pumps requests.
    @discardableResult
    public func tapTop(_ elementKey: String) -> Bool {
        _ = pump()
        guard let top = topPage else { return false }
        let tapped = top.tapKey(elementKey, env: env, wake: waker)
        _ = pump()
        return tapped
    }

    /// Sends a key event to the top visible page and pumps requests.
    public func sendKeyTop(_ event: KeyEvent) {
        _ = pump()
        topPage?.sendKey(event, env: env, wake: waker)
        _ = pump()
    }
}


// MARK: - Android saved-state lifecycle

private protocol AndroidStatePage: AnyObject {
    func restoreInitial(_ bytes: [UInt8]?)
    func acceptSavedState(_ bytes: [UInt8]) -> Bool
    func savePage() -> SavedStateResult
}

extension AndroidTypedPage: AndroidStatePage {
    fileprivate func restoreInitial(_ bytes: [UInt8]?) {
        if let initial = bytes ?? savedHooks.initial { _ = acceptSavedState(initial) }
    }

    fileprivate func acceptSavedState(_ bytes: [UInt8]) -> Bool {
        guard !savedStateDelivered, SavedStateHooks<State>.valid(bytes), let restore = savedHooks.restore else {
            return false
        }
        savedStateDelivered = true
        savedHooks.setInitial([])
        if let runtime {
            runtime.update { state, _ in restore(&state, bytes) }
        } else {
            // Even an initially hidden page must restore before setup, focus
            // and its first view. Keep the restored model until it is mounted.
            var state = pendingState ?? spec.appSpec.makeState()
            restore(&state, bytes)
            pendingState = .some(state)
        }
        return true
    }

    fileprivate func savePage() -> SavedStateResult {
        guard savedHooks.save != nil else { return .empty }
        if let runtime { return runtime.withTurnRead { savedHooks.snapshot($0) } }
        let state = pendingState ?? spec.appSpec.makeState()
        pendingState = .some(state)
        return savedHooks.snapshot(state)
    }
}

extension AndroidPageStack {
    public func saveState() -> [UInt8]? {
        let keys = visibleKeys
        guard keys.count <= SavedStateBundle.maxKeys else { return nil }
        var size = SavedStateBundle.headerLength + 8
        for key in keys {
            guard SavedStateBundle.validKey(key) else { return nil }
            size += key.utf8.count + 4
        }
        var bundle = SavedStateBundle(visibleStack: keys)
        for case let page? in slots {
            guard let source = page as? any AndroidStatePage else { continue }
            switch source.savePage() {
            case .empty: continue
            case .oversized: return nil
            case let .bytes(bytes):
                guard bundle.entries.count < SavedStateBundle.maxKeys, SavedStateBundle.validKey(page.key) else {
                    return nil
                }
                size += 8 + page.key.utf8.count + bytes.count
                // Stop invoking application callbacks as soon as the entire
                // Activity bundle can no longer fit the transaction budget.
                guard size <= maxSavedStateBytes else { return nil }
                bundle.entries.append((page.key, bytes))
            }
        }
        return try? bundle.encode()
    }

    private func beginRestoration(_ bundle: SavedStateBundle?, root: String) {
        guard let bundle else { return }
        restoringOrder = !bundle.visibleStack.isEmpty
        for (name, bytes) in bundle.entries {
            let key = bundle.rawRoot ? root : name
            pendingSavedPages[Array(key.utf8)] = bytes
        }
    }

    private func finishRestoration(_ bundle: SavedStateBundle?) {
        restoringOrder = false
        guard let bundle else { return }
        _ = restoreVisibility(bundle)
        _ = pump()
    }

    private func restoreVisibility(_ bundle: SavedStateBundle) -> Bool {
        guard !bundle.visibleStack.isEmpty else { return false }
        var changed = drainOpened()
        for key in bundle.visibleStack {
            if let i = slots.firstIndex(where: { $0?.key.utf8.elementsEqual(key.utf8) == true }),
               i != 0, visibleStack.last != i {
                pushVisible(i)
                changed = true
            }
        }
        return changed
    }

    @discardableResult public func restoreSavedState(_ bytes: [UInt8]) -> Bool {
        guard var bundle = SavedStateBundle.decode(bytes) else { return false }
        var changed = false
        for (i, page) in slots.enumerated() {
            guard let page, let receiver = page as? any AndroidStatePage,
                  let bytes = bundle.take(page.key, root: i == 0) else { continue }
            changed = receiver.acceptSavedState(bytes) || changed
        }
        for (key, payload) in bundle.entries { pendingSavedPages[Array(key.utf8)] = payload }
        changed = restoreVisibility(bundle) || changed
        return pump() || changed
    }
}

#if !os(WASI)
private protocol AndroidInspectionSource {
    func inspectionPage(shown: Bool, systemDark: Bool) -> MobileInspectionPage
}

extension AndroidTypedPage: AndroidInspectionSource {
    fileprivate func inspectionPage(shown: Bool, systemDark: Bool) -> MobileInspectionPage {
        MobileInspectionPage(key: key, target: runtime, visible: shown,
                             inputDenied: spec.options.inspectDenyInput,
                             frame: inspectionPresents) { [weak self] scheme in
            self?.setColorScheme(scheme, systemDark: systemDark)
        }
    }
}

extension AndroidPageStack {
    /// A covered page can still be queried. Only the top page can submit a display frame.
    func inspectionPages() -> [MobileInspectionPage] {
        let visible = visibleStack.last
        var pages: [MobileInspectionPage] = []
        for (slot, entry) in slots.enumerated() {
            guard let source = entry as? any AndroidInspectionSource else { continue }
            let page = source.inspectionPage(shown: slot == visible, systemDark: env.dark)
            if slot == visible { pages.insert(page, at: 0) }
            else { pages.append(page) }
        }
        return pages
    }
}
#endif
