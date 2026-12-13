import RuneMotion

extension El {
    /// Size and position a pinned child vertically against a descendant in
    /// its parent's subtree. The match uses the same layout pass.
    public consuming func spanYOf(_ key: String) -> Self {
        var copy = self
        copy.ensureCold().spanYOfKey = key
        return copy
    }

    /// Keep rounded mask edges stationary on the nearest viewport's scrolling
    /// axes while the enclosed rows move.
    public consuming func clipInScroll(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.ensureCold().clipInScrollEnabled = enabled
        return copy
    }
}

extension Runtime {
    /// Placement and live reflow must agree about the first match. A
    /// span can refer to a later cousin, but never to its own descendants.
    static func verticalSpanTarget(_ i: Int, nodes: [FlatNode]) -> (parent: Int, target: Int, end: Int)? {
        guard let parent = nodes[i].parentIndex,
              let key = nodes[i].el._cold?.spanYOfKey, !nodes[i].isHidden else { return nil }
        var end = i + 1
        while end < nodes.count, let p = nodes[end].parentIndex, p >= i { end += 1 }
        var candidate = parent + 1
        while candidate < nodes.count, let p = nodes[candidate].parentIndex, p >= parent {
            if candidate == i {
                candidate = end
                continue
            }
            if matchesAuthoredKey(nodes[candidate].key, key) { return (parent, candidate, end) }
            candidate += 1
        }
        return nil
    }

    func placeVerticalSpans(_ indices: [Int], nodes: inout [FlatNode], specs: inout [NodeSpec]) {
        for i in indices {
            guard let (parent, candidate, end) = Self.verticalSpanTarget(i, nodes: nodes) else { continue }

            let matched = nodes[candidate].targetRect
            let original = nodes[i].targetRect
            let dy = matched.y - original.y
            let height = max(0, matched.height)
            let local = nodes[i].localRect
            nodes[i].localRect = .fromXYWH(local.x, matched.y - nodes[parent].targetRect.y, local.width, height)
            nodes[i].localSize.y = height
            let zoom = nodes[parent].inheritedScale
            for j in i..<end {
                func place(_ rect: MotionRect, scale: Float = 1) -> MotionRect {
                    .fromXYWH(rect.x, rect.y + dy * scale, rect.width, j == i ? height * scale : rect.height)
                }
                let target = place(nodes[j].targetRect)
                let unscrolled = place(nodes[j].unscrolledRect)
                let natural = place(nodes[j].committedLayoutTarget)
                let zoomed = place(nodes[j].zoomedTargetRect, scale: zoom)
                nodes[j].place(target: target, unscrolled: unscrolled, committed: natural,
                               zoomed: zoomed, bounds: FlatNodeProjection.bounds(target))
                specs[j].rect = target
            }
        }
    }

    /// The viewport is read from this paint pass. In particular a nested
    /// scroll keeps the inner axes and cannot reach outside an anchored overlay.
    func stationaryScrollMask(
        _ mask: SIMD4<Float>, node: FlatNode, scale: Float, snapDisabled: Bool,
        bounds: (FlatNode) -> MotionRect?
    ) -> SIMD4<Float> {
        guard node.el._cold?.clipInScrollEnabled == true,
              let index = node.enclosingScrollIndex, flatNodes.indices.contains(index) else { return mask }
        var child = node
        while let parent = child.parentIndex {
            if child.el.anchor != nil { return mask }
            guard parent >= index, parent < child.index else { return mask }
            if parent == index { break }
            child = flatNodes[parent]
        }
        let viewport = flatNodes[index]
        guard let rect = bounds(viewport) else { return mask }
        let exact = snapDisabled || !viewport.el.isPixelSnapEnabled
        func pixel(_ value: Float) -> Float {
            (exact ? value : Snap.grid(value, scale: scale)) * scale
        }
        let axes = viewport.el.layout.scrollAxes
        var clamped = mask
        if axes.contains(.horizontal) {
            clamped.x = max(mask.x, pixel(rect.left))
            clamped.z = min(mask.z, pixel(rect.right))
        }
        if axes.contains(.vertical) {
            clamped.y = max(mask.y, pixel(rect.top))
            clamped.w = min(mask.w, pixel(rect.bottom))
        }
        return clamped
    }
}
