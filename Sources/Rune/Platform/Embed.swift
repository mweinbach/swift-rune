import Foundation
import RuneMotion
import RuneRef

#if canImport(Metal) && canImport(QuartzCore)
import Metal
import QuartzCore
#endif

extension Runtime {
    /// A quiet display list can still have work queued by stepping the app.
    var embeddedFrameNeedsTick: Bool {
        isAnimating || isStale || hasPendingInput || hasPendingFrameCaptures ||
            livePending || textSystem.asyncFallbacksReady
    }

    /// Reclaim host storage before invoking either hook. Even a hidden host
    /// must give the app an opportunity to release its own cached data.
    @discardableResult
    func trimEmbeddedMemory(all: Bool, at now: Double? = nil,
                            warning: ((inout State, inout Tx) -> Bool)? = nil,
                            giveBack: () -> Void) -> Bool {
        if all {
            dropImages()
            if !liveVisible { dropHiddenMasks() }
        }
        trimRestCaches()
        giveBack()
        if let onRest { runRestHook(at: now, hostSchedules: false, onRest) }
        if let warning { _ = updateIf(at: now, warning) }
        return isStale
    }
}

/// Warms Metal shader compilation off the first embedded paint (`platform/embed.rs::prewarm`).
public enum EmbedPrewarm {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var didPrewarm = false

    /// Compiles Rune's Metal shader pipelines once if Metal is available; returns `true` when ready.
    @discardableResult
    public static func prewarm() -> Bool {
        lock.lock()
        if didPrewarm {
            lock.unlock()
            return true
        }
        lock.unlock()

        #if canImport(Metal) && canImport(QuartzCore)
        guard let device = MetalAdapterPicker.select(),
              (try? MetalRenderer(device: device)) != nil else {
            return false
        }
        GpuEvents.recordReady(backend: .metal)
        lock.lock()
        didPrewarm = true
        lock.unlock()
        return true
        #else
        return false
        #endif
    }
}

/// Outcome of rendering one frame inside a `LayerHost` (`platform::embed::EmbedFrame`).
public struct EmbedFrame: Sendable, Equatable {
    /// True when the layer drew a frame.
    public var drew: Bool
    /// True when spring, scroll, or live motion is active and another frame should follow.
    public var animating: Bool
    /// Seconds until the next scheduled animation/tooltip/enterDelay wake, if any.
    public var wakeAfterSecs: Double?
    /// CPU time spent rendering this frame, in microseconds.
    public var cpuUs: UInt64

    public init(drew: Bool, animating: Bool, wakeAfterSecs: Double?, cpuUs: UInt64) {
        self.drew = drew
        self.animating = animating
        self.wakeAfterSecs = wakeAfterSecs
        self.cpuUs = cpuUs
    }
}

enum EmbedPresentation {
    case presented
    case unchanged
    case missed(EmbedSurfaceMissed, stepped: Bool = false)
}

extension MetalCopySrc {
    /// A request to read a drawable is usable only after the surface has
    /// accepted the new usage. Keep the previous mode on a failed transition
    /// so the next acquire can retry without dropping a completed frame.
    mutating func verifyEmbeddedUsage(framebufferOnly: Bool, upgrade: Bool) -> EmbedError? {
        guard framebufferOnly == hasCopySrc else { return nil }
        step(.configureFailed(hasCopySrc: !framebufferOnly))
        let phase = upgrade ? "upgrade" : "reconfiguration"
        let message = "embedded layer surface refused COPY_SRC \(phase)"
        Diagnostic.emit(.surface, .degraded, .surfaceFeatureFallback, message: message)
        return .surface(message)
    }
}

/// Hosts a Rune runtime inside a caller's rendering loop.
public final class LayerHost<State> {
    public let runtime: Runtime<State>
    public let config: EmbedHostConfig

    #if canImport(Metal) && canImport(QuartzCore)
    public private(set) var layer: CAMetalLayer?
    private var renderer: MetalRenderer?
    private var drawableUsage = MetalCopySrc.framebufferOnly
    private var previousReadsDrawable = false
    #endif
    #if canImport(CRuneGL) && (os(Linux) || os(Windows) || os(Android))
    private(set) var nativeSurface: NativeLayerSurface?
    #endif
    /// Cleared by a successful submission or a new attachment.
    public private(set) var lastPresentationError: Error?
    public private(set) var surfaceHealth = EmbedSurfaceHealth.ready
    private var suspended = false
    private var detached = false
    private var drawing = false
    private var maxDimension: UInt32 = 16_384
    private(set) var frameTiming = EmbedFrameClock()
    private var observability: HostObservability?
    private var stageSequence: UInt64 = 0
    fileprivate var nativeCompositor: AnyCompositor<State>?
    private var compositorNeedsRelease = false

    public var hasSurface: Bool {
        #if canImport(Metal) && canImport(QuartzCore)
        layer != nil
        #elseif canImport(CRuneGL) && (os(Linux) || os(Windows) || os(Android))
        nativeSurface != nil
        #else
        false
        #endif
    }

    private var compositorHook: ((Runtime<State>, Double) -> RefScene?)?
    private var lastViewport: Vec2
    private var lastScale: Float
    private var hasRenderedFirstFrame = false
    private weak var lastPresenter: AnyObject?
    private var scheduledWake: Double?

