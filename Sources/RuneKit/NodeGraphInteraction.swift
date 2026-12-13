#if !RuneKitCoreOnly || RuneKitNodeGraph
import Foundation
import Rune

extension NodeGraphState {
    @discardableResult
    public mutating func selectNode(_ id: GraphNodeId, additive: Bool = false) -> Bool {
        guard node(id)?.selectable == true else { return false }
        if additive {
            if selectedNodes.remove(id) == nil { selectedNodes.insert(id) }
        } else {
            if selectedNodes == [id] && selectedEdges.isEmpty { return false }
            selectedNodes = [id]
            selectedEdges.removeAll()
        }
        syncLiveShapes()
        return true
    }

    @discardableResult
    public mutating func selectEdge(_ id: GraphEdgeId, additive: Bool = false) -> Bool {
        guard edge(id)?.selectable == true else { return false }
        if additive {
            if selectedEdges.remove(id) == nil { selectedEdges.insert(id) }
        } else {
            if selectedEdges == [id] && selectedNodes.isEmpty { return false }
            selectedEdges = [id]
            selectedNodes.removeAll()
        }
        syncLiveShapes()
        return true
    }

    @discardableResult
    public mutating func selectInRect(_ worldRect: [Float], additive: Bool = false) -> Bool {
        guard worldRect.count == 4 else { return false }
        var ids = additive ? selectedNodes : []
        for node in nodes where node.selectable && intersects(node, worldRect) { ids.insert(node.id) }
        guard ids != selectedNodes || (!additive && !selectedEdges.isEmpty) else { return false }
        selectedNodes = ids
        if !additive { selectedEdges.removeAll() }
        syncLiveShapes()
        return true
    }

    @discardableResult
    public mutating func selectAll() -> Bool {
        let previous = selectedNodes.count + selectedEdges.count
        for node in nodes where node.selectable { selectedNodes.insert(node.id) }
        for edge in edges where edge.selectable { selectedEdges.insert(edge.id) }
        guard selectedNodes.count + selectedEdges.count != previous else { return false }
        syncLiveShapes()
        return true
    }

    @discardableResult
    public mutating func clearSelection() -> Bool {
        guard !selectedNodes.isEmpty || !selectedEdges.isEmpty else { return false }
        selectedNodes.removeAll()
        selectedEdges.removeAll()
        syncLiveShapes()
        return true
    }

    func selectionChange() -> NodeGraphChange {
        .selectionChanged(nodes: selectedNodes.sorted(), edges: selectedEdges.sorted())
    }

    @discardableResult
    public mutating func nudgeSelection(_ delta: Vec2) -> NodeGraphChange? {
        let origins = dragOriginsForSelection()
        guard !origins.isEmpty else { return nil }
        let snapped = computeDragDelta(origins, delta)
        guard snapped != .zero else { return nil }
        return .moveNodes(phase: .commit, moves: commitNodeMoves(origins, snapped))
    }

    /// Replay a change from another graph. Cancel restores the positions
    /// recorded at the start, even after earlier updates were replayed.
    public mutating func applyChange(_ change: NodeGraphChange) {
        switch change {
        case .moveNodes(let phase, let moves):
            guard phase != .begin else { return }
            for move in moves {
                if let index = nodeIndices[move.id] {
                    nodes[index].position = sanitizedGraphPoint(phase == .cancel ? move.from : move.to)
                }
            }
            syncLiveShapes()
        case .connect(let edge): addEdge(edge)
        case .removeNodes(let ids, _): removeNodes(ids)
        case .removeEdges(let ids): removeEdges(ids)
        case .selectionChanged(let nodes, let edges):
            selectedNodes = Set(nodes)
            selectedEdges = Set(edges)
            syncLiveShapes()
        }
    }

    public func hitTestEdge(_ point: Vec2) -> GraphEdgeId? {
        var nearest = edgeHitTolerance
        var match: GraphEdgeId?
        for edge in edges where edge.selectable {
            guard let a = resolvePort(edge.from), let b = resolvePort(edge.to) else { continue }
            let d = distanceToEdge(point, edge.style, a.point, a.side, b.point, b.side)
            // Prefer the last painted wire when several paths coincide.
            if d <= nearest {
                nearest = d
                match = edge.id
            }
        }
        return match
    }

    /// Return the closest port, even when invalid, so the preview can show
    /// that releasing here would reject the connection.
    public func nearestPortTarget(
        from: PortEndpoint, at point: Vec2, extraValidator: (ConnectionRequest) -> Bool = { _ in true }
    ) -> (endpoint: PortEndpoint, valid: Bool)? {
        var nearest = Float.infinity
        var result: (PortEndpoint, Bool)?
        for node in nodes {
            guard let origin = effectiveWorldPosition(node.id) else { continue }
            for port in node.ports {
                let endpoint = PortEndpoint(node.id, port.id)
                guard endpoint != from, let local = portLocalAnchor(node, port.id) else { continue }
                let d = hypotf(point.x - (origin.x + local.x), point.y - (origin.y + local.y))
                guard d <= portSnapRadius, d < nearest else { continue }
                nearest = d
                let valid: Bool
                switch validateConnection(from, endpoint) {
                case .success(let request): valid = extraValidator(request)
                case .failure: valid = false
                }
                result = (endpoint, valid)
            }
        }
        return result
    }

