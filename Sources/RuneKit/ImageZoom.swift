import Foundation
import Rune

/// Zoom and pan state for a fitted image inside a clipping viewport (`rune_kit::image_zoom::math`).
/// `scale` is relative to the fitted size (`1.0` = fit). `x` and `y` offset the image's center
/// from the viewport's center in points.
public struct ZoomView: Sendable, Equatable {
    public var scale: Float
    public var x: Float
    public var y: Float

    public static let fit = ZoomView(scale: 1.0, x: 0.0, y: 0.0)

    public init(scale: Float = 1.0, x: Float = 0.0, y: Float = 0.0) {
        self.scale = scale
        self.x = x
        self.y = y
    }
}

/// Fitted image and viewport dimensions for clamping zoom and pan (`rune_kit::image_zoom::math::ZoomBounds`).
public struct ZoomBounds: Sendable, Equatable {
    public var width: Float
    public var height: Float
    public var viewportWidth: Float
    public var viewportHeight: Float
    public var maxScale: Float

    public init(
        width: Float = 0,
        height: Float = 0,
        viewportWidth: Float = 0,
        viewportHeight: Float = 0,
        maxScale: Float = 8.0
    ) {
        self.width = width
        self.height = height
        self.viewportWidth = viewportWidth
        self.viewportHeight = viewportHeight
        self.maxScale = maxScale
    }
}

/// Pure math helpers for zoom/pan clamping and anchor-preserving scaling (`rune_kit::image_zoom::math`).
public enum ImageZoomMath {
    public static let maxNaturalZoom: Float = 8.0
    public static let step: Float = Float(2.0).squareRoot()

    public static func maxScale(fitRatio: Float) -> Float {
        max(1.0, maxNaturalZoom / fitRatio)
    }

    public static func detailScale(fitRatio: Float) -> Float {
        let actual = 1.0 / fitRatio
        return actual >= 1.5 ? actual : 2.0
    }

    public static func wheelZoomFactor(deltaY: Float) -> Float {
        if deltaY.isNaN { return .nan }
        let clamped = min(max(deltaY, -30.0), 30.0)
        return expf(-clamped / 100.0)
    }

    public static func clampAxis(offset: Float, size: Float, viewport: Float) -> Float {
        let limit = max(0.0, (size - viewport) / 2.0)
        return offset.clamped(to: -limit...limit) + 0.0
    }

    public static func clampView(_ view: ZoomView, bounds: ZoomBounds) -> ZoomView {
        ZoomView(
            scale: view.scale,
            x: clampAxis(offset: view.x, size: bounds.width * view.scale, viewport: bounds.viewportWidth),
            y: clampAxis(offset: view.y, size: bounds.height * view.scale, viewport: bounds.viewportHeight)
        )
    }

    public static func zoomAt(
        _ view: ZoomView,
        scale: Float,
        anchor: Vec2,
        bounds: ZoomBounds
    ) -> ZoomView {
        if scale.isNaN { return clampView(view, bounds: bounds) }
        let next = scale.clamped(to: 1.0...max(1.0, bounds.maxScale))
        let ratio = next / view.scale
        return clampView(
            ZoomView(
                scale: next,
                x: anchor.x - (anchor.x - view.x) * ratio,
                y: anchor.y - (anchor.y - view.y) * ratio
            ),
            bounds: bounds
        )
    }

    public static func panBy(_ view: ZoomView, delta: Vec2, bounds: ZoomBounds) -> ZoomView {
        clampView(
            ZoomView(scale: view.scale, x: view.x + delta.x, y: view.y + delta.y),
            bounds: bounds
        )
    }
}

/// Critically damped spring glide for smooth zoom transitions (`rune_kit::image_zoom::glide`).
public struct ImageZoomGlide: Sendable, Equatable {
    private static let duration: Double = 0.3

    public struct SpringAxis: Sendable, Equatable {
        public var value: Double
        public var target: Double
        public var velocity: Double

        public init(value: Double) {
            self.value = value
            self.target = value
            self.velocity = 0.0
        }

        public var isResting: Bool {
            abs(value - target) < 0.005 && abs(velocity) < 0.02
        }

        public mutating func step(dt: Double) {
            let x0 = value - target
            let v0 = velocity
            if x0 == 0.0 && v0 == 0.0 { return }
            let t = min(max(dt, 0.0), 0.1)
            if t == 0.0 { return }
            let w = (2.0 * Double.pi) / ImageZoomGlide.duration
            let e = exp(-w * t)
            let d = e * (1.0 + w * t) * x0 + e * t * v0
            let nextV = -e * w * w * t * x0 + e * (1.0 - w * t) * v0
            if abs(d) < 0.005 && abs(nextV) < 0.02 {
                value = target
                velocity = 0.0
                return
            }
            value = target + d
            velocity = nextV
        }
    }

    public var scale: SpringAxis
    public var x: SpringAxis
    public var y: SpringAxis

    public init(view: ZoomView = .fit) {
        self.scale = SpringAxis(value: Double(view.scale))
        self.x = SpringAxis(value: Double(view.x))
        self.y = SpringAxis(value: Double(view.y))
    }

    public var shown: ZoomView {
        ZoomView(scale: Float(scale.value), x: Float(x.value), y: Float(y.value))
    }

    public var goal: ZoomView {
        ZoomView(scale: Float(scale.target), x: Float(x.target), y: Float(y.target))
    }

    public mutating func setTarget(_ view: ZoomView) {
        scale.target = Double(view.scale)
        x.target = Double(view.x)
        y.target = Double(view.y)
    }

    /// Clamp the moving view and destination independently on a viewport resize.
    /// Only an axis which hit a new limit loses its velocity.
    public mutating func clamp(_ bounds: ZoomBounds) {
        let maximum = Double(max(1, bounds.maxScale))
        if scale.value > maximum || scale.value < 1 {
            scale.value = min(max(1, scale.value), maximum)
            scale.velocity = 0
        }
        scale.target = min(max(1, scale.target), maximum)
        let shown = Float(scale.value)
        let goal = Float(scale.target)
        func clampAxis(_ axis: inout SpringAxis, size: Float, viewport: Float) {
            let currentLimit = Double(max((size * shown - viewport) / 2, 0))
            let targetLimit = Double(max((size * goal - viewport) / 2, 0))
            if abs(axis.value) > currentLimit {
                axis.value = min(max(axis.value, -currentLimit), currentLimit) + 0
                axis.velocity = 0
            }
            if abs(axis.target) > targetLimit {
                axis.target = min(max(axis.target, -targetLimit), targetLimit) + 0
            }
        }
        clampAxis(&x, size: bounds.width, viewport: bounds.viewportWidth)
        clampAxis(&y, size: bounds.height, viewport: bounds.viewportHeight)
    }

    @discardableResult
    public mutating func step(dt: Double) -> Bool {
        scale.step(dt: dt)
        x.step(dt: dt)
        y.step(dt: dt)
        return !(scale.isResting && x.isResting && y.isResting)
    }
}

/// Element keys used by `Preview` (`rune_kit::image_zoom`).
public enum ImageZoomKeys {
    public static let preview = "image-preview"
    public static let close = "image-preview-close"
    public static let body = "image-preview-body"
    public static let controls = "image-preview-controls"
    public static let backdrop = "image-preview-backdrop"
    public static let leading = "image-preview-leading"
    public static let trailing = "image-preview-trailing"
    public static let zoomLevel = "image-preview-zoom-level"
    public static let zoomOut = "image-preview-zoom-out"
    public static let zoomIn = "image-preview-zoom-in"
    public static let divider = "image-preview-divider"
}

/// The press under way on the preview (`rune_kit::image_zoom::gesture::Gesture`).
public enum ImageZoomGesture: Sendable, Equatable {
    case idle
    case backdropPress
    case panning(onBackdrop: Bool, moved: Bool, cursor: Vec2)
}

/// Preview gesture + glide machine state (`rune_kit::image_zoom::gesture::State`).
public enum ImageZoomMachineState: Sendable, Equatable {
    case still(ImageZoomGesture)
    case gliding(gesture: ImageZoomGesture, last: Double)

    public static let `default`: ImageZoomMachineState = .still(.idle)

    public var isDragging: Bool {
        switch self {
        case .still(.panning), .gliding(.panning, _):
            return true
        default:
            return false
        }
    }
}

/// Events for `imageZoomStep` (`rune_kit::image_zoom::gesture::Event`).
public enum ImageZoomEvent: Sendable, Equatable {
    case pointerDown(onBody: Bool, onBackdrop: Bool, zoomed: Bool, at: Vec2)
    case pointerMoved(at: Vec2)
    case pointerUp
    case pointerCancel
    case click(onBackdrop: Bool)
    case follow(zoomed: Bool)
    case glideStart(now: Double)
    case glideSettled(zoomed: Bool)
}

