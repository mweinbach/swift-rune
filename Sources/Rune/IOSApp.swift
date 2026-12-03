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
        try install(makeViewController(spec, parsed: parsed))
    }

    @MainActor
    public static func run<State>(_ app: App<State>, parsed: ToolingArgs) throws {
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
        app.fontData = spec.fonts
        app.fontFamilies = spec.families
        app.scenes = spec.scenes
        app.setupHook = spec.setup
        app.pollHook = spec.poll
        app.onKeyHook = spec.onKey
        app.srgbBlendEnabled = spec.srgbBlend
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
            pixelScale: Float(max(1, traits.displayScale)),
            systemDark: parsed.darkOverride ?? app.dark ?? (traits.userInterfaceStyle == .dark),
            reducedMotion: parsed.reducedMotion || UIAccessibility.isReduceMotionEnabled,
            sceneName: parsed.sceneName
        )
        runtime.recordEvents = false
        runtime.urlOpener.headless = false
        _ = runtime.syncHostSystemPreferences(forceReducedMotion: parsed.reducedMotion)
        let controller = try RuneIOSViewController(
            runtime: runtime,
            timeScale: parsed.timeScale,
            respectSystemAppearance: parsed.darkOverride == nil && app.dark == nil,
            backend: parsed.forceCPU ? .software : app.gpuBackendPreference
        )
        controller.configure(app)
        controller.runeView.forcesReducedMotion = parsed.reducedMotion
        #if os(iOS)
        controller.listenForIncomingURLs()
        #endif
        try controller.runeView.configureTrace(parsed)
        return controller
    }
}

/// `UITextPosition` backed by a UTF-16 code unit offset within the focused Rune text field.
public final class RuneTextPosition: UITextPosition {
    public let offset: Int

    public init(offset: Int) {
        self.offset = max(0, offset)
        super.init()
    }
}

/// `UITextRange` backed by a half-open UTF-16 range `[startOffset, endOffset)`.
public final class RuneTextRange: UITextRange {
    public let range: Range<Int>

    public init(range: Range<Int>) {
        let lo = max(0, range.lowerBound)
        let hi = max(lo, range.upperBound)
        self.range = lo..<hi
        super.init()
    }

