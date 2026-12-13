import Foundation
import Rune

// MARK: - ZoomPan Gesture Machine (`zoom_pan/gesture.rs`)

/// How far a press moves before it pans rather than clicks (`zoom_pan::gesture::DRAG_THRESHOLD`).
public let zoomPanDragThreshold: Float = 3.0

/// What a `ZoomPan` pane holds (`rune_kit::zoom_pan::View`).
public enum ZoomPanView: Sendable, Equatable {
    /// Untouched: the content fits the pane, whatever its size.
    case fit
    /// Placed by a hand: `pan` offsets the content's middle from the pane's middle, in points.
    case held(scale: Float, pan: Vec2)
}

/// The press on a canvas's background (`rune_kit::zoom_pan::gesture::Gesture`).
public enum ZoomPanGesture: Sendable, Equatable {
    case idle
    /// A press is down. `travel` is the pointer's travel since the press as far as it has
    /// panned; `moved` once it passed the threshold; `before` the view the press found.
    case pressed(travel: Vec2, moved: Bool, before: ZoomPanView)

    public var isPanning: Bool {
        if case .pressed(_, let moved, _) = self { return moved }
        return false
    }
}

/// Events for `zoomPanStep` (`rune_kit::zoom_pan::gesture::Event`).
public enum ZoomPanEvent: Sendable, Equatable {
    case down(view: ZoomPanView)
    case moved(travel: Vec2)
    case up(clicks: Int)
    case cancel
}

/// Effects emitted by `zoomPanStep` (`rune_kit::zoom_pan::gesture::Effect`).
public enum ZoomPanEffect: Sendable, Equatable {
    case pan(Vec2)
    case fit
    case restore(ZoomPanView)
}

/// Pure transition function for `ZoomPanGesture` (`zoom_pan::gesture::step`).
public func zoomPanStep(_ state: inout ZoomPanGesture, _ event: ZoomPanEvent) -> [ZoomPanEffect] {
    zoomPanStep(&state, event, threshold: zoomPanDragThreshold)
}

public func zoomPanStep(
    _ state: inout ZoomPanGesture, _ event: ZoomPanEvent, threshold: Float
) -> [ZoomPanEffect] {
    switch (state, event) {
    case (_, .down(let view)):
        state = .pressed(travel: .zero, moved: false, before: view)
        return []
    case (.pressed(let travel, let moved, let before), .moved(let to)):
        let delta = Vec2(to.x - travel.x, to.y - travel.y)
        if (delta.x == 0.0 && delta.y == 0.0) || (!moved && hypotf(to.x, to.y) < threshold) {
            return []
        }
        state = .pressed(travel: to, moved: true, before: before)
        return [.pan(delta)]
    case (.pressed(_, let moved, _), .up(let clicks)):
        state = .idle
        return (!moved && clicks == 2) ? [.fit] : []
    case (.pressed(_, let moved, let before), .cancel):
        state = .idle
        return moved ? [.restore(before)] : []
    case (.idle, _):
        return []
    }
}

// MARK: - ZoomPan State & Geometry (`zoom_pan/mod.rs`)

public enum CanvasBounds: Sendable, Hashable {
    case bounded
    case unbounded
}

/// Geometry shared by bounded content and unbounded graph editors.
/// Pan is the displacement of the content center in viewport points.
public struct ZoomPanGeom: Sendable, Equatable {
    public var content: Vec2
    public var viewport: Vec2
    public var padding: Float
    public var minScale: Float
    public var maxScale: Float
    public var grows: Bool
    public var bounds: CanvasBounds

    public init(
        content: Vec2 = Vec2(1, 1), viewport: Vec2 = .zero, padding: Float = 0,
        minScale: Float = ZoomPan.defaultMinScale, maxScale: Float = ZoomPan.defaultMaxScale,
        grows: Bool = false, bounds: CanvasBounds = .bounded
    ) {
        self.content = content
        self.viewport = viewport
        self.padding = padding
        self.minScale = minScale
        self.maxScale = maxScale
        self.grows = grows
        self.bounds = bounds
    }

    public static func unbounded(_ viewport: Vec2) -> Self { Self(viewport: viewport, bounds: .unbounded) }

    public func room() -> Vec2 {
        Vec2(max(viewport.x - 2 * padding, 1), max(viewport.y - 2 * padding, 1))
    }

