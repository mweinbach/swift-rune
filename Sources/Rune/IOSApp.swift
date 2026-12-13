import Foundation
import RuneMotion
import RuneRef

#if canImport(UIKit) && !os(watchOS)
import UIKit
#if canImport(QuartzCore)
import QuartzCore
#endif
#if canImport(Metal)
import Metal
#endif

/// iOS / iPadOS / visionOS UIKit + Metal/RuneRef application host called by `RuneApp.run(spec)`.
public enum IOSApp {
    @MainActor
    public static func run<State>(_ spec: AppSpec<State>, parsed: ToolingArgs) throws {
        #if os(iOS)
        if IOSStandaloneApp.runningApplication == nil {
            return try IOSStandaloneApp.start(cpuFirst: .default, backend: parsed.forceCPU ? .software : .auto,
                                              srgbBlend: spec.srgbBlend) {
                try makeViewController(spec, parsed: parsed)
            }
        }
        #endif
        try install(makeViewController(spec, parsed: parsed))
    }

    @MainActor
    public static func run<State>(_ app: App<State>, parsed: ToolingArgs) throws {
        #if os(iOS)
        if IOSStandaloneApp.runningApplication == nil {
            return try IOSStandaloneApp.start(cpuFirst: app.cpuFirstMode,
                                              backend: parsed.forceCPU ? .software : app.gpuBackendPreference,
                                              srgbBlend: app.srgbBlendEnabled) {
                try makeViewController(app, parsed: parsed)
            }
        }
        #endif
        try install(makeViewController(app, parsed: parsed))
    }

    @MainActor
    private static func install(_ controller: UIViewController) throws {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let foreground = scenes.filter {
            $0.activationState == .foregroundActive || $0.activationState == .foregroundInactive
        }
        let windows = foreground.flatMap(\.windows)
        guard let window = windows.first(where: \.isKeyWindow) ?? windows.first else {
            throw NSError(domain: "Rune.UIKit", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Rune needs a window. Set IOSApp.makeViewController(...) as the window's rootViewController in your scene delegate."
            ])
        }
        window.rootViewController = controller
        window.makeKeyAndVisible()
    }

    @MainActor
    public static func makeViewController<State>(
        _ spec: AppSpec<State>, parsed: ToolingArgs = ToolingArgs.parse([])
    ) throws -> RuneIOSViewController<State> {
        var app = App(title: spec.title, size: spec.size, minSize: spec.minSize, dark: spec.dark,
                      state: spec.makeState(), view: spec.view)
        app.inspectSocketEndpoint = spec.inspectSocketEndpoint
        app.windowOptionsValue.inspectDenyInput = spec.inspectInputDenied
        app.fontData = spec.fonts
        app.fontFamilies = spec.families
        app.familyFeatureDefaults = spec.familyFeatureDefaults
        app.sceneRegistry = spec.sceneRegistry
        app.setupHook = spec.setup
        app.setupStateHook = spec.setupState
        app.pollHook = spec.poll
        app.onClockChangeHook = spec.onClockChange
        app.turnHooks = spec.turnHooks
        app.onKeyHook = spec.onKey
        app.srgbBlendEnabled = spec.srgbBlend
        app.wideColorEnabled = spec.wideColor
        app.wideColorBlendValue = spec.wideColorBlend
        app.wideColorDepthValue = spec.wideColorDepth
        app.systemChromeValue = spec.systemChrome
        app.maxNativeMaterialsValue = spec.maxNativeMaterials
        app.frameLatencyValue = spec.frameLatency
        let controller = try makeViewController(app, parsed: parsed)
        controller.runeView.runtime.onAppFileDrop = spec.onFileDrop
        controller.runeView.runtime.onFileDrop = spec.onFileDropPhase
        return controller
    }

    /// Embeds a fully configured Rune application in an existing UIKit window or navigation stack.
    @MainActor
    public static func makeViewController<State>(
        _ app: App<State>, parsed: ToolingArgs = ToolingArgs.parse([])
    ) throws -> RuneIOSViewController<State> {
        HeadlessRunner.registerFonts(app.fontData)
        let traits = UITraitCollection.current
        let runtime = app.makeRuntime(
            viewport: parsed.viewportOverride ?? app.size,
            pixelScale: IOSDisplayScaleInputs(traitDisplay: Float(traits.displayScale)).resolved(),
            systemDark: parsed.darkOverride ?? app.dark ?? (traits.userInterfaceStyle == .dark),
            reducedMotion: parsed.reducedMotion || UIAccessibility.isReduceMotionEnabled,
            sceneName: parsed.sceneName
        )
        runtime.srgbBlend = WindowSurfaceFormat.metal(wideColor: app.wideColorEnabled,
            blend: app.wideColorBlendValue, srgbBlend: app.srgbBlendEnabled)
            .effectiveSrgbBlend(app.srgbBlendEnabled)
        runtime.enableAsyncSystemFallbacks()
        runtime.setWindowKey("main")
        runtime.recordEvents = false
        runtime.urlOpener.headless = false
        _ = runtime.syncHostSystemPreferences(forceReducedMotion: parsed.reducedMotion)
        let controller = try RuneIOSViewController(
            runtime: runtime,
            timeScale: parsed.timeScale,
            respectSystemAppearance: parsed.darkOverride == nil && app.dark == nil,
            backend: (parsed.forceCPU || app.cpuFirstMode.effective() == .only) ? .software : app.gpuBackendPreference,
            frameLatency: app.frameLatencyValue
        )
        controller.configure(app)
        controller.runeView.forcesReducedMotion = parsed.reducedMotion
        #if os(iOS)
        controller.listenForIncomingURLs()
        controller.listenForRemoteNotifications(app)
        #endif
        try controller.runeView.configureTrace(parsed)
        return controller
    }
}

/// `UITextPosition` backed by a UTF-16 code unit offset within the focused Rune text field.
public final class RuneTextPosition: UITextPosition {
    public let offset: Int

    let session: IOSKeyboardToken?

    public convenience init(offset: Int) { self.init(offset: offset, session: nil) }

    init(offset: Int, session: IOSKeyboardToken?) {
        self.session = session
        self.offset = max(0, offset)
        super.init()
    }
}

/// `UITextRange` backed by a half-open UTF-16 range `[startOffset, endOffset)`.
public final class RuneTextRange: UITextRange {
    public let range: Range<Int>

    let session: IOSKeyboardToken?

    public convenience init(range: Range<Int>) { self.init(range: range, session: nil) }

    init(range: Range<Int>, session: IOSKeyboardToken?) {
        self.session = session
        let lo = max(0, range.lowerBound)
        let hi = max(lo, range.upperBound)
        self.range = lo..<hi
        super.init()
    }

    public override var isEmpty: Bool { range.isEmpty }
    public override var start: UITextPosition { RuneTextPosition(offset: range.lowerBound, session: session) }
    public override var end: UITextPosition { RuneTextPosition(offset: range.upperBound, session: session) }
}

/// `UITextSelectionRect` exposing shaped line selection geometry to UIKit text interaction.
private final class RuneTextSelectionRect: UITextSelectionRect {
    private let boundsRect: CGRect
    private let startsSelection: Bool
    private let endsSelection: Bool
    private let direction: NSWritingDirection

    init(rect: CGRect, containsStart: Bool, containsEnd: Bool, writingDirection: NSWritingDirection = .leftToRight) {
        self.boundsRect = rect
        self.startsSelection = containsStart
        self.endsSelection = containsEnd
        self.direction = writingDirection
        super.init()
    }

    override var rect: CGRect { boundsRect }
    override var writingDirection: NSWritingDirection { direction }
    override var containsStart: Bool { startsSelection }
    override var containsEnd: Bool { endsSelection }
    override var isVertical: Bool { false }
}

/// UIKit view hosting a `Rune` runtime via `CAMetalLayer` (`MetalRenderer`) with `RuneRef` fallback.
@MainActor
public final class RuneIOSView<State>: UIView, UITextInput {
    public let runtime: Runtime<State>
    #if os(iOS)
    private let nativeViewHost = IOSNativeViews()
    private var accessibilityHost: IOSAccessibilityHost<State>?
    #endif
    fileprivate let lifecycle = MobileWindowLifecycle<State>()
    fileprivate let timeScale: Double
    private let respectSystemAppearance: Bool
    fileprivate var inspector: MobileInspectionController?
    fileprivate var inspectInputDenied = false
    private var inspectPresents: UInt64 = 0
    private var inspectAppearance: ColorScheme?
    private let startTime: TimeInterval
    private let drawableCount: Int
    private struct Contact {
        let button: PointerButton?
        var sample: PointerTelemetry
        var point: Vec2
        var forwarded = false
    }
    #if os(iOS)
    private let selectionDriver: IOSSelectionDriver<State>
    private var selectionUI: IOSSelectionUIKit?
    #endif
    private var activeContacts: [UInt64: Contact] = [:]
    private(set) var didSignalReady = false
    fileprivate var requestFrame: (() -> Void)?
    fileprivate var rearmDisplayLink: (() -> Void)?
    fileprivate var frameFinished: ((Bool) -> Void)?
    fileprivate var stopLink: (() -> Void)?
    fileprivate var scheduleLinkWake: ((AttemptToken, Double) -> Void)?
    fileprivate var beforeFrame: ((Double) -> Void)?
    fileprivate var firstFrame: (() -> Void)?
    fileprivate weak var surfaceHandle: WindowHandle?
    #if os(iOS)
    /// For embedding in an existing view controller, read this snapshot
    /// initially and observe subsequent changes via onSystemChromeChange.
    public var systemChrome: IOSSystemChrome { .init(runtime.systemChrome()) }
    public var onSystemChromeChange: ((IOSSystemChrome) -> Void)?
    fileprivate var updateControllerChrome: ((SystemChrome) -> Void)?
    #endif
    fileprivate var reports: FrameReports<State>?
    private var nativeTrace: NativeWindowTrace?
    fileprivate var compositor: AnyCompositor<State>?
    fileprivate var receiveStats: ((SurfaceStats) -> Void)?
    fileprivate var loopActivity: AppleSurfaceLoopObserver?
    private var previousFrameTime: Double?
    fileprivate var lastSubmission: CFTimeInterval?
    private var observedRefreshHz: Double?
    private var rendering = false
    fileprivate lazy var windowRest = AppleWindowRest { [weak self] all in
        guard let self else { return }
        _ = trimMemory(all: all, memoryWarning: false)
    }
    private var textIdleObserver: AppleTextIdleObserver?
    fileprivate var frameRequested = false
    #if os(iOS)
    private let pointerDelegate = IOSPointerDelegate()
    private let contextMenuDelegate = IOSContextMenuDelegate()
    private let dragDropDelegate = IOSDragDropDelegate()
    var keyboardSession = IOSKeyboardSession()
    var keyboardResponder: IOSKeyboardResponder<State>?
    let hardwareResponder = IOSHardwareResponder(frame: .zero)
    #else
    private var editing = false
    #endif
    public weak var inputDelegate: (any UITextInputDelegate)?
    public var markedTextStyle: [NSAttributedString.Key: Any]?
    private lazy var textTokenizer = UITextInputStringTokenizer(textInput: self)
    private var announcementCount: UInt32 = 0
    private var accessibilityCommit: Int?
    private var accessibleElements: [AccessibilityIdentity: RuneUIAccessibilityElement] = [:]
    private var voiceOverFocusCommit: UInt64?
    private weak var lastVoiceOverFocus: RuneUIAccessibilityElement?
    private var cpuContent: CALayer?
    /// Portable lifecycle/appearance/inset state machine (`platform/ios/machine.rs`).
    public private(set) var hostState = IOSHostState()
    /// Reentrant FIFO dispatch for `hostState` (`lifecycle.rs::EventPump`).
    private let hostPump = IOSEventPump<IOSHostEvent>()
    /// Monotonic teardown gate checked by queued wakes and observers (`lifecycle.rs::ViewGate`).
    public let lifetime = IOSViewGate()
    /// `--reduced-motion` keeps Reduce Motion on whatever UIKit reports.
    fileprivate var forcesReducedMotion = false
    /// Runs on `UIApplication.didReceiveMemoryWarningNotification` after Rune trims its caches and
    /// runs `onRest` (`App::on_memory_warning`). Return whether visible state changed.
    public var onMemoryWarning: ((inout State, inout Tx) -> Bool)?
    private var lifecycleTokens: [any NSObjectProtocol] = []
    #if os(iOS)
    // nil until the first notification. Thereafter an empty frame is an
    // explicit hide and wins over an animating, stale keyboard layout guide.
    private var keyboardScreenFrame: CGRect?
    #endif
    #if os(iOS)
    private var scrollTopSentinel: IOSScrollTopSentinel?
    private var networkWatch: NetworkWatch.Subscription?
    private var clockObserver: ClockChangeObserver?
    /// Hardware keyboard routing, key repeat and ⌘ shortcuts (`platform/ios/{keys,presses}.rs`).
    private lazy var pressRouter: IOSPressRouter = {
        let router = IOSPressRouter()
        router.deliver = { [unowned self] effect in
            let now = nowSeconds()
            switch effect {
            case .key(let key, let pressed, let isRepeat):
                if pressed { InputTime.PersonInput.key.arrived() }
                return runtime.hostInput(pressed ? .keyPress : .keyRelease) {
                    IOSKeyDelivery.deliver(key, pressed: pressed, repeat: isRepeat, to: runtime, at: now)
                }
            case .modifiersChanged(let mods, let lock):
                runtime.hostInput(.keyRelease) { IOSKeyDelivery.modifiersChanged(mods, lockState: lock, to: runtime, at: now) }
                return true
            case .keysLost:
                return IOSKeyDelivery.keysLost(runtime, at: now)
            case .scheduleRepeat:
                return false
            }
        }
        router.canDraw = { [unowned self] in hostState.canDraw }
        router.invalidate = { [unowned self] in invalidateFrame() }
        return router
    }()
    /// UIKit feedback generators for `Tx.haptic` (`platform/ios/haptics.rs`).
    private let hapticEngine = IOSHapticEngine()
    /// `UIDocumentPickerViewController` presenter for file dialogs (`platform/ios/{picker,files}.rs`).
    fileprivate let documentPicker = IOSDocumentPickerCoordinator()
    #if canImport(PhotosUI)
    fileprivate let photoPicker = IOSPhotoPickerCoordinator()
    #endif
    #endif

