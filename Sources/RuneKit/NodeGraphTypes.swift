#if !RuneKitCoreOnly || RuneKitNodeGraph
import Rune

public enum NodeGraphDefaults {
    public static let nodeSize = Vec2(196, 96)
    public static let portRadius: Float = 5
    public static let edgeHitTolerance: Float = 8
    public static let portSnapRadius: Float = 22
    public static let gridSpacing: Float = 24
    public static let nudgeStep: Float = 16
    public static let coarseNudgeMultiplier: Float = 4
}

/// An identifier whose domain prevents accidental node, port and edge swaps.
public struct NodeGraphID<Domain>: RawRepresentable, Sendable, Hashable, Comparable,
                                   ExpressibleByStringLiteral, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(_ id: String) { rawValue = id }
    public init(stringLiteral value: String) { rawValue = value }
    public var description: String { rawValue }

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

public typealias GraphNodeId = NodeGraphID<GraphNode>
public typealias GraphPortId = NodeGraphID<PortSpec>
public typealias GraphEdgeId = NodeGraphID<GraphEdge>

public enum PortDirection: Sendable, Hashable { case input, output }

public enum PortSide: Sendable, Hashable {
    case left, right, top, bottom

    public var outwardNormal: Vec2 {
        switch self {
        case .left: Vec2(-1, 0)
        case .right: Vec2(1, 0)
        case .top: Vec2(0, -1)
        case .bottom: Vec2(0, 1)
        }
    }
}

public enum PortTone: Sendable, Hashable {
    case neutral, accent, success, warning, danger, info
}

public struct PortSpec: Sendable, Equatable {
    public var id: GraphPortId
    public var label: String
    public var direction: PortDirection
    public var side: PortSide
    public var dataType: String?
    public var maxConnections: Int?
    public var offset: Float?
    public var tone: PortTone

    public static func input(_ id: GraphPortId, _ label: String) -> Self {
        Self(id: id, label: label, direction: .input, side: .left, tone: .neutral)
    }

    public static func output(_ id: GraphPortId, _ label: String) -> Self {
        Self(id: id, label: label, direction: .output, side: .right, tone: .accent)
    }

    public func side(_ value: PortSide) -> Self { var copy = self; copy.side = value; return copy }
    public func dataType(_ type: String) -> Self {
        var copy = self
        copy.dataType = type.isEmpty ? nil : type
        return copy
    }
    public func maxConnections(_ limit: Int) -> Self {
        var copy = self
        copy.maxConnections = max(0, limit)
        return copy
    }
    public func offset(_ fraction: Float) -> Self {
        var copy = self
        if fraction.isFinite { copy.offset = min(1, max(0, fraction)) }
        return copy
    }
    public func tone(_ value: PortTone) -> Self { var copy = self; copy.tone = value; return copy }
}

public struct PortEndpoint: Sendable, Hashable, Comparable {
    public var node: GraphNodeId
    public var port: GraphPortId

    public init(_ node: GraphNodeId, _ port: GraphPortId) {
        self.node = node
        self.port = port
    }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.node == rhs.node ? lhs.port < rhs.port : lhs.node < rhs.node
    }
}

func sanitizedGraphPoint(_ p: Vec2) -> Vec2 {
    Vec2(p.x.isFinite ? p.x + 0 : 0, p.y.isFinite ? p.y + 0 : 0)
}

/// Positions are local to the parent group, or in world coordinates at the root.
public struct GraphNode: Sendable, Equatable {
    public var id: GraphNodeId
    public var title: String
    public var subtitle: String?
    public var position: Vec2
    public var size = NodeGraphDefaults.nodeSize
    public var parent: GraphNodeId?
    public var ports: [PortSpec] = []
    public var draggable = true
    public var selectable = true
    public var tone = PortTone.neutral

    public init(_ id: GraphNodeId, _ title: String, _ position: Vec2) {
        self.id = id
        self.title = title
        self.position = sanitizedGraphPoint(position)
    }

