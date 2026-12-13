#if !RuneKitCoreOnly || RuneKitMediaViewer
import Foundation
import Rune

public struct GhostFrameLayer<State> {
    public let frameOffset: Int64
    public let opacity: Float
    public let content: El<State>

    public init(frameOffset: Int64, opacity: Float, content: El<State>) {
        self.frameOffset = frameOffset
        self.opacity = opacity.isFinite ? min(1, max(0, opacity)) : 0
        self.content = content
    }
}

/// Compare two caller-supplied media elements. All annotation geometry stays in
/// normalized source coordinates across resize, zoom, pan and wipe changes.
public struct MediaViewer<State> {
    private let lens: Headless.Lens<MediaViewerState>
    private let primary: El<State>
    private var secondary: El<State>?
    private var ghosts: [GhostFrameLayer<State>] = []
    private var key = "media-viewer"
    private var label = "Media viewer"
    private var primaryBadge: String? = "A"
    private var secondaryBadge: String? = "B"
    private var showBadges = true
    private var readOnly = false
    private var onPlayhead: ((inout State, Int64, inout Tx) -> Void)?
    private var onModeChange: ((inout State, ViewerMode, inout Tx) -> Void)?
    private var onWipeChange: ((inout State, Float, inout Tx) -> Void)?
    private var onAnnotationChange: ((inout State, inout Tx) -> Void)?

    public init(_ lens: WritableKeyPath<State, MediaViewerState>, primary: El<State>) {
        self.init(lens: Headless.Lens(lens), primary: primary)
    }

    public init(lens: Headless.Lens<MediaViewerState>, primary: El<State>) {
        self.lens = lens
        self.primary = primary
    }

    public init(get: @escaping (State) -> MediaViewerState,
                set: @escaping (inout State, MediaViewerState) -> Void, primary: El<State>) {
        self.init(lens: .init(get: get, set: set), primary: primary)
    }

    public func secondary(_ value: El<State>) -> Self { var c = self; c.secondary = value; return c }
    public func key(_ value: String) -> Self { var c = self; c.key = value; return c }
    public func label(_ value: String) -> Self { var c = self; c.label = kitNonblank(value) ?? "Media viewer"; return c }
    public func primaryBadge(_ value: String) -> Self { var c = self; c.primaryBadge = kitNonblank(value); return c }
    public func secondaryBadge(_ value: String) -> Self { var c = self; c.secondaryBadge = kitNonblank(value); return c }
    public func showBadges(_ on: Bool) -> Self { var c = self; c.showBadges = on; return c }
    public func readOnly(_ on: Bool = true) -> Self { var c = self; c.readOnly = on; return c }

    public func ghostFrame(_ offset: Int64, opacity: Float, content: El<State>) -> Self {
        var c = self
        c.ghosts.append(GhostFrameLayer(frameOffset: offset, opacity: opacity, content: content))
        return c
    }

    public func ghostFrames(_ layers: [GhostFrameLayer<State>]) -> Self {
        var c = self; c.ghosts = layers; return c
    }

    public func onPlayhead(_ f: @escaping (inout State, Int64, inout Tx) -> Void) -> Self {
        var c = self; c.onPlayhead = f; return c
    }
    public func onModeChange(_ f: @escaping (inout State, ViewerMode, inout Tx) -> Void) -> Self {
        var c = self; c.onModeChange = f; return c
    }
    public func onWipeChange(_ f: @escaping (inout State, Float, inout Tx) -> Void) -> Self {
        var c = self; c.onWipeChange = f; return c
    }
    public func onAnnotationChange(_ f: @escaping (inout State, inout Tx) -> Void) -> Self {
        var c = self; c.onAnnotationChange = f; return c
    }

