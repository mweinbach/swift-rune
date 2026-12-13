import RuneMotion

/// Keep the last installed closure so an unmounted link can deliver its
/// final leave. Holding the closure separately avoids retaining a node.
final class HeldLinkHover<State> {
    typealias Callback = (inout State, String?, [Float]?, inout Tx) -> Void
    let path: String
    let nodeID: NodeId
    let index: Int
    let id: String
    var callback: Callback
    let rect: [Float]?

    init(path: String, nodeID: NodeId, index: Int, id: String, rect: [Float]?, callback: @escaping Callback) {
        self.path = path
        self.nodeID = nodeID
        self.index = index
        self.id = id
        self.rect = rect
        self.callback = callback
    }
}

struct LinkHoverChange<State> {
    var old: HeldLinkHover<State>?
    var new: HeldLinkHover<State>?
    var pressing: Bool
}

extension Runtime {
    /// The first authored hit in paint order, ignoring decorative fills and
    /// layers explicitly passing hover through to a lower sibling.
    func topHoverHit(at point: Vec2) -> (node: FlatNode, rect: MotionRect)? {
        guard let hit = hitTestDetailed(at: point, ignoreBlockers: true, hover: true, predicate: { node in
            self.admitsNodeHit(node) && !node.isHidden
        }) else { return nil }
        return (hit.node, hit.rect)
    }

    func hoverHit(at position: Vec2) -> (node: FlatNode, rect: MotionRect)? {
        hoverHit(at: position, knownTop: nil)
    }

    func hoverHit(at position: Vec2, knownTop: (node: FlatNode, rect: MotionRect)?) -> (node: FlatNode, rect: MotionRect)? {
        guard !pointerHasLeft else { return nil }
        let top = knownTop ?? topHoverHit(at: position)
        if let top, Self.hoverHitPredicate(top.node) || isLineWidgetChild(top.node) { return top }
        // Preserve a primary ancestor's hover beneath a secondary-only
        // child. A separate hit surface in front must still occlude it.
        guard let hit = hitTestDetailed(at: position, ignoreBlockers: true, hover: true, predicate: { node in
            Self.hoverHitPredicate(node) || self.isLineWidgetChild(node)
        }) else { return nil }
        if let top, !top.node.path.hasPrefix(hit.node.path + "/") && !hit.node.path.hasPrefix(top.node.path + "/") {
            return nil
        }
        return (hit.node, hit.rect)
    }

    /// A press can keep the existing hovered child, but cannot enter a
    /// sibling or a different link in that same child until release.
    func capturedHoverHit(at position: Vec2) -> (node: FlatNode, rect: MotionRect)? {
        capturedHoverHit(at: position, knownTop: nil)
    }

    func capturedHoverHit(at position: Vec2, knownTop: (node: FlatNode, rect: MotionRect)?) -> (node: FlatNode, rect: MotionRect)? {
        guard let hit = hoverHit(at: position, knownTop: knownTop) else { return nil }
        if let capture = hoverCapturedPath, hit.node.path != capture, hit.node.path != hoveredPath { return nil }
        return hit
    }

    func captureAllowsLink(_ path: String, index: Int) -> Bool {
        guard let capture = hoverCapturedPath, capture != path else { return true }
        return sync2921.linkHover?.path == path && sync2921.linkHover?.index == index
    }

    private func linkHoverTarget(at position: Vec2) -> HeldLinkHover<State>? {
        guard let path = hoveredPath, let index = currentNodeIndex(path),
              let handler = flatNodes[index].el.handlers.onLinkHover,
              !isTouchInput, currentPointerTelemetry.kind != .touch, !pressedByTouch, !pointerHasLeft,
              slice2State.touchFinger == nil, !divertsPointerInput,
              !isNodeDisabled(index), hoverLive(path) == index else { return nil }
        let node = flatNodes[index]
        guard !node.isHidden, !node.el.isSecure, node.el._cold?.hoverPassesBelow != true else { return nil }
        let old = sync2921.linkHover
        if hoverHold.held && !handCarries(index) {
            guard let old, old.path == path, old.nodeID == node.nodeId else { return nil }
            if node.el.hasEditLens {
                guard let item = fieldLink(node, at: position), item.index == old.index, item.link.id == old.id else { return nil }
            } else {
                guard node.el.textLinks.indices.contains(old.index), node.el.textLinks[old.index].id == old.id else { return nil }
            }
            old.callback = handler
            return old
        }
        let k: Int
        let id: String
        if node.el.hasEditLens {
            guard let item = fieldLink(node, at: position) else { return nil }
            k = item.index
            id = item.link.id
        } else {
            guard let hit = linkIndex(atPath: path, at: position), node.el.textLinks.indices.contains(hit) else { return nil }
            k = hit
            id = node.el.textLinks[hit].id
        }
        if let old, old.path == path, old.nodeID == node.nodeId, old.index == k, old.id == id {
            old.callback = handler
            return old
        }
        if !captureAllowsLink(path, index: k) { return nil }
        if hoverHold.held { return nil }
        return HeldLinkHover(path: path, nodeID: node.nodeId, index: k, id: id,
                             rect: drawnLinkRect(atPath: path, linkIndex: k, point: position), callback: handler)
    }

    /// Paint can move or replace a link under an unmoved pointer. Deliver
    /// such transitions with the other deferred paint observers.
    func updateLinkHover(at point: Vec2, at now: Double, fromPaint: Bool = false) {
        let old = sync2921.linkHover
        let next = linkHoverTarget(at: point)
        guard old !== next else { return }
        sync2921.linkHover = next
        let change = LinkHoverChange(old: old, new: next,
                                     pressing: primaryPointerHeld || secondaryPointerHeld || pressing())
        if fromPaint {
            sync2921.pendingLinkHovers.append(change)
            animSources |= AnimSource.live
        } else {
            dispatchPendingLinkHover(at: now)
            deliverLinkHover(change, at: now)
        }
    }

    func endLinkHover(at now: Double, touch: Bool = false) {
        dispatchPendingLinkHover(at: now)
        guard let old = sync2921.linkHover else { return }
        sync2921.linkHover = nil
        let down = !touch && (primaryPointerHeld || secondaryPointerHeld || pressing())
        deliverLinkHover(LinkHoverChange(old: old, new: nil, pressing: down), at: now)
    }

    func dispatchPendingLinkHover(at now: Double) {
        guard !sync2921.pendingLinkHovers.isEmpty else { return }
        let changes = sync2921.pendingLinkHovers
        sync2921.pendingLinkHovers = []
        asInputObserver {
            InputTime.withArrival(nil) {
                for change in changes { deliverLinkHover(change, at: now) }
            }
        }
    }

    private func deliverLinkHover(_ event: LinkHoverChange<State>, at now: Double) {
        func call(_ target: HeldLinkHover<State>, entering: Bool) {
            var tx = makeTx(at: now, sourcePath: target.path)
            tx.pressingValue = event.pressing
            tx.linkRectValue = entering ? target.rect : nil
            let traceTiming = beginInteraction("on_link_hover", 1, target.path)
            defer { endInteraction(traceTiming) }
            invokeInputHandler(&tx, element: target.path) { state, tx in target.callback(&state, entering ? target.id : nil, tx.linkRectValue, &tx) }
            applyTx(tx, at: now, markDirtyIfNotLiveOnly: !tx.liveOnlyRequested)
        }
        if let old = event.old, old.path != event.new?.path { call(old, entering: false) }
        if let next = event.new, let index = hoverLive(next.path), !isNodeDisabled(index),
           flatNodes[index].nodeId == next.nodeID {
            call(next, entering: true)
        }
    }
}