    private var attachedAdapter: DisplayGpuAdapter? {
        #if canImport(Metal) && canImport(QuartzCore)
        renderer.map { DisplayGpuAdapter(backend: .metal, device: $0.device.name) }
        #elseif canImport(CRuneGL) && (os(Linux) || os(Windows) || os(Android))
        nativeSurface?.adapter
        #else
        nil
        #endif
    }

    /// A detached host that retains the full App configuration, including
    /// its state factory, hooks, panic recovery and compositor. Native factories
    /// validate their surfaces before entering this initializer.
    public init(
        app: App<State>, viewport: Vec2? = nil, scale: Float = 2, dark: Bool = true,
        reducedMotion: Bool = false, options: LayerHostOptions = .default, waker: Waker = Waker()
    ) {
        let size = EmbedViewport(viewport ?? app.size, scale: scale, maxDimension: 16_384)
        HeadlessRunner.registerFonts(app.fontData)
        let runtime = app.makeRuntime(
            viewport: size.logical, pixelScale: size.scale,
            systemDark: app.colorSchemeValue.isDark(app.dark ?? dark),
            reducedMotion: reducedMotion, waker: waker
        )
        runtime.recordEvents = false
        runtime.setOsDrag(false)
        #if os(iOS) || os(Android)
        runtime.forcePopupMenuFallback = true
        #endif
        #if canImport(Metal) && canImport(QuartzCore)
        runtime.srgbBlend = WindowSurfaceFormat.metal(
            wideColor: app.wideColorEnabled, blend: app.wideColorBlendValue,
            srgbBlend: app.srgbBlendEnabled
        ).effectiveSrgbBlend(app.srgbBlendEnabled)
        #endif
        runtime.applyCapturePresets()

        self.runtime = runtime
        config = EmbedHostConfig(transparentBackground: options.isTransparent || app.windowOptionsValue.transparent,
                                 initialSize: size.logical,
                                 frameLatency: options.requestedFrameLatency ?? app.frameLatencyValue)
        nativeCompositor = app.compositorValue
        observability = FrameReports(app: app).host
        lastViewport = size.logical
        lastScale = size.scale
        suspended = size.suspended
        configureEmbedAlpha()
    }

    private static func makeRuntime(spec: AppSpec<State>, viewport: Vec2, scale: Float,
                                    dark: Bool, reducedMotion: Bool, waker: Waker) -> Runtime<State> {
        HeadlessRunner.registerFonts(spec.fonts)
        let rt = Runtime<State>(state: spec.makeState(), viewport: viewport, pixelScale: scale,
                                systemDark: spec.dark ?? dark, reducedMotion: reducedMotion,
                                waker: waker, onKey: spec.onKey, view: spec.view)
        if let strictKeys = spec.strictKeys { rt.setStrictKeys(strictKeys) }
        rt.recordEvents = false
        rt.setOsDrag(false)
        #if os(iOS) || os(Android)
        rt.forcePopupMenuFallback = true
        #endif
        rt.sharedWindowSettings.wideColorDepth = spec.wideColorDepth
        rt.seedSystemChrome(spec.systemChrome)
        rt.edrWideColor = spec.wideColor
        #if canImport(Metal) && canImport(QuartzCore)
        rt.srgbBlend = WindowSurfaceFormat.metal(wideColor: spec.wideColor, blend: spec.wideColorBlend,
                                                srgbBlend: spec.srgbBlend).effectiveSrgbBlend(spec.srgbBlend)
        #else
        rt.srgbBlend = spec.srgbBlend
        #endif
        rt.configureFamilyFeatures(spec.familyFeatureDefaults)
        rt.setMaxNativeMaterials(spec.maxNativeMaterials)
        rt.windowTitle = spec.title
        rt.poll = spec.poll
        rt.setOnClockChange(spec.onClockChange)
        rt.motionNeedsCause = true
        rt.turnHooks = spec.turnHooks
        rt.onAppFileDrop = spec.onFileDrop
        rt.onFileDrop = spec.onFileDropPhase
        rt.applyCapturePresets()
        rt.runInitialSetup(spec.setupState, then: spec.setup, waker: rt.waker)
        return rt
    }

    #if canImport(Metal) && canImport(QuartzCore)
    /// Attaches a `Runtime<State>` backed by `spec` to `layer`.
    public init(
        layer: CAMetalLayer?,
        spec: AppSpec<State>,
        scale: Float = 2.0,
        dark: Bool = true,
        reducedMotion: Bool = false,
        config: EmbedHostConfig = EmbedHostConfig(),
        waker: Waker = Waker()
    ) throws {
        let initialSize = (config.initialSize.x > 0 && config.initialSize.y > 0)
            ? config.initialSize
            : spec.size
        let size = EmbedViewport(initialSize, scale: scale, maxDimension: 16_384)
        self.runtime = Self.makeRuntime(spec: spec, viewport: size.logical, scale: size.scale,
                                        dark: dark, reducedMotion: reducedMotion, waker: waker)
        var resolved = config
        resolved.frameLatency = (config.frameLatency ?? spec.frameLatency).map { min(max($0, 1), 2) }
        self.config = resolved
        self.lastViewport = size.logical
        self.lastScale = size.scale
        self.suspended = size.suspended
        configureEmbedAlpha()
        if let layer {
            try attachCoreAnimationLayer(layer, viewport: initialSize, scale: scale)
        }
    }

