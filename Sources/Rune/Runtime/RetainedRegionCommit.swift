import Foundation
import RuneMotion

internal struct RetainedSplicePlan<State> {
    let spec: RetainedSpec<State>
    let host: Int
    let cursor: [Int]
    let path: String
}

extension Runtime {
    /// Resolve an index cursor from the actual final tree. This does not
    /// parse a user key or assume that a slash in a key is a path separator.
    private func retainedCursor(_ index: Int) -> [Int]? {
        var cursor: [Int] = []
        var child = index
        while let parent = flatNodes[child].parentIndex {
            guard parent < child else { return nil }
            let siblings = flatNodes[parent].el.children
            if let key = flatNodes[child].el.storageKeyId {
                guard let ordinal = siblings.firstIndex(where: { $0.storageKeyId == key }) else { return nil }
                cursor.append(ordinal)
            } else {
                var ordinal = 0
                for i in (parent + 1)..<child where flatNodes[i].parentIndex == parent { ordinal += 1 }
                guard siblings.indices.contains(ordinal), siblings[ordinal].storageKeyId == nil else { return nil }
                cursor.append(ordinal)
            }
            child = parent
        }
        return cursor.reversed()
    }

    private static func retainedSubtreeBlocker(
        _ el: borrowing El<State>, isHost: Bool = false, hasInteriorScroll: Bool = false,
        beforeBinding: Bool = false
    ) -> RetainedFallbackReason? {
        if !isHost && el._cold?.retainedRegion != nil { return .nestedRetained }
        if el.hasEditLens || el.isImeCursor { return .focusOrIme }
        let scroll = !el.layout.scrollAxes.isEmpty
        if el.isSecure || el.anchor != nil || el._cold?.spanYOfKey != nil ||
           el._cold?.portalData != nil || el.layout.aspectFit != nil || el.flightId != nil ||
           el.isModal || (!beforeBinding && el._cold?.handlersBox?.value.onPathBind != nil) { return .unsupportedSubtree }
        // A generated list may only window against a viewport that this
        // splice owns. App-windowed items supply their own visible keys.
        if !hasInteriorScroll && (el.virtualEstimate != nil || el.virtualRowsSource != nil) {
            return .unsupportedSubtree
        }
        if isHost && (scroll || el.growthSpec != nil || el.stickyConfig != nil ||
                      el._cold?.virtualItemsSource != nil || el.plainText != nil || el.liveText != nil) {
            return .unsupportedSubtree
        }
        for i in el.children.indices {
            if let blocked = retainedSubtreeBlocker(el.children[i], hasInteriorScroll: hasInteriorScroll || scroll,
                                                    beforeBinding: beforeBinding) {
                return blocked
            }
        }
        return nil
    }

    private func retainedPlan(_ id: UInt64) -> Result<RetainedSplicePlan<State>, RetainedFallbackReason> {
        guard let mount = retainedRegions.mounted[id], mount.isLive,
              let index = nodeByPath[mount.path], index > 0,
              flatNodes[index].el._cold?.retainedRegion?.id == id,
              let cursor = retainedCursor(index) else { return .failure(.parentMissing) }
        if mount.duplicate { return .failure(.duplicateRegion) }
        let host = flatNodes[index]
        guard !host.isHidden, host.el._cold?.retainedChildIndex == 0,
              host.el._cold?.retainedPathBinding == false, host.el.children.count == 1 else {
            return .failure(.unsupportedSubtree)
        }
        let prefix = host.path + "/"
        if let focusedPath, focusedPath == host.path || focusedPath.hasPrefix(prefix) {
            return .failure(.focusOrIme)
        }
        if virtualInputs.keys.contains(where: { $0 == host.path || $0.hasPrefix(prefix) }) {
            return .failure(.focusOrIme)
        }
        if activeVirtualPaths.contains(host.path) { return .failure(.unsupportedSubtree) }
        for path in activeVirtualPaths where path.hasPrefix(prefix) {
            guard let list = virtualLists[path], list.scrollPath.hasPrefix(prefix),
                  path.hasPrefix(list.scrollPath + "/") else { return .failure(.unsupportedSubtree) }
        }
        if let reason = Self.retainedSubtreeBlocker(host.el, isHost: true) { return .failure(reason) }
        return .success(RetainedSplicePlan(spec: mount.spec, host: index, cursor: cursor, path: mount.path))
    }

    /// Update just the copy-on-write child buffers on the path to the host.
    /// The expanded tree may differ from the authored one at a virtual row.
    private static func installRetained(
        _ child: El<State>, into node: inout El<State>, cursor: ArraySlice<Int>, id: UInt64
    ) -> Bool {
        if let next = cursor.first {
            guard node.children.indices.contains(next),
                  installRetained(child, into: &node.children[next], cursor: cursor.dropFirst(), id: id)
            else { return false }
        } else {
            guard node._cold?.retainedRegion?.id == id, node.children.count == 1 else { return false }
            node.children[0] = child
        }
        if node.memoLayoutChildren != nil { node.memoLayoutChildren = nil }
        node.memoRegionReused = false
        return true
    }