    private func stageContent(_ pane: PaneLayout, state: MediaViewerState, kit: Kit) -> [El<State>] {
        let isPrimary = pane.slot == .primary
        let name = isPrimary ? "primary" : "secondary"
        let prefix = "\(key):\(name)"
        let x = pane.media.x - pane.clip.x, y = pane.media.y - pane.clip.y
        let content = isPrimary ? primary : secondary ?? el().sizeFull().bg(kit.c.layer01)
        var children = [content.key("\(prefix)-media").absolute(x: x, y: y)
            .size(pane.media.width, pane.media.height).instantChanges()]
        if isPrimary {
            for (index, layer) in ghosts.enumerated() where layer.opacity > 0.001 {
                children.append(layer.content.key("\(prefix)-ghost-\(index)").absolute(x: x, y: y)
                    .size(pane.media.width, pane.media.height).opacity(layer.opacity).instantChanges().a11yHidden())
            }
        }
        // Each clipped pane uses the full annotation surface, translated by
        // the clip origin. Moving the divider must not stretch the drawing.
        let surface = isPrimary ? state.surfaces.primary : state.surfaces.secondary
        children.append(canvasLive(surface).key("\(prefix)-annotations")
            .absolute(x: pane.stage.x - pane.clip.x, y: pane.stage.y - pane.clip.y)
            .size(pane.stage.width, pane.stage.height).paintOrder(100).a11yHidden())
        return children
    }

    private func badge(_ name: String, label: String, x: Float, kit: Kit) -> El<State> {
        el().key("\(key):\(name)-badge").absolute(x: x, y: 8).px(6).py(2)
            .rounded(kit.radius.sm).bg(kit.alpha(kit.c.bgDeep, 0.72)).border(1, kit.c.borderBase)
            .paintOrder(150).a11yHidden().child(text(label).font(kit.ty.smallMedium).color(kit.c.textStrong))
    }

    private func stage(_ pane: PaneLayout, state: MediaViewerState, kit: Kit) -> El<State> {
        let isPrimary = pane.slot == .primary
        let name = isPrimary ? "primary" : "secondary"
        var node: El<State> = el().key("\(key):\(name)-stage").role("region").label("Media \(name) stage")
            .absolute(x: pane.stage.x, y: pane.stage.y).size(pane.stage.width, pane.stage.height)
            .clipSoft(0).instantChanges().children(stageContent(pane, state: state, kit: kit))
        if showBadges, state.mode == .twoUp, let label = isPrimary ? primaryBadge : secondaryBadge {
            node = node.child(badge(name, label: label, x: 8, kit: kit))
        }
        return node
    }

    private func wipeStage(_ view: ViewerLayout, state: MediaViewerState, kit: Kit) -> El<State> {
        let stage = view.primary.stage
        func clip(_ name: String, pane: PaneLayout) -> El<State> {
            el().key("\(key):wipe-clip-\(name)")
                .absolute(x: pane.clip.x - stage.x, y: pane.clip.y - stage.y)
                .size(pane.clip.width, pane.clip.height).clipSoft(0).instantChanges()
                .children(stageContent(pane, state: state, kit: kit))
        }
        var node: El<State> = el().key("\(key):wipe-stage").role("region").label("A/B wipe comparison stage")
            .absolute(x: stage.x, y: stage.y).size(stage.width, stage.height).clipSoft(0).instantChanges()
            .child(clip("a", pane: view.primary)).child(clip("b", pane: view.secondary ?? view.primary))
            .child(canvasLive(state.surfaces.shared).key("\(key):shared-annotations")
                .absolute(x: 0, y: 0).size(stage.width, stage.height).paintOrder(110).a11yHidden())
        if showBadges, let primaryBadge { node = node.child(badge("primary", label: primaryBadge, x: 8, kit: kit)) }
        if showBadges, let secondaryBadge {
            node = node.child(badge("secondary", label: secondaryBadge, x: max(8, stage.width - 36), kit: kit))
        }
        return node
    }

    private func cursor(_ state: MediaViewerState) -> Cursor {
        if state.interaction.isDraggingWipe || state.wipeHovered {
            return state.wipeOrientation == .vertical ? .resizeEw : .resizeNs
        }
        if state.interaction.isPanning { return .grabbing }
        if !readOnly && state.tool != .navigate { return .crosshair }
        return state.camera.zoom > 1 ? .grab : .default
    }