    /// Convenience headless initializer (for tests or offscreen embedding without a `CAMetalLayer`).
    public convenience init(
        spec: AppSpec<State>,
        scale: Float = 2.0,
        dark: Bool = true,
        reducedMotion: Bool = false,
        config: EmbedHostConfig = EmbedHostConfig(),
        waker: Waker = Waker()
    ) throws {
        try self.init(
            layer: nil,
            spec: spec,
            scale: scale,
            dark: dark,
            reducedMotion: reducedMotion,
            config: config,
            waker: waker
        )
    }
    #else
    public init(
        spec: AppSpec<State>,
        scale: Float = 2.0,
        dark: Bool = true,
        reducedMotion: Bool = false,
        config: EmbedHostConfig = EmbedHostConfig(),
        waker: Waker = Waker()
    ) {
        let initialSize = (config.initialSize.x > 0 && config.initialSize.y > 0)
            ? config.initialSize
            : spec.size
        let size = EmbedViewport(initialSize, scale: scale, maxDimension: 16_384)
        self.runtime = Self.makeRuntime(spec: spec, viewport: size.logical, scale: size.scale,
                                        dark: dark, reducedMotion: reducedMotion, waker: waker)
        var resolved = config
        resolved.frameLatency = (config.frameLatency ?? spec.frameLatency).map { min(max($0, 1), 2) }
        self.config = resolved
        self.lastViewport = size.logical
        self.lastScale = size.scale
        self.suspended = size.suspended
        configureEmbedAlpha()
    }
    #endif

    /// Installs an optional custom compositor hook evaluated per frame before presenting.
    @discardableResult
    public func withCompositor(_ hook: @escaping (Runtime<State>, Double) -> RefScene?) -> Self {
        releaseCompositorResources()
        nativeCompositor = nil
        compositorHook = hook
        hasRenderedFirstFrame = false
        return self
    }

    /// Updates viewport dimensions (in points) and backing scale factor.
    public func resize(viewport: Vec2, scale: Float? = nil) {
        let size = EmbedViewport(viewport, scale: scale ?? lastScale, maxDimension: maxDimension)
        let wasSuspended = suspended
        suspended = size.suspended
        if suspended {
            hasRenderedFirstFrame = false
            return
        }
        surfaceHealth.step(.resized)
        let clampedViewport = size.logical
        let resolvedScale = size.scale
        let changed = wasSuspended || lastViewport != clampedViewport || lastScale != resolvedScale
        lastViewport = clampedViewport
        lastScale = resolvedScale
        runtime.setViewport(clampedViewport, pixelScale: resolvedScale)
        guard changed else { return }
        hasRenderedFirstFrame = false
        #if canImport(CRuneGL) && (os(Linux) || os(Windows) || os(Android))
        nativeSurface?.resize(size)
        #endif
        #if canImport(Metal) && canImport(QuartzCore)
        if let layer {
            renderer?.releaseDamageRetained()
            let count = WindowPresentMode.drawableCount(frameLatency: config.frameLatency)
            if layer.maximumDrawableCount != count { layer.maximumDrawableCount = count }
            layer.contentsScale = CGFloat(resolvedScale)
            layer.drawableSize = CGSize(width: CGFloat(size.width), height: CGFloat(size.height))
        }
        #endif
    }

    /// Evaluates one frame at the host clock's current time.
    @discardableResult
    public func frame() -> EmbedFrame { frame(at: RuneExecutionContext.hostUptime) }

