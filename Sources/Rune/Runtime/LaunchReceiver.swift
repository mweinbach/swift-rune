import RuneMotion

extension Runtime {
    /// Resolve both sides while the last painted tree and its replacement
    /// coexist. Only genuine matched arrivals can carry the placeholder.
    internal func rebindLaunchReceivers(
        previous: [FlatNode], previousIndex: [NodeId: Int],
        matchedStarts: [NodeId: MatchedFlightStart]
    ) {
        guard let launches = flightLaunches, !matchedStarts.isEmpty else { return }
        var pairs: [NodeId: Int] = [:]
        for (id, start) in matchedStarts {
            if let from = start.fromId, let to = nodeIndexById[id] {
                pairs[from] = to
            }
        }
        guard !pairs.isEmpty else { return }
        launches.rebindReceivers(isMounted: { nodeIndexById[$0] != nil }) { source in
            guard nodeIndexById[source] == nil, let index = previousIndex[source],
                  previous.indices.contains(index), previous[index].el.hasEditLens else { return source }
            return placeholderReceiver(previous: previous, index: index, pairs: pairs)
        }
    }

    private func placeholderReceiver(previous: [FlatNode], index: Int, pairs: [NodeId: Int]) -> NodeId {
        let source = previous[index].nodeId
        func contains(_ root: Int, _ candidate: Int) -> Bool {
            var current = candidate
            while current > root {
                guard let parent = flatNodes[current].parentIndex, parent < current else { return false }
                current = parent
            }
            return current == root
        }
        // Compare one path component at a time. Anonymous wrappers count
        // too, and authored keys use UTF-8 identity even for canonically
        // equivalent String values.
        func samePath(from old: Int, to root: Int, candidate: Int) -> Bool {
            var left = index
            var right = candidate
            while left != old && right != root {
                let a = previous[left]
                let b = flatNodes[right]
                if a.key != nil || b.key != nil {
                    guard matchesAuthoredKey(a.key, b.key) else { return false }
                }
                guard let p = a.parentIndex, p < left, let q = b.parentIndex, q < right else {
                    return false
                }
                left = p
                right = q
            }
            return left == old && right == root
        }
        var host: Int?
        var ancestor: Int? = index
        while let old = ancestor {
            ancestor = previous[old].parentIndex
            guard let root = pairs[previous[old].nodeId] else { continue }
            if let host, !contains(root, host), !contains(host, root) { return source }
            var match: Int?
            for i in root..<flatNodes.count {
                if !contains(root, i) { break }
                if let host, !contains(host, i) { continue }
                guard flatNodes[i].el.hasEditLens, samePath(from: old, to: root, candidate: i) else { continue }
                if match != nil { return source }
                match = i
            }
            if let match {
                let node = flatNodes[match]
                guard let edit = node.el.handlers.activeEditLens(in: state)?.get(state),
                      edit.text.isEmpty, edit.preedit == nil else { return source }
                return node.nodeId
            }
            // An inert childless flight anchor can stand in for the editor.
            // Stay within that anchor's host when checking an outer pair.
            guard host == nil, flatNodes[root].authoredInert,
                  root + 1 == flatNodes.count || flatNodes[root + 1].parentIndex != root,
                  let parent = flatNodes[root].parentIndex else { return source }
            host = parent
        }
        return source
    }

    /// Inspect the same draw pass as the glyphs. In particular a launched
    /// bubble is lifted out of its ordinary parent and has its own slot clip.
    internal func stepLaunchClearance(
        in drawn: FrameGeometry<MotionRect>, geometry: FrameGeometry<HitGeometry>, now: Double
    ) {
        guard let launches = flightLaunches else { return }
        if reducedMotion {
            launches.clearPlaceholders()
            return
        }
        let viewportClip = MotionRect.fromXYWH(0, 0, viewport.x, viewport.y)
        launches.painted(at: now, visible: { id in
            guard let i = nodeIndexById[id], launches.slot(for: id) != nil || !subtreeExiting(i) else {
                return .missing
            }
            let node = flatNodes[i]
            guard let raw = drawn[node.path], raw.width > 0, raw.height > 0 else { return .missing }
            let clip = launches.clip(for: id) ?? geometry[node.path]?.parentScreenClip ?? node.clipRect
            let rect = intersectRects(raw, intersectRects(clip, viewportClip))
            return rect.width > 0 && rect.height > 0 ? .visible(rect) : .clippedOut
        }, mounted: { id in
            guard let i = nodeIndexById[id] else { return false }
            return !subtreeExiting(i)
        })
    }
}
