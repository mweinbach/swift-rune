// crates/rune/src/window/host/opacity.rs and window/host/lifecycle/transparency.rs
import RuneMotion

extension Tx {
    /// Changes whole-window opacity, using this transaction's motion or
    /// color motion. An instant transaction or reduced motion snaps to target.
    public mutating func setWindowOpacity(_ opacity: Float) { runtimeActions["windowOpacity"] = opacity }

    /// Selects a transparent or opaque drawing surface. A backdrop in the
    /// same transaction is stored before switching the surface.
    public mutating func setWindowTransparent(_ transparent: Bool) { runtimeActions["windowTransparent"] = transparent }

    var hasWindowAppearanceRequest: Bool {
        runtimeActions["windowOpacity"] != nil || runtimeActions["windowTransparent"] != nil || windowBackdropRequest != nil
    }
}

extension App {
    /// Ask the window host for an alpha-capable drawing surface.
    public func transparent(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.windowOptionsValue.transparent = enabled
        return copy
    }
}

extension AppWindowSpec {
    public func transparent(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.options.transparent = enabled
        return copy
    }
}

extension Runtime {
    /// Whether the host has enabled a transparent alpha background.
    public func transparent() -> Bool { windowEffects.transparent }

    /// Select the runtime's drawing mode. Native callers change the surface
    /// through Tx.setWindowTransparent or the window handle first.
    public func setTransparent(_ enabled: Bool) {
        guard windowEffects.transparent != enabled else { return }
        windowEffects.transparent = enabled
        if !enabled { windowEffects.backdropOpaqueFallback = false }
        markNeedsCommit()
    }

    internal func setBackdropOpaqueFallback(_ enabled: Bool) {
        guard windowEffects.backdropOpaqueFallback != enabled else { return }
        windowEffects.backdropOpaqueFallback = enabled
        markNeedsCommit()
    }

    internal func transparentClearColor(root: Color?) -> Color {
        guard windowEffects.backdropOpaqueFallback else { return .transparent }
        if let root, root.a >= 1 { return root }
        return systemDark ? Color(r: 0.16, g: 0.16, b: 0.17, a: 1) : Color(r: 0.96, g: 0.96, b: 0.97, a: 1)
    }

    public func takeWindowOpacityRequest() -> WindowOpacityRequest? {
        defer { windowEffects.pendingOpacity = nil }
        return windowEffects.pendingOpacity
    }

    public func takeWindowTransparentRequest() -> Bool? {
        defer { windowEffects.pendingTransparent = nil }
        return windowEffects.pendingTransparent
    }
}

/// Keep host motion independent of content motion. A window can be fading
/// while its view tree and render surface stay entirely at rest.
final class WindowEffects {
    var pendingAttention: WindowAttentionRequest?
    #if os(macOS)
    let userAttention = WindowUserAttention()
    #endif
    var overlaySizing = OverlayContentSizing()
    var pendingOverlayFit: Vec2?
    let opacity = WindowOpacity()
    var pendingOpacity: WindowOpacityRequest?
    var pendingTransparent: Bool?
    var pendingClickThrough: Bool?
    var transparent = false
    var backdropOpaqueFallback = false
    var requestedBackdrop: WindowBackdrop = .none
    var awaitingBackdropSurface = false
    var needsBackdropSync = false
    #if os(Windows)
    let windowsBackdrop = WindowsWindowBackdrop()
    #elseif os(Linux)
    let wayland = WaylandWindowBackdrop()
    #endif

    /// Explicit transparency wins when both controls arrive in one transaction.
    /// Keep the backdrop request even when the window is currently opaque, and
    /// reconsider only a deferred automatic switch after CPU-to-GPU handover.
    func surfaceTarget(
        requested: WindowBackdrop?, explicit: Bool?, supported: Bool, awaitingGPU: Bool
    ) -> Bool? {
        if let requested {
            requestedBackdrop = requested
            needsBackdropSync = true
        }
        if let explicit {
            awaitingBackdropSurface = false
            return explicit
        }
        guard requested != nil || awaitingBackdropSurface else { return nil }
        awaitingBackdropSurface = false
        guard requestedBackdrop.isActive && !transparent else { return nil }
        if supported { return true }
        awaitingBackdropSurface = awaitingGPU
        return nil
    }
    private var shown = true

    var motionPending: Bool { pendingOpacity != nil || opacity.hasPendingLive }
    var moving: Bool { opacity.isAnimating }
    var hasWork: Bool { motionPending || moving || pendingTransparent != nil || pendingClickThrough != nil }

    func setShown(_ value: Bool) {
        guard value != shown else { return }
        if value { opacity.markNativeDirty() }
        shown = value
        opacity.setWakeVisible(value)
    }

    func bind(_ value: Binding<Float>, at now: Double, reducedMotion: Bool, painting: Bool, waker: Waker? = nil) {
        let wake = waker.map { callback in LiveWake { [weak callback] in callback?.wake() } }
        wake?.visible(shown)
        pendingOpacity = nil
        opacity.bind(value, now: now, reducedMotion: reducedMotion, painting: painting, wake: wake)
    }

    /// Consume a request at the start of the elapsed frame, so a frame move
    /// and a window fade in one transaction start at the same instant.
    func latch(at start: Double, reducedMotion: Bool, painting: Bool) {
        guard let request = pendingOpacity else { return }
        pendingOpacity = nil
        opacity.set(request, now: start, reducedMotion: reducedMotion, painting: painting)
    }