    public func clampScale(_ scale: Float) -> Float {
        min(max(scale, minScale), max(maxScale, minScale))
    }

    private func fitting(width: Float, height: Float) -> Float {
        let r = room()
        let raw = min(r.x / max(width, 1), r.y / max(height, 1))
        return clampScale(grows ? raw : min(raw, 1))
    }

    public func fitScale() -> Float { fitting(width: content.x, height: content.y) }

    /// Fit and center a world-space rectangle, respecting padding and scale limits.
    public func fitRect(_ worldRect: [Float]) -> (scale: Float, pan: Vec2) {
        guard worldRect.count == 4, worldRect.allSatisfy(\.isFinite) else { return (fitScale(), .zero) }
        let scale = fitting(width: worldRect[2], height: worldRect[3])
        let cx = worldRect[0] + worldRect[2] * 0.5
        let cy = worldRect[1] + worldRect[3] * 0.5
        let pan = Vec2((content.x * 0.5 - cx) * scale, (content.y * 0.5 - cy) * scale)
        return (scale, clampPan(scale: scale, pan: pan))
    }

    public func clampPan(scale: Float, pan: Vec2) -> Vec2 {
        if bounds == .unbounded { return Vec2(pan.x + 0, pan.y + 0) }
        let r = room()
        return Vec2(
            clampAxis(offset: pan.x, size: content.x * scale, viewport: r.x),
            clampAxis(offset: pan.y, size: content.y * scale, viewport: r.y)
        )
    }

    public func resolve(_ view: ZoomPanView) -> (scale: Float, pan: Vec2) {
        switch view {
        case .fit: return (fitScale(), .zero)
        case .held(let raw, let pan):
            let scale = clampScale(raw)
            return (scale, clampPan(scale: scale, pan: pan))
        }
    }

    public func contentOrigin(scale: Float) -> Vec2 {
        Vec2((viewport.x - content.x * scale) * 0.5, (viewport.y - content.y * scale) * 0.5)
    }

    private func origin(scale: Float, pan: Vec2) -> Vec2 {
        Vec2(viewport.x * 0.5 + pan.x - content.x * scale * 0.5,
             viewport.y * 0.5 + pan.y - content.y * scale * 0.5)
    }

    public func contentRect(scale: Float, pan: Vec2) -> [Float] {
        let at = origin(scale: scale, pan: pan)
        return [at.x, at.y, content.x * scale, content.y * scale]
    }

    public func screenToWorld(scale: Float, pan: Vec2, at: Vec2) -> Vec2 {
        let start = origin(scale: scale, pan: pan)
        let denom = abs(scale) < Float.ulpOfOne ? Float.ulpOfOne : scale
        return Vec2((at.x - start.x) / denom, (at.y - start.y) / denom)
    }

    public func worldToScreen(scale: Float, pan: Vec2, at: Vec2) -> Vec2 {
        let start = origin(scale: scale, pan: pan)
        return Vec2(start.x + at.x * scale, start.y + at.y * scale)
    }

    public func zoomAbout(
        fromScale: Float, fromPan: Vec2, targetScale: Float, anchor: Vec2
    ) -> (scale: Float, pan: Vec2)? {
        guard !targetScale.isNaN else { return nil }
        let next = clampScale(targetScale)
        let ratio = next / (abs(fromScale) < Float.ulpOfOne ? Float.ulpOfOne : fromScale)
        let ax = anchor.x - viewport.x * 0.5
        let ay = anchor.y - viewport.y * 0.5
        let raw = Vec2(ax - (ax - fromPan.x) * ratio, ay - (ay - fromPan.y) * ratio)
        return (next, clampPan(scale: next, pan: raw))
    }

    public func overflows(scale: Float) -> Bool {
        if bounds == .unbounded { return true }
        let r = room()
        return content.x * scale > r.x + 0.5 || content.y * scale > r.y + 0.5
    }
}

public func wheelZoomFactor(deltaY: Float) -> Float { ImageZoomMath.wheelZoomFactor(deltaY: deltaY) }
public func magnifyZoomFactor(delta: Float) -> Float { max(0.01, 1 + delta) }
public func clampAxis(offset: Float, size: Float, viewport: Float) -> Float {
    ImageZoomMath.clampAxis(offset: offset, size: size, viewport: viewport)
}

