#if !RuneKitCoreOnly || RuneKitNodeGraph
import Foundation
import Rune

public struct NodeOrigin: Sendable, Equatable {
    public var id: GraphNodeId
    public var position: Vec2

    public init(_ id: GraphNodeId, _ position: Vec2) {
        self.id = id
        self.position = position
    }
}

public enum NodeGraphPhase: Sendable, Equatable {
    case idle
    case panning(before: ZoomPanView, travel: Vec2, moved: Bool, downWorld: Vec2, additive: Bool)
    case draggingNodes(anchor: GraphNodeId, origins: [NodeOrigin], delta: Vec2, moved: Bool)
    case connecting(from: PortEndpoint, cursorWorld: Vec2, target: PortEndpoint?, valid: Bool)
    case keyboardConnecting(from: PortEndpoint)
    case marquee(startWorld: Vec2, currentWorld: Vec2, additive: Bool)

    public var isPanning: Bool {
        if case .panning(_, _, let moved, _, _) = self { return moved }
        return false
    }

    public var isDraggingNodes: Bool {
        if case .draggingNodes(_, _, _, let moved) = self { return moved }
        return false
    }

    public var connectingFrom: PortEndpoint? {
        switch self {
        case .connecting(let from, _, _, _), .keyboardConnecting(let from): from
        default: nil
        }
    }
}

public enum NodeGraphEvent: Sendable, Equatable {
    case bgDown(view: ZoomPanView, world: Vec2, marquee: Bool, additive: Bool)
    case bgMove(travel: Vec2, world: Vec2)
    case bgUp(clicks: Int)
    case bgCancel
    case nodeDown(anchor: GraphNodeId, origins: [NodeOrigin])
    case nodeMove(travelPx: Vec2, worldDelta: Vec2)
    case nodeUp
    case nodeCancel
    case portDragDown(from: PortEndpoint, world: Vec2)
    case portDragMove(world: Vec2, target: PortEndpoint?, valid: Bool)
    case portDragUp
    case portDragCancel
    case startKeyboardConnect(from: PortEndpoint)
    case cancelInteraction
}

public enum NodeGraphEffect: Sendable, Equatable {
    case pan(delta: Vec2, liveOnly: Bool)
    case restoreView(ZoomPanView)
    case fitGraph
    case clickBackground(world: Vec2, additive: Bool)
    case moveBegin(origins: [NodeOrigin], delta: Vec2)
    case moveUpdate(origins: [NodeOrigin], delta: Vec2)
    case moveCommit(origins: [NodeOrigin], delta: Vec2)
    case moveCancel(origins: [NodeOrigin])
    case connect(from: PortEndpoint, to: PortEndpoint)
    case marqueeCommit(worldRect: [Float], additive: Bool)
    case syncOverlay
}

