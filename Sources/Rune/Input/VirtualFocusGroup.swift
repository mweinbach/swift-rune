/// Focus navigation across mounted and unmounted members. The logical
/// sequence is the source's flat items, including tiles of wrapped grids.
/// Paths survive a synchronous remount, flat-node indexes do not.
extension Runtime {
    private func groupVirtualList(group: Int, members: [Int]) -> Int? {
        guard !virtualLists.isEmpty, flatNodes.indices.contains(group) else { return nil }
        var candidate: Int?
        for path in activeVirtualPaths {
            guard let index = nodeByPath[path], flatNodes.indices.contains(index) else { continue }
            let node = flatNodes[index]
            guard index == group || (!node.el.focusGroup && !nodeTakesFocus(node.el)
                                     && findFocusGroupAncestor(of: index) == group),
                  !node.effectiveInert, !node.el.a11yDisabled, !node.isHidden, !subtreeExiting(index),
                  focusPathEnabled(index) else { continue }
            guard candidate == nil else { return nil }
            candidate = index
        }
        guard let candidate else { return nil }
        let prefix = flatNodes[candidate].path + "/"
        guard members.allSatisfy({ flatNodes[$0].path.hasPrefix(prefix) }) else { return nil }
        return candidate
    }

    private func virtualFocusItem(node: Int, listIndex: Int, list: RuntimeVirtualListState) -> Int? {
        guard node != listIndex else { return nil }
        var current = node
        var child: Int?
        while let parent = flatNodes[current].parentIndex {
            if parent == listIndex {
                let item = list.axis.isGrid ? child : current
                guard let item, let key = flatNodes[item].el.storageKeyId else { return nil }
                return list.axis.isGrid ? list.axis.gridTiles.index(of: key) : list.rowPlaces.index(of: key)
            }
            child = current
            current = parent
        }
        return nil
    }