public enum ZoomPanKeyAction: Sendable, Hashable { case zoomIn, zoomOut, fit }

public func decodeZoomPanKey(_ event: KeyEvent) -> ZoomPanKeyAction? {
    let mods = event.mods
    guard !mods.alt else { return nil }
    let ch: Character
    switch event.key {
    case .text(let s) where !mods.cmd && !mods.ctrl && !mods.logo && s.count == 1:
        ch = s[s.startIndex]
    case .command(let c): ch = c
    default: return nil
    }
    switch ch {
    case "=", "+": return .zoomIn
    case "-", "_": return .zoomOut
    case "0": return .fit
    default: return nil
    }
}

private final class ZoomPanGeomBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: ZoomPanGeom

    init(_ value: ZoomPanGeom = ZoomPanGeom()) {
        self.value = value
    }

    func get() -> ZoomPanGeom {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set(_ next: ZoomPanGeom) {
        lock.lock()
        value = next
        lock.unlock()
    }
}

/// One pane's zoom and pan. The app owns it and hands `Canvas` a lens to it (`rune_kit::zoom_pan::ZoomPan`).
public struct ZoomPan: Sendable, Equatable {
    public static let defaultMinScale: Float = 0.25
    public static let defaultMaxScale: Float = 8
    public static let step = ImageZoomMath.step

    public internal(set) var view: ZoomPanView
    internal var gesture: ZoomPanGesture
    private let geomBox: ZoomPanGeomBox
    internal let panLiveSource: Live<Vec2>

    public init() {
        self.view = .fit
        self.gesture = .idle
        self.geomBox = ZoomPanGeomBox()
        self.panLiveSource = Live<Vec2>(.zero)
    }

    public static func unbounded() -> Self {
        var zoom = Self()
        zoom.view = .held(scale: 1, pan: .zero)
        zoom.geomBox.set(.unbounded(.zero))
        return zoom
    }

    public var geom: ZoomPanGeom { geomBox.get() }
    public var panLiveBinding: Live<Vec2> { panLiveSource }

    public mutating func setView(_ view: ZoomPanView, tx: inout Tx) {
        self.view = view
        panLiveSource.set(resolved().1)
        tx.instant()
    }

    public static func == (lhs: ZoomPan, rhs: ZoomPan) -> Bool {
        lhs.view == rhs.view
            && lhs.gesture == rhs.gesture
            && lhs.geomBox.get() == rhs.geomBox.get()
            && lhs.panLiveSource.get() == rhs.panLiveSource.get()
    }

    /// The scale the content draws at: 1 is its own size (`ZoomPan::scale`).
    public var scale: Float { resolved().0 }

    /// True until the user pans or zooms (and again after a fit): the view refits on resize (`ZoomPan::fitted`).
    public var fitted: Bool { view == .fit }

    /// Alias for `fitted`.
    public var isFitted: Bool { fitted }

    /// True while a drag pans the content (`ZoomPan::panning`).
    public var panning: Bool { gesture.isPanning }

    /// Alias for `panning`.
    public var isPanning: Bool { panning }

    /// Where the content draws in the pane, `[x, y, w, h]` in the pane's points (`ZoomPan::content_rect`).
    public func contentRect() -> [Float] {
        let g = geom
        let (scale, pan) = g.resolve(view)
        return g.contentRect(scale: scale, pan: pan)
    }

    public func toContent(_ at: Vec2) -> Vec2 { screenToWorld(at) }
    public func toViewport(_ at: Vec2) -> Vec2 { worldToScreen(at) }

    public func screenToWorld(_ at: Vec2) -> Vec2 {
        let g = geom
        let (scale, pan) = g.resolve(view)
        return g.screenToWorld(scale: scale, pan: pan, at: at)
    }

    public func worldToScreen(_ at: Vec2) -> Vec2 {
        let g = geom
        let (scale, pan) = g.resolve(view)
        return g.worldToScreen(scale: scale, pan: pan, at: at)
    }

    public mutating func fitRect(_ worldRect: [Float], tx: inout Tx) {
        let (scale, pan) = geom.fitRect(worldRect)
        setView(.held(scale: scale, pan: pan), tx: &tx)
    }