    mutating func updateHover(at screenPoint: Vec2) -> Bool {
        let next = hitTestEdge(screenToWorld(screenPoint))
        guard next != hoveredEdge else { return false }
        hoveredEdge = next
        syncEdgesShape()
        return true
    }

    mutating func clearHover() -> Bool {
        guard hoveredEdge != nil else { return false }
        hoveredEdge = nil
        syncEdgesShape()
        return true
    }

    func dragOrigins(for anchor: GraphNodeId) -> [NodeOrigin] {
        if selectedNodes.contains(anchor) { return dragOriginsForSelection() }
        guard let node = node(anchor), node.draggable else { return [] }
        return [NodeOrigin(node.id, node.position)]
    }

    private func dragOriginsForSelection() -> [NodeOrigin] {
        // Children of selected groups inherit the shift, so a child should
        // never receive the same delta twice.
        nodes.compactMap { item in
            guard item.draggable, selectedNodes.contains(item.id) else { return nil }
            let movesWithParent = hasAncestor(item.id) { id in
                selectedNodes.contains(id) && node(id)?.draggable == true
            }
            return movesWithParent ? nil : NodeOrigin(item.id, item.position)
        }
    }

    func computeDragDelta(_ origins: [NodeOrigin], _ raw: Vec2) -> Vec2 {
        let delta = sanitizedGraphPoint(raw)
        guard let anchor = origins.first?.position else { return delta }
        let p = snapPoint(Vec2(anchor.x + delta.x, anchor.y + delta.y), spacing: snapGrid)
        return Vec2(p.x - anchor.x + 0, p.y - anchor.y + 0)
    }

    private static func moves(_ origins: [NodeOrigin], _ delta: Vec2) -> [NodeMove] {
        origins.map { origin in
            let from = origin.position
            let to = Vec2(from.x + delta.x + 0, from.y + delta.y + 0)
            return NodeMove(id: origin.id, from: from, to: to)
        }
    }

    private mutating func commitNodeMoves(_ origins: [NodeOrigin], _ delta: Vec2) -> [NodeMove] {
        let moves = Self.moves(origins, delta)
        for move in moves {
            if let index = nodeIndices[move.id] { nodes[index].position = move.to }
        }
        dragLiveOffset.set(.zero)
        syncLiveShapes()
        return moves
    }

    @discardableResult
    public mutating func cancelInteraction(tx: inout Tx) -> [NodeGraphChange] {
        stepInteraction(.cancelInteraction, tx: &tx)
    }

    @discardableResult
    mutating func stepInteraction(
        _ event: NodeGraphEvent, tx: inout Tx, allowLiveOnlyMove: Bool = false,
        extraValidator: (ConnectionRequest) -> Bool = { _ in true }
    ) -> [NodeGraphChange] {
        var changes: [NodeGraphChange] = []
        for effect in stepPhase(&phase, event) {
            switch effect {
            case .pan(let delta, let liveOnly):
                let moved = liveOnly ? camera.panLive(delta, tx: &tx) : camera.panBy(delta, tx: &tx)
                if moved { syncLiveShapes() }
            case .restoreView(let view):
                camera.setView(view, tx: &tx)
                syncLiveShapes()
            case .fitGraph: fitGraph(tx: &tx)
            case .clickBackground(let point, let additive):
                let changed: Bool
                if let edge = hitTestEdge(point) { changed = selectEdge(edge, additive: additive) }
                else { changed = !additive && clearSelection() }
                if changed { changes.append(selectionChange()) }
            case .moveBegin(let origins, let delta), .moveUpdate(let origins, let delta):
                let stage: ChangePhase
                if case .moveBegin = effect { stage = .begin } else { stage = .update }
                dragLiveOffset.set(delta)
                syncEdgesShape()
                if stage == .update && allowLiveOnlyMove { tx.liveOnly() } else { tx.instant() }
                changes.append(.moveNodes(phase: stage, moves: Self.moves(origins, delta)))
            case .moveCommit(let origins, let delta):
                let moves = commitNodeMoves(origins, delta)
                tx.instant()
                if !moves.isEmpty { changes.append(.moveNodes(phase: .commit, moves: moves)) }
            case .moveCancel(let origins):
                dragLiveOffset.set(.zero)
                syncEdgesShape()
                tx.instant()
                changes.append(.moveNodes(phase: .cancel, moves: Self.moves(origins, .zero)))
            case .connect(let from, let to):
                if case .success(let request) = validateConnection(from, to), extraValidator(request),
                   case .success(let edge) = connect(request.from, request.to) {
                    tx.instant()
                    changes.append(.connect(edge: edge))
                }
            case .marqueeCommit(let rect, let additive):
                if selectInRect(rect, additive: additive) { changes.append(selectionChange()) }
                tx.instant()
            case .syncOverlay:
                syncOverlayShape()
                switch phase {
                case .connecting, .marquee: tx.liveOnly()
                default: break
                }
            }
        }
        return changes
    }

    func adjacentNodeId(_ current: GraphNodeId?, forward: Bool) -> GraphNodeId? {
        let count = nodes.count
        guard count > 0 else { return nil }
        guard let index = current.flatMap({ nodeIndices[$0] }) else { return forward ? nodes.first?.id : nodes.last?.id }
        let next = forward ? index + 1 : index + count - 1
        return nodes[next % count].id
    }
}
#endif