/// Effects emitted by `imageZoomStep` (`rune_kit::image_zoom::gesture::Effect`).
public enum ImageZoomEffect: Sendable, Equatable {
    case pan(Vec2)
    case frames
    case close
}

/// Pure transition function for `ImageZoomMachineState` (`gesture::step`).
public func imageZoomStep(
    _ state: inout ImageZoomMachineState,
    _ event: ImageZoomEvent
) -> [ImageZoomEffect] {
    let gesture: ImageZoomGesture
    let glidingLast: Double?
    switch state {
    case .still(let g):
        gesture = g
        glidingLast = nil
    case .gliding(let g, let last):
        gesture = g
        glidingLast = last
    }

    func setGesture(_ g: ImageZoomGesture) {
        if let last = glidingLast {
            state = .gliding(gesture: g, last: last)
        } else {
            state = .still(g)
        }
    }

    let isPanning: Bool
    if case .panning = gesture { isPanning = true } else { isPanning = false }

    switch event {
    case .pointerDown(let onBody, let onBackdrop, let zoomed, let at):
        if zoomed && onBody {
            setGesture(.panning(onBackdrop: onBackdrop, moved: false, cursor: at))
        } else {
            setGesture(onBackdrop ? .backdropPress : .idle)
        }
        return []

    case .pointerMoved(let at):
        guard case .panning(_, _, let cursor) = gesture else { return [] }
        let delta = Vec2(at.x - cursor.x, at.y - cursor.y)
        if delta.x == 0 && delta.y == 0 { return [] }
        setGesture(.panning(onBackdrop: false, moved: true, cursor: at))
        return [.pan(delta)]

    case .pointerUp:
        if case .panning(let onBackdrop, let moved, _) = gesture {
            setGesture(!moved && onBackdrop ? .backdropPress : .idle)
        }
        return []

    case .pointerCancel:
        if isPanning { setGesture(.idle) }
        return []

    case .click(let onBackdrop):
        guard gesture == .backdropPress else { return [] }
        setGesture(.idle)
        return onBackdrop ? [.close] : []

    case .glideStart(let now):
        let nextGesture = isPanning ? .idle : gesture
        let started = (glidingLast == nil)
        state = .gliding(gesture: nextGesture, last: glidingLast ?? now)
        return started ? [.frames] : []

    case .follow(let zoomed):
        let nextGesture = (isPanning && !zoomed) ? .idle : gesture
        state = .still(nextGesture)
        return []

    case .glideSettled(let zoomed):
        guard glidingLast != nil else { return [] }
        state = .still((isPanning && !zoomed) ? .idle : gesture)
        return []
    }
}

/// Measurement runs on the view's immutable snapshot. A new clamp must reach
/// the next input event even if it precedes a rebuild. Ordinary gesture writes
/// still detach copies of the Swift state before mutating them.
private struct MeasuredPose<Value: Sendable>: Sendable {
    private final class Storage: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Value

        init(_ value: Value) { self.value = value }

        func read() -> Value {
            lock.lock()
            defer { lock.unlock() }
            return value
        }

        func write(_ value: Value) {
            lock.lock()
            self.value = value
            lock.unlock()
        }
    }

    private var storage: Storage

    init(_ value: Value) { storage = Storage(value) }

    var value: Value {
        get { storage.read() }
        set {
            if isKnownUniquelyReferenced(&storage) {
                storage.write(newValue)
            } else {
                storage = Storage(newValue)
            }
        }
    }

    func updateFromMeasurement(_ value: Value) { storage.write(value) }
}

private struct PreviewPose: Sendable {
    var view: ZoomView
    var glide: ImageZoomGlide
}

private func zoomLevel(scale: Float, fit: Float) -> UInt32 {
    let percentage = (scale * max(0, fit) * 100).rounded()
    guard percentage > 0 else { return 0 }
    return percentage >= Float(UInt32.max) ? .max : UInt32(percentage)
}

private func observeZoomLayout(_ rect: [Float], size: inout Vec2?, tx: inout Tx) {
    guard rect.count >= 4 else { tx.liveOnly(); return }
    let next = Vec2(rect[2], rect[3])
    guard next.x.isFinite, next.y.isFinite, next.x > 0, next.y > 0 else {
        tx.liveOnly()
        return
    }
    if let size, abs(next.x - size.x) <= 0.5, abs(next.y - size.y) <= 0.5 {
        tx.liveOnly()
        return
    }
    size = next
}

private func usableZoomWheel(_ event: WheelEvent, pinch: Bool) -> Bool {
    event.dy.isFinite && (pinch ? event.x.isFinite && event.y.isFinite : event.dx.isFinite)
}

private final class ImageZoomMeasureBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _bounds: ZoomBounds
    private var _fitRatio: Float
    private var _reducedMotion: Bool

    init(bounds: ZoomBounds, fitRatio: Float, reducedMotion: Bool) {
        self._bounds = bounds
        self._fitRatio = fitRatio
        self._reducedMotion = reducedMotion
    }

    var bounds: ZoomBounds {
        get { lock.lock(); defer { lock.unlock() }; return _bounds }
        set { lock.lock(); _bounds = newValue; lock.unlock() }
    }

    var fitRatio: Float {
        get { lock.lock(); defer { lock.unlock() }; return _fitRatio }
        set { lock.lock(); _fitRatio = newValue; lock.unlock() }
    }

    var reducedMotion: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _reducedMotion }
        set { lock.lock(); _reducedMotion = newValue; lock.unlock() }
    }

    func setMeasure(bounds: ZoomBounds, fitRatio: Float) {
        lock.lock()
        _bounds = bounds
        _fitRatio = fitRatio
        lock.unlock()
    }
}

public typealias ImageZoom = ImageZoomState

/// Interactive pan/zoom/double-click/wheel state for `ImageZoom` (`rune_kit::image_zoom`).
public struct ImageZoomState: Sendable, Equatable {
    public enum Gesture: Sendable, Equatable {
        case idle
        case backdropPress
        case panning(onBackdrop: Bool, moved: Bool, cursor: Vec2)
    }

    private var pose: MeasuredPose<PreviewPose>
    public var view: ZoomView {
        get { pose.value.view }
        set { pose.value.view = newValue }
    }
    public var glide: ImageZoomGlide {
        get { pose.value.glide }
        set { pose.value.glide = newValue }
    }
    public private(set) var measuredSize: Vec2?
    public var gesture: Gesture
    public var phaseState: ImageZoomMachineState
    public var isOpen: Bool
    private let measureBox: ImageZoomMeasureBox
    public let panLive: Live<Vec2>

    public var bounds: ZoomBounds {
        get { measureBox.bounds }
        nonmutating set { measureBox.bounds = newValue }
    }

    public var fitRatio: Float {
        get { measureBox.fitRatio }
        nonmutating set { measureBox.fitRatio = newValue }
    }

    public var reducedMotion: Bool {
        get { measureBox.reducedMotion }
        nonmutating set { measureBox.reducedMotion = newValue }
    }

    public init(
        view: ZoomView = .fit,
        isOpen: Bool = false,
        bounds: ZoomBounds = ZoomBounds(maxScale: 1),
        fitRatio: Float = 1.0,
        reducedMotion: Bool = false
    ) {
        self.pose = MeasuredPose(PreviewPose(view: view, glide: ImageZoomGlide(view: view)))
        self.gesture = .idle
        self.phaseState = .default
        self.isOpen = isOpen
        self.measureBox = ImageZoomMeasureBox(bounds: bounds, fitRatio: fitRatio, reducedMotion: reducedMotion)
        self.panLive = Live<Vec2>(Vec2(view.x, view.y))
    }

    public static func == (lhs: ImageZoomState, rhs: ImageZoomState) -> Bool {
        lhs.view == rhs.view
            && lhs.glide == rhs.glide
            && lhs.gesture == rhs.gesture
            && lhs.phaseState == rhs.phaseState
            && lhs.isOpen == rhs.isOpen
            && lhs.bounds == rhs.bounds
            && lhs.fitRatio == rhs.fitRatio
            && lhs.reducedMotion == rhs.reducedMotion
            && lhs.measuredSize == rhs.measuredSize
    }

    /// The view currently shown (`glide.shown`).
    public var currentView: ZoomView { glide.shown }

    /// Zoom as a whole percentage of the image's natural size (`image_zoom::ImageZoom::level`).
    public var level: UInt32 {
        // Preserve the public initializer's legacy fallback for explicitly
        // unmeasured (zero) fits, without rounding up small positive fits.
        let ratio = fitRatio
        return zoomLevel(scale: currentView.scale, fit: ratio > 0 ? ratio : Float.ulpOfOne)
    }

