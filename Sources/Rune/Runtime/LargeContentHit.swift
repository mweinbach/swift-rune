import RuneMotion

extension Runtime {
    private func canShowLargeContent(_ i: Int) -> Bool {
        flatNodes.indices.contains(i) && !flatNodes[i].isHidden && !subtreeExiting(i) && hoverAllowed(i)
    }

    private func largeContentOwner(_ i: Int) -> LargeContentItem? {
        var current: Int? = i
        while let index = current, canShowLargeContent(index) {
            let node = flatNodes[index]
            if let spec = node.el.largeContentRef(), !spec.isEmpty {
                return LargeContentItem(nodeID: node.nodeId, path: node.path, key: node.key, spec: spec)
            }
            if node.el.isModal { break }
            current = node.ancestorIndex
        }
        return nil
    }

    private func obscuresLargeContent(_ node: FlatNode, geometry: HitGeometry) -> Bool {
        if geometry.hasVisualBlocker || geometry.isInteractiveBlocker { return true }
        let el = node.el
        if el.explicitHit || el.background.a > 0 || el.borderWidth > 0 || el.textContent != nil ||
            el.role == .textInput || el.hasPointerHandlers { return true }
        return el.attachedSystemMaterial != nil || el._cold?.nativeView != nil ||
            el.gradient != nil || el.runtimeExtra(RenderExtrasKey.radialGradient) != nil ||
            el.imagePayload != nil || el.pixelsPayload != nil || el.surfacePayload != nil ||
            !el.shapes.isEmpty || el._cold?.shapeBuilder != nil || el.iconPayload != nil
    }

    /// Resolves the deepest eligible item at logical view coordinates. A
    /// disabled control can be inspected but cannot be activated.
    public func largeContentAt(_ x: Float, _ y: Float) -> LargeContentItem? {
        guard x.isFinite, y.isFinite, x >= 0, y >= 0, x < viewport.x, y < viewport.y else { return nil }
        let point = Vec2(x, y)
        syncRetainedHitsForInput()
        guard blockingModal(at: point) == nil else { return nil }
        let paths = hasPaintOrder ? paintCandidates(at: point) : flatNodes.map(\.path)
        for path in paths.reversed() {
            guard let index = nodeByPath[path], canShowLargeContent(index),
                  let geom = hitGeometryByPath[path], !geom.isExiting, geom.opacity > 0.001,
                  geom.contains(point) else { continue }
            if let item = largeContentOwner(index) { return item }
            if obscuresLargeContent(flatNodes[index], geometry: geom) { return nil }
        }
        return nil
    }

    public func largeContentAt(_ point: Vec2) -> LargeContentItem? {
        largeContentAt(point.x, point.y)
    }

    func largeContentAtWindow(_ point: Vec2) -> LargeContentItem? {
        mapWindowPoint(point).flatMap { largeContentAt($0) }
    }

    /// Queue a touch press for the next frame. The delegate can end on a
    /// stale item, so look up its current identity and recheck modal fences.
    @discardableResult
    public func activateLargeContentItem(_ item: LargeContentItem, point: Vec2? = nil) -> Bool {
        activateLargeContentNode(item.nodeID, point: point)
    }

    @discardableResult
    func activateLargeContentNodeWindow(_ id: NodeId, point: Vec2) -> Bool {
        activateLargeContentNode(id, point: mapWindowPoint(point))
    }

    private func activateLargeContentNode(_ id: NodeId, point: Vec2?) -> Bool {
        guard let owner = nodeIndexById[id], canShowLargeContent(owner),
              flatNodes[owner].el.largeContentRef()?.isEmpty == false else { return false }
        var current: Int? = owner
        while let i = current, canShowLargeContent(i), !isNodeDisabled(i) {
            let node = flatNodes[i]
            if node.el.handlers.onClick != nil || node.el.handlers.onClickPress != nil {
                let sample: PointerEvent? = point.flatMap { p in
                    guard p.x.isFinite && p.y.isFinite else { return nil }
                    let hit = hitGeometryByPath[node.path]
                    let rect = hit?.rect ?? presentedRectByPath[node.path] ?? node.targetRect
                    let local = hit?.turn?.unturnPoint(p) ?? p
                    return PointerEvent(x: local.x - rect.x, y: local.y - rect.y,
                                        windowX: p.x, windowY: p.y, w: rect.width, h: rect.height, touch: true)
                }
                // Clear the pending touch before UIKit sends its matching end.
                cancelPointer(at: currentTime)
                pendingPressEvents.append(.largeContent(node.nodeId, node.path, sample))
                return true
            }
            if node.el.isModal { break }
            current = node.ancestorIndex
        }
        return false
    }
}
