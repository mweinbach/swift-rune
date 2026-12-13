import RuneMotion

extension Runtime {
    /// Press, hover and scroll can reach an entering control on its first
    /// sample, before it has any ink. Pixel picking and accessibility continue
    /// to read the actual presented opacity from the same geometry.
    @inline(__always)
    func acceptsPointer(_ index: Int, geometry: HitGeometry, at point: Vec2?) -> Bool {
        !geometry.isExiting && (geometry.opacity > 0.001 || hasInputOpacity(index, at: point))
    }

    // Only transparent candidates containing the pointer need the alternative
    // opacity from paint/build.rs. Keep it off the common paint and hit paths.
    private func hasInputOpacity(_ index: Int, at point: Vec2?) -> Bool {
        var cursor: Int? = index
        var alpha: Float = 1
        var needsGroupBounds = false
        var overridden = false
        while let i = cursor {
            guard flatNodes.indices.contains(i) else { return false }
            let node = flatNodes[i]
            let el = node.el
            guard !node.isHidden, !node.authoredInert,
                  el.anchor == nil || anchorPaintOrder.targets[node.nodeId] != nil else { return false }
            if needsGroupBounds, el.opensHoverScope, let point {
                guard let group = hitGeometryByPath[node.path], group.contains(point) else { return false }
                needsGroupBounds = false
            }
            let id = node.nodeId
            let pose = scene.presented(id)
            guard pose?.isExiting != true else { return false }
            var own = pose?.opacity ?? el.opacity
            if pose?.phase == .entering,
               scene.store.isMoving(id, Props.PRESENCE) || scene.store.isMoving(id, Props.PRESENCE_OPACITY) {
                own = scene.get(id, Props.OPACITY) ?? el.opacity
                overridden = true
            }
            for binding in el.liveBindings where binding.target == .opacity {
                let lane = NodeId.hash("live:\(node.path):\(binding.target)")
                own = liveStore.get(lane, Props.OPACITY) ?? own
            }
            if let group = el.groupOpacity {
                let rest = scene.get(id, Props.GROUP_REST) ?? group.rest
                own *= group.hovered.clamped(to: 0...1)
                if rest < group.hovered {
                    needsGroupBounds = true
                    overridden = true
                }
            }
            if loopRuntime.tracks[id] != nil {
                own *= sampleLoopPresentation(id: id, nodeSize: node.targetRect.size, wallNow: currentTime)?.opacity ?? 1
            }
            if el.stickyConfig?.reveal != nil || node.parentIndex.map({ flatNodes[$0].el.stickyConfig?.fade != nil }) == true {
                own *= stickyChildOpacity(node: node, store: scene.store, pose: { scene.presented($0) })
            }
            alpha = (alpha * own).clamped(to: 0...1)
            guard alpha > 0.001 else { return false }
            cursor = node.parentIndex
        }
        return overridden
    }
}