    public var scale: Float { currentView.scale }
    public var minScale: Float { 1 }
    public var maxScale: Float { max(1, bounds.maxScale) }
    public var canZoomIn: Bool { glide.goal.scale < maxScale }
    public var canZoomOut: Bool { glide.goal.scale > 1 }
    public var offset: Vec2 {
        let shown = ImageZoomMath.clampView(currentView, bounds: bounds)
        return Vec2(shown.x, shown.y)
    }

    public func setReducedMotion(_ enabled: Bool) { reducedMotion = enabled }

    mutating func observeLayout(_ rect: [Float], tx: inout Tx) {
        observeZoomLayout(rect, size: &measuredSize, tx: &tx)
    }

    public var isZoomed: Bool { currentView.scale > 1.0 }

    /// Whether Escape should fit back to 1.0 before closing (`glide.goal.scale > 1.0`).
    public var ownsEscape: Bool { glide.goal.scale > 1.0 }

    /// Whether a glide animation is currently running.
    public var isGliding: Bool {
        if case .gliding = phaseState { return true }
        return false
    }

    public var isDragging: Bool {
        if case .panning = gesture { return true }
        return phaseState.isDragging
    }

    public mutating func openLightbox() {
        isOpen = true
        reset()
    }

    public mutating func closeLightbox() {
        isOpen = false
        gesture = .idle
        phaseState = .default
    }

    public mutating func reset() {
        view = .fit
        glide = ImageZoomGlide(view: .fit)
        gesture = .idle
        phaseState = .default
        panLive.set(.zero)
    }

    @discardableResult
    internal func syncPan() -> ZoomView {
        let v = ImageZoomMath.clampView(currentView, bounds: bounds)
        panLive.set(Vec2(v.x, v.y))
        return v
    }

    /// Steps an active glide to `now`; returns `true` while a glide is active.
    @discardableResult
    public mutating func poll(now: Double, tx: inout Tx) -> Bool {
        guard case .gliding(let g, let last) = phaseState else { return false }
        let moving = glide.step(dt: now - last)
        view = glide.shown
        _ = syncPan()
        phaseState = .gliding(gesture: g, last: now)
        if moving {
            tx.wakeAfter(0.0)
        } else {
            _ = run(.glideSettled(zoomed: currentView.scale > 1.0), tx: &tx)
        }
        return true
    }

    /// Convenience `poll` without `Tx`.
    @discardableResult
    public mutating func poll(now: Double) -> Bool {
        var tx = Tx()
        return poll(now: now, tx: &tx)
    }

    /// Steps zoom in by `√2` toward center (`Cmd++`).
    public mutating func zoomIn(tx: inout Tx, now: Double? = nil) {
        stepBy(ImageZoomMath.step, tx: &tx, now: now)
    }

    /// Steps zoom out by `√2` toward center (`Cmd+-`).
    public mutating func zoomOut(tx: inout Tx, now: Double? = nil) {
        stepBy(1.0 / ImageZoomMath.step, tx: &tx, now: now)
    }

    /// Smoothly fits back to 100% fit (`Cmd+0` / `0` / Escape when zoomed).
    public mutating func fit(tx: inout Tx, now: Double? = nil) {
        ease(to: .fit, tx: &tx, now: now)
    }

    /// Ease toward one display point per natural image unit.
    public mutating func actualSize(tx: inout Tx) {
        let ratio = fitRatio
        let target = ratio > 0 ? min(1 / ratio, maxScale) : 1
        ease(to: ImageZoomMath.zoomAt(glide.goal, scale: target, anchor: .zero, bounds: bounds), tx: &tx)
    }

    /// Set scale immediately, anchoring the image to a point in the preview body.
    public mutating func zoomAt(_ scale: Float, at: Vec2, tx: inout Tx) {
        guard !scale.isNaN, at.x.isFinite, at.y.isFinite else { return }
        let b = bounds
        let v = ImageZoomMath.clampView(currentView, bounds: b)
        follow(ImageZoomMath.zoomAt(v, scale: scale, anchor: centered(at), bounds: b), tx: &tx)
    }

    public mutating func panBy(_ delta: Vec2, tx: inout Tx) {
        guard delta.x.isFinite, delta.y.isFinite else { return }
        let wasStill = !isGliding
        let wasDragging = isDragging
        let b = bounds
        let v = ImageZoomMath.clampView(currentView, bounds: b)
        let to = ImageZoomMath.panBy(v, delta: delta, bounds: b)
        follow(to, tx: &tx)
        if wasStill && wasDragging == isDragging && to.scale == v.scale { tx.liveOnly() }
    }

    /// Double-click at viewport-centered `at`: 100% natural scale (or 2x) / fit.
    public mutating func detail(at: Vec2, tx: inout Tx, now: Double? = nil) {
        if glide.goal.scale > 1.0 {
            fit(tx: &tx, now: now)
            return
        }
        let targetScale = ImageZoomMath.detailScale(fitRatio: fitRatio)
        let to = ImageZoomMath.zoomAt(glide.goal, scale: targetScale, anchor: at, bounds: bounds)
        ease(to: to, tx: &tx, now: now)
    }

    public mutating func follow(_ to: ZoomView, tx: inout Tx) {
        _ = run(.follow(zoomed: to.scale > 1.0), tx: &tx)
        glide = ImageZoomGlide(view: to)
        view = to
        _ = syncPan()
        tx.instant()
    }

    public mutating func ease(to: ZoomView, tx: inout Tx, now: Double? = nil) {
        if reducedMotion {
            follow(to, tx: &tx)
            return
        }
        glide.setTarget(to)
        _ = run(.glideStart(now: now ?? tx.clock), tx: &tx)
    }

    private mutating func stepBy(_ factor: Float, tx: inout Tx, now: Double?) {
        let goal = glide.goal
        let to = ImageZoomMath.zoomAt(goal, scale: goal.scale * factor, anchor: .zero, bounds: bounds)
        ease(to: to, tx: &tx, now: now)
    }

    /// Runs the gesture machine on `event` and executes emitted effects; returns `true` when closing.
    @discardableResult
    public mutating func run(_ event: ImageZoomEvent, tx: inout Tx) -> Bool {
        var shouldClose = false
        for effect in imageZoomStep(&phaseState, event) {
            switch effect {
            case .pan(let d):
                let b = bounds
                let v = ImageZoomMath.clampView(currentView, bounds: b)
                let to = ZoomView(
                    scale: v.scale,
                    x: ImageZoomMath.clampAxis(offset: v.x + d.x, size: b.width * v.scale, viewport: b.viewportWidth),
                    y: ImageZoomMath.clampAxis(offset: v.y + d.y, size: b.height * v.scale, viewport: b.viewportHeight)
                )
                follow(to, tx: &tx)
            case .frames:
                tx.wakeAfter(0.0)
            case .close:
                shouldClose = true
            }
        }
        return shouldClose
    }

    /// Measures the preview body rect `[x, y, w, h]` and fitted image size for `window` and `natural`.
    @discardableResult
    public func measure(window: Vec2, natural: Vec2) -> (body: [Float], fitted: Vec2) {
        measure(window: window, natural: natural, band: 44)
    }

    @discardableResult
    public func measure(window rawWindow: Vec2, natural: Vec2, band rawBand: Float) -> (body: [Float], fitted: Vec2) {
        let window = Vec2(rawWindow.x.isFinite ? max(rawWindow.x, 0) : 0,
                          rawWindow.y.isFinite ? max(rawWindow.y, 0) : 0)
        let band: Float = rawBand.isFinite ? max(rawBand, 0) : 0
        let pad: Float = 12
        let side = min(max(window.x * 0.03, 8.0), 36.0)
        let body = [side, band, max(window.x - 2.0 * side, 1.0), max(window.y - 2.0 * band, 1.0)]
        let nw = natural.x.isFinite ? max(natural.x, 1) : 1
        let nh = natural.y.isFinite ? max(natural.y, 1) : 1
        let k = min(min(max(body[2] - 2.0 * pad, 1.0) / nw, max(body[3] - 2.0 * pad, 1.0) / nh), 1.0)
        let fitted = Vec2(nw * k, nh * k)
        let limits = ZoomBounds(
            width: fitted.x, height: fitted.y,
            viewportWidth: body[2], viewportHeight: body[3],
            maxScale: ImageZoomMath.maxScale(fitRatio: k)
        )
        measureBox.setMeasure(bounds: limits, fitRatio: k)
        var next = pose.value
        let followedShown = next.view == next.glide.shown
        next.glide.clamp(limits)
        if followedShown {
            next.view = next.glide.shown
        } else {
            // Legacy direct Swift controls can set a separate preview destination.
            var target = ImageZoomGlide(view: next.view)
            target.clamp(limits)
            next.view = target.shown
        }
        pose.updateFromMeasurement(next)
        _ = syncPan()
        return (body, fitted)
    }

