import Foundation
import Rune

// MARK: - ZoomPan Gesture Machine (`zoom_pan/gesture.rs`)

/// How far a press moves before it pans rather than clicks (`zoom_pan::gesture::DRAG_THRESHOLD`).
private let zoomPanDragThreshold: Float = 3.0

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
    switch (state, event) {
    case (_, .down(let view)):
        state = .pressed(travel: .zero, moved: false, before: view)
        return []
    case (.pressed(let travel, let moved, let before), .moved(let to)):
        let delta = Vec2(to.x - travel.x, to.y - travel.y)
        if (delta.x == 0.0 && delta.y == 0.0) || (!moved && hypotf(to.x, to.y) < zoomPanDragThreshold) {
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

/// The content, the pane and the limits the last build measured (`rune_kit::zoom_pan::Geom`).
internal struct ZoomPanGeom: Sendable, Equatable {
    var content: Vec2 = Vec2(1.0, 1.0)
    var viewport: Vec2 = .zero
    var padding: Float = 0.0
    var minScale: Float = 0.25
    var maxScale: Float = 8.0
    var grows: Bool = false

    func room() -> Vec2 {
        Vec2(
            max(viewport.x - 2.0 * padding, 1.0),
            max(viewport.y - 2.0 * padding, 1.0)
        )
    }

    func clampScale(_ scale: Float) -> Float {
        min(max(scale, minScale), max(maxScale, minScale))
    }

    func fitScale() -> Float {
        let r = room()
        let raw = min(r.x / max(content.x, 1.0), r.y / max(content.y, 1.0))
        let fitted = grows ? raw : min(raw, 1.0)
        return clampScale(fitted)
    }

    func clampPan(scale: Float, pan: Vec2) -> Vec2 {
        let r = room()
        return Vec2(
            ImageZoomMath.clampAxis(offset: pan.x, size: content.x * scale, viewport: r.x),
            ImageZoomMath.clampAxis(offset: pan.y, size: content.y * scale, viewport: r.y)
        )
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
    internal var view: ZoomPanView
    internal var gesture: ZoomPanGesture
    private let geomBox: ZoomPanGeomBox
    internal let panLiveSource: Live<Vec2>

    public init() {
        self.view = .fit
        self.gesture = .idle
        self.geomBox = ZoomPanGeomBox()
        self.panLiveSource = Live<Vec2>(.zero)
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
        let g = geomBox.get()
        let (sc, pan) = resolved()
        let w = g.content.x * sc
        let h = g.content.y * sc
        return [g.viewport.x * 0.5 + pan.x - w * 0.5, g.viewport.y * 0.5 + pan.y - h * 0.5, w, h]
    }

    /// A point in the pane's points (from its top-left) in the content's own layout points (`ZoomPan::to_content`).
    public func toContent(_ at: Vec2) -> Vec2 {
        let r = contentRect()
        let sc = scale
        return Vec2((at.x - r[0]) / sc, (at.y - r[1]) / sc)
    }

    /// A point in the content's layout points in the pane's points (`ZoomPan::to_viewport`).
    public func toViewport(_ at: Vec2) -> Vec2 {
        let r = contentRect()
        let sc = scale
        return Vec2(r[0] + at.x * sc, r[1] + at.y * sc)
    }

    /// Fit the content to the pane, and keep fitting it on resize until a hand touches it again (`ZoomPan::fit`).
    public mutating func fit(tx: inout Tx) {
        view = .fit
        panLiveSource.set(.zero)
        tx.instant()
    }

    /// Zoom to `scale` (clamped to the limits) keeping the content point under `at` (pane points
    /// from its top-left) where it is (`ZoomPan::zoom_at`).
    public mutating func zoomAt(_ nextScale: Float, at: Vec2, tx: inout Tx) {
        if nextScale.isNaN { return }
        let g = geomBox.get()
        let (from, pan) = resolved()
        let next = g.clampScale(nextScale)
        let ratio = next / from
        let ax = at.x - g.viewport.x * 0.5
        let ay = at.y - g.viewport.y * 0.5
        _ = hold(
            scale: next,
            pan: Vec2(ax - (ax - pan.x) * ratio, ay - (ay - pan.y) * ratio),
            tx: &tx
        )
    }

    /// Zoom by `factor` about the pane's middle (`ZoomPan::zoom_by`).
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

    internal func resolved() -> (Float, Vec2) {
        let g = geomBox.get()
        switch view {
        case .fit:
            return (g.fitScale(), .zero)
        case .held(let sc, let pan):
            let clamped = g.clampScale(sc)
            return (clamped, g.clampPan(scale: clamped, pan: pan))
        }
    }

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
    internal mutating func panLive(_ delta: Vec2, tx: inout Tx) -> Bool {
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
    internal func measure(_ geom: ZoomPanGeom) -> (scale: Float, origin: Vec2) {
        geomBox.set(geom)
        let (sc, pan) = resolved()
        panLiveSource.set(pan)
        return (
            sc,
            Vec2(
                (geom.viewport.x - geom.content.x * sc) * 0.5,
                (geom.viewport.y - geom.content.y * sc) * 0.5
            )
        )
    }

    /// True when the content overflows the pane on either axis, so a drag can pan it (`ZoomPan::overflows`).
    internal var overflows: Bool {
        let g = geomBox.get()
        let (sc, _) = resolved()
        let r = g.room()
        return g.content.x * sc > r.x + 0.5 || g.content.y * sc > r.y + 0.5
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

    internal mutating func handleDrag(_ d: Drag, tx: inout Tx) {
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
    internal mutating func handleWheel(_ e: WheelEvent, tx: inout Tx) -> Bool {
        if e.mods.ctrl || e.mods.cmd {
            // A browser's wheel runs the other way (#1431).
            zoomAt(scale * ImageZoomMath.wheelZoomFactor(deltaY: -e.dy), at: Vec2(e.x, e.y), tx: &tx)
            return true
        }
        return panLive(Vec2(e.dx, e.dy), tx: &tx)
    }

    internal mutating func handleMagnify(_ e: MagnifyEvent, tx: inout Tx) -> Bool {
        zoomAt(scale * max(1.0 + e.delta, 0.01), at: Vec2(e.x, e.y), tx: &tx)
        return true
    }

    /// `+`/`=` and `-`/`_` step by sqrt(2) about the middle, `0` fits; bare or with Cmd/Ctrl (`ZoomPan::key`).
    internal mutating func handleKey(_ ev: KeyEvent, tx: inout Tx) -> Bool {
        let m = ev.mods
        if m.alt { return false }
        let ch: Character?
        switch ev.key {
        case .text(let t) where !m.cmd && !m.ctrl && !m.logo && t.count == 1:
            ch = t.first
        case .text(let t) where (m.cmd || m.ctrl) && t.count == 1:
            ch = t.first
        case .command(let c):
            ch = c
        default:
            ch = nil
        }
        switch ch {
        case "=", "+":
            zoomBy(ImageZoomMath.step, tx: &tx)
        case "-", "_":
            zoomBy(1.0 / ImageZoomMath.step, tx: &tx)
        case "0":
            fit(tx: &tx)
        default:
            return false
        }
        return true
    }
}

// MARK: - Canvas Pane (`zoom_pan/canvas.rs`)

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

        let upd = update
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
            .onDrag { s, drag, tx in
                if drag.phase == .down {
                    tx.focus(key, focusVisible: false)
                }
                upd(&s) { $0.handleDrag(drag, tx: &tx) }
            }
            .onWheel { s, ev, tx in
                var handled = false
                upd(&s) { handled = $0.handleWheel(ev, tx: &tx) }
                return handled
            }
            .onKey { s, ev, tx in
                var handled = false
                upd(&s) { handled = $0.handleKey(ev, tx: &tx) }
                return handled
            }

        // Magnify on every platform (upstream 9c5896382 dropped the macOS-only gate).
        pane = pane.onMagnify { s, ev, tx in
            var handled = false
            upd(&s) { handled = $0.handleMagnify(ev, tx: &tx) }
            return handled
        }

        if let a11yLabel {
            pane = pane.label(a11yLabel)
        }
        return pane.child(placedContent)
    }
}
