import Foundation

#if canImport(CRuneGL)
/// Each Android page owns its paint caches. Changing pages can leave the same
/// EGL surface attached, but no pixels in that surface belong to the new page.
extension AndroidTypedPage {
    @MainActor
    func render(on renderer: PortableGLRenderer, at time: Double,
                admission: AndroidFrameAdmission = .init(), displayHz: () -> Float = { 0 }) throws -> Bool {
        guard let runtime = underlyingRuntime else { return false }
        if runtime.takeReleaseDamageCopy() {
            renderer.forgetFrameDamage()
            renderer.releaseDamageCopy()
        }
        try admission.render(on: renderer, runtime: runtime, compositor: pageCompositor, at: time, displayHz: displayHz)
        let delivered = !admission.skipped && runtime.serviceGpuResources(renderer, at: time)
        if !admission.skipped { notifyReadyAfterDraw() }
        return delivered || runtime.hasCaptureAnswers || runtime.embeddedFrameNeedsTick ||
            pageCompositor?.isAnimating == true || runtime.poll != nil
    }
}
#endif

#if os(Android)
import CRuneAndroid

@MainActor
private protocol AndroidDrawableSource {
    func makeDrawingTarget(_ channel: AndroidSemanticChannel) -> (any AndroidPageDrawing)?
}

@MainActor
private protocol AndroidPageDrawing: AnyObject {
    var page: any AndroidPage { get }
    var renderer: PortableGLRenderer? { get set }
    var admission: AndroidFrameAdmission? { get }
    func finishPresentation()
    func activate()
    func deactivate()
    func draw(activity: UnsafeMutableRawPointer, time: Double, timeScale: Double) throws -> Double
    func releaseGPU(contextCurrent: Bool)
    func textIdle(_ run: Bool) -> Bool
    func suspendInput(at time: Double)
    func focus(_ value: Bool)
    func visible(_ value: Bool)
    func motion(_ event: AndroidMotionEvent, at time: Double)
    func key(_ event: AndroidKeyEvent, delivery: AndroidHardwareKeyboard.Delivery, at time: Double) -> Bool
}

extension AndroidTypedPage: AndroidDrawableSource {
    fileprivate func makeDrawingTarget(_ channel: AndroidSemanticChannel) -> (any AndroidPageDrawing)? {
        guard let runtime = underlyingRuntime else { return nil }
        return AndroidPageTarget(page: self, runtime: runtime, channel: channel)
    }
}

@MainActor
private final class AndroidPageTarget<State>: AndroidPageDrawing {
    private let typed: AndroidTypedPage<State>
    private let runtime: Runtime<State>
    private let channel: AndroidSemanticChannel
    private var semantics: AndroidSemanticBridge<State>?
    private var heldFingers: Set<UInt64> = []
    private var heldMouseButtons: Int32 = 0
    private var lastMods = Mods.none
    private var keyboardVisible: Bool?
    var page: any AndroidPage { typed }
    var renderer: PortableGLRenderer? {
        didSet {
            // Prewarmed contexts enter through the same assignment as cold ones.
            if let renderer { runtime.installGpuTier(renderer.adapter) }
            else {
                runtime.setRenderTier(nil)
                runtime.resetShaderStatuses()
            }
        }
    }

    init(page: AndroidTypedPage<State>, runtime: Runtime<State>, channel: AndroidSemanticChannel) {
        self.typed = page
        self.runtime = runtime
        self.channel = channel
        if page.key != "main" {
            HeadlessRunner.registerFonts(page.pageFonts)
            runtime.enableAsyncSystemFallbacks()
            runtime.urlOpener.headless = false
            if runtime.boundClipboard == nil { runtime.useClipboard(.shared) }
            runtime.watchClipboardChanges(shared: page.pageShared)
        }
    }

    func activate() {
        keyboardVisible = nil
        // A retained page can resume without assigning a new renderer.
        // Reapply its adapter policy before the first redraw on this surface.
        if let renderer { runtime.installGpuTier(renderer.adapter) }
        let bridge = AndroidSemanticBridge(channel: channel, runtime: runtime, shared: typed.pageShared)
        semantics = bridge
        let env = channel.pages?.env
        bridge.setSelectionExposure(focused: env?.hostFocused, visible: env?.hostVisible, attached: false)
    }