    #if canImport(Metal)
    private let metalRenderer: MetalRenderer?
    private var drawableUsage = MetalDrawableUsage()
    #endif

    public override class var layerClass: AnyClass {
        #if canImport(Metal) && canImport(QuartzCore)
        return CAMetalLayer.self
        #else
        return CALayer.self
        #endif
    }

    public init(
        frame: CGRect,
        runtime: Runtime<State>,
        timeScale: Double = 1.0,
        respectSystemAppearance: Bool = true,
        backend: GpuBackend = .auto,
        frameLatency: UInt32? = nil
    ) throws {
        self.runtime = runtime
        #if os(iOS)
        selectionDriver = IOSSelectionDriver(runtime: runtime)
        if runtime.boundClipboard == nil { runtime.useClipboard(.shared) }
        #endif
        self.timeScale = timeScale
        #if os(iOS)
        runtime.shareSheets = true
        #endif
        self.respectSystemAppearance = respectSystemAppearance
        self.startTime = CACurrentMediaTime()
        self.drawableCount = WindowPresentMode.drawableCount(frameLatency: frameLatency)
        #if canImport(Metal)
        try GpuBackendPolicy.checkWindowBackend(backend)
        if GpuBackendPolicy.windowBackend(backend) == .software {
            metalRenderer = nil
        } else {
            do {
                metalRenderer = try MetalRenderer.adoptPrewarmedOrCreate()
            } catch MetalRenderer.RendererError.metalUnavailable {
                guard GpuBackendPolicy.defaulted(env: ProcessInfo.processInfo.environment["RUNE_GPU_BACKEND"],
                                                chosen: backend) else {
                    throw MetalRenderer.RendererError.metalUnavailable
                }
                GpuBackendPolicy.markMetalUnavailable("no Metal device")
                metalRenderer = nil
            }
        }
        #endif
        super.init(frame: frame)
        MediaPlaybackGate.enable()
        #if !os(tvOS)
        self.isMultipleTouchEnabled = true
        #endif
        self.contentScaleFactor = CGFloat(runtime.pixelScale)

        #if canImport(Metal) && canImport(QuartzCore)
        if let metalLayer = self.layer as? CAMetalLayer, let gpu = metalRenderer {
            metalLayer.actions = [
                "contentsScale": NSNull(),
                "bounds": NSNull(),
                "position": NSNull(),
                "contents": NSNull(),
                "drawableSize": NSNull(),
            ]
            metalLayer.device = gpu.device
            if metalLayer.maximumDrawableCount != drawableCount { metalLayer.maximumDrawableCount = drawableCount }
            MetalWindowColor(metalLayer, wide: runtime.edrWideColor, srgbBlend: runtime.srgbBlend,
                             depth: runtime.wideColorDepth()).apply(to: metalLayer)
            // Backdrop and custom compositor passes sample the drawable texture.
            metalLayer.framebufferOnly = false
            let adapter = DisplayGpuAdapter(backend: .metal, device: gpu.device.name)
            runtime.installGpuTier(adapter)
            adapter.reportIfRequested()
            metalLayer.contentsScale = CGFloat(runtime.pixelScale)
        } else {
            runtime.installCpuTier(.softwareCpu)
            let content = CALayer()
            content.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
            layer.addSublayer(content)
            cpuContent = content
            if ProcessInfo.processInfo.environment["RUNE_GPU_INFO"] == "1" {
                FileHandle.standardError.write(Data("Rune renderer: RuneRef CPU\n".utf8))
            }
        }
        #else
        runtime.installCpuTier(.softwareCpu)
        #endif

        #if !os(tvOS)
        let hover = UIHoverGestureRecognizer(target: self, action: #selector(handleHover(_:)))
        hover.cancelsTouchesInView = false
        addGestureRecognizer(hover)
        #if os(iOS)
        pointerDelegate.attach(to: self)
        contextMenuDelegate.attach(to: self)
        dragDropDelegate.attach(to: self)
        #endif
        #endif

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        #if !os(tvOS)
        // Direct and Pencil contacts belong to Runtime.touch, including when another finger lands.
        pan.allowedTouchTypes = []
        pan.allowedScrollTypesMask = .all
        #endif
        addGestureRecognizer(pan)

        if #available(iOS 17.0, *) {
            registerForTraitChanges([UITraitDisplayScale.self]) { (view: RuneIOSView<State>, previous) in
                view.displayScaleChanged(previous: Float(previous.displayScale))
            }
            registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: RuneIOSView<State>, _) in
                view.syncAppearance()
                view.stepHost(.traitDarkChanged(view.traitCollection.userInterfaceStyle == .dark))
                view.stepHost(.tintChanged(view.readTintAccent()))
            }
            registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: RuneIOSView<State>, _) in
                view.stepHost(.textScaleChanged(view.readTextScale()))
            }
        }

        #if os(iOS)
        let sentinel = IOSScrollTopSentinel { [weak self] in self?.stepHost(.scrollToTop) }
        sentinel.attach(to: self)
        scrollTopSentinel = sentinel
        let networkWake = Waker { [weak self] in
            DispatchQueue.main.async { [weak self] in
                guard let self, let subscription = self.networkWatch else { return }
                for status in subscription.take() { self.stepHost(.networkStatusChanged(status)) }
            }
        }
        networkWatch = NetworkWatch.Subscription(watch: .shared, waker: networkWake, eager: true)
        clockObserver = ClockChangeObserver { [weak self] kind in
            guard let self else { return }
            stepHost(.hourCycleChanged(PlatformHourCycle.current()))
            stepHost(.clockChanged(kind))
        }
        #endif
        registerLifecycleObservers()
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    isolated deinit {
        lifetime.markDeallocating()
        #if os(iOS)
        networkWatch = nil
        clockObserver?.invalidate()
        clockObserver = nil
        selectionDriver.cancelAll(at: runtime.currentTime)
        selectionUI?.tearDown()
        #endif
        cancelHardwareKeys()
        stepHost(.destroy)
        #if os(iOS)
        documentPicker.shutdown()
        #if canImport(PhotosUI)
        photoPicker.shutdown()
        #endif
        runtime.cancelFileDialogs(at: runtime.currentTime)
        runtime.cancelShares(at: runtime.currentTime)
        runtime.cancelUserPresence()
        #endif
        runtime.cancelPreparedText()
    }

    /// Background, window detach or teardown: cancels key repeat and releases held keys.
    fileprivate func cancelHardwareKeys() {
        #if os(iOS)
        pressRouter.cancel()
        #endif
    }

    // MARK: - Host lifecycle machine (upstream ca92ffe61, 763a7ba7a, e130c780c)

    /// Feeds one event through `IOSHostMachine`, deferring reentrant events FIFO.
    fileprivate func stepHost(_ event: IOSHostEvent) {
        if event == .destroy { lifetime.markDestroying() }
        hostPump.dispatch(event, deliverHostEvent)
    }

    func readHost<Value>(_ body: () -> Value?) -> Value? {
        hostPump.guardRead(body, drain: deliverHostEvent) ?? nil
    }

    private func deliverHostEvent(_ ev: IOSHostEvent) {
        if ev == .foregrounded { rearmDisplayLink?() }
        // A request or wait deadline can arrive while presentation is paused.
        if ev == .wake, !hostState.destroyed, !rendering { pumpInspector() }
        if ev == .destroy {
            runtime.resetShaderStatuses()
            // Detach observers and the sentinel before teardown effects can re-enter.
            removeLifecycleObservers()
        }
        let effects = IOSHostMachine.step(&hostState, ev)
        applyHost(effects)
    }

    private func applyHost(_ effects: [IOSHostEffect]) {
        guard !effects.isEmpty else { return }
        var redraw = false
        let now = nowSeconds()
        for effect in effects {
            switch effect {
            case let .attachSurface(viewport, scale), let .resizeSurface(viewport, scale):
                if case .attachSurface = effect { rearmDisplayLink?() }
                inspector?.attach()
                runtime.setCaptureHosted(true)
                applySurface(viewport, scale: scale)
                redraw = true
            case .setSafeArea(let safe):
                if runtime.setIOSKeyboardSafeArea(safe) { redraw = true }
            case .setKeyboardInset(let points):
                if runtime.keyboardInset() != points || runtime.keyboardInsetAnimating() {
                    runtime.setKeyboardInset(points)
                    redraw = true
                }
            case let .animateKeyboardInset(target, duration, curve):
                runtime.animateKeyboardInset(target, duration: duration, curve: curve)
                redraw = true
            case .detachSurface:
                inspector?.detach()
                runtime.closeFrameCaptureHost()
                // `DetachSurface` drops haptics queued for a surface that is gone.
                _ = runtime.takeHaptics()
            case .setVisible(let visible):
                // The background trim follows this effect. Release hidden
                // masks even for views without a RuneIOSViewController.
                if runtime.liveVisible != visible { runtime.setLiveVisible(visible, at: now) }
            case .setActive:
                // Scene notifications in `RuneIOSViewController` own focus.
                break
            case .setDark(let dark):
                if (inspectAppearance == nil ? respectSystemAppearance : inspectAppearance == .system), runtime.systemDark != dark {
                    runtime.systemDark = dark
                    redraw = true
                }
            case .setAccent(let accent):
                SystemAccent.setCurrent(accent)
                runtime.setSystemAccent(accent)
                redraw = true
            case .setReduceMotion(let reduced):
                runtime.setSystemReducedMotion(reduced || forcesReducedMotion)
                redraw = true
            case .setIncreasedContrast(let increased):
                runtime.setSystemIncreasedContrast(increased)
                redraw = true
            case .setReducedTransparency(let reduced):
                runtime.setSystemReducedTransparency(reduced)
                redraw = true
            case .setDisplayFeatures(let features):
                runtime.setDisplayFeatures(features)
                redraw = true
            case .setBoldText(let value):
                runtime.setBoldText(value)
                redraw = true
            case .setButtonShapes(let value):
                runtime.setButtonShapes(value)
                redraw = true
            case .setDifferentiateWithoutColor(let value):
                runtime.setDifferentiateWithoutColor(value)
                redraw = true
            case .setInvertColors(let value):
                runtime.setInvertColors(value)
                redraw = true
            case .setLargeContentViewerEnabled(let value):
                runtime.setLargeContentViewerEnabled(value)
                redraw = true
            case .setHourCycle(let cycle):
                if runtime.syncOSHourCycleEvent(cycle) { redraw = true }
            case .clockChanged(let kind):
                runtime.notifyClockChange(kind)
                runtime.waker.wake()
            case .setNetworkStatus(let status):
                if runtime.setNetworkStatus(status) { redraw = true }
            case .setTextScale(let scale):
                runtime.setSystemTextScale(scale)
                redraw = true
            case .trimMemory(let all, let memoryWarning):
                // Background delivery consumes the pending window-rest trim.
                if !memoryWarning { windowRest.cancel() }
                if trimMemory(all: all, memoryWarning: memoryWarning) { redraw = true }
            case .scrollToTop:
                let moved = runtime.hostInput(.wheel) { runtime.scrollToTop() }
                if moved { redraw = true }
            case .willTerminate:
                lifecycle.terminate(runtime, at: now, deliverClose: true)
                finishTrace(enteringBackground: true)
            case let .pointerHover(x, y, telemetry):
                let changed = runtime.hostInput(.pointer) {
                    runtime.windowPointerHover(Vec2(x, y), telemetry: telemetry.sample, at: now)
                }
                if changed { redraw = true }
                #if os(iOS)
                pointerDelegate.refresh()
                #endif
            case .pointerLeave:
                let changed = runtime.hostInput(.pointer) { runtime.observePointerLeave(at: now) }
                if changed { redraw = true }
                #if os(iOS)
                pointerDelegate.refresh()
                #endif
            case .touch(let id, let phase, _, _, _, _, _):
                if phase == .cancelled { cancelContact(id) }
            case .keysLost:
                cancelHardwareKeys()
            case .startDisplayLink:
                redraw = true
            case .stopDisplayLink:
                stopLink?()
            case let .scheduleWakeAfter(attempt, seconds):
                scheduleLinkWake?(attempt, seconds)
            case let .drawFrame(target):
                renderTick(target: target, refreshHz: observedRefreshHz)
            case .shutdown:
                inspector?.shutdown()
                inspector = nil
                runtime.closeFrameCaptureHost()
                #if os(iOS)
                networkWatch = nil
                clockObserver?.invalidate()
                clockObserver = nil
                detachAccessibilityHost()
                scrollTopSentinel?.teardown()
                scrollTopSentinel = nil
                #endif
            }
        }
        if redraw, lifetime.isWakeAlive, hostState.canDraw { invalidateFrame() }
    }

    /// Background transitions run the rest hook even before the first draw.
    /// Only an OS memory warning also runs the pressure hook.
    private func trimMemory(all: Bool, memoryWarning: Bool) -> Bool {
        runtime.trimEmbeddedMemory(all: all, at: nowSeconds(),
                                   warning: memoryWarning ? onMemoryWarning : nil) {
            #if canImport(Metal)
            metalRenderer?.giveBackForWindowRest(all: all)
            #endif
        }
    }

    private func registerLifecycleObservers() {
        let center = NotificationCenter.default
        #if os(iOS)
        let beginKey = UIResponder.keyboardFrameBeginUserInfoKey
        let endKey = UIResponder.keyboardFrameEndUserInfoKey
        let durationKey = UIResponder.keyboardAnimationDurationUserInfoKey
        let curveKey = UIResponder.keyboardAnimationCurveUserInfoKey
        for (name, hiding) in [(UIResponder.keyboardWillChangeFrameNotification, false),
                               (UIResponder.keyboardWillHideNotification, true)] {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                func frame(_ key: String) -> CGRect? {
                    guard let value = note.userInfo?[key] as? NSValue else { return nil }
                    let type = String(cString: value.objCType)
                    guard IOSKeyboardGeometry.objcTypeIsCGRect(type),
                          type.contains("dd") == (MemoryLayout<CGFloat>.size == MemoryLayout<Double>.size)
                    else { return nil }
                    return value.cgRectValue
                }
                let begin = frame(beginKey), end = frame(endKey)
                let duration = (note.userInfo?[durationKey] as? NSNumber)?.doubleValue
                let curve = (note.userInfo?[curveKey] as? NSNumber)?.intValue
                MainActor.assumeIsolated {
                    self?.keyboardFrameChanged(begin: begin, end: end, duration: duration,
                                               curve: curve, hiding: hiding)
                }
            }
            lifecycleTokens.append(token)
        }
        #endif
        for (name, kind) in IOSLifecycle.observedNotifications {
            #if os(iOS)
            // ClockChangeObserver already forwards these to the shared pump.
            switch kind {
            case .systemTimeZoneChanged, .systemClockChanged, .significantTimeChanged: continue
            default: break
            }
            #endif
            let token = center.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.lifetime.isWakeAlive else { return }
                    self.deliverLifecycle(kind)
                }
            }
            lifecycleTokens.append(token)
        }
    }

    private func removeLifecycleObservers() {
        let center = NotificationCenter.default
        for token in lifecycleTokens { center.removeObserver(token) }
        lifecycleTokens.removeAll()
    }

    /// `view/lifecycle.rs::deliver_notification`.
    private func deliverLifecycle(_ kind: IOSLifecycleNotification) {
        switch kind {
        case .willResignActive:
            #if os(iOS)
            accessibilityHost?.resetThrottle()
            #endif
            cancelActiveContact()
            stepHost(.resignActive)
        case .didBecomeActive:
            syncSystemPreferences()
            stepHost(.becomeActive)
        case .didEnterBackground:
            #if os(iOS)
            accessibilityHost?.resetThrottle()
            #endif
            cancelActiveContact()
            cancelHardwareKeys()
            stepHost(.backgrounded)
        case .willEnterForeground:
            syncSystemPreferences()
            stepHost(.foregrounded)
        case .willTerminate: stepHost(.willTerminate)
        case .didReceiveMemoryWarning: stepHost(.memoryWarning)
        case .reduceMotionChanged: stepHost(.reduceMotionChanged(UIAccessibility.isReduceMotionEnabled))
        case .increasedContrastChanged: stepHost(.increasedContrastChanged(SystemPreferences.increasedContrast()))
        case .reducedTransparencyChanged: stepHost(.reducedTransparencyChanged(SystemPreferences.reducedTransparency()))
        case .contentSizeCategoryChanged: stepHost(.textScaleChanged(readTextScale()))
        case .systemTimeZoneChanged: stepHost(.clockChanged(.timeZoneChanged))
        case .systemClockChanged: stepHost(.clockChanged(.systemClockAdjusted))
        case .significantTimeChanged: stepHost(.clockChanged(.significantTimeChange))
        case .currentLocaleChanged: stepHost(.hourCycleChanged(PlatformHourCycle.current()))
        case .boldTextChanged: stepHost(.boldTextChanged(SystemPreferences.boldText()))
        case .buttonShapesChanged: stepHost(.buttonShapesChanged(SystemPreferences.buttonShapes()))
        case .differentiateWithoutColorChanged: stepHost(.differentiateWithoutColorChanged(SystemPreferences.differentiateWithoutColor()))
        case .invertColorsChanged: stepHost(.invertColorsChanged(SystemPreferences.invertColors()))
        case .largeContentViewerEnabledChanged: stepHost(.largeContentViewerEnabledChanged(SystemPreferences.largeContentViewerEnabled()))
        }
    }

    /// Receive fold or hinge geometry in logical view points from an embedding host.
    public func setDisplayFeatures(_ features: [DisplayFeature]) {
        stepHost(.displayFeaturesChanged(features))
    }

    /// Refresh appearance and accessibility preferences after the app resumes.
    private func syncSystemPreferences() {
        _ = runtime.readSystemAccessibilitySettings(forceReducedMotion: forcesReducedMotion)
        stepHost(.reduceMotionChanged(UIAccessibility.isReduceMotionEnabled))
        stepHost(.increasedContrastChanged(SystemPreferences.increasedContrast()))
        stepHost(.reducedTransparencyChanged(SystemPreferences.reducedTransparency()))
        stepHost(.boldTextChanged(SystemPreferences.boldText()))
        stepHost(.buttonShapesChanged(SystemPreferences.buttonShapes()))
        stepHost(.differentiateWithoutColorChanged(SystemPreferences.differentiateWithoutColor()))
        stepHost(.invertColorsChanged(SystemPreferences.invertColors()))
        stepHost(.largeContentViewerEnabledChanged(SystemPreferences.largeContentViewerEnabled()))
        stepHost(.hourCycleChanged(PlatformHourCycle.current()))
        stepHost(.textScaleChanged(readTextScale()))
        stepHost(.tintChanged(readTintAccent()))
    }

    /// Dynamic Type scale from `traitCollection.preferredContentSizeCategory`, falling back to
    /// the scaled 17 pt body size (`read_view_text_scale`).
    fileprivate func readTextScale() -> Float {
        let category = traitCollection.preferredContentSizeCategory
        if category != .unspecified, let scale = IOSLifecycle.contentSizeCategoryToTextScale(category.rawValue) {
            return scale
        }
        let body = UIFontMetrics(forTextStyle: .body).scaledValue(for: 17, compatibleWith: traitCollection)
        return PlatformTextScale.fromIOSBodyPoints(Double(body)) ?? IOSLifecycle.defaultTextScale
    }

    /// Resolves `tintColor` in light and dark traits into a `SystemAccent` (`view/tint.rs`).
    fileprivate func readTintAccent() -> SystemAccent {
        let color: UIColor = tintColor ?? .systemBlue
        func resolve(_ style: UIUserInterfaceStyle) -> Color? {
            let resolved = color.resolvedColor(with: UITraitCollection(userInterfaceStyle: style))
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            if resolved.getRed(&r, green: &g, blue: &b, alpha: &a) {
                return IOSTint.color(srgbRed: Double(r), green: Double(g), blue: Double(b), alpha: Double(a))
            }
            var white: CGFloat = 0
            if resolved.getWhite(&white, alpha: &a) {
                return IOSTint.color(white: Double(white), alpha: Double(a))
            }
            return nil
        }
        return IOSTint.systemAccent(light: resolve(.light), dark: resolve(.dark)) ?? .default
    }

    public override func tintColorDidChange() {
        super.tintColorDidChange()
        stepHost(.tintChanged(readTintAccent()))
    }

    /// Forwards a hardware-keyboard hold change from the key router so detach, background and
    /// teardown release held keys (`cancel_hardware_keys`).
    public func noteHardwareKeysHeld(_ held: Bool) {
        stepHost(.hardwareKeysHeld(held))
    }

    /// Resume drawing on the next display tick. Calls made while paused
    /// remain pending until the host becomes drawable.
    public func wake() {
        guard lifetime.isWakeAlive else { return }
        stepHost(.wake)
    }

    /// Stop drawing and release foreground-only input state for an embedded view.
    public func pause() {
        guard lifetime.isWakeAlive else { return }
        deliverLifecycle(.didEnterBackground)
    }

    public func resume() {
        guard lifetime.isWakeAlive else { return }
        deliverLifecycle(.willEnterForeground)
    }

    /// Supply keyboard overlap in logical points to a manually hosted view.
    public func setKeyboardInset(_ points: Float) {
        stepHost(.keyboardInsetChanged(points))
    }

    /// Host or controller memory warning (`rune_ios_view_memory_warning`).
    public func receiveMemoryWarning() {
        stepHost(.memoryWarning)
    }

    /// Programmatic status-bar tap (`rune_ios_view_scroll_to_top`).
    public func scrollToTop() {
        stepHost(.scrollToTop)
    }

    public override var canBecomeFirstResponder: Bool { true }

    #if os(tvOS)
    public override var canBecomeFocused: Bool { true }

    public override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        runtime.dispatchFocus(context.nextFocusedView === self, at: nowSeconds())
        invalidateFrame()
    }
    #endif

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        #if canImport(Metal) && canImport(QuartzCore)
        runtime.setGpuResourcesHosted(window != nil && metalRenderer != nil)
        #endif
        if window == nil {
            surfaceHandle?.setSurfaceScale(nil)
            #if os(iOS)
            keyboardScreenFrame = nil
            contextMenuDelegate.clear()
            dragDropDelegate.clear()
            closeKeyboardSession()
            hardwareResponder.removeFromSuperview()
            selectionUI?.tearDown()
            selectionUI = nil
            detachAccessibilityHost()
            nativeViewHost.detach()
            #endif
            finishTrace()
            textIdleObserver = nil
            windowRest.step(.unseen)
            cancelHardwareKeys()
            stepHost(.windowDetached)
            stepHost(.keyboardInsetChanged(0))
        } else {
            #if os(iOS)
            attachAccessibilityHost()
            #endif
            // Preferences persist before attach so the attach replays the live values.
            syncSystemPreferences()
            let insets = safeAreaInsets
            stepHost(.windowAttached(
                viewport: SIMD2(Float(bounds.width), Float(bounds.height)),
                scale: syncDisplayScale().scale,
                dark: traitCollection.userInterfaceStyle == .dark,
                safeArea: IOSInsets.uiEdgeInsetsToSafeArea(top: Float(insets.top), left: Float(insets.left),
                                                           bottom: Float(insets.bottom), right: Float(insets.right))
            ))
            updateSafeArea()
            #if os(iOS)
            reclaimHardwareResponder()
            #endif
        }
    }

    public var hasText: Bool {
        runtime.iosKeyboardSample(fullDocument: true)?.document().hasText ?? false
    }
    public var isSecureTextEntry = false

    /// Views embedded without a RuneIOSViewController still draw in response to input.
    func invalidateFrame() {
        if let requestFrame { requestFrame() } else { renderTick() }
    }

    public func insertText(_ text: String) {
        let now = nowSeconds()
        inputDelegate?.textWillChange(self)
        runtime.hostInput(.keyPress) {
            if runtime.hasImeTarget || runtime.hasSecureFocus {
                _ = IOSTextInputBridge.insertText(in: runtime, text, at: now)
            } else {
                // Embedded Rune views can also receive direct keys without
                // a text session (for example an app-owned shortcut surface).
                for character in text {
                    let key: Key = character.isNewline ? .enter : (character == "\t" ? .tab : .text(String(character)))
                    _ = runtime.keyDown(KeyEvent(key: key), at: now)
                }
            }
        }
        inputDelegate?.textDidChange(self)
        invalidateFrame()
    }

    public func deleteBackward() {
        inputDelegate?.textWillChange(self)
        _ = runtime.hostInput(.keyPress) {
            if runtime.hasImeTarget || runtime.hasSecureFocus {
                return IOSTextInputBridge.deleteBackward(in: runtime, at: nowSeconds())
            }
            return runtime.keyDown(KeyEvent(key: .backspace), at: nowSeconds())
        }
        inputDelegate?.textDidChange(self)
        invalidateFrame()
    }

    // MARK: - VoiceOver view gestures (upstream f64ce275d `platform/ios/accessibility.rs`)

    /// Two-finger Z scrub: Escape goes to Rune; an open modal always consumes the gesture.
    public override func accessibilityPerformMagicTap() -> Bool {
        guard lifetime.isWakeAlive else { return false }
        #if os(iOS)
        if let accessibilityHost { return accessibilityHost.accessibilityPerformMagicTap(node: nil) }
        #endif
        guard runtime.performMagicTap() else { return false }
        invalidateFrame()
        return true
    }

    public override func accessibilityPerformEscape() -> Bool {
        let handled = runtime.iosAccessibilityPerformEscape { [self] in
            runtime.keyDown(KeyEvent(key: .escape), at: nowSeconds())
        }
        if handled { invalidateFrame() }
        return handled
    }

    /// Three-finger swipe: pages the scroll container of the VoiceOver-focused element.
    public override func accessibilityScroll(_ direction: UIAccessibilityScrollDirection) -> Bool {
        let focused = (UIAccessibility.focusedElement(using: .notificationVoiceOver) as? RuneUIAccessibilityElement)?.actionTarget
        guard runtime.iosAccessibilityScroll(target: focused, rawDirection: direction.rawValue, at: nowSeconds()) else {
            return false
        }
        invalidateFrame()
        UIAccessibility.post(notification: .pageScrolled, argument: nil)
        return true
    }

    // MARK: - UITextInput (full IME / marked-text / selection / geometry support)

    public var beginningOfDocument: UITextPosition { RuneTextPosition(offset: 0) }

    public var endOfDocument: UITextPosition {
        RuneTextPosition(offset: IOSTextInputBridge.snapshot(of: runtime)?.utf16Length ?? 0)
    }

    public var selectedTextRange: UITextRange? {
        get {
            guard let snap = IOSTextInputBridge.snapshot(of: runtime) else { return nil }
            return RuneTextRange(range: snap.selectedUTF16)
        }
        set {
            guard let range = newValue as? RuneTextRange else { return }
            inputDelegate?.selectionWillChange(self)
            _ = runtime.hostInput(.keyPress) {
                IOSTextInputBridge.setSelection(in: runtime, utf16Range: range.range, at: nowSeconds())
            }
            inputDelegate?.selectionDidChange(self)
            invalidateFrame()
        }
    }

    public var markedTextRange: UITextRange? {
        guard let marked = IOSTextInputBridge.snapshot(of: runtime)?.markedUTF16 else { return nil }
        return RuneTextRange(range: marked)
    }

    public var tokenizer: any UITextInputTokenizer { textTokenizer }

    public func text(in range: UITextRange) -> String? {
        guard let runeRange = range as? RuneTextRange else { return nil }
        return IOSTextInputBridge.text(in: runtime, utf16Range: runeRange.range)
    }

    public func replace(_ range: UITextRange, withText text: String) {
        guard let runeRange = range as? RuneTextRange else { return }
        inputDelegate?.textWillChange(self)
        _ = runtime.hostInput(.keyPress) {
            IOSTextInputBridge.replace(in: runtime, utf16Range: runeRange.range, with: text, at: nowSeconds())
        }
        inputDelegate?.textDidChange(self)
        invalidateFrame()
    }

    public func setMarkedText(_ markedText: String?, selectedRange: NSRange) {
        inputDelegate?.textWillChange(self)
        _ = runtime.hostInput(.keyPress) {
            IOSTextInputBridge.setMarkedText(in: runtime, markedText, selectedUTF16Range: selectedRange, at: nowSeconds())
        }
        inputDelegate?.textDidChange(self)
        invalidateFrame()
    }

    public func unmarkText() {
        inputDelegate?.textWillChange(self)
        _ = runtime.hostInput(.keyPress) {
            IOSTextInputBridge.unmarkText(in: runtime, at: nowSeconds())
        }
        inputDelegate?.textDidChange(self)
        invalidateFrame()
    }

    public func textRange(from fromPosition: UITextPosition, to toPosition: UITextPosition) -> UITextRange? {
        guard let a = fromPosition as? RuneTextPosition, let b = toPosition as? RuneTextPosition else { return nil }
        return RuneTextRange(range: min(a.offset, b.offset)..<max(a.offset, b.offset))
    }

    public func position(from position: UITextPosition, offset: Int) -> UITextPosition? {
        guard let pos = position as? RuneTextPosition else { return nil }
        let len = IOSTextInputBridge.snapshot(of: runtime)?.utf16Length ?? 0
        guard pos.offset <= len, offset >= -pos.offset, offset <= len - pos.offset else { return nil }
        return RuneTextPosition(offset: pos.offset + offset)
    }

    public func position(from position: UITextPosition, in direction: UITextLayoutDirection, offset: Int) -> UITextPosition? {
        switch direction {
        case .left, .up: return offset == Int.min ? nil : self.position(from: position, offset: -offset)
        case .right, .down: return self.position(from: position, offset: offset)
        @unknown default: return self.position(from: position, offset: offset)
        }
    }

    public func compare(_ position: UITextPosition, to other: UITextPosition) -> ComparisonResult {
        guard let a = position as? RuneTextPosition, let b = other as? RuneTextPosition else { return .orderedSame }
        if a.offset < b.offset { return .orderedAscending }
        if a.offset > b.offset { return .orderedDescending }
        return .orderedSame
    }

    public func offset(from: UITextPosition, to toPosition: UITextPosition) -> Int {
        guard let a = from as? RuneTextPosition, let b = toPosition as? RuneTextPosition else { return 0 }
        return b.offset - a.offset
    }

    public func position(within range: UITextRange, farthestIn direction: UITextLayoutDirection) -> UITextPosition? {
        guard let runeRange = range as? RuneTextRange else { return nil }
        switch direction {
        case .left, .up: return RuneTextPosition(offset: runeRange.range.lowerBound)
        case .right, .down: return RuneTextPosition(offset: runeRange.range.upperBound)
        @unknown default: return RuneTextPosition(offset: runeRange.range.upperBound)
        }
    }

    public func characterRange(byExtending position: UITextPosition, in direction: UITextLayoutDirection) -> UITextRange? {
        guard let pos = position as? RuneTextPosition else { return nil }
        let len = IOSTextInputBridge.snapshot(of: runtime)?.utf16Length ?? 0
        switch direction {
        case .left, .up: return RuneTextRange(range: 0..<min(pos.offset, len))
        case .right, .down: return RuneTextRange(range: min(pos.offset, len)..<len)
        @unknown default: return RuneTextRange(range: min(pos.offset, len)..<len)
        }
    }

    public func baseWritingDirection(for position: UITextPosition, in direction: UITextStorageDirection) -> NSWritingDirection {
        .natural
    }

    public func setBaseWritingDirection(_ writingDirection: NSWritingDirection, for range: UITextRange) {}

    public func firstRect(for range: UITextRange) -> CGRect {
        guard let runeRange = range as? RuneTextRange else { return .zero }
        let first = IOSTextInputBridge.firstRect(in: runtime, forUTF16Range: runeRange.range)
        return CGRect(x: CGFloat(first.x), y: CGFloat(first.y), width: CGFloat(first.width), height: CGFloat(first.height))
    }

    public func caretRect(for position: UITextPosition) -> CGRect {
        let offset = (position as? RuneTextPosition)?.offset ?? 0
        let r = IOSTextInputBridge.caretRect(in: runtime, atUTF16Offset: offset)
        return CGRect(x: CGFloat(r.x), y: CGFloat(r.y), width: CGFloat(r.width), height: CGFloat(r.height))
    }

    public func selectionRects(for range: UITextRange) -> [UITextSelectionRect] {
        guard let runeRange = range as? RuneTextRange else { return [] }
        let rects = IOSTextInputBridge.geometry(in: runtime).selection(runeRange.range)
        return rects.map { info in
            let r = info.rect
            return RuneTextSelectionRect(
                rect: CGRect(x: CGFloat(r.x), y: CGFloat(r.y), width: CGFloat(r.width), height: CGFloat(r.height)),
                containsStart: info.containsStart,
                containsEnd: info.containsEnd,
                writingDirection: info.rtl ? .rightToLeft : .leftToRight
            )
        }
    }

    public func closestPosition(to point: CGPoint) -> UITextPosition? {
        let offset = IOSTextInputBridge.closestUTF16Offset(in: runtime, to: Vec2(Float(point.x), Float(point.y)))
        return RuneTextPosition(offset: offset)
    }

    public func closestPosition(to point: CGPoint, within range: UITextRange) -> UITextPosition? {
        let raw = IOSTextInputBridge.geometry(in: runtime).closest(
            to: Vec2(Float(point.x), Float(point.y)), within: (range as? RuneTextRange)?.range
        )
        return RuneTextPosition(offset: raw)
    }

    public func characterRange(at point: CGPoint) -> UITextRange? {
        let p = Vec2(Float(point.x), Float(point.y))
        guard let hit = IOSTextInputBridge.characterRange(in: runtime, at: p) else { return nil }
        return RuneTextRange(range: hit)
    }

    /// UIKit can install the view and its Metal layer at 1× before a scene
    /// is attached. Query the scene again on moves, even for equal-size views.
    private func syncDisplayScale() -> (scale: Float, changed: Bool) {
        var inputs = IOSDisplayScaleInputs(traitDisplay: Float(traitCollection.displayScale),
                                           currentContent: Float(contentScaleFactor))
        #if os(iOS) || os(tvOS)
        inputs.windowSceneScreen = window?.windowScene.map { Float($0.screen.scale) }
        inputs.windowScreen = window.map { Float($0.screen.scale) }
        #endif
        let scale = inputs.resolved()
        surfaceHandle?.setSurfaceScale(window == nil ? nil : Double(scale))
        var changed = false
        if IOSDisplayScaleInputs.scaleDiffers(current: Float(contentScaleFactor), target: scale) {
            contentScaleFactor = CGFloat(scale)
            changed = true
        }
        if IOSDisplayScaleInputs.scaleDiffers(current: Float(layer.contentsScale), target: scale) {
            layer.contentsScale = CGFloat(scale)
            changed = true
        }
        return (scale, changed)
    }

    private func displayScaleChanged(previous: Float) {
        guard lifetime.isWakeAlive else { return }
        let (scale, changed) = syncDisplayScale()
        guard window != nil,
              IOSDisplayScaleInputs.shouldNotifyScaleChange(
                  viewOrLayerUpdated: changed, previousTraitScale: previous,
                  attachedSurfaceScale: hostState.surface.attachedScale, resolved: scale),
              let viewport = IOSInsets.sanitizeViewport(Float(bounds.width), Float(bounds.height))
        else { return }
        stepHost(.layoutChanged(viewport: viewport, scale: scale))
    }

    private func applySurface(_ viewport: SIMD2<Float>, scale: Float) {
        runtime.stepViewport(Vec2(viewport.x, viewport.y), pixelScale: scale)
        cpuContent?.frame = bounds
        cpuContent?.contentsScale = CGFloat(scale)
        #if canImport(Metal) && canImport(QuartzCore)
        if let metalLayer = layer as? CAMetalLayer {
            if metalLayer.maximumDrawableCount != drawableCount { metalLayer.maximumDrawableCount = drawableCount }
            let px = IOSInsets.drawableSizePx(viewport, scale: scale)
            let extent = CGSize(width: CGFloat(px.width), height: CGFloat(px.height))
            if metalLayer.contentsScale != CGFloat(scale) || metalLayer.drawableSize != extent {
                runtime.surfaceMeter?.configured()
                metalLayer.contentsScale = CGFloat(scale)
                metalLayer.drawableSize = extent
            }
        }
        #endif
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        guard lifetime.isWakeAlive else { return }
        let size = SIMD2(Float(bounds.width), Float(bounds.height))
        #if os(iOS)
        scrollTopSentinel?.syncWidth(size.x)
        #endif
        stepHost(.layoutChanged(viewport: size, scale: syncDisplayScale().scale))
        if size.x > 0 && size.y > 0 {
            cpuContent?.frame = bounds
            updateSafeArea()
        }
    }

    #if os(iOS)
    private func keyboardFrameChanged(begin: CGRect?, end: CGRect?, duration: Double?,
                                      curve: Int?, hiding: Bool) {
        guard lifetime.isWakeAlive, let window else { return }
        func geometry(_ rect: CGRect) -> SIMD4<Float> {
            SIMD4(Float(rect.origin.x), Float(rect.origin.y), Float(rect.width), Float(rect.height))
        }
        func local(_ screen: CGRect) -> SIMD4<Float> {
            let inWindow = window.convert(screen, from: nil as UIWindow?)
            return geometry(convert(inWindow, from: window))
        }
        keyboardScreenFrame = hiding ? .zero : end ?? .zero
        let info = IOSKeyboardGeometry.notification(view: geometry(bounds), begin: begin.map(local),
            end: end.map(local), duration: duration, rawCurve: curve, hiding: hiding)
        stepHost(.keyboardInsetAnimated(begin: info.beginInset, end: info.endInset,
                                       duration: info.duration, curve: info.curve))
    }
    #endif

    private func updateSafeArea() {
        guard lifetime.isWakeAlive, let window else { return }
        let insets = safeAreaInsets
        let safe = IOSInsets.uiEdgeInsetsToSafeArea(top: Float(insets.top), left: Float(insets.left),
                                                   bottom: Float(insets.bottom), right: Float(insets.right))
        stepHost(.safeAreaChanged(safe))
        #if os(iOS) || os(visionOS)
        func geometry(_ rect: CGRect) -> SIMD4<Float> {
            SIMD4(Float(rect.origin.x), Float(rect.origin.y), Float(rect.width), Float(rect.height))
        }
        let view = geometry(bounds)
        #if os(iOS)
        if let screen = keyboardScreenFrame {
            let inWindow = window.convert(screen, from: nil as UIWindow?)
            let local = geometry(convert(inWindow, from: window))
            let target = IOSKeyboardGeometry.keyboardInset(view: view, keyboard: local)
            // Layout alongside a notification must not snap its active animation.
            if target != hostState.keyboardInset || !hostState.keyboardInsetAnimating {
                stepHost(.keyboardInsetChanged(target))
            }
            return
        }
        #endif
        let guide = geometry(keyboardLayoutGuide.layoutFrame)
        stepHost(.keyboardInsetChanged(IOSKeyboardGeometry.guideInset(view: view, guide: guide, bottomSafeArea: safe.z)))
        #endif
    }

    public override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        updateSafeArea()
    }

    public func syncAppearance() {
        _ = runtime.syncHostSystemPreferences()
        if respectSystemAppearance {
            runtime.systemDark = (traitCollection.userInterfaceStyle == .dark)
        }
        invalidateFrame()
    }

    public func renderTick() {
        stepHost(.displayLinkTick(targetTimestamp: nil))
    }

    fileprivate func displayTick(target: CFTimeInterval?, refreshHz: Double) {
        if refreshHz.isFinite && refreshHz > 0 { observedRefreshHz = refreshHz }
        stepHost(.displayLinkTick(targetTimestamp: target))
    }

    fileprivate func configureTrace(_ args: ToolingArgs) throws {
        #if canImport(Metal) && canImport(QuartzCore) && !targetEnvironment(simulator)
        let recordsDrawables = metalRenderer != nil
        #else
        let recordsDrawables = false
        #endif
        nativeTrace = try NativeWindowTrace(args: args, recordsDrawables: recordsDrawables)
    }

    fileprivate func finishTrace(enteringBackground: Bool = false) {
        guard let trace = nativeTrace else { return }
        nativeTrace = nil
        trace.stopSampling()
        if enteringBackground {
            do { try trace.finish(waitForPresents: 0) }
            catch { RuneStandardIO.error("Could not finish Rune trace: \(error)\n") }
        } else {
            Task { @MainActor in
                do { try await trace.finishAfterDisplay() }
                catch { RuneStandardIO.error("Could not finish Rune trace: \(error)\n") }
            }
        }
    }

    private var screenRefreshHz: Double {
        if let observedRefreshHz, observedRefreshHz.isFinite, observedRefreshHz > 0 {
            return observedRefreshHz
        }
        #if os(visionOS)
        return 90
        #else
        return Double(window?.windowScene?.screen.maximumFramesPerSecond ?? 60)
        #endif
    }

    /// Run request handlers on UIKit's owning thread. Waits and snapshots
    /// acknowledge only submissions that made it through the surface draw.
    private func pumpInspector() {
        guard let inspector else { return }
        let page = MobileInspectionPage(key: "main", target: runtime,
                                        visible: hostState.canDraw && window != nil,
                                        inputDenied: inspectInputDenied, frame: inspectPresents) { [weak self] scheme in
            guard let self else { return }
            inspectAppearance = scheme
            runtime.setColorScheme(scheme)
            if scheme == .system { runtime.setSystemDark(traitCollection.userInterfaceStyle == .dark) }
        }
        inspector.pump([page])
    }

    fileprivate func renderTick(target: CFTimeInterval?, refreshHz: Double?) {
        guard hostState.canDraw, window != nil, bounds.width > 0, bounds.height > 0 else { return }
        if let refreshHz, refreshHz.isFinite, refreshHz > 0 { observedRefreshHz = refreshHz }
        guard !rendering else { frameRequested = true; return }
        rendering = true
        defer {
            #if os(iOS)
            if hostState.hovering { pointerDelegate.refresh() }
            if let chrome = runtime.takeSystemChromeChange() {
                updateControllerChrome?(chrome)
                onSystemChromeChange?(IOSSystemChrome(chrome))
            }
            #endif
            rendering = false
        }
        frameRequested = false
        _ = MainQueueDispatcher.shared.drain()
        pumpInspector()
        let start = CACurrentMediaTime()
        nativeTrace?.begin(runtime, now: start, refreshHz: refreshHz ?? screenRefreshHz)
        var tracedDrawable: UInt64?
        let t = max(previousFrameTime ?? 0, elapsed(at: max(start, target ?? start)))
        #if os(iOS)
        if #available(iOS 16, *), let screen = window?.windowScene?.screen {
            runtime.deliverEdr(.fromRawApple(current: Double(screen.currentEDRHeadroom),
                                            potential: Double(screen.potentialEDRHeadroom), reference: nil), at: t)
        }
        #endif
        #if os(iOS)
        _ = accessibilityHost?.receive()
        #endif
        beforeFrame?(t)
        let dt = Float(max(0, t - (previousFrameTime ?? t)))
        let needsFrameReport = reports?.needsRecord == true
        let attempt = FrameRedraw(reports, runtime: runtime, liveWindow: true)
        defer { attempt?.end() }
        if let refreshHz { reports?.setRefresh(refreshHz) }
        let commits = runtime.viewCommitCount
        var updateEnd: Double
        var primitives: Int
        var glyphs: Int
        var draws = 1
        let submitted: CFTimeInterval
        _ = runtime.surfaceMeter?.redraw(paced: target != nil)

        #if canImport(Metal) && canImport(QuartzCore)
        if let gpu = metalRenderer, let metalLayer = layer as? CAMetalLayer {
            gpu.matchWindowLayers(wide: runtime.edrWideColor)
            runtime.serviceGpuResources(gpu, at: t)
            attempt?.latchInput()
            let frame = FrameStageEmitter.withStage(.runtime) {
                let gate = LoopGate(tracing: nativeTrace != nil, compositorAnimating: compositor?.isAnimating == true)
                return runtime.retainedHostFrame(
                    gpu, at: t, refreshHz: refreshHz ?? screenRefreshHz, gate: gate,
                    compositorDrawsOwn: compositor?.drawsOwnContent == true, hasAlpha: !metalLayer.isOpaque
                ) { gpu.frame(runtime, at: t) }
            }
            defer { if runtime.retainedHostSubmission != nil { runtime.abortRetainedHostDraw() } }
            if runtime.hasPendingGpuResourceReads && runtime.serviceGpuResources(gpu, at: t) {
                frameRequested = true
            }
            updateEnd = CACurrentMediaTime()
            primitives = frame.instances.count
            glyphs = !needsFrameReport ? 0 : frame.instances.reduce(0) { $0 + ($1.params.y == KIND_GLYPH ? 1 : 0) }
            let color = MetalWindowColor(metalLayer, wide: runtime.edrWideColor, srgbBlend: frame.srgbBlend,
                                         depth: runtime.wideColorDepth())
            if color.apply(to: metalLayer) {
                gpu.releaseDamageRetained()
                runtime.surfaceMeter?.configured()
            }
            let reads = DrawableReadDemand(runtime, compositor: compositor)
            if drawableUsage.prepare(frame, layer: metalLayer, demand: reads) {
                runtime.surfaceMeter?.configured()
            }
            let acquiredDrawable = FrameStageEmitter.withStage(.acquire) { metalLayer.nextDrawable() }
            guard let drawable = acquiredDrawable, let commands = gpu.commandQueue.makeCommandBuffer() else {
                if acquiredDrawable == nil { LiveFrameLog.current?.nextDrawableNil() }
                attempt?.skipped(acquiredDrawable == nil ? .timeout : .surface)
                if acquiredDrawable == nil { runtime.surfaceMeter?.failed(.timeout) }
                frameFinished?(true)
                return
            }
            let compositorActivity = frame.compositorActivity(compositor)
            gpu.beginFrameTelemetry(attempt, width: frame.width, height: frame.height,
                                    forcedWhole: compositorActivity.wholeReason,
                                    meta: gpu.gpuFrameMeta(layer: metalLayer))
            do {
                let encoding = FrameStageEmitter.enter(.encode)
                defer { encoding.end() }
                if let compositor {
                    draws = try gpu.encodeCompositor(compositor, frame: frame, into: drawable.texture,
                                                     commandBuffer: commands, runtime: runtime, dt: dt,
                                                     updateMilliseconds: (updateEnd - start) * 1000, activity: compositorActivity)
                } else {
                    try gpu.encodeUI(frame: frame, into: drawable.texture, commandBuffer: commands,
                                     automaticDamage: true).get()
                }
            } catch {
                RuneStandardIO.error("Could not present Rune frame: \(error)\n")
                attempt?.skipped(.surface)
                frameFinished?(runtime.isAnimating)
                return
            }
            gpu.encodeHostedFrameCaptures(gpu.takeHostedFrameCaptures(runtime), runtime: runtime,
                                          texture: drawable.texture, commandBuffer: commands)
            gpu.renderEngine.gpuLoss.attach(to: commands)
            gpu.renderEngine.warmAfterPresentation(commands)
            gpu.resolveGpuTimer(commands)
            let token = runtime.watchPresentation(drawable, reports: reports, log: nativeTrace?.presents)
            tracedDrawable = token
            #if os(iOS)
            nativeViewHost.present(runtime, in: self, scale: runtime.pixelScale, layer: metalLayer) { synchronized in
                if synchronized {
                    FrameStageEmitter.withStage(.submit) { commands.commit(); commands.waitUntilScheduled() }
                    FrameStageEmitter.withStage(.present) { drawable.present() }
                } else {
                    FrameStageEmitter.withStage(.present) { commands.present(drawable) }
                    FrameStageEmitter.withStage(.submit) { commands.commit() }
                }
            }
            #else
            FrameStageEmitter.withStage(.present) { commands.present(drawable) }
            FrameStageEmitter.withStage(.submit) { commands.commit() }
            #endif
            submitted = CACurrentMediaTime()
            drawableUsage.presented()
            runtime.submittedDrawable(token, frameSeq: reports?.nextSeq, presentsAt: target)
            attempt?.finish(runtime, renderer: gpu)
            GpuEvents.presented()
        } else {
            attempt?.latchInput()
            let scene = FrameStageEmitter.withStage(.runtime) { runtime.referenceCaptureFrame(at: t) }
            runtime.refuseUserPresence()
            updateEnd = CACurrentMediaTime()
            guard let surfaces = try? NativeSurfaceReference.capture(runtime.surfaces, srgbBlend: scene.srgbBlend),
                  let frame = try? RuneRef.render(scene, surfaces: surfaces), let image = makeCGImage(from: frame) else {
                runtime.cancelFrameCaptures(.unsupportedSurface)
                attempt?.skipped(.surface)
                frameFinished?(false)
                return
            }
            #if os(iOS)
            nativeViewHost.present(runtime, in: self, scale: runtime.pixelScale, layer: nil) { _ in
                (cpuContent ?? layer).contents = image
            }
            #else
            (cpuContent ?? layer).contents = image
            #endif
            submitted = CACurrentMediaTime()
            runtime.answerRenderedCaptures(frame)
            runtime.submittedWithoutClock(presentsAt: target)
            attempt?.finish(runtime)
            primitives = scene.primitives.count
            glyphs = !needsFrameReport ? 0 : scene.primitives.reduce(0) { $0 + ($1.kind == .glyph ? 1 : 0) }
        }
        #else
        return
        #endif

        runtime.interactionSubmitted(at: submitted, target: target)
        nativeTrace?.submitted(runtime, at: submitted, started: start, target: target,
                               sequence: tracedDrawable, continuous: runtime.isAnimating || compositor?.isAnimating == true)
        if nativeTrace?.reachedLimit == true { finishTrace() }
        runtime.surfaceMeter?.presented()
        runtime.finishEmbeddedColdTrim {
            #if canImport(Metal) && canImport(QuartzCore)
            if let metalRenderer { runtime.trimEmbeddedSpareLayers(metalRenderer) }
            #endif
        }
        lastSubmission = submitted
        previousFrameTime = t
        inspectPresents &+= 1
        pumpInspector()
        // Scrolling and animated layout can move an accessible control without a new view commit.
        accessibilityCommit = nil
        #if os(iOS)
        accessibilityHost?.syncOnFrame()
        #else
        if voiceOverFocusCommit != runtime.commitCount, window?.isKeyWindow == true, UIAccessibility.isVoiceOverRunning {
            voiceOverFocusCommit = runtime.commitCount
            refreshAccessibilityElements()
            let focus = accessibleElements.values.first(where: \.isRuneFocused)
            if let focus, focus !== lastVoiceOverFocus {
                UIAccessibility.post(notification: .layoutChanged, argument: focus)
            }
            lastVoiceOverFocus = focus
        }
        #endif
        #if os(iOS)
        if window != nil { syncKeyboardSession(at: t) }
        #else
        let wantsKeyboard = runtime.iosKeyboardSample(includeText: false) != nil
        if isSecureTextEntry != runtime.hasSecureFocus {
            isSecureTextEntry = runtime.hasSecureFocus
            if isFirstResponder { reloadInputViews() }
        }
        if editing != wantsKeyboard {
            editing = wantsKeyboard
            if editing { becomeFirstResponder() } else { resignFirstResponder() }
        }
        #endif
        #if os(iOS)
        if window != nil {
            selectionDriver.synchronize(at: t)
            flushSelectionChanges()
        }
        #endif
        #if os(iOS)
        if accessibilityHost?.adapter.isActive == true {
            announcementCount = runtime.a11yAnnouncement.count
        } else {
            postPendingAnnouncement()
        }
        #else
        postPendingAnnouncement()
        #endif
        if textIdleObserver == nil {
            textIdleObserver = AppleTextIdleObserver(runtime: runtime) { [weak self] in
                guard let self, let window = self.window, !self.frameRequested else { return false }
                return window.windowScene == nil || window.windowScene?.activationState == .foregroundActive
            }
        }
        if !didSignalReady {
            didSignalReady = true
            ReadySignal.ready()
            firstFrame?()
        }
        let active = runtime.isAnimating || compositor?.isAnimating == true || nativeTrace?.keepsDrawing == true
        #if os(iOS)
        // `haptics.rs`: play queued haptics only for a presented, visible frame.
        IOSHaptics.flush(runtime.takeHaptics(), play: hostState.canDraw) { hapticEngine.perform($0, view: self) }
        // `links.rs`: `Tx.openUrlThen` opens through UIApplication and reports back.
        runtime.flushHostedLinks { link, reply in reply(IOSLinks.openURL(link.url, redactLogs: link.redactLogs)) }
        runtime.pumpShare(in: self)
        // `view.rs` file-dialog pump: present the next queued picker over this view.
        #if canImport(PhotosUI)
        if !documentPicker.isPending && !photoPicker.isPending {
            if !photoPicker.pump(runtime, from: self, wake: { [weak self] in self?.invalidateFrame() }) {
                documentPicker.pump(runtime, from: self) { [weak self] in self?.invalidateFrame() }
            }
        }
        #else
        if let photo = runtime.takePhotoPicker() { runtime.answerPhotoPicker(photo.id, .failure(.unsupported)) }
        documentPicker.pump(runtime, from: self) { [weak self] in self?.invalidateFrame() }
        #endif
        #endif
        windowRest.step(.drew(now: ProcessInfo.processInfo.systemUptime, lowMemory: false))
        if let reports, needsFrameReport {
            reports.record(FrameEncoded(
                outcome: .drawn, frameMs: (submitted - start) * 1000, updateMs: (updateEnd - start) * 1000,
                encodeMs: (submitted - updateEnd) * 1000, committed: commits != runtime.viewCommitCount,
                primitives: primitives, glyphs: glyphs, animating: runtime.isAnimating,
                compositorAnimating: compositor?.isAnimating ?? false, drawCount: draws,
                compositorSummary: compositor?.summary(), at: submitted, presentsAt: target,
                started: start, refreshHz: refreshHz
            ))
            if reports.hasPendingDrawn(at: t) {
                _ = runtime.updateIf(at: t) { state, tx in reports.flush(state: &state, tx: &tx, at: t) }
            }
        }
        reports?.inspect(runtime)
        if let meter = runtime.surfaceMeter {
            meter.setPacing(active ? .paced : .idle)
            receiveStats?(meter.currentStats())
        }
        frameFinished?(active || runtime.isStale || frameRequested)
    }

    private func postPendingAnnouncement() {
        let announcement = runtime.nextNativeAnnouncement()
        if announcement.count != announcementCount {
            announcementCount = announcement.count
            UIAccessibility.post(notification: .announcement, argument: announcement.text)
            runtime.finishNativeAnnouncement()
        }
    }

    #if os(iOS)
    private func attachAccessibilityHost() {
        guard accessibilityHost == nil, lifetime.isWakeAlive else { return }
        let host = IOSAccessibilityHost(runtime: runtime, container: self)
        host.adapter.exportsHierarchy = true
        host.requestFrame = { [weak self] in
            guard let self, self.lifetime.isWakeAlive, self.window != nil else { return }
            self.invalidateFrame()
        }
        host.clock = { [weak self] in self?.nowSeconds() ?? 0 }
        host.sendEscape = { [weak self] in
            guard let self, self.lifetime.isWakeAlive else { return false }
            return self.runtime.keyDown(KeyEvent(key: .escape), at: self.nowSeconds())
        }
        accessibilityHost = host
        // IOSLifecycle already observes display preferences for attached views.
        host.registerObservers(includingDisplayPreferences: false)
        if IOSAccessibilityHost<State>.isAssistiveRunning { host.adapter.activate() }
    }

    private func detachAccessibilityHost() {
        accessibilityHost?.detachLargeContentViewer()
        accessibilityHost?.deactivate()
        accessibilityHost = nil
    }
    #endif

    public override var accessibilityElements: [Any]? {
        get {
            #if os(iOS)
            if let accessibilityHost {
                let elements = accessibilityHost.accessibilityElements()
                let native = nativeViewHost.accessibleChildren
                return native.isEmpty ? elements : elements + native
            }
            #endif
            refreshAccessibilityElements()
            return super.accessibilityElements
        }
        set { super.accessibilityElements = newValue }
    }

    private func refreshAccessibilityElements() {
        guard accessibilityCommit != runtime.viewCommitCount else { return }
        accessibilityCommit = runtime.viewCommitCount
        super.accessibilityElements = UIKitAccessibilityMapper.updateElements(
            from: runtime.nativeAccessibilitySnapshot(), container: self, cache: &accessibleElements
        ) { [weak self] id, action in
            Task { @MainActor in
                guard let self else { return }
                if self.runtime.accessibilityAction(id, action, at: self.nowSeconds()) { self.invalidateFrame() }
            }
        }
    }

    private func makeCGImage(from frame: Frame) -> CGImage? {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue)
        let data = Data(frame.rgba)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(
            width: frame.width,
            height: frame.height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: frame.width * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }

    fileprivate func elapsed(at hostTime: CFTimeInterval) -> Double {
        let original = (hostTime - startTime) * timeScale
        return inspector?.frameTime(key: "main", proposed: original, wall: hostTime, scale: timeScale) ?? original
    }

    func nowSeconds() -> Double {
        max(previousFrameTime ?? 0, elapsed(at: CACurrentMediaTime()))
    }

    private func point(for touch: UITouch) -> Vec2? {
        let p = touch.location(in: self)
        return runtime.mapWindowPoint(Float(p.x), Float(p.y))
    }

    public override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        #if os(iOS)
        reclaimHardwareResponder()
        #endif
        deliverActive(touches, phase: .started, event: event)
    }

    public override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        deliverActive(touches, phase: .moved, event: event)
    }

    public override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        deliverActive(touches, phase: .ended, event: event)
    }

    public override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        deliverActive(touches, phase: .cancelled, event: event)
    }

    public override func willMove(toWindow newWindow: UIWindow?) {
        if newWindow == nil { cancelActiveContact() }
        super.willMove(toWindow: newWindow)
    }

    private func deliverActive(_ touches: Set<UITouch>, phase: TouchPhase, event: UIEvent?) {
        reports?.noteInputNow()
        // Keep ownership on the original UITouch. Coalesced objects have
        // independent identities and are valid only during this callback.
        for touch in touches.sorted(by: { $0.timestamp < $1.timestamp }) {
            let id = Self.contactID(touch)
            if phase == .moved, let samples = event?.coalescedTouches(for: touch), !samples.isEmpty {
                for sample in samples { deliver(sample, id: id, phase: phase, event: event) }
            } else {
                deliver(touch, id: id, phase: phase, event: event)
            }
        }
    }

    private static func contactID(_ touch: UITouch) -> UInt64 {
        UInt64(UInt(bitPattern: ObjectIdentifier(touch)))
    }

    private func deliver(_ touch: UITouch, id: UInt64, phase: TouchPhase, event: UIEvent?) {
        var button: PointerButton?
        if touch.type == .indirectPointer {
            button = .primary
            #if !os(tvOS)
            if let mask = event?.buttonMask {
                if mask.contains(.secondary) { button = .secondary }
                else if mask.contains(.button(3)) { button = .middle }
            }
            #endif
        }
        // `pacing.rs::touch_instant`: clamp stale, zero or future UITouch timestamps.
        let media = CACurrentMediaTime()
        let arrived = IOSPacing.touchInstant(now: IOSInstant(seconds: media), mediaNow: media,
                                             touchMediaSecs: touch.timestamp).seconds
        let eventTime = elapsed(at: arrived)
        var raw = IOSTouchTelemetry(rawType: touch.type.rawValue)
        #if os(iOS)
        raw.force = Double(touch.force)
        raw.maxForce = Double(touch.maximumPossibleForce)
        raw.majorRadius = Double(touch.majorRadius) / Double(runtime.zoom())
        if touch.type == .pencil {
            raw.altitudeRadians = Double(touch.altitudeAngle)
            raw.azimuthRadians = Double(touch.azimuthAngle(in: self))
            if #available(iOS 17.5, *) { raw.rollRadians = Double(touch.rollAngle) }
        }
        #endif
        let sample = raw.sample(id: id)
        if let point = point(for: touch) {
            deliverContact(id: id, phase: phase, at: point, button: button,
                           eventTimestamp: touch.timestamp, time: eventTime, telemetry: sample)
        } else if let contact = activeContacts[id] {
            // Keep the last on-surface position until release. A missing
            // finger release also needs to clear the selection driver's hold.
            if phase == .cancelled || (contact.button == nil && sample.kind == .touch && phase == .ended) {
                cancelContact(id)
            } else if contact.button != nil || sample.kind != .touch {
                if phase == .ended { activeContacts[id] = nil }
                runtime.withPointerTelemetry(sample) {
                    if phase == .ended {
                        _ = runtime.releaseOffPlane(contact.button ?? .primary, mods: .none, at: eventTime)
                    } else {
                        _ = runtime.observePointerLeave(at: eventTime)
                    }
                }
            }
        }
        invalidateFrame()
    }

    /// The runtime arbitrates finger taps, scrolls and multi-touch gestures.
    /// Indirect pointers preserve their button through the matching release.
    internal func deliverContact(id: UInt64, phase: TouchPhase, at point: Vec2, button: PointerButton? = nil,
                                 eventTimestamp: Double?, time: Double, telemetry: PointerTelemetry? = nil) {
        guard point.x.isFinite, point.y.isFinite else { return }
        if phase == .started {
            guard activeContacts[id] == nil, activeContacts.count < IOSTouch.maxActiveTouches else { return }
            let sample = telemetry ?? PointerTelemetry(kind: button == nil ? .touch : .mouse, id: id)
            activeContacts[id] = Contact(button: button, sample: sample, point: point)
        }
        guard var contact = activeContacts[id] else { return }
        contact.sample = telemetry ?? contact.sample
        contact.point = point
        activeContacts[id] = phase == .ended || phase == .cancelled ? nil : contact
        #if os(iOS)
        if contact.button == nil {
            // Handles live in window coordinates. App touches have already
            // been converted to zoomed content points at this boundary.
            let scale = runtime.zoom()
            let consumed = selectionDriver.routeTouch(id: id, phase: phase,
                point: Vec2(point.x * scale, point.y * scale), at: time, contactTime: eventTimestamp)
            flushSelectionChanges()
            guard !consumed, phase == .started || contact.forwarded else { return }
            if phase == .started { activeContacts[id]?.forwarded = true }
        }
        #endif
        runtime.hostInput(.pointer, eventTimestamp: eventTimestamp) {
            if phase == .started { (contact.button == nil ? InputTime.PersonInput.touch : .press).arrived() }
            if let button = contact.button {
                runtime.setPrimaryPointer(.hover)
                runtime.withPointerTelemetry(contact.sample) {
                    switch phase {
                    case .started:
                        runtime.pointerMove(to: point, at: time)
                        runtime.buttonDown(at: point, button: button, at: time)
                    case .moved: runtime.pointerMove(to: point, at: time)
                    case .ended: runtime.buttonUp(at: point, button: button, at: time)
                    case .cancelled: runtime.cancelPointer(at: time)
                    }
                }
            } else {
                runtime.dispatchPlatformPointer(id: id, phase: phase, at: point, time: time,
                                                telemetry: contact.sample, holdClock: nowSeconds())
            }
        }
    }

    private func cancelContact(_ id: UInt64) {
        guard let contact = activeContacts[id] else { return }
        deliverContact(id: id, phase: .cancelled, at: contact.point, eventTimestamp: nil, time: nowSeconds())
    }

    fileprivate func cancelActiveContact() {
        for id in Array(activeContacts.keys) { cancelContact(id) }
        #if os(iOS)
        selectionDriver.cancelAll(at: nowSeconds())
        flushSelectionChanges()
        #endif
    }

    #if !os(tvOS)
    @objc private func handleHover(_ recognizer: UIHoverGestureRecognizer) {
        guard !runtime.touching() else {
            if recognizer.state == .ended || recognizer.state == .cancelled { stepHost(.hoverLeave) }
            return
        }
        let p = recognizer.location(in: self)
        var telemetry = IOSHoverTelemetry(id: UInt64(UInt(bitPattern: ObjectIdentifier(recognizer))))
        #if os(iOS)
        if #available(iOS 16.1, *) { telemetry.zOffset = Double(recognizer.zOffset) }
        if #available(iOS 16.4, *) {
            telemetry.altitude = Double(recognizer.altitudeAngle)
            telemetry.azimuth = Double(recognizer.azimuthAngle(in: self))
        }
        if #available(iOS 17.5, *) { telemetry.roll = Double(recognizer.rollAngle) }
        #endif
        stepHost(.hover(rawState: recognizer.state.rawValue, x: Float(p.x), y: Float(p.y),
                        telemetry: telemetry))
    }

    #endif

    @objc private func handlePan(_ recognizer: UIPanGestureRecognizer) {
        let phase: GesturePhase
        switch recognizer.state {
        case .began: phase = .began
        case .changed: phase = .changed
        case .ended: phase = .ended
        case .cancelled: phase = .cancelled
        default: return
        }
        let delta = recognizer.translation(in: self)
        recognizer.setTranslation(.zero, in: self)
        let p = recognizer.location(in: self)
        guard let point = runtime.mapWindowPoint(Float(p.x), Float(p.y)) else { return }
        runtime.hostInput(.wheel) {
            let wheel = WheelEvent(dx: Float(delta.x), dy: Float(delta.y), phase: phase,
                                   x: point.x, y: point.y)
            runtime.wheelFromWindow(wheel, at: point, now: nowSeconds())
        }
        invalidateFrame()
    }

    private func unhandledPresses(_ presses: Set<UIPress>, began: Bool, event: UIPressesEvent?) -> Set<UIPress> {
        var unhandled = presses
        let now = nowSeconds()
        for press in presses {
            // Keyboard presses already went through `IOSPressRouter` on iOS.
            let flags = press.key?.modifierFlags ?? []
            let mods = Mods(
                shift: flags.contains(.shift),
                ctrl: flags.contains(.control),
                alt: flags.contains(.alternate),
                cmd: flags.contains(.command),
                logo: false
            )
            guard let key = press.key.flatMap(Self.mapUIKey) ?? Self.remoteKey(press.type) else { continue }
            let input = KeyEvent(key: key, mods: mods)
            let handled = runtime.hostInput(began ? .keyPress : .keyRelease, eventTimestamp: event?.timestamp) {
                runtime.dispatchModifiers(mods, at: now)
                return began ? runtime.keyDown(input, at: now) : runtime.keyUp(input, at: now)
            }
            if handled { unhandled.remove(press) }
        }
        if !presses.isEmpty { invalidateFrame() }
        return unhandled
    }

    public override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        reports?.noteInputNow()
        reports?.host?.reportKey(pressed: true, hasFocus: runtime.windowFocused, inputTime: event?.timestamp)
        #if os(iOS)
        let remaining = pressRouter.route(presses, phase: .began)
        #else
        let remaining = unhandledPresses(presses, began: true, event: event)
        #endif
        if !remaining.isEmpty { super.pressesBegan(remaining, with: event) }
    }

    public override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        reports?.noteInputNow()
        reports?.host?.reportKey(pressed: false, hasFocus: runtime.windowFocused, inputTime: event?.timestamp)
        #if os(iOS)
        let remaining = pressRouter.route(presses, phase: .ended)
        #else
        let remaining = unhandledPresses(presses, began: false, event: event)
        #endif
        if !remaining.isEmpty { super.pressesEnded(remaining, with: event) }
    }

    #if os(iOS)
    public override func pressesChanged(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let remaining = pressRouter.route(presses, phase: .changed)
        if !remaining.isEmpty { super.pressesChanged(remaining, with: event) }
    }

    public override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let remaining = pressRouter.route(presses, phase: .cancelled)
        if !remaining.isEmpty { super.pressesCancelled(remaining, with: event) }
    }

    // MARK: - Selection handles, edit menus and history gestures

    private func flushSelectionChanges() {
        let changes = selectionDriver.takeChanges()
        if changes.cancelAppTouches {
            let time = nowSeconds()
            for id in Array(activeContacts.keys) {
                guard let contact = activeContacts[id], contact.button == nil, contact.forwarded else { continue }
                activeContacts[id]?.forwarded = false
                runtime.dispatchPlatformPointer(id: id, phase: .cancelled, at: contact.point,
                    time: time, telemetry: contact.sample, holdClock: time)
            }
        }
        if selectionUI == nil, window != nil,
           changes.menu != nil || changes.shake != nil || (changes.overlay ?? IOSHandleOverlayPose()) != IOSHandleOverlayPose() {
            selectionUI = IOSSelectionUIKit(in: self, onPick: { [weak self] action in
                guard let self else { return }
                self.runtime.hostInput(.keyPress) { self.selectionDriver.picked(action, at: self.nowSeconds()) }
                self.flushSelectionChanges()
            }, onDismiss: { [weak self] in
                guard let self else { return }
                self.selectionDriver.dismissed(at: self.nowSeconds())
                self.flushSelectionChanges()
            }, onShake: { [weak self] action in
                guard let self else { return }
                self.selectionDriver.resolveShake(action, at: self.nowSeconds())
                self.flushSelectionChanges()
            })
        }
        selectionUI?.apply(changes, secure: runtime.hasSecureFocus)
        if changes.needsFrame { runtime.waker.wake() }
    }

    public func beginFloatingCursor(at point: CGPoint) {
        selectionDriver.beginFloating(Vec2(Float(point.x), Float(point.y)), at: nowSeconds())
        flushSelectionChanges()
    }

    public func updateFloatingCursor(at point: CGPoint) {
        inputDelegate?.selectionWillChange(self)
        runtime.hostInput(.pointer) {
            selectionDriver.updateFloating(Vec2(Float(point.x), Float(point.y)), at: nowSeconds())
        }
        inputDelegate?.selectionDidChange(self)
        flushSelectionChanges()
        invalidateFrame()
    }

    public func endFloatingCursor() {
        selectionDriver.endFloating(at: nowSeconds())
        flushSelectionChanges()
    }

    public override func motionEnded(_ motion: UIEvent.EventSubtype, with event: UIEvent?) {
        guard motion == .motionShake else {
            super.motionEnded(motion, with: event)
            return
        }
        selectionDriver.motionEnded(subtype: motion.rawValue, at: nowSeconds())
        flushSelectionChanges()
    }

    // MARK: - Edit actions (`platform/ios/edit_actions.rs`)

    public override func buildMenu(with builder: any UIMenuBuilder) {
        super.buildMenu(with: builder)
        if !(UIApplication.shared.delegate is RuneIOSAppDelegate) { IOSNativeMenu.build(builder) }
    }

    public override func validate(_ command: UICommand) {
        if !IOSNativeMenu.validate(command) { super.validate(command) }
    }

    @objc(runeMenuCommand:) public func performRuneMenuCommand(_ sender: UICommand) {
        IOSNativeMenu.perform(sender: sender)
    }

    public override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == IOSNativeMenu.action { return IOSNativeMenu.canPerform(sender: sender) }
        if let edit = IOSEditAction.from(action) { return IOSEditActions.canPerform(edit, in: runtime) }
        return super.canPerformAction(action, withSender: sender)
    }

    public override func copy(_ sender: Any?) { performEdit(.copy) }
    public override func cut(_ sender: Any?) { performEdit(.cut) }
    public override func paste(_ sender: Any?) { performEdit(.paste) }
    public override func selectAll(_ sender: Any?) { performEdit(.selectAll) }
    @objc(undo:) public func undoEditing(_ sender: Any?) { performEdit(.undo) }
    @objc(redo:) public func redoEditing(_ sender: Any?) { performEdit(.redo) }

    private func performEdit(_ action: IOSEditAction) {
        let handled = runtime.hostInput(.keyPress) { IOSEditActions.perform(action, in: runtime, at: nowSeconds()) }
        if handled { invalidateFrame() }
    }
    #endif

    private static func remoteKey(_ type: UIPress.PressType) -> Key? {
        guard let raw = IOSKeys.rawUIKey(fromPressType: Int(type.rawValue)) else { return nil }
        return IOSKeys.map(raw, pressed: true)?.logical?.key
    }

    private static func mapUIKey(_ uiKey: UIKey) -> Key? {
        switch uiKey.keyCode {
        case .keyboardReturnOrEnter, .keypadEnter: return .enter
        case .keyboardTab: return .tab
        case .keyboardEscape: return .escape
        case .keyboardDeleteOrBackspace: return .backspace
        case .keyboardDeleteForward: return .delete
        case .keyboardSpacebar: return .space
        case .keyboardLeftArrow: return .arrowLeft
        case .keyboardRightArrow: return .arrowRight
        case .keyboardUpArrow: return .arrowUp
        case .keyboardDownArrow: return .arrowDown
        case .keyboardHome: return .home
        case .keyboardEnd: return .end
        case .keyboardPageUp: return .pageUp
        case .keyboardPageDown: return .pageDown
        default:
            if uiKey.modifierFlags.contains(.command), uiKey.charactersIgnoringModifiers.count == 1,
               let letter = uiKey.charactersIgnoringModifiers.lowercased().first {
                return .command(letter)
            }
            return uiKey.characters.isEmpty ? nil : .text(uiKey.characters)
        }
    }
}