    /// Where the image sits inside the body at pan zero, syncing the live pan offset (`ImageZoom::image_base_rect`).
    public func imageBaseRect(body: [Float], fitted: Vec2) -> [Float] {
        let v = syncPan()
        let w = fitted.x * v.scale
        let h = fitted.y * v.scale
        return [(body[2] - w) * 0.5, (body[3] - h) * 0.5, w, h]
    }

    /// Where the image sits inside the body `[x, y, w, h]` including pan.
    public func imageRect(body: [Float], fitted: Vec2) -> [Float] {
        let v = ImageZoomMath.clampView(currentView, bounds: bounds)
        let w = fitted.x * v.scale
        let h = fitted.y * v.scale
        return [body[2] * 0.5 + v.x - w * 0.5, body[3] * 0.5 + v.y - h * 0.5, w, h]
    }

    public func hitsImage(_ at: Vec2) -> Bool {
        let b = bounds
        let v = ImageZoomMath.clampView(currentView, bounds: b)
        let x = at.x - b.viewportWidth * 0.5 - v.x
        let y = at.y - b.viewportHeight * 0.5 - v.y
        return abs(x) <= b.width * v.scale * 0.5 && abs(y) <= b.height * v.scale * 0.5
    }

    public func centered(_ at: Vec2) -> Vec2 {
        let b = bounds
        return Vec2(at.x - b.viewportWidth * 0.5, at.y - b.viewportHeight * 0.5)
    }

    /// Handles preview keys: `Cmd+=`/`Cmd++`, `Cmd+-`/`Cmd+_`, `Cmd+0`/`0`, and `Escape`.
    /// Returns `true` when Escape asks to close, `false` when handled, or `nil` when ignored.
    public mutating func handleKey(_ ev: KeyEvent, tx: inout Tx, now: Double? = nil) -> Bool? {
        let m = ev.mods
        let bare = !m.cmd && !m.ctrl && !m.alt && !m.logo
        switch ev.key {
        case .escape where ownsEscape:
            fit(tx: &tx, now: now)
            return false
        case .escape:
            return true
        case .text(let t) where bare && t == "0":
            fit(tx: &tx, now: now)
            return false
        case .command(let ch) where m.primaryAlone && !m.alt:
            switch ch {
            case "=", "+":
                zoomIn(tx: &tx, now: now)
                return false
            case "-", "_":
                zoomOut(tx: &tx, now: now)
                return false
            case "0":
                fit(tx: &tx, now: now)
                return false
            default:
                return nil
            }
        case .text(let t) where (m.cmd || m.ctrl) && !m.alt:
            switch t {
            case "=", "+":
                zoomIn(tx: &tx, now: now)
                return false
            case "-", "_":
                zoomOut(tx: &tx, now: now)
                return false
            case "0":
                fit(tx: &tx, now: now)
                return false
            default:
                return nil
            }
        default:
            return nil
        }
    }

    /// Handles a wheel event on the preview body (`ImageZoom::wheel`).
    @discardableResult
    public mutating func wheel(_ event: WheelEvent, tx: inout Tx) -> Bool {
        handleWheel(event, tx: &tx)
    }

    @discardableResult
    public mutating func magnify(_ event: MagnifyEvent, tx: inout Tx) -> Bool {
        handleMagnify(event, tx: &tx)
    }

    @discardableResult
    public mutating func handleWheel(_ e: WheelEvent, tx: inout Tx) -> Bool {
        let wasStill = !isGliding
        let wasDragging = isDragging
        let b = bounds
        let v = ImageZoomMath.clampView(currentView, bounds: b)
        let pinch = (e.mods.ctrl || e.mods.cmd) && !e.mods.alt
        guard usableZoomWheel(e, pinch: pinch) else { tx.liveOnly(); return true }
        let to: ZoomView
        if pinch {
            // Off macOS a pinch is a Ctrl + wheel; a browser's wheel runs the other way (#1431).
            to = ImageZoomMath.zoomAt(
                v,
                scale: v.scale * ImageZoomMath.wheelZoomFactor(deltaY: -e.dy),
                anchor: centered(Vec2(e.x, e.y)),
                bounds: b
            )
        } else {
            to = ImageZoomMath.panBy(v, delta: Vec2(e.dx, e.dy), bounds: b)
        }
        follow(to, tx: &tx)
        if !pinch && wasStill && isDragging == wasDragging && to.scale == v.scale {
            tx.liveOnly()
        }
        return true
    }

    /// Handles a trackpad magnify event on the preview body (`ImageZoom::magnify`).
    @discardableResult
    public mutating func handleMagnify(_ e: MagnifyEvent, tx: inout Tx) -> Bool {
        guard e.delta.isFinite, e.x.isFinite, e.y.isFinite else { tx.liveOnly(); return true }
        let v = ImageZoomMath.clampView(currentView, bounds: bounds)
        let deltaY = e.wheel ? -e.delta * 200.0 : -100.0 * logf(max(1.0 + e.delta, 0.01))
        let factor = ImageZoomMath.wheelZoomFactor(deltaY: deltaY)
        let to = ImageZoomMath.zoomAt(v, scale: v.scale * factor, anchor: centered(Vec2(e.x, e.y)), bounds: bounds)
        follow(to, tx: &tx)
        return true
    }

    /// Handles a drag event on the preview body (`onBody == true`) or backdrop band (`ImageZoom::press`).
    /// Returns `true` when the gesture asks to close the preview.
    public mutating func press(_ d: Drag, onBody: Bool, tx: inout Tx) -> Bool {
        let at = d.local
        switch d.phase {
        case .down:
            tx.focus(ImageZoomKeys.preview, focusVisible: false)
            let onBackdrop = !onBody || !hitsImage(at)
            _ = run(.pointerDown(onBody: onBody, onBackdrop: onBackdrop, zoomed: isZoomed, at: at), tx: &tx)
        case .move:
            let wasStill = !isGliding
            let wasDragging = isDragging
            let wasScale = currentView.scale
            _ = run(.pointerMoved(at: at), tx: &tx)
            if wasStill && isDragging == wasDragging && currentView.scale == wasScale {
                tx.liveOnly()
            }
        case .up where d.cancelled():
            _ = run(.pointerCancel, tx: &tx)
        case .up:
            _ = run(.pointerUp, tx: &tx)
            let onBackdrop = !onBody || !hitsImage(at)
            if run(.click(onBackdrop: onBackdrop), tx: &tx) {
                return true
            }
            if onBody && d.clicks == 2 {
                detail(at: centered(at), tx: &tx)
            }
        }
        if case .still(.panning) = phaseState {
            tx.instant()
        }
        return false
    }

    @discardableResult
    public mutating func key(_ event: KeyEvent, tx: inout Tx) -> Bool? {
        handleKey(event, tx: &tx)
    }

    public mutating func zoomIn(anchor: Vec2 = .zero) {
        let next = ImageZoomMath.zoomAt(view, scale: view.scale * ImageZoomMath.step, anchor: anchor, bounds: bounds)
        view = next
        glide.setTarget(next)
        _ = syncPan()
    }

    public mutating func zoomOut(anchor: Vec2 = .zero) {
        let next = ImageZoomMath.zoomAt(view, scale: view.scale / ImageZoomMath.step, anchor: anchor, bounds: bounds)
        view = next
        glide.setTarget(next)
        _ = syncPan()
    }

    public mutating func toggleDoubleClick(anchor: Vec2 = .zero, fitRatio: Float = 0.5) {
        let targetScale: Float = isZoomed ? 1.0 : ImageZoomMath.detailScale(fitRatio: fitRatio)
        let next = ImageZoomMath.zoomAt(view, scale: targetScale, anchor: anchor, bounds: bounds)
        view = next
        glide.setTarget(next)
        _ = syncPan()
    }

    public mutating func applyWheel(deltaY: Float, anchor: Vec2 = .zero) {
        let factor = ImageZoomMath.wheelZoomFactor(deltaY: deltaY)
        let next = ImageZoomMath.zoomAt(view, scale: view.scale * factor, anchor: anchor, bounds: bounds)
        view = next
        glide = ImageZoomGlide(view: next)
        _ = syncPan()
    }

    public mutating func pan(delta: Vec2) {
        let next = ImageZoomMath.panBy(view, delta: delta, bounds: bounds)
        view = next
        glide = ImageZoomGlide(view: next)
        _ = syncPan()
    }

