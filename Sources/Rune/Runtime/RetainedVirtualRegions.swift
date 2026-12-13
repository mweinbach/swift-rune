// Window only the lists owned by a dirty retained region. Replaying the
// whole view's virtual expansion here would also call unrelated row builders.
extension Runtime {
    /// The list, extent, scroll and measurement tables use value semantics.
    /// Keep the previous buffers alive until *all* requested hosts have passed
    /// bounds checks. A partial expansion must never seed the fallback view.
    internal func retainedWindowUndo() -> () -> Void {
        let lists = virtualLists
        let paths = activeVirtualPaths
        let selection = virtualSelectionSources
        let offsets = scrollOffsets
        let commands = scrollCommands
        let wide = wideScrollLayouts
        let pinned = wasPinnedToBottom
        let reveals = pendingScrollReveals
        let proportion = resizeProportions
        let items = sync2921.virtualItemsState
        let hasRows = retainedRegions.hasRowRegions
        let rowPortals = portals.virtualRows
        return { [self] in
            virtualLists = lists
            activeVirtualPaths = paths
            virtualSelectionSources = selection
            scrollOffsets = offsets
            scrollCommands = commands
            wideScrollLayouts = wide
            wasPinnedToBottom = pinned
            pendingScrollReveals = reveals
            resizeProportions = proportion
            sync2921.virtualItemsState = items
            retainedRegions.hasRowRegions = hasRows
            portals.virtualRows = rowPortals
        }
    }

    internal func hasRetainedWindows(_ host: String, in expansion: VirtualExpansionContext) -> Bool {
        let prefix = host + "/"
        return expansion.listMeta.contains { $0.listPath.hasPrefix(prefix) }
            || expansion.itemPlans.keys.contains { $0.hasPrefix(prefix) }
            || (expansion.hasLegacyItemWindows && sync2921.virtualItemsState.keys.contains { $0.hasPrefix(prefix) })
    }

    internal func discardRetainedWindows(_ host: String, in expansion: inout VirtualExpansionContext) {
        let prefix = host + "/"
        for meta in expansion.listMeta where meta.listPath.hasPrefix(prefix) {
            activeVirtualPaths.remove(meta.listPath)
            wideScrollLayouts.removeValue(forKey: meta.scrollPath)
            expansion.selectionSources.removeValue(forKey: meta.listPath)
            expansion.builtVirtualRows.removeValue(forKey: meta.listPath)
        }
        expansion.listMeta.removeAll { $0.listPath.hasPrefix(prefix) }
        expansion.anyVirtualList = !expansion.listMeta.isEmpty
        expansion.itemPlans = expansion.itemPlans.filter { !$0.key.hasPrefix(prefix) }
        expansion.rebuiltWindows = expansion.rebuiltWindows.filter { !$0.hasPrefix(prefix) }
        expansion.virtualScrollFrames = expansion.virtualScrollFrames.filter { !$0.key.hasPrefix(prefix) }
    }

    /// Reconstruct the same pre-layout bounds used by walkVirtualSubtrees.
    /// A live dimension on the spine or a flex sibling can differ from the
    /// authored style. A horizontal scroll ancestor rewrites child widths.
    private func retainedChildExtent(_ child: El<State>, cursor: [Int], root: El<State>) -> Float? {
        var node = root
        var available = viewport.y
        for position in cursor {
            let style = node.layout
            guard !node.hasLiveSize, !style.scrollAxes.contains(.horizontal),
                  node.children.indices.contains(position) else { return nil }
            if style.displayMode == .flex, !style.wrap, node.children.contains(where: { $0.hasLiveSize }) {
                return nil
            }
            let bound = virtualHeightBound(style, available: available)
            let bounds = VirtualChildBounds.compute(style: style, scrolls: style.scrollAxes.contains(.vertical),
                                                     bound: bound, children: node.children)
            node = node.children[position]
            available = bounds.of(node)
        }
        guard !node.hasLiveSize else { return nil }
        let bound = virtualHeightBound(node.layout, available: available)
        return VirtualChildBounds.compute(style: node.layout, scrolls: false, bound: bound,
                                           children: [child]).of(child)
    }

