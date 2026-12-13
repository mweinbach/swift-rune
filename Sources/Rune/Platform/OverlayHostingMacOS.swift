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
    fileprivate var focusChanged: ((Bool) -> Void)?
    fileprivate var takeKeysOnClick = false
    fileprivate var hostedContent: NSView?

    /// Retain the complete hosting hierarchy, including a material wrapper,
    /// so a detached panel can recover before dispatching its next click.
    fileprivate func restoreContentIfNeeded() {
        if contentView == nil, let hostedContent { contentView = hostedContent }
    }

    override public func sendEvent(_ event: NSEvent) {
        restoreContentIfNeeded()
        if event.type == .leftMouseDown, takeKeysOnClick, isVisible,
           !ignoresMouseEvents, !isKeyWindow {
            allowsKeyFocus = true
            makeKey()
        }
        super.sendEvent(event)
    }

    override public func becomeKey() {
        super.becomeKey()
        focusChanged?(true)
    }

    override public func resignKey() {
        super.resignKey()
        focusChanged?(false)
    }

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
    private var drawableUsage = MetalDrawableUsage()
    private var wideColorSurface = false
    var drawableReadDemand: (() -> DrawableReadDemand?)?

    private func acquireDrawable(_ frame: RenderFrame) -> CAMetalDrawable? {
        drawableUsage.prepare(frame, layer: metalLayer, demand: drawableReadDemand?())
        return metalLayer.nextDrawable()
    }
    private var materialHost: RuneMaterialHost?
    fileprivate var maxNativeMaterials = MAX_NATIVE_MATERIALS
    private var renderer: MetalRenderer?
    weak var owner: OverlayHandle<State>?
    var onPrepareLiveFit: ((Double, Vec2, Float) -> Void)?
    var overlayGpu: GpuDeviceTracker? { renderer?.gpuTracker }
    private(set) var initializationFailure: String?
    var deviceName: String? { renderer?.device.name }
    private let startTime: CFTimeInterval
    private var trackingAreaRef: NSTrackingArea?
    private(set) var submittedFrames: UInt64 = 0
    private(set) var lastFrameWasUnchanged = false
    private var settledFrame: SettledWindowFrame?
    private(set) var holdingPassiveShapes = false
    var onPromoteShapes: ((MetalRenderer) -> RenderFrame?)?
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
    var mediaKeysEnabled: (() -> Bool)?
    var onMediaKey: ((DecodedMediaKey, Mods, Double) -> Void)?
    var onKeyDown: ((_ event: KeyEvent, _ nowSeconds: Double) -> Bool)?
    var onKeyUp: ((_ event: KeyEvent, _ nowSeconds: Double) -> Bool)?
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
    var nativeCursor: (() -> (cursor: Cursor, injected: Bool)?)?
    var onAfterFrame: ((RuneOverlayMetalView<State>) -> Void)?
    var onFlushHaptics: ((Bool) -> Void)?

    public convenience init(frame: NSRect, srgbBlend: Bool = true) {
        self.init(frame: frame, srgbBlend: srgbBlend, screen: NSScreen.main)
    }

    init(frame: NSRect, srgbBlend: Bool, screen: NSScreen?, startTime: CFTimeInterval = CACurrentMediaTime()) {
        self.startTime = startTime
        super.init(frame: frame)
        self.wantsLayer = true
        metalLayer.pixelFormat = .bgra8Unorm_srgb
        metalLayer.framebufferOnly = true
        metalLayer.isOpaque = false
        metalLayer.backgroundColor = NSColor.clear.cgColor
        metalLayer.contentsScale = NSScreen.main?.backingScaleFactor ?? 2.0
        do {
            let r = try LiveMetalSurfaces.overlay(on: MetalAdapterPicker.forScreen(screen))
            self.renderer = r
            metalLayer.device = r.device
        } catch {
            self.renderer = nil
            self.layer = metalLayer
            initializationFailure = "overlay MetalRenderer init failed: \(error.localizedDescription)"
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
        LiveMetalSurfaces.attach(renderer, to: self)
        originWatch = MacOSWindowOriginWatch(window: window) { [weak self] origin in self?.onWindowOrigin?(origin) }
    }

    override public func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        syncDrawableGeometry()
    }

    override public func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshOverlayAppearance()
    }

    fileprivate func refreshOverlayAppearance() {
        let name = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua])
        onAppearanceChanged?(name == .darkAqua)
    }

    public func syncDrawableGeometry() {
        let scale = Float(window.map { MacOSWindowOrigin.backingScale(of: $0) } ?? NSScreen.main?.backingScaleFactor ?? 2.0)
        let w = Float(max(1, bounds.width))
        let h = Float(max(1, bounds.height))
        metalLayer.contentsScale = CGFloat(scale)
        let pixels = OverlaySizing.overlaySurfaceSize((w, h), scale: scale,
            maxDim: renderer?.gpuHandle()?.limits.maxTextureDimension2D ?? OverlaySizing.defaultMaxPhysDim)
        metalLayer.drawableSize = CGSize(width: CGFloat(pixels.0), height: CGFloat(pixels.1))
        frameDamage.reset()
        onNeedsResyncGeometry?(w, h, scale)
    }

    /// Configures `CAMetalLayer` color space, EDR wide-color, vsync, and drawable latency (`#2087`, `#2195`, `#2251`, `#2773`).
    public func configureSurface(
        colorSpace: MacColorSpace,
        wideColor: Bool,
        wideColorBlend: WideColorBlend = .linear,
        vsync: Bool,
        frameLatency: UInt32?
    ) {
        metalLayer.displaySyncEnabled = vsync
        if let latency = frameLatency {
            let count = Int(min(max(latency, 1), 2)) + 1
            metalLayer.maximumDrawableCount = count
        }
        wideColorSurface = wideColor
        if wideColor {
            MacOSMetalLayerSurface.applyWideColorLayer(metalLayer, srgbBlend: wideColorBlend == .srgb)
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
        let prior = submittedFrames
        defer { onFlushHaptics?(visible && drawing && (lastFrameWasUnchanged || prior != submittedFrames)) }
        let scale = Float(window.map { MacOSWindowOrigin.backingScale(of: $0) } ?? NSScreen.main?.backingScaleFactor ?? 2.0)
        let evaluationStart = CACurrentMediaTime()
        let frameTime = max(lastFrameTime, (targetTimestamp ?? evaluationStart) - startTime)
        if renderer != nil {
            onPrepareLiveFit?(frameTime, Vec2(Float(max(1, bounds.width)), Float(max(1, bounds.height))), scale)
        }
        let w = Float(max(1, bounds.width))
        let h = Float(max(1, bounds.height))
        metalLayer.contentsScale = CGFloat(scale)
        let pixels = OverlaySizing.overlayRescaleSize((w, h), scale: scale,
            maxDim: renderer?.gpuHandle()?.limits.maxTextureDimension2D ?? OverlaySizing.defaultMaxPhysDim)
        let pxW = Int(pixels.0)
        let pxH = Int(pixels.1)
        if Int(metalLayer.drawableSize.width) != pxW || Int(metalLayer.drawableSize.height) != pxH {
            metalLayer.drawableSize = CGSize(width: pxW, height: pxH)
        }

        lastFrameTime = frameTime
        let materialMode = MaterialMode.launchMode
        holdingPassiveShapes = quietTimer && settledFrame != nil
        defer { holdingPassiveShapes = false }
        renderer?.matchWindowLayers(wide: wideColorSurface)
        guard let renderer, owner?.pollTerminalGpuLoss() != true,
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
        if wideColorSurface {
            MacOSMetalLayerSurface.applyWideColorLayer(metalLayer, srgbBlend: result.frame.srgbBlend)
        } else {
            let format: MTLPixelFormat = result.frame.srgbBlend ? .bgra8Unorm : .bgra8Unorm_srgb
            if metalLayer.pixelFormat != format { metalLayer.pixelFormat = format }
        }
        hitTester.regions = result.regions
        pointerState?.setRegions(result.regions, visible: visible, now: CACurrentMediaTime())
        onRegionsUpdated?(result.regions)

        let deadline = visible && !result.isAnimating ? restingDeadline?(frameTime) : nil
        let saveFrame = deadline?.isFinite == true
        var candidate = deadline != nil && (quietTimer || saveFrame) ? SettledWindowFrame(result.frame, scale: scale) : nil
        let canRest = materialHost?.canRest(draws: result.frame.materials, scale: CGFloat(scale),
                                            mode: materialMode) ?? result.frame.materials.isEmpty
        lastFrameWasUnchanged = quietTimer && canRest && candidate != nil && candidate == settledFrame
        if lastFrameWasUnchanged { candidate?.restoreUnchangedUpload(since: settledFrame) }
        let inheritedTransaction = RuneMaterialHost.prepareForDrawable(
            host: &materialHost, draws: result.frame.materials, in: self, layer: metalLayer, scale: CGFloat(scale),
            mode: materialMode, limit: maxNativeMaterials)
        defer {
            RuneMaterialHost.finishDrawable(host: materialHost, layer: metalLayer, mode: materialMode,
                                            inherited: inheritedTransaction)
        }
        settledFrame = nil
        if lastFrameWasUnchanged {
            if saveFrame { settledFrame = candidate }
        } else if bounds.width > 0, bounds.height > 0,
                  metalLayer.drawableSize.width > 0, metalLayer.drawableSize.height > 0,
                  let drawable = acquireDrawable(result.frame) {
            owner?.overlayTextureAcquired()
            defer { owner?.overlayTextureReleased() }
            if holdingPassiveShapes, let live = onPromoteShapes?(renderer) {
                result.frame = live
                result.frame.clearColor = .zero
                if saveFrame { candidate = SettledWindowFrame(result.frame, scale: scale) }
            }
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
            if submitted && owner?.pollTerminalGpuLoss() != true {
                drawableUsage.presented()
                LaunchMarks.overlayPresented(prewarm: !visible)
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
        owner?.attachOverlayGpu(nil)
        renderer = nil
        metalLayer.device = nil
        metalLayer.sublayers = nil
    }

    override public func mouseMoved(with event: NSEvent) {
        defer { onSyncPassthrough?() }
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
        onSyncPassthrough?()
    }

    override public func mouseDragged(with event: NSEvent) {
        defer { onSyncPassthrough?() }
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
        performOverlayDrag(event)
    }

    private func performOverlayDrag(_ event: NSEvent) {
        guard let window, let owner, owner.takeOverlayDragRequest(canMove: true) else { return }
        let before = window.frame.origin
        window.performDrag(with: event)
        if window.frame.origin != before { owner.updateOverlayPosition(.dragMoved) }
        owner.updateOverlayPosition(.leftReleased)
        if pointerState?.isCaptured == true {
            pointerState?.released()
            onPointerReleaseLost?(RuneNSEventBridge.localPoint(in: self, from: event), nowSeconds())
            onSyncPassthrough?()
        }
    }

    override public func rightMouseDragged(with event: NSEvent) {
        onPointerMove?(RuneNSEventBridge.localPoint(in: self, from: event), RuneNSEventBridge.mods(for: event), nowSeconds())
    }

    override public func otherMouseDragged(with event: NSEvent) {
        onPointerMove?(RuneNSEventBridge.localPoint(in: self, from: event), RuneNSEventBridge.mods(for: event), nowSeconds())
    }

    override public func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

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
        performOverlayDrag(event)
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
        owner?.updateOverlayPosition(.leftReleased)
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

    override public func keyUp(with event: NSEvent) {
        if let key = RuneNSEventBridge.makeKeyEvent(from: event, includeModifierKeys: includeModifierKeys),
           onKeyUp?(key, nowSeconds()) == true {
            return
        }
        super.keyUp(with: event)
    }
}

// MARK: - macOS Overlay Host Controller (`platform/macos.rs`, `platform/macos/presentation.rs`)

@MainActor
public final class RuneOverlayMacOSHost<State> {
    public private(set) var panel: RuneOverlayPanel?
    public private(set) var metalView: RuneOverlayMetalView<State>?
    public private(set) var presence: MacOSPanelPresence
    public private(set) var lastDisplayId: UInt32?
    private var refollow = OverlayRefollow()
    private var pendingSample: (point: NSPoint, delivered: Bool)?
    public private(set) var capabilities: OverlayCapabilities
    public private(set) var surfaceDescription: String?
    public let pointerState = OverlayPointerState()

    private lazy var displayLink = MacOSDisplayLinkDriver { [weak self] in self?.frameOpportunity() }
    var clockOrigin = CACurrentMediaTime()
    private var lastFramelessPoll = -Double.infinity
    private var occlusionObserver: NSObjectProtocol?
    private var systemSettingsWatch: MacOSSystemObserver?
    private var frameRequested = false
    private var quietTimerRequested = false
    private var framePacer = OverlayFramePacer()
    private var frameInProgress = false
    private var retryAt: Double? { framePacer.retry.deadline }
    private var retryDelay = 1.0 / 60.0
    private var holdDeadlineTimer: Timer?
    private var scheduledPointerDeadline: Double?
    private var globalMouseMonitor: Any?
    private var localMouseMonitor: Any?
    private let fnKeyMonitor = FnKeyMonitor()
    private let mediaKeyMonitor = MacMediaKeyMonitor()

    public var resolvedPlacementSize: Vec2
    weak var sizingOwner: OverlayHandle<State>?
    private var pointerEdge: PointerEdgePolicy { sizingOwner?.overlayPointerEdge ?? .clamp }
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
    var frameHoldDelay: (() -> Double?)?
    var nextFramelessWake: (() -> Double?)?
    var pollFrameless: ((_ now: Double) -> Void)?
    var pollResting: ((_ now: Double) -> Bool)?
    var canRestAfterFrame: (() -> Bool)?
    var canDraw: (() -> Bool)?
    var onOcclusion: ((Bool) -> OverlayPresence?)?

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
        capabilities.placement = .supported
        capabilities.alwaysOnTop = .supported
        capabilities.clickThrough = .supported
        capabilities.idleInhibit = .unsupported
        capabilities.shortcutsInhibit = .unsupported
    }

    isolated deinit {
        displayLink.stop()
        clearCursor()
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
            panel.restoreContentIfNeeded()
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
        p.focusChanged = { [weak self, weak p] focused in
            guard let self, let p, self.panel === p else { return }
            self.onFocusChanged?(focused)
        }
        p.allowsKeyFocus = (options.keyPolicy == .activating)
        p.isFloatingPanel = true
        p.takeKeysOnClick = options.keyPolicy.takesKeys
        p.becomesKeyOnlyIfNeeded = !options.keyPolicy.takesKeys
        p.hidesOnDeactivate = false
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.collectionBehavior = NSWindow.CollectionBehavior(rawValue: MacCollectionBehavior.overlayPanel)
        p.level = NSWindow.Level(rawValue: resolvedMacOSLevel())
        p.isReleasedWhenClosed = false
        p.sharingType = presence.isExcluded ? .none : .readOnly
        applyColorSpace(to: p)

        let view = RuneOverlayMetalView<State>(
            frame: NSRect(origin: .zero, size: targetFrame.size),
            srgbBlend: options.srgbBlend,
            screen: p.screen, startTime: clockOrigin
        )
        if let failure = view.initializationFailure {
            onFailure?(failure)
            return nil
        }
        view.configureSurface(
            colorSpace: options.macosColorSpace,
            wideColor: options.wideColor,
            wideColorBlend: options.srgbBlend ? options.wideColorBlend : .linear,
            vsync: options.vsync,
            frameLatency: options.frameLatency
        )
        view.onPrepareLiveFit = { [weak self] now, viewport, scale in
            guard let self, let next = self.sizingOwner?.prepareLiveFit(at: now, viewport: viewport, scale: scale) else { return }
            self.overlayPlacement = next
            self.resolvedPlacementSize = next.size
            self.placePanel()
        }
        view.maxNativeMaterials = options.maxNativeMaterials
        view.includeModifierKeys = options.modifierKeys
        view.hitTester.input = options.input
        view.hitTester.interactive = options.interactive
        view.pointerState = pointerState
        pointerState.input = options.input
        pointerState.interactive = options.interactive
        pointerState.followPointer = FollowMode(options).isActive
        view.onRegionsUpdated = { [weak self] _ in
            self?.tracePointer("regions")
            self?.syncMousePassthrough()
            self?.installMouseMonitorsIfNeeded()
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
        p.hostedContent = p.contentView
        p.setFrame(targetFrame, display: false)
        view.syncDrawableGeometry()

        self.panel = p
        self.metalView = view
        systemSettingsWatch = MacOSSystemObserver { [weak view] in
            view?.refreshOverlayAppearance()
        }
        occlusionObserver = NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification,
                                                                    object: p, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.presence.isOrdered else { return }
                self.sampleOcclusion(notification: true)
                self.schedulePointerSample()
                self.scheduleNextFrame()
            }
        }
        _ = fnKeyMonitor.start(on: p)
        mediaKeyMonitor.start(on: p, enabled: { [weak view] in view?.mediaKeysEnabled?() == true }) { [weak view] key, mods in
            guard let view else { return }
            view.onMediaKey?(key, mods, view.nowSeconds())
        }
        let deviceName = view.deviceName ?? "Metal"
        self.surfaceDescription = "macOS NSPanel Metal (\(deviceName))"
        capabilities = OverlayCapabilities(
            captureExclusion: presence.requested ? .requested : .supported,
            nonactivatingKeys: OverlayKeys.keysSupport(options.keyPolicy, focuser: true),
            globalPointer: .supported
        )
        capabilities.placement = .supported
        capabilities.alwaysOnTop = .supported
        capabilities.clickThrough = .supported
        capabilities.idleInhibit = .unsupported
        capabilities.shortcutsInhibit = .unsupported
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
            consumeLiveFit()
        }
        carryOut(presence.step(.prewarmEnds))
        scheduleNextFrame()
    }

    public func show(fadeSeconds: Double, settleBeforeReveal: Bool) {
        let wasFadingOut = !presence.isVisible && presence.isOrdered
        guard ensurePanel() != nil else { return }
        metalView?.refreshOverlayAppearance()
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
            consumeLiveFit()
        }
        if !presence.isVisible { framePacer.orderedIn() }
        carryOut(presence.step(.show(fadeSeconds: fadeSeconds)))
        publishCurrentScreenTransform()
        syncMousePassthrough()
        installMouseMonitorsIfNeeded()
        if pointerState.isWanted { handlePointerSample() }
        scheduleNextFrame()
    }

    public func hide(fadeSeconds: Double) {
        framePacer.stopPresuming()
        defer { scheduleNextFrame() }
        if let panel, panel.isKeyWindow, OverlayKeys.canTakeKeys(options.keyPolicy) {
            panel.resignKey()
        }
        onScreenTransformChanged?(nil)
        onHideCleanup?()
        clearCursor()
        removeMouseMonitors()
        pointerState.stopped()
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
            MacWindowGeometry.physical(content.origin.x, scale: CGFloat(scale)),
            MacWindowGeometry.physical(topY, scale: CGFloat(scale))
        )
        onScreenTransformChanged?((originPx, scale))
    }

    public func releasePanel() {
        onHideCleanup?()
        mediaKeyMonitor.stop()
        fnKeyMonitor.stop()
        if let occlusionObserver { NotificationCenter.default.removeObserver(occlusionObserver) }
        occlusionObserver = nil
        systemSettingsWatch = nil
        stopFrameLoop()
        clearCursor()
        removeMouseMonitors()
        pointerState.stopped()
        metalView?.owner?.updateOverlayPosition(.windowReleased)
        metalView?.releaseGpuResources()
        panel?.allowsKeyFocus = (options.keyPolicy == .activating)
        panel?.orderOut(nil)
        panel?.hostedContent = nil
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
            panel.allowsKeyFocus = options.keyPolicy == .activating || (options.keyPolicy.takesKeys && panel.isKeyWindow)
            panel.takeKeysOnClick = options.keyPolicy.takesKeys
            panel.becomesKeyOnlyIfNeeded = !options.keyPolicy.takesKeys
            if !options.keyPolicy.takesKeys, panel.isKeyWindow { panel.resignKey() }
        }
        pointerState.input = options.input
        pointerState.interactive = options.interactive
        pointerState.followPointer = FollowMode(options).isActive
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

    func consumeLiveFit() {
        guard let next = sizingOwner?.takeNativeFit(), next.size != resolvedPlacementSize else { return }
        overlayPlacement = next
        resolvedPlacementSize = next.size
        placePanel()
        requestFrame()
    }

    public func placePanel() {
        placePanel(sample: nil, retarget: false)
    }

    private func placePanel(sample: NSPoint?, retarget: Bool) {
        guard let panel, var rect = computeScreenRect(sample: sample, retarget: retarget) else { return }
        if metalView?.owner?.overlayPositionManaged == false {
            // Keep the top-left corner fixed in AppKit's bottom-up coordinates.
            rect.origin = NSPoint(x: panel.frame.minX, y: panel.frame.maxY - rect.height)
        }
        if panel.frame.size != rect.size {
            panel.setFrame(rect, display: true)
            metalView?.setFrameSize(rect.size)
        } else if panel.frame.origin != rect.origin {
            panel.setFrameOrigin(rect.origin)
        }
    }

    func refollowPointer() {
        let mouse = NSEvent.mouseLocation
        let screens = NSScreen.screens
        let current = screens.firstIndex { Self.screenId($0) == lastDisplayId }
            ?? screens.firstIndex { $0 === panel?.screen }
        let target = screens.firstIndex { Self.containsAppKitPoint($0.frame, point: mouse) }
        if refollow.sample(current: current, pointer: target, underPointer: options.display == .underPointer) != nil {
            placePanel(sample: mouse, retarget: true)
        } else if options.resolvedPlacement?.isFollowPointer == true {
            placeFollowPointer(mouse)
        }
    }

    private func placeFollowPointer(_ mouse: NSPoint) {
        guard let panel, metalView?.owner?.overlayPositionManaged != false,
              case let .followPointer(offset) = options.resolvedPlacement else { return }
        let screens = NSScreen.screens
        if options.followPointer, options.display == .underPointer,
           let selected = screens.first(where: { Self.containsAppKitPoint($0.frame, point: mouse) }),
           Self.screenId(selected) != lastDisplayId {
            // Re-fit if the event moved to a screen with a different work area or density.
            if let rect = computeScreenRect(sample: mouse), panel.frame != rect {
                panel.setFrame(rect, display: panel.frame.size != rect.size)
                if metalView?.frame.size != rect.size { metalView?.setFrameSize(rect.size) }
            }
            return
        }
        guard let screen = screens.first(where: { Self.screenId($0) == lastDisplayId }) else {
            // The pinned display disappeared. Re-evaluate scale and fitted
            // dimensions on the surviving display before moving again.
            placePanel(sample: mouse, retarget: false)
            return
        }
        let frame = screen.frame
        let origin = OverlayGeometry.followAppKitOrigin(
            screenOrigin: (frame.minX, frame.minY), screenSize: (frame.width, frame.height),
            size: (panel.frame.width, panel.frame.height), offset: offset, pointer: (mouse.x, mouse.y),
            policy: pointerEdge)
        let point = NSPoint(x: origin.x, y: origin.y)
        if panel.frame.origin != point { panel.setFrameOrigin(point) }
    }

    private func clearCursor() {
        if let next = pointerState.setCursor(nil) { MacOSCursorCache.shared.apply(next) }
    }

    private static func localMouse(in panel: NSPanel) -> (point: Vec2, inside: Bool) {
        let mouse = NSEvent.mouseLocation
        let frame = panel.frame
        let point = Vec2(Float(mouse.x - frame.minX), Float(frame.maxY - mouse.y))
        let inside = point.x >= 0 && point.y >= 0 && point.x < Float(frame.width) && point.y < Float(frame.height)
        return (point, inside)
    }

    private func tracePointer(_ source: String, event: NSEvent? = nil) {
        guard RuneDiagnosticLog.overlayInput, let panel, let view = metalView else { return }
        let cursor = NSEvent.mouseLocation
        let local = Self.localMouse(in: panel).point
        RuneStandardIO.error(
            "overlay-input source=\(source) window=\(panel.windowNumber) kind=\(event?.type.rawValue ?? 0) " +
            "event=\(event?.locationInWindow ?? .zero) cursor=\(cursor) local=\(local) frame=\(panel.frame) " +
            "input=\(view.hitTester.resolvedInput) buttons=\(NSEvent.pressedMouseButtons) " +
            "captured=\(pointerState.isCaptured) ignore=\(panel.ignoresMouseEvents) regions=\(view.hitTester.regions)\n"
        )
    }

    public func syncMousePassthrough() {
        guard let panel, let view = metalView else { return }
        guard presence.isVisible, pointerState.isWanted else {
            clearCursor()
            if !panel.ignoresMouseEvents { panel.ignoresMouseEvents = true }
            return
        }
        let mouse = Self.localMouse(in: panel)
        let hit: Bool
        switch view.hitTester.resolvedInput {
        case .none, .legacy: hit = false
        case .all: hit = true
        case .regions: hit = pointerState.isCaptured || (mouse.inside && pointerState.hit(mouse.point))
        }
        if panel.ignoresMouseEvents == hit {
            panel.ignoresMouseEvents = !hit
            tracePointer("flip")
        }
        guard let request = view.nativeCursor?() else { return }
        if let next = pointerState.cursorForPointer(
            request.cursor, at: mouse.point, inside: mouse.inside, shown: presence.isVisible, injected: request.injected
        ) {
            MacOSCursorCache.shared.apply(next)
        }
    }

    private func resolvedMacOSLevel() -> Int {
        if let explicit = options.macosLevel {
            return explicit + options.levelOffset
        }
        return options.level.macosWindowLevel + options.levelOffset
    }

    private func computeScreenRect(sample: NSPoint? = nil, retarget: Bool = false) -> NSRect? {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return nil }
        let mouse = sample ?? NSEvent.mouseLocation
        let reset = sizingOwner?.takeDisplayRetarget() == true || retarget
        let target: NSScreen? = {
            switch options.display {
            case .primary:
                return screens.first
            case .index(let idx):
                return screens.indices.contains(idx) ? screens[idx] : screens.first
            case .named(let name):
                return screens.first(where: { $0.localizedName == name }) ?? screens.first
            case .underPointer:
                if !reset, presence.isVisible, !options.followPointer,
                   options.resolvedPlacement?.pointerOffset != nil {
                    let chosen = OverlayGeometry.resolveFollowScreenID(
                        screens.map { Self.screenId($0) }, pinned: lastDisplayId,
                        panel: panel?.screen.map { Self.screenId($0) })
                    return screens.first { Self.screenId($0) == chosen }
                }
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
        let sizing = NativeOverlaySizing(options: options,
            workArea: Vec2(Float(frame.width), Float(frame.height)), scale: Float(screen.backingScaleFactor))
        if let owner = sizingOwner {
            overlayPlacement = owner.prepareNativeFit(sizing)
            resolvedPlacementSize = overlayPlacement.size
        }
        var pointer: (Float, Float)?
        if options.resolvedPlacement?.pointerOffset != nil,
           options.resolvedPlacement?.isFollowPointer == true || Self.containsAppKitPoint(frame, point: mouse) {
            pointer = (Float(mouse.x - frame.origin.x), Float(frame.origin.y + frame.size.height - mouse.y))
        }
        let local = OverlayGeometry.localRectWithPointer(
            at: overlayPlacement,
            placement: sizing.fittedTarget(size: overlayPlacement.size),
            area: Vec2(Float(frame.size.width), Float(frame.size.height)),
            pointer: pointer, policy: pointerEdge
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
        MacWindowGeometry.contains(rect, point: point)
    }

    private func carryOut(_ effects: [MacOSPanelPresence.Effect]) {
        guard let panel else { return }
        for effect in effects {
            switch effect {
            case let .setSharing(exclude):
                panel.sharingType = exclude ? .none : .readOnly
            case .rejoinSpaces:
                RuneMacWindowConfig.rejoinSpaces(panel)
            case let .orderIn(clearAlpha):
                if !panel.isVisible {
                    if clearAlpha { panel.alphaValue = 0 }
                    panel.orderFrontRegardless()
                }
            case .orderOut:
                panel.orderOut(nil)
                panel.allowsKeyFocus = (options.keyPolicy == .activating)
                clearCursor()
                removeMouseMonitors()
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

    private func runFade(
        panel: RuneOverlayPanel,
        alpha: Double,
        overSeconds: Double?,
        fence: FenceAttempt?
    ) {
        guard let duration = overSeconds, duration > 0, let fence else {
            // Cancel any previous animator target as well as setting the
            // model value, or a late fade can undo an immediate reveal.
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0
                panel.animator().alphaValue = CGFloat(alpha)
            }
            panel.alphaValue = CGFloat(alpha)
            return
        }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = duration
            panel.animator().alphaValue = CGFloat(alpha)
        }, completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.panel === panel else { return }
                let followUp = self.presence.step(.fadeEnded(fence: fence))
                guard !followUp.isEmpty else { return }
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
        pointerState.syncPoll(visible: presence.isVisible, now: CACurrentMediaTime())
        guard presence.isVisible, pointerState.needsMonitors else {
            removeMouseMonitors()
            return
        }
        schedulePointerSample()
        let mask: NSEvent.EventTypeMask = [
            .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
            .leftMouseDown, .leftMouseUp,
        ]
        if localMouseMonitor == nil {
            localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
                nonisolated(unsafe) let local = event
                // This monitor is called on AppKit's main thread *before*
                // mouseDown/mouseUp. Store the edge before returning to AppKit.
                MainActor.assumeIsolated {
                    guard let self, let panel = self.panel else { return }
                    self.tracePointer("local", event: local)
                    let target = local.window === panel
                    let down = local.type == .leftMouseDown
                    if target && (down || local.type == .leftMouseUp) {
                        if down && MacPopupDismissal.willSuppress(local) { return }
                        let point = local.locationInWindow
                        self.pointerState.recordClick(
                            down: down, at: Vec2(Float(point.x), Float(panel.frame.height - point.y)))
                    }
                    self.reassertCursor(in: panel)
                    let delivered = target && (local.type == .mouseMoved || local.type == .leftMouseDragged
                        || local.type == .rightMouseDragged || local.type == .otherMouseDragged)
                    let point = local.window?.convertPoint(toScreen: local.locationInWindow) ?? local.locationInWindow
                    self.queuePointerSample(point, delivered: delivered)
                }
                return event
            }
        }
        if globalMouseMonitor == nil {
            globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
                nonisolated(unsafe) let sample = event
                MainActor.assumeIsolated {
                    guard let self, let panel = self.panel else { return }
                    self.tracePointer("global", event: sample)
                    self.reassertCursor(in: panel)
                    self.queuePointerSample(sample.locationInWindow, delivered: false)
                }
            }
        }
    }

    private func reassertCursor(in panel: NSPanel) {
        guard pointerState.cursor != nil else { return }
        let mouse = Self.localMouse(in: panel)
        if let cursor = pointerState.reapplyCursor(at: mouse.point, inside: mouse.inside) {
            MacOSCursorCache.shared.apply(cursor)
        }
    }

    private func removeMouseMonitors() {
        pendingSample = nil
        holdDeadlineTimer?.invalidate()
        holdDeadlineTimer = nil
        scheduledPointerDeadline = nil
        if let monitor = localMouseMonitor {
            NSEvent.removeMonitor(monitor)
            localMouseMonitor = nil
        }
        if let monitor = globalMouseMonitor {
            NSEvent.removeMonitor(monitor)
            globalMouseMonitor = nil
        }
    }

    private func queuePointerSample(_ point: NSPoint, delivered: Bool) {
        let needsWake = pendingSample == nil
        pendingSample = (point, delivered)
        guard needsWake else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, let sample = self.pendingSample else { return }
            self.pendingSample = nil
            self.handlePointerSample(reportedByTarget: sample.delivered, eventPoint: sample.point)
        }
    }

    private func handlePointerSample(reportedByTarget: Bool = false, eventPoint: NSPoint? = nil) {
        guard presence.isVisible, pointerState.isWanted, let panel, let view = metalView else { return }
        if options.resolvedPlacement?.isFollowPointer == true {
            placeFollowPointer(eventPoint ?? NSEvent.mouseLocation)
        } else if options.followPointer && options.display == .underPointer && view.owner?.overlayPositionManaged != false {
            refollowPointer()
        }
        let mouse = Self.localMouse(in: panel)
        let now = CACurrentMediaTime()
        if pointerState.pollDue(now) {
            tracePointer("poll")
            pointerState.rearmPoll(now: now)
        }
        let wasInside = pointerState.inside
        let displayChanged = options.followPointer && pointerState.sampleDisplay(lastDisplayId)
        _ = pointerState.read(buttons: UInt(NSEvent.pressedMouseButtons), now: now, at: mouse.point,
                              inside: mouse.inside, displayChanged: displayChanged)
        if let lost = pointerState.takeLostBeforePosition() {
            if let recover = view.onPointerReleaseLost { recover(lost, view.nowSeconds()) }
            else { view.onPointerUp?(lost, .primary, .none, view.nowSeconds()) }
        }
        // Targeted AppKit events already reached the view. Moves over
        // passthrough regions and sampled releases have no such delivery.
        if let point = pointerState.takePosition(), pointerState.resolvedInput != .none, !reportedByTarget {
            if mouse.inside || pointerState.isCaptured {
                view.onPointerMove?(point, MacOSKeyMapper.mods(from: NSEvent.modifierFlags), view.nowSeconds())
            } else if wasInside {
                view.onPointerExit?(view.nowSeconds())
            }
        }
        syncMousePassthrough()
        installMouseMonitorsIfNeeded()
    }

    private func schedulePointerSample() {
        let due = pointerState.pollDeadline(occluded: canDraw?() == false)
        if due == scheduledPointerDeadline { return }
        holdDeadlineTimer?.invalidate()
        scheduledPointerDeadline = due
        guard let due else { holdDeadlineTimer = nil; return }
        let timer = Timer(timeInterval: max(0.001, due - CACurrentMediaTime()), repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.scheduledPointerDeadline == due else { return }
                self.scheduledPointerDeadline = nil
                self.holdDeadlineTimer = nil
                self.handlePointerSample()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        holdDeadlineTimer = timer
    }

    private func sampleOcclusion(notification: Bool = false) {
        guard let panel, presence.isOrdered, panel.isVisible else { return }
        if notification && !frameInProgress { framePacer.beginTurn() }
        // Read AppKit outside the mutating access to the pacer. A native
        // occlusion notification is allowed to arrive synchronously.
        let reported = (notification || framePacer.observation == nil)
            && !panel.occlusionState.contains(.visible)
        let covered = framePacer.sample(notification: notification) { reported }
        guard let prior = onOcclusion?(covered) else { return }
        if covered {
            metalView?.resetDamageForSurfaceChange()
        } else {
            framePacer.uncovered(prior: prior, now: CACurrentMediaTime() - clockOrigin)
            frameRequested = true
        }
        metalView?.forgetSettledFrame()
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
            // Poll only on the relevant deadline. A timer may advance the
            // application sooner without creating or acquiring a drawable.
            let retry = retryAt ?? (covered ? now : .infinity)
            let poll = (nextFramelessWake?()).map { max($0, lastFramelessPoll + 1 / displayLink.refreshHz) }
            let next = min(poll ?? .infinity, retry)
            displayLink.sleep(until: next.isFinite ? next : nil, now: now, timeScale: 1)
            return
        }
        if let delay = frameHoldDelay?() {
            displayLink.sleep(until: now + delay, now: now, timeScale: 1)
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
        guard !frameInProgress else { return }
        frameInProgress = true
        defer { frameInProgress = false }
        framePacer.beginTurn()
        let now = CACurrentMediaTime() - clockOrigin
        sampleOcclusion()
        let covered = presence.isOrdered && canDraw?() == false
        let gate = framePacer.decide(covered: covered, at: now)
        guard let view = metalView, presence.isOrdered, gate == .draw else {
            if let due = nextFramelessWake?(), due <= now, lastFramelessPoll + 1 / displayLink.refreshHz <= now {
                lastFramelessPoll = now
                framePacer.steppedWake()
                pollFrameless?(now)
            }
            if gate == .occluded(recheck: true) {
                framePacer.missed(.occluded, at: now)
            }
            scheduleNextFrame()
            return
        }
        if let delay = frameHoldDelay?() {
            displayLink.sleep(until: now + delay, now: now, timeScale: 1)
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
        framePacer.claimed()
        let snapshot = view.renderFrame(visible: presence.isVisible, drawing: true, targetTimestamp: target, quietTimer: quietTimer)
        trackSubmission(snapshot, previous: previous, view: view)
        onSurfaceSnapshot?(snapshot)
        consumeLiveFit()
        scheduleNextFrame()
    }

    private func trackSubmission(_ snapshot: OverlaySurfaceSnapshot, previous: UInt64, view: RuneOverlayMetalView<State>) {
        if view.lastFrameWasUnchanged { return }
        if snapshot.frameCount != previous {
            displayLink.submitted()
            framePacer.submitted()
            retryDelay = 1 / displayLink.refreshHz
        } else if view.hasRenderer, view.onEvaluateFrame != nil {
            // WindowServer can decline a drawable while a panel is changing spaces.
            frameRequested = true
            if framePacer.observation == true {
                framePacer.missed(.occluded, at: view.nowSeconds())
            } else {
                // Keep the Swift host's refresh-relative starvation delay.
                framePacer.delayed(until: view.nowSeconds() + retryDelay)
                retryDelay = min(1, retryDelay * 2)
            }
        }
    }

    private func stopFrameLoop() {
        scheduledPointerDeadline = nil
        holdDeadlineTimer?.invalidate()
        holdDeadlineTimer = nil
        frameRequested = false
        quietTimerRequested = false
        framePacer.hidden()
        retryDelay = 1 / displayLink.refreshHz
        displayLink.stop()
    }

}
#endif
