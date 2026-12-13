#if !RuneKitCoreOnly || RuneKitNodeGraph
import Rune

/// Mutable graph model and camera. A node's position is local to its parent.
/// During a drag, effective positions include the transient displacement,
/// while stored positions remain unchanged until commit.
public struct NodeGraphState: Sendable {
    public internal(set) var nodes: [GraphNode] = []
    public private(set) var edges: [GraphEdge] = []
    public internal(set) var selectedNodes: Set<GraphNodeId> = []
    public internal(set) var selectedEdges: Set<GraphEdgeId> = []
    public internal(set) var hoveredEdge: GraphEdgeId?
    public var camera = ZoomPan.unbounded()
    public internal(set) var phase = NodeGraphPhase.idle
    public private(set) var snapGrid: Float?
    public private(set) var connectionRules = ConnectionRules()
    public private(set) var edgeHitTolerance = NodeGraphDefaults.edgeHitTolerance
    public private(set) var portSnapRadius = NodeGraphDefaults.portSnapRadius

    private(set) var nodeIndices: [GraphNodeId: Int] = [:]
    private var nextEdgeSequence: UInt64 = 1
    let dragLiveOffset = Live<Vec2>(.zero)
    let gridShape = LiveShape()
    let edgesShape = LiveShape()
    let overlayShape = LiveShape()
    let appearance = NodeGraphAppearance()

    public init() {}

    public mutating func setSnapGrid(_ spacing: Float?) {
        snapGrid = spacing.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
    }
    public func withSnapGrid(_ spacing: Float) -> Self {
        var copy = self
        copy.setSnapGrid(spacing)
        return copy
    }
    public mutating func setAllowCycles(_ allow: Bool) { connectionRules.allowCycles = allow }
    public func withAllowCycles(_ allow: Bool) -> Self {
        var copy = self
        copy.setAllowCycles(allow)
        return copy
    }
    public mutating func setAllowParallelEdges(_ allow: Bool) { connectionRules.allowParallelEdges = allow }
    public mutating func setEdgeHitTolerance(_ tolerance: Float) {
        if tolerance.isFinite && tolerance >= 0 { edgeHitTolerance = tolerance }
    }
    public mutating func setPortSnapRadius(_ radius: Float) {
        if radius.isFinite && radius >= 0 { portSnapRadius = radius }
    }

    public func node(_ id: GraphNodeId) -> GraphNode? { nodeIndices[id].map { nodes[$0] } }
    public func edge(_ id: GraphEdgeId) -> GraphEdge? { edges.first { $0.id == id } }
    public func isNodeSelected(_ id: GraphNodeId) -> Bool { selectedNodes.contains(id) }
    public func isEdgeSelected(_ id: GraphEdgeId) -> Bool { selectedEdges.contains(id) }

    /// Edit an existing node in place, retaining the identity referenced by wires and children.
    @discardableResult
    public mutating func updateNode(_ id: GraphNodeId, _ modify: (inout GraphNode) -> Void) -> Bool {
        guard let index = nodeIndices[id] else { return false }
        modify(&nodes[index])
        nodes[index].id = id
        syncLiveShapes()
        return true
    }

    public var scale: Float { camera.scale }
    public var viewportSnapshot: ViewportSnapshot { ViewportSnapshot(view: camera.view) }

    public mutating func restoreViewport(_ snapshot: ViewportSnapshot, tx: inout Tx) {
        camera.setView(snapshot.view, tx: &tx)
        syncLiveShapes()
    }

    public func screenToWorld(_ at: Vec2) -> Vec2 { camera.screenToWorld(at) }
    public func worldToScreen(_ at: Vec2) -> Vec2 { camera.worldToScreen(at) }

    public func worldPosition(_ id: GraphNodeId) -> Vec2? {
        guard let current = node(id) else { return nil }
        var position = current.position
        _ = hasAncestor(id) { parent in
            guard let group = node(parent) else { return true }
            position.x += group.position.x
            position.y += group.position.y
            return false
        }
        return position
    }

    /// Bound the walk so malformed or partly loaded parent links are safe.
    func hasAncestor(_ id: GraphNodeId, where predicate: (GraphNodeId) -> Bool) -> Bool {
        var current = id
        for _ in nodes.indices {
            guard let parent = node(current)?.parent else { break }
            if predicate(parent) { return true }
            current = parent
        }
        return false
    }

    private func activeDragDelta(_ id: GraphNodeId) -> Vec2? {
        guard case .draggingNodes(_, let origins, let delta, true) = phase else { return nil }
        func contains(_ id: GraphNodeId) -> Bool { origins.contains { $0.id == id } }
        return contains(id) || hasAncestor(id, where: contains) ? delta : nil
    }

