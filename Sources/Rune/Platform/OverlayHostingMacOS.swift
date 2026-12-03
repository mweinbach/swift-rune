import Foundation
import RuneMotion
import RuneRef

#if os(macOS)
import AppKit
import Metal
import QuartzCore

// MARK: - Shared NSEvent -> Rune Input Bridge

enum RuneNSEventBridge {
    static func mods(for event: NSEvent) -> Mods {
        let f = event.modifierFlags
        return Mods(
            shift: f.contains(.shift),
            ctrl: f.contains(.control),
            alt: f.contains(.option),
            cmd: f.contains(.command),
            logo: f.contains(.command)
        )
    }

    @MainActor
    static func localPoint(in view: NSView, from event: NSEvent) -> Vec2 {
        let p = view.convert(event.locationInWindow, from: nil)
        return Vec2(Float(p.x), Float(p.y))
    }

    static func pointerButton(from event: NSEvent) -> PointerButton {
        switch event.buttonNumber {
        case 0: return .primary
        case 1: return .secondary
        default: return .middle
        }
    }

    static func makeKeyEvent(from event: NSEvent, includeModifierKeys: Bool = false) -> KeyEvent? {
        let m = mods(for: event)
        let key: Key
        switch event.keyCode {
        case 36, 76: key = .enter
        case 48: key = .tab
        case 53: key = .escape
        case 51: key = .backspace
        case 117: key = .delete
        case 49: key = .space
        case 123: key = .arrowLeft
        case 124: key = .arrowRight
        case 126: key = .arrowUp
        case 125: key = .arrowDown
        case 115: key = .home
        case 119: key = .end
        case 116: key = .pageUp
        case 121: key = .pageDown
        default:
            let chars = event.characters ?? ""
            let ign = event.charactersIgnoringModifiers ?? chars
            if m.cmd, ign.count == 1, let ch = ign.lowercased().first {
                key = .command(ch)
            } else if !chars.isEmpty {
                key = .text(chars)
            } else if includeModifierKeys {
                key = .text("")
            } else {
                return nil
            }
        }
        return KeyEvent(key: key, mods: m)
    }
}

// MARK: - Hit Region Filtering (`platform/macos/pointer.rs`)

public struct RuneOverlayHitTester: Sendable {
    public var input: OverlayInput
    public var interactive: Bool
    public var regions: [MotionRect]

    public init(input: OverlayInput = .legacy, interactive: Bool = false, regions: [MotionRect] = []) {
        self.input = input
        self.interactive = interactive
        self.regions = regions
    }

    public var resolvedInput: OverlayInput {
        input.resolved(interactive: interactive)
    }

    public func shouldIntercept(at point: Vec2) -> Bool {
        switch resolvedInput {
        case .none, .legacy:
            return resolvedInput == .all
        case .all:
            return true
        case .regions:
            return regions.contains { rect in
                point.x >= rect.x &&
                    point.y >= rect.y &&
                    point.x < rect.x + rect.width &&
                    point.y < rect.y + rect.height
            }
        }
    }
}

// MARK: - Overlay NSPanel (`RuneOverlayPanel`)

/// Floating overlay `NSPanel` with configurable key focus and occlusion override (`platform/macos.rs`).
public final class RuneOverlayPanel: NSPanel {
    public var allowsKeyFocus: Bool = false
    public var drawsOccludedOverride: Bool = false

    override public var canBecomeKey: Bool {
        allowsKeyFocus
    }

    override public var canBecomeMain: Bool {
        false
    }

    override public func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }

    override public var occlusionState: NSWindow.OcclusionState {
        if drawsOccludedOverride {
            return .visible
        }
        return super.occlusionState
    }
}

// MARK: - Metal Content View (`RuneOverlayMetalView`)

@MainActor
public final class RuneOverlayMetalView<State>: NSView {
    private let metalLayer = CAMetalLayer()
    private var materialHost: RuneMaterialHost?
    private var renderer: MetalRenderer?
    fileprivate var deviceName: String? { renderer?.device.name }
    private let startTime: CFTimeInterval
    private var trackingAreaRef: NSTrackingArea?
    private(set) var submittedFrames: UInt64 = 0
    private(set) var lastFrameWasUnchanged = false
    private var settledFrame: SettledWindowFrame?
    private var lastFrameTime: Double = 0

    public var hitTester = RuneOverlayHitTester()
    public var includeModifierKeys: Bool = false

    var onEvaluateFrame: ((_ nowSeconds: Double, _ settle: Bool, _ renderer: MetalRenderer,
                           _ nativeMaterials: Bool) -> (frame: RenderFrame, regions: [MotionRect], isAnimating: Bool)?)?
    var onPresentFrame: ((RenderFrame, CAMetalDrawable, MetalRenderer, Double, Double, Bool) -> Bool)?
    var onPointerMove: ((_ point: Vec2, _ mods: Mods, _ nowSeconds: Double) -> Void)?
    var onPointerExit: ((_ nowSeconds: Double) -> Void)?
    var onPointerDown: ((_ point: Vec2, _ button: PointerButton, _ mods: Mods, _ nowSeconds: Double) -> Void)?
    var onPointerUp: ((_ point: Vec2, _ button: PointerButton, _ mods: Mods, _ nowSeconds: Double) -> Void)?
    var onPointerReleaseLost: ((_ point: Vec2, _ nowSeconds: Double) -> Void)?
    var onWheel: ((_ event: WheelEvent, _ point: Vec2, _ nowSeconds: Double) -> Void)?
    var onMagnify: ((_ delta: Float, _ point: Vec2, _ phase: GesturePhase, _ nowSeconds: Double) -> Void)?
    var onRotate: ((_ degrees: Float, _ point: Vec2, _ phase: GesturePhase, _ nowSeconds: Double) -> Void)?
    var onSmartMagnify: ((_ point: Vec2, _ nowSeconds: Double) -> Void)?
    var onKeyDown: ((_ event: KeyEvent, _ nowSeconds: Double) -> Bool)?
    var onAppearanceChanged: ((_ isDark: Bool) -> Void)?
    var onNeedsResyncGeometry: ((_ width: Float, _ height: Float, _ scale: Float) -> Void)?
    var onWindowOrigin: ((MacOSWindowOrigin?) -> Void)?
    private var originWatch: MacOSWindowOriginWatch?
    public private(set) var presentedOnce: Bool = false
    internal var frameDamage = FrameDamage()
    var onFailure: ((_ message: String) -> Void)?
    weak var pointerState: OverlayPointerState?
    var onRegionsUpdated: (([MotionRect]) -> Void)?
    /// nil while there is pending work, infinity if no future timer is armed.
    var restingDeadline: ((_ frameTime: Double) -> Double?)?
    var onSyncPassthrough: (() -> Void)?
    var onAfterFrame: ((RuneOverlayMetalView<State>) -> Void)?