    func deactivate() {
        suspendInput(at: runtime.currentTime)
        semantics?.deactivate()
        semantics = nil
    }

    func releaseGPU(contextCurrent: Bool) {
        semantics?.suspendWork()
        semantics?.setSelectionExposure(attached: false)
        runtime.setGpuResourcesHosted(false)
        if contextCurrent { renderer?.close() } else { renderer?.abandon() }
        renderer = nil
    }

    func textIdle(_ run: Bool) -> Bool {
        guard !runtime.hasPendingCommit else { return false }
        return run ? runtime.textIdleTurn() : runtime.textIdleOwed
    }

    func visible(_ value: Bool) {
        if !value { semantics?.suspendWork() }
        semantics?.setSelectionExposure(visible: value)
    }

    func focus(_ value: Bool) {
        if !value { semantics?.suspendWork() }
        semantics?.setSelectionExposure(focused: value)
    }

    var admission: AndroidFrameAdmission? { semantics?.admission }

    func finishPresentation() {
        admission?.swapped()
        guard runtime.companions.coldTrim else { return }
        runtime.finishEmbeddedColdTrim {
            if let renderer { runtime.trimEmbeddedSpareLayers(renderer) }
        }
    }

    func draw(activity: UnsafeMutableRawPointer, time: Double, timeScale: Double) throws -> Double {
        guard let semantics else { return -1 }
        if renderer == nil {
            renderer = try PortableGLRenderer.forSurface(resolve: rune_android_resolve, isGLES: true, bundledShaderAssets: true) { name in
                guard let bytes = rune_android_read_shader(activity, name) else { throw AndroidHostError.missingShader(name) }
                defer { rune_android_free_string(bytes) }
                return String(cString: bytes)
            }
        }
        guard let renderer else { throw PortableGLRenderer.RenderError("Rune GLES renderer is unavailable") }
        runtime.setGpuResourcesHosted(true)
        let animating = try typed.render(on: renderer, at: time, admission: semantics.admission) { semantics.displayHz }
        semantics.playHaptics(runtime.takeHaptics())
        androidOpenLinks(runtime, activity: activity)
        semantics.setSelectionExposure(attached: true)
        // The native field consumes IME reset and field-tap once. Sampling
        // the stack's portable editor here would clear both before publishing.
        semantics.refresh()
        if !semantics.isAttached {
            let wanted = AndroidEditor.activeConfig(for: runtime) != nil
            if wanted != keyboardVisible {
                rune_android_keyboard(activity, wanted ? 1 : 0)
                keyboardVisible = wanted
            }
        }
        if animating || runtime.hasPendingCommit { return 0 }
        let next = timeScale > 0 ? runtime.nextWakeDeadline(after: time).map { max(0, ($0 - time) / timeScale) } : nil
        return semantics.delayWithSelection(next ?? -1)
    }

    func motion(_ event: AndroidMotionEvent, at time: Double) {
        let now = ProcessInfo.processInfo.systemUptime
        let active = runtime.touchGestureActive
        if event.action == .down || event.action == .scroll { admission?.performance.gestureWake(at: now) }
        defer {
            if !active, event.pointerKind == .touch, runtime.touchGestureActive {
                admission?.performance.gestureStart(at: now)
            }
        }
        if event.pointerKind == .touch {
            let finger = UInt64(UInt32(bitPattern: event.pointerId))
            if event.action == .down { heldFingers.insert(finger) }
            if event.action == .up || event.action == .cancel { heldFingers.remove(finger) }
        }
        if let edges = AndroidMotionTranslator.edges(event, held: &heldMouseButtons) {
            for edge in edges { AndroidMotionTranslator.dispatch(edge, to: runtime, density: runtime.pixelScale, at: time) }
        } else {
            AndroidMotionTranslator.dispatch(event, to: runtime, density: runtime.pixelScale, at: time)
        }
    }

    func key(_ event: AndroidKeyEvent, delivery: AndroidHardwareKeyboard.Delivery, at time: Double) -> Bool {
        if event.mods != lastMods {
            lastMods = event.mods
            runtime.dispatchModifiers(lastMods, at: time)
        }
        return delivery.send(event, to: runtime, at: time)
    }