    /// The authored cursor stops at a virtual row builder. A splice in a
    /// generated row must update both the mounted tree and the row cache,
    /// without replacing the original builder or its immutable template.
    private func installRetainedSource(
        _ child: El<State>, plan: RetainedSplicePlan<State>, authored: inout El<State>,
        cached: ResizeCachedViewBuild<State>, staged: inout [String: [String: CachedVirtualRow]]
    ) -> Bool {
        var i = plan.host
        var depth = 0
        while let parent = flatNodes[i].parentIndex {
            let owner = flatNodes[parent]
            if owner.el._cold?.virtualItemsSource != nil { return true }
            if activeVirtualPaths.contains(owner.path) {
                // Expansion clears the builder on the flat list element.
                // Consult the mounted list to distinguish an indexed cache
                // from eager rows, which have no independent row cache.
                guard let list = virtualLists[owner.path] else { return false }
                guard list.isIndexed else { return true }
                guard let key = flatNodes[i].el.storageKeyId,
                      let old = staged[owner.path]?[key] ?? cached.virtualRowCache[owner.path]?[key],
                      old.hasRetainedRegion, !old.containsVirtual, old.keysClean else { return false }
                var row = old.el
                guard Self.installRetained(child, into: &row, cursor: plan.cursor.suffix(depth), id: plan.spec.id)
                else { return false }
                row.sealMemo()
                staged[owner.path, default: [:]][key] = CachedVirtualRow(
                    el: row, memoIds: old.memoIds, containsVirtual: false,
                    reusableForRelayout: false, reads: old.reads, trackedReads: old.trackedReads,
                    envHash: old.envHash, providedIDs: old.providedIDs)
                return true
            }
            i = parent
            depth += 1
        }
        return Self.installRetained(child, into: &authored, cursor: plan.cursor[...], id: plan.spec.id)
    }

    /// The new subtree may change shape arbitrarily, but its envelope, its
    /// ancestors, and their other children must have the same layout.
    private func retainedBoundsHold(_ plans: [RetainedSplicePlan<State>], _ pass: MeasurePassResult) -> Bool {
        func close(_ a: MotionRect, _ b: MotionRect) -> Bool {
            abs(a.x - b.x) <= 0.0001 && abs(a.y - b.y) <= 0.0001
                && abs(a.width - b.width) <= 0.0001 && abs(a.height - b.height) <= 0.0001
        }
        var ancestors: Set<Int> = []
        for plan in plans {
            var index = plan.host
            while let parent = flatNodes[index].parentIndex, ancestors.insert(parent).inserted { index = parent }
        }
        for old in flatNodes where old.parentIndex.map(ancestors.contains) ?? true {
            guard let new = pass.node(old.nodeId), new.path == old.path,
                  close(old.localRect, new.localRect), close(old.targetRect, new.targetRect) else { return false }
        }
        return true
    }