    @discardableResult
    func step(at now: Double, handle: WindowHandle?, reducedMotion: Bool, painting: Bool) -> Float? {
        opacity.takeWake()
        latch(at: now, reducedMotion: reducedMotion, painting: painting)
        let alpha = opacity.step(now: now, reducedMotion: reducedMotion, painting: painting)
        if let alpha { handle?.setOpacityState(alpha) }
        return alpha
    }
}

/// The desktop driver uses the same interface for typed and erased windows.
protocol WindowEffectSource: AnyObject {
    var windowEffects: WindowEffects { get }
    var waker: Waker { get }
    var reducedMotion: Bool { get }
    var currentTime: Double { get }
    func windowBackdrop() -> WindowBackdrop
    func takeWindowBackdrop() -> WindowBackdrop?
    func setWindowBackdrop(_ backdrop: WindowBackdrop)
    func setTransparent(_ enabled: Bool)
    func setSupportedWindowBackdrops(_ backdrops: Set<WindowBackdrop>)
    func windowBackdropSupported(_ backdrop: WindowBackdrop) -> Bool
    func markNeedsCommit(settle: Bool, external: Bool)
}

extension Runtime: WindowEffectSource {}

extension Runtime {
    func applyOffscreenAppearance() {
        if let backdrop = takeWindowBackdrop() { setWindowBackdrop(backdrop) }
        if let on = takeWindowTransparentRequest() { setTransparent(on) }
    }
}

extension WindowEffectSource {
    func receiveWindowEffect(_ request: WindowHandleRequest, at now: Double, painting: Bool) {
        switch request {
        case .opacity(let value):
            windowEffects.pendingOpacity = value
        case .bindOpacity(let value):
            windowEffects.bind(value, at: now, reducedMotion: reducedMotion, painting: painting, waker: waker)
        case .setClickThrough(let on):
            windowEffects.pendingClickThrough = on
        case .setTransparent(let on):
            windowEffects.pendingTransparent = on
        default: break
        }
    }
}

#if os(Linux) || os(Windows)
#if os(Linux)
import CRuneLinux
#else
import CRuneWin32
#endif

extension Runtime {
    @MainActor
    func applyDesktopWindowEffects(_ window: OpaquePointer, handle: WindowHandle, at now: Double,
                                   shown: Bool, painting: Bool) {
        windowEffects.setShown(shown)
        #if os(Windows)
        let animate = shown && (painting || windowEffects.opacity.isZeroAlpha)
        #else
        // SDL2 Linux follows the Rust desktop driver. It implements input
        // pass-through at zero but does not animate an unsupported native alpha.
        let animate = false
        #endif
        if let alpha = windowEffects.step(at: now, handle: handle, reducedMotion: reducedMotion, painting: animate) {
            #if os(Windows)
            _ = rune_win_window_opacity(window, WindowOpacity.alpha(alpha), alpha <= 0 ? 1 : 0)
            #else
            _ = rune_linux_zero_opacity(window, alpha <= 0 ? 1 : 0)
            #endif
        }
        let request = takeWindowBackdrop()
        let explicit = takeWindowTransparentRequest()
        let wanted = request ?? windowEffects.requestedBackdrop
        #if os(Windows)
        let dwm = windowEffects.windowsBackdrop
        if dwm.observe(window, cpu: rendererKind() == .cpu, dark: systemDark) {
            windowEffects.needsBackdropSync = true
            setSupportedWindowBackdrops(dwm.supported(transparent: transparent()))
        }
        let waitingForGPU = dwm.waitingForVisual
        #else
        let waitingForGPU = rendererKind() == .cpu
        let wayland = windowEffects.wayland
        if wayland.observe(window, requested: wanted, transparent: transparent(), cpu: waitingForGPU,
                           enablingAlpha: explicit == true) {
            setSupportedWindowBackdrops(wayland.supported)
            windowEffects.needsBackdropSync = true
        }
        #endif
        guard request != nil || explicit != nil || windowEffects.awaitingBackdropSurface
            || windowEffects.needsBackdropSync else { return }
        let target = windowEffects.surfaceTarget(
            requested: request, explicit: explicit, supported: windowBackdropSupported(wanted),
            awaitingGPU: waitingForGPU
        )
        if let target, target != transparent() {
            #if os(Windows)
            let changed = rune_win_surface_transparent(window, target ? 1 : 0) != 0
            #else
            let changed = rune_linux_surface_transparent(window, target)
            #endif
            if changed {
                setTransparent(target)
                windowEffects.needsBackdropSync = true
            }
        }
        guard windowEffects.needsBackdropSync else { return }
        windowEffects.needsBackdropSync = false
        #if os(Windows)
        dwm.frame.isOverlay = nativeOverlay
        let outcome = dwm.synchronize(window, requested: wanted, transparent: transparent())
        setSupportedWindowBackdrops(dwm.supported(transparent: transparent()))
        setWindowBackdrop(outcome.active)
        setBackdropOpaqueFallback(outcome.opaqueFallback)
        #else
        let materials = wayland.materialsEnabled
        let outcome = wayland.synchronize(transparent: transparent(), overlay: nativeOverlay)
        setWindowBackdrop(outcome.active)
        setBackdropOpaqueFallback(outcome.opaqueFallback)
        if materials != outcome.materialBlurEnabled || outcome.needsCommit { markNeedsCommit() }
        #endif
    }
}
#endif