    public mutating func pointerDown(onBody: Bool, onBackdrop: Bool, at: Vec2) {
        if isZoomed && onBody {
            gesture = .panning(onBackdrop: onBackdrop, moved: false, cursor: at)
        } else {
            gesture = onBackdrop ? .backdropPress : .idle
        }
    }

    @discardableResult
    public mutating func pointerMoved(to at: Vec2) -> Bool {
        guard case .panning(_, _, let cursor) = gesture else { return false }
        let delta = Vec2(at.x - cursor.x, at.y - cursor.y)
        if delta.x == 0 && delta.y == 0 { return false }
        gesture = .panning(onBackdrop: false, moved: true, cursor: at)
        pan(delta: delta)
        return true
    }

    /// Ends a pointer press; returns `true` when a clean backdrop click should close the lightbox.
    @discardableResult
    public mutating func pointerUp(onBackdrop: Bool) -> Bool {
        switch gesture {
        case .backdropPress:
            gesture = .idle
            if onBackdrop {
                closeLightbox()
                return true
            }
            return false
        case .panning(let startedOnBackdrop, let moved, _):
            gesture = .idle
            if !moved && startedOnBackdrop && onBackdrop {
                closeLightbox()
                return true
            }
            return false
        case .idle:
            return false
        }
    }
}

extension Kit {
    /// Inline zoomable image card with optional lightbox trigger (`rune_kit::image_zoom`).
    public func imageZoom<State>(
        key: String = "image-zoom",
        title: String? = nil,
        state: ImageZoomState,
        width: Float = 320,
        height: Float = 200,
        content: El<State>,
        onZoomIn: ((inout State) -> Void)? = nil,
        onZoomOut: ((inout State) -> Void)? = nil,
        onReset: ((inout State) -> Void)? = nil,
        onOpenLightbox: ((inout State) -> Void)? = nil
    ) -> El<State> {
        let pct = Int((state.view.scale * 100).rounded())
        var toolbar: El<State> = row()
            .key("\(key)-toolbar")
            .wFull()
            .px(10)
            .py(6)
            .itemsCenter()
            .justifyBetween()
            .bg(c.layer02)
            .borderSides(bottom: 1.0, color: c.borderMuted)
            .child(Rune.text(title ?? "Image").font(ty.smallMedium).color(c.textBase))

        var controls: El<State> = row().gap(6).itemsCenter()
            .child(Rune.text("\(pct)%").font(ty.small).color(c.textMuted))
        if let onZoomOut {
            controls = controls.child(button(key: "\(key)-out", "−", variant: .ghost, size: .sm) { s, _ in onZoomOut(&s) })
        }
        if let onZoomIn {
            controls = controls.child(button(key: "\(key)-in", "+", variant: .ghost, size: .sm) { s, _ in onZoomIn(&s) })
        }
        if let onReset, state.isZoomed {
            controls = controls.child(button(key: "\(key)-reset", "Fit", variant: .ghost, size: .sm) { s, _ in onReset(&s) })
        }
        if let onOpenLightbox {
            controls = controls.child(button(key: "\(key)-expand", "Expand", variant: .ghost, size: .sm) { s, _ in onOpenLightbox(&s) })
        }
        toolbar = toolbar.child(controls)

        let stage: El<State> = el()
            .key("\(key)-stage")
            .wFull()
            .h(height)
            .bg(c.bgDeep)
            .clip(true)
            .center()
            .child(
                content
                    .scale(state.view.scale)
                    .offset(state.view.x, state.view.y)
            )

        return col()
            .key(key)
            .w(width)
            .rounded(radius.lg)
            .bg(c.layer01)
            .border(1.0, c.borderMuted)
            .clip(true)
            .child(toolbar)
            .child(stage)
    }

    /// Full-screen image lightbox overlay with scrim, close button, and zoom controls.
    public func imageLightbox<State>(
        key: String = "image-lightbox",
        title: String? = nil,
        state: ImageZoomState,
        content: El<State>,
        onClose: @escaping (inout State) -> Void,
        onZoomIn: ((inout State) -> Void)? = nil,
        onZoomOut: ((inout State) -> Void)? = nil,
        onReset: ((inout State) -> Void)? = nil
    ) -> El<State> {
        guard state.isOpen else { return el().key("\(key)-closed") }
        let pct = Int((state.view.scale * 100).rounded())

        var header: El<State> = row()
            .wFull()
            .px(16)
            .py(10)
            .itemsCenter()
            .justifyBetween()
            .bg(c.layer01.alpha(0.92))
            .borderSides(bottom: 1.0, color: c.borderMuted)
            .child(Rune.text(title ?? "Preview").font(ty.uiMedium).color(c.textBase))

        var actions: El<State> = row().gap(8).itemsCenter()
            .child(Rune.text("\(pct)%").font(ty.small).color(c.textMuted))
        if let onZoomOut {
            actions = actions.child(button(key: "\(key)-out", "−", variant: .neutral, size: .sm) { s, _ in onZoomOut(&s) })
        }
        if let onZoomIn {
            actions = actions.child(button(key: "\(key)-in", "+", variant: .neutral, size: .sm) { s, _ in onZoomIn(&s) })
        }
        if let onReset {
            actions = actions.child(button(key: "\(key)-reset", "Reset", variant: .neutral, size: .sm) { s, _ in onReset(&s) })
        }
        actions = actions.child(iconButton(key: "\(key)-close", svg: KitIcons.close, label: RuneLabels.shared.label(for: .close), size: .sm, variant: .ghost) { s, _ in onClose(&s) })
        header = header.child(actions)

        return col()
            .key(key)
            .wFull()
            .hFull()
            .bg(c.scrim)
            .child(header)
            .child(
                el()
                    .wFull()
                    .grow(1)
                    .clip(true)
                    .center()
                    .child(
                        content
                            .scale(state.view.scale)
                            .offset(state.view.x, state.view.y)
                    )
            )
    }
}

// MARK: - Preview & Stage (rune_kit::image_zoom::{Preview, Stage, StageZoom})

/// Full-window image preview with bottom floating zoom bar (`rune_kit::image_zoom::Preview`).
public struct Preview<State> {
    private let update: (inout State, (inout ImageZoomState) -> Void) -> Void
    private let natural: Vec2
    private let image: El<State>
    private var closeHandler: ((inout State, inout Tx) -> Void)?
    private var keyHandler: ((inout State, KeyEvent, inout Tx) -> Bool)?
    private var dialogLabel: String?
    private var returnKey: String?
    public func label(_ text: String) -> Self { var c = self; c.dialogLabel = kitNonblank(text); return c }
    public func focusReturn(_ key: String) -> Self { var c = self; c.returnKey = kitNonblank(key); return c }

    private var controls = PreviewControls<State>()
    private var levelFormatter: (UInt32) -> String = { "\($0)%" }
    private var panCursorsEnabled: Bool = true

    public init(
        _ keyPath: WritableKeyPath<State, ImageZoomState>,
        natural: Vec2,
        image: El<State>
    ) {
        self.update = { s, body in body(&s[keyPath: keyPath]) }
        self.natural = natural
        self.image = image
    }

    /// Closure-lens initializer (`#2376`).
    public init(
        update: @escaping (inout State, (inout ImageZoomState) -> Void) -> Void,
        natural: Vec2,
        image: El<State>
    ) {
        self.update = update
        self.natural = natural
        self.image = image
    }

    public func controlsTransition(_ t: Transition) -> Self {
        var copy = self
        copy.controls.transition = t
        return copy
    }

    public func leading(_ accessory: El<State>) -> Self {
        var copy = self
        copy.controls.leading = accessory
        return copy
    }

    public func trailing(_ accessory: El<State>) -> Self {
        var copy = self
        copy.controls.trailing = accessory
        return copy
    }

    public func barFill(_ color: Color) -> Self {
        var copy = self
        copy.controls.barFill = color
        return copy
    }

    public func onClose(_ f: @escaping (inout State, inout Tx) -> Void) -> Self {
        var copy = self
        copy.closeHandler = f
        return copy
    }

    /// Handle a key before the preview's own zoom keys and Escape (`Preview::on_key`, `#1338`).
    public func onKey(_ f: @escaping (inout State, KeyEvent, inout Tx) -> Bool) -> Self {
        var copy = self
        copy.keyHandler = f
        return copy
    }

    public func icons(minus: SVGIcon, plus: SVGIcon) -> Self {
        var copy = self
        copy.controls.icons = (minus, plus)
        return copy
    }