    public mutating func fit(tx: inout Tx) {
        view = .fit
        panLiveSource.set(.zero)
        tx.instant()
    }

    /// Zoom to `scale` (clamped to the limits) keeping the content point under `at` (pane points
    /// from its top-left) where it is (`ZoomPan::zoom_at`).
    public mutating func zoomAt(_ nextScale: Float, at: Vec2, tx: inout Tx) {
        let g = geom
        let (from, pan) = g.resolve(view)
        if let next = g.zoomAbout(fromScale: from, fromPan: pan, targetScale: nextScale, anchor: at) {
            hold(scale: next.scale, pan: next.pan, tx: &tx)
        }
    }

    public mutating func zoomBy(_ factor: Float, tx: inout Tx) {
        let v = geomBox.get().viewport
        zoomAt(scale * factor, at: Vec2(v.x * 0.5, v.y * 0.5), tx: &tx)
    }

    /// Move the content by `delta` points, as far as it overflows the pane. True when it moved (`ZoomPan::pan_by`).
    @discardableResult
    public mutating func panBy(_ delta: Vec2, tx: inout Tx) -> Bool {
        let (sc, pan) = resolved()
        return hold(scale: sc, pan: Vec2(pan.x + delta.x, pan.y + delta.y), tx: &tx)
    }

    public func resolved() -> (scale: Float, pan: Vec2) { geom.resolve(view) }

    @discardableResult
    private mutating func hold(scale nextScale: Float, pan rawPan: Vec2, tx: inout Tx) -> Bool {
        let g = geomBox.get()
        let clampedPan = g.clampPan(scale: nextScale, pan: rawPan)
        let current = resolved()
        if nextScale == current.0 && clampedPan == current.1 {
            return false
        }
        view = .held(scale: nextScale, pan: clampedPan)
        panLiveSource.set(clampedPan)
        tx.instant()
        return true
    }

    /// `panBy` from a hand. Panning a held view moves only the live offset (scale,
    /// `fitted` and the content's layout stay), so the view needn't build again.
    @discardableResult
    public mutating func panLive(_ delta: Vec2, tx: inout Tx) -> Bool {
        let isHeld: Bool
        if case .held = view { isHeld = true } else { isHeld = false }
        let moved = panBy(delta, tx: &tx)
        if moved && isHeld {
            tx.liveOnly()
        }
        return moved
    }

    /// Takes the build's measures, and returns the scale and the content's top-left before the
    /// pan, which it draws offset by from here on (`ZoomPan::measure`).
    @discardableResult
    public func measure(_ geom: ZoomPanGeom) -> (scale: Float, origin: Vec2) {
        geomBox.set(geom)
        let (sc, pan) = geom.resolve(view)
        panLiveSource.set(pan)
        return (sc, geom.contentOrigin(scale: sc))
    }

    public var overflows: Bool {
        let g = geom
        return g.overflows(scale: g.resolve(view).scale)
    }

    public mutating func stepEvent(_ event: ZoomPanEvent, tx: inout Tx) {
        run(event, tx: &tx)
    }

    internal mutating func run(_ event: ZoomPanEvent, tx: inout Tx) {
        // The first move of a drag changes the cursor, so it builds.
        let wasPanning = gesture.isPanning
        for effect in zoomPanStep(&gesture, event) {
            switch effect {
            case .pan(let delta) where wasPanning:
                _ = panLive(delta, tx: &tx)
            case .pan(let delta):
                _ = panBy(delta, tx: &tx)
            case .fit:
                fit(tx: &tx)
            case .restore(let prevView):
                view = prevView
                panLiveSource.set(resolved().1)
                tx.instant()
            }
        }
    }

    public mutating func handleDrag(_ d: Drag, tx: inout Tx) {
        switch d.phase {
        case .down:
            run(.down(view: view), tx: &tx)
        case .move:
            run(.moved(travel: d.delta), tx: &tx)
        case .up where d.cancelled():
            run(.cancel, tx: &tx)
        case .up:
            run(.up(clicks: d.clicks), tx: &tx)
        }
    }

