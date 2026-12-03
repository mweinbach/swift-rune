import Foundation

// MARK: - Android In-Activity Page Stack (platform/android/stack.rs + page.rs)

/// Display, inset, and theme state shared across every page in the Android activity
/// (`platform::android::page::StackEnv`).
public struct AndroidStackEnv: Equatable, Sendable {
    public var viewport: Vec2
    public var scale: Float
    public var dark: Bool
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
        safeArea: SIMD4<Float> = .zero,
        keyboardInset: Float = 0,
        touchLongPress: Double? = nil
    ) {
        self.viewport = viewport
        self.scale = scale
        self.dark = dark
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
    var runtimeViewport: Vec2? { get }
    var runtimePixelScale: Float? { get }
    var runtimeSystemDark: Bool? { get }
    var runtimeSafeArea: SIMD4<Float>? { get }
    var runtimeKeyboardInset: Float? { get }
    var runtimeTransparent: Bool? { get }
    var runtimeClearColor: Color? { get }

    func setEffectiveTransparent(_ transparent: Bool)

    func connectShared(wake: Waker)
    func ensureRuntime(env: AndroidStackEnv, wake: Waker)
    func syncEnv(_ env: AndroidStackEnv)
    func setColorScheme(_ scheme: ColorScheme, systemDark: Bool)
    func announceCreated()
    func setActive(_ active: Bool, env: AndroidStackEnv, wake: Waker)
    func markClosed()
    func drainShared(env: AndroidStackEnv, wake: Waker) -> AndroidPageSharedBatch
    func takeShellAction() -> AndroidPageShellAction
    func dispatchEscape(env: AndroidStackEnv, wake: Waker) -> Bool
    func runOnCloseRequest(env: AndroidStackEnv, wake: Waker) -> CloseResponse?
    func runOnClose(env: AndroidStackEnv, wake: Waker)
    func touch(id: UInt64, phase: TouchPhase, x: Float, y: Float, timeSeconds: Double, env: AndroidStackEnv, wake: Waker)
    func cancelFileDialogs()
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
    var hasPendingSharedWindows: Bool { false }
    func takePendingSharedWindows() -> [AnyWindowSpec] { [] }
    var transparent: Bool { false }
    var runtimeTransparent: Bool? { nil }
    var runtimeClearColor: Color? { nil }
    func setEffectiveTransparent(_ transparent: Bool) {}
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

/// Concrete typed-state Android page backed by a lazily created `Runtime<State>`.
public final class AndroidTypedPage<State>: AndroidPage {
    public let key: String
    public let keepRunning: Bool
    public let startVisible: Bool
    public let transparent: Bool
    public let handle: WindowHandle

    private let spec: AppWindowSpec<State>
    private var colorScheme: ColorScheme
    private let shared: AppShared<State>
    private var runtime: Runtime<State>?
    private var effectiveTransparent: Bool
    private var onCreatedOnce: ((WindowHandle) -> Void)?
    private var onWindowHook: ((WindowHandle) -> Void)?
    private var onWindowReleasedHook: ((WindowHandle) -> Void)?
    private var readyNotified: Bool = false
    private var announced: Bool = false
    private var clockTime: Double = 0
    public private(set) var imeWindow: AndroidImeWindow = AndroidImeWindow()

    public init(spec: AppWindowSpec<State>, handle: WindowHandle, secondary: Bool = false) {
        self.spec = spec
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

    public func ensureRuntime(env: AndroidStackEnv, wake: Waker) {
        if runtime != nil { return }
        let dark = androidEffectiveDark(scheme: colorScheme, systemDark: env.dark)
        let rt = Runtime<State>(
            state: spec.appSpec.makeState(),
            viewport: env.viewport,
            pixelScale: max(1.0, env.scale),
            systemDark: spec.appSpec.dark ?? dark,
            reducedMotion: false,
            waker: wake,
            onKey: spec.appSpec.onKey,
            view: spec.appSpec.view
        )
        rt.windowTitle = spec.appSpec.title
        rt.recordEvents = false
        rt.srgbBlend = spec.appSpec.srgbBlend
        rt.clearColor = effectiveTransparent ? Color(r: 0, g: 0, b: 0, a: 0) : Color(r: 0, g: 0, b: 0, a: 1)
        rt.poll = spec.appSpec.poll
        rt.onAppFileDrop = spec.appSpec.onFileDrop
        rt.onFileDrop = spec.appSpec.onFileDropPhase
        rt.fitHeight = spec.fitContentHeight
        spec.configureRuntime?(rt)
        // b7c08e2ae: a primary app with `App.sharedWindow` pages shares its state with them
        // (shared secondaries link in `configureRuntime`).
        rt.linkPrimarySharedState(owner: spec.appShared, waker: wake)
        // Re-apply Android environment overrides after configureRuntime.
        rt.setViewport(env.viewport, pixelScale: max(1.0, env.scale))
        rt.setSystemDark(spec.appSpec.dark ?? dark)
        _ = rt.setSafeAreaInsets(env.safeArea)
        rt.setKeyboardInset(env.keyboardInset)
        self.runtime = rt
    }

    public func syncEnv(_ env: AndroidStackEnv) {
        let dark = androidEffectiveDark(scheme: colorScheme, systemDark: env.dark)
        if let rt = runtime {
            rt.setViewport(env.viewport, pixelScale: max(1.0, env.scale))
            rt.setSystemDark(spec.appSpec.dark ?? dark)
            _ = rt.setSafeAreaInsets(env.safeArea)
            rt.setKeyboardInset(env.keyboardInset)
        }
    }

    public func setColorScheme(_ scheme: ColorScheme, systemDark: Bool) {
        colorScheme = scheme
        let dark = androidEffectiveDark(scheme: scheme, systemDark: systemDark)
        if let rt = runtime {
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

    private func notifyReadyAfterDraw() {
        guard !readyNotified else { return }
        readyNotified = true
        handle.setReady(true)
        spec.onReady?(handle)
    }

    public func setActive(_ active: Bool, env: AndroidStackEnv, wake: Waker) {
        shared.setVisible(active)
        if active {
            ensureRuntime(env: env, wake: wake)
            syncEnv(env)
            if let rt = runtime {
                rt.setLiveVisible(true, at: clockTime)
                rt.windowFocus(true, at: clockTime)
                rt.imeReset = true
                rt.markNeedsCommit()
            }
        } else {
            if let rt = runtime {
                rt.finishComposition(at: clockTime)
                rt.windowFocus(false, at: clockTime)
                rt.setLiveVisible(false, at: clockTime)
            }
            imeWindow.clear()
        }
    }

    public func markClosed() {
        notifyReleased()
        readyNotified = false
        handle.setReady(false)
        shared.setVisible(false)
        if let rt = runtime {
            rt.windowFocus(false, at: clockTime)
            rt.setLiveVisible(false, at: clockTime)
        }
        imeWindow.clear()
    }

    public func drainShared(env: AndroidStackEnv, wake: Waker) -> AndroidPageSharedBatch {
        if runtime == nil {
            let drained = shared.take()
            if drained.isEmpty {
                return AndroidPageSharedBatch()
            }
            // If updates exist, instantiate runtime so updates apply immediately.
            if !drained.updates.isEmpty || !drained.updateIfs.isEmpty || !drained.orderedUpdates.isEmpty {
                ensureRuntime(env: env, wake: wake)
                if let rt = runtime {
                    for fn in drained.orderedUpdates {
                        _ = rt.updateIfOrdered(at: clockTime, fn)
                    }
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
        return AndroidPageSharedBatch(
            woken: !drained.isEmpty,
            window: drained.window,
            activation: drained.activation,
            colorScheme: drained.colorScheme
        )
    }

    public func takeShellAction() -> AndroidPageShellAction {
        guard let rt = runtime else { return .none }
        if rt.closeWindowRequested {
            rt.clearShellRequests()
            return .close
        }
        return .none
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

    public func cancelFileDialogs() {
        runtime?.cancelFileDialogs(at: clockTime)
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
        let imeAllowed = editor.config != nil
        let imeText = imeAllowed ? rt.focusedImeSnapshot() : nil
        let preedit: (text: String, cursor: Range<Int>?)?
        if imeAllowed, let raw = rt.focusedPreedit() {
            let range = raw.cursor.flatMap { arr -> Range<Int>? in
                arr.count >= 2 ? min(arr[0], arr[1])..<max(arr[0], arr[1]) : nil
            }
            preedit = (text: raw.text, cursor: range)
        } else {
            preedit = nil
        }
        let sync = imeWindow.syncAfterFrame(
            imeAllowed: imeAllowed,
            imeText: imeText,
            preedit: preedit,
            hostRestarted: editor.reset
        )
        return (editor, sync)
    }

    public func clearImeWindow() {
        imeWindow.clear()
    }

    public var hasPendingSharedWindows: Bool { runtime?.hasPendingSharedWindows ?? false }

    public func takePendingSharedWindows() -> [AnyWindowSpec] {
        runtime?.takePendingSharedWindows() ?? []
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
    private var events: [(slot: Int, request: WindowHandleRequest)] = []

    func push(slot: Int, request: WindowHandleRequest) {
        lock.lock()
        events.append((slot, request))
        lock.unlock()
    }

    func drain() -> [(slot: Int, request: WindowHandleRequest)] {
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
    private let handleEvents = AndroidHandleEventQueue()
    private let waker: Waker
    public private(set) var env: AndroidStackEnv

    public init(waker: Waker = Waker(), env: AndroidStackEnv = AndroidStackEnv()) {
        self.waker = waker
        self.env = env
    }

    public var depth: Int { visibleStack.count }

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
        slots.contains { $0?.key == key }
    }

    public var topHasFocus: Bool {
        topPage?.hasFocus ?? false
    }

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
        shutdown()
        let flat = RuneMultiWindow.flatten(specs)
        for (index, spec) in flat.enumerated() {
            _ = addSpec(spec, forceRoot: index == 0)
        }
    }

    /// Convenience helper to seed the stack with pre-built `AndroidPageEntry` entries.
    public func setInitialEntries(_ entries: [AndroidPageEntry]) {
        shutdown()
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

    public func setTouchLongPress(_ seconds: Double?) {
        env.touchLongPress = seconds
        topPage?.syncEnv(env)
    }

    public func touch(id: UInt64, phase: TouchPhase, x: Float, y: Float, timeSeconds: Double) {
        topPage?.touch(id: id, phase: phase, x: x, y: y, timeSeconds: timeSeconds, env: env, wake: waker)
    }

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
        slots.contains { $0?.key == key }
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
        let page = entry.page
        if keyIsOpen(page.key) {
            return false
        }
        let slot = slots.count
        let startVisible = forceRoot || page.startVisible
        let queue = handleEvents
        let wake = waker
        page.handle.bind(slot: slot) { boundSlot, request in
            queue.push(slot: boundSlot, request: request)
            wake.wake()
        }
        page.connectShared(wake: waker)
        slots.append(page)
        if startVisible {
            pushVisible(slot)
            return true
        }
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
        guard slot != 0, slot < slots.count, let page = slots[slot] else { return false }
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
        if visiblePos != nil {
            page.runOnClose(env: env, wake: waker)
        }
        page.cancelFileDialogs()
        page.markClosed()
        if !keep {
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
        for (slot, request) in events {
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
        var slot = 0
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

    /// Handles Android system Back on the top page (`PageStack::handle_back`):
    /// 1. Deliver `Key.escape` to the top page and step its input.
    /// 2. Stay if `Key.escape` was consumed (or if its handler closed the page).
    /// 3. Otherwise, on a stacked page (`depth > 1`), consult `onCloseRequest`: stay on
    ///    `CloseResponse.defer`, or pop and run `onClose` on `CloseResponse.close` / `nil`.
    /// 4. On the root window (`depth == 1`), return `.unhandled` so the activity goes back.
    @discardableResult
    public func handleBack() -> AndroidBackOutcome {
        _ = pump()
        guard let topSlot = visibleStack.last,
              topSlot < slots.count,
              let top = slots[topSlot] else {
            return .unhandled
        }
        let escapeConsumed = top.dispatchEscape(env: env, wake: waker)
        let shellAction = top.takeShellAction()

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

    /// Runs `onClose` on all visible pages (top-to-bottom), cancels file dialogs, clears `isReady`,
    /// and drops every page.
    public func shutdown() {
        let visible = visibleStack
        visibleStack.removeAll()
        for slot in visible.reversed() {
            if slot < slots.count, let page = slots[slot] {
                page.cancelFileDialogs()
                page.runOnClose(env: env, wake: waker)
                page.markClosed()
            }
        }
        slots.removeAll()
        handleEvents.clear()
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