/// UIKit `UIViewController` driving a `RuneIOSView` via `CADisplayLink`.
@MainActor
public final class RuneIOSViewController<State>: UIViewController {
    public let runeView: RuneIOSView<State>
    public let handle = RuneViewHandle()
    private var displayLink: CADisplayLink?
    #if !os(visionOS)
    private weak var linkedScreen: UIScreen?
    #endif
    private var framePeriod = 1.0 / 60.0
    private var lastTarget: CFTimeInterval?
    /// Simulator fallback watchdog for a silent `CADisplayLink` (`pacing.rs::Pacer`).
    private let watchdog = IOSDisplayLinkWatchdog()
    /// Monotonic `targetTimestamp` pacing with a 100 ms lead clamp (`pacing.rs::TargetPacer`).
    private var targetPacer = IOSTargetPacer()

    /// Runs on `UIApplication.didReceiveMemoryWarningNotification` after Rune trims its caches and
    /// runs `onRest` (`App::on_memory_warning`).
    public var onMemoryWarning: ((inout State, inout Tx) -> Bool)? {
        get { runeView.onMemoryWarning }
        set { runeView.onMemoryWarning = newValue }
    }

    public init(
        runtime: Runtime<State>,
        timeScale: Double = 1.0,
        respectSystemAppearance: Bool = true,
        backend: GpuBackend = .auto,
        frameLatency: UInt32? = nil
    ) throws {
        self.runeView = try RuneIOSView(
            frame: .zero,
            runtime: runtime,
            timeScale: timeScale,
            respectSystemAppearance: respectSystemAppearance,
            backend: backend,
            frameLatency: frameLatency
        )
        super.init(nibName: nil, bundle: nil)
        handle.attach(runeView)
        self.title = runtime.windowTitle
        #if os(iOS)
        controllerChrome = runtime.systemChrome()
        runeView.updateControllerChrome = { [weak self] in self?.applySystemChrome($0) }
        #endif
        runeView.rearmDisplayLink = { [weak self] in self?.watchdog.foreground() }
        watchdog.onFallbackTick = { [weak self] in self?.fallbackTick() }
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    public override func loadView() {
        self.view = runeView
    }

    #if os(iOS)
    private var controllerChrome = SystemChrome()

    public override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        guard let mask = IOSSystemChrome.orientationMask(controllerChrome.orientations) else {
            return super.supportedInterfaceOrientations
        }
        return UIInterfaceOrientationMask(rawValue: UInt(mask))
    }