    func isNodeActivelyDragged(_ id: GraphNodeId) -> Bool { activeDragDelta(id) != nil }

    public func effectiveWorldPosition(_ id: GraphNodeId) -> Vec2? {
        guard var position = worldPosition(id) else { return nil }
        if let delta = activeDragDelta(id) {
            position.x += delta.x
            position.y += delta.y
        }
        return position
    }

    func resolvePort(_ endpoint: PortEndpoint) -> (point: Vec2, side: PortSide)? {
        guard let node = node(endpoint.node), let port = node.findPort(endpoint.port),
              let origin = effectiveWorldPosition(endpoint.node),
              let anchor = portLocalAnchor(node, endpoint.port) else { return nil }
        return (Vec2(origin.x + anchor.x, origin.y + anchor.y), port.side)
    }

    public func portWorldPosition(_ endpoint: PortEndpoint) -> Vec2? { resolvePort(endpoint)?.point }

    public func graphBounds() -> [Float]? { bounds(of: nodes.lazy.map(\.id)) }
    public func selectionBounds() -> [Float]? { bounds(of: selectedNodes) }

    private func bounds(of ids: some Sequence<GraphNodeId>) -> [Float]? {
        var lo = Vec2(.infinity, .infinity)
        var hi = Vec2(-.infinity, -.infinity)
        var any = false
        for id in ids {
            guard let node = node(id), let p = effectiveWorldPosition(id) else { continue }
            any = true
            lo.x = min(lo.x, p.x)
            lo.y = min(lo.y, p.y)
            hi.x = max(hi.x, p.x + node.size.x)
            hi.y = max(hi.y, p.y + node.size.y)
        }
        return any ? [lo.x, lo.y, max(1, hi.x - lo.x), max(1, hi.y - lo.y)] : nil
    }

    public func visibleWorldRect(_ viewport: Vec2, overscan: Float) -> [Float] {
        let a = screenToWorld(.zero)
        let b = screenToWorld(viewport)
        let pad = overscan.isFinite ? max(0, overscan) : 0
        return [min(a.x, b.x) - pad, min(a.y, b.y) - pad, abs(a.x - b.x) + 2 * pad, abs(a.y - b.y) + 2 * pad]
    }

    func intersects(_ node: GraphNode, _ worldRect: [Float]) -> Bool {
        guard worldRect.count == 4, let p = effectiveWorldPosition(node.id) else { return false }
        return p.x <= worldRect[0] + worldRect[2] && p.x + node.size.x >= worldRect[0] &&
            p.y <= worldRect[1] + worldRect[3] && p.y + node.size.y >= worldRect[1]
    }

    public func visibleNodeIds(_ viewport: Vec2, overscan: Float) -> [GraphNodeId] {
        let visible = visibleWorldRect(viewport, overscan: overscan)
        return nodes.compactMap { intersects($0, visible) ? $0.id : nil }
    }

    public mutating func fitGraph(tx: inout Tx) {
        if let bounds = graphBounds() { camera.fitRect(bounds, tx: &tx) }
        else { camera.setView(.held(scale: 1, pan: .zero), tx: &tx) }
        syncLiveShapes()
    }

    public mutating func fitSelection(tx: inout Tx) {
        guard let bounds = selectionBounds() else {
            fitGraph(tx: &tx)
            return
        }
        camera.fitRect(bounds, tx: &tx)
        syncLiveShapes()
    }

    @discardableResult
    public func measureViewport(
        _ viewport: Vec2, padding: Float = 0, minScale: Float = ZoomPan.defaultMinScale,
        maxScale: Float = ZoomPan.defaultMaxScale
    ) -> (scale: Float, origin: Vec2) {
        camera.measure(ZoomPanGeom(viewport: viewport, padding: max(0, padding), minScale: minScale,
                                   maxScale: maxScale, grows: false, bounds: .unbounded))
    }

    public mutating func addNode(_ node: GraphNode) {
        if let index = nodeIndices[node.id] {
            nodes[index] = node
        } else {
            nodeIndices[node.id] = nodes.count
            nodes.append(node)
        }
        syncLiveShapes()
    }

    @discardableResult
    public mutating func moveNode(_ id: GraphNodeId, to position: Vec2, snap: Bool = false) -> NodeMove? {
        guard let index = nodeIndices[id] else { return nil }
        let from = nodes[index].position
        let target = sanitizedGraphPoint(position)
        let to = snap ? snapPoint(target, spacing: snapGrid) : target
        guard from != to else { return nil }
        nodes[index].position = to
        syncLiveShapes()
        return NodeMove(id: id, from: from, to: to)
    }