    public convenience init(frame: NSRect, srgbBlend: Bool = true) {
        self.init(frame: frame, srgbBlend: srgbBlend, screen: NSScreen.main)
    }

    init(frame: NSRect, srgbBlend: Bool, screen: NSScreen?, startTime: CFTimeInterval = CACurrentMediaTime()) {
        self.startTime = startTime
        super.init(frame: frame)
        self.wantsLayer = true
        metalLayer.pixelFormat = .bgra8Unorm_srgb
        metalLayer.framebufferOnly = false
        metalLayer.isOpaque = false
        metalLayer.backgroundColor = NSColor.clear.cgColor
        metalLayer.contentsScale = NSScreen.main?.backingScaleFactor ?? 2.0
        do {
            let r = try MetalRenderer(device: MetalAdapterPicker.forScreen(screen))
            self.renderer = r
            metalLayer.device = r.device
        } catch {
            self.renderer = nil
            self.layer = metalLayer
            onFailure?("overlay MetalRenderer init failed: \(error.localizedDescription)")
            return
        }
        self.layer = metalLayer
        MacOSMetalLayerSurface.pinContentsTopLeft(metalLayer)
        _ = srgbBlend
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public var hasRenderer: Bool { renderer != nil }

    override public var isFlipped: Bool { true }
    override public var acceptsFirstResponder: Bool { true }

    override public func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        guard bounds.contains(local) else { return nil }
        guard hitTester.shouldIntercept(at: Vec2(Float(local.x), Float(local.y))) else {
            return nil
        }
        return super.hitTest(point)
    }

    override public func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let old = trackingAreaRef {
            removeTrackingArea(old)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override public func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        syncDrawableGeometry()
    }