    public func labels(zoomOut: String, fit: String, zoomIn: String, close: String) -> Self {
        var copy = self
        copy.controls.zoomLabels = (zoomOut, fit, zoomIn)
        copy.controls.closeLabel = close
        return copy
    }

    public func formatLevel(_ f: @escaping (UInt32) -> String) -> Self {
        var copy = self
        copy.levelFormatter = f
        return copy
    }

    /// Whether a zoomed image shows `grab`/`grabbing` cursors (`Preview::pan_cursors`, `#2122`).
    public func panCursors(_ on: Bool) -> Self {
        var copy = self
        copy.panCursorsEnabled = on
        return copy
    }

    internal static func defaultIcons(_ k: Kit) -> (minus: SVGIcon, plus: SVGIcon) {
        (minus: k.glyph.dash, plus: KitIcons.plus)
    }

    public func build(
        _ zoom: ImageZoomState,
        kit k: Kit,
        window: Vec2,
        reducedMotion: Bool = false
    ) -> El<State> {
        buildPreview(zoom, kit: k, window: window, reducedMotion: reducedMotion)
    }

    /// Fill the parent and remeasure the preview when its flex allocation changes.
    public func buildAuto(
        _ zoom: ImageZoomState, kit k: Kit, reducedMotion: Bool = false
    ) -> El<State> {
        buildPreview(zoom, kit: k, window: nil, reducedMotion: reducedMotion)
    }

    private func buildPreview(
        _ zoom: ImageZoomState, kit k: Kit, window explicit: Vec2?, reducedMotion: Bool
    ) -> El<State> {
        let window = explicit ?? zoom.measuredSize ?? .zero
        let pad = PreviewControls<State>.padding
        zoom.reducedMotion = reducedMotion
        let (body, fitted) = zoom.measure(window: window, natural: natural, band: PreviewControls<State>.band(k))
        let baseRect = zoom.imageBaseRect(body: body, fitted: fitted)
        let upd = update
        let close = closeHandler
        let firstKey = keyHandler
        let scale = zoom.currentView.scale
        let actions = PreviewZoomControls<State>(
            level: levelFormatter(zoom.level),
            out: { state, tx in upd(&state) { $0.zoomOut(tx: &tx) } },
            fit: { state, tx in upd(&state) { $0.fit(tx: &tx) } },
            into: { state, tx in upd(&state) { $0.zoomIn(tx: &tx) } }
        )

        let placedImage = image
            .absolute(x: baseRect[0], y: baseRect[1])
            .size(baseRect[2], baseRect[3])
            .liveOffset(zoom.panLive.binding)
            .rounded(k.radius.md * scale)
            .instantChanges()

        var bodyEl: El<State> = el()
            .key(ImageZoomKeys.body)
            .absolute(x: body[0], y: body[1])
            .size(body[2], body[3])
            .onDrag { s, drag, tx in
                var shouldClose = false
                upd(&s) { z in
                    shouldClose = z.press(drag, onBody: true, tx: &tx)
                }
                if shouldClose {
                    close?(&s, &tx)
                }
            }
            .onWheel { s, ev, tx in
                var handled = false
                upd(&s) { z in
                    handled = z.handleWheel(ev, tx: &tx)
                }
                return handled
            }
            .child(placedImage)

        if explicit == nil { bodyEl = bodyEl.instantChanges() }

        // Real pinch gestures arrive on every platform now (Wayland/Linux, Windows, web), so the
        // body takes magnify everywhere (upstream 9c5896382 dropped the macOS-only gate).
        bodyEl = bodyEl.onMagnify { s, ev, tx in
            var handled = false
            upd(&s) { z in
                handled = z.handleMagnify(ev, tx: &tx)
            }
            return handled
        }

        if zoom.isZoomed {
            bodyEl = bodyEl.clipFadeLinear(left: pad, top: pad, right: pad, bottom: pad)
            if panCursorsEnabled {
                bodyEl = bodyEl.cursor(zoom.isDragging ? .grabbing : .grab)
            }
        }

        var container: El<State> = previewRoot(dialogLabel, returnKey, auto: explicit == nil)
        if explicit == nil {
            container = container.onLayoutTx { state, rect, tx in
                upd(&state) { $0.observeLayout(rect, tx: &tx) }
            }
        }
        return container
            .modalTx(clickOutside: true) { s, tx in
                var fittedInstead = false
                upd(&s) { z in
                    if z.ownsEscape {
                        z.fit(tx: &tx)
                        fittedInstead = true
                    }
                }
                if !fittedInstead {
                    close?(&s, &tx)
                }
            }
            .onDrag { s, drag, tx in
                var shouldClose = false
                upd(&s) { z in
                    shouldClose = z.press(drag, onBody: false, tx: &tx)
                }
                if shouldClose {
                    close?(&s, &tx)
                }
            }
            .onWheel { _, _, _ in true }
            .onKey { s, ev, tx in
                if let firstKey, firstKey(&s, ev, &tx) {
                    return true
                }
                var outcome: Bool?
                upd(&s) { z in
                    outcome = z.handleKey(ev, tx: &tx)
                }
                switch outcome {
                case .some(true):
                    close?(&s, &tx)
                    return true
                case .some(false):
                    return true
                case .none:
                    return false
                }
            }
            .child(bodyEl)
            .child(controls.build(k, zoom: actions, close: close))
    }
}

/// Stage gesture state machine (`rune_kit::image_zoom::stage::StageGesture`).
public enum StageGesture: Sendable, Equatable {
    case idle
    case panning(moved: Bool, press: Vec2, origin: Vec2)
    case suppressClick
}

/// Stage gesture events (`rune_kit::image_zoom::stage::StageEvent`).
public enum StageEvent: Sendable, Equatable {
    case pointerDown(zoomed: Bool, at: Vec2)
    case pointerMoved(at: Vec2)
    case pointerUp
    case pointerCancel
    case zoomChanged(zoomed: Bool)
    case click
}

/// Stage gesture effects (`rune_kit::image_zoom::stage::StageEffect`).
public enum StageEffect: Sendable, Equatable {
    case pan(Vec2)
    case toggle
}

private let stageDragThreshold: Float = 3.0

/// Pure transition function for `StageGesture` (`stage_step`).
public func stageStep(_ state: inout StageGesture, _ event: StageEvent) -> [StageEffect] {
    switch (state, event) {
    case (_, .pointerDown(let zoomed, let at)):
        state = zoomed ? .panning(moved: false, press: at, origin: at) : .idle
        return []
    case (.panning(let moved, let press, let origin), .pointerMoved(let at)):
        let dx = at.x - origin.x
        let dy = at.y - origin.y
        if (dx == 0 && dy == 0) || (!moved && hypotf(dx, dy) < stageDragThreshold) {
            return []
        }
        state = .panning(moved: true, press: press, origin: at)
        return [.pan(Vec2(dx, dy))]
    case (.panning(let moved, _, _), .pointerUp):
        state = moved ? .suppressClick : .idle
        return []
    case (.panning, .pointerCancel):
        state = .idle
        return []
    case (.panning, .zoomChanged(zoomed: false)):
        state = .idle
        return []
    case (.suppressClick, .click):
        state = .idle
        return []
    case (.idle, .click):
        return [.toggle]
    default:
        return []
    }
}

private struct StageGeom: Sendable, Equatable {
    var fit: Float
    var size: Vec2
    var natural: Vec2
}

private final class StageZoomGeomBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: StageGeom

    init(_ value: StageGeom) {
        self.value = value
    }

    func get() -> StageGeom {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set(_ next: StageGeom) {
        lock.lock()
        value = next
        lock.unlock()
    }

    func modify(_ body: (inout StageGeom) -> Void) {
        lock.lock()
        body(&value)
        lock.unlock()
    }
}

/// Artifact pane image zoom & pan state (`rune_kit::image_zoom::StageZoom`).
public struct StageZoom: Sendable, Equatable {
    private var pose: MeasuredPose<ZoomView>
    public var zoom: Float {
        get { pose.value.scale }
        set { pose.value.scale = newValue }
    }
    public var pan: Vec2 {
        get {
            let value = pose.value
            return Vec2(value.x, value.y)
        }
        set { pose.value = ZoomView(scale: zoom, x: newValue.x, y: newValue.y) }
    }
    public private(set) var measuredSize: Vec2?
    public var gesture: StageGesture
    private let geomBox: StageZoomGeomBox
    internal let livePan: Live<Vec2>

    public var fit: Float {
        get { geomBox.get().fit }
        nonmutating set { geomBox.modify { $0.fit = newValue } }
    }

    public var size: Vec2 {
        get { geomBox.get().size }
        nonmutating set { geomBox.modify { $0.size = newValue } }
    }