    internal func windowRetainedChild(
        _ child: inout El<State>, plan: RetainedSplicePlan<State>, root: El<State>, reorder: Bool,
        context: inout VirtualExpansionContext
    ) -> Bool {
        guard let height = retainedChildExtent(child, cursor: plan.cursor, root: root) else { return false }
        let unchanged = stateUnchangedSinceBuild
        stateUnchangedSinceBuild = false
        defer { stateUnchangedSinceBuild = unchanged }
        var local = VirtualExpansionContext(budgetFresh: true)
        if treeContainsVirtualItems(child) {
            let segment = child.storageKeyId.map { "@" + $0 } ?? "0"
            materializeVirtualItemsTree(&child, path: plan.path + "/" + segment, enclosingScrollPath: nil,
                                        viewportHeight: height, remount: false, context: &local)
        }
        var keys: [String: Int] = [:]
        withKeyboardCues(accessKeys.visible) {
            walkVirtualSubtrees(
                &child, parentPath: plan.path, siblingIndex: 0, siblingKeysSeen: &keys,
                scrollPath: nil, scrollStickBottom: false, scrollAnchor: false,
                remountRowCache: nil, rowReuseMode: .none, inReusableRegion: false, regionEnvHash: 0,
                memoGeometry: currentMemoGeometry(), memoEnvHash: lastViewMemoEnvHash, memoPass: memo.currentPass,
                scrollEstHeight: nil, availableHeight: height, isReorderPermitted: reorder,
                bypassBudget: false, forceAll: false, ctx: &local)
        }
        guard !local.hasPortals, !local.remountHitNestedVirtual,
              local.listMeta.allSatisfy({
                  $0.scrollPath.hasPrefix(plan.path + "/") && $0.listPath.hasPrefix($0.scrollPath + "/")
              }) else { return false }

        var axes = WindowReadAxes()
        for rows in local.builtVirtualRows.values {
            for row in rows.values {
                for read in row.reads.immediate { axes.formUnion(read.windowAxes) }
            }
        }
        for items in local.itemPlans.values {
            for item in items.mounted.values {
                for read in item.reads.immediate { axes.formUnion(read.windowAxes) }
            }
        }
        retainedRegions.stagedAxes[plan.spec.id, default: []].formUnion(axes)
        context.listMeta.append(contentsOf: local.listMeta)
        context.anyVirtualList = !context.listMeta.isEmpty
        context.itemPlans.merge(local.itemPlans) { _, new in new }
        context.rebuiltWindows.formUnion(local.rebuiltWindows)
        context.hasLegacyItemWindows = context.hasLegacyItemWindows || local.hasLegacyItemWindows
        context.virtualInputs.merge(local.virtualInputs) { _, new in new }
        context.builtVirtualRows.merge(local.builtVirtualRows) { _, new in new }
        context.selectionSources.merge(local.selectionSources) { _, new in new }
        context.virtualScrollFrames.merge(local.virtualScrollFrames) { _, new in new }
        context.keyDiagnostics.append(contentsOf: local.keyDiagnostics)
        context.duplicateKeys.append(contentsOf: local.duplicateKeys)
        context.keyRenames.append(contentsOf: local.keyRenames)
        context.warnings.append(contentsOf: local.warnings)
        return true
    }

    /// A splice doesn't advance the outer view's memo pass. Release memo
    /// scopes of replaced rows without disturbing surviving or shared IDs.
    internal func retireRetainedWindowMemos(
        from old: VirtualExpansionContext, to new: VirtualExpansionContext, keeping viewIDs: Set<MemoEntryID>
    ) {
        var retired: Set<MemoEntryID> = []
        for (path, rows) in old.builtVirtualRows {
            for (key, row) in rows where new.builtVirtualRows[path]?[key] !== row {
                retired.formUnion(row.memoIds)
            }
        }
        for window in old.itemPlans.values {
            for item in window.mounted.values { retired.formUnion(item.memoIds) }
        }
        if retired.isEmpty { return }
        retired.subtract(viewIDs)
        for rows in new.builtVirtualRows.values {
            for row in rows.values { retired.subtract(row.memoIds) }
        }
        for window in new.itemPlans.values {
            for item in window.mounted.values { retired.subtract(item.memoIds) }
        }
        if !retired.isEmpty { memo.removeEntries(keys: retired) }
    }
}
