import RuneMotion

extension Runtime {
    /// Cover counts only an active pin in the same scroll viewport that
    /// intersects this list on the other axis.
    internal func stickyCover(list: Int, viewportPath: String, horizontal: Bool) -> Vec2 {
        guard !layoutObservers.sticky.isEmpty, let s = nodeByPath[viewportPath] else { return .zero }
        let bounds = flatNodes[list].targetRect
        let low = horizontal ? bounds.top : bounds.left
        let high = horizontal ? bounds.bottom : bounds.right
        let viewport = laidOutRect(forIndex: s, in: flatNodes)
        var cover = Vec2.zero
        for i in layoutObservers.sticky {
            let node = flatNodes[i]
            guard !node.isHidden, !subtreeExiting(i),
                  (horizontal ? node.enclosingHScrollIndex : node.enclosingVScrollIndex) == s else { continue }
            let r = node.targetRect
            let a = horizontal ? r.top : r.left
            let b = horizontal ? r.bottom : r.right
            if high > low && b > a && (b <= low || a >= high) { continue }
            guard let edge = horizontal ? resolvedHorizontalSticky(of: node, in: flatNodes)
                                        : node.el.stickyConfig?.vertical else { continue }
            let shift = computeStickyShift(nodeIndex: i, parentStickyShift: .zero, nodes: flatNodes,
                rectOf: { self.laidOutRect(forIndex: $0.index, in: self.flatNodes) }).shift
            let rect = laidOutRect(forIndex: i, in: flatNodes)
            switch edge {
            case .top where shift.y > 0: cover.x = max(cover.x, rect.bottom + shift.y - viewport.top)
            case .left where shift.x > 0: cover.x = max(cover.x, rect.right + shift.x - viewport.left)
            case .bottom where shift.y < 0: cover.y = max(cover.y, viewport.bottom - (rect.top + shift.y))
            case .right where shift.x < 0: cover.y = max(cover.y, viewport.right - (rect.left + shift.x))
            default: break
            }
        }
        return cover
    }
}