    public var natural: Vec2 {
        get { geomBox.get().natural }
        nonmutating set { geomBox.modify { $0.natural = newValue } }
    }

    public init(
        zoom: Float = 1.0,
        pan: Vec2 = .zero,
        gesture: StageGesture = .idle,
        fit: Float = 1.0,
        size: Vec2 = .zero,
        natural: Vec2 = Vec2(1, 1)
    ) {
        self.pose = MeasuredPose(ZoomView(scale: zoom, x: pan.x, y: pan.y))
        self.gesture = gesture
        self.geomBox = StageZoomGeomBox(StageGeom(fit: fit, size: size, natural: natural))
        self.livePan = Live<Vec2>(pan)
    }

    public static func == (lhs: StageZoom, rhs: StageZoom) -> Bool {
        lhs.zoom == rhs.zoom
            && lhs.pan == rhs.pan
            && lhs.gesture == rhs.gesture
            && lhs.geomBox.get() == rhs.geomBox.get()
            && lhs.measuredSize == rhs.measuredSize
    }

    public var isZoomed: Bool { zoom > 1.0 }

    public var scale: Float { zoom }
    public var level: UInt32 { zoomLevel(scale: zoom, fit: fit) }
    public var offset: Vec2 { clampedPan() }
    public var panLive: Live<Vec2> { livePan }
    public var canZoomIn: Bool { zoom < maxZoom() }
    public var canZoomOut: Bool { zoom > minZoom() }

    mutating func observeLayout(_ rect: [Float], tx: inout Tx) {
        observeZoomLayout(rect, size: &measuredSize, tx: &tx)
    }

    public var isPanning: Bool {
        if case .panning = gesture { return true }
        return false
    }

    private var inverseFit: Float {
        let ratio = fit
        return ratio > 0 ? min(1 / ratio, .greatestFiniteMagnitude) : 1
    }

    public func minZoom() -> Float { min(0.25, inverseFit) }

    public func maxZoom() -> Float {
        // A manually initialized zero fit keeps Swift's unbounded sentinel.
        fit == 0 ? .infinity : max(8, inverseFit)
    }

    private func bound(_ offset: Float, naturalAxis: Float, fitValue: Float) -> Float {
        let limit = max(naturalAxis * fitValue * (zoom - 1.0) * 0.5, 0.0)
        return min(max(offset, -limit), limit)
    }

    internal func clampedPan() -> Vec2 {
        let g = geomBox.get()
        return Vec2(
            bound(pan.x, naturalAxis: g.natural.x, fitValue: g.fit),
            bound(pan.y, naturalAxis: g.natural.y, fitValue: g.fit)
        )
    }

    public mutating func setPan(_ next: Vec2) {
        let g = geomBox.get()
        pan = Vec2(
            bound(next.x, naturalAxis: g.natural.x, fitValue: g.fit),
            bound(next.y, naturalAxis: g.natural.y, fitValue: g.fit)
        )
        livePan.set(pan)
    }

    public mutating func setZoom(_ nextZoom: Float, pan nextPan: Vec2, tx: inout Tx) {
        zoom = nextZoom
        setPan(nextPan)
        _ = run(.zoomChanged(zoomed: nextZoom > 1.0), tx: &tx)
        tx.instant()
    }

    public mutating func reset(tx: inout Tx) {
        setZoom(1.0, pan: .zero, tx: &tx)
    }

    public mutating func fit(tx: inout Tx) { reset(tx: &tx) }
    public mutating func zoomIn(tx: inout Tx) { zoomBy(1.25, tx: &tx) }
    public mutating func zoomOut(tx: inout Tx) { zoomBy(1 / 1.25, tx: &tx) }
    public mutating func actualSize(tx: inout Tx) {
        let viewport = size
        zoomAt(inverseFit, at: Vec2(viewport.x / 2, viewport.y / 2), tx: &tx)
    }

    public mutating func panBy(_ delta: Vec2, tx: inout Tx) {
        guard delta.x.isFinite, delta.y.isFinite else { return }
        let current = clampedPan()
        setPan(Vec2(current.x + delta.x, current.y + delta.y))
        tx.instant()
        tx.liveOnly()
    }

    public mutating func zoomAt(_ nextZoom: Float, at: Vec2, tx: inout Tx) {
        guard !nextZoom.isNaN, at.x.isFinite, at.y.isFinite else { return }
        let next = min(max(nextZoom, minZoom()), maxZoom())
        let ratio = next / zoom
        let g = geomBox.get()
        let p = clampedPan()
        let ax = at.x - g.size.x * 0.5
        let ay = at.y - g.size.y * 0.5
        setZoom(next, pan: Vec2(ax - (ax - p.x) * ratio, ay - (ay - p.y) * ratio), tx: &tx)
    }

    public mutating func zoomBy(_ factor: Float, tx: inout Tx) {
        let sz = geomBox.get().size
        zoomAt(zoom * factor, at: Vec2(sz.x * 0.5, sz.y * 0.5), tx: &tx)
    }

    @discardableResult
    public mutating func run(_ event: StageEvent, tx: inout Tx) -> Vec2? {
        var toggleAt: Vec2?
        for effect in stageStep(&gesture, event) {
            switch effect {
            case .pan(let d):
                let p = clampedPan()
                setPan(Vec2(p.x + d.x, p.y + d.y))
                tx.instant()
            case .toggle:
                toggleAt = .zero
            }
        }
        return toggleAt
    }

    /// The image's pan-zero rect in the stage, `[x, y, w, h]` (`StageZoom::base_rect`).
    public func baseRect() -> [Float] {
        let g = geomBox.get()
        let w = g.natural.x * g.fit * zoom
        let h = g.natural.y * g.fit * zoom
        return [(g.size.x - w) * 0.5, (g.size.y - h) * 0.5, w, h]
    }

    /// Takes the build's measures, syncs `livePan` to the clamped pan, and returns the pan-zero rect.
    @discardableResult
    internal func measureSync(fit: Float, size: Vec2, natural: Vec2) -> [Float] {
        geomBox.set(StageGeom(fit: fit, size: size, natural: natural))
        let scale = min(max(zoom, minZoom()), maxZoom())
        let limits = Vec2(max(natural.x * fit * (scale - 1) / 2, 0),
                          max(natural.y * fit * (scale - 1) / 2, 0))
        let current = pan
        let offset = Vec2(min(max(current.x, -limits.x), limits.x),
                          min(max(current.y, -limits.y), limits.y))
        pose.updateFromMeasurement(ZoomView(scale: scale, x: offset.x, y: offset.y))
        livePan.set(offset)
        return baseRect()
    }

    /// Measure the stage and return the fitted image rectangle before panning.
    @discardableResult
    public func measure(size rawSize: Vec2, natural: Vec2, grows: Bool) -> [Float] {
        let size = Vec2(rawSize.x.isFinite ? max(rawSize.x, 0) : 0,
                        rawSize.y.isFinite ? max(rawSize.y, 0) : 0)
        let nw = natural.x.isFinite ? max(natural.x, 1) : 1
        let nh = natural.y.isFinite ? max(natural.y, 1) : 1
        let cap: Float = grows ? .infinity : 1.0
        let computedFit = min(cap, min(max(size.x - 48.0, 1.0) / nw, max(size.y - 48.0, 1.0) / nh))
        return measureSync(fit: computedFit, size: size, natural: Vec2(nw, nh))
    }

    public func rect() -> [Float] {
        let base = baseRect()
        let p = clampedPan()
        return [base[0] + p.x, base[1] + p.y, base[2], base[3]]
    }

    public mutating func drag(_ event: Drag, tx: inout Tx) { handleDrag(event, tx: &tx) }

    public mutating func handleDrag(_ d: Drag, tx: inout Tx) {
        let wasZoom = zoom
        let wasPanning = isPanning
        let at: Vec2
        if (d.phase == .move || d.phase == .up), case .panning(_, let press, _) = gesture {
            at = Vec2(press.x + d.delta.x, press.y + d.delta.y)
        } else {
            let r = rect()
            at = Vec2(r[0] + d.local.x, r[1] + d.local.y)
        }
        switch d.phase {
        case .down:
            _ = run(.pointerDown(zoomed: isZoomed, at: at), tx: &tx)
        case .move:
            _ = run(.pointerMoved(at: at), tx: &tx)
        case .up where d.cancelled():
            _ = run(.pointerCancel, tx: &tx)
        case .up:
            _ = run(.pointerUp, tx: &tx)
            if run(.click, tx: &tx) != nil {
                if zoom != 1.0 {
                    reset(tx: &tx)
                } else {
                    zoomAt(inverseFit, at: at, tx: &tx)
                }
            }
        }
        // Only zoom or cursor changes (`panning` entered/left) change what `Stage.build` outputs;
        // active drag moves update only `livePan` (r490).
        if zoom == wasZoom && isPanning == wasPanning {
            tx.liveOnly()
        }
    }

