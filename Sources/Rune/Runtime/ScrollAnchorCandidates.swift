import RuneMotion

private enum VirtualAnchorDepth {
    case outside, inList, insideRow
}

extension Runtime {
    /// Capture from the old painted tree. Automatic holds precede explicit ones,
    /// so a transaction can replace a viewport's choice with its own target.
    internal func captureKeepAnchorsBeforeCommit() {
        let explicit = pendingKeepOnScreenKeys
        pendingKeepOnScreenKeys.removeAll(keepingCapacity: true)
        guard !flatNodes.isEmpty else { return }
        for viewport in layoutObservers.scrollAnchors {
            let node = flatNodes[viewport]
            let path = node.path
            guard !node.el.excludesScrollAnchor, !activeVirtualPaths.contains(path),
                  !scrollRequestsState.owns(path), preciseScrollOffset(path: path).y > 0.5,
                  !wasPinnedToBottom.contains(path), !scrollGlidingPaths.contains(path),
                  !directScrolledPaths.contains(path),
                  !scrollStore.isAnimating(NodeId.hash("scroll:" + path), Props.SCROLL),
                  let box = scrollKeepBounds(path) else { continue }
            if let mode = slice2State.scrollModes[path], mode.coast() != 0 || mode.glide() != nil {
                continue
            }
            var candidates: [Int] = []
            _ = collectAnchorCandidates(viewport, top: box.top, bottom: box.bottom,
                                        depth: .outside, remaining: 64, into: &candidates)
            if let first = candidates.first {
                captureKeep(first, viewport: viewport, alternatives: candidates.dropFirst(), explicit: false)
            }
        }
        for key in explicit {
            guard let target = flatNodes.indices.first(where: { i in
                let node = flatNodes[i]
                return selectsElementSelector(key, path: node.path, key: node.key) && !subtreeExiting(i)
            }), let viewport = flatNodes[target].enclosingVScrollIndex else { continue }
            captureKeep(target, viewport: viewport, alternatives: [], explicit: true)
        }
    }

    /// Walk direct children in document order. A whole virtual row owns the
    /// anchor. Inside a partially visible tall row a mounted child can instead
    /// preserve the reader's position as earlier content in that row changes.
    /// The return value means that the virtual list owns the first visible row.
    private func collectAnchorCandidates(
        _ parent: Int, top: Float, bottom: Float, depth: VirtualAnchorDepth,
        remaining: Int, into result: inout [Int]
    ) -> Bool {
        // Swift stretches empty layout spacers to the row width. A sliver
        // of a clipped spacer should not displace the surviving passage
        // when reduced motion lands an interior resize in a single frame.
        var spacer: Int?
        defer {
            if let spacer, result.count < 8 { result.append(spacer) }
        }
        var next = parent + 1
        while result.count < 8, next < flatNodes.count, flatNodes[next].parentIndex == parent {
            let child = next
            next += 1
            while next < flatNodes.count, let ancestor = flatNodes[next].parentIndex, ancestor >= child {
                next += 1
            }
            let node = flatNodes[child]
            guard node.el.stickyConfig == nil, !node.el.excludesScrollAnchor, !subtreeExiting(child),
                  let box = scrollKeepBounds(node.path), box.width > 0, box.height > 0,
                  box.bottom > top + 0.5, box.top < bottom else { continue }
            let descend = remaining > 0 && child + 1 < next && box.top < top - 0.5
                && !node.el.layout.scrollAxes.contains(.vertical)
            let count = result.count
            if activeVirtualPaths.contains(node.path) {
                guard descend else { return true }
                let owned = collectAnchorCandidates(child, top: top, bottom: bottom, depth: .inList,
                                                    remaining: remaining - 1, into: &result)
                if result.count > count { return false }
                if owned { return true }
                continue
            }
            if depth == .inList {
                if descend {
                    _ = collectAnchorCandidates(child, top: top, bottom: bottom, depth: .insideRow,
                                                remaining: remaining - 1, into: &result)
                }
                return result.count == count
            }
            if depth == .insideRow, box.top < top - 0.5, child + 1 == next,
               node.paintTraits.contains(.plainBox), node.el.background.a == 0, !node.el.handlers.hasPress {
                if spacer == nil { spacer = child }
                continue
            }
            if descend {
                let owned = collectAnchorCandidates(child, top: top, bottom: bottom, depth: depth,
                                                    remaining: remaining - 1, into: &result)
                if owned && count == result.count { return true }
            }
            if count == result.count { result.append(child) }
        }
        return false
    }