    public func subtitle(_ value: String) -> Self {
        var copy = self
        copy.subtitle = value.isEmpty ? nil : value
        return copy
    }
    public func size(_ width: Float, _ height: Float) -> Self {
        let fallback = NodeGraphDefaults.nodeSize
        var copy = self
        copy.size = Vec2(width.isFinite ? max(24, width) : fallback.x, height.isFinite ? max(24, height) : fallback.y)
        return copy
    }
    public func parent(_ id: GraphNodeId) -> Self { var copy = self; copy.parent = id; return copy }

    public func port(_ spec: PortSpec) -> Self { ports([spec]) }

    public func ports(_ values: some Sequence<PortSpec>) -> Self {
        var copy = self
        for item in values {
            if let index = copy.ports.firstIndex(where: { $0.id == item.id }) {
                copy.ports[index] = item
            } else {
                copy.ports.append(item)
            }
        }
        return copy
    }

    public func draggable(_ value: Bool) -> Self { var copy = self; copy.draggable = value; return copy }
    public func selectable(_ value: Bool) -> Self { var copy = self; copy.selectable = value; return copy }
    public func tone(_ value: PortTone) -> Self { var copy = self; copy.tone = value; return copy }
    public func findPort(_ id: GraphPortId) -> PortSpec? { ports.first { $0.id == id } }
}

public enum EdgeStyle: Sendable, Hashable { case bezier, straight, step }

public struct GraphEdge: Sendable, Equatable {
    public var id: GraphEdgeId
    public var from: PortEndpoint
    public var to: PortEndpoint
    public var style = EdgeStyle.bezier
    public var label: String?
    public var tone = PortTone.neutral
    public var color: Color?
    public var selectable = true

    public init(_ id: GraphEdgeId, from: PortEndpoint, to: PortEndpoint) {
        self.id = id
        self.from = from
        self.to = to
    }

    public func style(_ value: EdgeStyle) -> Self { var copy = self; copy.style = value; return copy }
    public func label(_ text: String) -> Self {
        var copy = self
        copy.label = text.isEmpty ? nil : text
        return copy
    }
    public func tone(_ value: PortTone) -> Self { var copy = self; copy.tone = value; return copy }
    public func color(_ value: Color) -> Self { var copy = self; copy.color = value; return copy }
    public func selectable(_ value: Bool) -> Self { var copy = self; copy.selectable = value; return copy }
}

public enum GridStyle: Sendable, Equatable {
    case none
    case dots(spacing: Float)
    case lines(spacing: Float)

    public static let standard = Self.dots(spacing: NodeGraphDefaults.gridSpacing)
}

public struct ConnectionRequest: Sendable, Hashable {
    public var from: PortEndpoint
    public var to: PortEndpoint

    public init(from: PortEndpoint, to: PortEndpoint) {
        self.from = from
        self.to = to
    }
}

public enum ChangePhase: Sendable, Hashable { case begin, update, commit, cancel }

public struct NodeMove: Sendable, Equatable {
    public var id: GraphNodeId
    public var from: Vec2
    public var to: Vec2

    public init(id: GraphNodeId, from: Vec2, to: Vec2) {
        self.id = id
        self.from = from
        self.to = to
    }
}

public enum NodeGraphChange: Sendable, Equatable {
    case moveNodes(phase: ChangePhase, moves: [NodeMove])
    case connect(edge: GraphEdge)
    case removeNodes(ids: [GraphNodeId], removedEdges: [GraphEdgeId])
    case removeEdges(ids: [GraphEdgeId])
    case selectionChanged(nodes: [GraphNodeId], edges: [GraphEdgeId])
}

public struct NodeRenderCtx: Sendable, Equatable {
    public let selected: Bool
    public let dragging: Bool
    public let readOnly: Bool
    public let scale: Float

    public init(selected: Bool, dragging: Bool, readOnly: Bool, scale: Float) {
        self.selected = selected
        self.dragging = dragging
        self.readOnly = readOnly
        self.scale = scale
    }
}

public struct ViewportSnapshot: Sendable, Equatable {
    public let view: ZoomPanView
    public init(view: ZoomPanView) { self.view = view }
}
#endif