    @discardableResult
    public mutating func removeNode(_ id: GraphNodeId) -> (node: GraphNode, removedEdges: [GraphEdgeId])? {
        guard let index = nodeIndices.removeValue(forKey: id) else { return nil }
        let removed = nodes.remove(at: index)
        selectedNodes.remove(id)
        var incident: [GraphEdgeId] = []
        edges.removeAll { edge in
            guard edge.from.node == id || edge.to.node == id else { return false }
            incident.append(edge.id)
            selectedEdges.remove(edge.id)
            if hoveredEdge == edge.id { hoveredEdge = nil }
            return true
        }
        for i in nodes.indices {
            if i >= index { nodeIndices[nodes[i].id] = i }
            // Promote children into the removed node's parent space.
            if nodes[i].parent == id {
                nodes[i].position.x += removed.position.x
                nodes[i].position.y += removed.position.y
                nodes[i].parent = removed.parent
            }
        }
        syncLiveShapes()
        return (removed, incident)
    }

    @discardableResult
    public mutating func removeNodes(_ ids: [GraphNodeId]) -> (nodes: [GraphNodeId], edges: [GraphEdgeId]) {
        var removed: [GraphNodeId] = []
        var incident: [GraphEdgeId] = []
        for id in ids {
            if let result = removeNode(id) {
                removed.append(id)
                incident.append(contentsOf: result.removedEdges)
            }
        }
        return (removed, incident)
    }

    public mutating func addEdge(_ edge: GraphEdge) {
        if let index = edges.firstIndex(where: { $0.id == edge.id }) {
            edges[index] = edge
        } else {
            edges.append(edge)
        }
        syncLiveShapes()
    }

    public func validateConnection(
        _ a: PortEndpoint, _ b: PortEndpoint
    ) -> Result<ConnectionRequest, ConnectionError> {
        RuneKit.validateConnection(nodes: nodes, edges: edges, a, b, rules: connectionRules)
    }

    public func wouldCreateCycle(from: GraphNodeId, to: GraphNodeId) -> Bool {
        RuneKit.wouldCreateCycle(edges, from: from, to: to)
    }
    public func hasCycle() -> Bool { RuneKit.hasCycle(nodes, edges) }

    @discardableResult
    public mutating func connect(_ a: PortEndpoint, _ b: PortEndpoint) -> Result<GraphEdge, ConnectionError> {
        let request: ConnectionRequest
        switch validateConnection(a, b) {
        case .success(let value): request = value
        case .failure(let error): return .failure(error)
        }
        let id = allocateEdgeID()
        let tone = node(request.from.node)?.findPort(request.from.port)?.tone ?? .neutral
        let edge = GraphEdge(id, from: request.from, to: request.to).tone(tone)
        edges.append(edge)
        syncLiveShapes()
        return .success(edge)
    }

    @discardableResult
    public mutating func removeEdge(_ id: GraphEdgeId) -> GraphEdge? {
        guard let index = edges.firstIndex(where: { $0.id == id }) else { return nil }
        let removed = edges.remove(at: index)
        selectedEdges.remove(id)
        if hoveredEdge == id { hoveredEdge = nil }
        syncLiveShapes()
        return removed
    }

    @discardableResult
    public mutating func removeEdges(_ ids: [GraphEdgeId]) -> [GraphEdgeId] {
        ids.filter { removeEdge($0) != nil }
    }

    @discardableResult
    public mutating func deleteSelection() -> [NodeGraphChange] {
        var changes: [NodeGraphChange] = []
        if !selectedNodes.isEmpty {
            let removed = removeNodes(selectedNodes.sorted())
            if !removed.nodes.isEmpty {
                changes.append(.removeNodes(ids: removed.nodes, removedEdges: removed.edges))
            }
        }
        let remaining = removeEdges(selectedEdges.sorted())
        if !remaining.isEmpty { changes.append(.removeEdges(ids: remaining)) }
        if !changes.isEmpty { changes.append(selectionChange()) }
        return changes
    }

    private mutating func allocateEdgeID() -> GraphEdgeId {
        while true {
            let id = GraphEdgeId("e-\(nextEdgeSequence)")
            nextEdgeSequence = max(1, nextEdgeSequence &+ 1)
            if !edges.contains(where: { $0.id == id }) { return id }
        }
    }
}
#endif
