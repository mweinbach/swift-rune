import Foundation
import RuneMotion

/// A deferred builder is the only piece of a dynamic overlay crossing
/// threads. Its view, initial state and runtime are all made on the UI turn.
internal enum HostedOverlayTarget { case desktop, headless, headlessPool, canvas }

internal struct OverlayDefaults {
    var smoothing: FontSmoothing
    var line: Float?
    var glide: Bool
    var curve: WheelCurve
    var momentum: Bool?
    var useMenuFallback = false
    private var poll: Any?
    private var resources = OverlayResources()

    init() {
        smoothing = .systemDefault
        glide = true
        curve = .chromium
    }

    init<State>(from app: App<State>) {
        smoothing = app.fontSmoothingMode
        line = app.wheelLinePoints
        glide = app.wheelGlideEnabled
        curve = app.wheelCurveSetting
        momentum = app.trackpadMomentumEnabled
        useMenuFallback = app.inWindowPopupMenusEnabled
        if let handler = app.pollHook { poll = handler }
        resources.settings = SharedWindowSettings(app)
        resources.emojiFamily = app.emojiFamilyName
        resources.scriptFallbacks = app.scriptFallbackMap
        resources.lazyPUA = app.lazyPUAFontBatches
    }

    init<State>(from rt: Runtime<State>) {
        smoothing = rt.fontSmoothing
        line = rt.wheelLine
        glide = rt.wheelGlideEnabled
        curve = rt.wheelCurve
        momentum = rt.trackpadMomentum
        useMenuFallback = rt.inWindowPopupMenus()
        if let handler = rt.poll { poll = handler }
        resources.settings = rt.sharedWindowSettings
        resources.settings.families = [rt.fontFamilies.sans, rt.fontFamilies.mono]
        resources.settings.familyFeatures = rt.textSystem.familyFeaturesMap
        resources.emojiFamily = rt.emojiFamily
        resources.scriptFallbacks = rt.textSystem.scriptFallbacksMap
    }

    func inherit<State>(_ configured: inout ConfiguredOverlay<State>) {
        if configured.options.fontSmoothing == nil { configured.options.fontSmoothing = smoothing }
        if configured.options.wheelLine == nil { configured.options.wheelLine = line }
        if configured.options.wheelGlide == nil { configured.options.wheelGlide = glide }
        if configured.options.wheelCurve == nil { configured.options.wheelCurve = curve }
        if configured.options.trackpadMomentum == nil { configured.options.trackpadMomentum = momentum }
        if configured.menuFallbackOverride == nil { configured.menuFallbackOverride = useMenuFallback }
        if configured.poll == nil {
            configured.poll = poll as? (inout State, Double, inout Tx) -> Bool
        }
        configured.inheritedResources = resources
    }
}

/// Static overlays get their application's font registrations and renderer
/// warmup policy. Deferred builders inherit the live runtime's family choices.
internal struct OverlayResources {
    var settings = SharedWindowSettings()
    var emojiFamily: String?
    var scriptFallbacks: ScriptFallbackMap = [:]
    var lazyPUA: [[Data]] = []

    func install<State>(_ runtime: Runtime<State>) {
        runtime.sharedWindowSettings = settings
        if !settings.fonts.isEmpty { HeadlessRunner.registerFonts(settings.fonts) }
        if let sans = settings.families.first {
            runtime.setFontFamilies(sans, settings.families.dropFirst().first ?? runtime.fontFamilies.mono)
        }
        if let emojiFamily { runtime.setEmojiFamily(emojiFamily) }
        runtime.configureFamilyFeatures(settings.familyFeatures)
        if !scriptFallbacks.isEmpty {
            _ = runtime.textSystem.setScriptFallbackMap(scriptFallbacks)
        }
        for batch in lazyPUA { registerLazyPUAFonts(batch) }
    }
}

internal protocol HostedOverlay: AnyObject {
    var isClosed: Bool { get }
    func close()
    func stepHeadlessOverlay(at now: Double)
    func headlessWindowSpec() -> AnyWindowSpec?
}

extension OverlayHandle: HostedOverlay {
    func stepHeadlessOverlay(at now: Double) {
        guard !isClosed, isConnected else { return }
        advanceDue(at: now)
        _ = drainInjectedPointers(at: now)
        _ = present(at: now)
        flushAfterHiddenTurn()
        runtime.deliverAfterPresentedAnswers(at: now)
    }
}