    public override var prefersStatusBarHidden: Bool { controllerChrome.statusBarHidden }
    public override var preferredStatusBarStyle: UIStatusBarStyle {
        UIStatusBarStyle(rawValue: Int(IOSSystemChrome(controllerChrome).statusBarStyle)) ?? .default
    }
    public override var prefersHomeIndicatorAutoHidden: Bool { controllerChrome.homeIndicatorAutoHidden }
    public override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge {
        UIRectEdge(rawValue: UInt(controllerChrome.deferredSystemGestureEdges.bits))
    }

    private func applySystemChrome(_ next: SystemChrome) {
        let modern: Bool
        if #available(iOS 16, *) { modern = true } else { modern = false }
        let plan = IOSChromeUpdatePlan(from: controllerChrome, to: next, supportsIOS16: modern)
        // UIKit can synchronously query the new values from each notification.
        controllerChrome = next
        if plan.statusBar { setNeedsStatusBarAppearanceUpdate() }
        if plan.homeIndicator { setNeedsUpdateOfHomeIndicatorAutoHidden() }
        if plan.deferredEdges { setNeedsUpdateOfScreenEdgesDeferringSystemGestures() }
        switch plan.orientations {
        case .none: break
        case .ios16:
            if #available(iOS 16, *) { setNeedsUpdateOfSupportedInterfaceOrientations() }
        case .legacy: UIViewController.attemptRotationToDeviceOrientation()
        }
    }
    #endif