    override public func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        originWatch = MacOSWindowOriginWatch(window: window) { [weak self] origin in self?.onWindowOrigin?(origin) }
    }

    override public func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        syncDrawableGeometry()
    }

    override public func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        let name = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua])
        onAppearanceChanged?(name == .darkAqua)
    }

    public func syncDrawableGeometry() {
        let scale = Float(window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0)
        let w = Float(max(1, bounds.width))
        let h = Float(max(1, bounds.height))
        metalLayer.contentsScale = CGFloat(scale)
        metalLayer.drawableSize = CGSize(width: CGFloat(w * scale), height: CGFloat(h * scale))
        frameDamage.reset()
        onNeedsResyncGeometry?(w, h, scale)
    }

    /// Configures `CAMetalLayer` color space, EDR wide-color, vsync, and drawable latency (`#2087`, `#2195`, `#2251`, `#2773`).
    public func configureSurface(
        colorSpace: MacColorSpace,
        wideColor: Bool,
        vsync: Bool,
        frameLatency: UInt32?
    ) {
        metalLayer.displaySyncEnabled = vsync
        if let latency = frameLatency {
            let count = Int(min(max(latency, 1), 2)) + 1
            metalLayer.maximumDrawableCount = count
        }
        if wideColor {
            metalLayer.wantsExtendedDynamicRangeContent = true
            metalLayer.colorspace = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)
        } else {
            metalLayer.wantsExtendedDynamicRangeContent = false
            switch colorSpace {
            case .srgb:
                metalLayer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
            case .unmanaged:
                metalLayer.colorspace = nil
            }
        }
    }

    /// Shrinks `CAMetalLayer.drawableSize` to 1×1 while hidden so Core Animation frees full-size drawables (`#2687`),
    /// and resets retained loop-only damage state (`#3081`).
    public func shrinkDrawableForHide() {
        metalLayer.drawableSize = CGSize(width: 1, height: 1)
        presentedOnce = false
        frameDamage.reset()
        renderer?.releaseDamageRetained()
    }

    /// Resets surface damage & first-surface-frame tracking when the overlay is hidden or occluded (`#3081`).
    public func resetDamageForSurfaceChange() {
        presentedOnce = false
        frameDamage.reset()
    }

    public func nowSeconds() -> Double {
        CACurrentMediaTime() - startTime
    }

    @discardableResult
    public func renderFrame(settle: Bool = false, visible: Bool = true, drawing: Bool = true,
                            targetTimestamp: CFTimeInterval? = nil, quietTimer: Bool = false) -> OverlaySurfaceSnapshot {
        lastFrameWasUnchanged = false
        let scale = Float(window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0)
        let w = Float(max(1, bounds.width))
        let h = Float(max(1, bounds.height))
        metalLayer.contentsScale = CGFloat(scale)
        let pxW = max(1, Int((w * scale).rounded()))
        let pxH = max(1, Int((h * scale).rounded()))
        if Int(metalLayer.drawableSize.width) != pxW || Int(metalLayer.drawableSize.height) != pxH {
            metalLayer.drawableSize = CGSize(width: pxW, height: pxH)
        }

        let evaluationStart = CACurrentMediaTime()
        let frameTime = max(lastFrameTime, (targetTimestamp ?? evaluationStart) - startTime)
        lastFrameTime = frameTime
        let materialMode = MaterialMode.launchMode
        guard let renderer,
              var result = onEvaluateFrame?(frameTime, settle, renderer, window?.isOpaque == false && materialMode != .fallback)
        else {
            return OverlaySurfaceSnapshot(
                frameCount: submittedFrames,
                pixelWidth: pxW,
                pixelHeight: pxH,
                backingScale: scale,
                srgbBlend: true,
                isVisible: visible,
                isDrawing: drawing,
                isAnimating: false
            )
        }

        result.frame.clearColor = .zero
        let format: MTLPixelFormat = result.frame.srgbBlend ? .bgra8Unorm : .bgra8Unorm_srgb
        if metalLayer.pixelFormat != format { metalLayer.pixelFormat = format }
        hitTester.regions = result.regions
        pointerState?.regions = result.regions
        onRegionsUpdated?(result.regions)

        let deadline = visible && !result.isAnimating ? restingDeadline?(frameTime) : nil
        let saveFrame = deadline?.isFinite == true
        let candidate = deadline != nil && (quietTimer || saveFrame) ? SettledWindowFrame(result.frame, scale: scale) : nil
        lastFrameWasUnchanged = quietTimer && candidate != nil && candidate == settledFrame
        settledFrame = nil
        if lastFrameWasUnchanged {
            if saveFrame { settledFrame = candidate }
        } else if bounds.width > 0, bounds.height > 0,
                  metalLayer.drawableSize.width > 0, metalLayer.drawableSize.height > 0,
                  let drawable = metalLayer.nextDrawable() {
            let updateMs = (CACurrentMediaTime() - evaluationStart) * 1000
            let submitted = RuneMaterialHost.present(host: &materialHost, draws: result.frame.materials, in: self,
                                                     layer: metalLayer, scale: CGFloat(scale), mode: materialMode) { synced -> Bool in
                if let onPresentFrame { return onPresentFrame(result.frame, drawable, renderer, frameTime, updateMs, synced) }
                if case let .failure(error) = renderer.draw(frame: result.frame, to: drawable, synchronized: synced) {
                    onFailure?(error.localizedDescription)
                    return false
                }
                return true
            }
            if submitted {
                submittedFrames &+= 1
                presentedOnce = true
                if saveFrame { settledFrame = candidate }
            }
            _ = renderer.damageDrawn()
        }
        if visible {
            onAfterFrame?(self)
        }
        return OverlaySurfaceSnapshot(
            frameCount: submittedFrames,
            pixelWidth: pxW,
            pixelHeight: pxH,
            backingScale: scale,
            srgbBlend: result.frame.srgbBlend,
            isVisible: visible,
            isDrawing: drawing,
            isAnimating: result.isAnimating
        )
    }

    fileprivate func forgetSettledFrame() {
        settledFrame = nil
    }

    public func releaseGpuResources() {
        forgetSettledFrame()
        renderer = nil
        metalLayer.device = nil
        metalLayer.sublayers = nil
    }

    override public func mouseMoved(with event: NSEvent) {
        let now = nowSeconds()
        let m = RuneNSEventBridge.mods(for: event)
        if let lost = pointerState?.takeLostBeforePosition() {
            if let onPointerReleaseLost {
                onPointerReleaseLost(lost, now)
            } else {
                onPointerUp?(lost, .primary, m, now)
            }
        }
        onPointerMove?(RuneNSEventBridge.localPoint(in: self, from: event), m, now)
    }

    override public func mouseExited(with event: NSEvent) {
        onPointerExit?(nowSeconds())
    }

    override public func mouseDragged(with event: NSEvent) {
        let now = nowSeconds()
        let m = RuneNSEventBridge.mods(for: event)
        if let lost = pointerState?.takeLostBeforePosition() {
            if let onPointerReleaseLost {
                onPointerReleaseLost(lost, now)
            } else {
                onPointerUp?(lost, .primary, m, now)
            }
        }
        onPointerMove?(RuneNSEventBridge.localPoint(in: self, from: event), m, now)
    }

    override public func rightMouseDragged(with event: NSEvent) {
        onPointerMove?(RuneNSEventBridge.localPoint(in: self, from: event), RuneNSEventBridge.mods(for: event), nowSeconds())
    }

    override public func otherMouseDragged(with event: NSEvent) {
        onPointerMove?(RuneNSEventBridge.localPoint(in: self, from: event), RuneNSEventBridge.mods(for: event), nowSeconds())
    }

    override public func mouseDown(with event: NSEvent) {
        let now = nowSeconds()
        let m = RuneNSEventBridge.mods(for: event)
        let local = RuneNSEventBridge.localPoint(in: self, from: event)
        let edge = pointerState?.takeEdge(down: true)
        if let lost = edge?.lostRelease {
            if let onPointerReleaseLost {
                onPointerReleaseLost(lost, now)
            } else {
                onPointerUp?(lost, .primary, m, now)
            }
        }
        onPointerDown?(edge?.point ?? local, .primary, m, now)
        onSyncPassthrough?()
    }

    override public func mouseUp(with event: NSEvent) {
        let now = nowSeconds()
        let m = RuneNSEventBridge.mods(for: event)
        let local = RuneNSEventBridge.localPoint(in: self, from: event)
        let edge = pointerState?.takeEdge(down: false)
        if let lost = edge?.lostRelease {
            if let onPointerReleaseLost {
                onPointerReleaseLost(lost, now)
            } else {
                onPointerUp?(lost, .primary, m, now)
            }
        }
        onPointerUp?(edge?.point ?? local, .primary, m, now)
        pointerState?.released()
        onSyncPassthrough?()
    }

    override public func rightMouseDown(with event: NSEvent) {
        onPointerDown?(
            RuneNSEventBridge.localPoint(in: self, from: event),
            .secondary,
            RuneNSEventBridge.mods(for: event),
            nowSeconds()
        )
    }

    override public func rightMouseUp(with event: NSEvent) {
        onPointerUp?(
            RuneNSEventBridge.localPoint(in: self, from: event),
            .secondary,
            RuneNSEventBridge.mods(for: event),
            nowSeconds()
        )
    }

    override public func otherMouseDown(with event: NSEvent) {
        onPointerDown?(
            RuneNSEventBridge.localPoint(in: self, from: event),
            PointerButton.fromAppKit(buttonNumber: event.buttonNumber),
            RuneNSEventBridge.mods(for: event),
            nowSeconds()
        )
    }

    override public func otherMouseUp(with event: NSEvent) {
        onPointerUp?(
            RuneNSEventBridge.localPoint(in: self, from: event),
            PointerButton.fromAppKit(buttonNumber: event.buttonNumber),
            RuneNSEventBridge.mods(for: event),
            nowSeconds()
        )
    }

    override public func scrollWheel(with event: NSEvent) {
        let wev = WheelDistance.appKitEvent(event)
        onWheel?(wev, RuneNSEventBridge.localPoint(in: self, from: event), nowSeconds())
    }

    override public func magnify(with event: NSEvent) {
        onMagnify?(
            Float(event.magnification),
            RuneNSEventBridge.localPoint(in: self, from: event),
            RuneMetalHostView<State>.gesturePhase(from: event.phase),
            nowSeconds()
        )
    }

    override public func rotate(with event: NSEvent) {
        onRotate?(
            Float(event.rotation),
            RuneNSEventBridge.localPoint(in: self, from: event),
            RuneMetalHostView<State>.gesturePhase(from: event.phase),
            nowSeconds()
        )
    }

    override public func smartMagnify(with event: NSEvent) {
        onSmartMagnify?(RuneNSEventBridge.localPoint(in: self, from: event), nowSeconds())
    }

    override public func keyDown(with event: NSEvent) {
        if let kev = RuneNSEventBridge.makeKeyEvent(from: event, includeModifierKeys: includeModifierKeys),
           onKeyDown?(kev, nowSeconds()) == true {
            return
        }
        super.keyDown(with: event)
    }
}