    @discardableResult
    public mutating func wheel(_ event: WheelEvent, tx: inout Tx) -> Bool {
        handleWheel(event, tx: &tx)
    }

    @discardableResult
    public mutating func magnify(_ event: MagnifyEvent, tx: inout Tx) -> Bool {
        handleMagnify(event, tx: &tx)
    }

    @discardableResult
    public mutating func handleWheel(_ e: WheelEvent, tx: inout Tx) -> Bool {
        let pinch = (e.mods.ctrl || e.mods.cmd) && !e.mods.alt
        if !pinch && zoom <= 1 {
            // A fitted stage still owns contact scrolling. Ordinary wheel
            // events continue to its surrounding document.
            if e.touch { tx.liveOnly() }
            return e.touch
        }
        guard usableZoomWheel(e, pinch: pinch) else { tx.liveOnly(); return true }
        if pinch {
            // A browser's delta runs the other way (#1431) and is bounded per wheel event (r472).
            zoomAt(zoom * ImageZoomMath.wheelZoomFactor(deltaY: -e.dy), at: Vec2(e.x, e.y), tx: &tx)
        } else {
            let p = clampedPan()
            setPan(Vec2(p.x + e.dx, p.y + e.dy))
            tx.instant()
            tx.liveOnly()
        }
        return true
    }

    @discardableResult
    public mutating func handleMagnify(_ e: MagnifyEvent, tx: inout Tx) -> Bool {
        guard e.delta.isFinite, e.x.isFinite, e.y.isFinite else { tx.liveOnly(); return true }
        zoomAt(zoom * max(1.0 + e.delta, 0.01), at: Vec2(e.x, e.y), tx: &tx)
        return true
    }
}

/// Artifact stage view with bottom-right `PreviewControls` (`rune_kit::image_zoom::Stage`).
public struct Stage<State> {
    private var backdropFillValue: Color?
    private var barFillValue: Color?
    private var barBorderValue: (width: Float, color: Color)?
    private let update: (inout State, (inout StageZoom) -> Void) -> Void
    private let natural: Vec2
    private let image: El<State>
    private var growsFlag: Bool = false
    private var customIcons: (zoomIn: SVGIcon, zoomOut: SVGIcon, fit: SVGIcon)?
    private var labelStrings: (zoomIn: String, zoomOut: String, fit: String, group: String)?

    public init(
        _ keyPath: WritableKeyPath<State, StageZoom>,
        natural: Vec2,
        image: El<State>
    ) {
        self.update = { s, body in body(&s[keyPath: keyPath]) }
        self.natural = natural
        self.image = image
    }

    /// Closure-lens initializer (`#2376`).
    public init(
        update: @escaping (inout State, (inout StageZoom) -> Void) -> Void,
        natural: Vec2,
        image: El<State>
    ) {
        self.update = update
        self.natural = natural
        self.image = image
    }

    public func backdropFill(_ color: Color) -> Self { var c = self; c.backdropFillValue = color; return c }
    public func barFill(_ color: Color) -> Self { var c = self; c.barFillValue = color; return c }
    public func barBorder(_ width: Float, _ color: Color) -> Self {
        var c = self; c.barBorderValue = (kitNonNeg(width), color); return c
    }

    public func grows(_ on: Bool) -> Self {
        var copy = self
        copy.growsFlag = on
        return copy
    }

    public func icons(zoomIn: SVGIcon, zoomOut: SVGIcon, fit: SVGIcon) -> Self {
        var copy = self
        copy.customIcons = (zoomIn, zoomOut, fit)
        return copy
    }

    public func labels(zoomIn: String, zoomOut: String, fit: String, group: String) -> Self {
        var copy = self
        copy.labelStrings = (zoomIn, zoomOut, fit, group)
        return copy
    }

    internal static func defaultIcons(_ k: Kit) -> (zoomIn: SVGIcon, zoomOut: SVGIcon, fit: SVGIcon) {
        (zoomIn: KitIcons.plus, zoomOut: k.glyph.dash, fit: KitIcons.fit)
    }

    public func build(_ zoom: StageZoom, kit k: Kit, size: Vec2) -> El<State> {
        buildStage(zoom, kit: k, size: size)
    }

    /// Fill the parent and derive pan and zoom bounds from the measured stage.
    public func buildAuto(_ zoom: StageZoom, kit k: Kit) -> El<State> {
        buildStage(zoom, kit: k, size: nil)
    }

    private func buildStage(_ zoom: StageZoom, kit k: Kit, size explicit: Vec2?) -> El<State> {
        let size = explicit ?? zoom.measuredSize ?? .zero
        let base = zoom.measure(size: size, natural: natural, grows: growsFlag)
        let upd = update

        let cursor: Cursor = switch (zoom.isZoomed, zoom.gesture) {
        case (true, .panning): .grabbing
        case (true, _): .grab
        default: .default
        }

        var placedImage = image
            .absolute(x: base[0], y: base[1])
            .size(base[2], base[3])
            .liveOffset(zoom.livePan.binding)
            .cursor(cursor)
            .onDrag { s, drag, tx in
                upd(&s) { $0.handleDrag(drag, tx: &tx) }
            }

        if explicit == nil { placedImage = placedImage.instantChanges() }
        let controls = buildControls(zoom: zoom, kit: k)

        var stageEl: El<State> = el()
            .key("artifact-stage")
            .wFull()
            .grow(1)
            .minH(0)
            .bg(backdropFillValue ?? k.imageZoomMetrics().stageBackdropFill ?? k.c.layer01)
            .clipSoft(0.0)
            .onWheel { s, ev, tx in
                var handled = false
                upd(&s) { handled = $0.handleWheel(ev, tx: &tx) }
                return handled
            }
            .child(placedImage)
            .child(controls)

        if explicit == nil {
            stageEl = stageEl.hFull().minW(0).onLayoutTx { state, rect, tx in
                upd(&state) { $0.observeLayout(rect, tx: &tx) }
            }
        }
        // Magnify on every platform (upstream 9c5896382).
        stageEl = stageEl.onMagnify { s, ev, tx in
            var handled = false
            upd(&s) { handled = $0.handleMagnify(ev, tx: &tx) }
            return handled
        }

        return stageEl
    }

    private func buildControls(zoom: StageZoom, kit k: Kit) -> El<State> {
        let upd = update
        let icons = customIcons ?? Self.defaultIcons(k)
        let labels = labelStrings ?? (
            zoomIn: RuneLabels.shared.label(for: .zoomIn),
            zoomOut: RuneLabels.shared.label(for: .zoomOut),
            fit: "Fit",
            group: "Preview controls"
        )

        func divider() -> El<State> {
            el().size(0.5, k.textSize(20)).mx(4).bg(k.c.borderBase).a11yHidden()
        }

        func btn(
            key: String,
            svg: SVGIcon,
            label: String,
            disabled: Bool,
            action: @escaping (inout StageZoom, inout Tx) -> Void
        ) -> El<State> {
            IconButton<State>(key: key, svg: svg)
                .variant(.ghostMuted)
                .controlSize(.large)
                .help(label)
                .disabled(disabled)
                .onPress { s, tx in
                    upd(&s) { action(&$0, &tx) }
                }
                .build(k)
        }

        let metrics = k.imageZoomMetrics()
        let width = barBorderValue?.width ?? metrics.stageBarBorderWidth
        let ink = barBorderValue?.color ?? metrics.stageBarBorderColor ?? k.c.borderBase
        var bar: El<State> = row()
                .key("preview-controls")
                .role(.group)
                .label(labels.group)
                .p(4)
                .itemsCenter()
                .rounded(metrics.barRadius)
                .bg(barFillValue ?? metrics.stageBarFill ?? k.c.bgBase)
                .pin(right: 12, bottom: 12)
                .child(btn(key: "stage-zoom-in", svg: icons.zoomIn, label: labels.zoomIn, disabled: !zoom.canZoomIn) { z, tx in z.zoomIn(tx: &tx) })
                .child(divider())
                .child(btn(key: "stage-zoom-out", svg: icons.zoomOut, label: labels.zoomOut, disabled: !zoom.canZoomOut) { z, tx in z.zoomOut(tx: &tx) })
                .child(divider())
                .child(btn(key: "stage-fit", svg: icons.fit, label: labels.fit, disabled: false) { z, tx in z.reset(tx: &tx) })
        if width > 0 && ink.a > 0 { bar = bar.border(width, ink) }
        return k.elevate(bar, k.elevation.raised)
    }
}
