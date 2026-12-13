#if !RuneKitCoreOnly || RuneKitNodeGraph
import Rune

public func nodeElKey(_ graph: String, _ node: GraphNodeId) -> String { "\(graph):node:\(node)" }
public func portElKey(_ graph: String, _ node: GraphNodeId, _ port: GraphPortId) -> String {
    "\(graph):port:\(node):\(port)"
}

private let portHitSize: Float = 18

extension NodeGraphActions {
    func card(
        _ state: NodeGraphState, _ node: GraphNode, index: Int, at p: Vec2,
        context: NodeRenderCtx, body: El<State>?, kit k: Kit
    ) -> El<State> {
        let selected = context.selected, dragging = context.dragging
        let content = body ?? defaultCard(node, selected: selected, dragging: dragging, kit: k)
        var children = [content.size(node.size.x, node.size.y)]
        for spec in node.ports {
            if let anchor = portLocalAnchor(node, spec.id) {
                children.append(port(state, node, spec: spec, anchor: anchor, kit: k))
            }
        }
        let id = node.id
        let cursor: Cursor
        if readOnly || !node.draggable { cursor = node.selectable ? .pointer : .default }
        else { cursor = dragging ? .grabbing : .move }
        let order: Int16 = dragging ? 120 : selected ? 60 : 10
        let hint = "\(node.ports.count) ports\(selected ? ", selected" : ""). " +
            "Use arrow keys to move, brackets to switch nodes."
        var wrapper: El<State> = el().key(nodeElKey(key, id))
            .role(.group).roleDescription("graph node").label(node.title).description(hint)
            .positionInSet(index + 1, size: max(1, state.nodes.count))
            .absolute(x: p.x, y: p.y).size(node.size.x, node.size.y).paintOrder(order)
            .focusable().focusSelected(selected).cursor(cursor)
            .onDrag { app, drag, tx in nodeDrag(id, &app, drag, &tx) }
            .onKey { app, event, tx in handleKey(&app, focused: id, event: event, tx: &tx) }
            .children(children)
        if dragging { wrapper = wrapper.liveOffset(state.dragLiveOffset.binding) }
        return k.focusRing(wrapper, 2, 2)
    }

    private func nodeDrag(_ id: GraphNodeId, _ app: inout State, _ drag: Drag, _ tx: inout Tx) {
        let live = change == nil
        var changes: [NodeGraphChange] = []
        lens.update(&app) { graph in
            let event: NodeGraphEvent
            switch drag.phase {
            case .down:
                let mods = drag.pressMods()
                let additive = mods.shift || mods.cmd || mods.ctrl
                tx.focus(nodeElKey(key, id), ring: false)
                if (additive || !graph.isNodeSelected(id)) && graph.selectNode(id, additive: additive) {
                    changes.append(graph.selectionChange())
                }
                guard !readOnly else { return }
                let origins = graph.dragOrigins(for: id)
                guard !origins.isEmpty else { return }
                event = .nodeDown(anchor: id, origins: origins)
            case .move:
                guard !readOnly else { return }
                let scale = max(Float.ulpOfOne, graph.scale)
                var delta = Vec2(drag.delta.x / scale, drag.delta.y / scale)
                if case .draggingNodes(_, let origins, _, _) = graph.phase {
                    delta = graph.computeDragDelta(origins, delta)
                }
                event = .nodeMove(travelPx: drag.delta, worldDelta: delta)
            case .up:
                event = drag.isCancelled ? .nodeCancel : .nodeUp
            }
            changes.append(contentsOf: graph.stepInteraction(event, tx: &tx, allowLiveOnlyMove: live))
        }
        emit(&app, changes, &tx)
    }

    private func port(
        _ state: NodeGraphState, _ node: GraphNode, spec: PortSpec, anchor: Vec2, kit k: Kit
    ) -> El<State> {
        let endpoint = PortEndpoint(node.id, spec.id)
        let source = state.phase.connectingFrom == endpoint
        let color = source ? k.c.borderFocus : spec.tone.color(in: k)
        let size = NodeGraphDefaults.portRadius * (source ? 2.4 : 2)
        let ring = source ? k.c.bgBase : k.c.layer01
        let direction = spec.direction == .input ? "input" : "output"
        let title = spec.label
        var hint = "On node \(node.title)"
        if let type = spec.dataType { hint += ", type \(type)" }
        if case .keyboardConnecting = state.phase, !source {
            hint += ". Press Enter or Space to complete connection."
        } else {
            hint += ". Drag or press Enter to connect."
        }
        let dot: El<State> = el().size(size, size).rounded(size * 0.5).bg(color)
            .border(1.5, ring).hoverBorder(k.c.borderFocus).a11yHidden()
        let half = portHitSize * 0.5
        let handle: El<State> = el().key(portElKey(key, node.id, spec.id))
            .role(.button).roleDescription("connection port").label("\(title) \(direction) port")
            .description(hint).absolute(x: anchor.x - half, y: anchor.y - half)
            .size(portHitSize, portHitSize).center().rounded(half)
            .focusable().cursor(readOnly ? .default : .crosshair)
            .onDrag { app, drag, tx in portDrag(endpoint, &app, drag, &tx) }
            .onKey { app, event, tx in
                let mods = event.mods
                if !readOnly && !mods.cmd && !mods.ctrl && !mods.alt &&
                    (event.key == .enter || event.key == .text(" ")) {
                    keyboardConnect(endpoint, label: title, &app, &tx)
                    return true
                }
                return handleKey(&app, focused: endpoint.node, event: event, tx: &tx)
            }
            .child(dot)
        return k.focusRing(handle, 2, 1)
    }

