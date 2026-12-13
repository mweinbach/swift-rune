#if !RuneKitCoreOnly || RuneKitNodeGraph
import Rune

/// A graph editor with an unbounded camera. Nodes and port handles are ordinary
/// elements. Wires and drag previews live in separate drawing layers.
public struct NodeGraph<State> {
    private var actions: NodeGraphActions<State>
    private var label: String?
    private var grid = GridStyle.standard
    private var minScale = ZoomPan.defaultMinScale
    private var maxScale = ZoomPan.defaultMaxScale
    private var padding: Float = 32
    private var overscan: Float = 120
    private var showEdgeLabels = true
    private var renderer: ((GraphNode, NodeRenderCtx, Kit) -> El<State>)?

    public init(_ path: WritableKeyPath<State, NodeGraphState>) { self.init(lens: .init(path)) }
    public init(lens: Headless.Lens<NodeGraphState>) { actions = .init(lens: lens) }

    private func with(_ modify: (inout Self) -> Void) -> Self {
        var copy = self
        modify(&copy)
        return copy
    }

    public func key(_ key: String) -> Self { with { $0.actions.key = key } }
    public func label(_ label: String) -> Self { with { $0.label = kitNonblank(label) } }
    public func grid(_ grid: GridStyle) -> Self { with { $0.grid = grid } }
    public func minScale(_ scale: Float) -> Self {
        with { if scale.isFinite && scale > 0 { $0.minScale = scale } }
    }
    public func maxScale(_ scale: Float) -> Self {
        with { if scale.isFinite && scale > 0 { $0.maxScale = scale } }
    }
    public func padding(_ points: Float) -> Self {
        with { if points.isFinite && points >= 0 { $0.padding = points } }
    }
    public func overscan(_ points: Float) -> Self {
        with { if points.isFinite && points >= 0 { $0.overscan = points } }
    }
    public func readOnly(_ on: Bool = true) -> Self { with { $0.actions.readOnly = on } }
    public func showEdgeLabels(_ show: Bool) -> Self { with { $0.showEdgeLabels = show } }
    public func nudgeStep(_ step: Float) -> Self {
        with { if step.isFinite && step > 0 { $0.actions.nudgeStep = step } }
    }
    public func nodeView(_ render: @escaping (GraphNode, NodeRenderCtx, Kit) -> El<State>) -> Self {
        with { $0.renderer = render }
    }
    public func connectionValidator(_ validate: @escaping (State, ConnectionRequest) -> Bool) -> Self {
        with { $0.actions.validator = validate }
    }
    public func onChange(_ change: @escaping (inout State, NodeGraphChange, inout Tx) -> Void) -> Self {
        with { $0.actions.change = change }
    }

    public func build(_ state: NodeGraphState, viewport: Vec2, _ k: Kit) -> El<State> {
        let size = Vec2(viewport.x.isFinite ? max(1, viewport.x) : 1,
                        viewport.y.isFinite ? max(1, viewport.y) : 1)
        let (scale, origin) = state.measureViewport(size, padding: padding, minScale: minScale, maxScale: maxScale)
        state.prepareBuild(k, grid: grid, overscan: overscan)
        let visible = state.visibleWorldRect(size, overscan: overscan)
        var children: [El<State>] = []
        children.reserveCapacity(min(64, state.nodes.count))
        for (index, node) in state.nodes.enumerated() {
            let selected = state.isNodeSelected(node.id)
            let dragging = state.isNodeActivelyDragged(node.id)
            guard selected || dragging || state.intersects(node, visible),
                  let p = state.worldPosition(node.id) else { continue }
            let context = NodeRenderCtx(selected: selected, dragging: dragging, readOnly: actions.readOnly, scale: scale)
            let custom = renderer?(node, context, k)
            children.append(actions.card(state, node, index: index, at: p, context: context, body: custom, kit: k))
        }
        if showEdgeLabels && scale >= 0.45 {
            appendEdgeLabels(to: &children, state: state, visible: visible, kit: k)
        }
        let key = actions.key
        func layer(_ shape: LiveShape, _ name: String) -> El<State> {
            canvasLive(shape).key("\(key):\(name)").absolute(x: 0, y: 0).size(size.x, size.y)
                .a11yHidden().inert()
        }
        let world: El<State> = el().key("\(key):world").absolute(x: origin.x, y: origin.y).size(1, 1)
            .origin(0, 0).scale(scale).liveOffset(state.camera.panLiveBinding.binding)
            .instantChanges().children(children)
        let cursor: Cursor
        switch state.phase {
        case .panning(_, _, true, _, _): cursor = .grabbing
        case .connecting(_, _, .some, false): cursor = .notAllowed
        case .connecting, .keyboardConnecting, .marquee: cursor = .crosshair
        default: cursor = state.hoveredEdge == nil ? .grab : .pointer
        }
        let hint = "\(state.nodes.count) nodes, \(state.edges.count) edges. Drag to pan, Shift+drag to box select, " +
            "Ctrl/Cmd+scroll to zoom, Delete to remove selection."
        let root: El<State> = el().key(key).role(.group).roleDescription("node graph")
            .label(label ?? "Node graph").description(hint).multiselectable()
            .wFull().grow().minH(0).bg(k.c.bgBase).clipSoft(0).focusable().cursor(cursor)
            .child(layer(state.gridShape, "grid"))
            .child(layer(state.edgesShape, "edges"))
            .child(world)
            .child(layer(state.overlayShape, "overlay").paintOrder(200))
        return k.focusRing(actions.bind(root), 2, -2)
    }

    private func appendEdgeLabels(
        to children: inout [El<State>], state: NodeGraphState, visible: [Float], kit k: Kit
    ) {
        for edge in state.edges {
            guard let label = edge.label, let a = state.resolvePort(edge.from),
                  let b = state.resolvePort(edge.to) else { continue }
            let p = edgeMidpoint(edge.style, a.point, a.side, b.point, b.side)
            guard rectsIntersect([p.x - 60, p.y - 14, 120, 28], visible) else { continue }
            let selected = state.isEdgeSelected(edge.id)
            let width = min(160, max(32, Float(label.unicodeScalars.count) * 6.5 + 14))
            let border = selected ? k.c.borderFocus : k.c.borderBase
            let color = selected ? k.c.textBase : k.c.textMuted
            let pill: El<State> = el().key("\(actions.key):edge-label:\(edge.id)")
                .absolute(x: p.x - width * 0.5, y: p.y - 10).size(width, 20)
                .center().px(6).rounded(k.radius.sm).bg(k.c.layer02).border(1, border)
                .paintOrder(1).a11yHidden().inert()
                .child(text(label).font(k.ty.small).color(color).nowrap().truncate().unselectable())
            children.append(pill)
        }
    }
}
#endif
