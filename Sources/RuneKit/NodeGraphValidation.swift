#if !RuneKitCoreOnly || RuneKitNodeGraph
public enum ConnectionError: Error, Hashable, CustomStringConvertible {
    case missingNode(GraphNodeId)
    case missingPort(PortEndpoint)
    case selfLoop
    case sameDirection(PortDirection)
    case typeMismatch(from: String, to: String)
    case duplicateEdge
    case portFull(endpoint: PortEndpoint, limit: Int)
    case wouldCreateCycle
    case rejected

    public var description: String {
        switch self {
        case .missingNode(let id): "node `\(id)` does not exist"
        case .missingPort(let ep): "port `\(ep.node).\(ep.port)` does not exist"
        case .selfLoop: "cannot connect a node to itself"
        case .sameDirection(.input): "cannot connect input to input"
        case .sameDirection(.output): "cannot connect output to output"
        case .typeMismatch(let from, let to): "incompatible port types `\(from)` and `\(to)`"
        case .duplicateEdge: "connection already exists"
        case .portFull(let ep, let limit): "port `\(ep.node).\(ep.port)` reached limit of \(limit)"
        case .wouldCreateCycle: "connection would create a cycle"
        case .rejected: "connection rejected by validator"
        }
    }
}

public struct ConnectionRules: Sendable, Equatable {
    public var allowCycles: Bool
    public var allowParallelEdges: Bool

    public init(allowCycles: Bool = false, allowParallelEdges: Bool = false) {
        self.allowCycles = allowCycles
        self.allowParallelEdges = allowParallelEdges
    }
}

public func connectionCount(_ edges: [GraphEdge], _ endpoint: PortEndpoint) -> Int {
    edges.count { $0.from == endpoint || $0.to == endpoint }
}

/// Adding an edge from A to B creates a cycle if B already reaches A.
/// The iterative search terminates even when the input contains a cycle.
public func wouldCreateCycle(_ edges: [GraphEdge], from: GraphNodeId, to: GraphNodeId) -> Bool {
    if from == to { return true }
    var outgoing: [GraphNodeId: [GraphNodeId]] = [:]
    for edge in edges { outgoing[edge.from.node, default: []].append(edge.to.node) }
    var pending = [to]
    var visited = Set<GraphNodeId>()
    while let node = pending.popLast() {
        guard visited.insert(node).inserted else { continue }
        for next in outgoing[node] ?? [] {
            if next == from { return true }
            if !visited.contains(next) { pending.append(next) }
        }
    }
    return false
}

/// Include dangling endpoints so cycles in partially loaded graphs remain visible.
public func hasCycle(_ nodes: [GraphNode], _ edges: [GraphEdge]) -> Bool {
    guard !edges.isEmpty else { return false }
    var degree: [GraphNodeId: Int] = [:]
    var outgoing: [GraphNodeId: [GraphNodeId]] = [:]
    for node in nodes { degree[node.id] = 0 }
    for edge in edges {
        if edge.from.node == edge.to.node { return true }
        if degree[edge.from.node] == nil { degree[edge.from.node] = 0 }
        degree[edge.to.node, default: 0] += 1
        outgoing[edge.from.node, default: []].append(edge.to.node)
    }
    var ready = degree.compactMap { id, incoming in incoming == 0 ? id : nil }
    var visited = 0
    while let node = ready.popLast() {
        visited += 1
        for next in outgoing[node] ?? [] {
            degree[next, default: 0] -= 1
            if degree[next] == 0 { ready.append(next) }
        }
    }
    return visited < degree.count
}

/// Either port can begin a wire. Successful requests always point from
/// output to input, independent of drag direction.
public func validateConnection(
    nodes: [GraphNode], edges: [GraphEdge], _ a: PortEndpoint, _ b: PortEndpoint,
    rules: ConnectionRules = .init()
) -> Result<ConnectionRequest, ConnectionError> {
    guard let nodeA = nodes.first(where: { $0.id == a.node }) else { return .failure(.missingNode(a.node)) }
    guard let portA = nodeA.findPort(a.port) else { return .failure(.missingPort(a)) }
    guard let nodeB = nodes.first(where: { $0.id == b.node }) else { return .failure(.missingNode(b.node)) }
    guard let portB = nodeB.findPort(b.port) else { return .failure(.missingPort(b)) }
    guard a.node != b.node else { return .failure(.selfLoop) }
    guard portA.direction != portB.direction else { return .failure(.sameDirection(portA.direction)) }
    let (from, output, to, input) = portA.direction == .output ? (a, portA, b, portB) : (b, portB, a, portA)
    if let ft = output.dataType, let tt = input.dataType, ft != tt {
        return .failure(.typeMismatch(from: ft, to: tt))
    }
    if !rules.allowParallelEdges, edges.contains(where: { $0.from == from && $0.to == to }) {
        return .failure(.duplicateEdge)
    }
    if let limit = output.maxConnections, connectionCount(edges, from) >= limit {
        return .failure(.portFull(endpoint: from, limit: limit))
    }
    if let limit = input.maxConnections, connectionCount(edges, to) >= limit {
        return .failure(.portFull(endpoint: to, limit: limit))
    }
    if !rules.allowCycles, wouldCreateCycle(edges, from: from.node, to: to.node) {
        return .failure(.wouldCreateCycle)
    }
    return .success(ConnectionRequest(from: from, to: to))
}
#endif