    /// Evaluate one frame at a supplied monotonic time (e.g. a display-link target).
    @discardableResult
    public func frame(at now: Double) -> EmbedFrame {
        #if canImport(Metal) && canImport(QuartzCore)
        if let layer, !(layer.drawableSize.width > 0 && layer.drawableSize.height > 0) {
            return EmbedFrame(drew: false, animating: false, wakeAfterSecs: nil, cpuUs: 0)
        }
        #endif
        return evaluateFrame(at: now, presenter: self, forceRedraw: false, releaseSpare: {
            #if canImport(Metal) && canImport(QuartzCore)
            if let renderer { runtime.trimEmbeddedSpareLayers(renderer) }
            #endif
            #if canImport(CRuneGL) && (os(Linux) || os(Windows) || os(Android))
            nativeSurface?.trimSpareLayers(runtime)
            #endif
        }) { customScene in
            #if canImport(CRuneGL) && (os(Linux) || os(Windows) || os(Android))
            if let nativeSurface {
                var stepped = false
                do {
                    let missed = try nativeSurface.present(
                        runtime, scene: customScene, at: now, compositor: nativeCompositor, stepped: &stepped
                    )
                    if let missed { return .missed(missed, stepped: stepped) }
                    return .presented
                } catch {
                    lastPresentationError = error
                    return .missed(.outdated, stepped: stepped)
                }
            }
            #endif
            #if canImport(Metal) && canImport(QuartzCore)
            if let layer {
                guard let renderer else { return .missed(.unconfigured) }
                func configure(_ frame: RenderFrame?, release: () -> Void) -> Bool {
                    let upgrade = !drawableUsage.hasCopySrc && frame != nil
                    if let frame {
                        let demand = DrawableReadDemand(runtime, compositor: nativeCompositor)
                        let viewport = SIMD2(UInt32(clamping: frame.width), UInt32(clamping: frame.height))
                        previousReadsDrawable = demand.customTarget || frameNeedsDrawableCopySrc(
                            frame.instances, viewport: viewport, hasCompositor: demand.hasCompositor,
                            hasPendingCaptures: demand.hasPendingCaptures, hasAlphaPass: false
                        )
                    } else if customScene != nil {
                        previousReadsDrawable = true
                    }
                    drawableUsage.step(.preAcquire(needed: previousReadsDrawable))
                    let color = MetalWindowColor(layer, wide: runtime.edrWideColor,
                                                 srgbBlend: frame?.srgbBlend ?? runtime.srgbBlend,
                                                 depth: runtime.wideColorDepth())
                    if !color.matches(layer) || layer.framebufferOnly == drawableUsage.hasCopySrc {
                        release()
                        renderer.releaseDamageRetained()
                        color.apply(to: layer)
                        layer.framebufferOnly = !drawableUsage.hasCopySrc
                        if let failure = drawableUsage.verifyEmbeddedUsage(
                            framebufferOnly: layer.framebufferOnly, upgrade: upgrade
                        ) {
                            lastPresentationError = failure
                            return false
                        }
                    }
                    return true
                }
                func submitted(_ result: Result<Void, Error>, custom: Bool) -> EmbedPresentation {
                    if case let .failure(error) = result {
                        lastPresentationError = error
                        return .missed(.outdated, stepped: true)
                    }
                    runtime.recordPresentedDamage(custom ? nil : renderer.presentedDamageRects())
                    drawableUsage.notePresented(used: previousReadsDrawable)
                    return .presented
                }
                if let customScene {
                    guard configure(nil, release: {}) else { return .missed(.unconfigured) }
                    guard let drawable = frameTiming.measureAcquire({ layer.nextDrawable() }) else {
                        return .missed(.timeout)
                    }
                    return submitted(renderer.render(scene: customScene, to: drawable), custom: true)
                }
                return frameTiming.presentLayer(health: surfaceHealth, step: {
                    let frame = renderer.frame(runtime, at: now)
                    frameTiming.didUpdate(runtime, at: now)
                    return frame
                }, configure: configure, acquire: { () -> AndroidSurfaceAcquire<any CAMetalDrawable> in
                    guard let drawable = layer.nextDrawable() else { return .missed(.timeout) }
                    return .ready(drawable)
                }, present: { frame, drawable in
                    if let nativeCompositor {
                        guard renderer.present(frame: frame, drawable: drawable, compositor: nativeCompositor,
                                               runtime: runtime, dt: frameTiming.delta,
                                               updateMilliseconds: frameTiming.updateMilliseconds, synchronized: false) != nil
                        else { return .missed(.outdated, stepped: true) }
                        drawableUsage.notePresented(used: previousReadsDrawable)
                        return .presented
                    }
                    let adjusted = runtime.frameForTarget(frame, width: drawable.texture.width,
                                                          height: drawable.texture.height)
                    return submitted(renderer.draw(frame: adjusted, to: drawable), custom: false)
                })
            }
            #endif
            if customScene == nil {
                _ = FrameStageEmitter.withStage(.runtime) { runtime.frame(at: now) }
                frameTiming.didUpdate(runtime, at: now)
            }
            return .presented
        }
    }

    func evaluateFrame(
        at now: Double, presenter: AnyObject, forceRedraw: Bool,
        submittedAt: Double? = nil, adapter: DisplayGpuAdapter? = nil,
        releaseSpare: () -> Void = {},
        present: (RefScene?) throws -> EmbedPresentation
    ) rethrows -> EmbedFrame {
        guard !detached, !suspended, !drawing else {
            return EmbedFrame(drew: false, animating: false, wakeAfterSecs: nil, cpuUs: 0)
        }
        drawing = true
        // A caller-owned GL target can replace the current surface. Bind
        // its glyph policy before evaluating any view or compositor hook.
        if lastPresenter !== presenter, let adapter = adapter ?? attachedAdapter {
            runtime.installGpuTier(adapter)
        }
        let sequence = observability?.wantsStages == true ? stageSequence : nil
        if sequence != nil { stageSequence &+= 1 }
        let stages = observability?.scopeStages(seq: sequence) ?? FrameStageEmitter.maskOuterScope()
        defer {
            runtime.embedFrameClock = nil
            stages.end()
            drawing = false
        }
        let startNs = RuneExecutionContext.uptimeNanoseconds
        let customScene = compositorHook.flatMap { hook in
            runtime.withTurnRead { _ in hook(runtime, now) }
        }
        let wakeDue = scheduledWake.map { now >= $0 } ?? false
        let compositorActive = nativeCompositor?.isAnimating == true
        let shouldDraw = forceRedraw || lastPresenter !== presenter || wakeDue || !hasRenderedFirstFrame
            || runtime.hasPendingCommit || runtime.isAnimating || runtime.hasPendingInput || runtime.livePending
            || runtime.poll != nil || customScene != nil || compositorActive
        var drew = false
        var retry = false
        if shouldDraw {
            // Even a post-step timeout consumed the runtime's dirty flag. Retry
            // the draw without dispatching input again on this same host turn.
            hasRenderedFirstFrame = false
            if nativeCompositor != nil { compositorNeedsRelease = true }
            frameTiming.begin(compositing: compositorActive)
            runtime.embedFrameClock = frameTiming
            let outcome = try present(customScene)
            runtime.embedFrameClock = nil
            switch outcome {
            case .presented:
                surfaceHealth.step(.presented)
                lastPresenter = presenter
                frameTiming.submitted(runtime, at: submittedAt)
                lastPresentationError = nil
                drew = true
                hasRenderedFirstFrame = true
                runtime.finishEmbeddedColdTrim(releaseSurfaces: releaseSpare)
            case .unchanged:
                // The runtime stepped, but surface health, submission timing
                // and post-present callbacks belong to the last actual swap.
                hasRenderedFirstFrame = true
            case .missed(let reason, let stepped):
                retry = surfaceHealth.step(.missed(reason))
                if !stepped && !frameTiming.stepped { _ = runtime.coveredWake(at: now) }
            }
        }
        if !shouldDraw || !frameTiming.flushed { runtime.flushEmbeddedRequests(at: now) }
        scheduledWake = runtime.nextWakeDeadline(after: now)
        let keepTicking = retry || runtime.embeddedFrameNeedsTick || nativeCompositor?.isAnimating == true
        let elapsed = RuneExecutionContext.uptimeNanoseconds &- startNs
        return EmbedFrame(
            drew: drew, animating: keepTicking, wakeAfterSecs: scheduledWake.map { max(0, $0 - now) },
            cpuUs: shouldDraw ? frameTiming.cpuMicroseconds(elapsed: elapsed) : elapsed / 1000
        )
    }