    /// Ctrl or Cmd + wheel zooms about the pointer; a plain wheel pans content that overflows.
    /// False leaves the wheel to a scroll view around the pane (`ZoomPan::wheel`).
    public mutating func handleWheel(_ e: WheelEvent, tx: inout Tx) -> Bool {
        if (e.mods.ctrl || e.mods.cmd) && !e.mods.alt {
            // A browser's wheel runs the other way (#1431).
            zoomAt(scale * ImageZoomMath.wheelZoomFactor(deltaY: -e.dy), at: Vec2(e.x, e.y), tx: &tx)
            return true
        }
        if panLive(Vec2(e.dx, e.dy), tx: &tx) { return true }
        // Retain touch ownership from the initial zero-delta event through a
        // clamped edge. A mouse wheel can still bubble into a parent scroll.
        if e.touch {
            tx.liveOnly()
            return true
        }
        return false
    }

    public mutating func handleMagnify(_ e: MagnifyEvent, tx: inout Tx) -> Bool {
        zoomAt(scale * magnifyZoomFactor(delta: e.delta), at: Vec2(e.x, e.y), tx: &tx)
        return true
    }

    /// `+`/`=` and `-`/`_` step by sqrt(2) about the middle, `0` fits; bare or with Cmd/Ctrl (`ZoomPan::key`).
    public mutating func handleKey(_ ev: KeyEvent, tx: inout Tx) -> Bool {
        // Some Swift hosts send a modified text key instead of a command.
        var event = ev
        if case .text(let key) = ev.key, key.count == 1, ev.mods.cmd || ev.mods.ctrl {
            event = KeyEvent(key: .command(key[key.startIndex]), mods: ev.mods)
        }
        switch decodeZoomPanKey(event) {
        case .zoomIn: zoomBy(Self.step, tx: &tx)
        case .zoomOut: zoomBy(1 / Self.step, tx: &tx)
        case .fit: fit(tx: &tx)
        case nil: return false
        }
        return true
    }
}

public func bindCanvas<State>(
    _ pane: El<State>, _ path: WritableKeyPath<State, ZoomPan>, focusKey: String
) -> El<State> {
    bindCanvas(pane, lens: Headless.Lens(path), focusKey: focusKey)
}

public func bindCanvas<State>(
    _ pane: El<State>, lens: Headless.Lens<ZoomPan>, focusKey: String
) -> El<State> {
    bindCanvas(pane, update: { app, body in lens.update(&app, body) }, focusKey: focusKey)
}

private func bindCanvas<State>(
    _ pane: El<State>, update: @escaping (inout State, (inout ZoomPan) -> Void) -> Void, focusKey: String
) -> El<State> {
    pane.onDrag { app, event, tx in
        if event.phase == .down { tx.focus(focusKey, focusVisible: false) }
        update(&app) { $0.handleDrag(event, tx: &tx) }
    }.onWheel { app, event, tx in
        var handled = false
        update(&app) { handled = $0.handleWheel(event, tx: &tx) }
        return handled
    }.onKey { app, event, tx in
        var handled = false
        update(&app) { handled = $0.handleKey(event, tx: &tx) }
        return handled
    }.onMagnify { app, event, tx in
        var handled = false
        update(&app) { handled = $0.handleMagnify(event, tx: &tx) }
        return handled
    }
}

// MARK: - Canvas Pane (`zoom_pan/canvas.rs`)

#if !RuneKitCoreOnly || RuneKitZoomPan
/// A pane of the size the app measured, clipping `content` (laid out at `contentSize` points)
/// drawn at the `ZoomPan`'s view, with drag, wheel, pinch, double-click and keys wired (`rune_kit::zoom_pan::Canvas`).
public struct Canvas<State> {
    private enum Body {
        case element(El<State>)
        case scaled((Float) -> El<State>)
    }

    private let update: (inout State, (inout ZoomPan) -> Void) -> Void
    private let contentSize: Vec2
    private let body: Body
    private var paneKey: String = "zoom-pan-canvas"
    private var a11yLabel: String?
    private var paddingValue: Float = 0.0
    private var minScaleValue: Float = 0.25
    private var maxScaleValue: Float = 8.0
    private var growsFlag: Bool = false

    private init(
        update: @escaping (inout State, (inout ZoomPan) -> Void) -> Void,
        contentSize: Vec2,
        body: Body
    ) {
        self.update = update
        self.contentSize = contentSize
        self.body = body
    }