    public func build(_ state: MediaViewerState, size: Vec2, kit: Kit) -> El<State> {
        state.prepareBuild(kit, viewport: size)
        let layout = state.layout
        let mode: String = switch state.mode {
        case .single: "Single view"
        case .twoUp: "Side-by-side two-up comparison"
        case .splitWipe: "A/B split wipe comparison"
        }
        let ratio = String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), state.aspect.ratio)
        let hint = "\(mode), frame \(state.playhead), aspect \(ratio):1. Scroll+Cmd/Ctrl to zoom, Left/Right to step frames, 1/2/3 to switch mode, G to toggle frame ghosting."
        var root: El<State> = el().key(key).role(.group).roleDescription("media viewer").label(label)
            .description(hint).focusable().bg(kit.c.bgDeep).cursor(cursor(state))
            .size(layout.viewport.x, layout.viewport.y).clipSoft(0)
        if layout.mode == .splitWipe {
            root = root.child(wipeStage(layout, state: state, kit: kit))
        } else {
            root = root.child(stage(layout.primary, state: state, kit: kit))
            if let other = layout.secondary { root = root.child(stage(other, state: state, kit: kit)) }
        }
        if let handle = layout.wipeHandle {
            // Keep Swift's addressable wipe and handle rectangles for cursor
            // hit testing even when live-only hover updates skip a view build.
            let fitted = layout.primary.stage
            let vertical = state.wipeOrientation == .vertical
            let line = vertical ? MediaRect(handle.x - 1, fitted.y, 2, fitted.height)
                                : MediaRect(fitted.x, handle.y - 1, fitted.width, 2)
            let resize: Cursor = vertical ? .resizeEw : .resizeNs
            root = root.child(el().key("\(key):wipe").absolute(x: line.x, y: line.y)
                .size(line.width, line.height).cursor(resize).instantChanges().a11yHidden())
            root = root.child(el().key("\(key):wipe-handle").absolute(x: handle.x - 7, y: handle.y - 7)
                .size(14, 14).cursor(resize).instantChanges().a11yHidden())
        }
        root = root.child(canvasLive(state.surfaces.chrome).key("\(key):chrome").absolute(x: 0, y: 0)
            .size(layout.viewport.x, layout.viewport.y).paintOrder(200).a11yHidden())
        let handlers = ViewerHandlers<State>(
            key: key, lens: lens, readOnly: readOnly, onPlayhead: onPlayhead, onModeChange: onModeChange,
            onWipeChange: onWipeChange, onAnnotationChange: onAnnotationChange)
        return root.onDrag(handlers.drag).onWheel(handlers.wheel).onMagnify(handlers.magnify)
            .onPointerMoveLocal(handlers.pointer).onHoverChange(handlers.hover).onKey(handlers.keyboard)
    }
}

private struct ViewerHandlers<State> {
    let key: String
    let lens: Headless.Lens<MediaViewerState>
    let readOnly: Bool
    let onPlayhead: ((inout State, Int64, inout Tx) -> Void)?
    let onModeChange: ((inout State, ViewerMode, inout Tx) -> Void)?
    let onWipeChange: ((inout State, Float, inout Tx) -> Void)?
    let onAnnotationChange: ((inout State, inout Tx) -> Void)?

    func drag(_ state: inout State, _ drag: Drag, _ tx: inout Tx) {
        if drag.phase == .down { tx.focus(key, ring: false) }
        let (wipe, edited) = lens.update(&state) { viewer -> (Float?, Bool) in
            let before = viewer.wipePosition
            let edited = viewer.handleDrag(drag, readOnly: readOnly, tx: &tx)
            return (before == viewer.wipePosition ? nil : viewer.wipePosition, edited)
        }
        if let wipe { onWipeChange?(&state, wipe, &tx) }
        if edited { onAnnotationChange?(&state, &tx) }
    }