    deinit { releaseCompositorResources() }

    /// Mutates app state directly inside the host's runtime.
    public func update(_ body: (inout State, inout Tx) -> Void) {
        runtime.update(body)
    }
}

#if canImport(CRuneGL)
/// Draws embedded Rune layers into a caller-owned OpenGL 3.3 or OpenGL ES 3 context.
/// The caller binds its framebuffer, invokes `draw`, and presents its own swapchain.
/// Construct, draw and close on the owning thread with the same context current.
public final class OpenGLLayerRenderer {
    public typealias ProcResolver = @convention(c) (UnsafePointer<CChar>?) -> UnsafeMutableRawPointer?
    private let renderer: PortableGLRenderer
    public var adapter: DisplayGpuAdapter { renderer.adapter }

    public init(resolve: @escaping ProcResolver, isGLES: Bool = false,
                shaderSource: ((String) throws -> String)? = nil) throws {
        renderer = try PortableGLRenderer(resolve: resolve, isGLES: isGLES, shaderSource: shaderSource)
        GpuEvents.recordReady(backend: .gl)
    }

    /// Active layer storage, GPU passes, and retained-cache hit and eviction counters.
    public func layerStats() -> LayerStats { renderer.layerStats() }

    /// Measure the optional shader families on the current GL context.
    public func firstUseMs() throws -> [(String, Double)] { try renderer.firstUseMs() }

    /// Limits retained layer texture storage in bytes. Shrinking the budget evicts
    /// entries immediately. A zero budget keeps drawing using transient targets.
    public func setLayerCacheBudget(_ bytes: Int) { renderer.setLayerCacheBudget(bytes) }

    /// Force a redraw when the containing framebuffer has been cleared or replaced.
    @discardableResult
    public func draw<State>(_ host: LayerHost<State>, at time: Double, forceRedraw: Bool = false) throws -> EmbedFrame {
        let frame = try host.evaluateFrame(at: time, presenter: self, forceRedraw: forceRedraw,
                                           adapter: adapter, releaseSpare: {
            host.runtime.trimEmbeddedSpareLayers(renderer)
        }) { customScene in
            let activity: CompositorActivity
            if let customScene {
                activity = .whole
                try renderer.draw(customScene)
            } else {
                let frame = renderer.frame(host.runtime, at: time)
                host.frameTiming.didUpdate(host.runtime, at: time)
                activity = frame.compositorActivity(host.nativeCompositor)
                try renderer.draw(frame, compositor: host.nativeCompositor, runtime: host.runtime, at: time,
                                  updateMilliseconds: host.frameTiming.updateMilliseconds, frameDelta: host.frameTiming.delta,
                                  activity: activity)
            }
            host.runtime.recordPresentedDamage(activity.presentedDamage(renderer.presentedDamageRects()))
            return .presented
        }
        #if os(Linux) || os(Android)
        if renderer.needsSurfaceCompletionPoll && renderer.pollSurfaceCompletions() {
            var next = frame
            next.wakeAfterSecs = min(frame.wakeAfterSecs ?? 0.004, 0.004)
            return next
        }
        #endif
        return frame
    }

    /// Release the GL resources before detaching or destroying the context.
    public func close() { renderer.close() }

    /// Release the CPU-side resources after the driver already destroyed the context.
    public func abandon() { renderer.abandon() }
}
#endif

extension Runtime {
    /// Installs a menu fallback for use with `setInWindowPopupMenus`.
    public func setOnPopupMenu(_ handler: ((inout State, PopupMenuRequest, inout Tx) -> Void)?) {
        onPopupMenu = handler
    }

    /// Route menus through the app even on a platform that supports native menus.
    public func setInWindowPopupMenus(_ enabled: Bool = true) {
        popupFallback.inWindow = enabled
    }