    func suspendInput(at time: Double) {
        semantics?.suspendWork()
        if lastMods != .none { runtime.dispatchModifiers(.none, at: time) }
        lastMods = .none
        for finger in heldFingers {
            runtime.touch(id: finger, phase: .cancelled, at: .zero, time: time)
        }
        heldFingers.removeAll()
        heldMouseButtons = 0
        runtime.cancelPointer(at: time)
    }
}

/// The activity has one View and EGL surface. Window requests, editor
/// callbacks and Android Back must all see the same front page.
@MainActor
final class AndroidActivityFrames {
    private let media = AndroidMediaHost()
    private var attachedActivity: UnsafeMutableRawPointer?
    var activity: UnsafeMutableRawPointer {
        guard let attachedActivity else { preconditionFailure("No Activity attached") }
        return attachedActivity
    }
    private let wake: Waker
    private let pages: AndroidPageStack
    private let inspectEndpoint: String?
    private var inspectionConfigured = false
    private var inspector: MobileInspectionController?
    private var channel: AndroidSemanticChannel
    private var prewarm: AndroidRendererPrewarm?
    private let makePrewarm: (UnsafeMutableRawPointer) -> AndroidRendererPrewarm
    private var preparedRenderer: PortableGLRenderer?
    private var targets: [ObjectIdentifier: any AndroidPageDrawing] = [:]
    private var front: (any AndroidPageDrawing)?
    // The stack can pop or replace the drawn page before eglSwapBuffers.
    private weak var presenting: (any AndroidPageDrawing)?
    private var keyboard = AndroidHardwareKeyboard()
    private var consumedBack = false
    private var requestedTransparency = false
    private var pendingTrim: AndroidTrimMemoryAction?
    private let originalNow: () -> Double

    private func now() -> Double {
        let time = originalNow()
        guard let key = front?.page.key, let inspector else { return time }
        return inspector.frameTime(key: key, proposed: time, scale: timeScale)
    }

    private let timeScale: Double
    private let darkOverride: Bool?
    private var frameClock = AndroidFrameTargetClock()
    let exit = AndroidActivityExit()

    init<State>(activity: UnsafeMutableRawPointer, app: App<State>, runtime: Runtime<State>,
                prewarm: AndroidRendererPrewarm, parsed: ToolingArgs, now: @escaping () -> Double) {
        self.attachedActivity = activity
        self.inspectEndpoint = app.inspectSocketEndpoint
        self.prewarm = prewarm
        self.makePrewarm = { AndroidRendererPrewarm(activity: $0, app: app) }
        self.originalNow = now
        self.timeScale = parsed.timeScale
        self.darkOverride = parsed.darkOverride
        self.wake = runtime.waker
        let env = AndroidStackEnv(viewport: runtime.viewport, scale: runtime.pixelScale, dark: runtime.systemDark,
                                  textScale: runtime.systemTextScale(), touchLongPress: androidSystemLongPress(activity))
        let pages = AndroidPageStack(waker: runtime.waker, env: env)
        self.pages = pages
        channel = AndroidSemanticChannel(activity: activity, pages: pages)
        pages.mountActivity(app, root: runtime, exit: exit)
        bindChannel()
    }

    private func configureInspection(intent: String? = nil) {
        guard !inspectionConfigured else { return }
        inspectionConfigured = true
        inspector = MobileInspectionController.launch(explicit: inspectEndpoint, intent: intent, wake: wake)
    }

    private func bindChannel() {
        if inspectionConfigured {
            inspector?.attach()
        } else if inspectEndpoint != nil {
            configureInspection()
        }
        // The Intent belongs only to this Activity. Retaining this controller
        // across a configuration change carries the opt-in, never a JNI peer.
        channel.inspect = { [weak self] intent in
            guard let self else { return false }
            configureInspection(intent: intent)
            if inspector != nil { wake.wake() }
            return inspector != nil
        }
        selectFront()
        channel.back = { [weak self] event in self?.back(event) == true }
        channel.trim = { [weak self] action in
            guard let self else { return false }
            self.pages.setFrameTime(self.now())
            let stale = self.pages.trimMemory(action)
            self.selectFront()
            if self.targets.values.contains(where: { $0.renderer != nil }) {
                self.pendingTrim = max(action, self.pendingTrim ?? .soft)
                rune_android_request_gpu_poll(self.activity)
            }
            if stale { self.wake.wake() }
            return true
        }
    }