    func pointer(_ state: inout State, _ event: PointerEvent, _ tx: inout Tx) {
        // Rune dispatches pointer observers before handing the same packet to
        // the active drag. An idle observer must never force a tree rebuild.
        tx.liveOnly()
        guard !event.pressing else { return }
        lens.update(&state) { viewer in
            if viewer.interaction == .idle { _ = viewer.updateHover(Vec2(event.x, event.y)) }
        }
    }

    func hover(_ state: inout State, _ hovered: Bool, _ tx: inout Tx) {
        tx.liveOnly()
        if !hovered { _ = lens.update(&state, { $0.clearHover() }) }
    }

    func wheel(_ state: inout State, _ event: WheelEvent, _ tx: inout Tx) -> Bool {
        lens.update(&state) { viewer in
            let point = Vec2(event.x, event.y)
            if (event.mods.ctrl || event.mods.cmd) && !event.mods.alt {
                if viewer.zoomAt(wheelZoomFactor(deltaY: -event.dy), at: point) { tx.instant() }
                return true
            }
            guard viewer.camera.zoom > 1 else { return false }
            let slot = viewer.layout.pane(at: point)?.slot ?? .primary
            if viewer.panBy(Vec2(event.dx, event.dy), slot: slot) { tx.instant() }
            return true
        }
    }

    func magnify(_ state: inout State, _ event: MagnifyEvent, _ tx: inout Tx) -> Bool {
        lens.update(&state) { viewer in
            if viewer.zoomAt(magnifyZoomFactor(delta: event.delta), at: Vec2(event.x, event.y)) { tx.instant() }
        }
        return true
    }

    func keyboard(_ state: inout State, _ event: KeyEvent, _ tx: inout Tx) -> Bool {
        guard let action = decodeMediaViewerKey(event) else { return false }
        var viewer = lens.value(state)
        let beforeMode = viewer.mode, beforeWipe = viewer.wipePosition
        var edited = false
        switch action {
        case .zoom(.zoomIn):
            if viewer.zoomAt(ImageZoomMath.step, at: viewer.layout.primary.stage.center) { tx.instant() }
        case .zoom(.zoomOut):
            if viewer.zoomAt(1 / ImageZoomMath.step, at: viewer.layout.primary.stage.center) { tx.instant() }
        case .zoom(.fit):
            if viewer.resetCamera() { tx.instant() }
        case .stepFrames(let delta):
            viewer.stepPlayhead(delta)
            tx.liveOnly()
        case .setMode(let mode):
            if viewer.mode != mode { viewer.setMode(mode); tx.instant() }
        case .toggleGhosting:
            viewer.setGhostEnabled(!viewer.ghostConfig.enabled)
            tx.liveOnly()
            tx.announce(viewer.ghostConfig.enabled ? "Frame ghosting enabled" : "Frame ghosting disabled", .polite)
        case .nudgeWipe(let delta):
            guard viewer.mode == .splitWipe else { return false }
            if viewer.setWipePosition(beforeWipe + delta) { tx.instant() }
        case .undo, .redo:
            guard !readOnly else { return false }
            edited = action == .undo ? viewer.undo() : viewer.redo()
            if edited { tx.liveOnly() }
        case .escape:
            if viewer.cancelInteraction(&tx) {
                tx.announce("Cancelled viewer gesture", .polite)
            } else if viewer.resetCamera() {
                tx.instant()
            } else {
                return false
            }
        }
        lens.update(&state) { $0 = viewer }
        if edited { onAnnotationChange?(&state, &tx) }
        if beforeMode != viewer.mode { onModeChange?(&state, viewer.mode, &tx) }
        if beforeWipe != viewer.wipePosition { onWipeChange?(&state, viewer.wipePosition, &tx) }
        if case .stepFrames = action { onPlayhead?(&state, viewer.playhead, &tx) }
        return true
    }
}
#endif