    /// An embedded view has no top-level window. Preserve field menus, queued
    /// haptics and wake deadlines for the caller, and answer unsupported requests.
    func flushEmbeddedRequests(at now: Double) {
        if popupQueue.front?.isFieldMenu == false {
            if usesPopupFallback {
                deliverPopupFallbackAndReleasePointerIfNeeded(at: now)
            } else {
                // Resolving a popup can enqueue a text menu for the native host.
                for _ in 0..<64 {
                    guard popupQueue.front?.isFieldMenu == false, (try? resolvePopup(nil)) != nil else { break }
                }
            }
        }
        let error = FileDialogError("native file dialogs are unsupported in embedded views")
        if let request = takeFileDialog() { answerFileDialog(request.id, .failure(error)) }
        if let request = takePhotoPicker() { answerPhotoPicker(request.id, .failure(.unsupported)) }
        for request in takeOpenFiles() {
            _ = resolveOpenFiles(request.id, result: .failure(error), at: now)
        }
        if !shareSheets { refuseShare("share sheets are unsupported in embedded views") }
        refuseUserPresence()
        _ = takeUserCloseRequest()
        ignoreMinimize("an embedded layer")
        _ = takeWindowFrameRequest()
        _ = takeWindowOpacityRequest()
        _ = takeFullScreenRequest()
        toggleMaximizedRequested = false
        closeWindowRequested = false
        quitRequested = false
        relaunchRequested = false
    }
}

extension LayerHost {
    /// Connect the platform clipboard unless the runtime has its own clipboard.
    @discardableResult
    public func withSystemClipboard() -> Self {
        if runtime.boundClipboard == nil { runtime.useClipboard(.shared) }
        return self
    }

    /// Haptics remain with the host so it can play them on the correct view.
    public func takeHaptics() -> [Haptic] { runtime.takeHaptics() }

    /// Use a typed compositor for native or caller-supplied GPU drawables.
    @discardableResult
    public func withCompositor<C: Compositor>(_ compositor: C) -> Self where C.State == State {
        releaseCompositorResources()
        compositorHook = nil
        nativeCompositor = AnyCompositor(compositor)
        hasRenderedFirstFrame = false
        return self
    }

    private func releaseCompositorResources() {
        guard compositorNeedsRelease, let nativeCompositor else { return }
        compositorNeedsRelease = false
        #if canImport(CRuneGL) && (os(Linux) || os(Windows) || os(Android))
        if let nativeSurface {
            nativeSurface.releaseCompositorResources { nativeCompositor.releaseGpu() }
            return
        }
        #endif
        nativeCompositor.releaseGpu()
    }

    /// Return CPU and GPU scratch allocations without acquiring a drawable.
    /// A full trim invalidates retained image regions for the next draw.
    public func trimMemory(all: Bool = false) {
        guard !drawing else { return }
        if all { hasRenderedFirstFrame = false }
        runtime.trimEmbeddedMemory(all: all) {
            #if canImport(Metal) && canImport(QuartzCore)
            renderer?.giveBack(all: all)
            #endif
            #if canImport(CRuneGL) && (os(Linux) || os(Windows) || os(Android))
            nativeSurface?.trimMemory(all: all)
            #endif
        }
    }

    /// Detach on the UI thread between frames, before destroying the native
    /// window. The runtime, app state and installed hooks survive reattachment.
    public func detachSurface() {
        guard !drawing, !detached else { return }
        detached = true
        suspended = true
        releaseCompositorResources()
        runtime.setRenderTier(nil)
        runtime.resetShaderStatuses()
        #if canImport(CRuneGL) && (os(Linux) || os(Windows) || os(Android))
        nativeSurface = nil
        #endif
        #if canImport(Metal) && canImport(QuartzCore)
        renderer = nil
        layer = nil
        #endif
        frameTiming = EmbedFrameClock()
        scheduledWake = nil
        hasRenderedFirstFrame = false
        lastPresenter = nil
    }

    private func attached(viewport: Vec2, scale: Float, limit: UInt32) {
        configureEmbedAlpha()
        if let attachedAdapter { runtime.installGpuTier(attachedAdapter) }
        maxDimension = limit
        detached = false
        suspended = true
        lastPresentationError = nil
        surfaceHealth.step(.resized)
        resize(viewport: viewport, scale: scale)
    }

    #if canImport(Metal) && canImport(QuartzCore)
    /// Replace the drawable without restarting the app or its setup callback.
    public func attachCoreAnimationLayer(_ layer: CAMetalLayer, viewport: Vec2, scale: Float) throws {
        guard !drawing else { throw EmbedSurfaceError("cannot replace a surface during a frame") }
        let next = try Self.prepareRenderer(for: layer)
        installLayer(layer, renderer: next, viewport: viewport, scale: scale)
    }

    private static func prepareRenderer(for layer: CAMetalLayer) throws -> MetalRenderer {
        guard let device = layer.device ?? MetalAdapterPicker.select() else {
            throw EmbedSurfaceError("Metal is unavailable")
        }
        return try MetalRenderer.makeWindowRenderer(device: device)
    }

    private func installLayer(_ layer: CAMetalLayer, renderer next: MetalRenderer, viewport: Vec2, scale: Float) {
        next.matchWindowLayers(wide: runtime.edrWideColor)
        if hasSurface { detachSurface() }
        self.layer = layer
        renderer = next
        layer.device = next.device
        let count = WindowPresentMode.drawableCount(frameLatency: config.frameLatency)
        if layer.maximumDrawableCount != count { layer.maximumDrawableCount = count }
        layer.isOpaque = !isTransparent
        MetalWindowColor(layer, wide: runtime.edrWideColor, srgbBlend: runtime.srgbBlend,
                         depth: runtime.wideColorDepth()).apply(to: layer)
        drawableUsage.reset()
        previousReadsDrawable = false
        layer.framebufferOnly = true
        attached(viewport: viewport, scale: scale, limit: 16_384)
    }