    public override var isEmpty: Bool { range.isEmpty }
    public override var start: UITextPosition { RuneTextPosition(offset: range.lowerBound) }
    public override var end: UITextPosition { RuneTextPosition(offset: range.upperBound) }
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
    fileprivate let timeScale: Double
    private let respectSystemAppearance: Bool
    private let startTime: TimeInterval
    private var activeContact: (id: UInt64, button: PointerButton?)?
    private(set) var didSignalReady = false
    fileprivate var requestFrame: (() -> Void)?
    fileprivate var frameFinished: ((Bool) -> Void)?
    fileprivate var beforeFrame: ((Double) -> Void)?
    fileprivate var firstFrame: (() -> Void)?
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
        runtime.rest(at: nowSeconds())
        #if canImport(Metal)
        metalRenderer?.giveBackForWindowRest(all: all)
        #endif
    }
    private var textIdleObserver: AppleTextIdleObserver?
    fileprivate var frameRequested = false
    private var editing = false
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
    private var scrollTopSentinel: IOSScrollTopSentinel?
    /// Hardware keyboard routing, key repeat and ⌘ shortcuts (`platform/ios/{keys,presses}.rs`).
    private lazy var pressRouter: IOSPressRouter = {
        let router = IOSPressRouter()
        router.deliver = { [unowned self] effect in
            let now = nowSeconds()
            switch effect {
            case .key(let key, let pressed, let isRepeat):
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
    #endif

    #if canImport(Metal)
    private let metalRenderer: MetalRenderer?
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
        backend: GpuBackend = .auto
    ) throws {
        self.runtime = runtime
        self.timeScale = timeScale
        self.respectSystemAppearance = respectSystemAppearance
        self.startTime = CACurrentMediaTime()
        #if canImport(Metal)
        try GpuBackendPolicy.checkWindowBackend(backend)
        if GpuBackendPolicy.windowBackend(backend) == .software {
            metalRenderer = nil
        } else {
            GpuEvents.starting()
            do {
                metalRenderer = try MetalRenderer()
            } catch MetalRenderer.RendererError.metalUnavailable {
                guard GpuBackendPolicy.defaulted(env: ProcessInfo.processInfo.environment["RUNE_GPU_BACKEND"],
                                                chosen: backend) else {
                    throw MetalRenderer.RendererError.metalUnavailable
                }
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
            metalLayer.pixelFormat = runtime.srgbBlend ? .bgra8Unorm : .bgra8Unorm_srgb
            // Backdrop and custom compositor passes sample the drawable texture.
            metalLayer.framebufferOnly = false
            DisplayGpuAdapter(backend: .metal, device: gpu.device.name).reportIfRequested()
            metalLayer.contentsScale = CGFloat(runtime.pixelScale)
        } else {
            let content = CALayer()
            content.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
            layer.addSublayer(content)
            cpuContent = content
            if ProcessInfo.processInfo.environment["RUNE_GPU_INFO"] == "1" {
                FileHandle.standardError.write(Data("Rune renderer: RuneRef CPU\n".utf8))
            }
        }
        #endif

        #if !os(tvOS)
        let hover = UIHoverGestureRecognizer(target: self, action: #selector(handleHover(_:)))
        addGestureRecognizer(hover)
        #endif

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        #if !os(tvOS)
        // Direct and Pencil contacts belong to Runtime.touch, including when another finger lands.
        pan.allowedTouchTypes = []
        pan.allowedScrollTypesMask = .all
        #endif
        addGestureRecognizer(pan)

        if #available(iOS 17.0, *) {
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
        #endif
        registerLifecycleObservers()
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    isolated deinit {
        lifetime.markDeallocating()
        cancelHardwareKeys()
        stepHost(.destroy)
        #if os(iOS)
        documentPicker.shutdown()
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
        hostPump.dispatch(event) { ev in
            if ev == .destroy {
                // Detach observers and the sentinel before teardown effects can re-enter.
                removeLifecycleObservers()
            }
            let effects = IOSHostMachine.step(&hostState, ev)
            applyHost(effects)
        }
    }

    private func applyHost(_ effects: [IOSHostEffect]) {
        guard !effects.isEmpty else { return }
        var redraw = false
        let now = nowSeconds()
        for effect in effects {
            switch effect {
            case .attachSurface, .resizeSurface, .setSafeArea, .setKeyboardInset:
                // `layoutSubviews` / `updateSafeArea` own the Metal layer and inset merging.
                break
            case .detachSurface:
                // `DetachSurface` drops haptics queued for a surface that is gone.
                _ = runtime.takeHaptics()
            case .setVisible, .setActive:
                // Scene notifications in `RuneIOSViewController` own visibility and focus.
                break
            case .setDark(let dark):
                if respectSystemAppearance, runtime.systemDark != dark {
                    runtime.systemDark = dark
                    redraw = true
                }
            case .setAccent(let accent):
                runtime.setSystemAccent(accent)
                redraw = true
            case .setReduceMotion(let reduced):
                runtime.setSystemReducedMotion(reduced || forcesReducedMotion)
                redraw = true
            case .setTextScale(let scale):
                runtime.setSystemTextScale(scale)
                redraw = true
            case .trimMemory(let all, let memoryWarning):
                if trimMemory(all: all, memoryWarning: memoryWarning) { redraw = true }
            case .scrollToTop:
                let moved = runtime.hostInput(.wheel) { runtime.scrollToTop() }
                if moved { redraw = true }
            case .willTerminate:
                _ = runtime.dispatchClose(at: now)
                runtime.dispatchQuit(at: now)
                finishTrace(enteringBackground: true)
            case .touch(let id, let phase, _, _, _):
                if phase == .cancelled, activeContact?.id == id { cancelActiveContact() }
            case .keysLost:
                cancelHardwareKeys()
            case .startDisplayLink, .scheduleWakeAfter:
                redraw = true
            case .stopDisplayLink, .drawFrame:
                break
            case .shutdown:
                #if os(iOS)
                scrollTopSentinel?.teardown()
                scrollTopSentinel = nil
                #endif
            }
        }
        if redraw, lifetime.isWakeAlive, hostState.canDraw { invalidateFrame() }
    }

    /// `driver.rs::trim_memory`: background trims through the window-rest machine; a memory
    /// warning trims Rune's caches and GPU scratch at once, then runs `onRest` and
    /// `onMemoryWarning`. Returns whether visible state went stale.
    private func trimMemory(all: Bool, memoryWarning: Bool) -> Bool {
        guard memoryWarning else {
            windowRest.step(.unseen)
            return false
        }
        let now = nowSeconds()
        runtime.rest(at: now)
        #if canImport(Metal)
        metalRenderer?.giveBackForWindowRest(all: all)
        #endif
        if let onMemoryWarning { _ = runtime.updateIf(at: now, onMemoryWarning) }
        return runtime.isStale
    }

    private func registerLifecycleObservers() {
        let center = NotificationCenter.default
        for (name, kind) in IOSLifecycle.observedNotifications {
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
        case .willResignActive: stepHost(.resignActive)
        case .didBecomeActive:
            syncSystemPreferences()
            stepHost(.becomeActive)
        case .didEnterBackground:
            cancelActiveContact()
            cancelHardwareKeys()
            stepHost(.backgrounded)
        case .willEnterForeground:
            syncSystemPreferences()
            stepHost(.foregrounded)
        case .willTerminate: stepHost(.willTerminate)
        case .didReceiveMemoryWarning: stepHost(.memoryWarning)
        case .reduceMotionChanged: stepHost(.reduceMotionChanged(UIAccessibility.isReduceMotionEnabled))
        case .contentSizeCategoryChanged: stepHost(.textScaleChanged(readTextScale()))
        }
    }

    /// `view/lifecycle.rs::sync_system_preferences`: Reduce Motion, Dynamic Type and tint.
    private func syncSystemPreferences() {
        stepHost(.reduceMotionChanged(UIAccessibility.isReduceMotionEnabled))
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
        if window == nil {
            finishTrace()
            textIdleObserver = nil
            windowRest.step(.unseen)
            cancelHardwareKeys()
            stepHost(.windowDetached)
        } else {
            // Preferences persist before attach so the attach replays the live values.
            syncSystemPreferences()
            let insets = safeAreaInsets
            stepHost(.windowAttached(
                viewport: SIMD2(Float(bounds.width), Float(bounds.height)),
                scale: Float(traitCollection.displayScale),
                dark: traitCollection.userInterfaceStyle == .dark,
                safeArea: IOSInsets.uiEdgeInsetsToSafeArea(top: Float(insets.top), left: Float(insets.left),
                                                           bottom: Float(insets.bottom), right: Float(insets.right))
            ))
        }
    }

    public var hasText: Bool {
        guard let snap = IOSTextInputBridge.snapshot(of: runtime) else { return runtime.hasImeTarget }
        return snap.isSecure ? true : snap.utf16Length > 0
    }
    public var isSecureTextEntry = false

    /// Views embedded without a RuneIOSViewController still draw in response to input.
    private func invalidateFrame() {
        if let requestFrame { requestFrame() } else { renderTick() }
    }

    public func insertText(_ text: String) {
        let now = nowSeconds()
        inputDelegate?.textWillChange(self)
        runtime.hostInput(.keyPress) {
            if !runtime.hasSecureFocus && runtime.hasImeTarget && text != "\n" && text != "\r" && text != "\t" {
                if !runtime.dispatchImeEvent(.commit(text), at: now) {
                    for scalar in text {
                        _ = runtime.keyDown(KeyEvent(key: .text(String(scalar))), at: now)
                    }
                }
            } else {
                for scalar in text {
                    let key: Key = (scalar == "\n" || scalar == "\r") ? .enter : (scalar == "\t" ? .tab : .text(String(scalar)))
                    _ = runtime.keyDown(KeyEvent(key: key), at: now)
                }
            }
        }
        inputDelegate?.textDidChange(self)
        invalidateFrame()
    }

    public func deleteBackward() {
        inputDelegate?.textWillChange(self)
        _ = runtime.hostInput(.keyPress) { runtime.keyDown(KeyEvent(key: .backspace), at: nowSeconds()) }
        inputDelegate?.textDidChange(self)
        invalidateFrame()
    }

    // MARK: - VoiceOver view gestures (upstream f64ce275d `platform/ios/accessibility.rs`)

    /// Two-finger Z scrub: Escape goes to Rune; an open modal always consumes the gesture.
    public override func accessibilityPerformEscape() -> Bool {
        let handled = runtime.iosAccessibilityPerformEscape { [self] in
            runtime.keyDown(KeyEvent(key: .escape), at: nowSeconds())
        }
        if handled { invalidateFrame() }
        return handled
    }

    /// Three-finger swipe: pages the scroll container of the VoiceOver-focused element.
    public override func accessibilityScroll(_ direction: UIAccessibilityScrollDirection) -> Bool {
        let focused = (UIAccessibility.focusedElement(using: .notificationVoiceOver) as? RuneUIAccessibilityElement)?.nodeId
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
        let target = pos.offset + offset
        guard target >= 0 && target <= len else { return nil }
        return RuneTextPosition(offset: target)
    }

    public func position(from position: UITextPosition, in direction: UITextLayoutDirection, offset: Int) -> UITextPosition? {
        switch direction {
        case .left, .up: return self.position(from: position, offset: -offset)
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
        let rects = IOSTextInputBridge.selectionRects(in: runtime, forUTF16Range: runeRange.range)
        guard let first = rects.first else { return .zero }
        return CGRect(x: CGFloat(first.x), y: CGFloat(first.y), width: CGFloat(first.width), height: CGFloat(first.height))
    }

    public func caretRect(for position: UITextPosition) -> CGRect {
        let offset = (position as? RuneTextPosition)?.offset ?? 0
        let r = IOSTextInputBridge.caretRect(in: runtime, atUTF16Offset: offset)
        return CGRect(x: CGFloat(r.x), y: CGFloat(r.y), width: CGFloat(r.width), height: CGFloat(r.height))
    }

    public func selectionRects(for range: UITextRange) -> [UITextSelectionRect] {
        guard let runeRange = range as? RuneTextRange else { return [] }
        let rects = IOSTextInputBridge.selectionRects(in: runtime, forUTF16Range: runeRange.range)
        return rects.enumerated().map { index, r in
            RuneTextSelectionRect(
                rect: CGRect(x: CGFloat(r.x), y: CGFloat(r.y), width: CGFloat(r.width), height: CGFloat(r.height)),
                containsStart: index == 0,
                containsEnd: index == rects.count - 1
            )
        }
    }

    public func closestPosition(to point: CGPoint) -> UITextPosition? {
        let offset = IOSTextInputBridge.closestUTF16Offset(in: runtime, to: Vec2(Float(point.x), Float(point.y)))
        return RuneTextPosition(offset: offset)
    }

    public func closestPosition(to point: CGPoint, within range: UITextRange) -> UITextPosition? {
        let raw = IOSTextInputBridge.closestUTF16Offset(in: runtime, to: Vec2(Float(point.x), Float(point.y)))
        guard let runeRange = range as? RuneTextRange else { return RuneTextPosition(offset: raw) }
        return RuneTextPosition(offset: min(max(raw, runeRange.range.lowerBound), runeRange.range.upperBound))
    }

    public func characterRange(at point: CGPoint) -> UITextRange? {
        let offset = IOSTextInputBridge.closestUTF16Offset(in: runtime, to: Vec2(Float(point.x), Float(point.y)))
        let len = IOSTextInputBridge.snapshot(of: runtime)?.utf16Length ?? 0
        let end = min(offset + 1, len)
        return RuneTextRange(range: offset..<end)
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        let scale = Float(max(1.0, traitCollection.displayScale))
        let size = Vec2(Float(bounds.width), Float(bounds.height))
        #if os(iOS)
        scrollTopSentinel?.syncWidth(size.x)
        #endif
        stepHost(.layoutChanged(viewport: SIMD2(size.x, size.y), scale: scale))
        if size.x > 0 && size.y > 0 {
            updateSafeArea()
            runtime.stepViewport(size, pixelScale: scale)
            cpuContent?.frame = bounds
            contentScaleFactor = CGFloat(scale)
            #if canImport(Metal) && canImport(QuartzCore)
            if let metalLayer = self.layer as? CAMetalLayer {
                metalLayer.contentsScale = CGFloat(scale)
                metalLayer.drawableSize = CGSize(
                    width: CGFloat(size.x * scale),
                    height: CGFloat(size.y * scale)
                )
            }
            #endif
            invalidateFrame()
        }
    }

    private func updateSafeArea() {
        let insets = safeAreaInsets
        var bottom = insets.bottom
        var keyboardInset: CGFloat = 0
        #if os(iOS)
        // The default guide tracks a docked keyboard and returns to the bottom safe area when hidden.
        let keyboard = keyboardLayoutGuide.layoutFrame
        if !keyboard.isEmpty, bounds.intersects(keyboard) {
            let overlap = max(0, bounds.maxY - max(bounds.minY, keyboard.minY))
            keyboardInset = overlap
            bottom = max(bottom, overlap)
        }
        #endif
        let prevKeyboard = runtime.keyboardInset()
        runtime.setKeyboardInset(Float(keyboardInset))
        let safeChanged = runtime.setSafeAreaInsets(SIMD4(Float(insets.top), Float(insets.right), Float(bottom), Float(insets.left)))
        if safeChanged || abs(prevKeyboard - runtime.keyboardInset()) > 0.5 {
            invalidateFrame()
        }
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
        renderTick(target: nil, refreshHz: nil)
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

    fileprivate func renderTick(target: CFTimeInterval?, refreshHz: Double?) {
        guard window != nil, bounds.width > 0, bounds.height > 0 else { return }
        if let refreshHz, refreshHz.isFinite, refreshHz > 0 { observedRefreshHz = refreshHz }
        guard !rendering else { frameRequested = true; return }
        rendering = true
        defer { rendering = false }
        frameRequested = false
        _ = MainQueueDispatcher.shared.drain()
        let start = CACurrentMediaTime()
        nativeTrace?.begin(runtime, now: start, refreshHz: refreshHz ?? screenRefreshHz)
        var tracedDrawable: UInt64?
        let t = max(previousFrameTime ?? 0, elapsed(at: max(start, target ?? start)))
        beforeFrame?(t)
        let dt = Float(max(0, t - (previousFrameTime ?? t)))
        let needsFrameReport = reports?.onFrameEncoded != nil || reports?.onFrameDrawn != nil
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
            let format: MTLPixelFormat = runtime.srgbBlend ? .bgra8Unorm : .bgra8Unorm_srgb
            if metalLayer.pixelFormat != format { metalLayer.pixelFormat = format }
            let acquiredDrawable = metalLayer.nextDrawable()
            guard let drawable = acquiredDrawable, let commands = gpu.commandQueue.makeCommandBuffer() else {
                reports?.skipped()
                if acquiredDrawable == nil { runtime.surfaceMeter?.failed(.timeout) }
                frameFinished?(true)
                return
            }
            let frame = gpu.frame(runtime, at: t)
            updateEnd = CACurrentMediaTime()
            primitives = frame.instances.count
            glyphs = !needsFrameReport ? 0 : frame.instances.reduce(0) { $0 + ($1.params.y == KIND_GLYPH ? 1 : 0) }
            do {
                if let compositor {
                    draws = try gpu.encodeCompositor(compositor, frame: frame, into: drawable.texture,
                                                     commandBuffer: commands, runtime: runtime, dt: dt,
                                                     updateMilliseconds: (updateEnd - start) * 1000)
                } else {
                    try gpu.encodeUI(frame: frame, into: drawable.texture, commandBuffer: commands).get()
                }
            } catch {
                RuneStandardIO.error("Could not present Rune frame: \(error)\n")
                reports?.skipped()
                frameFinished?(runtime.isAnimating)
                return
            }
            gpu.renderEngine.gpuLoss.attach(to: commands)
            #if !targetEnvironment(simulator)
            tracedDrawable = nativeTrace?.track(drawable)
            #endif
            commands.present(drawable)
            commands.commit()
            submitted = CACurrentMediaTime()
            GpuEvents.presented()
        } else {
            let scene = runtime.frame(at: t)
            updateEnd = CACurrentMediaTime()
            guard let surfaces = try? NativeSurfaceReference.capture(runtime.surfaces, srgbBlend: scene.srgbBlend),
                  let frame = try? RuneRef.render(scene, surfaces: surfaces), let image = makeCGImage(from: frame) else {
                reports?.skipped()
                frameFinished?(false)
                return
            }
            (cpuContent ?? layer).contents = image
            submitted = CACurrentMediaTime()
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
        lastSubmission = submitted
        previousFrameTime = t
        // Scrolling and animated layout can move an accessible control without a new view commit.
        accessibilityCommit = nil
        if voiceOverFocusCommit != runtime.commitCount, window?.isKeyWindow == true, UIAccessibility.isVoiceOverRunning {
            voiceOverFocusCommit = runtime.commitCount
            refreshAccessibilityElements()
            let focus = accessibleElements.values.first(where: \.isRuneFocused)
            if let focus, focus !== lastVoiceOverFocus {
                UIAccessibility.post(notification: .layoutChanged, argument: focus)
            }
            lastVoiceOverFocus = focus
        }
        let wantsKeyboard = runtime.hasImeTarget || runtime.hasSecureFocus
        if isSecureTextEntry != runtime.hasSecureFocus {
            isSecureTextEntry = runtime.hasSecureFocus
            if isFirstResponder { reloadInputViews() }
        }
        if editing != wantsKeyboard {
            editing = wantsKeyboard
            if editing { becomeFirstResponder() } else { resignFirstResponder() }
        }
        let announcement = runtime.a11yAnnouncement
        if announcement.count != announcementCount {
            announcementCount = announcement.count
            UIAccessibility.post(notification: .announcement, argument: announcement.text)
        }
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
        for request in runtime.takeOpenUrlThen() {
            _ = runtime.resolveOpenUrlThen(request.id, result: IOSLinks.openURL(request.url), at: nowSeconds())
        }
        // `view.rs` file-dialog pump: present the next queued picker over this view.
        documentPicker.pump(runtime, from: self) { [weak self] in self?.invalidateFrame() }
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

    public override var accessibilityElements: [Any]? {
        get {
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
        (hostTime - startTime) * timeScale
    }

    fileprivate func nowSeconds() -> Double {
        max(previousFrameTime ?? 0, elapsed(at: CACurrentMediaTime()))
    }

    private func point(for touch: UITouch) -> Vec2 {
        let p = touch.location(in: self)
        return Vec2(Float(p.x), Float(p.y))
    }

    public override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard activeContact == nil, let touch = touches.min(by: { $0.timestamp < $1.timestamp }) else { return }
        deliver(touch, phase: .started, event: event)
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
        guard let activeContact, let touch = touches.first(where: { Self.contactID($0) == activeContact.id }) else { return }
        deliver(touch, phase: phase, event: event)
    }

    private static func contactID(_ touch: UITouch) -> UInt64 {
        UInt64(UInt(bitPattern: ObjectIdentifier(touch)))
    }

    private func deliver(_ touch: UITouch, phase: TouchPhase, event: UIEvent?) {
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
        let eventTime = (arrived - startTime) * timeScale
        deliverContact(id: Self.contactID(touch), phase: phase, at: point(for: touch), button: button,
                       eventTimestamp: touch.timestamp, time: eventTime)
        invalidateFrame()
    }

    /// Delivers the first contact until its matching release. Indirect pointer buttons use mouse capture.
    internal func deliverContact(id: UInt64, phase: TouchPhase, at point: Vec2, button: PointerButton? = nil,
                                 eventTimestamp: Double?, time: Double) {
        if phase == .started {
            guard activeContact == nil else { return }
            activeContact = (id, button)
        }
        guard let contact = activeContact, contact.id == id else { return }
        if phase == .ended || phase == .cancelled { activeContact = nil }
        runtime.hostInput(.pointer, eventTimestamp: eventTimestamp) {
            if let button = contact.button {
                switch phase {
                case .started:
                    runtime.pointerMove(to: point, at: time)
                    runtime.buttonDown(at: point, button: button, at: time)
                case .moved: runtime.pointerMove(to: point, at: time)
                case .ended: runtime.buttonUp(at: point, button: button, at: time)
                case .cancelled: runtime.cancelPointer(at: time)
                }
            } else {
                runtime.touch(id: id, phase: phase, at: point, time: time, holdClock: nowSeconds())
            }
        }
    }

    fileprivate func cancelActiveContact() {
        guard let contact = activeContact else { return }
        deliverContact(id: contact.id, phase: .cancelled, at: .zero, eventTimestamp: nil, time: nowSeconds())
    }

    #if !os(tvOS)
    @objc private func handleHover(_ recognizer: UIHoverGestureRecognizer) {
        guard !runtime.touching() else { return }
        let p = recognizer.location(in: self)
        let pos = Vec2(Float(p.x), Float(p.y))
        runtime.hostInput(.pointer) {
            switch recognizer.state {
            case .began, .changed:
                runtime.pointerMove(to: pos, mods: .none, at: nowSeconds())
            case .ended, .cancelled:
                runtime.pointerExit(at: nowSeconds())
            default:
                break
            }
        }
        invalidateFrame()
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
        runtime.hostInput(.wheel) {
            runtime.wheelEvent(WheelEvent(dx: Float(delta.x), dy: Float(delta.y), phase: phase,
                                          x: Float(p.x), y: Float(p.y)), now: nowSeconds())
        }
        invalidateFrame()
    }

    private func unhandledPresses(_ presses: Set<UIPress>, began: Bool, event: UIPressesEvent?,
                                  remoteOnly: Bool = false) -> Set<UIPress> {
        var unhandled = presses
        let now = nowSeconds()
        for press in presses {
            // Keyboard presses already went through `IOSPressRouter` on iOS.
            if remoteOnly && press.key != nil { continue }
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
        #if os(iOS)
        let remaining = unhandledPresses(pressRouter.route(presses, phase: .began), began: true, event: event, remoteOnly: true)
        #else
        let remaining = unhandledPresses(presses, began: true, event: event)
        #endif
        if !remaining.isEmpty { super.pressesBegan(remaining, with: event) }
    }

    public override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        #if os(iOS)
        let remaining = unhandledPresses(pressRouter.route(presses, phase: .ended), began: false, event: event, remoteOnly: true)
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
        let remaining = unhandledPresses(pressRouter.route(presses, phase: .cancelled), began: false, event: event, remoteOnly: true)
        if !remaining.isEmpty { super.pressesCancelled(remaining, with: event) }
    }

    // MARK: - Edit actions (`platform/ios/edit_actions.rs`)

    public override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if let edit = IOSEditAction.from(action) { return IOSEditActions.canPerform(edit, in: runtime) }
        return super.canPerformAction(action, withSender: sender)
    }

    public override func copy(_ sender: Any?) { performEdit(.copy) }
    public override func cut(_ sender: Any?) { performEdit(.cut) }
    public override func paste(_ sender: Any?) { performEdit(.paste) }
    public override func selectAll(_ sender: Any?) { performEdit(.selectAll) }

    private func performEdit(_ action: IOSEditAction) {
        let handled = runtime.hostInput(.keyPress) { IOSEditActions.perform(action, in: runtime, at: nowSeconds()) }
        if handled { invalidateFrame() }
    }
    #endif

    private static func remoteKey(_ type: UIPress.PressType) -> Key? {
        switch type {
        case .upArrow: return .arrowUp
        case .downArrow: return .arrowDown
        case .leftArrow: return .arrowLeft
        case .rightArrow: return .arrowRight
        case .select: return .enter
        case .menu: return .escape
        default: return nil
        }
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
        backend: GpuBackend = .auto
    ) throws {
        self.runeView = try RuneIOSView(
            frame: .zero,
            runtime: runtime,
            timeScale: timeScale,
            respectSystemAppearance: respectSystemAppearance,
            backend: backend
        )
        super.init(nibName: nil, bundle: nil)
        self.title = runtime.windowTitle
        watchdog.onFallbackTick = { [weak self] in self?.fallbackTick() }
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    public override func loadView() {
        self.view = runeView
    }

    public override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        runeView.receiveMemoryWarning()
    }

    isolated deinit {
        watchdog.invalidate()
    }

    #if os(iOS)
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
        runeView.renderTick(target: nil, refreshHz: 1 / framePeriod)
    }

    private var scheduledWake: Timer?
    private var appShared: AppShared<State>?
    private var onWindow: ((WindowHandle) -> Void)?
    private var windowHandle: WindowHandle?
    private weak var observingScene: UIWindowScene?
    private var appeared = false

    fileprivate func configure(_ app: App<State>) {
        appShared = app.sharedHandle.shared
        onWindow = app.onWindowHook
        runeView.compositor = app.compositorValue
        // App.onMemoryWarning (e130c780c): runs after the memory-warning cache trim.
        onMemoryWarning = app.onMemoryWarningHook
        if app.onFrameEncodedHook != nil || app.onFrameDrawnHook != nil || app.onFrameInspectHook != nil {
            runeView.reports = FrameReports(onFrameEncoded: app.onFrameEncodedHook,
                                           onFrameDrawn: app.onFrameDrawnHook, onInspectDrawn: app.onFrameInspectHook)
        }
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
            onWindow?(handle)
            if runeView.didSignalReady { runeView.firstFrame?() }
        }
        runeView.requestFrame = { [weak self] in self?.wake() }
        runeView.frameFinished = { [weak self] active in self?.scheduleNextFrame(active: active) }
        runeView.beforeFrame = { [weak self] now in self?.applyAppRequests(at: now) }
        runeView.runtime.waker.setCallback { [weak self] in
            Task { @MainActor in self?.wake() }
        }
        startDisplayLink()
        updateVisibility(observingScene?.activationState != .background)
        runeView.runtime.dispatchFocus(view.window?.isKeyWindow == true, at: runeView.nowSeconds())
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
        guard runeView.runtime.dispatchClose(at: runeView.nowSeconds()) else { return }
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
        if requests?.window == .close || runeView.runtime.closeWindowRequested {
            runeView.runtime.clearShellRequests()
            requestClose()
        } else if requests?.activation == .focus {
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
        updateVisibility(true)
        runeView.runtime.dispatchFocus(true, at: runeView.nowSeconds())
        wake()
    }

    @objc private func sceneDeactivated() {
        runeView.cancelActiveContact()
        runeView.runtime.dispatchFocus(false, at: runeView.nowSeconds())
        setLinkPaused(true)
        scheduledWake?.invalidate()
        scheduledWake = nil
    }

    @objc private func sceneHidden() {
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
            runeView.renderTick(target: nil, refreshHz: 1 / framePeriod)
        }
    }

    private func scheduleNextFrame(active: Bool) {
        guard displayLink != nil else { return }
        scheduledWake?.invalidate()
        scheduledWake = nil
        setLinkPaused(!active)
        guard !active, runeView.timeScale > 0 else { return }
        let now = runeView.elapsed(at: CACurrentMediaTime())
        let runtime = runeView.runtime
        guard let due = runtime.nextWakeDeadline(after: runtime.currentTime) else { return }
        let delay = max(0, (due - now) / runeView.timeScale)
        let timer = Timer(timeInterval: delay, target: self, selector: #selector(deadlineReached), userInfo: nil, repeats: false)
        scheduledWake = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    @objc private func deadlineReached() {
        runeView.runtime.surfaceMeter?.noteDeadlineWake()
        wake()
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
        runeView.renderTick(target: lastTarget, refreshHz: 1 / framePeriod)
    }
}
#endif