    /// Opening a page can happen while handling a key or even while
    /// completing a picker. GL deletion waits for the next current context.
    private func selectFront() {
        channel.syncCapture()
        guard let page = pages.topPage else { return }
        if front?.page === page { return }
        front?.deactivate()
        keyboard = AndroidHardwareKeyboard()
        let id = ObjectIdentifier(page)
        if targets[id] == nil {
            targets[id] = (page as? any AndroidDrawableSource)?.makeDrawingTarget(channel)
        }
        front = targets[id]
        if requestedTransparency != page.transparent {
            requestedTransparency = page.transparent
            rune_android_activity_translucent(activity, requestedTransparency ? 1 : 0)
        }
        front?.activate()
    }

    private func collectHiddenPages() {
        for (id, target) in targets where target !== front {
            if pages.containsPage(target.page) {
                if target.renderer?.retainedDamageResidency()?.bytes ?? 0 > 0 {
                    target.renderer?.releaseDamageCopy()
                }
            } else {
                target.releaseGPU(contextCurrent: true)
                targets.removeValue(forKey: id)
            }
        }
    }

    func takePreparedContext(_ display: UnsafeMutableRawPointer?, _ config: UnsafeMutableRawPointer?) -> UnsafeMutableRawPointer? {
        prewarm?.take(display: display, config: config, renderer: &preparedRenderer)
    }

    func textIdle(_ run: Bool) -> Bool { front?.textIdle(run) == true }

    func pollGPU(_ run: Bool) -> Bool {
        if let action = pendingTrim {
            guard run else { return true }
            pendingTrim = nil
            for target in targets.values { target.renderer?.trimAndroidMemory(action) }
        }
        var needed = false
        for target in targets.values {
            if let renderer = target.renderer, renderer.needsSurfaceCompletionPoll {
                if !run { return true }
                needed = renderer.pollSurfaceCompletions() || needed
            }
        }
        return needed
    }

    func beginFrame(width: Int32, height: Int32, scale: Float, dark: Bool) -> Double {
        // NativeActivity attaches Swift inside super.onCreate. Give the fresh
        // launch Intent its turn before checking the environment fallback.
        configureInspection()
        let time = frameClock.advance(now: originalNow(), scale: timeScale, lagNanos: rune_android_frame_lag_nanos())
        _ = MainQueueDispatcher.shared.drain()
        let density = scale.isFinite && scale > 0 ? scale : 1
        let viewport = Vec2(Float(width) / density, Float(height) / density)
        let resizing = pages.env.viewport != viewport || pages.env.scale != density
        if resizing { pages.setViewport(viewport, scale: density) }
        if pages.env.dark != (darkOverride ?? dark) { pages.setDark(darkOverride ?? dark) }
        if channel.peer == nil {
            pages.setTextScale(AndroidMachine.sanitizeTextScale(rune_android_activity_font_scale(activity)))
        }
        pages.setFrameTime(time)
        pages.receiveFrameCaptures()
        var changed = pages.pump()
        if let inspector {
            inspector.pump(pages.inspectionPages())
            changed = pages.pump() || changed
        }
        selectFront()
        let now = ProcessInfo.processInfo.systemUptime
        if changed { front?.admission?.performance.gestureStart(at: now) }
        if resizing { front?.admission?.performance.workloadSpike(at: now) }
        collectHiddenPages()
        if let key = front?.page.key, let inspector {
            let sampled = inspector.frameTime(key: key, proposed: time, scale: timeScale)
            pages.setFrameTime(sampled)
            return sampled
        }
        return time
    }

    func frameSwapped() {
        guard let target = presenting else { return }
        presenting = nil
        target.finishPresentation()
    }