/// Pure pointer and keyboard interaction reducer. Moves below the threshold
/// stay pending. A drag's first update can mount new live bindings, while
/// subsequent samples only update their values.
public func stepPhase(_ phase: inout NodeGraphPhase, _ event: NodeGraphEvent) -> [NodeGraphEffect] {
    switch (phase, event) {
    case (_, .bgDown(_, let world, true, let additive)):
        phase = .marquee(startWorld: world, currentWorld: world, additive: additive)
        return [.syncOverlay]
    case (_, .bgDown(let view, let world, false, let additive)):
        phase = .panning(before: view, travel: .zero, moved: false, downWorld: world, additive: additive)
        return []
    case (.panning(let view, let prior, let moved, let down, let additive), .bgMove(let travel, _)):
        let delta = Vec2(travel.x - prior.x, travel.y - prior.y)
        guard delta != .zero, moved || hypotf(travel.x, travel.y) >= zoomPanDragThreshold else { return [] }
        phase = .panning(before: view, travel: travel, moved: true, downWorld: down, additive: additive)
        return [.pan(delta: delta, liveOnly: moved)]
    case (.marquee(let start, _, let additive), .bgMove(_, let world)):
        phase = .marquee(startWorld: start, currentWorld: world, additive: additive)
        return [.syncOverlay]
    case (.panning(_, _, let moved, let world, let additive), .bgUp(let clicks)):
        phase = .idle
        if moved { return [] }
        return clicks == 2 ? [.fitGraph] : [.clickBackground(world: world, additive: additive)]
    case (.marquee(let start, let end, let additive), .bgUp):
        phase = .idle
        return [.marqueeCommit(worldRect: normalizeRect(start, end), additive: additive), .syncOverlay]
    case (.panning(let before, _, let moved, _, _), .bgCancel),
         (.panning(let before, _, let moved, _, _), .cancelInteraction):
        phase = .idle
        return moved ? [.restoreView(before)] : []
    case (.marquee, .bgCancel), (.marquee, .cancelInteraction):
        phase = .idle
        return [.syncOverlay]
    case (_, .nodeDown(let anchor, let origins)):
        phase = .draggingNodes(anchor: anchor, origins: origins, delta: .zero, moved: false)
        return []
    case (.draggingNodes(let anchor, let origins, let prior, let moved), .nodeMove(let travel, let delta)):
        guard moved ? delta != prior : hypotf(travel.x, travel.y) >= zoomPanDragThreshold else { return [] }
        phase = .draggingNodes(anchor: anchor, origins: origins, delta: delta, moved: true)
        return moved ? [.moveUpdate(origins: origins, delta: delta)] : [.moveBegin(origins: origins, delta: delta)]
    case (.draggingNodes(_, let origins, let delta, let moved), .nodeUp):
        phase = .idle
        return moved ? [.moveCommit(origins: origins, delta: delta)] : []
    case (.draggingNodes(_, let origins, _, let moved), .nodeCancel),
         (.draggingNodes(_, let origins, _, let moved), .cancelInteraction):
        phase = .idle
        return moved ? [.moveCancel(origins: origins)] : []
    case (_, .portDragDown(let from, let world)):
        phase = .connecting(from: from, cursorWorld: world, target: nil, valid: false)
        return [.syncOverlay]
    case (.connecting(let from, _, _, _), .portDragMove(let world, let target, let valid)):
        phase = .connecting(from: from, cursorWorld: world, target: target, valid: valid)
        return [.syncOverlay]
    case (.connecting(let from, _, .some(let to), true), .portDragUp):
        phase = .idle
        return [.connect(from: from, to: to), .syncOverlay]
    case (.connecting, .portDragUp), (.connecting, .portDragCancel), (.connecting, .cancelInteraction),
         (.keyboardConnecting, .cancelInteraction):
        phase = .idle
        return [.syncOverlay]
    case (_, .startKeyboardConnect(let from)):
        phase = .keyboardConnecting(from: from)
        return [.syncOverlay]
    default: return []
    }
}

public enum NodeGraphKeyAction: Sendable, Hashable {
    case zoom(ZoomPanKeyAction)
    case deleteSelection
    case selectAll
    case escape
    case nudge(dx: Int8, dy: Int8, coarse: Bool)
    case cycleNode(forward: Bool)
}

public func decodeNodeGraphKey(_ event: KeyEvent) -> NodeGraphKeyAction? {
    if let zoom = decodeZoomPanKey(event) { return .zoom(zoom) }
    let mods = event.mods
    guard !mods.alt else { return nil }
    switch event.key {
    case .escape: return .escape
    case .command("a"): return .selectAll
    case .text(let value) where (mods.cmd || mods.ctrl) && (value == "a" || value == "A"): return .selectAll
    default: break
    }
    guard !mods.cmd, !mods.ctrl, !mods.logo else { return nil }
    switch event.key {
    case .delete, .backspace: return .deleteSelection
    case .arrowLeft: return .nudge(dx: -1, dy: 0, coarse: mods.shift)
    case .arrowRight: return .nudge(dx: 1, dy: 0, coarse: mods.shift)
    case .arrowUp: return .nudge(dx: 0, dy: -1, coarse: mods.shift)
    case .arrowDown: return .nudge(dx: 0, dy: 1, coarse: mods.shift)
    case .text("["): return .cycleNode(forward: false)
    case .text("]"): return .cycleNode(forward: true)
    default: return nil
    }
}
#endif