    /// A page spans whole items. Use the prefix tree instead of scanning
    /// the intervening source, and always advance across a too-tall item.
    private func virtualPageItem(_ current: Int, down: Bool, listIndex: Int, list: RuntimeVirtualListState) -> Int {
        let count = list.axis.isGrid ? list.axis.gridTiles.keys.count : list.lastKeys.count
        let viewport = nodeByPath[list.scrollPath].map { list.axisExtent(flatNodes[$0].localRect) } ?? list.viewport
        guard viewport > 0, viewport.isFinite else { return down ? count - 1 : 0 }
        let estimate = flatNodes[listIndex].el.effectiveVirtualEstimate
        let prefix = list.computeOffsets(estimated: estimate).prefix
        let row = list.axis.row(of: current)
        if down {
            let limit = prefix.wide(row) + Double(viewport) + 0.5
            var lo = current, hi = count
            while lo < hi {
                let mid = lo + (hi - lo) / 2
                if list.rowEndWide(list.axis.row(of: mid) + 1, prefix: prefix) <= limit { lo = mid + 1 }
                else { hi = mid }
            }
            return min(count - 1, max(current + 1, lo - 1))
        }
        let limit = list.rowEndWide(row + 1, prefix: prefix) - Double(viewport) - 0.5
        var lo = 0, hi = current
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if prefix.wide(list.axis.row(of: mid)) < limit { lo = mid + 1 }
            else { hi = mid }
        }
        return max(0, min(current - 1, lo))
    }

    /// Restrict a scan to one group's list. Missing or disabled items are
    /// skipped, while several buttons in one row keep their local order.
    private func focusVirtualItem(
        groupPath: String, listPath: String, item: Int, last: Bool, at now: Double
    ) -> Bool {
        guard let list = virtualLists[listPath] else { return false }
        let places = list.axis.isGrid ? list.axis.gridTiles : list.rowPlaces
        guard places.keys.indices.contains(item) else { return false }
        let key = places.keys[item]
        if !list.isMounted(list.axis.row(of: item)) {
            guard canRemountForGroupNavigation, let vp = nodeByPath[list.scrollPath],
                  let index = nodeByPath[listPath] else { return false }
            let row = list.axis.row(of: item)
            let estimate = flatNodes[index].el.effectiveVirtualEstimate
            let prefix = list.computeOffsets(estimated: estimate).prefix
            let lo = Double(list.top) + Double(list.padTop) + prefix.wide(row)
            let size = max(0, list.rowEndWide(row + 1, prefix: prefix) - prefix.wide(row))
            let axis = list.axis.horizontal ? 0 : 1
            let source = preciseScrollOffset(path: list.scrollPath)[axis]
            let viewport = flatNodes[vp]
            let target = ScrollEdgeMath.reveal(offset: source, top: lo, height: size,
                viewport: Double(list.axisExtent(viewport.localRect)), margin: Double(viewport.el.scrollMarginPts))
            let jump = ScrollOffsetRequest(key: list.scrollPath, x64: axis == 0 ? target : nil,
                                           y64: axis == 1 ? target : nil)
            _ = applyOffset(jump, to: list.scrollPath, cut: true, at: cxSettings.scaledTime(at: now))
            directScrolledPaths.insert(list.scrollPath)
            frameMovedScrollPaths.insert(list.scrollPath)
            scrollMovedSinceLastFrame = true
            commitFor(why: CommitWhy.virtual, at: now, cut: true)
        }
        guard let group = nodeByPath[groupPath], let index = nodeByPath[listPath],
              let mounted = virtualLists[listPath] else { return false }
        let currentPlaces = mounted.axis.isGrid ? mounted.axis.gridTiles : mounted.rowPlaces
        guard let current = currentPlaces.index(of: key) else { return false }
        let members = groupMemberIndices(groupIndex: group)
        let matches: (Int) -> Bool = { self.virtualFocusItem(node: $0, listIndex: index, list: mounted) == current }
        guard let member = last ? members.last(where: matches) : members.first(where: matches) else { return false }
        return moveFocusToGroupMember(member, at: now, landed: true)
    }

    /// Returns nil for non-virtual groups or type selection without a label
    /// source so the ordinary mounted-item policy can still handle them.
    internal func virtualFocusGroupKey(
        group: Int, focused: Int, members: [Int], event: KeyEvent, at now: Double
    ) -> Bool? {
        guard !event.mods.ctrl, !event.mods.cmd, !event.mods.alt, !event.mods.logo,
              let index = groupVirtualList(group: group, members: members) else { return nil }
        let groupNode = flatNodes[group]
        let groupPath = groupNode.path
        let listPath = flatNodes[index].path
        guard let list = virtualLists[listPath] else { return nil }
        let count = list.axis.isGrid ? list.axis.gridTiles.keys.count : list.lastKeys.count
        guard count > 0 else { return nil }
        let current = focused == group ? nil : virtualFocusItem(node: focused, listIndex: index, list: list)
        let role = groupNode.el.role
        let vertical = role == .menu || role == .listbox || role == .list || role == .tree
        let rtl = groupNode.flow == .rtl
        let back = event.key == .arrowUp || (!vertical && event.key == (rtl ? .arrowRight : .arrowLeft))
        let ahead = event.key == .arrowDown || (!vertical && event.key == (rtl ? .arrowLeft : .arrowRight))
        let page = (event.key == .pageUp || event.key == .pageDown) && (role == .menu || role == .listbox)

        if case .text(let text) = event.key, vertical || role == .tabList,
           text.contains(where: { !$0.isWhitespace }) {
            guard let label = flatNodes[index].el.virtualRowLabel else { return nil }
            let (query, cycle) = inputMachines.focusMachine.typeSelect.push(text, at: now)
            let start = cycle ? current.map { ($0 + 1) % count } ?? 0 : 0
            var candidates: [Int] = []
            for offset in 0..<count {
                let next = (start + offset) % count
                if !TypeSelect.lowerStartsWith(label(state, next), query) { continue }
                if list.isMounted(list.axis.row(of: next)) {
                    guard members.contains(where: { virtualFocusItem(node: $0, listIndex: index, list: list) == next })
                    else { continue }
                    candidates.append(next)
                    break
                }
                candidates.append(next)
                if candidates.count == 16 { break }
            }
            for next in candidates {
                if focusVirtualItem(groupPath: groupPath, listPath: listPath, item: next, last: false, at: now) {
                    return true
                }
            }
            return false
        }
        guard !event.mods.shift, back || ahead || page || event.key == .home || event.key == .end else { return nil }
        if !back && !ahead {
            let node = flatNodes[focused].el
            if node.role == .slider || node.handlers.onStep != nil || node.handlers.onStepLimit != nil { return nil }
        }
        inputMachines.focusMachine.typeSelect.reset()
        let clamped = role == .list || role == .tree || role == .grid
        let last = back || event.key == .end || event.key == .pageUp && current != nil
            || event.key == .pageDown && current == nil
        let direction = last ? -1 : 1
        let noWrap = clamped || page || event.key == .home || event.key == .end
        let target: Int
        if event.key == .home || event.key == .end || current == nil {
            target = last ? count - 1 : 0
        } else if let current {
            let siblings = members.filter { virtualFocusItem(node: $0, listIndex: index, list: list) == current }
            if page {
                if siblings.count > 1, let position = members.firstIndex(of: focused) {
                    let next = pageItem(members, at: position, down: !last)
                    if next != position { return moveFocusToGroupMember(members[next], at: now, landed: true) }
                }
                target = virtualPageItem(current, down: !last, listIndex: index, list: list)
            } else if flatNodes[focused].el.focusHighlightColor != nil && inputMachines.focusMachine.highlightHidden {
                if !back || flatNodes[focused].el.isFocusSelected {
                    return moveFocusToGroupMember(focused, at: now, landed: true)
                }
                target = count - 1
            } else if let position = siblings.firstIndex(of: focused), siblings.indices.contains(position + direction) {
                return moveFocusToGroupMember(siblings[position + direction], at: now, landed: true)
            } else {
                let next = current + direction
                if next < 0 || next >= count {
                    if clamped { return moveFocusToGroupMember(focused, at: now, landed: true) }
                    target = back ? count - 1 : 0
                } else {
                    target = next
                }
            }
        } else { return false }

        var item = target
        for _ in 0..<min(count, 64) {
            if focusVirtualItem(groupPath: groupPath, listPath: listPath, item: item, last: last, at: now) { break }
            item += direction
            if item < 0 || item >= count {
                if noWrap { break }
                item = last ? count - 1 : 0
            }
        }
        return true
    }
}