    /// Consume this window's queue before invoking any builder. A publish
    /// from a worker (or a builder) during this pass belongs to the next one.
    internal func tryRetainedRegionPass(
        _ ids: [UInt64], at now: Double, cut: Bool, commitKind: TxCommit, commitMotion: MotionSource?,
        commitColorSpring: Spring?, commitCut: Bool, prevMountedIds: Dictionary<NodeId, Int>.Keys
    ) -> MeasurePassResult? {
        func fail(_ reason: RetainedFallbackReason) -> MeasurePassResult? {
            retainedRegions.fallback(reason)
            return nil
        }
        guard let cached = cachedResizeBuild else { return fail(.globalBlocked) }
        if let blocker = retainedBlocker(commitKind) { return fail(blocker) }
        if pendingTxFocusKey != nil { return fail(.focusOrIme) }
        if !lastSecureMaskInfo.isEmpty { return fail(.unsupportedSubtree) }

        var plans: [RetainedSplicePlan<State>] = []
        plans.reserveCapacity(ids.count)
        for id in ids {
            switch retainedPlan(id) {
            case .success(let plan): plans.append(plan)
            case .failure(let reason): return fail(reason)
            }
        }
        var authored = cached.viewRootEl
        var expanded = cached.expandedRootEl
        var updatedRows: [String: [String: CachedVirtualRow]] = [:]
        var expansion = cached.virtualExpansion
        var undo: (() -> Void)?
        defer { undo?() }
        var changedWindows = false
        var rewindowed: Set<String> = []
        let scope = MemoBuildScope(cache: memo, envHash: lastViewMemoEnvHash, geometry: currentMemoGeometry(),
                                   pass: memo.currentPass)
        #if DEBUG
        scope.verificationState = state
        #endif
        let error = SystemScrollBarsScope.$current.withValue(cxSettings.scrollBarsState) {
            MemoScope.$current.withValue(scope) {
                TextMeasure.withLentSystem(textSystem) { () -> RetainedFallbackReason? in
                    for plan in plans {
                        var cx = regionContext()
                        // Share the view's tracked dependency. The splice commits
                        // its top-level reads below, so a later accessibility
                        // toggle rebuilds even if the root never queried it.
                        cx.envState.accessibility = accessibilityActivity
                        let base = cx.envState
                        let active = beginViewPlan()
                        let child = buildRegion(plan.spec, cx: &cx)
                        active?.attributeViewFailure(to: plan.path)
                        if cx.envState.zoom != base.zoom || cx.reducedMotion != reducedMotion ||
                            cx.envState.reducedMotionOverride != base.reducedMotionOverride ||
                            cx.envState.timeScale != base.timeScale || cx.envState.defaults != base.defaults ||
                            cx.envState.titlebar != base.titlebar || cx.envState.captionColor != base.captionColor ||
                            cx.envState.reads.windowManagerRead || cx.envState.reads.primaryPointerRead ||
                            cx.layoutCollector.appDrag.observed {
                            return .windowSettingsChanged
                        }
                        if !cx.layoutCollector.reads.isEmpty || cx.envState.reads.caretRead ||
                            cx.envState.reads.selectionRectsRead { return .layoutBoundsChanged }
                        if let reason = Self.retainedSubtreeBlocker(child, beforeBinding: true) { return reason }
                        let repaired = KeyDiagnostics.repair(child).tree
                        var childTree = repaired
                        if Self.authoredTraits(childTree).bindings {
                            // Bind once against the same repaired path as a full
                            // expansion. Keep the unbound source for remounts.
                            let path = plan.path + (childTree.storageKeyId.map { "/@" + $0 } ?? "/0")
                            guard bindAuthoredPaths(&childTree, path: path, rejectInsertedWindows: true)
                            else { return .unsupportedSubtree }
                            if let reason = Self.retainedSubtreeBlocker(childTree) { return reason }
                        }
                        let hasVirtual = treeContainsVirtual(childTree)
                        if hasVirtual || hasRetainedWindows(plan.path, in: expansion) {
                            if undo == nil { undo = retainedWindowUndo() }
                            changedWindows = true
                            discardRetainedWindows(plan.path, in: &expansion)
                            if hasVirtual {
                                let allowed = !commitCut && !commitKind.snaps && !commitKind.lands && !reducedMotion
                                let start = expansion.listMeta.count
                                guard windowRetainedChild(&childTree, plan: plan, root: expanded,
                                                          reorder: allowed, context: &expansion)
                                else { return .unsupportedSubtree }
                                for meta in expansion.listMeta[start...] { rewindowed.insert(meta.listPath) }
                                // The builder may have supplied an editor, portal, nested
                                // region or an unscrolled list inside a generated row.
                                if let reason = Self.retainedSubtreeBlocker(childTree) { return reason }
                                if expansion.virtualInputs.keys.contains(where: { $0.hasPrefix(plan.path + "/") }) {
                                    return .focusOrIme
                                }
                            }
                        }
                        guard Self.installRetained(childTree, into: &expanded, cursor: plan.cursor[...], id: plan.spec.id),
                              installRetainedSource(repaired, plan: plan, authored: &authored,
                                                    cached: cached, staged: &updatedRows)
                        else { return .parentMissing }
                    }
                    return nil
                }
            }
        }
        if let error { return fail(error) }
        let previous = cached.expandedRootEl
        let originalExpansion = cached.virtualExpansion
        if changedWindows { cached.virtualExpansion = expansion }
        retainedRegions.independentSolve = solveRetainedSubtrees(plans, root: expanded)
        defer { retainedRegions.independentSolve = nil }
        cached.expandedRootEl = expanded
        guard let result = tryRelayoutPass(
            at: now, cut: cut, commitKind: commitKind, commitMotion: commitMotion,
            commitColorSpring: commitColorSpring, commitCut: commitCut, prevMountedIds: prevMountedIds,
            rewindowed: rewindowed,
            rejectRetainedLayout: { !self.retainedBoundsHold(plans, $0) }
        ) else {
            cached.expandedRootEl = previous
            cached.virtualExpansion = originalExpansion
            return fail(.layoutBoundsChanged)
        }
        undo = nil
        cached.viewRootEl = authored
        if changedWindows {
            retireRetainedWindowMemos(from: originalExpansion, to: expansion, keeping: cached.viewOnlyMemoIds)
            cached.virtualRowCache = expansion.builtVirtualRows
        }
        // Publish only after both the new geometry and its reads survived.
        if !updatedRows.isEmpty {
            for (path, rows) in updatedRows {
                cached.virtualRowCache[path, default: [:]].merge(rows) { _, updated in updated }
            }
            cached.virtualExpansion.builtVirtualRows = cached.virtualRowCache
        }
        cached.viewOnlyMemoIds.formUnion(scope.allTouchedScopedIds)
        if !scope.topLevelReads.isEmpty { memo.appendViewReads(scope.topLevelReads, pass: scope.pass) }
        result.viewRootEl = authored
        retainedRegions.lastSpliceOrder = ids
        retainedRegions.stats.splices &+= 1
        retainedRegions.stats.regionsRebuilt &+= UInt64(ids.count)
        return result
    }
}