// MARK: - macOS Overlay Host Controller (`platform/macos.rs`, `platform/macos/presentation.rs`)

@MainActor
public final class RuneOverlayMacOSHost<State> {
    public private(set) var panel: RuneOverlayPanel?
    public private(set) var metalView: RuneOverlayMetalView<State>?
    public private(set) var presence: MacOSPanelPresence
    public private(set) var lastDisplayId: UInt32?
    public private(set) var capabilities: OverlayCapabilities
    public private(set) var surfaceDescription: String?
    public let pointerState = OverlayPointerState()

    private lazy var displayLink = MacOSDisplayLinkDriver { [weak self] in self?.frameOpportunity() }
    var clockOrigin = CACurrentMediaTime()
    private var lastFramelessPoll = -Double.infinity
    private var occlusionObserver: NSObjectProtocol?
    private var frameRequested = false
    private var quietTimerRequested = false
    private var retryAt: Double?
    private var retryDelay = 1.0 / 60.0
    private var holdDeadlineTimer: Timer?
    private var globalMouseMonitor: Any?
    private var localMouseMonitor: Any?
    private let fnKeyMonitor = FnKeyMonitor()

    public var resolvedPlacementSize: Vec2
    public var overlayPlacement: OverlayGeometry.Placement
    public var options: OverlayOptions
    public var releaseWhenHidden: Bool
    public var onCreated: ((OverlayCreated) -> Void)?
    public var onFailure: ((String) -> Void)?
    public var onSurfaceSnapshot: ((OverlaySurfaceSnapshot) -> Void)?
    public var onFadeCompleted: ((_ visible: Bool, _ ordered: Bool) -> Void)?
    public var onPanelStateChanged: ((_ windowNumber: UInt32?, _ capabilities: OverlayCapabilities) -> Void)?
    public var onFocusChanged: ((Bool) -> Void)?
    public var onScreenTransformChanged: ((((Int32, Int32), Float)?) -> Void)?
    public var onHideCleanup: (() -> Void)?
    private var hiddenDrawable = HiddenDrawableState.full
    public var configureView: ((RuneOverlayMetalView<State>) -> Void)?
    public var shouldKeepDrawing: (() -> Bool)?
    var nextWake: (() -> Double?)?
    var nextFramelessWake: (() -> Double?)?
    var pollFrameless: ((_ now: Double) -> Void)?
    var pollResting: ((_ now: Double) -> Bool)?
    var canRestAfterFrame: (() -> Bool)?
    var canDraw: (() -> Bool)?
    var onOcclusion: ((Bool) -> Bool)?

    public init(
        size: Vec2,
        placement: OverlayGeometry.Placement,
        options: OverlayOptions,
        releaseWhenHidden: Bool
    ) {
        self.resolvedPlacementSize = size
        self.overlayPlacement = placement
        self.options = options
        self.releaseWhenHidden = releaseWhenHidden
        self.presence = MacOSPanelPresence(requested: options.excludeFromCapture)
        self.capabilities = OverlayCapabilities(
            captureExclusion: options.excludeFromCapture ? .requested : .supported,
            nonactivatingKeys: OverlayKeys.keysSupport(options.keyPolicy, focuser: true),
            globalPointer: .supported
        )
    }