    public static func fromCoreAnimationLayerApp(
        _ layer: CAMetalLayer?, app: App<State>, viewport: Vec2,
        scale: Float, dark: Bool = true, wake: Waker = Waker()
    ) throws(EmbedError) -> LayerHost<State> {
        try fromCoreAnimationLayerAppWithOptions(layer, app: app, viewport: viewport, scale: scale,
                                                 dark: dark, wake: wake, options: .default)
    }

    public static func fromCoreAnimationLayerAppWithOptions(
        _ layer: CAMetalLayer?, app: App<State>, viewport: Vec2,
        scale: Float, dark: Bool = true, wake: Waker = Waker(), options: LayerHostOptions
    ) throws(EmbedError) -> LayerHost<State> {
        guard let layer else { throw .surface("null CAMetalLayer pointer") }
        return try EmbedError.wrapping {
            let renderer = try prepareRenderer(for: layer)
            let host = LayerHost(app: app, viewport: viewport, scale: scale, dark: dark, options: options, waker: wake)
            host.installLayer(layer, renderer: renderer, viewport: viewport, scale: scale)
            return host
        }
    }

    public static func fromCoreAnimationLayerWithOptions(
        _ layer: CAMetalLayer?, spec: AppSpec<State>, state: State, viewport: Vec2,
        scale: Float, dark: Bool = true, wake: Waker = Waker(), options: LayerHostOptions
    ) throws(EmbedError) -> LayerHost<State> {
        guard let layer else { throw .surface("null CAMetalLayer pointer") }
        return try EmbedError.wrapping {
            var spec = spec
            spec.makeState = { state }
            let config = EmbedHostConfig(transparentBackground: options.isTransparent, initialSize: viewport,
                                         frameLatency: options.requestedFrameLatency)
            return try LayerHost(layer: layer, spec: spec, scale: scale, dark: dark, config: config, waker: wake)
        }
    }

    public static func fromCoreAnimationLayer(
        _ layer: CAMetalLayer, spec: AppSpec<State>, state: State, viewport: Vec2,
        scale: Float, dark: Bool = true, wake: Waker = Waker()
    ) throws -> LayerHost<State> {
        var spec = spec
        spec.makeState = { state }
        let host = try LayerHost(spec: spec, scale: scale, dark: dark,
                                 config: EmbedHostConfig(initialSize: viewport), waker: wake)
        try host.attachCoreAnimationLayer(layer, viewport: viewport, scale: scale)
        return host
    }
    #endif
}

#if canImport(CRuneGL) && (os(Linux) || os(Windows) || os(Android))
extension LayerHost {
    private static func fromTarget(
        _ target: EmbedNativeTarget, spec: AppSpec<State>, state: State, viewport: Vec2, scale: Float,
        dark: Bool, wake: Waker, options: LayerHostOptions = .default
    ) throws -> LayerHost<State> {
        let initial = EmbedViewport(viewport, scale: scale, maxDimension: 16_384)
        let surface = try NativeLayerSurface(target, viewport: initial, transparent: options.isTransparent)
        // No app callbacks run until validation and graphics initialization succeed.
        var spec = spec
        spec.makeState = { state }
        let config = EmbedHostConfig(transparentBackground: options.isTransparent, initialSize: initial.logical,
                                     frameLatency: options.requestedFrameLatency)
        let host = LayerHost(spec: spec, scale: initial.scale, dark: dark, config: config, waker: wake)
        host.nativeSurface = surface
        host.attached(viewport: viewport, scale: scale, limit: surface.maxDimension)
        return host
    }

    private static func fromTarget(
        _ target: EmbedNativeTarget, app: App<State>, viewport: Vec2, scale: Float,
        dark: Bool, wake: Waker, options: LayerHostOptions
    ) throws -> LayerHost<State> {
        let initial = EmbedViewport(viewport, scale: scale, maxDimension: 16_384)
        let surface = try NativeLayerSurface(target, viewport: initial,
            transparent: options.isTransparent || app.windowOptionsValue.transparent)
        let host = LayerHost(app: app, viewport: viewport, scale: scale, dark: dark, options: options, waker: wake)
        host.nativeSurface = surface
        host.attached(viewport: viewport, scale: scale, limit: surface.maxDimension)
        return host
    }

    private func attachTarget(_ target: EmbedNativeTarget, viewport: Vec2, scale: Float) throws {
        guard !drawing else { throw EmbedSurfaceError("cannot replace a surface during a frame") }
        guard nativeSurface?.lost != true else {
            throw EmbedSurfaceError("embedded GPU device was lost; recreate LayerHost")
        }
        // An EGL window must be released before binding another swap chain to it.
        detachSurface()
        let next = try NativeLayerSurface(target, viewport: EmbedViewport(
            viewport, scale: scale, maxDimension: maxDimension
        ), transparent: isTransparent)
        nativeSurface = next
        attached(viewport: viewport, scale: scale, limit: next.maxDimension)
    }

    #if os(Android)
    /// Borrow a live ANativeWindow. Call on the UI thread and detach before
    /// the host releases its native window reference.
    public static func fromNativeWindow(
        _ window: UnsafeMutableRawPointer?, spec: AppSpec<State>, state: State, viewport: Vec2,
        scale: Float, dark: Bool = true, wake: Waker = Waker()
    ) throws -> LayerHost<State> {
        try fromTarget(EmbedNativeTarget(nativeWindow: window), spec: spec, state: state,
                       viewport: viewport, scale: scale, dark: dark, wake: wake)
    }