    /// `content` laid out at `contentSize` points, referencing `ZoomPan` via a key path.
    public init(
        _ keyPath: WritableKeyPath<State, ZoomPan>,
        contentSize: Vec2,
        content: El<State>
    ) {
        self.init(
            update: { s, body in body(&s[keyPath: keyPath]) },
            contentSize: contentSize,
            body: .element(content)
        )
    }

    /// `content` laid out at `contentSize` points, referencing `ZoomPan` via a closure lens.
    public init(
        update: @escaping (inout State, (inout ZoomPan) -> Void) -> Void,
        contentSize: Vec2,
        content: El<State>
    ) {
        self.init(update: update, contentSize: contentSize, body: .element(content))
    }

    /// Content built for the scale it draws at in this build, so it can drop detail that
    /// would be unreadable when zoomed out (`Canvas::scaled`).
    public static func scaled(
        _ keyPath: WritableKeyPath<State, ZoomPan>,
        contentSize: Vec2,
        content: @escaping (Float) -> El<State>
    ) -> Canvas<State> {
        Canvas(
            update: { s, body in body(&s[keyPath: keyPath]) },
            contentSize: contentSize,
            body: .scaled(content)
        )
    }

    /// Closure-lens overload of `Canvas.scaled`.
    public static func scaled(
        update: @escaping (inout State, (inout ZoomPan) -> Void) -> Void,
        contentSize: Vec2,
        content: @escaping (Float) -> El<State>
    ) -> Canvas<State> {
        Canvas(update: update, contentSize: contentSize, body: .scaled(content))
    }

    /// The pane's key, which a press focuses so its keys work (`Canvas::key`).
    public func key(_ key: String) -> Self {
        var copy = self
        copy.paneKey = key
        return copy
    }

    /// The pane's accessible name (`Canvas::label`).
    public func label(_ label: String) -> Self {
        var copy = self
        copy.a11yLabel = label
        return copy
    }

    /// Points a fitted content keeps from the pane's edges (`Canvas::padding`).
    public func padding(_ points: Float) -> Self {
        var copy = self
        copy.paddingValue = max(0.0, points)
        return copy
    }

    /// The smallest scale, fit included: below it the content no longer fits and pans instead (`Canvas::min_scale`).
    public func minScale(_ scale: Float) -> Self {
        var copy = self
        if scale.isFinite && scale > 0.0 {
            copy.minScaleValue = scale
        }
        return copy
    }

    /// The largest scale (`Canvas::max_scale`).
    public func maxScale(_ scale: Float) -> Self {
        var copy = self
        if scale.isFinite && scale > 0.0 {
            copy.maxScaleValue = scale
        }
        return copy
    }

    /// Whether a fit may draw content smaller than the pane larger than its own size (`Canvas::grows`).
    public func grows(_ on: Bool) -> Self {
        var copy = self
        copy.growsFlag = on
        return copy
    }

    /// The pane, `size` points (as the app measured it). It fills its parent's width and grows in a column (`Canvas::build`).
    public func build(_ zoom: ZoomPan, size: Vec2) -> El<State> {
        let (sc, origin) = zoom.measure(ZoomPanGeom(
            content: Vec2(max(contentSize.x, 1.0), max(contentSize.y, 1.0)),
            viewport: size,
            padding: paddingValue,
            minScale: minScaleValue,
            maxScale: maxScaleValue,
            grows: growsFlag
        ))

        let rawContent: El<State> = switch body {
        case .element(let e): e
        case .scaled(let f): f(sc)
        }
        let placedContent = rawContent
            .absolute(x: origin.x, y: origin.y)
            .size(contentSize.x, contentSize.y)
            .origin(0.0, 0.0)
            .scale(sc)
            .liveOffset(zoom.panLiveSource.binding)

        let cursor: Cursor = switch (zoom.panning, zoom.overflows) {
        case (true, _): .grabbing
        case (false, true): .grab
        default: .default
        }

        let key = paneKey
        var pane: El<State> = el()
            .key(key)
            .role(.group)
            .wFull()
            .grow(1.0)
            .minH(0.0)
            .clipSoft(0.0)
            .focusable(true)
            .cursor(cursor)

        if let a11yLabel {
            pane = pane.label(a11yLabel)
        }
        return bindCanvas(pane, update: update, focusKey: key).child(placedContent)
    }
}
#endif