    isolated deinit {
        displayLink.stop()
        holdDeadlineTimer?.invalidate()
        fnKeyMonitor.stop()
        panel?.orderOut(nil)
        if let occlusionObserver { NotificationCenter.default.removeObserver(occlusionObserver) }
        if let monitor = globalMouseMonitor {
            NSEvent.removeMonitor(monitor)
        }
        if let monitor = localMouseMonitor {
            NSEvent.removeMonitor(monitor)
        }
    }

    public var windowNumber: UInt32? {
        guard let panel else { return nil }
        let n = panel.windowNumber
        return n > 0 ? UInt32(n) : nil
    }

    public func ensurePanel() -> (RuneOverlayPanel, RuneOverlayMetalView<State>)? {
        if let panel, let metalView {
            return (panel, metalView)
        }
        let targetFrame = computeScreenRect() ?? NSRect(
            x: 0,
            y: 0,
            width: CGFloat(max(1, resolvedPlacementSize.x)),
            height: CGFloat(max(1, resolvedPlacementSize.y))
        )
        let styleMask: NSWindow.StyleMask = options.keyPolicy == .activating
            ? [.borderless]
            : [.nonactivatingPanel, .borderless]
        let p = RuneOverlayPanel(
            contentRect: targetFrame,
            styleMask: styleMask,
            backing: .buffered,
            defer: false
        )
        p.allowsKeyFocus = (options.keyPolicy == .activating)
        p.isFloatingPanel = true
        p.becomesKeyOnlyIfNeeded = (options.keyPolicy == .nonActivating || options.keyPolicy == .exclusive)
        p.hidesOnDeactivate = false
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        p.level = NSWindow.Level(rawValue: resolvedMacOSLevel())
        p.isReleasedWhenClosed = false
        p.sharingType = presence.isExcluded ? .none : .readOnly
        applyColorSpace(to: p)

        let view = RuneOverlayMetalView<State>(
            frame: NSRect(origin: .zero, size: targetFrame.size),
            srgbBlend: options.srgbBlend,
            screen: p.screen, startTime: clockOrigin
        )
        view.configureSurface(
            colorSpace: options.macosColorSpace,
            wideColor: options.wideColor,
            vsync: options.vsync,
            frameLatency: options.frameLatency
        )
        view.includeModifierKeys = options.modifierKeys
        view.hitTester.input = options.input
        view.hitTester.interactive = options.interactive
        view.pointerState = pointerState
        pointerState.input = options.input
        pointerState.interactive = options.interactive
        pointerState.followPointer = options.followPointer
        view.onRegionsUpdated = { [weak self] _ in
            self?.syncMousePassthrough()
        }
        view.onSyncPassthrough = { [weak self] in
            self?.syncMousePassthrough()
            self?.installMouseMonitorsIfNeeded()
        }
        view.onFailure = { [weak self] msg in
            self?.onFailure?(msg)
        }
        configureView?(view)
        view.restingDeadline = { [weak self] time in
            guard let self, self.canRestAfterFrame?() == true else { return nil }
            let deadline = self.nextWake?() ?? .infinity
            return deadline > time + 1 / self.displayLink.refreshHz ? deadline : nil
        }

        RuneMaterialHost.install(view, in: p)
        p.setFrame(targetFrame, display: false)
        view.syncDrawableGeometry()

        self.panel = p
        self.metalView = view
        occlusionObserver = NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification,
                                                                    object: p, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.presence.isVisible else { return }
                self.sampleOcclusion()
                self.scheduleNextFrame()
            }
        }
        _ = fnKeyMonitor.start(on: p)
        let deviceName = view.deviceName ?? "Metal"
        self.surfaceDescription = "macOS NSPanel Metal (\(deviceName))"
        capabilities = OverlayCapabilities(
            captureExclusion: presence.requested ? .requested : .supported,
            nonactivatingKeys: OverlayKeys.keysSupport(options.keyPolicy, focuser: true),
            globalPointer: .supported
        )
        onCreated?(OverlayCreated(windowNumber: windowNumber, capabilities: capabilities))
        onPanelStateChanged?(windowNumber, capabilities)
        syncMousePassthrough()
        return (p, view)
    }

    public func prewarm() {
        guard ensurePanel() != nil else { return }
        placePanel()
        carryOut(presence.step(.prewarmBegins))
        if let view = metalView {
            let snap = view.renderFrame(settle: true, visible: false, drawing: true)
            onSurfaceSnapshot?(snap)
        }
        carryOut(presence.step(.prewarmEnds))
        scheduleNextFrame()
    }

    public func show(fadeSeconds: Double, settleBeforeReveal: Bool) {
        let wasFadingOut = !presence.isVisible && presence.isOrdered
        guard ensurePanel() != nil else { return }
        if hiddenDrawable.step(.wake).contains(.restore) {
            metalView?.syncDrawableGeometry()
        }
        placePanel()
        if !wasFadingOut, let view = metalView {
            frameRequested = false
            quietTimerRequested = false
            let previous = view.submittedFrames
            let snap = view.renderFrame(settle: settleBeforeReveal, visible: true, drawing: true)
            trackSubmission(snap, previous: previous, view: view)
            onSurfaceSnapshot?(snap)
        }
        carryOut(presence.step(.show(fadeSeconds: fadeSeconds)))
        publishCurrentScreenTransform()
        syncMousePassthrough()
        installMouseMonitorsIfNeeded()
        scheduleNextFrame()
    }

    public func hide(fadeSeconds: Double) {
        defer { scheduleNextFrame() }
        // A focused key-taking overlay blurs immediately on hide (`#2240`).
        if let panel, panel.isKeyWindow, OverlayKeys.canTakeKeys(options.keyPolicy) {
            onFocusChanged?(false)
        }
        onScreenTransformChanged?(nil)
        onHideCleanup?()
        removeMouseMonitors()
        if panel == nil {
            _ = presence.step(.hide(fadeSeconds: fadeSeconds))
            stopFrameLoop()
            return
        }
        carryOut(presence.step(.hide(fadeSeconds: fadeSeconds)))
        if !presence.isOrdered {
            stopFrameLoop()
            metalView?.resetDamageForSurfaceChange()
            if releaseWhenHidden {
                releasePanel()
            } else if HiddenDrawableState.shouldShrinkOverlay(drawing: false, releaseNow: false),
                      hiddenDrawable.step(.hide).contains(.shrink) {
                metalView?.shrinkDrawableForHide()
            }
        }
    }

    public func releaseKeys() {
        guard let panel else { return }
        let wasKey = panel.isKeyWindow
        panel.allowsKeyFocus = (options.keyPolicy == .activating)
        if wasKey {
            panel.resignKey()
            onFocusChanged?(false)
        }
    }

    private func applyColorSpace(to panel: NSPanel) {
        if options.wideColor {
            panel.colorSpace = .extendedSRGB
            return
        }
        switch options.macosColorSpace {
        case .srgb:
            panel.colorSpace = .sRGB
        case .unmanaged:
            panel.colorSpace = nil
        }
    }

    private func publishCurrentScreenTransform() {
        guard let panel, presence.isVisible,
              let primaryHeight = NSScreen.screens.first?.frame.height else {
            onScreenTransformChanged?(nil)
            return
        }
        let scale = Float(panel.backingScaleFactor)
        guard scale.isFinite && scale > 0 else {
            onScreenTransformChanged?(nil)
            return
        }
        let content = panel.contentRect(forFrameRect: panel.frame)
        let topY = primaryHeight - content.origin.y - content.size.height
        let originPx = (
            Int32((Double(content.origin.x) * Double(scale)).rounded()),
            Int32((Double(topY) * Double(scale)).rounded())
        )
        onScreenTransformChanged?((originPx, scale))
    }

    public func releasePanel() {
        onHideCleanup?()
        fnKeyMonitor.stop()
        if let occlusionObserver { NotificationCenter.default.removeObserver(occlusionObserver) }
        occlusionObserver = nil
        stopFrameLoop()
        removeMouseMonitors()
        pointerState.stopped()
        metalView?.releaseGpuResources()
        panel?.allowsKeyFocus = (options.keyPolicy == .activating)
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
        metalView = nil
        onPanelStateChanged?(nil, capabilities)
        scheduleNextFrame()
    }

    /// Drains any recorded `Fn` / Globe transitions captured on this overlay panel.
    public func takeFnChanges() -> [Bool] {
        fnKeyMonitor.take()
    }

    public func requestKeys() {
        guard OverlayKeys.canTakeKeys(options.keyPolicy), let panel else { return }
        panel.allowsKeyFocus = true
        panel.makeKey()
    }

    public func setCaptureExclusion(_ exclude: Bool) {
        carryOut(presence.step(.request(exclude: exclude)))
        capabilities.captureExclusion = exclude ? .requested : .supported
        onPanelStateChanged?(windowNumber, capabilities)
    }

    public func setMacosLevel(_ level: Int) {
        options.macosLevel = level
        panel?.level = NSWindow.Level(rawValue: resolvedMacOSLevel())
    }

    public func updatePlacement(_ placement: OverlayGeometry.Placement, options: OverlayOptions) {
        self.overlayPlacement = placement
        self.resolvedPlacementSize = placement.size
        self.options = options
        let nextKeys = OverlayKeys.keysSupport(options.keyPolicy, focuser: true)
        if capabilities.nonactivatingKeys != nextKeys {
            capabilities.nonactivatingKeys = nextKeys
            onPanelStateChanged?(windowNumber, capabilities)
        }
        if let panel {
            panel.allowsKeyFocus = (options.keyPolicy == .activating)
        }
        pointerState.input = options.input
        pointerState.interactive = options.interactive
        pointerState.followPointer = options.followPointer
        if let view = metalView {
            view.includeModifierKeys = options.modifierKeys
            view.hitTester.input = options.input
            view.hitTester.interactive = options.interactive
        }
        panel?.level = NSWindow.Level(rawValue: resolvedMacOSLevel())
        placePanel()
        syncMousePassthrough()
        if presence.isVisible {
            installMouseMonitorsIfNeeded()
            scheduleNextFrame()
        }
    }

    public func placePanel() {
        guard let panel, let rect = computeScreenRect() else { return }
        if panel.frame != rect {
            panel.setFrame(rect, display: true)
            metalView?.setFrameSize(rect.size)
        }
    }

    public func syncMousePassthrough() {
        guard let panel, let view = metalView else { return }
        switch view.hitTester.resolvedInput {
        case .none, .legacy:
            panel.ignoresMouseEvents = true
        case .all:
            panel.ignoresMouseEvents = !presence.isVisible
        case .regions:
            guard presence.isVisible else {
                panel.ignoresMouseEvents = true
                return
            }
            let mouse = NSEvent.mouseLocation
            let frame = panel.frame
            let localX = Float(mouse.x - frame.origin.x)
            let localY = Float(frame.origin.y + frame.size.height - mouse.y)
            let inside = frame.contains(mouse)
            let hit = (inside || pointerState.isCaptured) && pointerState.hit(Vec2(localX, localY))
            panel.ignoresMouseEvents = !hit
        }
    }

    private func resolvedMacOSLevel() -> Int {
        if let explicit = options.macosLevel {
            return explicit + options.levelOffset
        }
        return options.level.macosWindowLevel + options.levelOffset
    }

    private func computeScreenRect() -> NSRect? {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return nil }
        let mouse = NSEvent.mouseLocation
        let target: NSScreen? = {
            switch options.display {
            case .primary:
                return screens.first
            case .index(let idx):
                return screens.indices.contains(idx) ? screens[idx] : screens.first
            case .named(let name):
                return screens.first(where: { $0.localizedName == name }) ?? screens.first
            case .underPointer:
                return screens.first(where: { Self.containsAppKitPoint($0.frame, point: mouse) })
                    ?? screens.first(where: { lastDisplayId == Self.screenId($0) })
                    ?? screens.first
            case let .id(displayId):
                if case let .macOS(native) = displayId.native {
                    return screens.first(where: { Self.screenId($0) == native }) ?? screens.first
                }
                return screens.first
            case let .native(native):
                if case let .macOS(id) = native {
                    return screens.first(where: { Self.screenId($0) == id }) ?? screens.first
                }
                return screens.first
            }
        }()

        guard let screen = target else { return nil }
        lastDisplayId = Self.screenId(screen)
        let frame = screen.frame
        // `.atPointer` samples the AppKit pointer on the target screen (`macos/geometry.rs`, `68ec9b5e6`).
        var pointer: (Float, Float)?
        if case .atPointer = options.resolvedPlacement, Self.containsAppKitPoint(frame, point: mouse) {
            pointer = (Float(mouse.x - frame.origin.x), Float(frame.origin.y + frame.size.height - mouse.y))
        }
        let local = OverlayGeometry.localRectWithPointer(
            at: overlayPlacement,
            placement: options.resolvedPlacement,
            area: Vec2(Float(frame.size.width), Float(frame.size.height)),
            pointer: pointer
        )
        let appKit = OverlayGeometry.appKitFrame(
            localRect: local,
            screenOrigin: (Double(frame.origin.x), Double(frame.origin.y)),
            screenSize: (Double(frame.size.width), Double(frame.size.height))
        )
        return NSRect(x: appKit.x, y: appKit.y, width: appKit.width, height: appKit.height)
    }

    private static func screenId(_ screen: NSScreen) -> UInt32 {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }

    static func containsAppKitPoint(_ rect: NSRect, point: NSPoint) -> Bool {
        point.x >= rect.origin.x &&
            point.x < rect.origin.x + rect.size.width &&
            point.y > rect.origin.y &&
            point.y <= rect.origin.y + rect.size.height
    }

    private func carryOut(_ effects: [MacOSPanelPresence.Effect]) {
        guard let panel else { return }
        for effect in effects {
            switch effect {
            case let .setSharing(exclude):
                panel.sharingType = exclude ? .none : .readOnly
            case .rejoinSpaces:
                rejoinSpaces(panel)
            case let .orderIn(clearAlpha):
                if !panel.isVisible {
                    if clearAlpha { panel.alphaValue = 0 }
                    panel.orderFrontRegardless()
                }
            case .orderOut:
                panel.orderOut(nil)
                panel.allowsKeyFocus = (options.keyPolicy == .activating)
                pointerState.stopped()
            case let .setAlpha(alpha):
                panel.alphaValue = CGFloat(alpha)
            case .ignoreMouse:
                panel.ignoresMouseEvents = true
            case let .drawOccluded(on):
                presence = presence.withDrawsOccluded(on)
                panel.drawsOccludedOverride = on
            case let .fade(alpha, overSeconds, fence):
                runFade(panel: panel, alpha: alpha, overSeconds: overSeconds, fence: fence)
            case .resignKey:
                panel.resignKey()
            }
        }
    }

    private func rejoinSpaces(_ panel: RuneOverlayPanel) {
        let behavior = panel.collectionBehavior
        guard behavior.contains(.canJoinAllSpaces) else { return }
        if panel.isVisible {
            if panel.isOnActiveSpace { return }
            panel.orderOut(nil)
        }
        panel.collectionBehavior = []
        panel.collectionBehavior = behavior
    }

    private func runFade(
        panel: RuneOverlayPanel,
        alpha: Double,
        overSeconds: Double?,
        fence: FenceAttempt?
    ) {
        guard let duration = overSeconds, duration > 0, let fence else {
            panel.alphaValue = CGFloat(alpha)
            return
        }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = duration
            panel.animator().alphaValue = CGFloat(alpha)
        }, completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let followUp = self.presence.step(.fadeEnded(fence: fence))
                self.carryOut(followUp)
                self.onFadeCompleted?(self.presence.isVisible, self.presence.isOrdered)
                defer { self.scheduleNextFrame() }
                if !self.presence.isOrdered {
                    self.panel?.allowsKeyFocus = (self.options.keyPolicy == .activating)
                    self.pointerState.stopped()
                    self.stopFrameLoop()
                    if self.releaseWhenHidden {
                        self.releasePanel()
                    }
                }
            }
        })
    }

    private func installMouseMonitorsIfNeeded() {
        let needsRegionsMonitor = pointerState.wantsPointerPolling && (pointerState.resolvedInput == .regions || pointerState.isCaptured)
        let needsFollow = options.followPointer && options.display == .underPointer
        guard needsRegionsMonitor || needsFollow else {
            removeMouseMonitors()
            return
        }
        let mask: NSEvent.EventTypeMask = [
            .mouseMoved,
            .leftMouseDragged,
            .rightMouseDragged,
            .otherMouseDragged,
            .leftMouseDown,
            .leftMouseUp,
        ]
        if localMouseMonitor == nil {
            localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
                let eventType = event.type
                let isTargetWindow = event.window === self?.panel
                let locationInWindow = event.locationInWindow
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if isTargetWindow && (eventType == .leftMouseDown || eventType == .leftMouseUp),
                       let panel = self.panel {
                        let local = Vec2(
                            Float(locationInWindow.x),
                            Float(panel.frame.size.height - locationInWindow.y)
                        )
                        self.pointerState.recordClick(down: eventType == .leftMouseDown, at: local)
                    }
                    self.handlePointerSample()
                }
                return event
            }
        }
        if globalMouseMonitor == nil {
            globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.handlePointerSample()
                }
            }
        }
    }

    private func removeMouseMonitors() {
        holdDeadlineTimer?.invalidate()
        holdDeadlineTimer = nil
        if let monitor = localMouseMonitor {
            NSEvent.removeMonitor(monitor)
            localMouseMonitor = nil
        }
        if let monitor = globalMouseMonitor {
            NSEvent.removeMonitor(monitor)
            globalMouseMonitor = nil
        }
    }

    private func handlePointerSample() {
        if options.followPointer && options.display == .underPointer {
            placePanel()
        }
        if let panel, let view = metalView, presence.isVisible {
            let mouse = NSEvent.mouseLocation
            let frame = panel.frame
            let local = Vec2(
                Float(mouse.x - frame.origin.x),
                Float(frame.origin.y + frame.size.height - mouse.y)
            )
            let inside = Self.containsAppKitPoint(frame, point: mouse)
            let now = CACurrentMediaTime()
            _ = pointerState.read(
                buttons: UInt(NSEvent.pressedMouseButtons),
                now: now,
                at: local,
                inside: inside
            )
            if let lost = pointerState.takeLostBeforePosition() {
                if let onPointerReleaseLost = view.onPointerReleaseLost {
                    onPointerReleaseLost(lost, view.nowSeconds())
                } else {
                    view.onPointerUp?(lost, .primary, .none, view.nowSeconds())
                }
            }
            if let due = pointerState.deadline {
                scheduleHoldDeadlineTimer(until: due)
            } else {
                holdDeadlineTimer?.invalidate()
                holdDeadlineTimer = nil
            }
        }
        syncMousePassthrough()
        installMouseMonitorsIfNeeded()
    }

    private func scheduleHoldDeadlineTimer(until due: Double) {
        holdDeadlineTimer?.invalidate()
        let delay = max(0.005, due - CACurrentMediaTime())
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handlePointerSample()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        holdDeadlineTimer = timer
    }

    private func sampleOcclusion() {
        if let panel, presence.isVisible, panel.isVisible,
           onOcclusion?(!panel.occlusionState.contains(.visible)) == true {
            retryAt = nil
            retryDelay = 1 / displayLink.refreshHz
            metalView?.forgetSettledFrame()
        }
    }

    /// External publications and input share one pending frame until a display opportunity.
    func requestFrame() {
        guard presence.isOrdered else { return }
        quietTimerRequested = false
        frameRequested = true
        frameOpportunity()
    }

    func scheduleNextFrame() {
        let now = CACurrentMediaTime() - clockOrigin
        let covered = presence.isOrdered && canDraw?() == false
        guard let view = metalView, presence.isOrdered, !covered, (retryAt ?? 0) <= now else {
            // A covered panel rechecks WindowServer even without an uncover notification.
            let retry = covered ? now + 1 : (retryAt ?? .infinity)
            let poll = (nextFramelessWake?()).map { max($0, lastFramelessPoll + 1 / displayLink.refreshHz) }
            let next = min(poll ?? .infinity, retry)
            displayLink.sleep(until: next.isFinite ? next : nil, now: now, timeScale: 1)
            return
        }
        if frameRequested || shouldKeepDrawing?() == true {
            displayLink.start(in: view)
            return
        }
        let deadline = nextWake?()
        if let deadline, deadline <= now + 1 / displayLink.refreshHz {
            displayLink.start(in: view)
        } else {
            displayLink.sleep(until: deadline, now: now, timeScale: 1)
        }
    }

    private func frameOpportunity() {
        let now = CACurrentMediaTime() - clockOrigin
        if presence.isOrdered, canDraw?() == false { sampleOcclusion() }
        guard let view = metalView, presence.isOrdered, canDraw?() != false, (retryAt ?? 0) <= now else {
            if let due = nextFramelessWake?(), due <= now, lastFramelessPoll + 1 / displayLink.refreshHz <= now {
                lastFramelessPoll = now
                pollFrameless?(now)
            }
            scheduleNextFrame()
            return
        }
        if !frameRequested && shouldKeepDrawing?() != true {
            guard let deadline = nextWake?(), deadline <= now,
                  pollResting?(now) != false else { scheduleNextFrame(); return }
            quietTimerRequested = true
        }
        guard let target = displayLink.beginFrame(in: view, paced: true).target else {
            frameRequested = true
            return
        }
        defer { displayLink.endFrame() }
        frameRequested = false
        let quietTimer = quietTimerRequested
        quietTimerRequested = false
        let previous = view.submittedFrames
        let snapshot = view.renderFrame(visible: presence.isVisible, drawing: true, targetTimestamp: target, quietTimer: quietTimer)
        trackSubmission(snapshot, previous: previous, view: view)
        onSurfaceSnapshot?(snapshot)
        scheduleNextFrame()
    }

    private func trackSubmission(_ snapshot: OverlaySurfaceSnapshot, previous: UInt64, view: RuneOverlayMetalView<State>) {
        if view.lastFrameWasUnchanged { return }
        if snapshot.frameCount != previous {
            displayLink.submitted()
            retryAt = nil
            retryDelay = 1 / displayLink.refreshHz
        } else if view.hasRenderer, view.onEvaluateFrame != nil {
            // WindowServer can decline a drawable while a panel is changing spaces.
            frameRequested = true
            retryAt = view.nowSeconds() + retryDelay
            retryDelay = min(1, retryDelay * 2)
        }
    }

    private func stopFrameLoop() {
        holdDeadlineTimer?.invalidate()
        holdDeadlineTimer = nil
        frameRequested = false
        quietTimerRequested = false
        retryAt = nil
        retryDelay = 1 / displayLink.refreshHz
        displayLink.stop()
    }

}
#endif