    private func captureKeep(
        _ target: Int, viewport: Int, alternatives: ArraySlice<Int>, explicit: Bool
    ) {
        let node = flatNodes[viewport]
        guard let box = scrollKeepBounds(node.path) else { return }
        let scale = max(1e-4, presentedScales[node.path]?.y ?? node.inheritedScale)
        func candidate(_ i: Int) -> ScrollKeep.Candidate {
            let item = flatNodes[i]
            let rect = scrollKeepBounds(item.path) ?? item.targetRect
            var result = ScrollKeep.Candidate(path: item.path, was: (rect.top - box.top) / scale)
            var row = i
            while row != viewport, let list = flatNodes[row].parentIndex {
                let path = flatNodes[list].path
                if activeVirtualPaths.contains(path), virtualLists[path]?.axis.horizontal == false {
                    result.virtualRow = (path, flatNodes[row].key ?? "", item.targetRect.top - flatNodes[row].targetRect.top)
                    break
                }
                row = list
            }
            return result
        }
        var hold: ScrollKeepHold?
        var ancestor: Int? = target
        while let i = ancestor, i != viewport {
            let header = flatNodes[i]
            ancestor = header.parentIndex
            guard abs(stuckShiftsByPath[header.path]?.y ?? 0) > 0.01 else { continue }
            let sticky: Bool
            if case .top = header.el.stickyConfig?.edge { sticky = true }
            else { sticky = scrollRequestsState.keeps.contains { $0.hold?.path == header.path } }
            if sticky, let headerBox = scrollKeepBounds(header.path) {
                hold = ScrollKeepHold(path: header.path, inset: (headerBox.top - box.top) / scale)
                break
            }
        }
        let first = candidate(target)
        let keep = ScrollKeep(path: first.path, viewport: node.path, was: first.was,
                              virtualRow: first.virtualRow, hold: hold, explicit: explicit,
                              fallbacks: alternatives.map(candidate))
        scrollRequestsState.arriveCapture(keep)
    }

    /// Prefer a survivor in the same viewport over any virtual estimate,
    /// including the estimate for a disappeared primary target.
    internal func resolveKeep(_ keep: inout ScrollKeep, viewport: Int) -> ScrollKeepResolution {
        func mounted(_ path: String) -> Bool {
            guard let i = nodeByPath[path], flatNodes[i].enclosingVScrollIndex == viewport else { return false }
            return !subtreeExiting(i)
        }
        func laid(_ row: ScrollKeep.VirtualRow?) -> Double? {
            guard let row, let list = virtualLists[row.listPath], !list.axis.horizontal,
                  list.scrollPath == flatNodes[viewport].path,
                  let i = nodeByPath[row.listPath], let index = list.rowPlaces.index(of: row.rowKey) else { return nil }
            let offsets = list.computeOffsets(estimated: flatNodes[i].el.effectiveVirtualEstimate).prefix
            return Double(list.top) + Double(list.padTop) + offsets.wide(index) + Double(row.yInRow)
        }
        if mounted(keep.path) { return .mounted }
        if let fallback = keep.fallbacks.first(where: { mounted($0.path) }) {
            keep.promote(fallback)
            return .mounted
        }
        if let top = laid(keep.virtualRow) { return .virtual(top) }
        for fallback in keep.fallbacks {
            if let top = laid(fallback.virtualRow) {
                keep.promote(fallback)
                return .virtual(top)
            }
        }
        return .missing
    }
}