    public static func fromNativeWindowWithOptions(
        _ window: UnsafeMutableRawPointer?, spec: AppSpec<State>, state: State, viewport: Vec2,
        scale: Float, dark: Bool = true, wake: Waker = Waker(), options: LayerHostOptions
    ) throws(EmbedError) -> LayerHost<State> {
        try EmbedError.wrapping {
            try fromTarget(EmbedNativeTarget(nativeWindow: window), spec: spec, state: state,
                           viewport: viewport, scale: scale, dark: dark, wake: wake, options: options)
        }
    }

    /// Borrow an Android window and initialize the configured application once.
    public static func fromNativeWindowApp(
        _ window: UnsafeMutableRawPointer?, app: App<State>, viewport: Vec2,
        scale: Float, dark: Bool = true, wake: Waker = Waker()
    ) throws(EmbedError) -> LayerHost<State> {
        try fromNativeWindowAppWithOptions(window, app: app, viewport: viewport, scale: scale,
                                           dark: dark, wake: wake, options: .default)
    }

    public static func fromNativeWindowAppWithOptions(
        _ window: UnsafeMutableRawPointer?, app: App<State>, viewport: Vec2,
        scale: Float, dark: Bool = true, wake: Waker = Waker(), options: LayerHostOptions
    ) throws(EmbedError) -> LayerHost<State> {
        try EmbedError.wrapping {
            try fromTarget(EmbedNativeTarget(nativeWindow: window), app: app, viewport: viewport,
                           scale: scale, dark: dark, wake: wake, options: options)
        }
    }

    /// Reattach the runtime after SurfaceView recreates its surface.
    public func attachNativeWindow(_ window: UnsafeMutableRawPointer?, viewport: Vec2, scale: Float) throws {
        try attachTarget(EmbedNativeTarget(nativeWindow: window), viewport: viewport, scale: scale)
    }
    #else
    private static var desktopPlatform: EmbedDesktopPlatform {
        #if os(Windows)
        .windows
        #else
        .unix
        #endif
    }

    /// Attach Rune to a live Win32, Xlib, Xcb or Wayland window. The application
    /// owns the event loop, display connection and window. Keep both handles
    /// alive until detaching or releasing this host. Use the window's UI thread
    /// for construction, rendering, reattachment and destruction.
    public static func fromWindowHandle(
        display: EmbedDisplayHandle, window: EmbedWindowHandle, spec: AppSpec<State>, state: State,
        viewport: Vec2, scale: Float, dark: Bool = true, wake: Waker = Waker()
    ) throws -> LayerHost<State> {
        let target = try EmbedNativeTarget(platform: desktopPlatform, display: display, window: window)
        return try fromTarget(target, spec: spec, state: state, viewport: viewport, scale: scale,
                              dark: dark, wake: wake)
    }

    /// The caller retains ownership of both handles. A transparent host must
    /// supply an alpha-capable window, such as an ARGB visual on X11.
    public static func fromWindowHandleWithOptions(
        display: EmbedDisplayHandle, window: EmbedWindowHandle, spec: AppSpec<State>, state: State,
        viewport: Vec2, scale: Float, dark: Bool = true, wake: Waker = Waker(), options: LayerHostOptions
    ) throws(EmbedError) -> LayerHost<State> {
        try EmbedError.wrapping {
            let target = try EmbedNativeTarget(platform: desktopPlatform, display: display, window: window)
            return try fromTarget(target, spec: spec, state: state, viewport: viewport, scale: scale,
                                  dark: dark, wake: wake, options: options)
        }
    }

    /// The caller retains the display and window for the lifetime of the attachment.
    public static func fromWindowHandleApp(
        display: EmbedDisplayHandle, window: EmbedWindowHandle, app: App<State>,
        viewport: Vec2, scale: Float, dark: Bool = true, wake: Waker = Waker()
    ) throws(EmbedError) -> LayerHost<State> {
        try fromWindowHandleAppWithOptions(display: display, window: window, app: app,
                                           viewport: viewport, scale: scale, dark: dark, wake: wake, options: .default)
    }

    /// Either transparent policy requires an alpha-capable native window.
    public static func fromWindowHandleAppWithOptions(
        display: EmbedDisplayHandle, window: EmbedWindowHandle, app: App<State>,
        viewport: Vec2, scale: Float, dark: Bool = true, wake: Waker = Waker(), options: LayerHostOptions
    ) throws(EmbedError) -> LayerHost<State> {
        try EmbedError.wrapping {
            let target = try EmbedNativeTarget(platform: desktopPlatform, display: display, window: window)
            return try fromTarget(target, app: app, viewport: viewport, scale: scale,
                                  dark: dark, wake: wake, options: options)
        }
    }

    /// Validate the handle pair before releasing the current surface. The
    /// lifetime and threading requirements of `fromWindowHandle` still apply.
    public func attachWindowHandle(
        display: EmbedDisplayHandle, window: EmbedWindowHandle, viewport: Vec2, scale: Float
    ) throws {
        let target = try EmbedNativeTarget(platform: Self.desktopPlatform, display: display, window: window)
        try attachTarget(target, viewport: viewport, scale: scale)
    }
    #endif
}
#endif