    func render(at time: Double) throws -> Double {
        presenting = nil
        guard let front else { return -1 }
        if front.renderer == nil, let ready = preparedRenderer {
            front.renderer = ready
            preparedRenderer = nil
        }
        let delay = try front.draw(activity: activity, time: time, timeScale: timeScale)
        if front.admission?.skipped == false { presenting = front }
        if let inspector {
            pages.receiveFrameCaptures()
            inspector.pump(pages.inspectionPages())
        }
        if pages.pump() {
            selectFront()
            self.front?.admission?.performance.gestureStart(at: ProcessInfo.processInfo.systemUptime)
            return 0
        }
        return delay
    }

    private func back(_ event: BackGestureEvent = .committed) -> Bool {
        pages.setFrameTime(now())
        let consumed = pages.handleBackGesture(event) == .consumed
        selectFront()
        wake.wake()
        return consumed
    }

    func motion(_ event: AndroidMotionEvent) {
        front?.motion(event, at: now())
    }

    func key(_ action: Int32, _ code: Int32, _ meta: Int32, _ repeats: Int32, _ character: UInt32) -> Bool {
        if code == 4 { // Android KEYCODE_BACK
            // RuneActivity dispatches Back through OnBackInvokedDispatcher
            // or onBackPressed. The NDK fallback is for plain NativeActivity.
            if channel.peer != nil { return false }
            if action == 0, repeats == 0 { consumedBack = back() }
            defer { if action == 1 { consumedBack = false } }
            return consumedBack
        }
        guard let edge = AndroidKeyEvent.Action(rawValue: action) else { return false }
        let event = AndroidKeyEvent(action: edge, keyCode: code, metaState: meta, repeatCount: repeats,
                                    unicodeChar: character, unmodifiedChar: rune_android_key_base())
        let delivery = keyboard.map(event) { rune_android_compose_key(activity, $0, $1) }
        return front?.key(event, delivery: delivery, at: now()) == true
    }

    func suspendInput() {
        keyboard = AndroidHardwareKeyboard()
        consumedBack = false
        front?.suspendInput(at: now())
    }

    func focus(_ active: Bool) {
        pages.setFrameTime(now())
        if active { pages.setTouchLongPress(androidSystemLongPress(activity)) }
        pages.setHostFocused(active)
        front?.focus(active)
    }

    func visible(_ active: Bool) {
        media.visible(active)
        pages.setFrameTime(now())
        pages.setHostVisible(active)
        front?.visible(active)
    }

    func releaseGPU(_ contextCurrent: Bool) {
        pendingTrim = nil
        presenting = nil
        for target in targets.values { target.releaseGPU(contextCurrent: contextCurrent) }
        if contextCurrent { preparedRenderer?.close() } else { preparedRenderer?.abandon() }
        preparedRenderer = nil
    }

    // Activity-owned JNI references and EGL draw targets cannot outlive
    // NativeActivity. The typed pages, pending results and scroll state can.
    func detachForConfigChange() {
        guard attachedActivity != nil else { return }
        suspendInput()
        focus(false)
        visible(false)
        unbindActivity()
    }

    private func unbindActivity() {
        inspector?.detach()
        front?.deactivate()
        front = nil
        channel.close()
        releaseGPU(false)
        targets.removeAll()
        prewarm = nil
        attachedActivity = nil
    }

    func reattachActivity(_ activity: UnsafeMutableRawPointer) {
        precondition(attachedActivity == nil)
        attachedActivity = activity
        prewarm = makePrewarm(activity)
        keyboard = AndroidHardwareKeyboard()
        requestedTransparency = false
        consumedBack = false
        frameClock = AndroidFrameTargetClock()
        channel = AndroidSemanticChannel(activity: activity, pages: pages)
        pages.setFrameTime(now())
        pages.setTouchLongPress(androidSystemLongPress(activity))
        pages.setTextScale(AndroidMachine.sanitizeTextScale(rune_android_read_font_scale(activity)))
        pages.pump()
        bindChannel()
    }

    func shutdown() {
        if attachedActivity != nil { unbindActivity() }
        inspector?.shutdown()
        inspector = nil
        pages.setFrameTime(now())
        pages.shutdown()
        media.shutdown()
    }
}
#endif