    private func portDrag(_ ep: PortEndpoint, _ app: inout State, _ drag: Drag, _ tx: inout Tx) {
        guard !readOnly else { return }
        switch drag.phase {
        case .down:
            tx.focus(portElKey(key, ep.node, ep.port), ring: false)
            lens.update(&app) { graph in
                if let origin = graph.portWorldPosition(ep) {
                    graph.stepInteraction(.portDragDown(from: ep, world: origin), tx: &tx)
                }
            }
        case .move:
            let graph = lens.value(app)
            let origin = graph.portWorldPosition(ep) ?? .zero
            let scale = max(Float.ulpOfOne, graph.scale)
            let half = portHitSize * 0.5
            let dx = min(half, max(-half, drag.startLocal.x - half))
            let dy = min(half, max(-half, drag.startLocal.y - half))
            let world = Vec2(origin.x + dx + drag.delta.x / scale, origin.y + dy + drag.delta.y / scale)
            let snap = graph.nearestPortTarget(from: ep, at: world) { validator?(app, $0) ?? true }
            let event = NodeGraphEvent.portDragMove(world: world, target: snap?.endpoint, valid: snap?.valid == true)
            _ = lens.update(&app) { $0.stepInteraction(event, tx: &tx) }
        case .up where drag.isCancelled:
            _ = lens.update(&app) { $0.stepInteraction(.portDragCancel, tx: &tx) }
        case .up:
            let graph = lens.value(app)
            var allowed = false
            if case .connecting(let from, _, .some(let to), true) = graph.phase,
               case .success(let candidate) = graph.validateConnection(from, to) {
                allowed = validator?(app, candidate) ?? true
            }
            let changes = lens.update(&app) { graph in
                graph.stepInteraction(.portDragUp, tx: &tx) { _ in allowed }
            }
            if changes.contains(where: { if case .connect = $0 { return true }; return false }) {
                tx.announce("Connected ports")
            }
            emit(&app, changes, &tx)
        }
    }

    private func keyboardConnect(_ ep: PortEndpoint, label: String, _ app: inout State, _ tx: inout Tx) {
        let graph = lens.value(app)
        guard case .keyboardConnecting(let from) = graph.phase else {
            _ = lens.update(&app) { $0.stepInteraction(.startKeyboardConnect(from: ep), tx: &tx) }
            tx.announce("Started connection from \(label). Focus a target port and press Enter, or Escape to cancel.")
            return
        }
        if from == ep {
            _ = lens.update(&app) { $0.cancelInteraction(tx: &tx) }
            tx.announce("Cancelled connection")
            return
        }
        switch graph.validateConnection(from, ep) {
        case .success(let request):
            guard validator?(app, request) ?? true else {
                tx.announce("Connection rejected")
                return
            }
            let result = lens.update(&app) { state in
                state.cancelInteraction(tx: &tx)
                return state.connect(request.from, request.to)
            }
            if case .success(let edge) = result {
                tx.instant()
                tx.announce("Connected ports")
                emit(&app, [.connect(edge: edge)], &tx)
            }
        case .failure(let error):
            tx.announce("Cannot connect. \(error)")
        }
    }

    private func defaultCard(_ node: GraphNode, selected: Bool, dragging: Bool, kit k: Kit) -> El<State> {
        let accent = node.tone.color(in: k)
        let header: El<State> = row().wFull().h(30).px(10).gap(6).centerY().bg(k.c.layer02)
            .child(el().size(7, 7).rounded(3.5).bg(accent).a11yHidden())
            .child(text(node.title).font(k.ty.uiMedium).color(k.c.textBase)
                .grow().shrink(1).nowrap().truncate().unselectable())
        let divider: El<State> = el().wFull().h(1).bg(k.c.borderMuted).a11yHidden()
        var content = col().wFull().hFull().child(header).child(divider)
        if let subtitle = node.subtitle {
            content = content.child(el().wFull().px(10).pt(5)
                .child(text(subtitle).font(k.ty.small).color(k.c.textFaint).nowrap().truncate().unselectable()))
        }
        let highlighted = selected || dragging
        var card = el().size(node.size.x, node.size.y).rounded(k.radius.md)
            .bg(k.c.layer01).border(highlighted ? 1.5 : 1, highlighted ? k.c.borderFocus : k.c.borderBase)
            .hoverBorder(selected ? k.c.borderFocus : k.c.borderStrong).clipSoft(0).child(content)
        for spec in node.ports {
            guard let p = portLocalAnchor(node, spec.id) else { continue }
            if p.y < 32 && (spec.side == .left || spec.side == .right) { continue }
            var caption = spec.label
            if let type = spec.dataType, node.size.x >= 180 { caption += " (\(type))" }
            let label = portCaption(spec.side, caption, at: p, size: node.size, kit: k)
            card = card.child(label)
        }
        return k.elevate(card, dragging ? k.elevation.floating : k.elevation.raised)
    }

    private func portCaption(
        _ side: PortSide, _ caption: String, at p: Vec2, size: Vec2, kit k: Kit
    ) -> El<State> {
        let width = max(24, size.x * 0.44)
        let title: El<State> = text(caption).font(k.ty.small).color(k.c.textMuted).nowrap().truncate().unselectable()
        let wrapper: El<State>
        switch side {
        case .left:
            wrapper = el().absolute(x: 10, y: p.y - 8).size(width, 16).centerY()
        case .right:
            wrapper = row().absolute(x: size.x - width - 10, y: p.y - 8).size(width, 16).centerY().justifyEnd()
        case .top, .bottom:
            let x = min(max(4, size.x - width - 4), max(4, p.x - width * 0.5))
            let y: Float = side == .top ? 32 : max(32, size.y - 18)
            wrapper = el().absolute(x: x, y: y).size(width, 14).center()
        }
        return wrapper.a11yHidden().child(title)
    }
}
#endif