    public override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        runeView.receiveMemoryWarning()
    }

    isolated deinit {
        watchdog.invalidate()
    }

    #if os(iOS)
    private var remoteNotifications: RemoteNotificationHost<State>?

    fileprivate func listenForRemoteNotifications(_ app: App<State>) {
        remoteNotifications = RemoteNotificationHost(app) { [weak self] in
            // A background fetch must run even when UIKit has paused the
            // display link. Deliver on the main actor before requesting paint.
            Task { @MainActor [weak self] in
                guard let self, let host = self.remoteNotifications, host.hasPending else { return }
                if host.drain(self.runeView.runtime, at: self.runeView.nowSeconds()) { self.wake() }
            }
        }
        RemoteNotificationInbox.shared.settle()
    }

    private var incomingURLs: IncomingURLInbox.Listening?

    /// Routes UIKit URL opens (`IOSLinks.handle*`) to `App.onOpenUrl` (`links.rs` incoming glue):
    /// prepare the inbox, listen with this runtime, then settle so startup links are replayed.
    fileprivate func listenForIncomingURLs() {
        let glue = IOSIncomingURLGlue()
        let inbox = IncomingURLInbox.shared
        inbox.prepare(glue: glue)
        incomingURLs = inbox.listen(runtime: runeView.runtime, glue: glue) { [weak self] update in
            nonisolated(unsafe) let apply = update
            Task { @MainActor in
                guard let self else { return }
                self.runeView.runtime.update(at: self.runeView.nowSeconds(), apply)
                self.wake()
            }
        }
        inbox.settle(glue: glue)
    }
    #endif

    /// Pauses or resumes the display link, keeping the watchdog and target pacer in step.
    private func setLinkPaused(_ paused: Bool) {
        guard let displayLink else { return }
        let was = displayLink.isPaused
        displayLink.isPaused = paused
        guard was != paused else { return }
        if paused {
            watchdog.pause()
            targetPacer.pause()
        } else {
            watchdog.resume()
        }
    }

    /// A 60 Hz main-queue tick while `CADisplayLink` stays silent (headless simulators).
    private func fallbackTick() {
        guard let displayLink, !displayLink.isPaused, observingScene?.activationState == .foregroundActive else { return }
        let media = CACurrentMediaTime()
        _ = targetPacer.nextTarget(now: IOSInstant(seconds: media), mediaNow: media, targetTimestamp: nil)
        lastTarget = nil
        runeView.displayTick(target: nil, refreshHz: 1 / framePeriod)
    }

    private var scheduledWake: Timer?
    private var appShared: AppShared<State>?
    #if os(iOS)
    private var nativeMenu: IOSNativeMenu.Owner<State>?
    #endif
    private var onWindow: ((WindowHandle) -> Void)?
    private var windowHandle: WindowHandle?
    private weak var observingScene: UIWindowScene?
    private var appeared = false

    fileprivate func configure(_ app: App<State>) {
        appShared = app.sharedHandle.shared
        #if os(iOS)
        nativeMenu = IOSNativeMenu.Owner(app)
        #endif
        runeView.lifecycle.configure(app)
        runeView.inspectInputDenied = app.windowOptionsValue.inspectDenyInput
        runeView.inspector = MobileInspectionController.launch(explicit: app.inspectSocketEndpoint, wake: runeView.runtime.waker)
        runeView.runtime.watchClipboardChanges(shared: appShared)
        onWindow = app.onWindowHook
        runeView.compositor = app.compositorValue
        // App.onMemoryWarning (e130c780c): runs after the memory-warning cache trim.
        onMemoryWarning = app.onMemoryWarningHook
        runeView.reports = FrameReports.forApp(app)
        let meter = SurfaceMeter(name: app.title)
        runeView.runtime.surfaceMeter = meter
        runeView.loopActivity = AppleSurfaceLoopObserver(meter: meter)
        runeView.receiveStats = app.devStatsReceiver
        runeView.firstFrame = { [weak self] in
            guard let handle = self?.windowHandle, !handle.isReady else { return }
            handle.setReady(true)
            app.onReadyHook?(handle)
        }
    }

    public override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        #if os(iOS)
        nativeMenu?.update(claim: true)
        #endif
        appeared = true
        if windowHandle == nil {
            let handle = WindowHandle(
                title: title ?? "Rune",
                onClose: { [weak self] in Task { @MainActor in self?.requestClose() } },
                onFocus: { [weak self] in Task { @MainActor in self?.view.window?.makeKey() } },
                onSetTitle: { [weak self] title in Task { @MainActor in self?.title = title } }
            )
            if let meter = runeView.runtime.surfaceMeter { handle.attachSurfaceMeter(meter) }
            windowHandle = handle
            runeView.surfaceHandle = handle
            runeView.runtime.attachSystemChromeHandle(handle)
            handle.bindExtended { [weak self] request in
                guard case .setSystemChrome(let chrome) = request else { return }
                Task { @MainActor [weak self] in
                    guard let self, self.runeView.runtime.setSystemChrome(chrome) else { return }
                    self.wake()
                }
            }
            if runeView.window != nil { handle.setSurfaceScale(Double(runeView.contentScaleFactor)) }
            onWindow?(handle)
            if runeView.didSignalReady { runeView.firstFrame?() }
        }
        runeView.requestFrame = { [weak self] in self?.wake() }
        runeView.frameFinished = { [weak self] active in self?.scheduleNextFrame(active: active) }
        runeView.stopLink = { [weak self] in
            self?.scheduledWake?.invalidate()
            self?.scheduledWake = nil
            self?.setLinkPaused(true)
        }
        runeView.scheduleLinkWake = { [weak self] attempt, seconds in
            self?.scheduleWake(attempt: attempt, after: seconds)
        }
        runeView.beforeFrame = { [weak self] now in self?.applyAppRequests(at: now) }
        runeView.runtime.waker.setCallback { [weak self] in
            Task { @MainActor in self?.wake() }
        }
        startDisplayLink()
        if observingScene?.activationState == .background {
            runeView.pause()
        } else {
            if !runeView.hostState.foreground { runeView.resume() }
            updateVisibility(true)
        }
        runeView.runtime.dispatchFocus(view.window?.isKeyWindow == true, at: runeView.nowSeconds())
        wake()
    }

    public override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if appeared { startDisplayLink() }
    }

    public override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        appeared = false
        runeView.cancelActiveContact()
        runeView.runtime.dispatchFocus(false, at: runeView.nowSeconds())
        updateVisibility(false)
        observe(nil)
    }

    public override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isMovingFromParent || isBeingDismissed || navigationController?.isBeingDismissed == true {
            runeView.runtime.cancelPreparedText()
        }
    }

    private func requestClose() {
        if runeView.lifecycle.step(runeView.runtime, close: true, quit: false, at: runeView.nowSeconds(),
                                   hide: { [weak self] in self?.runeView.isHidden = true }) {
            dismissHost()
        } else { wake() }
    }

    private func dismissHost() {
        if let navigationController, navigationController.viewControllers.first !== self {
            navigationController.popViewController(animated: true)
        } else if presentingViewController != nil {
            dismiss(animated: true)
        } else if let session = view.window?.windowScene?.session, UIApplication.shared.supportsMultipleScenes {
            UIApplication.shared.requestSceneSessionDestruction(session, options: nil)
        }
    }

    private func applyAppRequests(at now: Double) {
        let requests = appShared?.applyStateUpdates(to: runeView.runtime, at: now)
        #if os(iOS)
        nativeMenu?.update()
        #endif
        let runtime = runeView.runtime
        let focus = runtime.takeFocusWindow()
        if runeView.lifecycle.step(runtime, close: requests?.window == .close,
                                   quit: requests?.quit == true || requests?.relaunch == true, at: now,
                                   hide: { [weak self] in self?.runeView.isHidden = true }) {
            dismissHost()
        } else if requests?.activation == .focus || (focus != nil && focus?.key == runtime.windowKey) {
            view.window?.makeKey()
        }
    }

    private func updateVisibility(_ visible: Bool) {
        if !visible { runeView.runtime.surfaceMeter?.setPacing(.idle) }
        runeView.runtime.setLiveVisible(visible, at: runeView.nowSeconds())
        if !visible { runeView.windowRest.step(.unseen) }
        appShared?.setVisible(visible)
    }

    @objc private func sceneActivated() {
        #if os(iOS)
        nativeMenu?.update(claim: true)
        #endif
        if !runeView.hostState.foreground { runeView.resume() }
        runeView.reports?.host?.reportFocus(true)
        updateVisibility(true)
        runeView.runtime.dispatchFocus(true, at: runeView.nowSeconds())
        wake()
    }

    @objc private func sceneDeactivated() {
        runeView.reports?.host?.reportFocus(false)
        runeView.reports?.clearInput()
        runeView.cancelActiveContact()
        runeView.runtime.dispatchFocus(false, at: runeView.nowSeconds())
        setLinkPaused(true)
        scheduledWake?.invalidate()
        scheduledWake = nil
    }

    @objc private func sceneHidden() {
        runeView.pause()
        runeView.runtime.discardPresentations()
        updateVisibility(false)
        runeView.cancelHardwareKeys()
        runeView.finishTrace(enteringBackground: true)
    }

    private func observe(_ scene: UIWindowScene?) {
        guard scene !== observingScene || (scene == nil && displayLink != nil) else { return }
        let center = NotificationCenter.default
        if let previous = observingScene {
            for name in [UIScene.didActivateNotification, UIScene.willDeactivateNotification, UIScene.didEnterBackgroundNotification] {
                center.removeObserver(self, name: name, object: previous)
            }
        }
        #if !os(visionOS)
        center.removeObserver(self, name: UIScreen.modeDidChangeNotification, object: nil)
        #endif
        setLinkPaused(true)
        displayLink?.invalidate()
        displayLink = nil
        scheduledWake?.invalidate()
        scheduledWake = nil
        observingScene = scene
        if let scene {
            #if !os(visionOS)
            center.addObserver(self, selector: #selector(screenModeChanged(_:)), name: UIScreen.modeDidChangeNotification, object: nil)
            #endif
            center.addObserver(self, selector: #selector(sceneActivated), name: UIScene.didActivateNotification, object: scene)
            center.addObserver(self, selector: #selector(sceneDeactivated), name: UIScene.willDeactivateNotification, object: scene)
            center.addObserver(self, selector: #selector(sceneHidden), name: UIScene.didEnterBackgroundNotification, object: scene)
        }
    }

    private func startDisplayLink() {
        guard appeared else { return }
        let scene = view.window?.windowScene
        observe(scene)
        guard let scene else { return }
        #if !os(visionOS)
        let screen = scene.screen
        if displayLink != nil && linkedScreen === screen { return }
        linkedScreen = screen
        #else
        if displayLink != nil { return }
        #endif
        let paused = scene.activationState != .foregroundActive || (displayLink?.isPaused ?? false)
        if displayLink != nil { setLinkPaused(true) }
        displayLink?.invalidate()
        let selector = #selector(onDisplayLink(_:))
        let bound: CADisplayLink?
        if #available(iOS 27, tvOS 27, macCatalyst 27, visionOS 27, *) {
            bound = scene.displayLink(target: self, selector: selector)
        } else {
            #if os(visionOS)
            bound = nil
            #else
            bound = screen.displayLink(withTarget: self, selector: selector)
            #endif
        }
        let link = bound ?? CADisplayLink(target: self, selector: selector)
        #if !os(visionOS)
        preferMaximumRefreshRate(on: link, screen: screen)
        #endif
        displayLink = link
        link.isPaused = true
        link.add(to: .main, forMode: .common)
        setLinkPaused(paused)
    }

    #if !os(visionOS)
    @objc private func screenModeChanged(_ notification: Notification) {
        guard let screen = notification.object as? UIScreen, screen === linkedScreen, let displayLink else { return }
        preferMaximumRefreshRate(on: displayLink, screen: screen)
    }

    private func preferMaximumRefreshRate(on link: CADisplayLink, screen: UIScreen) {
        let rate = Float(screen.maximumFramesPerSecond)
        if rate > 0 {
            link.preferredFrameRateRange = CAFrameRateRange(minimum: min(30, rate), maximum: rate, preferred: rate)
            framePeriod = 1 / Double(rate)
        }
    }
    #endif

    private func wake() {
        guard runeView.hostState.canDraw, runeView.hostState.link == .running else {
            runeView.wake()
            return
        }
        guard appeared, let scene = view.window?.windowScene, scene.activationState == .foregroundActive else { return }
        startDisplayLink()
        guard let displayLink else { return }
        runeView.frameRequested = true
        scheduledWake?.invalidate()
        scheduledWake = nil
        let wasPaused = displayLink.isPaused
        setLinkPaused(false)
        // Input after a long idle can submit immediately without queuing behind the last drawable.
        let now = CACurrentMediaTime()
        if wasPaused, DisplayLinkPacer.rested(lastPresent: runeView.lastSubmission, lastTarget: lastTarget,
                                               now: now, period: framePeriod) {
            runeView.displayTick(target: nil, refreshHz: 1 / framePeriod)
        }
    }

    private func scheduleNextFrame(active: Bool) {
        guard displayLink != nil else { return }
        scheduledWake?.invalidate()
        scheduledWake = nil
        var delay: Double?
        if !active {
            let now = runeView.elapsed(at: CACurrentMediaTime())
            let runtime = runeView.runtime
            let next = runeView.timeScale > 0
                ? runtime.nextWakeDeadline(after: runtime.currentTime).map { max(0, ($0 - now) / runeView.timeScale) }
                : nil
            delay = runeView.lifecycle.delay(until: next)
        }
        // The machine owns pause and timer decisions. A synchronous wake
        // during render enters its FIFO and cannot replace a newer attempt.
        runeView.stepHost(.frameDone(animating: active, wakeAfterSecs: delay))
    }

    private func scheduleWake(attempt: AttemptToken, after seconds: Double) {
        guard appeared, displayLink != nil else { return }
        scheduledWake?.invalidate()
        let timer = Timer(timeInterval: seconds, target: self, selector: #selector(deadlineReached(_:)),
                          userInfo: attempt, repeats: false)
        scheduledWake = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    @objc private func deadlineReached(_ timer: Timer) {
        guard timer === scheduledWake, let attempt = timer.userInfo as? AttemptToken,
              runeView.hostState.wakeTimer == attempt else { return }
        scheduledWake = nil
        runeView.runtime.surfaceMeter?.noteDeadlineWake()
        runeView.stepHost(.wakeTimer(attempt))
    }

    @objc private func onDisplayLink(_ sender: CADisplayLink) {
        startDisplayLink()
        guard sender === displayLink, !sender.isPaused, observingScene?.activationState == .foregroundActive else { return }
        watchdog.nativeTick()
        let period = sender.targetTimestamp - sender.timestamp
        if period.isFinite && period > 0 { framePeriod = period }
        // `pacing.rs`: prefer targetTimestamp, else timestamp + duration; clamp the lead to
        // 100 ms and keep presentation targets monotonic across pauses and fallback ticks.
        let media = CACurrentMediaTime()
        let resolved = IOSPacing.resolveDisplayLinkTarget(targetTimestamp: sender.targetTimestamp,
                                                          timestamp: sender.timestamp, duration: sender.duration)
        let paced = targetPacer.nextTarget(now: IOSInstant(seconds: media), mediaNow: media, targetTimestamp: resolved)
        lastTarget = paced.fromDisplayLink ? paced.target.seconds : nil
        runeView.displayTick(target: lastTarget, refreshHz: 1 / framePeriod)
    }
}
#endif