private final class OverlayBuilder: @unchecked Sendable {
    let handle: any HostedOverlay
    let connect: (HostedOverlayTarget, OverlayDefaults) -> Void

    init<State>(_ handle: OverlayHandle<State>,
                owner: @escaping @Sendable () -> GpuLossLatch?,
                build: @escaping @Sendable () -> ConfiguredOverlay<State>) {
        self.handle = handle
        connect = { target, defaults in
            guard !handle.isClosed else { return }
            var configuration = build()
            defaults.inherit(&configuration)
            handle.connect(configuration, to: target, gpuLossLatch: owner())
        }
    }
}

/// Drain a single batch, then leave any work enqueued by setup or a callback
/// for the next turn. Never run user code or release captures under this lock.
internal final class DeferredOverlays: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: [OverlayBuilder] = []
    private var attached: [any HostedOverlay] = []
    private var closed = false

    var hasPending: Bool { lock.withLock { !pending.isEmpty } }
    var hasWork: Bool { lock.withLock { !pending.isEmpty || !attached.isEmpty } }

    fileprivate func offer(_ builder: OverlayBuilder) -> Bool {
        lock.withLock {
            guard !closed else { return false }
            pending.append(builder)
            return true
        }
    }

    /// Ownership transfers to the same pool as regular windows. Setup or
    /// callbacks can enqueue more children, so take one batch per turn.
    func takeHeadless(_ defaults: OverlayDefaults) -> [AnyWindowSpec] {
        let batch = lock.withLock {
            let taken = pending
            pending.removeAll(keepingCapacity: true)
            return taken
        }
        return batch.compactMap { entry in
            entry.connect(.headlessPool, defaults)
            guard !entry.handle.isClosed else { return nil }
            return entry.handle.headlessWindowSpec()
        }
    }

    @discardableResult
    func drain<State>(_ target: HostedOverlayTarget, runtime: Runtime<State>, at now: Double) -> [any HostedOverlay] {
        let batch = lock.withLock {
            let taken = pending
            pending.removeAll(keepingCapacity: true)
            return taken
        }
        let defaults = OverlayDefaults(from: runtime)
        for builder in batch { builder.connect(target, defaults) }
        let mounted = batch.map(\.handle).filter { !$0.isClosed }
        let (closed, active, released) = lock.withLock {
            let retained = attached
            if !self.closed {
                attached.removeAll { $0.isClosed }
                attached.append(contentsOf: mounted)
            }
            return (self.closed, attached, retained)
        }
        withExtendedLifetime(released) {}
        if closed {
            for handle in mounted { handle.close() }
            return []
        }
        if case .headless = target {
            for handle in active { handle.stepHeadlessOverlay(at: now) }
        }
        return mounted
    }

    func close() {
        let (builders, mounted) = lock.withLock {
            closed = true
            let release = (pending, attached)
            pending = []
            attached = []
            return release
        }
        for entry in builders { entry.handle.close() }
        for handle in mounted { handle.close() }
    }

    deinit { close() }
}

extension AppHandle {
    /// Queues a transparent overlay on the owning window's UI thread. The
    /// returned handle accepts requests before the first frame, including
    /// updates, geometry changes, show and close.
    public func overlay<Child>(_ build: @escaping @Sendable () -> ConfiguredOverlay<Child>) -> OverlayHandle<Child> {
        let handle = OverlayHandle<Child>(pending: ())
        let owner: @Sendable () -> GpuLossLatch? = { [weak shared] in shared?.gpuLossLatch }
        if shared.deferredOverlays.offer(OverlayBuilder(handle, owner: owner, build: build)) {
            shared.wake()
        } else {
            handle.close()
        }
        return handle
    }

    public func overlay<Child>(_ build: @escaping @Sendable () -> OverlaySpec<Child>) -> OverlayHandle<Child> {
        overlay { ConfiguredOverlay(spec: build()) }
    }

    public func overlay<Child>(_ build: @escaping @Sendable () -> (OverlaySpec<Child>, Child)) -> OverlayHandle<Child> {
        overlay {
            let (input, state) = build()
            var spec = input
            spec.makeState = { state }
            return ConfiguredOverlay(spec: spec)
        }
    }
}
