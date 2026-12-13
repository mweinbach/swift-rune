#if !RuneKitCoreOnly || RuneKitNodeGraph
import Rune

/// The handler capture excludes painted nodes and labels. Model edits finish
/// before callbacks run so application code can safely modify the graph.
struct NodeGraphActions<State> {
    let lens: Headless.Lens<NodeGraphState>
    var key = "node-graph"
    var validator: ((State, ConnectionRequest) -> Bool)?
    var change: ((inout State, NodeGraphChange, inout Tx) -> Void)?
    var readOnly = false
    var nudgeStep = NodeGraphDefaults.nudgeStep

    func emit(_ app: inout State, _ changes: [NodeGraphChange], _ tx: inout Tx) {
        guard let change else { return }
        for event in changes { change(&app, event, &tx) }
    }

    func handleKey(
        _ app: inout State, focused: GraphNodeId?, event: KeyEvent, tx: inout Tx
    ) -> Bool {
        guard let action = decodeNodeGraphKey(event) else { return false }
        var changes: [NodeGraphChange] = []
        let handled: Bool = lens.update(&app) { graph in
            switch action {
            case .zoom(.zoomIn), .zoom(.zoomOut):
                let factor = action == .zoom(.zoomIn) ? ZoomPan.step : 1 / ZoomPan.step
                graph.camera.zoomBy(factor, tx: &tx)
                graph.syncLiveShapes()
            case .zoom(.fit): graph.fitGraph(tx: &tx)
            case .escape:
                if graph.phase != .idle {
                    changes = graph.cancelInteraction(tx: &tx)
                    tx.announce("Cancelled graph interaction")
                } else if graph.clearSelection() {
                    changes.append(graph.selectionChange())
                    tx.announce("Cleared selection")
                } else {
                    return false
                }
            case .selectAll:
                if graph.selectAll() {
                    let count = graph.selectedNodes.count + graph.selectedEdges.count
                    tx.announce("Selected \(count) items")
                    changes.append(graph.selectionChange())
                }
            case .deleteSelection:
                guard !readOnly else { return false }
                changes = graph.deleteSelection()
                guard !changes.isEmpty else { return false }
                tx.focus(key, ring: true)
                tx.announce("Deleted selection")
            case .nudge(let dx, let dy, let coarse):
                guard !readOnly else { return false }
                if graph.selectedNodes.isEmpty, let focused { graph.selectNode(focused) }
                let base = graph.snapGrid ?? nudgeStep
                let step = coarse ? base * NodeGraphDefaults.coarseNudgeMultiplier : base
                guard let moved = graph.nudgeSelection(Vec2(Float(dx) * step, Float(dy) * step)) else { return false }
                tx.instant()
                changes.append(moved)
            case .cycleNode(let forward):
                let anchor = focused ?? graph.selectedNodes.min()
                guard let next = graph.adjacentNodeId(anchor, forward: forward) else { return false }
                if graph.selectNode(next) { changes.append(graph.selectionChange()) }
                tx.focus(nodeElKey(key, next), ring: true)
                if let title = graph.node(next)?.title, !title.isEmpty { tx.announce("Node \(title)") }
            }
            return true
        }
        emit(&app, changes, &tx)
        return handled
    }

    func bind(_ root: El<State>) -> El<State> {
        root.onDrag(backgroundDrag)
            .onWheel { app, event, tx in
                lens.update(&app) { graph in
                    let handled = graph.camera.handleWheel(event, tx: &tx)
                    if handled { graph.syncLiveShapes() }
                    return handled
                }
            }
            .onMagnify { app, event, tx in
                lens.update(&app) { graph in
                    let handled = graph.camera.handleMagnify(event, tx: &tx)
                    if handled { graph.syncLiveShapes() }
                    return handled
                }
            }
            .onKey { app, event, tx in handleKey(&app, focused: nil, event: event, tx: &tx) }
            .onPointerMoveLocal { (app: inout State, event: PointerEvent, tx: inout Tx) in
                guard !event.pressing else { return }
                lens.update(&app) { graph in
                    if graph.phase == .idle && graph.updateHover(at: Vec2(event.x, event.y)) { tx.liveOnly() }
                }
            }
            .onHoverChange { app, hovered, tx in
                if !hovered && lens.update(&app, { $0.clearHover() }) { tx.liveOnly() }
            }
    }

    private func backgroundDrag(_ app: inout State, _ drag: Drag, _ tx: inout Tx) {
        let changes = lens.update(&app) { graph in
            let event: NodeGraphEvent
            let start = drag.startLocal
            switch drag.phase {
            case .down:
                let mods = drag.pressMods()
                tx.focus(key, ring: false)
                event = .bgDown(view: graph.camera.view, world: graph.screenToWorld(start),
                                marquee: mods.shift, additive: mods.cmd || mods.ctrl)
            case .move:
                let point = Vec2(start.x + drag.delta.x, start.y + drag.delta.y)
                event = .bgMove(travel: drag.delta, world: graph.screenToWorld(point))
            case .up:
                event = drag.isCancelled ? .bgCancel : .bgUp(clicks: drag.clicks)
            }
            return graph.stepInteraction(event, tx: &tx, allowLiveOnlyMove: true)
        }
        emit(&app, changes, &tx)
    }
}
#endif
