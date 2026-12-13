import Foundation
import RuneMotion

/// Once-logged diagnostic guard for virtual-stack configuration fallbacks (`4d1640158`).
internal enum VirtualStackDiagnostics {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var warnedSites: Set<String> = []

    static func warnOnce(site: String, message: String) {
        let inserted = lock.withLock { warnedSites.insert(site).inserted }
        if inserted {
            RuneStandardIO.error("rune: \(message)\n")
        }
    }

    static func resetForTesting() {
        lock.withLock { warnedSites.removeAll() }
    }
}

// MARK: - Increment 4 Runtime Support (TxCommit, ScrollRequests, Sticky, VirtualRows/VirtualFill, Growth)

extension Runtime {
    /// A reveal's scope identifies an ancestor of the target, including the virtual list that
    /// owns an unmounted row (commit/flatten.rs::in_scope). Swift also accepts a full or keyed path.
    internal static func inScrollRevealScope(_ scope: String?, path: String) -> Bool {
        guard let scope else { return true }
        if !scope.utf8.contains(0x2f) {
            return VirtualRowKeyEncoding.components(path).contains { segment in
                guard segment.first == "@" else { return false }
                return matchesAuthoredKey(VirtualRowKeyEncoding.authoredComponent(segment.dropFirst()), scope)
            }
        }
        var ancestor = path[...]
        while !ancestor.isEmpty {
            if selectsElementSelector(scope, path: String(ancestor), key: nil) { return true }
            guard let slash = ancestor.lastIndex(of: "/") else { break }
            ancestor = ancestor[..<slash]
        }
        return false
    }

    /// A virtual row selector can name the row, a scoped row, or a descendant of the row.
    internal static func virtualRevealRow(_ key: String, in places: VirtualRowPlaces<String>, path: String) -> Int? {
        VirtualRowSelector(key).row(in: places, path: path)
    }

    /// Measure a single distant destination before the viewport moves. Multiple distinct targets
    /// must be revealed in order before choosing which window gets the offscreen row budget.
    private func pendingVirtualReveal(
        places: VirtualRowPlaces<String>, list: String, viewport: String, axis: VirtualListAxisState? = nil
    ) -> Int? {
        var destination: Int?
        for request in pendingScrollReveals where Self.inScrollRevealScope(request.scope, path: list) {
            guard Self.inScrollRevealScope(request.scope, path: viewport) else { continue }
            guard let row = axis?.gridRow(revealing: request.key, path: list) ?? Self.virtualRevealRow(request.key, in: places, path: list) else { continue }
            if let destination, row != destination { return nil }
            destination = row
        }
        return destination
    }

    /// An animated reveal should approach an unmounted row from the visible
    /// window. Measuring a distant destination first would resolve it as a
    /// mounted target, so the retry would center it before the glide starts.
    private func immediateVirtualDestination(
        _ list: borrowing RuntimeVirtualListState, path: String, prefix: some VirtualPrefix,
        viewport: Float, offset: Float
    ) -> Int? {
        guard let row = pendingVirtualReveal(places: list.rowPlaces, list: path, viewport: list.scrollPath, axis: list.axis)
        else { return nil }
        guard !list.axis.horizontal, !reducedMotion, !settled, !currentCommitInstant, viewport > 0,
              pendingScrollReveals.count == 1, pendingScrollReveals[0].animated,
              !list.lastMountedRange.contains(row),
              scrollRequestsState.activeGlide.map({ $0.viewport == list.scrollPath }) ?? true
        else { return row }
        let start = Double(list.padTop) + prefix.wide(row)
        let end = Double(list.padTop) + prefix.wide(row + 1) - (row + 1 < list.lastKeys.count ? Double(list.gap) : 0)
        let camera = list.preciseOffset(offset)
        let reach = max(0.5, ScrollSlack.glideReach * Double(viewport))
        return start > camera + Double(viewport) + reach || end < camera - reach ? nil : row
    }

    internal enum VirtualRowReuseMode: Equatable, Sendable {
        case none
        case remount
        case rebuildRegion
    }

    /// The retained build of one row. Window and selection caches share the original
    /// authored element and its read dependencies across remounts.
    internal final class CachedVirtualRow {
        let el: El<State>
        let memoIds: Set<MemoEntryID>
        let containsVirtual: Bool
        let reusableForRelayout: Bool
        let keysClean: Bool
        let layoutRootMemo: MemoLayoutChildren<State>?
        let memoizedRootOwner: AnyObject?
        let layoutProjection: VirtualRowLayout<State>?
        var rootIdentity: AnyObject { memoizedRootOwner ?? self }
        var hasRetainedRegion: Bool {
            el._cold?.retainedRegion != nil || el.memoLayoutChildren?.traits.contains(.retainedRegion) == true
        }
        let reads: MemoReadSet
        let trackedReads: TrackedReads
        let envHash: UInt64
        let providedIDs: ProvidedScopeIDs?

        init(el: El<State>, memoizedRootOwner: AnyObject? = nil, layoutProjection: VirtualRowLayout<State>? = nil, memoIds: Set<MemoEntryID>, containsVirtual: Bool, reusableForRelayout: Bool,
             reads: MemoReadSet, trackedReads: TrackedReads, envHash: UInt64, providedIDs: ProvidedScopeIDs? = nil) {
            self.el = el
            self.memoIds = memoIds
            self.containsVirtual = containsVirtual
            self.reusableForRelayout = reusableForRelayout
            let clean = KeyDiagnostics.storageIsClean(el)
            self.keysClean = clean
            if clean, reusableForRelayout, !containsVirtual, !el.hasEditLens, el.explicitDir != .auto,
               el.layoutAnim?.travel != .screen, el.outsideListDiscFont == nil, let memo = el.memoLayoutChildren,
               memo.traits.isDisjoint(with: [.mutableLayout, .virtual, .growth]) {
                layoutRootMemo = memo
            } else {
                layoutRootMemo = nil
            }
            self.memoizedRootOwner = layoutRootMemo == nil ? nil : memoizedRootOwner
            self.layoutProjection = layoutRootMemo == nil ? nil : layoutProjection
            self.reads = reads
            self.trackedReads = trackedReads
            self.envHash = envHash
            self.providedIDs = providedIDs
        }

        func matches(_ row: borrowing VirtualRowContent<State>) -> Bool {
            if let owner = row.owner { return memoizedRootOwner === owner }
            // Ordinary memo() has no variant owner. A shared, immutable
            // subtree is reusable only if its root is also unchanged and
            // no binding callback needs the current authored path.
            guard memoizedRootOwner == nil, let layoutRootMemo,
                  !layoutRootMemo.traits.contains(.pathBinding),
                  el._cold?.handlersBox?.value.onPathBind == nil else { return false }
            return row.element.hasSameSealedRoot(as: el)
        }

        func holds(against geometry: MemoGeometry, envHash: UInt64) -> Bool {
            self.envHash == envHash
                && !trackedReads.changed()
                && reads.holds(against: geometry)
        }
    }

    internal struct VirtualSelectionSource {
        var listPath: String
        var places: VirtualRowPlaces<String>
        var keys: [String] { places.keys }
        var mounted: Range<Int>
        var isIndexed: Bool
        var source: VirtualRowSource<State>?
        var storedChildren: [El<State>]
        var scrollAxes: ScrollAxes
        /// The selection's pinned rows built offscreen since this commit (`Pins` texts).
        var pinnedRows = VirtualPinnedRowCache()
    }

    /// Offscreen selection rows, retained through a prepared remount so a fallback leaves the
    /// rows collected up to the first entering row with a nested list (`commit/remount.rs`).
    internal final class VirtualPinnedRowCache {
        var rows: [String: El<State>] = [:]
    }

    internal struct VirtualListMeta {
        let listPath: String
        let scrollPath: String
        let estimate: Float
        let stickBottom: Bool
        let padTop: Float
        let indexed: Bool
        let mounted: RuntimeVirtualListState.VirtualMountedSnapshot
    }

    internal struct VirtualExpansionContext {
        var hasPortals = false
        var pinBottom = false
        var spreadPinned = false
        var budgetFresh = false
        var retry = false
        var listMeta: [VirtualListMeta] = []
        var anyVirtualList: Bool = false
        var itemPlans: [String: AppItemWindow<State>] = [:]
        /// A builder ran for an existing window. Even with unchanged keys,
        /// it may have supplied a new row height or new text metrics.
        var rebuiltWindows: Set<String> = []
        var hasLegacyItemWindows = false
        var keyDiagnostics: [DuplicateKeyWarning] = []
        var duplicateKeys: [DuplicateKey] = []
        var keyRenames: [KeyDiagnostics.Rename] = []
        var virtualInputs: [String: VirtualInputEntry] = [:]
        var builtVirtualRows: [String: [String: CachedVirtualRow]] = [:]
        var remountHitNestedVirtual: Bool = false
        var selectionSources: [String: VirtualSelectionSource] = [:]
        var warnings: [String] = []
        /// Scroll viewports by path, for the axis of the lists inside them (Runtime/VirtualAxis.swift).
        var virtualScrollFrames: [String: VirtualScrollFrame] = [:]
    }

    private func virtualRowPlaces(
        _ rawKeys: [String],
        previous: VirtualRowPlaces<String>,
        byteExactKeys: Bool = false,
        listPath: String,
        repairs: inout [DuplicateKey],
        warnings: inout [String]
    ) -> VirtualRowPlaces<String> {
        if byteExactKeys == previous.byteExactKeys && rawKeys == previous.keys { return previous }
        let places = VirtualRowPlaces(rawKeys, byteExactKeys: byteExactKeys)
        guard places.hasDuplicates else { return places }
        let friendlyPath = listPath
            .split(separator: "/")
            .map { seg in seg.hasPrefix("@") ? String(seg.dropFirst()) : String(seg) }
            .filter { $0 != "0" }
            .joined(separator: "/")
        var repaired = rawKeys
        func authored(_ key: String) -> String {
            VirtualRowKeyEncoding.authoredKey(key) ?? key
        }
        let duplicates = KeyDiagnostics.renameDuplicates(&repaired) { key, suffix in
            let name = "\(authored(key))#dup\(suffix)"
            return VirtualRowKeyEncoding.storageKey(name, byteExact: byteExactKeys)
        }
        for (index, key) in duplicates {
            let message = "duplicate virtual row key \"\(authored(key))\" under \"\(friendlyPath)\" -> renamed to \"\(authored(repaired[index]))\""
            warnings.append(message)
            repairs.append(DuplicateKey(key: authored(key), parentPath: friendlyPath, siblingCount: rawKeys.count, message: message))
        }
        return VirtualRowPlaces(repaired, byteExactKeys: byteExactKeys)
    }

    internal struct GrowthCaptureResult {
        var needsClampedRelayout: Bool = false
        var activeCount: Int = 0
        var foldOpens: [PendingFoldOpen] = []
        var scrollCuts: [(viewport: String, cut: Float)] = []
        var foldHeaderUpdates: [(foldKey: String, headerPath: String)] = []
    }


    internal func foldRowHoldsExiting(rowPath: String) -> Bool {
        let prefix = rowPath + "/"
        return exitingSnapshots.contains { nid, snap in
            snap.path.hasPrefix(prefix) && scene.isExiting(nid)
        }
    }

    // MARK: - Helpers

    internal func makeTx(
        at now: Double,
        button: PointerButton = .primary,
        mods: Mods? = nil,
        physicalKey: PhysicalKeyCode? = nil,
        isRepeat: Bool = false,
        source: Int? = nil,
        sourcePath: String? = nil
    ) -> Tx {
        var tx = Tx()
        tx.preparationWindowID = runtimeId
        if let pending = sync2921.activeFieldMenuIntercept {
            tx.runtimeActions["fieldMenu.token"] = pending.token
        }
        if accessKeys.latched { tx.runtimeActions["menu.keyboard-cues-at-event"] = true }
        if cxSettings.viewDefaults.keyboardFocusOnly { tx.runtimeActions["keyboard-focus-only"] = true }
        if appDragState.store.isGloballyActive, let pointer = appDragWindowPointer {
            tx.runtimeActions["appDrag.pointer"] = pointer
        }
        if let windowKey { tx.runtimeActions[Tx.windowKeySlot] = windowKey }
        tx.clock = now
        tx.wallSample = wallWakes.now(now)
        tx.scaledAnimationTime = lastScaledAnimNow
        if let snapshot = handlerSelectionSnapshot() {
            tx.setCurrentTextSelection(snapshot.text)
            if let document = snapshot.document { tx.runtimeActions[Tx.virtualSelectionKey] = document }
        }
        tx.button = button
        captureFocus(in: &tx, path: focusedPath)
        tx.physicalKeyValue = currentPhysicalKey
        tx.keyBaseValue = currentKeyBase
        tx.keyRepeatValue = currentKeyRepeat
        tx.tracingEnabled = (traceChannels != nil) || scene.isTracing || isTracing
        tx.focusVisibleAtEvent = focusVisible
        tx.byKeysAtEvent = activeByKeys || kitHooks.isDispatchingByKeys
        tx.assistiveTechnologyActive = assistiveTechnology
        tx.eventInputTime = now
        populateTxSlice2Context(&tx, at: now)
        tx.mods = mods ?? (slice2State.currentInputTime != nil ? slice2State.currentMods : inputMachines.currentMods)
        tx.physicalKeyCode = physicalKey
        tx.isKeyRepeat = isRepeat
        tx.keyInferredValue = inputMachines.activeKeyInferred
        tx.keyModifierStateValue = inputMachines.keyModifierState
        tx.keyPlatformValue = keyPlatform
        tx.keyFallbackValue = keymapState.fallback
        if keymapState.engaged { tx.keymapSnapshot = currentKeymapSnapshot() }
        // Wave 1A/1B `Tx` handler context reads (`TxCoreApiExtensions.swift`)
        tx.linkRectValue = sync2921.activeLinkRectForTx
        tx.pressingValue = primaryPointerHeld || secondaryPointerHeld || (pressedPath != nil)
        tx.pressPointValue = sync2921.activePressPointForTx
        let hover = hoverSnapshot()
        tx.hoverSnapshotValue = hover
        tx.hoveredKeyPath = hover?.paths.first
        tx.hoveredPathChain = hover?.chains.first ?? []
        tx.scaleValue = pixelScale
        tx.windowVisibleValue = liveVisible
        tx.windowMaximizedValue = cxSettings.isMaximized
        tx.pointerModeValue = sync2921.pointerLock.appliedMode
        tx.rawPointerBuffer = sync2921.pointerLock.shareRawIfNonEmpty()
        tx.dragPathsValue = sync2921.activeDragPaths
        tx.dragModsValue = sync2921.activeDragMods
        tx.dragOperationsValue = sync2921.activeDragOperations
        tx.dropOperationValue = sync2921.activeDropOperation
        tx.keyDirectionValue = sync2921.activeKeyDirection
        if sharedStateLink != nil { attachSharedMutation(&tx, source: source, sourcePath: sourcePath) }
        return tx
    }

    public func scrollOffset(forKey key: String) -> Vec2 {
        if let match = flatNodes.first(where: { selectsElementSelector(key, path: $0.path, key: $0.key) }) {
            return scrollOffsets[match.path] ?? .zero
        }
        return .zero
    }

    internal func layoutPathSegment(
        keyId: String?,
        siblingIndex: Int,
        siblingKeysSeen: inout [String: Int]
    ) -> (segment: String, resolvedKey: String?) {
        if let rawK = keyId {
            let count = siblingKeysSeen[rawK, default: 0]
            siblingKeysSeen[rawK] = count + 1
            if count == 0 {
                return ("@\(rawK)", rawK)
            } else {
                let dup = "\(rawK)#dup\(count)"
                return ("@\(dup)", dup)
            }
        }
        return ("\(siblingIndex)", nil)
    }

    // MARK: - Pre-Layout Virtualize / VirtualRows Expansion

    internal func treeContainsVirtual(_ rootEl: borrowing El<State>) -> Bool {
        let flags = rootEl.subtreeTraits
        if !flags.contains(.uncheckedChildren) { return flags.contains(.virtual) }
        if rootEl.virtualEstimate != nil || rootEl.virtualRowsSource != nil || rootEl._cold?.virtualItemsSource != nil {
            return true
        }
        if let memo = rootEl.memoLayoutChildren, memo.matches(rootEl.children) {
            return memo.traits.contains(.virtual)
        }
        guard !rootEl.children.isEmpty else { return false }
        var stack = rootEl.children
        while let cur = stack.popLast() {
            if cur.virtualEstimate != nil || cur.virtualRowsSource != nil || cur._cold?.virtualItemsSource != nil {
                return true
            }
            if let memo = cur.memoLayoutChildren, memo.matches(cur.children) {
                if memo.traits.contains(.virtual) { return true }
                continue
            }
            if !cur.children.isEmpty {
                stack.append(contentsOf: cur.children)
            }
        }
        return false
    }

    @inline(never)
    internal func expandVirtualSubtrees(
        in rootEl: El<State>,
        remountRowCache: [String: [String: CachedVirtualRow]]? = nil,
        rowReuseMode: VirtualRowReuseMode = .none,
        memoGeometry: @autoclosure () -> MemoGeometry = MemoGeometry(),
        memoEnvHash: UInt64 = MemoScope.activeEnvHash,
        memoPass: UInt64 = 0,
        isReorderPermitted: Bool = true,
        pinBottom: Bool = false,
        spreadPinned: Bool = false,
        budgetFresh: Bool = false,
        retry: Bool = false,
        bypassBudget: Bool = false,
        forceAll: Bool = false
    ) -> (root: El<State>, context: VirtualExpansionContext) {
        var ctx = VirtualExpansionContext(pinBottom: pinBottom, spreadPinned: spreadPinned,
                                          budgetFresh: budgetFresh, retry: retry)
        retainedRegions.hasRowRegions = false
        portals.virtualRows = false
        activeVirtualPaths.removeAll(keepingCapacity: true)
        wideScrollLayouts.removeAll(keepingCapacity: true)
        guard treeContainsVirtual(rootEl) else {
            return (rootEl, ctx)
        }
        if rowReuseMode == .remount {
            // Planning clears every list, including lists after the one that may fall back.
            for source in virtualSelectionSources.values {
                source.pinnedRows.rows.removeAll(keepingCapacity: true)
            }
        }
        var expanded = rootEl
        if treeContainsVirtualItems(expanded) {
            materializeVirtualItemsTree(
                &expanded,
                path: expanded.keyId.map { "/@\($0)" } ?? "/0",
                enclosingScrollPath: nil,
                viewportHeight: fitHeight ? .infinity : viewport.y,
                remount: rowReuseMode == .remount, context: &ctx
            )
            if ctx.remountHitNestedVirtual { return (rootEl, ctx) }
        }
        var rootSeen: [String: Int] = [:]
        walkVirtualSubtrees(
            &expanded,
            parentPath: "",
            siblingIndex: 0,
            siblingKeysSeen: &rootSeen,
            scrollPath: nil,
            scrollStickBottom: false,
            scrollAnchor: false,
            remountRowCache: remountRowCache,
            rowReuseMode: rowReuseMode,
            inReusableRegion: false,
            regionEnvHash: 0,
            memoGeometry: memoGeometry(),
            memoEnvHash: memoEnvHash,
            memoPass: memoPass,
            scrollEstHeight: nil,
            availableHeight: fitHeight ? .infinity : viewport.y,
            isReorderPermitted: isReorderPermitted,
            bypassBudget: bypassBudget,
            forceAll: forceAll,
            ctx: &ctx
        )
        return (expanded, ctx)
    }

    internal func walkVirtualSubtrees(
        _ el: inout El<State>,
        parentPath: String,
        siblingIndex: Int,
        siblingKeysSeen: inout [String: Int],
        scrollPath: String?,
        scrollStickBottom: Bool,
        scrollAnchor: Bool,
        remountRowCache: [String: [String: CachedVirtualRow]]?,
        rowReuseMode: VirtualRowReuseMode,
        inReusableRegion: Bool,
        regionEnvHash: UInt64,
        memoGeometry: MemoGeometry,
        memoEnvHash: UInt64,
        memoPass: UInt64,
        scrollEstHeight: Float?,
        availableHeight: Float,
        isReorderPermitted: Bool,
        bypassBudget: Bool,
        forceAll: Bool,
        soleScrollChild: Bool = false,
        ctx: inout VirtualExpansionContext
    ) {
        let (segment, _) = layoutPathSegment(
            keyId: el.storageKeyId,
            siblingIndex: siblingIndex,
            siblingKeysSeen: &siblingKeysSeen
        )
        let path = el.portalMeta?.path(el.storageKeyId)
            ?? (parentPath.isEmpty ? (el.storageKeyId.map { "/@\($0)" } ?? "/0") : "\(parentPath)/\(segment)")

        if let source = el._cold?.virtualItemsSource?.window {
            let active = rowReuseMode == .remount ? beginViewPlan() : nil
            expandWindowedItems(&el, source: source, path: path, remount: rowReuseMode == .remount,
                forceAll: forceAll, geometry: memoGeometry, envHash: memoEnvHash, pass: memoPass, context: &ctx)
            active?.attributeViewFailure(to: path)
            if ctx.remountHitNestedVirtual { return }
            // Ordinary item subtrees need no further virtual traversal.
            if ctx.itemPlans[path]?.mounted.values.contains(where: { $0.nested }) != true { return }
        } else if el.virtualEstimate == nil, el.virtualRowsSource == nil,
           let memo = el.memoLayoutChildren, memo.matches(el.children), !memo.traits.contains(.virtual) {
            return
        }

        let nodeInReusableRegion = el.memoRegionReused ? true : inReusableRegion
        let nodeRegionEnvHash = el.memoRegionReused ? el.memoRegionEnvHash : regionEnvHash

        var nextScrollPath = scrollPath
        var nextStickBottom = scrollStickBottom
        var nextScrollAnchor = scrollAnchor
        let bound = virtualHeightBound(el.layout, available: availableHeight)
        var nextEstHeight = scrollEstHeight
        if !el.layout.scrollAxes.isEmpty {
            nextScrollPath = path
            nextStickBottom = el.layout.stickBottom
            nextScrollAnchor = el.scrollAnchorEnabled
            nextEstHeight = bound.isFinite ? bound : nil
            noteVirtualScrollFrame(el, path: path, ctx: &ctx)
        }

        if el.virtualEstimate != nil || el.virtualRowsSource != nil {
            let active = rowReuseMode == .remount ? beginViewPlan() : nil
            expandSingleVirtualNode(
                &el,
                path: path,
                nextScrollPath: nextScrollPath,
                nextStickBottom: nextStickBottom,
                nextScrollAnchor: nextScrollAnchor,
                remountRowCache: remountRowCache,
                rowReuseMode: rowReuseMode,
                inReusableRegion: nodeInReusableRegion,
                regionEnvHash: nodeRegionEnvHash,
                memoGeometry: memoGeometry,
                memoEnvHash: memoEnvHash,
                memoPass: memoPass,
                scrollEstHeight: nextEstHeight,
                availableHeight: bound,
                isReorderPermitted: isReorderPermitted,
                bypassBudget: bypassBudget,
                forceAll: forceAll,
                soleScrollChild: soleScrollChild && nextScrollPath == parentPath,
                ctx: &ctx
            )
            active?.attributeViewFailure(to: path)
            return
        }

        guard !el.children.isEmpty else { return }
        let bounds = VirtualChildBounds.compute(style: el.layout, scrolls: el.layout.scrollAxes.contains(.vertical), bound: bound, children: el.children)
        var childSeen: [String: Int] = [:]
        let sole = el.layout.scrollAxes.contains(.vertical)
            && el.children.lazy.filter { !$0.layout.isAbsolute && !$0.layout.displayNone }.prefix(2).count == 1
        for idx in el.children.indices {
            let childBound = bounds.of(el.children[idx])
            let onlyContent = sole && !el.children[idx].layout.isAbsolute && !el.children[idx].layout.displayNone
            walkVirtualSubtrees(
                &el.children[idx],
                parentPath: path,
                siblingIndex: idx,
                siblingKeysSeen: &childSeen,
                scrollPath: nextScrollPath,
                scrollStickBottom: nextStickBottom,
                scrollAnchor: nextScrollAnchor,
                remountRowCache: remountRowCache,
                rowReuseMode: rowReuseMode,
                inReusableRegion: nodeInReusableRegion,
                regionEnvHash: nodeRegionEnvHash,
                memoGeometry: memoGeometry,
                memoEnvHash: memoEnvHash,
                memoPass: memoPass,
                scrollEstHeight: nextEstHeight,
                availableHeight: childBound,
                isReorderPermitted: isReorderPermitted,
                bypassBudget: bypassBudget,
                forceAll: forceAll,
                soleScrollChild: onlyContent,
                ctx: &ctx
            )
            if ctx.remountHitNestedVirtual { return }
        }
    }

    @inline(never)
    private func expandSingleVirtualNode(
        _ el: inout El<State>,
        path: String,
        nextScrollPath: String?,
        nextStickBottom: Bool,
        nextScrollAnchor: Bool,
        remountRowCache: [String: [String: CachedVirtualRow]]?,
        rowReuseMode: VirtualRowReuseMode,
        inReusableRegion: Bool,
        regionEnvHash: UInt64,
        memoGeometry: MemoGeometry,
        memoEnvHash: UInt64,
        memoPass: UInt64,
        scrollEstHeight: Float?,
        availableHeight: Float,
        isReorderPermitted: Bool,
        bypassBudget: Bool,
        forceAll: Bool,
        soleScrollChild: Bool = false,
        ctx: inout VirtualExpansionContext
    ) {
        ctx.anyVirtualList = true
        activeVirtualPaths.insert(path)
        let active = virtualLists[path]
        let parked = active == nil ? recentVirtuals.lookup(path) : nil
        let rowReuseMode = parked == nil ? rowReuseMode : .none
        var vState = active ?? parked ?? RuntimeVirtualListState()
        prepareVirtualAxis(&el, path: path, scrollPath: nextScrollPath, rowReuseMode: rowReuseMode, vState: &vState, ctx: &ctx)
        let horizontal = vState.axis.horizontal
        let nextStickBottom = nextStickBottom && !horizontal
        vState.gap = horizontal ? virtualGapX(el.layout) : virtualGapY(el.layout)
        vState.overscanOverride = el._cold?.virtualOverscan
        let prevKeys = vState.lastKeys
        let isIndexed = (el.virtualRowsSource != nil)
        vState.captureA11ySetPositions(from: el, indexed: isIndexed)
        let est = el.effectiveVirtualEstimate

        let count: Int
        let keys: [String]
        if let src = el.virtualRowsSource {
            count = src.count
            let version = el.virtualRowsVersionHash
            // A remount uses the committed row source and unchanged state. A fresh view can also
            // declare a key version, otherwise verify its keys even when the count stayed the same.
            let sameKeySpace = src.byteExactKeys == vState.rowPlaces.byteExactKeys
            let retainedKeys = sameKeySpace && vState.isIndexed && count == prevKeys.count
                && (rowReuseMode == .remount || (version != nil && version == vState.lastKeysVersion))
            if vState.isIndexed, !vState.axis.isGrid, el._cold?.virtualRowsAppendOnly == true,
               version == vState.lastKeysVersion,
               let places = appendingVirtualItems(src, to: vState.rowPlaces,
                    mounted: vState.lastMountedRange, path: path) {
                vState.replaceRowPlaces(places)
            } else if !retainedKeys {
                if let changedKeys = src.changedKeys(state, previous: sameKeySpace ? prevKeys : nil) {
                    vState.replaceRowPlaces(virtualRowPlaces(changedKeys, previous: vState.rowPlaces, byteExactKeys: src.byteExactKeys, listPath: path, repairs: &ctx.duplicateKeys, warnings: &ctx.warnings))
                }
            }
            // A layout retry may pair the prior list's keys with this commit's new measurements.
            if vState.measuredByKey.places.keys != vState.lastKeys {
                vState.replaceRowPlaces(vState.rowPlaces)
            }
            keys = vState.lastKeys
            vState.lastKeysVersion = version
        } else {
            count = el.children.count
            var childKeys: [String] = []
            childKeys.reserveCapacity(count)
            var hadUnkeyed = false
            for (idx, child) in el.children.enumerated() {
                if let key = child.storageKeyId {
                    childKeys.append(key)
                } else {
                    hadUnkeyed = true
                    childKeys.append("__unkeyed_\(idx)")
                }
            }
            if hadUnkeyed {
                let message = "virtual stack at \"\(path)\" has unkeyed row children; give virtual rows stable keys"
                if !ctx.warnings.contains(message) {
                    ctx.warnings.append(message)
                }
                VirtualStackDiagnostics.warnOnce(site: "unkeyed-virtual:\(path)", message: message)
            }
            vState.replaceRowPlaces(virtualRowPlaces(childKeys, previous: vState.rowPlaces, listPath: path, repairs: &ctx.duplicateKeys, warnings: &ctx.warnings))
            keys = vState.lastKeys
            vState.lastKeysVersion = nil
        }

        let hasScroll = nextScrollPath != nil
        if !hasScroll {
            let message = "virtual stack at \"\(path)\" is not inside a scroll viewport; wrap it in .scroll(..) or set scrollY = true"
            if !ctx.warnings.contains(message) {
                ctx.warnings.append(message)
            }
            VirtualStackDiagnostics.warnOnce(site: "missing-scroll:\(path)", message: message)
        }
        let vpPath = nextScrollPath ?? path
        vState.noAnchor = el.excludesScrollAnchor || ctx.virtualScrollFrames[vpPath]?.noAnchor == true
        if vState.noAnchor { vState.lastAnchorKey = nil }
        let oldVpH = hasScroll ? vState.axisMain(scrollViewportSizes[vpPath]) : nil
        let oldRootH = flatNodes.first.map { vState.axisExtent($0.targetRect) }
        // A fixed-size root can be smaller than its window for its whole
        // lifetime. Use the measured scrollport as overscan fills in to
        // avoid clamping the last row against the window’s edge.
        // On resize, predict a root-sized scrollport from its layout bound.
        let bound = horizontal
            ? (nextScrollPath.flatMap { ctx.virtualScrollFrames[$0]?.widthBound } ?? viewport.x)
            : (scrollEstHeight ?? viewport.y)
        var vpH: Float
        // On a restored list the viewport may be a flexible remainder
        // below unmeasured header chrome. A fixed new extent wins, and a
        // stale window, zoom, scale, locale or axis invalidates the seed.
        if let parked, !ctx.retry, let frame = ctx.virtualScrollFrames[vpPath],
           (oldVpH == nil || nodeByPath[vpPath] == nil),
           !(horizontal ? frame.fixedWidth : frame.fixedHeight),
           parked.axis.horizontal == horizontal, parked.measuredInWindow == viewport,
           parked.reconciliation.measuredEnvironment == virtualMeasureEnvironment,
           parked.lastMeasuredViewport.isFinite, parked.lastMeasuredViewport > 0 {
            vpH = max(1, min(bound, vState.axisMain(viewport), parked.lastMeasuredViewport))
        } else if pendingResizeRelayout, let oldVpH, let oldRootH,
           abs(vState.axisMain(viewport) - oldRootH) > 0.5, abs(oldVpH - oldRootH) < 0.5 {
            vpH = max(1, bound)
        } else {
            vpH = max(1, oldVpH ?? bound)
        }
        let isFirstMount = (scrollOffsets[vpPath] == nil && !wasPinnedToBottom.contains(vpPath))
        let touching = isTouchOwning(path: vpPath, horizontal: horizontal)
        let stickyPin = !touching && nextStickBottom && !scrollCommands.released.contains(vpPath) &&
            (ctx.pinBottom || isFirstMount || wasPinnedToBottom.contains(vpPath))

        // Resolve a virtual selection before choosing the mounted range. A
        // keyed row may be arbitrarily far outside the previous viewport.
        if el.isRevealSelected {
            let supplied: String??
            if isIndexed {
                supplied = el._cold?.virtualSelectedRow
                #if DEBUG
                if supplied == nil {
                    PerfWarn.revealSelectedOnVirtualRows(path: path, site: el.virtualizeSite)
                }
                #endif
            } else {
                supplied = .some(el.children.first(where: { $0.isFocusSelected })?.keyId)
            }
            if let selected = supplied {
                let changed: Bool
                if vState.rowPlaces.byteExactKeys, let selected, let old = vState.selectedRow {
                    changed = !selected.utf8.elementsEqual(old.utf8)
                } else {
                    changed = selected != vState.selectedRow
                }
                if changed {
                    vState.selectedRow = selected
                    if let selected, !isDispatchingHover && !suppressSelectionEffectsFromHoverCommit,
                       let index = vState.rowPlaces.index(ofAuthoredKey: selected) {
                        // Qualify the target row, not the scroll scope. The list's
                        // viewport is an ancestor outside the list itself. Keeping
                        // its path in the selector also separates sibling lists
                        // that use the same IDs, including byte-exact row keys.
                        let rowPath = "\(path)/@\(vState.rowPlaces.keys[index])"
                        pendingScrollReveals.append(.intoView(scope: nil, key: rowPath))
                    }
                }
            }
        }

        let hasPendingRevealForViewport = pendingScrollReveals.contains { req in
            Self.inScrollRevealScope(req.scope, path: path)
        }
        let isReorder = isReorderPermitted && !prevKeys.isEmpty && keys.count == prevKeys.count && keys != prevKeys
            && prevKeys.allSatisfy { vState.rowPlaces.index(of: $0) != nil }
        // A list in a row of another list windows against that list's viewport too (`nested`).
        vState.nested = Self.virtualListIsNested(path: path, scrollPath: vpPath, lists: activeVirtualPaths)
        vState.scrollPath = vpPath
        vState.viewport = vpH
        vState.padTop = horizontal ? el.layout.padding.left : el.layout.padding.top
        vState.padBottom = horizontal ? el.layout.padding.right : el.layout.padding.bottom
        vState.padLeft = el.layout.padding.left
        vState.padRight = el.layout.padding.right
        vState.setStickyHeaders(vState.axis.stickyRows(el.virtualStickyHeaderRows))
        var curOffsetY = vState.axisMain(scrollOffsets[vpPath]) ?? 0
        vState.setCamera(preciseScrollOffset(path: vpPath))
        let cross = horizontal ? (scrollEstHeight ?? viewport.y)
            : (nextScrollPath.flatMap { ctx.virtualScrollFrames[$0]?.widthBound } ?? viewport.x)
        if parked != nil, let previous = vState.measuredCross, previous != cross {
            vState.measuredByKey.invalidateAllMeasurements()
            vState.heightScans.removeAll()
        }
        vState.measuredCross = cross
        readVirtualHeightSources(
            el, list: &vState, previousKeys: prevKeys, remount: rowReuseMode == .remount,
            envHash: memoEnvHash, cross: cross,
            pass: memoPass, path: path, estimated: est, pinned: stickyPin && !vState.nested,
            forceAll: forceAll || parked != nil || resizeProportions[vpPath]?.enabled == true,
            allowOffscreen: !activeResizeSnap && !checkingLiveOnly
        )
        vState.measuredByKey.prepareOffsets(estimated: est, gap: vState.gap)
        let (prefix, total) = vState.computeOffsets(estimated: est)
        let scrolledSinceCommit = vState.lastCommittedCamera.map { abs($0 - (vState.camera ?? 0)) > 0.25 } ?? false
        // The viewport's own pin moves its offset; the list windows where that leaves it.
        let held = stickyPin
        let proportional = !resizeProportions.isEmpty && !held && !checkingLiveOnly
            && predictResizeOffset(&vState, path: path, indexed: isIndexed, total: prefix.extents.totalExtent)
        if proportional {
            curOffsetY = scrollOffsets[vpPath]?.y ?? 0
            vpH = vState.viewport
        }
        if held {
            // Only the viewport's own list follows its end; a nested list stands where it leaves it.
            if !vState.nested {
                let bottom = max(0, Double(vState.top) + Double(vState.padTop) + prefix.extents.totalExtent
                    + Double(vState.padBottom) - Double(vpH))
                if slice2State.scrollModes[vpPath]?.hand.laid != nil {
                    // The virtual window estimates its final position from natural
                    // row heights. Only the measured growth pass knows the current
                    // bottom. Writing the estimate to the live offset here would
                    // mistake a moving reader for one already at the collapse end.
                    var position = preciseScrollOffset(path: vpPath)
                    position.y = bottom
                    curOffsetY = Float(bottom)
                    vState.setCamera(position)
                } else {
                    curOffsetY = setPreciseScrollY(bottom, path: vpPath)
                    scrollOffsets[vpPath] = Vec2(scrollOffsets[vpPath]?.x ?? 0, curOffsetY)
                    vState.setCamera(preciseScrollOffset(path: vpPath))
                }
            }
            wasPinnedToBottom.insert(vpPath)
        }
        var (listOffsetY, listPinned) = vState.locate(curOffsetY, pinned: held, total: total)
        if !held, !proportional, !vState.noAnchor,
           !listPinned,
           !vState.passed,
           !isReorder,
           (touching || !scrolledSinceCommit),
           let anchorKey = vState.lastAnchorKey,
           !scrollRequestsState.ownsAnchor(vpPath),
           (touching || !directScrolledPaths.contains(vpPath)),
           !hasPendingRevealForViewport,
           let anchorIdx = vState.rowPlaces.index(of: anchorKey) {
            let start = Double(vState.padTop) + prefix.wide(anchorIdx)
            let expectedY = max(0, min(vState.maxOffset(viewport: vpH, prefix: prefix), start + Double(vState.lastAnchorLocalY)))
            // A held viewport may be outside either edge, whereas the
            // window used for selecting rows is bounded. Shift by the
            // anchor's content delta, never by the clamped visible offset.
            let delta = touching ? start - vState.lastAnchorPrefixY : expectedY - vState.preciseOffset(listOffsetY)
            if abs(delta) > 0.25 {
                let position = shiftScrollAnchor(path: vpPath, horizontal: horizontal, delta: delta)
                vState.setCamera(position)
                curOffsetY = Float(position[horizontal ? 0 : 1])
                (listOffsetY, listPinned) = vState.locate(curOffsetY, pinned: held, total: total)
            }
        }

        var pinned: Set<Int> = []
        if let fk = focusedKey, let fi = vState.axis.gridRow(revealing: fk, path: path) ?? vState.rowPlaces.index(ofAuthoredKey: fk) {
            pinned.insert(fi)
        }
        let destination = immediateVirtualDestination(vState, path: path, prefix: prefix, viewport: vpH, offset: listOffsetY)
        var windowOffsetY = vState.revealWindowOffset(row: destination, prefix: prefix, viewport: vpH, from: listOffsetY)
        if let destination { pinned.insert(destination) }
        for rev in scrollRequestsState.reveals where rev.viewport == vpPath {
            if case .approaching? = rev.glide?.phase { continue }
            if let ri = vState.axis.gridRow(revealing: rev.key, path: path) ?? Self.virtualRevealRow(rev.key, in: vState.rowPlaces, path: path) {
                pinned.insert(ri)
                let bottom = vState.rowEnd(ri + 1, prefix: prefix)
                if isFirstMount && bottom > windowOffsetY + vpH {
                    windowOffsetY = max(0, bottom - vpH)
                }
            }
        }

        pinned.formUnion(virtualRowsStillShowing(listPath: path, viewport: vpPath, keys: keys, mounted: vState.lastMountedRange))

        // A bottom request must see the measured tail, including rows whose
        // true heights differ from the estimate. Probe its mount here without
        // displacing the reader. The resulting extent determines the end of
        // the jump or the starting point two viewports shy of the end.
        let measureTail = probesVirtualTail(vState, viewport: vpPath, list: path)
        let mounted: Range<Int>
        let wantedMore: Bool
        let missing: Int
        if checkingLiveOnly && !vState.lastMountedRange.isEmpty {
            let lo = max(0, min(vState.lastMountedRange.lowerBound, count))
            let hi = max(lo, min(vState.lastMountedRange.upperBound, count))
            mounted = lo..<hi
            wantedMore = false
            missing = 0
        } else {
            // A snapped wheel jump can spend the overscan buffer faster
            // than the proactive fill budget replaces it. Use the ordinary
            // half-screen burst for this sample only, so small following
            // notches can reuse the mounted rows without a synthetic glide.
            let fastNotch = !horizontal && !wheelGlides &&
                abs(curOffsetY - (vState.lastCommittedOffsetY ?? curOffsetY)) >
                    vpH * RuntimeVirtualListState.indexedPacedBudgetMultiplier &&
                nodeByPath[vpPath].map { pixelSnapGlides.hasPendingRigidYSnap(flatNodes[$0].nodeId) } == true
            // A fresh anchored window lands its visible rows before paying
            // for offscreen rows. Never add above a reader who opted out of
            // anchoring while landing, as this would shift the next frame.
            let canDefer = isIndexed && !forceAll && !proportional && !listPinned
                && !measureTail && !vState.noAnchor
            // A first open (even an unprompted one), restored list or replaced
            // view also gets the small guard on the first four retries. A later
            // retry widens to the whole window to guarantee forward progress.
            let fresh = ctx.budgetFresh && (
                vState.lastMountedSnapshot?.mountedKeys.isEmpty != false || parked != nil || prevKeys != keys
            )
            let freshLanding = canDefer && fresh
            // A jump beyond all mounted rows starts a new window. Finish
            // hydrating both sides even if they reach the refill threshold
            // first, so small subsequent movements keep the mounted keys and
            // their row memos. An overlapping scroll retains ordinary pacing.
            let jumped = canDefer && !bypassBudget && !vState.lastMountedRange.isEmpty
                && !vState.deferredOverscan && vState.lastCommittedOffsetY != curOffsetY
                && !vState.lastMountedRange.overlaps(vState.visibleRange(
                    offset: windowOffsetY, viewport: vpH, prefix: prefix, count: count))
            // Only initial, non-landing startup keeps the original pinned
            // budget. Switching to a new tab takes one visible window first.
            let pinnedLanding = fresh && listPinned && !proportional && !measureTail
                && (ctx.spreadPinned || commitCount > 0)
            let continuing = !ctx.retry && vState.deferredOverscan && !forceAll && !measureTail
            vState.deferredOverscan = pinnedLanding || (listPinned && continuing)
                || (canDefer && (freshLanding || jumped || continuing))
            (mounted, wantedMore, missing) = vState.overscanWindow(
                offset: windowOffsetY,
                viewport: vpH,
                prefix: prefix,
                count: count,
                indexed: isIndexed,
                pinnedIndices: pinned,
                pinned: listPinned || measureTail,
                spreadPinned: pinnedLanding || freshLanding,
                estimated: est,
                retry: ctx.retry,
                estimateFromLimit: !horizontal && oldVpH == nil &&
                    ctx.virtualScrollFrames[vpPath]?.estimatesFromMaxHeight == true,
                bypassBudget: bypassBudget || proportional || measureTail,
                fastNotch: fastNotch,
                forceAll: forceAll
            )
        }
        // Track first visible anchor row for prepend/resize scroll preservation. A list pinned to
        // its end, or nested and wholly above the viewport's top, anchors nothing.
        let vis = vState.visibleRange(offset: listOffsetY, viewport: vpH, prefix: prefix, count: count)
        vState.rememberAnchor(vis, at: listOffsetY, prefix: prefix, pinned: listPinned || measureTail)
        vState.lastCommittedCamera = vState.camera

        if let window = vState.rebase(soleScrollChild: soleScrollChild, mounted: mounted, prefix: prefix) {
            wideScrollLayouts[vpPath] = window
        }
        vState.lastMountedRange = mounted
        vState.pinnedHeader = forceAll ? nil : vState.computePinnedHeader(mounted: mounted)
        vState.wantsMoreFrames = wantedMore
        vState.missingOverscanRows = missing
        vState.isIndexed = isIndexed
        vState.lastCommittedOffsetY = curOffsetY
        virtualLists[path] = vState
        if !isIndexed {
            PerfWarn.overbuilt(path: path, site: el.virtualizeSite, built: count, mounted: mounted.count)
        }

        var built: [El<State>] = []
        built.reserveCapacity(mounted.count + 2)
        let (topSpacerH, botSpacerH): (Float, Float) = vState.isRebased
            ? (0, 0) : vState.spacerHeights(mounted: mounted, prefix: prefix, total: total)
        if topSpacerH > 0 {
            built.append(Self.virtualAxisSpacer(key: "__v_top_spacer", extent: topSpacerH, horizontal: horizontal))
        }

        let mountedKeys = mounted.map { keys[$0] }
        let pinnedHeader = vState.pinnedHeader
        let pinnedTop = pinnedHeader.map { vState.padTop + Float(prefix.wide($0) - vState.layoutOrigin) }
        let currentMountedSnapshot = RuntimeVirtualListState.VirtualMountedSnapshot(
            mountedKeys: mountedKeys,
            range: mounted,
            topSpacerH: topSpacerH,
            botSpacerH: botSpacerH,
            padTop: vState.padTop,
            padBottom: vState.padBottom,
            pinnedHeader: pinnedHeader,
            pinnedTop: pinnedTop
        )
        let priorSnapshotMatches = (vState.lastMountedSnapshot == currentMountedSnapshot)
        ctx.listMeta.append(VirtualListMeta(
            listPath: path,
            scrollPath: vpPath,
            estimate: est,
            stickBottom: nextStickBottom,
            padTop: vState.padTop,
            indexed: isIndexed,
            mounted: currentMountedSnapshot
        ))

        let hasFocusedRow = !pinned.isEmpty || (focusedPath?.hasPrefix(path + "/") == true)
        let hasSelectionPin = hasUnmountedVirtualSelectionPin(listPath: path, places: vState.rowPlaces, mounted: mounted)
        let canReuseRows: Bool
        switch rowReuseMode {
        case .none:
            canReuseRows = false
        case .remount:
            canReuseRows = (remountRowCache != nil)
        case .rebuildRegion:
            // An outer memo can keep its list while an ancestor replaces
            // the scroll policy or cross bound. Check the last *committed*
            // owner, not a virtual window touched in an earlier probe.
            // Reselecting recursively below still gives every independent
            // inner viewport its own row range and deferred read set.
            if remountRowCache != nil, inReusableRegion, regionEnvHash == memoEnvHash,
               priorSnapshotMatches, !hasFocusedRow, !hasSelectionPin,
               let active, active.scrollPath == vpPath, active.axis.horizontal == horizontal,
               active.lastKeys == keys, let frame = ctx.virtualScrollFrames[vpPath],
               let owner = nodeByPath[vpPath], flatNodes.indices.contains(owner) {
                let previous = flatNodes[owner].el
                canReuseRows = previous.layout.scrollAxes == frame.axes
                    && (horizontal || previous.layout.stickBottom == nextStickBottom)
                    && previous.excludesScrollAnchor == frame.noAnchor
                    && previous.scrollResizeProportionEnabled == frame.resizeProportion
                    && (!frame.resizeProportion || resizeProportions[vpPath] == nil)
            } else {
                canReuseRows = false
            }
        }

        var selectionSource = VirtualSelectionSource(
            listPath: path,
            places: vState.rowPlaces,
            mounted: mounted,
            isIndexed: isIndexed,
            source: el.virtualRowsSource,
            storedChildren: isIndexed ? [] : el.children,
            scrollAxes: el.layout.scrollAxes
        )
        if rowReuseMode == .remount, let previous = virtualSelectionSources[path] {
            selectionSource.pinnedRows = previous.pinnedRows
        } else {
            // The replacement builders can acquire a resource owned by an offscreen
            // row in the previous tree. Release that list's rows before invoking them.
            virtualSelectionSources.removeValue(forKey: path)
        }
        ctx.selectionSources[path] = selectionSource
        let priorRowCache = remountRowCache?[path]
        // Row builders may run while focus collection holds exclusive
        // access to ctx. Publish their portal flag after that borrow ends.
        var sawRowPortal = false
        #if DEBUG
        let probeAppendedRows = el._cold?.virtualRowsAppendOnly == true && !vState.axis.isGrid
        let previouslyMounted = active?.lastMountedRange ?? 0..<0
        let previousCount = prevKeys.count
        #endif
        func buildRowInScope(_ source: VirtualRowSource<State>, at index: Int, scope: MemoBuildScope) -> CachedVirtualRow {
            scope.resetForVirtualRow()
            scope.virtualRow = (path, keys[index])
            #if DEBUG
            // A broken append promise in an offscreen row might evade all the
            // bounded probes. Diagnose the stale key when that row comes back.
            if probeAppendedRows, index < previousCount, !previouslyMounted.contains(index) {
                if let actual = source.storageKey(state, index, matching: keys[index]) {
                    PerfWarn.virtualRowsAppendBroken(path: path, index: index,
                        expected: VirtualRowKeyEncoding.authoredKey(keys[index]) ?? keys[index],
                        actual: VirtualRowKeyEncoding.authoredKey(actual) ?? actual)
                }
            }
            #endif
            let (row, tracked) = source.deferredReads?.record { source.buildContent(state, index) }
                ?? trackedReads { source.buildContent(state, index) }
            let topReads = scope.topLevelReads
            if let deferred = source.deferredReads {
                deferred.insert(topReads.including(tracked), at: index)
            } else if !topReads.isEmpty || !tracked.isEmpty {
                self.memo.appendViewReads(topReads.including(tracked), pass: memoPass)
            }
            let rowKey = keys[index]
            // Always run the builder to observe dependencies and current modifiers.
            // An unchanged, read-free memo can keep the cached root identity too.
            if let prev = priorRowCache?[rowKey],
               !retainedRegions.hasRowRegions,
               prev.matches(row),
               prev.envHash == memoEnvHash,
               prev.providedIDs == source.providedIDs,
               topReads.isEmpty, tracked.isEmpty,
               prev.reads.isEmpty, prev.trackedReads.isEmpty,
               prev.el.storageKeyId == rowKey,
               prev.memoIds == scope.allTouchedScopedIds {
                return prev
            }
            var keyedRow = source.keyed(row.element, storageKey: rowKey)
            // A newly entering host forces a full build below. Avoid running
            // its callback speculatively before deciding to abandon this pass.
            let retained = rowReuseMode != .remount && expandRetainedRow(&keyedRow)
            // Compute descendant traits as part of the normal seal. This
            // avoids an extra tree walk for every freshly built, unbound row.
            if keyedRow.memoLayoutChildren?.matches(keyedRow.children) != true,
               !keyedRow.children.isEmpty || keyedRow.memoLayoutChildren != nil {
                keyedRow.sealMemo()
            }
            if keyedRow._cold?.handlersBox?.value.onPathBind != nil ||
                keyedRow.memoLayoutChildren?.traits.contains(.pathBinding) == true {
                bindAuthoredPaths(&keyedRow, path: path + "/@" + rowKey)
                // A root callback may have added children to a leaf.
                if keyedRow.memoLayoutChildren == nil, !keyedRow.children.isEmpty {
                    keyedRow.sealMemo()
                }
            }
            return CachedVirtualRow(el: keyedRow, memoizedRootOwner: row.owner, layoutProjection: row.layoutProjection, memoIds: scope.allTouchedScopedIds,
                                    containsVirtual: treeContainsVirtual(keyedRow), reusableForRelayout: !retained && Self.hasReusableRowGeometry(keyedRow),
                                    reads: topReads, trackedReads: tracked, envHash: memoEnvHash, providedIDs: source.providedIDs)
        }
        func buildRow(_ source: VirtualRowSource<State>, at index: Int) -> CachedVirtualRow {
            MemoScope.withVirtualListScope(cache: self.memo, envHash: memoEnvHash, geometry: memoGeometry, pass: memoPass) { scope in
                buildRowInScope(source, at: index, scope: scope)
            }
        }
        func offscreenRow(_ index: Int) -> El<State>? {
            offscreenRowElement(source: selectionSource, at: index) { source in buildRow(source, at: index).el }
        }
        if !isIndexed && rowReuseMode != .remount {
            // Stored rows are already built. A view may put a new focus request on a
            // culled editor, including one in a newly disabled subtree. Preserve the
            // lens for commit-time writeback without instantiating any indexed rows.
            for i in selectionSource.storedChildren.indices where !mounted.contains(i) {
                let row = selectionSource.storedChildren[i]
                guard !row.children.isEmpty || row.hasEditLens else { continue }
                var seen: [String: Int] = [:]
                collectVirtualInputs(
                    in: row, parentPath: path, siblingIndex: i, siblingKeysSeen: &seen,
                    rowKey: selectionSource.places.keys[i], targetPath: focusedPath,
                    targetKey: focusedKey, out: &ctx.virtualInputs
                )
            }
        } else if focusedPath != nil || focusedKey != nil {
            collectOffscreenFocusedVirtualInputs(source: selectionSource, buildRow: offscreenRow, ctx: &ctx)
        }
        if rowReuseMode == .remount {
            // A focused pinned row was collected above; offscreenRowElement reuses it.
            for key in virtualSelectionPinnedRows(path) {
                if let index = selectionSource.places.index(of: key), !mounted.contains(index) {
                    _ = offscreenRow(index)
                }
            }
        }
        var nestedRows: [(index: Int, reused: Bool)] = []
        let previousRows = canReuseRows ? remountRowCache?[path] : nil
        var nextRows = Dictionary<String, CachedVirtualRow>(minimumCapacity: isIndexed ? mounted.count : 0)
        // The pinned sticky header (above the window) mounts first, out of flow (4cea3d170).
        let mountedOrder: [Int] = pinnedHeader.map { [$0] + Array(mounted) } ?? Array(mounted)
        let headerPin = pinnedTop.map { (top: $0, padLeft: vState.padLeft, padRight: vState.padRight) }
        let priorPinnedHeader = vState.lastMountedSnapshot?.pinnedHeader
        if isIndexed {
            let rowSource = el.virtualRowsSource!
            MemoScope.withVirtualListScope(cache: self.memo, envHash: memoEnvHash, geometry: memoGeometry, pass: memoPass) { scope in
                for i in mountedOrder {
                    let rowKey = keys[i]
                    var rowEl: El<State>
                    var didReuseRow = false
                    let entry: CachedVirtualRow
                    if let reused = previousRows?[rowKey],
                       reused.reusableForRelayout ||
                           (rowReuseMode == .remount && !reused.containsVirtual && reused.hasRetainedRegion),
                       reused.providedIDs == rowSource.providedIDs,
                       reused.holds(against: memoGeometry, envHash: memoEnvHash) {
                        self.memo.touchEntries(ids: reused.memoIds, pass: memoPass)
                        if let deferred = rowSource.deferredReads {
                            deferred.insert(reused.reads.including(reused.trackedReads), at: i)
                        } else if !reused.reads.isEmpty || !reused.trackedReads.isEmpty {
                            self.memo.appendViewReads(reused.reads.including(reused.trackedReads), pass: memoPass)
                        }
                        reused.reads.replayWallWakes(into: memoGeometry.wallClock)
                        reused.trackedReads.read()
                        entry = reused
                        didReuseRow = true
                    } else {
                        let row = buildRowInScope(rowSource, at: i, scope: scope)
                        if rowReuseMode == .remount { ctx.rebuiltWindows.insert(path) }
                        if rowReuseMode == .remount && row.containsVirtual {
                            noteRemountBlocked(list: path, row: row.el)
                            ctx.remountHitNestedVirtual = true
                            return
                        }
                        entry = row
                    }
                    let rowTraits = entry.el.memoLayoutChildren?.traits
                    let hasPopup = entry.el._cold?.portalData?.entries.isEmpty == false || rowTraits?.contains(.portal) == true
                    let hasRegion = entry.hasRetainedRegion
                    if hasPopup || hasRegion {
                        // Relocation happens after row expansion from the
                        // unmodified, keyed source. A portal can therefore
                        // use a remount with a full layout solve.
                        if hasRegion && rowReuseMode == .remount && !didReuseRow {
                            noteRemountBlocked(list: path, row: entry.el)
                            ctx.remountHitNestedVirtual = true
                            return
                        }
                        if hasPopup { sawRowPortal = true }
                        if hasRegion { retainedRegions.hasRowRegions = true }
                    }
                    nextRows[rowKey] = (i == pinnedHeader || i == priorPinnedHeader) ? entry.pinnedOutOfFlow() : entry
                    rowEl = entry.el
                    if !entry.keysClean {
                        let repaired = KeyDiagnostics.repair(rowEl, at: "\(path)/@\(rowKey)", onDuplicate: {
                            ctx.duplicateKeys.append($0)
                        }) { ctx.keyRenames.append($0) }
                        ctx.keyDiagnostics.append(contentsOf: repaired.warnings)
                        rowEl = repaired.tree
                    }
                    if entry.containsVirtual { nestedRows.append((built.count, didReuseRow)) }
                    if i == pinnedHeader {
                        rowEl.prepareStickyRow(pinnedOutOfWindow: headerPin)
                    } else if vState.isStickyHeader(i) {
                        rowEl.prepareStickyRow(pinnedOutOfWindow: nil)
                    }
                    vState.recordAnchorExclusions(row: i, element: rowEl)
                    built.append(rowEl)
                }
            }
            if ctx.remountHitNestedVirtual { return }
            if let deferred = rowSource.deferredReads {
                // This also trims dependencies from speculative windows when
                // measurement settles on a smaller set of live rows.
                let pinnedRows = virtualSelectionPinnedRows(path).compactMap { selectionSource.places.index(of: $0) }
                deferred.retain { mounted.contains($0) || $0 == pinnedHeader || pinnedRows.contains($0) }
            }
        } else {
            for i in mountedOrder {
                let rowKey = keys[i]
                var rowEl = el.children[i]
                if expandRetainedRow(&rowEl, preflight: rowReuseMode == .remount) {
                    if rowReuseMode == .remount {
                        noteRemountBlocked(list: path, row: rowEl)
                        ctx.remountHitNestedVirtual = true
                        return
                    }
                    retainedRegions.hasRowRegions = true
                    let rowPath = "\(path)/@\(rowKey)"
                    if !KeyDiagnostics.storageIsClean(rowEl) {
                        let repaired = KeyDiagnostics.repair(rowEl, at: rowPath, onDuplicate: {
                            ctx.duplicateKeys.append($0)
                        }) { ctx.keyRenames.append($0) }
                        ctx.keyDiagnostics.append(contentsOf: repaired.warnings)
                        rowEl = repaired.tree
                    }
                    if Self.authoredTraits(rowEl).bindings { bindAuthoredPaths(&rowEl, path: rowPath) }
                }
                if Self.authoredTraits(rowEl).portals { sawRowPortal = true }
                let containsVirtual = treeContainsVirtual(rowEl)
                if rowEl.storageKeyId != rowKey {
                    rowEl.assignStoredKey(rowKey, authored: VirtualRowKeyEncoding.authoredKey(rowKey))
                }
                if containsVirtual { nestedRows.append((built.count, false)) }
                if i == pinnedHeader {
                    rowEl.prepareStickyRow(pinnedOutOfWindow: headerPin)
                } else if vState.isStickyHeader(i) {
                    rowEl.prepareStickyRow(pinnedOutOfWindow: nil)
                }
                vState.recordAnchorExclusions(row: i, element: rowEl)
                built.append(rowEl)
            }
        }
        if sawRowPortal {
            portals.virtualRows = true
            ctx.hasPortals = true
        }
        // A freshly built row may have excluded itself. Re-anchor before
        // the first measurement so its height cannot drive compensation.
        if !vState.excludedAnchorKeys.isEmpty || virtualLists[path]?.excludedAnchorKeys.isEmpty == false {
            vState.rememberAnchor(vis, at: listOffsetY, prefix: prefix, pinned: listPinned)
            virtualLists[path] = vState
        }

        if !nextRows.isEmpty { ctx.builtVirtualRows[path] = nextRows }
        if botSpacerH > 0 {
            built.append(Self.virtualAxisSpacer(key: "__v_bot_spacer", extent: botSpacerH, horizontal: horizontal))
        }
        if !nestedRows.isEmpty {
            let bounds = VirtualChildBounds.compute(style: el.layout, scrolls: el.layout.scrollAxes.contains(.vertical),
                                                    bound: availableHeight, children: built)
            var rowSeenKeys: [String: Int] = [:]
            for nested in nestedRows {
                let childBound = bounds.of(built[nested.index])
                walkVirtualSubtrees(
                    &built[nested.index],
                    parentPath: path,
                    siblingIndex: nested.index,
                    siblingKeysSeen: &rowSeenKeys,
                    scrollPath: nextScrollPath,
                    scrollStickBottom: nextStickBottom,
                    scrollAnchor: nextScrollAnchor,
                    remountRowCache: remountRowCache,
                    rowReuseMode: rowReuseMode,
                    inReusableRegion: nested.reused ? inReusableRegion : false,
                    regionEnvHash: nested.reused ? regionEnvHash : 0,
                    memoGeometry: memoGeometry,
                    memoEnvHash: memoEnvHash,
                    memoPass: memoPass,
                    scrollEstHeight: scrollEstHeight,
                    availableHeight: childBound,
                    isReorderPermitted: isReorderPermitted,
                    bypassBudget: bypassBudget,
                    forceAll: forceAll,
                    ctx: &ctx
                )
                if ctx.remountHitNestedVirtual { return }
            }
        }
        el.children = built
        el.virtualRowsSource = nil
    }

    /// Collects `editLens` inputs in rows of virtual list `path` scrolled out of the mounted window
    /// so the focused field survives being unmounted. Split out of `expandSingleVirtualNode` so its
    /// temporaries don't enlarge that frame on the row-build path (debug stack depth).
    @inline(never)
    private func collectOffscreenFocusedVirtualInputs(
        source: VirtualSelectionSource,
        buildRow: (Int) -> El<State>?,
        ctx: inout VirtualExpansionContext
    ) {
        let path = source.listPath
        if focusedKey == nil {
            guard let fp = focusedPath, fp.hasPrefix(path + "/") else { return }
        }
        let places = source.places
        let mounted = source.mounted
        let keys = places.keys
        var candidateIndices: [Int] = []
        if let fp = focusedPath, fp.hasPrefix(path + "/") {
            if let row = places.row(containing: fp, below: path), !mounted.contains(row.rowIndex) {
                candidateIndices.append(row.rowIndex)
            } else if let prev = virtualInputs[fp], let i = places.index(of: prev.rowKey), !mounted.contains(i) {
                candidateIndices.append(i)
            }
        }
        if candidateIndices.isEmpty && !source.isIndexed {
            for i in keys.indices where !mounted.contains(i) {
                candidateIndices.append(i)
            }
        }
        for i in candidateIndices {
            guard let offEl = buildRow(i) else { continue }
            var seen: [String: Int] = [:]
            collectVirtualInputs(
                in: offEl,
                parentPath: path,
                siblingIndex: i,
                siblingKeysSeen: &seen,
                rowKey: keys[i],
                targetPath: focusedPath,
                targetKey: focusedKey,
                out: &ctx.virtualInputs
            )
        }
    }

    /// Top/bottom spacer standing in for unmounted virtual rows (kept out of line, see above).
    @inline(never)
    private static func virtualSpacer(key: String, height: Float) -> El<State> {
        El<State>().key(key).wFull().h(height)
    }

    internal func collectVirtualInputs(
        in el: El<State>,
        parentPath: String,
        siblingIndex: Int,
        siblingKeysSeen: inout [String: Int],
        rowKey: String,
        targetPath: String?,
        targetKey: String?,
        out: inout [String: VirtualInputEntry],
        inheritedLocal: Bool? = nil,
        blocked: Bool = false,
        readOnly: Bool = false,
        secureAncestor: Bool = false,
        listPath: String? = nil,
        ancestorKeys: () -> [String] = { [] }
    ) {
        let local = el.localOnlyOverride ?? inheritedLocal
        let blocked = blocked || el.isInert || el.layout.displayNone || el.a11yDisabled || el.opacity <= 0.001
        let readOnly = readOnly || el.a11yReadOnly
        let (seg, resolvedKey) = layoutPathSegment(
            keyId: el.storageKeyId,
            siblingIndex: siblingIndex,
            siblingKeysSeen: &siblingKeysSeen
        )
        let path = el.portalMeta?.path(el.storageKeyId) ?? "\(parentPath)/\(seg)"
        let publicKey = el.authoredByteExactKey ?? resolvedKey ?? el.keyId
        func keyChain() -> [String] {
            var keys = ancestorKeys()
            if let publicKey { keys.append(publicKey) }
            return keys
        }
        let owner = listPath ?? parentPath
        if el.hasEditLens, let lens = el.handlers.activeEditLens(in: state),
           path == targetPath || targetKey.map({ matchesAuthoredKey(publicKey, $0) }) == true || lens.get(state).focused {
            var field = local.map { el.localOnly($0) } ?? el
            if blocked || el.focusOptOut { field.a11yDisabled = true }
            if readOnly { field.a11yReadOnly = true }
            out[path] = VirtualInputEntry(path: path, key: publicKey, rowKey: rowKey, el: field,
                                          listPath: owner, rowFocusKeys: keyChain().reversed(),
                                          secureAncestor: secureAncestor)
        }
        var childSeen: [String: Int] = [:]
        for idx in el.children.indices {
            collectVirtualInputs(
                in: el.children[idx],
                parentPath: path,
                siblingIndex: idx,
                siblingKeysSeen: &childSeen,
                rowKey: rowKey,
                targetPath: targetPath,
                targetKey: targetKey,
                out: &out,
                inheritedLocal: local,
                blocked: blocked,
                readOnly: readOnly,
                secureAncestor: secureAncestor || el.isSecure,
                listPath: owner,
                ancestorKeys: keyChain
            )
        }
    }

    // MARK: - GrowthStack & FoldGlide

    private func recordGrowthStack(_ el: El<State>, path: String) {
        let prevStack = kitHooks.growthStacks[path]
        var nextStack = prevStack ?? KitGrowthStackState()
        nextStack.isNewStack = (prevStack == nil)
        nextStack.spacerPaths.removeAll(keepingCapacity: true)

        var newChildSegs: [String] = []
        var childSeen: [String: Int] = [:]
        for (cIdx, child) in el.children.enumerated() {
            let (cSeg, _) = layoutPathSegment(keyId: child.storageKeyId, siblingIndex: cIdx, siblingKeysSeen: &childSeen)
            let isSpacer = (child.keyId == "__v_top_spacer" || child.keyId == "__v_bot_spacer") || child.isKitVirtualSpacer
            if !isSpacer {
                newChildSegs.append(cSeg)
            }
        }
        // RuntimeGrowthStackState (`growthStacks`) handles closing holds, foldGlide shuts, and monotonic runs.
        nextStack.order = newChildSegs
        nextStack.closing.removeAll()
        kitHooks.growthStacks[path] = nextStack
    }

    internal func syncClosingGrowthFrames(on scene: inout Scene) {
        guard !kitHooks.growthStacks.isEmpty else { return }
        for stack in kitHooks.growthStacks.values {
            for closing in stack.closing.values {
                guard let spacerPath = stack.spacerPaths[closing.nodeId],
                      let spacerIdx = nodeByPath[spacerPath] else {
                    continue
                }
                let spacerLocal = flatNodes[spacerIdx].localRect
                let orig = closing.originalLocalRect
                let shifted = MotionRect.fromXYWH(orig.x, spacerLocal.y, orig.width, orig.height)
                if var snap = exitingSnapshots[closing.nodeId] {
                    snap.localRect = shifted
                    exitingSnapshots[closing.nodeId] = snap
                }
                scene.setFrame(closing.nodeId, shifted, .instant)
            }
        }
    }

    private func findHeldFoldHeaderBottom(
        rowEl: El<State>,
        rowRes: LayoutEngine.ResultNode,
        rowPath: String,
        parentWorldY: Float,
        inheritedScale: Float
    ) -> (path: String, bottomWorld: Float, stuck: Float)? {
        guard scrollRequestsState.hasKeeps else { return nil }
        let rowPrefix = rowPath + "/"
        guard let hold = scrollRequestsState.keeps.compactMap(\.hold).first(where: { $0.path.hasPrefix(rowPrefix) }) else {
            return nil
        }
        let stuck = stuckShiftsByPath[hold.path]?.y ?? 0
        guard stuck > 0.5 else { return nil }

        func findHeader(el: El<State>, res: LayoutEngine.ResultNode, parentPath: String, siblingIndex: Int,
                        siblingKeysSeen: inout [String: Int], parentY: Float, scale: Float,
                        inNestedStack: Bool = false) -> Float? {
            let (seg, _) = layoutPathSegment(keyId: el.storageKeyId, siblingIndex: siblingIndex, siblingKeysSeen: &siblingKeysSeen)
            let p = el.portalMeta?.path(el.storageKeyId)
                ?? (parentPath.isEmpty ? (el.storageKeyId.map { "/@\($0)" } ?? "/0") : "\(parentPath)/\(seg)")
            let myScale = scale * el.scale.y
            let myY = parentY + res.layout.localRect.y * scale
            if p == hold.path {
                return myY + res.layout.localRect.height * myScale
            }
            if hold.path.hasPrefix(p + "/") && el.children.count == res.children.count {
                var childSeen: [String: Int] = [:]
                for i in 0..<el.children.count {
                    if let found = findHeader(
                        el: el.children[i],
                        res: res.children[i],
                        parentPath: p,
                        siblingIndex: i,
                        siblingKeysSeen: &childSeen,
                        parentY: myY,
                        scale: myScale,
                        inNestedStack: !el.hasInstantChanges && virtualGrowthSpec(el, path: p) != nil
                    ) {
                        // If both closing folds end at this header, only the inner
                        // one lifts it. Its cut will shorten every enclosing fold.
                        let target = res.layout.localRect.height
                        if inNestedStack, el.foldGlideSpec != nil,
                           target * myScale <= found - myY + 0.5 * myScale,
                           let old = growthRows["fold:" + p],
                           target < old.track.target - 1e-4, old.track.h > target + 0.01 {
                            return nil
                        }
                        return found
                    }
                }
            }
            return nil
        }

        guard rowEl.children.count == rowRes.children.count else { return nil }
        var seen: [String: Int] = [:]
        for i in 0..<rowEl.children.count {
            if let bot = findHeader(
                el: rowEl.children[i],
                res: rowRes.children[i],
                parentPath: rowPath,
                siblingIndex: i,
                siblingKeysSeen: &seen,
                parentY: parentWorldY,
                scale: inheritedScale
            ) {
                return (hold.path, bot, stuck)
            }
        }
        return nil
    }

    /// An unpinned reader sees settled rows. Newly revealed rows may animate
    /// once they enter the committed window, and an active reveal can finish
    /// motion it was already following.
    private struct GrowthStackMode {
        var reader = false
        var revealedNow = false
        var revealing = false
        var resized = false
        var instant = false
        var reading: Bool { reader && !revealedNow }
    }

    struct FoldLeadingHeader {
        let path: String
        let top: Float
        let inset: Float
    }

    /// A sticky header can move independently of a rising fold only if
    /// every intervening container spans the body and leaves it unclipped.
    internal func foldLeadingTopHeader(
        in row: El<State>, layout: LayoutEngine.ResultNode, path: String
    ) -> FoldLeadingHeader? {
        let borderBottom = row.layout.borderLayout
            ? TaffyBridge.snappedBorderSides(row.borderSides ?? .all(row.borderWidth), pixelScale: pixelScale).bottom
            : row.layout.border.bottom
        let contentBottom = layout.layout.localRect.height - row.layout.padding.bottom - borderBottom - 0.5
        var parent = row
        var current = layout
        var parentPath = path
        var top: Float = 0
        while parent.children.count == current.children.count {
            var seen: [String: Int] = [:]
            var found = false
            for index in parent.children.indices {
                let child = parent.children[index]
                let childLayout = current.children[index]
                let rect = childLayout.layout.localRect
                let (segment, _) = layoutPathSegment(keyId: child.storageKeyId,
                                                     siblingIndex: index, siblingKeysSeen: &seen)
                guard !child.layout.isAbsolute && !child.layout.displayNone else { continue }
                let childPath = child.portalMeta?.path(child.storageKeyId) ?? parentPath + "/" + segment
                if case .top(let inset) = child.layout.sticky {
                    let tail = child.stickyConfig?.tail == true
                    return FoldLeadingHeader(path: childPath, top: top + rect.y, inset: tail ? inset - rect.height : inset)
                }
                guard rect.height > 0.5 else { continue }
                guard child.layout.scrollAxes.isEmpty, child.growthSpec == nil,
                      !(child.layout.clipOverflow || child.clipFade != nil) || child.childClipAxes == .x,
                      child.clipRadius == nil, child.clipCorners == nil,
                      top + rect.bottom >= contentBottom else { return nil }
                top += rect.y
                parentPath = childPath
                parent = child
                current = childLayout
                found = true
                break
            }
            if !found { break }
        }
        return nil
    }

    /// Use the current presented stack heights. Layout already knows the
    /// final height of an opening row and cannot by itself report the spare
    /// room into which it should glide.
    private func foldViewportSpare(
        _ viewport: El<State>, layout: LayoutEngine.ResultNode, path: String
    ) -> Float {
        guard viewport.children.count == layout.children.count else { return 0 }
        var seen: [String: Int] = [:]
        var bottom: Float = 0
        for index in viewport.children.indices {
            let child = viewport.children[index]
            let rect = layout.children[index].layout.localRect
            let (segment, _) = layoutPathSegment(keyId: child.storageKeyId, siblingIndex: index, siblingKeysSeen: &seen)
            guard !child.layout.isAbsolute && !child.layout.displayNone else { continue }
            let childPath = child.portalMeta?.path(child.storageKeyId) ?? path + "/" + segment
            var extent = rect.height
            if let stack = growthStacks[childPath] {
                // Preserve padding, borders, virtual spacers and gaps.
                var presented = Double(extent)
                for key in stack.order {
                    guard let row = growthRows[key] else { continue }
                    presented += Double(row.track.h) - Double(stack.closing[key] == nil ? row.naturalHeight : 0)
                }
                extent = Float(presented)
            }
            bottom = max(bottom, rect.y + extent)
        }
        return max(0, layout.layout.localRect.height - bottom)
    }

    private struct GrowthWalkAccum {
        let previousLists: [String: RuntimeVirtualListState]
        var stackModes: [String: GrowthStackMode] = [:]
        var seenStackOrder: [String] = []
        var existedStackPaths: Set<String> = []
        var stackNewIds: [String: [String]] = [:]
        var stackOpened: [String: [String]] = [:]
        var result = GrowthCaptureResult()
        var seenGrowthKeys: Set<String> = []
        var seenStackPaths: Set<String> = []
        var hiddenCutsByScroll: [String: Float] = [:]
        var shuttingFolds: [(key: String, viewport: String, prefix: String)] = []
        var heldByScroll: [String: [(growthKey: String, below: Float)]] = [:]
        var reopenedFolds: [(scrollPath: String, growthKey: String, rowPath: String, giving: Bool, lifted: Bool)] = []
        /// Pre-order position of each walked path while keeps are pending (`nodes` index for
        /// `ride_from_end`'s held-above check, a1c125853).
        var walkOrder: [String: Int] = [:]
        /// Growth stack path of each reopened fold row (`c` in `ride_from_end`).
        var foldStackPaths: [String: String] = [:]
        var leadingHeaders: [String: FoldLeadingHeader] = [:]
        var foldViewports: [String: (El<State>, LayoutEngine.ResultNode)] = [:]
    }

    @inline(never)
    private func growthFoldLimit(path: String, enclosingScrollPath: String?, worldTop: Float, inheritedScale: Float) -> Float {
        // Never shorten just one member of a nested pair. The outer and
        // inner growth tracks must move in lockstep even offscreen.
        if let i = nodeByPath[path] {
            var j = i + 1
            while j < flatNodes.count, let p = flatNodes[j].parentIndex, p >= i {
                if flatNodes[j].el.growthSpec != nil { return .infinity }
                j += 1
            }
            if let parent = flatNodes[i].parentIndex {
                var next = flatNodes[parent].parentIndex
                while let p = next, !flatNodes[p].el.layout.scrollAxes.contains(.vertical) {
                    if flatNodes[p].el.growthSpec != nil { return .infinity }
                    next = flatNodes[p].parentIndex
                }
            }
        }
        let vpBottom: Float
        if let vpPath = enclosingScrollPath,
           let vpRect = presentedRectByPath[vpPath] ?? nodeByPath[vpPath].map({ flatNodes[$0].targetRect }) {
            vpBottom = min(viewport.y, vpRect.bottom)
        } else {
            vpBottom = viewport.y
        }
        let rowTop = presentedRectByPath[path]?.top
            ?? nodeByPath[path].map({ flatNodes[$0].targetRect.top })
            ?? worldTop
        return max(0, (vpBottom - rowTop) / max(1e-4, inheritedScale))
    }

    @inline(never)
    private func findLastRevealWrappedTextIterative(
        in rootEl: El<State>,
        res rootRes: LayoutEngine.ResultNode
    ) -> (el: El<State>, res: LayoutEngine.ResultNode)? {
        var found: (el: El<State>, res: LayoutEngine.ResultNode)? = nil
        var stack: [(el: El<State>, res: LayoutEngine.ResultNode)] = [(rootEl, rootRes)]
        while let cur = stack.popLast() {
            let wordFade = cur.el.runtimeExtras["shell.revealWordFade"] as? Float
            if (cur.el.textReveal >= 0 || (wordFade ?? -1) >= 0),
               (cur.el.plainText != nil || cur.el.richSpans != nil || cur.el.liveText != nil),
               cur.el.textStyle.wrap != .noWrap {
                found = cur
            }
            let count = min(cur.el.children.count, cur.res.children.count)
            for i in (0..<count).reversed() {
                stack.append((cur.el.children[i], cur.res.children[i]))
            }
        }
        return found
    }

    @inline(never)
    private func processGrowthWalkNode(
        el: El<State>,
        res: LayoutEngine.ResultNode,
        path: String,
        retainedKey: String?,
        inGrowthSpec: GrowthSpec?,
        parentStackPath: String?,
        enclosingScrollPath: String?,
        parentWorldY: Float,
        inheritedScale: Float,
        settleAll: Bool,
        snaps: Bool,
        unprompted: Bool,
        inActiveFold: Bool,
        isRelayoutPass: Bool,
        at now: Double,
        accum: inout GrowthWalkAccum
    ) -> (ownStackPath: String?, nextGrowth: GrowthSpec?, nextScrollPath: String?, childParentWorldY: Float, myScale: Float) {
        let myScale = inheritedScale * el.scale.y
        let myWorldY = parentWorldY + res.layout.localRect.y * inheritedScale
        if scrollRequestsState.hasKeeps || !foldHeaders.isEmpty {
            slice2State.unclampedBottomByPath[path] = myWorldY + res.layout.localRect.height * myScale
        }

        if el.layout.scrollAxes.contains(.vertical) { accum.foldViewports[path] = (el, res) }
        var ownStackPath = parentStackPath
        if let spec = virtualGrowthSpec(el, path: path) {
            if el.virtualEstimate == nil && el.virtualRowsSource == nil {
                recordGrowthStack(el, path: path)
            } else {
                kitHooks.growthStacks.removeValue(forKey: path)
            }
            if accum.seenStackPaths.insert(path).inserted { accum.seenStackOrder.append(path) }
            ownStackPath = path
            let stackWidth = res.layout.localRect.width
            let existed = growthStacks[path] != nil
            if existed { accum.existedStackPaths.insert(path) }
            var stack = growthStacks[path] ?? RuntimeGrowthStackState(width: stackWidth, widthHold: .off)
            var mode = GrowthStackMode()
            mode.resized = existed && stack.window != viewport
            mode.instant = el.hasInstantChanges
            stack.window = viewport
            if let list = virtualLists[path], activeVirtualPaths.contains(path),
               enclosingScrollPath != nil || !el.layout.scrollAxes.isEmpty {
                let scroll = list.scrollPath
                mode.reader = !wasPinnedToBottom.contains(scroll)
                    && !scrollRequestsState.keeps.contains { $0.viewport == scroll }
                mode.revealing = scrollRequestsState.reveals.contains { $0.viewport == scroll }
                mode.revealedNow = !pendingScrollReveals.isEmpty
                    && pendingVirtualReveal(places: list.rowPlaces, list: path, viewport: list.scrollPath, axis: list.axis) != nil
            }
            accum.stackModes[path] = mode
            let revealingMoving = mode.revealing && (!stack.pendingHeights.isEmpty
                || stack.order.contains { growthRows[$0]?.track.moving == true })
            if !existed || settleAll || (mode.reading && !revealingMoving) {
                stack.widthHold = .off
                stack.pendingHeights.removeAll(keepingCapacity: true)
            } else if abs(stackWidth - stack.width) > 0.25 {
                stack.widthHold = .rewrap(at: now)
            }
            stack.width = stackWidth
            stack.gap = el.layout.rowGap
            let borderBottom = el.layout.borderLayout
                ? TaffyBridge.snappedBorderSides(el.borderSides ?? .all(el.borderWidth), pixelScale: pixelScale).bottom
                : 0
            let rowsEnd = res.children.last?.layout.localRect.bottom ?? el.layout.padding.top
            stack.trailingSpace = max(0, res.layout.localRect.height - rowsEnd - el.layout.padding.bottom - borderBottom)
            stack.spring = spec.spring
            stack.edge = spec.edge
            growthStacks[path] = stack
        }

        let isVirtualSpacer = (el.keyId == "__v_top_spacer" || el.keyId == "__v_bot_spacer") || el.isKitVirtualSpacer
        if !isVirtualSpacer && (inGrowthSpec != nil || el.foldGlideSpec != nil) {
            let gKey = retainedKey ?? (el.foldGlideSpec != nil ? "fold:\(path)" : "growth:\(path)")
            accum.seenGrowthKeys.insert(gKey)
            if let sp = parentStackPath {
                accum.stackNewIds[sp, default: []].append(gKey)
                // Avoid a modifying subscript on the whole stack for ordinary
                // mounted rows. Only a returning row has a closing entry.
                if growthStacks[sp]?.closing[gKey] != nil {
                    growthStacks[sp]?.closing.removeValue(forKey: gKey)
                }
            }
            slice2State.growthRowPathByKey[gKey] = path
            if let enclosingScrollPath {
                slice2State.growthScrollByKey[gKey] = enclosingScrollPath
            } else {
                slice2State.growthScrollByKey.removeValue(forKey: gKey)
            }
            let unlaggedH = res.layout.localRect.height
            var naturalH = unlaggedH
            let edge: StreamEdge = el.growthSpec?.edge ?? inGrowthSpec?.edge ?? .feather
            let spring: Spring = el.growthSpec?.spring ?? inGrowthSpec?.spring ?? Growth.spring
            let limit = el.foldGlideSpec != nil
                ? growthFoldLimit(path: path, enclosingScrollPath: enclosingScrollPath, worldTop: myWorldY, inheritedScale: myScale)
                : .infinity
            let glideArg: (FoldGlide, Float)? = el.foldGlideSpec.map { ($0, limit) }
            let streaming = el.isStreaming
            let whole = el.isArrivesWhole && !streaming
            let firstChildTop = el.children.first.flatMap { child -> Float? in
                guard !child.hasLiveRectBinding, child._cold?.rideBottomMinTop == nil else { return nil }
                return res.children.first?.layout.localRect.y
            }
            let hiddenHeader = (el.foldGlideSpec != nil)
                ? findHeldFoldHeaderBottom(rowEl: el, rowRes: res, rowPath: path, parentWorldY: myWorldY, inheritedScale: myScale)
                    .flatMap { info -> (above: Float, header: String)? in
                        guard naturalH <= (info.bottomWorld - myWorldY) / max(1e-4, myScale) + 0.5 else { return nil }
                        return (above: info.stuck, header: info.path)
                    }
                : nil

            let mode = parentStackPath.flatMap { accum.stackModes[$0] } ?? GrowthStackMode()
            let revealingMoving = mode.revealing && (growthRows[gKey]?.track.moving == true
                || parentStackPath.flatMap { growthStacks[$0]?.pendingHeights[gKey] } != nil)
            let entering = mode.revealedNow && mode.reader && growthRows[gKey] == nil
            let reading = entering || (mode.reading && !revealingMoving)
            if streaming && edge.lineLag && growthRows[gKey] != nil && !settleAll && !reading {
                if let (tEl, tRes) = findRowEndingWrappedText(in: el, res: res) {
                    let resolved = ElDisplayResolver.resolveText(
                        el: tEl,
                        rawText: tEl.liveText?.get() ?? tEl.plainText,
                        isSecure: tEl.isSecure
                    )
                    if resolved.style.wrap == .wrap {
                        let innerW = max(0, tRes.layout.localRect.width - tEl.layout.padding.left - tEl.layout.padding.right)
                        let scale = max(1.0, pixelScale)
                        let shaped = resolved.shape(
                            using: textSystem,
                            maxWidth: innerW > 0 ? innerW : nil,
                            pixelScale: scale,
                            emitGlyphs: false
                        )
                        let lag = TextLineMetrics.streamHeightLag(
                            lineCount: shaped.lineCount,
                            lineHeightPx: shaped.lineMetricHeightPt(shaped.lineCount - 1) * scale,
                            lineAdvancePx: shaped.lastLineAdvancePx,
                            hangingAdvancePx: shaped.hangingAdvancePx,
                            widthPx: innerW * scale,
                            scale: scale
                        )
                        naturalH = max(0, unlaggedH - lag)
                    }
                }
            }

            let liveWindow = parentStackPath.flatMap { slice2State.liveTailWindows[$0] }
            let live = !reading && !mode.resized && (el.storageKeyId.map {
                liveWindow?.visibleKeys.contains($0) == true && liveWindow?.quietMounts.contains($0) == false
            } ?? false)
            // Background commits may retarget an opening fold or append an inner
            // row. An explicit snap, resize or a newly mounted virtual row still lands.
            let previousTrack = growthRows[gKey]?.track
            let activeFold = glideArg != nil && previousTrack?.moving == true
            let preserveMotion = activeFold || (inActiveFold && (previousTrack == nil || previousTrack?.moving == true))
            let snapChange = mode.instant || (snaps && !(unprompted && preserveMotion))
            let readingCut = reading && !activeFold
            let instantGrowth = settleAll || readingCut || el.hasInstantChanges
                || (!streaming && ((snapChange && !live) || mode.resized))
            if var existing = growthRows[gKey] {
                let prevTarget = existing.track.target
                let prevH = existing.track.h
                let prevTop = existing.lastFirstChildTop
                existing.edge = edge
                existing.spring = spring
                existing.foldLimit = limit
                existing.naturalHeight = unlaggedH
                existing.track.setKind(streaming: streaming, whole: whole, glide: glideArg)
                if (instantGrowth && abs(naturalH - prevTarget) > 1e-4) || settleAll
                    || (mode.resized && activeFold) || readingCut {
                    existing.track = existing.track.restarted(at: naturalH)
                    existing.track.restedAt = !existing.track.moving && existing.track.isPaced ? now : nil
                    existing.withheld = 0
                    existing.lastWidth = res.layout.localRect.width
                    existing.contentSlide = nil
                    if let sp = parentStackPath, growthStacks[sp]?.pendingHeights[gKey] != nil {
                        growthStacks[sp]?.pendingHeights.removeValue(forKey: gKey)
                    }
                } else {
                    let holdState = parentStackPath.flatMap { growthStacks[$0]?.widthHold } ?? .off
                    var effectiveH = (streaming && !isRelayoutPass && holdState.mayShrink(at: now))
                        ? max(naturalH, min(existing.track.h, existing.track.target))
                        : naturalH
                    if streaming && abs(res.layout.localRect.width - existing.lastWidth) < 0.01 {
                        effectiveH = max(effectiveH, min(existing.track.h, existing.track.target))
                    }
                    existing.lastWidth = res.layout.localRect.width
                    existing.withheld = max(0, unlaggedH - effectiveH)
                    if let sp = parentStackPath, holdState.defers(at: now) {
                        if abs(effectiveH - existing.track.target) > 0.1 || growthStacks[sp]?.pendingHeights[gKey] != nil {
                            growthStacks[sp]?.pendingHeights[gKey] = effectiveH
                        }
                    } else {
                        if let sp = parentStackPath, growthStacks[sp]?.pendingHeights[gKey] != nil {
                            growthStacks[sp]?.pendingHeights.removeValue(forKey: gKey)
                        }
                        if abs(existing.track.target - effectiveH) > 1e-4 {
                            let shutting = effectiveH < existing.track.target - 1e-4
                            let reopening = effectiveH > existing.track.target + 1e-4
                            let wasGiving = (existing.track.give != nil)
                            let lifted = existing.track.currentLift() > 0
                            if reopening && existing.track.ridesFromEnd {
                                if let vp = enclosingScrollPath {
                                    accum.reopenedFolds.append((scrollPath: vp, growthKey: gKey, rowPath: path, giving: wasGiving, lifted: lifted))
                                    if let sp = parentStackPath { accum.foldStackPaths[path] = sp }
                                    accum.leadingHeaders[path] = foldLeadingTopHeader(in: el, layout: res, path: path)
                                }
                            }
                            existing.track.linearEdge = live && !streaming
                            if !existing.track.moving, existing.track.isPaced, let previous = existing.track.restedAt {
                                let nodeScale = growthClockScale(at: path)
                                let scale = Double(max(0, cxSettings.viewTimeScale)) * nodeScale
                                let stepEnd = pendingGrowthStepNow ?? now
                                let elapsed = max(0, stepEnd - previous)
                                let lead = min(max(0, stepEnd - (lastGrowthStepTime ?? stepEnd)), 1.0 / 30) * scale
                                existing.track.advanceRest(Float(max(0, elapsed * scale - lead)))
                            }
                            existing.track.retarget(effectiveH)
                            if let hidden = hiddenHeader, shutting && existing.track.isShuttingFold, let vp = enclosingScrollPath {
                                let below = max(0, prevH - existing.track.h)
                                let cutAmt = existing.track.hideAbove(hidden.above)
                                if cutAmt > 0 {
                                    // The walk is pre-order. Ancestor tracks have already
                                    // retargeted, so they can take the same cut immediately.
                                    for outer in accum.shuttingFolds where outer.viewport == vp && path.hasPrefix(outer.prefix) {
                                        growthRows[outer.key]?.track.cutNestedAbove(cutAmt)
                                    }
                                    accum.hiddenCutsByScroll[vp, default: 0] += cutAmt
                                }
                                accum.heldByScroll[vp, default: []].append((growthKey: gKey, below: below))
                                accum.result.foldHeaderUpdates.append((foldKey: gKey, headerPath: hidden.header))
                            }
                            if !live, let prevTop, let curTop = firstChildTop {
                                let topDelta = curTop - prevTop
                                let was = effectiveH - prevH
                                if topDelta * (effectiveH - prevTarget) > 0.01 && abs(was) > 0.01 {
                                    let curSlide: Float
                                    if let oldSlide = existing.contentSlide, abs(oldSlide.was) > 0.01 {
                                        let oldLeft = prevTarget - prevH
                                        curSlide = oldSlide.dy * min(1, max(0, oldLeft / oldSlide.was))
                                    } else {
                                        curSlide = 0
                                    }
                                    existing.contentSlide = (was: was, dy: curSlide - topDelta)
                                }
                            }
                        }
                    }
                }
                existing.track.wasMoving = existing.track.wasMoving || existing.track.moving
                if live || !existing.track.moving {
                    existing.contentSlide = nil
                }
                existing.lastFirstChildTop = firstChildTop
                growthRows[gKey] = existing
                if existing.track.isShuttingFold, let vp = enclosingScrollPath, scrollRequestsState.hasKeeps {
                    accum.shuttingFolds.append((gKey, vp, path + "/"))
                }
                if existing.track.moving {
                    accum.result.activeCount += 1
                }
                let clampStreamingHeight = existing.needsStreamingHeightClamp
                let holdsFoldLift = existing.track.isShut && !existing.track.moving && existing.track.currentLift() > 0 && foldRowHoldsExiting(rowPath: path)
                if (existing.track.moving && (abs(existing.track.h - existing.track.target) > 1e-4 || existing.track.isShuttingFold))
                    || clampStreamingHeight || holdsFoldLift
                    || parentStackPath.flatMap({ growthStacks[$0]?.pendingHeights[gKey] }) != nil {
                    accum.result.needsClampedRelayout = true
                }
            } else {
                let revealedInCommit = enclosingScrollPath != nil && pendingScrollReveals.contains {
                    Self.inScrollRevealScope($0.scope, path: path)
                }
                // Virtual stacks live in the runtime, separate from Kit stacks.
                // A key present in the previous list is a quiet remount, while
                // a fresh key can grow from zero on an animated commit.
                let stackExisted: Bool
                if let parentStackPath, let previous = accum.previousLists[parentStackPath],
                   let key = el.storageKeyId {
                    stackExisted = accum.existedStackPaths.contains(parentStackPath)
                        && previous.rowPlaces.index(of: key) == nil
                } else {
                    stackExisted = inGrowthSpec != nil
                        ? !(kitHooks.growthStacks[parentStackPath ?? ""]?.isNewStack ?? true)
                        : viewCommitCount > 1
                }
                let startsFromZero = !instantGrowth
                    && !revealedInCommit
                    && (stackExisted || live || (viewCommitCount > 1 && streaming))
                if startsFromZero, el.foldGlideSpec != nil, let sp = parentStackPath, accum.existedStackPaths.contains(sp) {
                    accum.stackOpened[sp, default: []].append(gKey)
                }
                var track: GrowTrack
                if startsFromZero {
                    track = GrowTrack.settled(0)
                    track.setKind(streaming: streaming, whole: whole, glide: glideArg)
                    // A mounted explicit entrance fades smoothly, even on an unprompted frame.
                    track.linearEdge = live && !streaming && el.transition == nil
                    track.retarget(naturalH)
                    if kitHooks.frameGrowthStepDt > 0 && el.foldGlideSpec == nil {
                        for step in GrowthSteps(duration: Float(kitHooks.frameGrowthStepDt)) {
                            track.step(by: step, spring: spring, edge: edge, carryingTail: false)
                        }
                    }
                    accum.result.needsClampedRelayout = true
                    accum.result.activeCount += 1
                } else {
                    track = GrowTrack.settled(naturalH)
                    track.setKind(streaming: streaming, whole: whole, glide: glideArg)
                }
                track.restedAt = !track.moving && track.isPaced ? (pendingGrowthStepNow ?? now) : nil
                growthRows[gKey] = RuntimeGrowthEntry(
                    track: track,
                    edge: edge,
                    spring: spring,
                    foldLimit: limit,
                    naturalHeight: unlaggedH,
                    lastWidth: res.layout.localRect.width,
                    lastFirstChildTop: firstChildTop,
                    contentSlide: nil
                )
            }
        }

        let nextGrowth = virtualGrowthSpec(el, path: path)
        let nextScrollPath = el.layout.scrollAxes.isEmpty ? enclosingScrollPath : path
        let childScrollY = !el.layout.scrollAxes.isEmpty
            ? projectedScrollY(path: path, offset: scrollOffsets[path] ?? .zero) : 0
        return (ownStackPath, nextGrowth, nextScrollPath, myWorldY - childScrollY * myScale, myScale)
    }

    private static func sameChildPath(_ path: String, parent: String, segment: String) -> Bool {
        let prefix = parent.utf8
        let bytes = path.utf8
        guard bytes.count == prefix.count + 1 + segment.utf8.count,
              bytes.starts(with: prefix) else { return false }
        let suffix = bytes.dropFirst(prefix.count)
        return suffix.first == 47 && suffix.dropFirst().elementsEqual(segment.utf8)
    }

    internal func updateGrowthRowsPostLayout(
        rootResult: LayoutEngine.ResultNode,
        rootEl: El<State>,
        hasGrowth: Bool,
        previousLists: [String: RuntimeVirtualListState],
        cut: Bool,
        snaps: Bool,
        lands: Bool,
        unprompted: Bool,
        isRelayoutPass: Bool = false,
        reducedMotionOverride: Bool? = nil,
        at now: Double
    ) -> GrowthCaptureResult {
        var accum = GrowthWalkAccum(previousLists: previousLists)
        let settleAll = cut || lands || (reducedMotionOverride ?? reducedMotion)
        slice2State.unclampedBottomByPath.removeAll(keepingCapacity: true)

        guard hasGrowth || !growthRows.isEmpty || !growthStacks.isEmpty ||
              !kitHooks.growthStacks.isEmpty || scrollRequestsState.hasKeeps else {
            if lastGrowthStepTime == nil { lastGrowthStepTime = now }
            return accum.result
        }

        let rootPath = rootEl.storageKeyId.map { "/@\($0)" } ?? "/0"
        typealias WalkItem = (
            el: El<State>,
            res: LayoutEngine.ResultNode,
            path: String,
            retainedKey: String?,
            inGrowthSpec: GrowthSpec?,
            inActiveFold: Bool,
            parentStackPath: String?,
            enclosingScrollPath: String?,
            parentWorldY: Float,
            inheritedScale: Float
        )
        var dfsStack: [WalkItem] = [(
            el: rootEl,
            res: rootResult,
            path: rootPath,
            retainedKey: nil,
            inGrowthSpec: nil,
            inActiveFold: false,
            parentStackPath: nil,
            enclosingScrollPath: nil,
            parentWorldY: 0,
            inheritedScale: 1
        )]
        let trackWalkOrder = scrollRequestsState.hasKeeps
        while let item = dfsStack.popLast() {
            if trackWalkOrder { accum.walkOrder[item.path] = accum.walkOrder.count }
            let (ownStackPath, nextGrowth, nextScrollPath, childParentWorldY, myScale) = processGrowthWalkNode(
                el: item.el,
                res: item.res,
                path: item.path,
                retainedKey: item.retainedKey,
                inGrowthSpec: item.inGrowthSpec,
                parentStackPath: item.parentStackPath,
                enclosingScrollPath: item.enclosingScrollPath,
                parentWorldY: item.parentWorldY,
                inheritedScale: item.inheritedScale,
                settleAll: settleAll,
                snaps: snaps,
                unprompted: unprompted,
                inActiveFold: item.inActiveFold,
                isRelayoutPass: isRelayoutPass,
                at: now,
                accum: &accum
            )
            // A row's own growth was just measured. Ordinary cached children have no tracks
            // to measure unless a held sticky header needs their unclamped geometry.
            if nextGrowth == nil, !scrollRequestsState.hasKeeps,
               let children = item.el.memoLayoutChildren, children.matches(item.el.children),
               children.traits.isDisjoint(with: [.growth, .virtual]) { continue }
            if !item.el.children.isEmpty && item.el.children.count == item.res.children.count {
                var childSeen: [String: Int] = [:]
                let start = dfsStack.count
                let insideFold = item.el.layout.scrollAxes.isEmpty && (item.inActiveFold ||
                    (item.el.foldGlideSpec != nil && growthRows["fold:" + item.path]?.track.moving == true))
                let prior = nextGrowth == nil ? nil : growthStacks[item.path]?.order
                var slot = 0
                for i in 0..<item.el.children.count {
                    let cEl = item.el.children[i]
                    let cRes = item.res.children[i]
                    let (seg, _) = layoutPathSegment(keyId: cEl.storageKeyId, siblingIndex: i, siblingKeysSeen: &childSeen)
                    // Ordered growth keys are only a hint. Validate the exact
                    // authored path and kind before reusing both strings.
                    var path = cEl.portalMeta?.path(cEl.storageKeyId)
                    var retainedKey: String?
                    if let prior, slot < prior.count, path == nil, cEl.foldGlideSpec == nil,
                       cEl.keyId != "__v_top_spacer", cEl.keyId != "__v_bot_spacer", !cEl.isKitVirtualSpacer {
                        let key = prior[slot]
                        slot += 1
                        if key.hasPrefix("growth:"), let previous = slice2State.growthRowPathByKey[key],
                           key.utf8.dropFirst(7).elementsEqual(previous.utf8),
                           Self.sameChildPath(previous, parent: item.path, segment: seg) {
                            path = previous
                            retainedKey = key
                        }
                    }
                    dfsStack.append((
                        el: cEl,
                        res: cRes,
                        path: path ?? "\(item.path)/\(seg)",
                        retainedKey: retainedKey,
                        inGrowthSpec: nextGrowth,
                        inActiveFold: insideFold,
                        parentStackPath: ownStackPath,
                        enclosingScrollPath: nextScrollPath,
                        parentWorldY: childParentWorldY,
                        inheritedScale: myScale
                    ))
                }
                // Resolve duplicate sibling keys in source order, then walk
                // that range in document order as the stack is popped.
                dfsStack[start...].reverse()
            }
        }
        if !kitHooks.growthStacks.isEmpty {
            kitHooks.growthStacks = kitHooks.growthStacks.filter { accum.seenStackPaths.contains($0.key) }
        }
        var result = accum.result
        var seenGrowthKeys = accum.seenGrowthKeys
        let seenStackPaths = accum.seenStackPaths
        let hiddenCutsByScroll = accum.hiddenCutsByScroll
        let heldByScroll = accum.heldByScroll
        let reopenedFolds = accum.reopenedFolds
        for sp in accum.seenStackOrder {
            guard var stack = growthStacks[sp] else { continue }
            let newIds = accum.stackNewIds[sp] ?? []
            let newSet = Set(newIds)
            let existed = accum.existedStackPaths.contains(sp) && viewCommitCount > 1
            let virtualList = virtualLists[sp]
            var order: [String] = []
            order.reserveCapacity(newIds.count + 4)
            var remaining = newSet
            stack.closing = stack.closing.filter { !newSet.contains($0.key) }
            let tail = slice2State.liveTailWindows[sp]
            let cutRows = snaps || accum.stackModes[sp]?.instant == true
            var shut: [String] = []
            var ni = 0
            for old in stack.order {
                if newSet.contains(old) {
                    while ni < newIds.count && newIds[ni] != old {
                        if remaining.remove(newIds[ni]) != nil {
                            order.append(newIds[ni])
                        }
                        ni += 1
                    }
                    if let current = remaining.remove(old) {
                        // String equality can match a differently encoded Unicode key.
                        order.append(current)
                    }
                    ni += 1
                } else {
                    let oldPath = old.hasPrefix("fold:") ? String(old.dropFirst(5)) : (old.hasPrefix("growth:") ? String(old.dropFirst(7)) : old)
                    // An evicted virtual row still occupies its measured height in the spacer.
                    // Only a removed row that was actually drawn can hold a closing slot.
                    let holdsPlace = virtualList.map { list in
                        guard let previous = nodeByPath[oldPath].map({ flatNodes[$0] }),
                              let key = previous.key, list.rowPlaces.index(ofAuthoredKey: key) == nil,
                              presentedRectByPath[oldPath] != nil else { return false }
                        return kitHooks.unseenPresence.frameById[previous.nodeId]?.inView != false
                    } ?? true
                    if let entry = growthRows[old],
                       entry.track.h > 0.01,
                       existed,
                       !settleAll, !cutRows || tail != nil || stack.closing[old] != nil,
                       holdsPlace || stack.closing[old] != nil {
                        let hold: Double = entry.track.glide != nil || (cutRows && tail?.ink != true) ? 0 : 0.15
                        if entry.track.glide != nil && stack.closing[old] == nil {
                            shut.append(old)
                        }
                        if stack.closing[old] == nil {
                            stack.closing[old] = now + hold
                        }
                        seenGrowthKeys.insert(old)
                        order.append(old)
                    } else {
                        stack.closing.removeValue(forKey: old)
                    }
                }
            }
            while ni < newIds.count {
                if remaining.remove(newIds[ni]) != nil {
                    order.append(newIds[ni])
                }
                ni += 1
            }
            stack.order = order
            if let handoff = stack.tailHandoff, !handoff.rows.isEmpty,
               nodeByPath[handoff.incomingPath] == nil {
                // Read the starting heights only for a new arrival. Retargeting
                // or lifting a fold may have changed them since staging.
                stack.tailHandoff?.syncRowHeights(growthRows)
            }
            if !stack.closing.isEmpty { result.activeCount += 1 }
            if !settleAll && existed {
                linkGrowthRuns(stack: &stack, order: order, opened: accum.stackOpened[sp] ?? [], shut: shut)
                if !stack.runs.isEmpty || !shut.isEmpty {
                    result.activeCount += 1
                }
            } else {
                stack.runs.removeAll(keepingCapacity: true)
            }
            // A zero-delta commit still establishes the handoff. It may
            // mount a successor while the outgoing stream is mid-climb.
            markWaitingSuccessors(stack)
            growthStacks[sp] = stack
        }

        growthRows = growthRows.filter { seenGrowthKeys.contains($0.key) }
        growthStacks = growthStacks.compactMap { (k, v) -> (String, RuntimeGrowthStackState)? in
            guard seenStackPaths.contains(k) else { return nil }
            var copy = v
            copy.pendingHeights = copy.pendingHeights.filter { seenGrowthKeys.contains($0.key) }
            copy.closing = copy.closing.filter { seenGrowthKeys.contains($0.key) }
            return (k, copy)
        }.reduce(into: [:]) { $0[$1.0] = $1.1 }
        slice2State.growthRowPathByKey = slice2State.growthRowPathByKey.filter { seenGrowthKeys.contains($0.key) }
        slice2State.growthScrollByKey = slice2State.growthScrollByKey.filter { seenGrowthKeys.contains($0.key) }

        // Apply `fold_hold` scroll cuts (`scroll_by_cut`), `give_way`, and `ride_from_end`.
        for (vp, cutAmt) in hiddenCutsByScroll where cutAmt > 0 {
            let cur = scrollOffsets[vp] ?? .zero
            let nextY = max(0, cur.y - cutAmt)
            scrollOffsets[vp] = Vec2(cur.x, nextY)
            result.scrollCuts.append((viewport: vp, cut: cutAmt))
            if let maxExt = scrollMaxExtents[vp] {
                scrollMaxExtents[vp] = Vec2(maxExt.x, max(0, maxExt.y - cutAmt))
            }
        }
        for (vp, heldList) in heldByScroll where !heldList.isEmpty {
            let curY = scrollOffsets[vp]?.y ?? 0
            let maxY = scrollMaxExtents[vp]?.y ?? 0
            let slack = (maxY - curY) - heldList.reduce(0) { $0 + $1.below }
            let travel: Float = heldList.compactMap { growthRows[$0.growthKey] }.reduce(0) { $0 + ($1.track.h - $1.track.target) }
            if travel > 1.0 && slack < travel {
                let share = 1.0 - max(0, slack) / travel
                for item in heldList {
                    growthRows[item.growthKey]?.track.give = share
                }
            }
        }
        var available: [String: Float] = [:]
        for reopened in reopenedFolds {
            let vp = reopened.scrollPath
            let pinned = wasPinnedToBottom.contains(vp)
            guard pinned || reopened.giving else { continue }
            // a1c125853 `ride_from_end`: opening from rest (`!giving && !lifted`), an explicit
            // `Tx.keepOnScreen` holding the fold's header or any row at or above it unpins the
            // viewport instead of letting go, so the kept row stays still.
            if !reopened.giving && !reopened.lifted
                && keepHoldsAboveFold(viewport: vp, rowPath: reopened.rowPath,
                                      stackPath: accum.foldStackPaths[reopened.rowPath], walkOrder: accum.walkOrder) {
                wasPinnedToBottom.remove(vp)
                continue
            }
            result.foldOpens.append(PendingFoldOpen(
                viewport: vp, foldPrefix: reopened.rowPath, giving: reopened.giving, pinned: pinned
            ))
            let rawTop: Float? = {
                guard let rowRect = presentedRectByPath[reopened.rowPath] ?? nodeByPath[reopened.rowPath].map({ flatNodes[$0].targetRect }),
                      let vpRect = presentedRectByPath[vp] ?? nodeByPath[vp].map({ flatNodes[$0].targetRect }) else { return nil }
                let scale = presentedScales[vp]?.y ?? nodeByPath[vp].map { flatNodes[$0].inheritedScale } ?? 1
                guard scale > 1e-4 else { return nil }
                return (rowRect.top - vpRect.top) / scale
            }()
            if var entry = growthRows[reopened.growthKey] {
                let header = accum.leadingHeaders[reopened.rowPath]
                var shown = max(0, rawTop ?? 0)
                if let rawTop, let header { shown = max(shown, rawTop + max(0, header.top) - header.inset) }
                let below = max(0, entry.track.target - entry.track.h - entry.track.currentLift())
                let lifted = entry.track.currentLift() > 1.0 / 64.0
                let owner = accum.foldStackPaths[reopened.rowPath]
                // Nested stacks own their own presentation and clip. If both
                // applied the cap, the same remainder would be lifted twice.
                let nested = seenStackPaths.contains { stack in
                    stack.hasPrefix(reopened.rowPath + "/")
                        || (stack.hasPrefix(vp + "/") && owner?.hasPrefix(stack + "/") == true)
                }
                let vpH = nodeByPath[vp].map { flatNodes[$0].targetRect.height } ?? viewport.y
                let sweep: Float = lifted || nested ? .infinity : max(shown, growthMaxEndSweep(viewportH: vpH))
                let spare = available[vp] ?? accum.foldViewports[vp].map {
                    foldViewportSpare($0.0, layout: $0.1, path: vp)
                } ?? 0
                available[vp] = lifted ? spare : max(0, spare - max(0, entry.track.target - entry.track.h))
                entry.track.rideUpWithin(shown + below, sweep: sweep, spare: spare)
                if entry.track.hasLift, let header, foldHeaders[reopened.growthKey] == nil {
                    result.foldHeaderUpdates.append((foldKey: reopened.growthKey, headerPath: header.path))
                }
                growthRows[reopened.growthKey] = entry
                if entry.track.moving {
                    result.needsClampedRelayout = true
                }
            }
        }
        if lastGrowthStepTime == nil {
            lastGrowthStepTime = now
        }
        return result
    }

    /// Whether a pending keep on viewport `viewport` holds fold row `rowPath` (its header or
    /// anything inside it) or a row above it (`ride_from_end`'s `held_above`, a1c125853). Mounted
    /// keeps compare the commit's pre-order position; a keep on an unmounted virtual row of the
    /// fold's own stack compares list indices.
    private func keepHoldsAboveFold(viewport: String, rowPath: String, stackPath: String?, walkOrder: [String: Int]) -> Bool {
        let rowPrefix = rowPath + "/"
        let rowOrder = walkOrder[rowPath]
        return scrollRequestsState.keeps.contains { k in
            guard k.viewport == viewport else { return false }
            if k.path == rowPath || k.path.hasPrefix(rowPrefix) { return true }
            if let rowOrder, let ki = walkOrder[k.path] { return ki < rowOrder }
            guard let vr = k.virtualRow, let stackPath, vr.listPath == stackPath,
                  let list = virtualLists[stackPath],
                  let ki = list.rowPlaces.index(of: vr.rowKey),
                  let rowKey = rowPath.split(separator: "/").last.map(String.init),
                  let ji = list.rowPlaces.index(of: rowKey) ?? nodeByPath[rowPath].flatMap({ flatNodes[$0].key }).flatMap({ list.rowPlaces.index(of: $0) })
            else { return false }
            return ki <= ji
        }
    }

    private func linkGrowthRuns(
        stack: inout RuntimeGrowthStackState,
        order: [String],
        opened: [String],
        shut: [String]
    ) {
        var keptRuns: [RuntimeGrowthRun] = []
        keptRuns.reserveCapacity(stack.runs.count)
        for var run in stack.runs {
            if run.commit(order: order, grows: &growthRows) {
                keptRuns.append(run)
            }
        }
        stack.runs = keptRuns
        for k in shut {
            if var g = growthRows[k] {
                g.track.retarget(0)
                growthRows[k] = g
            }
        }
        for set in [opened, shut] where !set.isEmpty {
            let setKeys = Set(set)
            var block: [String] = []
            func foldSig(_ e: RuntimeGrowthEntry) -> (Spring?, Float?) {
                (e.track.glide, e.track.feather)
            }
            func flushBlock() {
                if block.count > 1, let run = RuntimeGrowthRun.link(keys: block, grows: growthRows) {
                    stack.runs.append(run)
                }
                block.removeAll(keepingCapacity: true)
            }
            for k in order {
                let eligibleEntry: RuntimeGrowthEntry? = setKeys.contains(k) ? growthRows[k].flatMap { e in
                    (e.track.glide != nil && !e.track.isStaged && e.track.currentLift() == 0) ? e : nil
                } : nil
                if let e = eligibleEntry {
                    if let lastKey = block.last, let lastE = growthRows[lastKey], foldSig(lastE) != foldSig(e) {
                        flushBlock()
                    }
                    block.append(k)
                } else {
                    flushBlock()
                }
            }
            flushBlock()
        }
    }

    private func markWaitingSuccessors(_ stack: RuntimeGrowthStackState) {
        var waiting = false
        for key in stack.order.reversed() {
            guard let track = growthRows[key]?.track else { continue }
            if track.isPaced && track.superseded != (!track.streaming && waiting) {
                growthRows[key]?.track.setSuperseded(waiting)
            }
            if stack.closing[key] == nil && track.h <= 1e-4 && track.target > 0 { waiting = true }
        }
    }

    internal static func stepGrowthRuns(
        stack: inout RuntimeGrowthStackState,
        grows: inout [String: RuntimeGrowthEntry],
        by steps: GrowthSteps,
        spring: Spring,
        edge: StreamEdge
    ) -> (members: Set<String>, held: Set<String>) {
        var movedKeys: Set<String> = []
        var heldKeys: Set<String> = []
        var kept: [RuntimeGrowthRun] = []
        kept.reserveCapacity(stack.runs.count)
        for var run in stack.runs {
            movedKeys.formUnion(run.rows)
            // A linked group waits as one block, retaining the feather at
            // each seam when its rows begin to enter the viewport.
            if case .formed(let rows, _, _, let track) = run, track.h <= 1e-4, track.target > 0,
               let first = rows.first, let position = stack.order.firstIndex(of: first),
               stack.order[..<position].contains(where: { key in
                   guard stack.closing[key] == nil, let g = grows[key]?.track else { return false }
                   return !g.streaming && g.isPaced && g.h + 1 < g.target
               }) {
                heldKeys.formUnion(rows)
                kept.append(run)
                continue
            }
            for dt in steps {
                _ = run.step(by: dt, spring: spring, edge: edge, grows: &grows)
            }
            if run.moving {
                kept.append(run)
            }
        }
        stack.runs = kept
        return (movedKeys, heldKeys)
    }

    private func growthClockScale(at path: String) -> Double {
        guard let i = nodeByPath[path], flatNodes.indices.contains(i) else { return 1 }
        return Double(max(0, scene.store.nodeTimeScale(flatNodes[i].nodeId)))
    }

    internal func prepareGrowthFeathers() {
        guard !growthRows.isEmpty else { return }
        var pending = Set<String>()
        for stack in growthStacks.values where !stack.pendingHeights.isEmpty {
            pending.formUnion(stack.pendingHeights.keys)
        }
        for key in growthRows.keys {
            guard var entry = growthRows[key] else { continue }
            let rewrapping = pending.contains(key) && entry.naturalHeight > entry.track.h + 0.01
            entry.prepareFeather(
                rewrapping: rewrapping,
                revealRemaining: nodeByPath[Self.growthRowPath(forKey: key)].map { subtreeRevealRemaining(at: $0) } ?? 0
            )
            growthRows[key] = entry
        }
    }

    /// Apply a ride once, relative to the nearest growth row in the same
    /// scroll viewport. A stack itself has no row height to lend to its tail.
    internal func bottomRideShift(
        minTop: Float, top: Float, parent: Int?, in nodes: borrowing [FlatNode],
        rider: borrowing El<State>, path: String
    ) -> Float {
        var candidate = parent
        while let index = candidate {
            let ancestor = nodes[index]
            guard ancestor.el.layout.scrollAxes.isEmpty else { break }
            if ancestor.el.growthSpec == nil {
                let key = (ancestor.el.foldGlideSpec == nil ? "growth:" : "fold:") + ancestor.path
                if let entry = growthRows[key] {
                    let row = ancestor.committedLayoutTarget
                    let deficit = nestedGrowthHeightDelta(in: rider, path: path)
                    let effectiveHeight = max(0, row.height - deficit,
                        deficit > 0 ? min(entry.track.h, row.height) : 0)
                    let shift = max(entry.track.h - effectiveHeight, min(0, minTop - (top - row.top)))
                    return abs(shift) > 1e-4 ? shift : 0
                }
            }
            candidate = ancestor.parentIndex
        }
        return 0
    }

    /// Keep the lifted body behind the header. Both edges stay in continuous
    /// device pixels so the clip follows its fractional motion exactly.
    internal func liftedFoldClipTopPx(_ path: String, top: Float, bottom: Float, scale: Float) -> Float? {
        guard !foldHeaders.isEmpty else { return nil }
        let key = "fold:" + path
        guard let header = foldHeaders[key], header.hasPrefix(path + "/"),
              let entry = growthRows[key], entry.edge.clip, entry.track.currentLift() > 0,
              let h = nodeByPath[header], let row = nodeByPath[path] else { return nil }
        let rowRect = flatNodes[row].committedLayoutTarget
        let headerRect = flatNodes[h].committedLayoutTarget
        let natural = top + max(0, headerRect.top - rowRect.top) * scale
        guard abs(scale - pixelScale) <= 1e-4,
              let viewport = flatNodes[row].enclosingVScrollIndex else { return natural }
        let held = scrollRequestsState.keeps.first { $0.hold?.path == header }?.hold
        let sticky = flatNodes[h].el.stickyConfig
        guard case let .top(inset) = held.map({ StickyEdge.top($0.inset) }) ?? sticky?.vertical else {
            return natural
        }
        let frame = stickyFrame(.top(inset), in: viewport, node: flatNodes[h], nodes: flatNodes,
            parentStickyShift: .zero, rectOf: { presentedRectByPath[$0.path] ?? $0.targetRect }, held: held)
        guard frame.bandTop.isFinite else { return natural }
        let headerHeight = max(0, headerRect.height)
        let effectiveInset = held == nil && sticky?.tail == true ? inset - headerHeight : inset
        let stuckTop = (frame.bandTop + effectiveInset) * scale
        let below = max(0, rowRect.bottom - headerRect.bottom)
        let stop = bottom - (headerHeight + below) * scale
        return max(natural, min(stuckTop, stop))
    }

    internal func growthFeather(_ index: Int) -> Float {
        guard flatNodes.indices.contains(index) else { return 0 }
        let node = flatNodes[index]
        let key = (node.el.foldGlideSpec == nil ? "growth:" : "fold:") + node.path
        return min(65504, max(0, (growthRows[key]?.featherDepth ?? 0) * pixelScale))
    }

    internal func applyGrowthConstraints(in rootEl: El<State>) -> El<State> {
        func walk(_ el: El<State>, parentPath: String, siblingIndex: Int, siblingKeysSeen: inout [String: Int], inGrowthSpec: GrowthSpec?, wholeRows: Bool = false) -> El<State> {
            let (seg, _) = layoutPathSegment(keyId: el.storageKeyId, siblingIndex: siblingIndex, siblingKeysSeen: &siblingKeysSeen)
            let path = el.portalMeta?.path(el.storageKeyId)
                ?? (parentPath.isEmpty ? (el.storageKeyId.map { "/@\($0)" } ?? "/0") : "\(parentPath)/\(seg)")
            var out = el

            let isVirtualSpacer = (el.keyId == "__v_top_spacer" || el.keyId == "__v_bot_spacer") || el.isKitVirtualSpacer
            if !isVirtualSpacer && (inGrowthSpec != nil || el.foldGlideSpec != nil) {
                let gKey = el.foldGlideSpec != nil ? "fold:\(path)" : "growth:\(path)"
                if let entry = growthRows[gKey] {
                    let t = entry.track
                    let diff = abs(t.h - t.target)
                    let clampStreamingHeight = entry.needsStreamingHeightClamp
                    let landedFoldExiting = (el.foldGlideSpec != nil && t.isShut && !t.moving && foldRowHoldsExiting(rowPath: path))
                    let clampCollapse = (el.foldGlideSpec != nil && t.h > t.target + 0.1) || t.isShuttingFold || landedFoldExiting
                    let overflows = entry.edge.overflow && (t.streaming || t.isPaced)
                    // A width rewrap can defer the retarget even though the old
                    // height is settled. Hold the box as well as the track so
                    // scroll bounds do not jump one commit before release.
                    let holdingRewrap = growthStacks[parentPath]?.pendingHeights[gKey] != nil
                    if t.moving || clampStreamingHeight || landedFoldExiting || entry.featherDepth > 0.01 || holdingRewrap {
                        if t.h < t.target - 1e-4 || clampStreamingHeight || clampCollapse || diff > 1e-4 || holdingRewrap {
                            let height = max(0, t.h)
                            let border = el.layout.borderLayout
                                ? TaffyBridge.snappedBorderSides(el.borderSides ?? .all(el.borderWidth), pixelScale: pixelScale)
                                : el.layout.border
                            let insetHeight = max(0, el.layout.padding.top) + max(0, el.layout.padding.bottom) + border.top + border.bottom
                            out.layout.usesNaturalGrowthContents = height < insetHeight
                            let boxHeight = el.layout.boxSizingBorderBox || height < insetHeight ? height : height - insetHeight
                            // Natural layout has already rounded whole rows.
                            // Do not quantize a spring sample a second time.
                            out.layout.transientGrowthHeight = wholeRows && boxHeight.rounded() != boxHeight
                            out.layout.height = .points(boxHeight)
                            out.layout.minHeight = .points(boxHeight)
                            out.layout.maxHeight = .points(boxHeight)
                            if entry.edge.clip && !overflows {
                                out.layout.clipOverflow = true
                            }
                        }
                        if let depth = entry.signedFeather {
                            out.clipFade = SIMD4(0, 0, 0, depth)
                        }
                        if (el.joinedRowFaceKey != nil || clampStreamingHeight)
                            && (el.layout.clipOverflow != out.layout.clipOverflow || el.clipFade != out.clipFade) {
                            out.growthReveal = GrowthReveal(authoredClip: el.layout.clipOverflow, authoredFade: el.clipFade)
                        }
                    }
                }
            }

            let nextGrowth = virtualGrowthSpec(el, path: path)
            if !el.children.isEmpty {
                var childSeen: [String: Int] = [:]
                out.children = el.children.enumerated().map { idx, ch in
                    walk(ch, parentPath: path, siblingIndex: idx, siblingKeysSeen: &childSeen, inGrowthSpec: nextGrowth, wholeRows: out.layout.isWholeRowsColumn)
                }
            }
            return out
        }
        var rootSeen: [String: Int] = [:]
        return walk(rootEl, parentPath: "", siblingIndex: 0, siblingKeysSeen: &rootSeen, inGrowthSpec: nil)
    }

    internal func advanceGrowthRows(at now: Double, headers: [String: String], markRelayoutDirty: Bool = true) -> Bool {
        var flushedHold = false
        let prevNow = lastGrowthStepTime
        let hasDeferredAtEnd = growthStacks.values.contains { !$0.pendingHeights.isEmpty || !$0.closing.isEmpty || !$0.runs.isEmpty }
        let hasClosing = kitHooks.growthStacks.values.contains { !$0.closing.isEmpty }
        let wallStep = prevNow.map { max(0, now - $0) } ?? (1.0 / 60.0)
        let windowScale = Double(max(0, cxSettings.viewTimeScale))
        let dt = min(1, wallStep * windowScale)
        lastGrowthStepTime = now

        func flushReleasedHolds(at checkTime: Double) {
            for (sp, var stack) in growthStacks {
                var dirtyStack = false
                if !stack.pendingHeights.isEmpty && !stack.widthHold.defers(at: checkTime) {
                    for (gKey, pendingH) in stack.pendingHeights {
                        if var entry = growthRows[gKey], abs(entry.track.target - pendingH) > 0.1 {
                            entry.track.retarget(pendingH)
                            growthRows[gKey] = entry
                            flushedHold = true
                        }
                    }
                    stack.pendingHeights.removeAll(keepingCapacity: true)
                    dirtyStack = true
                }
                for (gKey, closeAt) in stack.closing where checkTime >= closeAt {
                    if var entry = growthRows[gKey], entry.track.target > 0.0 {
                        if reducedMotion {
                            entry.track = GrowTrack.settled(0)
                        } else {
                            entry.track.retarget(0)
                        }
                        growthRows[gKey] = entry
                        flushedHold = true
                    }
                }
                if dirtyStack {
                    growthStacks[sp] = stack
                }
            }
        }

        if growthRows.isEmpty && !hasDeferredAtEnd && !hasClosing {
            return false
        }

        if dt <= 0 {
            flushReleasedHolds(at: now)
            if flushedHold && markRelayoutDirty {
                needsCommit = true
                commitWhyPending |= CommitWhy.relayout
                pendingGrowthRelayout = true
            }
            let hasPending = growthStacks.values.contains { !$0.pendingHeights.isEmpty || !$0.closing.isEmpty || !$0.runs.isEmpty }
            let closingMoving = kitHooks.growthStacks.values.contains { $0.closing.values.contains { $0.track.moving } }
            return hasPending || growthRows.values.contains { $0.track.moving } || closingMoving || !slice2State.liveContentSlides.slides.isEmpty
        }

        let substeps = GrowthSteps(duration: Float(dt))
        let startHeights = growthRows.mapValues { $0.track.h }
        var anyChanged = false
        var anyMoving = false
        var restored: [(gKey: String, r: Float)] = []
        var gave: [(gKey: String, d: Float, finished: Bool)] = []
        var settledRows: [String] = []
        if !substeps.isEmpty {
            var working = growthRows
            var workingStacks = growthStacks
            let initialHeights: [String: Float] = working.mapValues { $0.track.h }
            // Resolve stacks in document order. A row that starts at zero
            // waits for a paced predecessor to reveal its last point. The
            // predecessor knows to speed up only while a successor waits.
            var covered = Set<String>()
            for (sp, var stack) in workingStacks {
                let runKeys = Self.stepGrowthRuns(stack: &stack, grows: &working,
                                                 by: substeps, spring: stack.spring, edge: stack.edge)
                let waiting = stack.order.lastIndex { k in
                    guard stack.closing[k] == nil, let g = working[k]?.track else { return false }
                    return g.h <= 1e-4 && (g.target > 0 || (stack.pendingHeights[k] ?? 0) > 0)
                }
                var pacedAbove = false
                var heldAbove = false
                for (index, key) in stack.order.enumerated() {
                    guard var entry = working[key] else { continue }
                    covered.insert(key)
                    let closing = stack.closing[key] != nil
                    if let closeAt = stack.closing[key], now >= closeAt, entry.track.target > 0 {
                        if reducedMotion { entry.track = GrowTrack.settled(0) }
                        else { entry.track.retarget(0) }
                        flushedHold = true
                    }
                    // Maintain one top-to-bottom reveal front. If a newly
                    // opening row waits on a stream, hold any downward change
                    // below it too, even when an active width hold expires.
                    let pending = stack.pendingHeights[key]
                    let inRun = runKeys.members.contains(key)
                    let heldRun = runKeys.held.contains(key)
                    var heldZero = !closing && (heldRun || (!inRun && pacedAbove && entry.track.h <= 1e-4
                        && (entry.track.target > 0 || (pending ?? 0) > 0)))
                    let held = !closing && (heldRun || (!inRun
                        && (heldZero || (heldAbove && entry.track.target < entry.track.h - 1e-4))))
                    let superseded = !entry.track.streaming && index < (waiting ?? 0)
                    entry.track.setSuperseded(superseded)
                    if !inRun && !held && !entry.track.moving && entry.track.isPaced,
                       let previous = entry.track.restedAt {
                        let nodeScale = growthClockScale(at: Self.growthRowPath(forKey: key))
                        let unstepped = max(0, max(0, now - previous) * windowScale - dt)
                        entry.track.advanceRest(Float(unstepped * nodeScale))
                    }
                    if !inRun && (!held || pending != nil) {
                        var subNow = now - dt / windowScale
                        for step in substeps {
                            if !stack.pendingHeights.isEmpty && !stack.widthHold.defers(at: subNow),
                               let pendingH = stack.pendingHeights.removeValue(forKey: key) {
                                entry.track.retarget(pendingH)
                                flushedHold = true
                            }
                            let stepZero = !closing && pacedAbove && entry.track.h <= 1e-4 && entry.track.target > 0
                            let stepHeld = !closing && (stepZero || (heldAbove && entry.track.target < entry.track.h - 1e-4))
                            heldZero = heldZero || stepZero
                            subNow += Double(step) / windowScale
                            if stepHeld {
                                if stack.pendingHeights[key] == nil { break }
                                continue
                            }
                            entry.track.step(by: step, spring: entry.spring, edge: entry.edge,
                                             carryingTail: index + 2 == stack.order.count, superseded: superseded)
                        }
                    }
                    entry.track.restedAt = !entry.track.moving && entry.track.isPaced ? now : nil
                    heldAbove = heldAbove || heldZero
                    if !closing && !entry.track.streaming && entry.track.isPaced && entry.track.h + 1 < entry.track.target {
                        pacedAbove = true
                    }
                    if let before = initialHeights[key], before > 1e-4, entry.track.mask > 0 {
                        let path = Self.growthRowPath(forKey: key)
                        if let i = nodeByPath[path], kitHooks.unseenPresence.frameById[flatNodes[i].nodeId]?.visible == false {
                            entry.track.mask = 0
                        }
                    }
                    working[key] = entry
                }
                // A row can disappear during a width hold.
                if !stack.pendingHeights.isEmpty && !stack.widthHold.defers(at: now - dt) {
                    stack.pendingHeights = stack.pendingHeights.filter { working[$0.key] != nil }
                }
                workingStacks[sp] = stack
            }
            for (key, var entry) in working {
                // Standalone folds and Swift's legacy growth hooks have no
                // stack. They advance on the same substep clock.
                if !covered.contains(key) {
                    for step in substeps {
                        entry.track.step(by: step, spring: entry.spring, edge: entry.edge, carryingTail: false)
                    }
                }
                if !entry.track.moving { entry.contentSlide = nil }
                if let prev = growthRows[key]?.track {
                    if let vp = slice2State.growthScrollByKey[key], entry.track.h > prev.h {
                        slice2State.growthGrownByScrollPath[vp, default: 0] += entry.track.h - prev.h
                    }
                    if abs(entry.track.h - prev.h) > 1e-5 || abs(entry.track.mask - prev.mask) > 1e-5
                        || (prev.moving && !entry.track.moving) {
                        anyChanged = true
                    }
                }
                working[key] = entry
            }
            if !slice2State.liveContentSlides.slides.isEmpty {
                let rows = Set(slice2State.liveContentSlides.slides.map(\.row))
                for row in rows {
                    guard let node = mountedNode(row) else {
                        slice2State.liveContentSlides.land(row: row)
                        continue
                    }
                    let prefix = node.el.foldGlideSpec == nil ? "growth:" : "fold:"
                    guard let entry = working[prefix + node.path] else {
                        slice2State.liveContentSlides.land(row: row)
                        continue
                    }
                    slice2State.liveContentSlides.step(row: row, growth: entry.track, spring: entry.spring, steps: substeps)
                }
                anyChanged = true
            }
            for (sp, var stack) in workingStacks where !stack.closing.isEmpty {
                let prevOrderCount = stack.order.count
                stack.order.removeAll { k in
                    let keep = stack.closing[k] == nil || working[k].map { $0.track.h > 0.01 || $0.track.target > 0 } ?? false
                    if !keep {
                        working.removeValue(forKey: k)
                    }
                    return !keep
                }
                if stack.order.count != prevOrderCount {
                    anyChanged = true
                }
                stack.closing = stack.closing.filter { stack.order.contains($0.key) }
                workingStacks[sp] = stack
            }
            for (k, var entry) in working {
                let r = entry.track.restore
                if r > 0 {
                    entry.track.restore = 0
                    restored.append((gKey: k, r: r))
                }
                if let share = entry.track.give, let h0 = initialHeights[k] {
                    let d = (h0 - entry.track.h) * share
                    if abs(d) > 1e-6 || !entry.track.moving {
                        gave.append((gKey: k, d: d, finished: !entry.track.moving))
                    }
                }
                if !entry.track.moving && entry.track.give != nil {
                    entry.track.give = nil
                }
                working[k] = entry
            }
            settledRows = markGrowthSettled(&working)
            growthStacks = workingStacks
            growthRows = working
            anyMoving = growthRows.contains { k, entry in
                entry.track.moving || abs(entry.track.h - (startHeights[k] ?? entry.track.h)) > 1e-5
            } || growthStacks.values.contains { !$0.runs.isEmpty }
        }
        for (gKey, r) in restored where gKey.hasPrefix("fold:") {
            let rowPath = String(gKey.dropFirst(5))
            if let ri = nodeByPath[rowPath],
               let sIdx = flatNodes[ri].enclosingVScrollIndex {
                let vpPath = flatNodes[sIdx].path
                if !wasPinnedToBottom.contains(vpPath) {
                    let cur = scrollOffsets[vpPath] ?? .zero
                    let next = Vec2(cur.x, cur.y + r)
                    scrollOffsets[vpPath] = next
                    let maxOld = scrollMaxExtents[vpPath] ?? .zero
                    scrollMaxExtents[vpPath] = Vec2(maxOld.x, max(maxOld.y, next.y))
                    let vpNid = NodeId.hash("scroll:\(vpPath)")
                    scrollStore.snap(vpNid, Props.SCROLL, to: next)
                    for idx in scrollRequestsState.keeps.indices where scrollRequestsState.keeps[idx].viewport == vpPath {
                        if let kIdx = nodeByPath[scrollRequestsState.keeps[idx].path], kIdx <= ri {
                            scrollRequestsState.keeps[idx].was -= r
                        }
                    }
                }
            }
        }
        for (gKey, d, finished) in gave {
            if let headerPath = headers[gKey] {
                lowerFoldHold(headerPath: headerPath, delta: d, finished: finished)
            }
        }
        flushReleasedHolds(at: now)
        if hasClosing {
            for (stackPath, var stack) in kitHooks.growthStacks where !stack.closing.isEmpty {
                var finished: [String] = []
                for (seg, var row) in stack.closing {
                    let prevH = row.track.h
                    for step in substeps {
                        row.track.step(by: step, spring: row.spring, edge: row.edge, carryingTail: false)
                    }
                    if abs(row.track.h - prevH) > 0.05 || !row.track.moving {
                        anyChanged = true
                    }
                    if !row.track.moving && row.track.h <= 0.01 {
                        finished.append(seg)
                    } else {
                        anyMoving = true
                        stack.closing[seg] = row
                    }
                }
                for seg in finished {
                    stack.closing.removeValue(forKey: seg)
                    stack.order.removeAll { $0 == seg }
                }
                kitHooks.growthStacks[stackPath] = stack
            }
        }
        let hasPendingHold = growthStacks.values.contains { !$0.pendingHeights.isEmpty || !$0.closing.isEmpty || !$0.runs.isEmpty }
        if (anyChanged || flushedHold) && markRelayoutDirty {
            needsCommit = true
            commitWhyPending |= CommitWhy.relayout
            pendingGrowthRelayout = true
        }
        deliverGrowthSettled(settledRows, at: now)
        return anyMoving || hasPendingHold || !slice2State.liveContentSlides.slides.isEmpty
    }

    // MARK: - Post-Commit Virtual Measurements & onVisibleRows

    /// Expansion emits a leading spacer, the contiguous mounted window, and a trailing
    /// spacer. Measure that same window by index while the solved children are in hand.
    private func recordVirtualHeights(
        in el: El<State>, solved: LayoutEngine.ResultNode,
        mounted: RuntimeVirtualListState.VirtualMountedSnapshot, list: inout RuntimeVirtualListState
    ) {
        let pinnedCount = mounted.pinnedHeader == nil ? 0 : 1
        let start = (mounted.topSpacerH > 0 ? 1 : 0) + pinnedCount
        let keys = mounted.mountedKeys
        let expectedCount = start + keys.count + (mounted.botSpacerH > 0 ? 1 : 0)
        if solved.children.count == expectedCount, el.children.count == expectedCount,
           mounted.range.count == keys.count, mounted.range.upperBound <= list.lastKeys.count,
           list.rowPlaces.index(of: "__v_top_spacer") == nil, list.rowPlaces.index(of: "__v_bot_spacer") == nil,
           keys.indices.allSatisfy({ offset in
               let key = keys[offset]
               return list.lastKeys[mounted.range.lowerBound + offset] == key && el.children[start + offset].storageKeyId == key
           }) {
            for offset in keys.indices {
                let size = solved.children[start + offset].layout.localRect
                let height = list.axisExtent(width: size.width, height: size.height)
                if height > 0.5 { list.measuredByKey.setHeight(height, at: mounted.range.lowerBound + offset) }
            }
            if let header = mounted.pinnedHeader, header < list.lastKeys.count,
               el.children[start - 1].storageKeyId == list.lastKeys[header] {
                let height = solved.children[start - 1].layout.localRect.height
                if height > 0.5 { list.measuredByKey.setHeight(height, at: header) }
            }
            return
        }

        // A cached tree can differ from the current window. Match its resolved sibling
        // paths, including spacer key collisions, exactly as the normal flatten pass does.
        var seen: [String: Int] = [:]
        var heights: [String: Float] = [:]
        for index in 0..<min(el.children.count, solved.children.count) {
            let (segment, _) = layoutPathSegment(keyId: el.children[index].storageKeyId, siblingIndex: index, siblingKeysSeen: &seen)
            let size = solved.children[index].layout.localRect
            let height = list.axisExtent(width: size.width, height: size.height)
            if height > 0.5 { heights[segment] = height }
        }
        for key in keys {
            if let height = heights["@\(key)"] { list.measuredByKey[key] = height }
        }
    }

    /// Keep the virtual window anchored to natural row heights throughout a growth animation.
    /// The solved layout contains those heights before growth constrains the presented rows.
    internal func measureVirtualsFromSolved(
        expandedRoot: El<State>,
        solvedRoot: LayoutEngine.ResultNode,
        expansion: VirtualExpansionContext,
        pinBottom: Bool
    ) -> Bool {
        guard expansion.anyVirtualList, !expansion.listMeta.isEmpty else { return false }
        var mountedByPath: [String: RuntimeVirtualListState.VirtualMountedSnapshot] = [:]
        for meta in expansion.listMeta { mountedByPath[meta.listPath] = meta.mounted }
        let scrollPathSet = Set(expansion.listMeta.map(\.scrollPath))
        // Only the lists, their immediate row heights and their viewports affect virtual measurement.
        // Avoid copying and visiting every descendant of every mounted row just to find those nodes.
        var ancestorPaths = Set<String>()
        for target in Set(mountedByPath.keys).union(scrollPathSet) {
            var parent = target[...]
            while let separator = parent.lastIndex(of: "/") {
                parent = parent[..<separator]
                if !ancestorPaths.insert(String(parent)).inserted { break }
            }
        }
        var listWorldY: [String: Float] = [:]
        var listWorldX: [String: Float] = [:]
        var listWidths: [String: Float] = [:]
        var scrollRects: [String: (y: Float, size: Vec2, maximum: Float)] = [:]
        var scrollWorldX: [String: Float] = [:]

        let rootKey = expandedRoot.storageKeyId
        let rootPath = rootKey.map { "/@\($0)" } ?? "/0"
        typealias WalkEntry = (el: El<State>, solved: LayoutEngine.ResultNode, path: String, worldY: Float, worldX: Float)
        var stack: [WalkEntry] = [(expandedRoot, solvedRoot, rootPath, solvedRoot.layout.localRect.y, solvedRoot.layout.localRect.x)]
        while let cur = stack.popLast() {
            if cur.el.layout.displayNone { continue }
            let lr = cur.solved.layout.localRect
            if scrollPathSet.contains(cur.path) {
                scrollRects[cur.path] = (cur.worldY, Vec2(lr.width, lr.height), max(0, cur.solved.layout.contentSize.y - lr.height))
                scrollWorldX[cur.path] = cur.worldX
            }
            if let mounted = mountedByPath[cur.path], var list = virtualLists[cur.path] {
                listWorldY[cur.path] = cur.worldY
                listWorldX[cur.path] = cur.worldX
                listWidths[cur.path] = lr.width
                recordVirtualHeights(in: cur.el, solved: cur.solved, mounted: mounted, list: &list)
                virtualLists[cur.path] = list
            }
            guard ancestorPaths.contains(cur.path) else { continue }
            var childSeen: [String: Int] = [:]
            let n = min(cur.el.children.count, cur.solved.children.count)
            var nextEntries: [WalkEntry] = []
            nextEntries.reserveCapacity(n)
            for cIdx in 0..<n {
                let childEl = cur.el.children[cIdx]
                let childSolved = cur.solved.children[cIdx]
                let (seg, _) = layoutPathSegment(keyId: childEl.storageKeyId, siblingIndex: cIdx, siblingKeysSeen: &childSeen)
                let wy = cur.worldY + childSolved.layout.localRect.y
                let childPath = childEl.portalMeta?.path(childEl.storageKeyId) ?? "\(cur.path)/\(seg)"
                nextEntries.append((childEl, childSolved, childPath, wy, cur.worldX + childSolved.layout.localRect.x))
            }
            stack.append(contentsOf: nextEntries.reversed())
        }

        var needsRetry = false
        for meta in expansion.listMeta {
            guard listWorldY[meta.listPath] != nil, var vState = virtualLists[meta.listPath],
                  let sInfo = scrollRects[meta.scrollPath] else { continue }
            vState.measuredByKey.prepareOffsets(estimated: meta.estimate, gap: vState.gap)
            var proportional = false
            if !resizeProportions.isEmpty {
                let result = confirmResizeOffset(&vState, path: meta.listPath, size: sInfo.size, localMaximum: sInfo.maximum)
                proportional = result.applied
                if result.retry { needsRetry = true }
            }
            vState.rememberViewport(vState.axisMain(sInfo.size), in: viewport)
            virtualLists[meta.listPath] = vState
            scrollViewportSizes[meta.scrollPath] = sInfo.size
            if virtualGridNeedsRetry(listPath: meta.listPath, laidOutWidth: listWidths[meta.listPath]) { needsRetry = true }
            let vpH = max(1, vState.axisMain(sInfo.size))
            let mounted = vState.lastMountedRange
            let count = vState.lastKeys.count
            guard count > 0 else { continue }
            let (prefix, total) = vState.computeOffsets(estimated: meta.estimate)
            let topOffset = vState.axis.horizontal
                ? max(0, (listWorldX[meta.listPath] ?? scrollWorldX[meta.scrollPath] ?? 0) - (scrollWorldX[meta.scrollPath] ?? 0))
                : max(0, (listWorldY[meta.listPath] ?? sInfo.y) - sInfo.y)
            // a1c125853 (`virtuals.rs`): a keep on the viewport leaves its offset to the keep.
            // The probe deliberately mounted the destination before applying
            // the bottom request. Checking the old reader would see a gap
            // on every retry and eventually force a full document mount.
            let sticky = !vState.axis.horizontal && !isTouchOwning(path: meta.scrollPath, horizontal: false)
                && !scrollCommands.released.contains(meta.scrollPath) &&
                ((pinBottom && meta.stickBottom) || (!viewportKept(meta.scrollPath) && wasPinnedToBottom.contains(meta.scrollPath)))
            let pinned = sticky || probesVirtualTail(vState, viewport: meta.scrollPath, list: meta.listPath)
            var rawOff = vState.axisMain(scrollOffsets[meta.scrollPath]) ?? 0
            let destination = immediateVirtualDestination(vState, path: meta.listPath, prefix: prefix,
                                                          viewport: vpH, offset: max(0, rawOff - topOffset))
            if !proportional, !vState.noAnchor, destination == nil, !pinned,
               let anchorKey = vState.lastAnchorKey,
               !scrollRequestsState.ownsAnchor(meta.scrollPath),
               let anchorIdx = vState.rowPlaces.index(of: anchorKey) {
                let start = Double(vState.padTop) + prefix.wide(anchorIdx)
                let prefixDelta = start - vState.lastAnchorPrefixY
                if abs(prefixDelta) > 0.25 {
                    let maximum = Double(topOffset + vState.padTop + vState.padBottom - vpH) + prefix.extents.totalExtent
                    let position = shiftScrollAnchor(path: meta.scrollPath, horizontal: vState.axis.horizontal,
                                                     delta: prefixDelta, limit: maximum)
                    rawOff = Float(position[vState.axis.horizontal ? 0 : 1])
                    virtualLists[meta.listPath]?.lastAnchorPrefixY = start
                }
            }
            let maxOff = max(0, vState.extent(total: total) - vpH)
            let actualOffset = max(0, min(maxOff, rawOff - topOffset))
            let offset = vState.revealWindowOffset(row: destination, prefix: prefix, viewport: vpH, from: actualOffset)
            if vState.leavesVisibleGap(offset: offset, viewport: vpH, prefix: prefix, pinned: pinned) {
                needsRetry = true
            }
            let (postWanted, postMissing) = vState.postMeasureWindowNeed(
                offset: offset,
                viewport: vpH,
                prefix: prefix,
                count: count,
                mounted: mounted,
                indexed: meta.indexed,
                pinned: pinned
            )
            if proportional, vState.needsWindow(offset: offset, viewport: vpH, prefix: prefix, count: count, pinned: pinned) {
                needsRetry = true
            }
            virtualLists[meta.listPath]?.wantsMoreFrames = postWanted
            virtualLists[meta.listPath]?.missingOverscanRows = postMissing
        }
        return needsRetry
    }

    private func probesVirtualTail(_ state: borrowing RuntimeVirtualListState, viewport: String, list: String) -> Bool {
        guard !state.axis.horizontal, !state.nested else { return false }
        return pendingBottomProbe(viewport: viewport, list: list)
    }

    private func pendingBottomProbe(viewport: String, list: String) -> Bool {
        pendingScrollBottoms.contains { request in
            if let owner = scrollViewportForOffset(key: request.key, x: nil, y: 0) {
                return flatNodes[owner].path == viewport
            }
            // The list may be appearing for the first time. Match its own
            // key or a containing wrapper up to the viewport, never a key
            // higher up or inside another scrollport.
            let container = viewport.lastIndex(of: "/").map { String(viewport[..<$0]) } ?? ""
            return Self.inScrollRevealScope(request.key, path: list)
                && !Self.inScrollRevealScope(request.key, path: container)
        }
    }

    internal func virtualListsNeedWindowUpdate() -> Bool {
        if activeVirtualPaths.isEmpty { return false }
        for listPath in activeVirtualPaths {
            guard let index = nodeByPath[listPath], !flatNodes[index].isHidden, !subtreeExiting(index),
                  var vState = virtualLists[listPath] else { continue }
            if vState.wantsMoreFrames { return true }
            let est = nodeByPath[listPath].map { flatNodes[$0].el.effectiveVirtualEstimate } ?? 40
            let scrollIdx = nodeByPath[listPath].flatMap {
                Self.virtualListScrollIndex(listIdx: $0, list: vState, byPath: nodeByPath, nodes: flatNodes)
            }
            let scrollPath = scrollIdx.map { flatNodes[$0].path } ?? listPath
            let vpH = max(1, vState.axisMain(scrollViewportSizes[scrollPath]) ?? vState.axisMain(viewport))
            let offsetY = vState.axisMain(scrollOffsets[scrollPath]) ?? 0
            let (prefix, total) = vState.computeOffsets(estimated: est)
            let stickBottom = !vState.axis.horizontal && scrollIdx.map { flatNodes[$0].el.layout.stickBottom } == true
                && wasPinnedToBottom.contains(scrollPath)
            vState.setCamera(preciseScrollOffset(path: scrollPath))
            let (offset, pinned) = vState.at(offsetY, pinned: stickBottom, total: total)
            if vState.needsWindow(offset: offset, viewport: vpH, prefix: prefix, count: vState.lastKeys.count, pinned: pinned) {
                return true
            }
        }
        return false
    }

    internal func updateVirtualVisibleRowsOnScroll() {
        for listPath in activeVirtualPaths {
            syncVirtualVisibleRange(for: listPath)
        }
    }

    private func syncVirtualVisibleRange(for listPath: String) {
        guard let index = nodeByPath[listPath], !flatNodes[index].isHidden, !subtreeExiting(index),
              var vState = virtualLists[listPath] else { return }
        let est = nodeByPath[listPath].map { flatNodes[$0].el.effectiveVirtualEstimate } ?? 40
        let scrollIdx = nodeByPath[listPath].flatMap {
            Self.virtualListScrollIndex(listIdx: $0, list: vState, byPath: nodeByPath, nodes: flatNodes)
        }
        let scrollPath = scrollIdx.map { flatNodes[$0].path } ?? listPath
        let vpH = max(1, vState.axisMain(scrollViewportSizes[scrollPath]) ?? vState.axisMain(viewport))
        let offsetY = vState.axisMain(scrollOffsets[scrollPath]) ?? 0
        let (prefix, total) = vState.computeOffsets(estimated: est)
        // Where the laid-out list stands in its viewport's content (`top`, `tail`).
        let placedBefore = (vState.top, vState.tail)
        if let lIdx = nodeByPath[listPath], let sIdx = scrollIdx {
            Self.measureVirtualPlacement(&vState, listIdx: lIdx, scrollIdx: sIdx, nodes: flatNodes)
        }
        if let size = scrollViewportSizes[scrollPath] {
            vState.rememberViewport(vState.axisMain(size), in: viewport)
        }
        let stickyPin = !vState.axis.horizontal && nodeByPath[scrollPath].map { flatNodes[$0].el.layout.stickBottom } == true
            && wasPinnedToBottom.contains(scrollPath)
        vState.setCamera(preciseScrollOffset(path: scrollPath))
        let (listOffsetY, listPinned) = vState.locate(offsetY, pinned: stickyPin, total: total)
        let vis = vState.visibleRange(offset: listOffsetY, viewport: vpH, prefix: prefix, count: vState.lastKeys.count)

        vState.rememberAnchor(vis, at: listOffsetY, prefix: prefix, pinned: listPinned)
        vState.lastCommittedCamera = vState.camera

        // A list placed somewhere new in its viewport (a section opening above it, a nested
        // list's first layout) windows where it now stands.
        if abs(vState.top - placedBefore.0) > 0.5 || abs(vState.tail - placedBefore.1) > 0.5,
           vState.needsWindow(offset: listOffsetY, viewport: vpH, prefix: prefix, count: vState.lastKeys.count, pinned: listPinned) {
            needsCommit = true
            commitWhyPending |= CommitWhy.virtual
        }
        vState.lastCommittedOffsetY = offsetY
        virtualLists[listPath] = vState
    }

    /// Re-anchors and expands active virtual lists after a full measure pass when newly measured
    /// row heights shift the scroll anchor or overflow the mounted overscan window (`measure.rs:135`).
    internal func prepareVirtualRemeasureAfterFullPass(
        _ pass: MeasurePassResult,
        savedVirtuals: [String: RuntimeVirtualListState],
        savedScrollOffsets: [String: Vec2],
        savedScrollMaxExtents: [String: Vec2],
        savedScrollViewportSizes: [String: Vec2],
        savedScrollContentSizes: [String: Vec2],
        savedWasPinned: Set<String>,
        savedGrowthRows: [String: RuntimeGrowthEntry]
    ) -> Bool {
        guard pass.virtualExpansion.anyVirtualList else { return false }
        var updatedLists: [String: RuntimeVirtualListState] = [:]
        var updatedScrollYs: [String: Float] = [:]
        var updatedScrollXPaths: Set<String> = []
        for listPath in activeVirtualPaths {
            if let i = pass.byPath[listPath], pass.nodes[i].isHidden { continue }
            guard let vBefore = savedVirtuals[listPath],
                  var vAfter = virtualLists[listPath],
                  vBefore.lastKeys == vAfter.lastKeys,
                  !vBefore.lastMountedRange.isEmpty else {
                continue
            }
            let scrollIdx = pass.byPath[listPath].flatMap {
                Self.virtualListScrollIndex(listIdx: $0, list: vAfter, byPath: pass.byPath, nodes: pass.nodes)
            }
            let scrollPath = scrollIdx.map { pass.nodes[$0].path } ?? listPath
            let hasPendingReveal = pendingScrollReveals.contains { req in
                Self.inScrollRevealScope(req.scope, path: listPath)
            }
            if resizeProportions[scrollPath]?.applied == true
                || pendingBottomProbe(viewport: scrollPath, list: listPath)
                || scrollRequestsState.ownsAnchor(scrollPath) || directScrolledPaths.contains(scrollPath) || hasPendingReveal {
                continue
            }
            let est = pass.byPath[listPath].map { pass.nodes[$0].el.effectiveVirtualEstimate } ?? 40
            let vpH = scrollIdx.map { max(1, vAfter.axisExtent(pass.nodes[$0].targetRect)) } ?? max(1, vAfter.axisMain(viewport))
            let stickyPin = !vAfter.axis.horizontal && scrollIdx.map { pass.nodes[$0].el.layout.stickBottom } == true
                && savedWasPinned.contains(scrollPath)
            let (prefixBefore, totalBefore) = vBefore.computeOffsets(estimated: est)
            let oldY = vBefore.axisMain(savedScrollOffsets[scrollPath]) ?? 0
            var located = vBefore
            let (oldListY, oldPinned) = located.locate(oldY, pinned: stickyPin, total: totalBefore)
            let visBefore = vBefore.visibleRange(offset: oldListY, viewport: vpH, prefix: prefixBefore, count: vBefore.lastKeys.count)

            // Where the list now stands in its viewport's content (`top`, `tail`, as laid out).
            if let lIdx = pass.byPath[listPath], let sIdx = scrollIdx {
                Self.measureVirtualPlacement(&vAfter, listIdx: lIdx, scrollIdx: sIdx, nodes: pass.nodes)
            }
            let (prefixAfter, totalAfter) = vAfter.computeOffsets(estimated: est)
            let nextY: Float
            if isTouchOwning(path: scrollPath, horizontal: vAfter.axis.horizontal) {
                // The key-based correction applied while mounting is already
                // in raw pan space. Reapplying an ordinal-based adjustment
                // here would erase overscroll or shift a prepend twice.
                nextY = vAfter.axisMain(scrollOffsets[scrollPath]) ?? oldY
            } else if stickyPin {
                // The viewport's own pin moves its offset; a nested list stands where it leaves it.
                nextY = vAfter.nested ? oldY : max(0, vAfter.top + vAfter.extent(total: totalAfter) - vpH)
            } else if !oldPinned, !located.passed,
                      !vAfter.noAnchor, let aIdx = vBefore.eligibleAnchorRow(in: visBefore),
                      aIdx < prefixBefore.count,
                      aIdx < prefixAfter.count {
                let delta = vAfter.padTop + prefixAfter[aIdx] - vBefore.padTop - prefixBefore[aIdx]
                let listY = max(0, min(max(0, vAfter.extent(total: totalAfter) - vpH), oldListY + delta))
                nextY = max(0, oldY + listY - oldListY)
                vAfter.lastAnchorKey = vAfter.lastKeys[aIdx]
                vAfter.lastAnchorLocalY = oldListY - (vBefore.padTop + prefixBefore[aIdx])
            } else {
                nextY = oldY
            }
            let shifted = abs(nextY - oldY) > 0.05
            let (nextListY, nextPinned) = vAfter.locate(nextY, pinned: stickyPin, total: totalAfter)
            let windowShort = vAfter.leavesVisibleGap(offset: nextListY, viewport: vpH, prefix: prefixAfter, pinned: nextPinned)
            // A list placed somewhere new windows where it now stands (its new `top`/`tail`).
            if shifted || windowShort {
                updatedLists[listPath] = vAfter
                if shifted {
                    if !stickyPin || slice2State.scrollModes[scrollPath]?.hand.laid == nil {
                        updatedScrollYs[scrollPath] = nextY
                    }
                    if vAfter.axis.horizontal { updatedScrollXPaths.insert(scrollPath) }
                }
            }
        }
        guard !updatedLists.isEmpty else { return false }

        virtualLists = savedVirtuals
        scrollOffsets = savedScrollOffsets
        scrollMaxExtents = savedScrollMaxExtents
        scrollViewportSizes = savedScrollViewportSizes
        scrollContentSizes = savedScrollContentSizes
        wasPinnedToBottom = savedWasPinned
        growthRows = savedGrowthRows
        for (lp, vl) in updatedLists {
            virtualLists[lp] = vl
        }
        for (sp, ny) in updatedScrollYs {
            let cur = scrollOffsets[sp] ?? .zero
            let nextOff = updatedScrollXPaths.contains(sp) ? Vec2(ny, cur.y) : Vec2(cur.x, ny)
            scrollOffsets[sp] = nextOff
            scrollStore.snap(NodeId.hash("scroll:\(sp)"), Props.SCROLL, to: nextOff)
        }
        return true
    }

    internal func stepVirtualFillAfterCommit(now: Double) {
        var wanted = false
        var missing = 0
        var moved = false
        var currentOffsets: [String: SIMD2<Double>] = [:]
        for listPath in activeVirtualPaths {
            guard let index = nodeByPath[listPath], !flatNodes[index].isHidden, !subtreeExiting(index),
                  var vState = virtualLists[listPath], vState.isIndexed else { continue }
            let scrollIdx = nodeByPath[listPath].flatMap {
                Self.virtualListScrollIndex(listIdx: $0, list: vState, byPath: nodeByPath, nodes: flatNodes)
            }
            let scrollPath = scrollIdx.map { flatNodes[$0].path } ?? listPath
            let curScroll = scrollOffsets[scrollPath] ?? .zero
            let vpH = max(1, vState.axisMain(scrollViewportSizes[scrollPath]) ?? vState.axisMain(viewport))
            let est = nodeByPath[listPath].map { flatNodes[$0].el.effectiveVirtualEstimate } ?? 40
            let count = vState.lastKeys.count
            let (prefix, total) = vState.computeOffsets(estimated: est)
            let stickyPin = !vState.axis.horizontal && scrollIdx.map { flatNodes[$0].el.layout.stickBottom } == true
                && wasPinnedToBottom.contains(scrollPath)
            // The list's own offset within its window (`window_offset`: `VirtualList::at`).
            vState.setCamera(preciseScrollOffset(path: scrollPath))
            let (listOffsetY, listPinned) = vState.at(vState.axisMain(curScroll), pinned: stickyPin, total: total)
            let (listWanted, listMissing) = vState.fillDemand(
                offset: listOffsetY,
                viewport: vpH,
                prefix: prefix,
                count: count,
                pinned: listPinned
            )
            vState.wantsMoreFrames = listWanted
            vState.deferredOverscan = vState.deferredOverscan && listWanted
            vState.missingOverscanRows = listMissing
            virtualLists[listPath] = vState
            let position = preciseScrollOffset(path: scrollPath)
            currentOffsets[scrollPath] = position
            if listWanted {
                wanted = true
                missing += listMissing
                // A different scroller cannot restart this list's backoff.
                // Adjacent offsets can project to one Float at large distances.
                if let previous = virtualFillLastScrollOffsets[scrollPath] {
                    let delta = position - previous
                    moved = moved || abs(vState.axis.horizontal ? delta.x : delta.y) > 0.5
                }
            }
        }
        virtualFillLastScrollOffsets = currentOffsets

        lastVirtualFillWanted = wanted
        lastVirtualFillMissing = missing
        lastVirtualFillMoved = moved

        let effect = virtualFill.step(.frame(now: now, wanted: wanted, missing: missing, moved: moved))
        // An immediate scroll can remount a second time in the same frame.
        // Only the final measured window can request another fill.
        virtualFillNeedsCommit = effect == .draw
        virtualFillWantsDraw = effect == .draw
    }

    // MARK: - Scroll Requests, FollowEdge & Scroll Callbacks

    /// Physical distances behind the viewport, before edge policy. Preserve
    /// fractional distances at the end of a very long rebased document. A
    /// pinned bottom follows the presented content, including stack slack.
    internal func scrollFadeDistances(for node: FlatNode) -> SIMD4<Double> {
        let path = node.path
        let offset = preciseScrollOffset(path: path)
        let limit = preciseScrollMax(path: path)
        let slack = slice2State.scrollSlacks[path]?.height ?? 0
        let pinned = node.el.layout.stickBottom && wasPinnedToBottom.contains(path)
        let top = offset.y + Double(slice2State.scrollExtraYByPath[path] ?? slack)
        let bottom = pinned ? -Double(slack) : limit.y - top
        let trailing = limit.x - offset.x
        return node.flow == .rtl ? SIMD4(trailing, top, offset.x, bottom) : SIMD4(offset.x, top, trailing, bottom)
    }

    internal func computeScrollFadeSpec(for node: FlatNode) -> EdgeFadeSpec? {
        let el = node.el
        guard el.scrollEdgeFadeWidth > 0 || el.scrollFadeStyle.end != nil else { return nil }
        let axes = el.layout.scrollAxes
        guard !axes.isEmpty else { return nil }
        let hidden = scrollFadeDistances(for: node)
        let style = el.scrollFadeStyle
        let (startStyle, startW) = style.edge(width: el.scrollEdgeFadeWidth, end: false)
        let (endStyle, endW) = style.edge(width: el.scrollEdgeFadeWidth, end: true)
        let startX = axes.contains(.horizontal) && !style.endOnly
        let startY = axes.contains(.vertical) && !style.endOnly
        let leftRamp = ScrollEdgeMath.edgeRamp(style: startStyle, width: startW, hidden: startX ? hidden.x : 0, scale: 1)
        let topRamp = ScrollEdgeMath.edgeRamp(style: startStyle, width: startW, hidden: startY ? hidden.y : 0, scale: 1)
        let rightRamp = ScrollEdgeMath.edgeRamp(style: endStyle, width: endW, hidden: axes.contains(.horizontal) ? hidden.z : 0, scale: 1)
        let botRamp = ScrollEdgeMath.edgeRamp(style: endStyle, width: endW, hidden: axes.contains(.vertical) ? hidden.w : 0, scale: 1)
        guard topRamp.width != 0 || botRamp.width != 0 || leftRamp.width != 0 || rightRamp.width != 0 else { return nil }
        return EdgeFadeSpec(
            rect: intersectRects(node.clipRect, node.targetRect),
            widths: SIMD4<Float>(leftRamp.width, topRamp.width, rightRamp.width, botRamp.width),
            strengths: SIMD4<Float>(repeating: 1.0),
            packedOffsets: SIMD4<Float>(leftRamp.offset, topRamp.offset, rightRamp.offset, botRamp.offset),
            scrollPath: node.path,
            belowSticky: style.belowSticky
        )
    }

    internal func shiftFlatAndSpecsForScrollDeltas(
        _ deltasByScrollPath: [String: Vec2],
        specs: inout [NodeSpec]
    ) {
        guard !deltasByScrollPath.isEmpty, specs.count == flatNodes.count else { return }
        var cumulative = Array(repeating: Vec2.zero, count: flatNodes.count)
        for i in flatNodes.indices {
            if let pIdx = flatNodes[i].parentIndex {
                let p = flatNodes[pIdx]
                let pEl = p.el
                let ownDelta = deltasByScrollPath[p.path] ?? .zero
                let signedOwnX = (p.flow == .rtl) ? ownDelta.x : -ownDelta.x
                let localDelta = Vec2(signedOwnX, -ownDelta.y)
                let inv = Vec2(cumulative[pIdx].x + localDelta.x, cumulative[pIdx].y + localDelta.y)
                cumulative[i] = inv
                // Carry the existing frame and its motion with the viewport before committing the new rect.
                let id = flatNodes[i].nodeId
                scene.translateFrame(id, by: localDelta, screenDelta: inv, carryTakeoff: !launchedFlightIds.contains(id))
                if inv != .zero {
                    let target = flatNodes[i].targetRect.offsetBy(inv)
                    let scale = flatNodes[pIdx].inheritedScale
                    flatNodes[i].move(to: target, by: inv, parentScale: scale)
                    specs[i].rect = specs[i].rect.offsetBy(inv)
                }
                let parentClips = pEl.layout.clipOverflow || pEl.clipRadius != nil || pEl.clipCorners != nil || pEl.clipFade != nil
                flatNodes[i].clipRect = parentClips ? intersectRects(p.clipRect, p.targetRect) : p.clipRect
                if inv != .zero {
                    if var ownSF = flatNodes[i].ownScrollFade {
                        ownSF.rect = intersectRects(flatNodes[i].clipRect, flatNodes[i].targetRect)
                        flatNodes[i].ownScrollFade = ownSF
                    }
                    if var ownCF = flatNodes[i].ownClipFade {
                        ownCF.rect = intersectRects(flatNodes[i].clipRect, flatNodes[i].targetRect)
                        flatNodes[i].ownClipFade = ownCF
                    }
                }
                var inheritedFades = p.activeClipFades
                if let pSF = flatNodes[pIdx].ownScrollFade {
                    inheritedFades.append(pSF)
                }
                if let pCF = flatNodes[pIdx].ownClipFade {
                    inheritedFades.append(pCF)
                }
                flatNodes[i].activeClipFades = inheritedFades
            }
            let path = flatNodes[i].path
            if deltasByScrollPath[path] != nil, let offset = scrollOffsets[path] {
                flatNodes[i].scrollShift = Vec2(flatNodes[i].flow == .rtl ? -offset.x : offset.x,
                                               projectedScrollY(path: path, offset: offset))
                flatNodes[i].ownScrollFade = computeScrollFadeSpec(for: flatNodes[i])
            }
        }
    }

    /// Keeps use the painted box in window coordinates, including turns about the row's or an ancestor's pivot.
    internal func scrollKeepBounds(_ path: String) -> MotionRect? {
        let geometry = hitGeometryByPath[path]
        guard let drawn = geometry?.rect ?? presentedRectByPath[path] else { return nil }
        if let turn = geometry?.turn { return turn.bbox(drawn) }
        // Remove just the scene's 1/64 px rounding. Reusing its snapped
        // coordinates here feeds a different rounding residual into every
        // subsequent anchor-preserving scroll, including a stationary reader.
        guard let index = nodeByPath[path], flatNodes.indices.contains(index),
              (presentedScales[path]?.y ?? 1) == 1 else { return drawn }
        let id = flatNodes[index].nodeId
        guard let exact = scene.exactYF64(id), let shown = scene.presented(id),
              !shown.isMoving else { return drawn }
        let correction = Float(exact - Double(shown.rect.top))
        guard correction != 0 else { return drawn }
        if drawn.top != shown.rect.top {
            // Following a keep can translate an already sampled subtree
            // between scene evaluation and paint. Its previous grid error
            // still belongs to the row if undoing it recovers the new target.
            let top = flatNodes[index].targetRect.top
            guard abs((drawn.top + correction) - top) <= max(top.ulp * 2, 1e-6) else { return drawn }
        }
        return drawn.offsetBy(Vec2(0, correction))
    }

    internal func applyKeepCompensation(
        at now: Double,
        cut: Bool,
        specs: inout [NodeSpec]
    ) -> [String: Vec2] {
        guard !scrollRequestsState.isEmpty else { return [:] }
        _ = now
        _ = cut

        var keepDeltas: [String: Vec2] = [:]
        for index in scrollRequestsState.keeps.indices {
            var keep = scrollRequestsState.keeps[index]
            let path = keep.viewport
            guard let v = nodeByPath[path], flatNodes[v].el.layout.scrollAxes.contains(.vertical) else { continue }
            let resolution = resolveKeep(&keep, viewport: v)
            scrollRequestsState.keeps[index] = keep
            let offset = preciseScrollOffset(path: path).y
            let maximum = preciseScrollMax(path: path).y
            let laid: Double
            switch resolution {
            case .mounted:
                unpinGrowingKeptViewport(path, offset: Float(offset), max: Float(maximum))
                continue
            case .missing: continue
            case .virtual(let top): laid = top
            }
            let want = laid - Double(keep.was)
            let toY = max(0, min(maximum, want))
            let actual = toY - offset
            let stick = flatNodes[v].el.layout.stickBottom
            guard abs(actual) > 1e-6 else {
                if stick && want > maximum + 0.5 && wheelCurvesY[path] == nil { armAtScrollEnd(path) }
                continue
            }
            let current = scrollOffsets[path] ?? .zero
            let previous = projectedScrollY(path: path, offset: current)
            let next = Vec2(current.x, setPreciseScrollY(toY, path: path))
            let projected = projectedScrollY(path: path, offset: next)
            scrollStore.snap(NodeId.hash("scroll:" + path), Props.SCROLL, to: next)
            scrollOffsets[path] = next
            scrollGlidingPaths.remove(path)
            markScrollKeepMoved(path)
            keepDeltas[path] = Vec2(0, projected - previous)
            noteSnapPhaseAnchorShift(viewport: path, delta: actual)
            noteScrollSource(.programmatic, path: path)
            keepLanded(path: path, stick: stick, delta: Float(want - offset), want: want,
                       toY: toY, max: maximum)
        }

        if !keepDeltas.isEmpty {
            shiftFlatAndSpecsForScrollDeltas(keepDeltas, specs: &specs)
        }
        return keepDeltas
    }

    internal func followKeeps(frameOut: inout FrameOutput, at now: Double) -> Bool {
        guard !scrollRequestsState.isEmpty else { return false }

        var givingHeaders: Set<String> = []
        var descendingHeaders: Set<String> = []
        for (gKey, header) in foldHeaders {
            if let entry = growthRows[gKey], let share = entry.track.give {
                descendingHeaders.insert(header)
                let remaining = entry.track.h - entry.track.target
                let withheld = share >= 1 - 1e-4 ? remaining : remaining * (1 - share)
                if withheld < 0.5 { givingHeaders.insert(header) }
            }
        }
        scrollRequestsState.stepEndTakesOver(
            givingHeaders: givingHeaders,
            isPinned: { wasPinnedToBottom.contains($0) }
        )

        var deltas: [String: Vec2] = [:]
        for k in scrollRequestsState.keeps {
            guard let tIdx = nodeByPath[k.path],
                  let vIdx = flatNodes[tIdx].enclosingVScrollIndex,
                  flatNodes[vIdx].path == k.viewport,
                  let drawnI = scrollKeepBounds(k.path),
                  let drawnS = scrollKeepBounds(k.viewport) else {
                continue
            }
            let sNode = flatNodes[vIdx]
            let scale = presentedScales[k.viewport]?.y ?? sNode.inheritedScale
            guard scale > 1e-4 else { continue }
            let delta = (drawnI.top - drawnS.top) / scale - k.was
            let giving = k.hold.map { $0.justFinishedGive || descendingHeaders.contains($0.path) } ?? false
            let clamped = delta < 0 && k.hold.map { hold in
                guard hold.justFinishedShut || foldHeaderShutting(hold.path),
                      let header = scrollKeepBounds(hold.path) else { return false }
                return (header.top - drawnS.top) / scale <= hold.inset - 1.0 / 64.0
            } == true
            let explicitGive = k.explicit && giving
            let stick = sNode.el.layout.stickBottom
            let offset = preciseScrollOffset(path: k.viewport).y
            let maxY = preciseScrollMax(path: k.viewport).y
            let giveEnd = explicitGive && stick && !viewportGrowing(k.viewport)
            if abs(delta) < (1.0 / 64.0) {
                if giveEnd && offset >= maxY - 0.5 && wheelCurvesY[k.viewport] == nil {
                    armAtScrollEnd(k.viewport)
                }
                continue
            }
            let cur = scrollOffsets[k.viewport] ?? .zero
            let want = offset + Double(delta)
            let toY = max(0, min(maxY, want))
            let actual = toY - offset
            if abs(actual) < 1e-5 {
                if ((stick && want > maxY + 0.5) || (giveEnd && toY >= maxY - 0.5))
                    && wheelCurvesY[k.viewport] == nil { armAtScrollEnd(k.viewport) }
                continue
            }
            let oldProjected = projectedScrollY(path: k.viewport, offset: cur)
            let next = Vec2(cur.x, setPreciseScrollY(toY, path: k.viewport))
            let projected = projectedScrollY(path: k.viewport, offset: next)
            let nid = NodeId.hash("scroll:\(k.viewport)")
            scrollStore.snap(nid, Props.SCROLL, to: next)
            scrollOffsets[k.viewport] = next
            if !giving && !clamped && abs(actual - Double(delta)) < 1.0 / 64.0 {
                snapStationaryKeep(sNode)
            }
            scrollGlidingPaths.remove(k.viewport)
            markScrollKeepMoved(k.viewport)
            deltas[k.viewport, default: .zero].y += projected - oldProjected
            if !giving && !clamped { noteSnapPhaseAnchorShift(viewport: k.viewport, delta: actual) }
            noteScrollSource(.programmatic, path: k.viewport)
            keepLanded(path: k.viewport, stick: stick, delta: delta,
                       want: want, toY: toY, max: maxY, explicitGive: explicitGive)
        }
        for i in scrollRequestsState.keeps.indices where scrollRequestsState.keeps[i].hold != nil {
            scrollRequestsState.keeps[i].hold?.justFinishedGive = false
            scrollRequestsState.keeps[i].hold?.justFinishedShut = false
        }

        // A centred row or text mark can move again when neighbouring virtual rows measure.
        for reveal in scrollRequestsState.reveals where reveal.center && reveal.glide == nil {
            let viewportPath = reveal.viewport
            guard let target = mountedRevealTarget(reveal),
                  let view = presentedRectByPath[viewportPath],
                  let offset = scrollOffsets[viewportPath] else { continue }
            let node = flatNodes[target.nodeIndex]
            guard let drawn = presentedRectByPath[node.path] else { continue }
            let scale = presentedScales[viewportPath]?.y ?? 1
            guard scale > 1e-4 else { continue }
            let nodeScale = presentedScales[node.path]?.y ?? 1
            let top = (drawn.top + (target.rect.top - node.targetRect.top) * nodeScale - view.top) / scale
            let height = target.rect.height * nodeScale
            let visible = visibleViewportBand(start: Double(view.top), height: Double(view.height))
            let offsetFromCenter = Float(visible.inset) + max(0, Float(visible.height) - height) / 2
            let current = preciseScrollOffset(path: viewportPath).y
            let maximum = preciseScrollMax(path: viewportPath).y
            let to = min(maximum, max(0, current + Double(top - offsetFromCenter / scale)))
            let gliding = scrollGlidingPaths.contains(viewportPath)
            let nid = NodeId.hash("scroll:" + viewportPath)
            let aim = gliding ? scrollStore.target(nid, Props.SCROLL).map { Double($0.y) } ?? current : current
            guard abs(aim - to) >= 1.0 / 64.0 else { continue }
            let before = projectedScrollY(path: viewportPath, offset: offset)
            applyScrollOffsetRequest(path: viewportPath, x: nil, y: Float(to),
                                     glide: gliding ? MotionTokens.GLIDE : nil, cut: false, animNow: now, holdHover: false)
            if !gliding { preserveRevealOffset(path: viewportPath, y: to) }
            if let next = scrollOffsets[viewportPath] {
                let delta = projectedScrollY(path: viewportPath, offset: next) - before
                if abs(delta) > 1e-5 { deltas[viewportPath, default: .zero].y += delta }
            }
        }

        if !deltas.isEmpty {
            var deltaByViewportId: [NodeId: Vec2] = [:]
            for (vpPath, dv) in deltas {
                if let vpIdx = nodeByPath[vpPath] {
                    deltaByViewportId[flatNodes[vpIdx].nodeId] = dv
                }
            }
            var cumDeltaByNodeId: [NodeId: Vec2] = [:]
            for idx in frameOut.nodes.indices {
                let p = frameOut.nodes[idx]
                let inheritedDelta: Vec2
                if let pid = p.parent {
                    let parentOwn = deltaByViewportId[pid] ?? .zero
                    let parentAcc = cumDeltaByNodeId[pid] ?? .zero
                    inheritedDelta = Vec2(parentAcc.x + parentOwn.x, parentAcc.y + parentOwn.y)
                } else {
                    inheritedDelta = .zero
                }
                let drawn = launchScrollById.isEmpty || inheritedDelta == .zero
                    ? inheritedDelta : keptLaunchDelta(p.id, by: inheritedDelta, at: now)
                cumDeltaByNodeId[p.id] = drawn
                if drawn != .zero {
                    frameOut.nodes[idx].rect = frameOut.nodes[idx].rect.offsetBy(
                        Vec2(-drawn.x, -drawn.y)
                    )
                    frameOut.byId[p.id] = frameOut.nodes[idx]
                }
            }
            if lastCommittedSpecs.count == flatNodes.count {
                shiftFlatAndSpecsForScrollDeltas(deltas, specs: &lastCommittedSpecs)
                scene.keepFlights(false)
                for id in launchedFlightIds {
                    if let i = nodeIndexById[id], let target = launchScrollById[id]?.layoutTarget {
                        lastCommittedSpecs[i].launchLayout = .projectEndpoint
                        lastCommittedSpecs[i].rect.bottom = lastCommittedSpecs[i].rect.top + target.height
                    }
                }
                scene.commit(lastCommittedSpecs, at: now, initialCut: false)
            }
            return true
        }
        return false
    }

    internal func mountedRevealTarget(_ reveal: ScrollRevealTarget) -> (nodeIndex: Int, rect: MotionRect)? {
        guard let viewport = nodeByPath[reveal.viewport] else { return nil }
        func accepts(_ index: Int) -> Bool {
            let node = flatNodes[index]
            guard !node.isHidden, node.enclosingVScrollIndex == viewport, !subtreeExiting(index) else { return false }
            guard let scope = reveal.scope else { return true }
            var parent = node.parentIndex
            while let i = parent {
                let owner = flatNodes[i]
                if selectsElementSelector(scope, path: owner.path, key: owner.key) { return true }
                parent = owner.parentIndex
            }
            return false
        }
        if let i = flatNodes.indices.first(where: { i in
            let node = flatNodes[i]
            return selectsElementSelector(reveal.key, path: node.path, key: node.key) && accepts(i)
        }) ?? traceIndex(reveal.key, accepting: accepts) {
            return scrollTarget(in: i, highlight: reveal.highlight)
        }
        return highlightTargetWithNode(selector: reveal.key, including: accepts)
    }

    internal func finishKeeps(cut: Bool) {
        guard !scrollRequestsState.isEmpty else { return }
        scrollRequestsState.stepEndClamps { k in
            guard let tIdx = nodeByPath[k.path] else { return .unmounted }
            guard let vIdx = flatNodes[tIdx].enclosingVScrollIndex else { return .loose }
            let vPath = flatNodes[vIdx].path
            if !wasPinnedToBottom.contains(vPath) { return .free }
            let tRect = scrollKeepBounds(k.path) ?? flatNodes[tIdx].targetRect
            let vRect = scrollKeepBounds(vPath) ?? flatNodes[vIdx].targetRect
            let scale = max(1e-4, presentedScales[vPath]?.y ?? flatNodes[vIdx].inheritedScale)
            return .pinned((tRect.top - vRect.top) / scale)
        }

        let isRevealTargetMounted: (ScrollRevealTarget) -> Bool = { target in
            self.mountedRevealTarget(target) != nil
        }
        if cut {
            scrollRequestsState.stepFinish(
                gliding: { scrollGlidingPaths.contains($0) },
                animating: { _ in false },
                mounted: isRevealTargetMounted
            )
        } else {
            scrollRequestsState.stepFinish(
                gliding: { scrollGlidingPaths.contains($0) },
                animating: { vPath in
                    if scrollGlidingPaths.contains(vPath) || scrollStore.isAnimating {
                        return true
                    }
                    if slice2State.scrollModes[vPath]?.hand.laid != nil
                        || (needsCommit && virtualLists.values.contains { $0.scrollPath == vPath }) {
                        return true
                    }
                    let prefix = vPath + "/"
                    for n in flatNodes where n.path == vPath || n.path.hasPrefix(prefix) {
                        // A held lower edge still changes this viewport's final
                        // geometry. Preserve the reveal through the idle pause
                        // until all nested slack has reached zero.
                        if let slack = slice2State.scrollSlacks[n.path], slack.height != 0 || slack.moving {
                            return true
                        }
                        if scene.isEdgeAnimating(n.nodeId)
                            || growthRows["growth:\(n.path)"]?.track.moving == true
                            || growthRows["fold:\(n.path)"]?.track.moving == true {
                            return true
                        }
                    }
                    return false
                },
                mounted: isRevealTargetMounted
            )
        }
    }

    internal func processScrollRequestsAndCallbacks(at now: Double, cut: Bool, followEdge: Bool, snaps: Bool = false) {
        func findScrollViewportIndex(forNode idx: Int, verticalOnly: Bool = false, scope: String? = nil) -> Int? {
            var cur = flatNodes[idx].parentIndex
            while let ci = cur {
                // Scope bounds the viewport walk too. An outer page may contain
                // the target, but a request inside a nested control cannot move it.
                guard Self.inScrollRevealScope(scope, path: flatNodes[ci].path) else { return nil }
                let axes = flatNodes[ci].el.layout.scrollAxes
                let matchesAxis = verticalOnly ? axes.contains(.vertical) : !axes.isEmpty
                if matchesAxis { return ci }
                cur = flatNodes[ci].parentIndex
            }
            return nil
        }

        func findScrollNode(bySelector selector: String) -> Int? {
            if let idx = flatNodes.firstIndex(where: {
                !$0.el.layout.scrollAxes.isEmpty && selectsElementSelector(selector, path: $0.path, key: $0.key)
            }) {
                return idx
            }
            if let targetIdx = flatNodes.firstIndex(where: {
                selectsElementSelector(selector, path: $0.path, key: $0.key)
            }) {
                return findScrollViewportIndex(forNode: targetIdx)
            }
            return nil
        }

        // The display clock is already at the end of a split frame. Start new
        // glides at its motion anchor so they receive this frame's final step,
        // including in slow motion. Keep host callbacks on the wall clock.
        let animationTime = cxSettings.scaledTime(at: now)
        func applyScrollOffset(path: String, next: Vec2, glide: Spring?) {
            setScrollOffset(path: path, next: next, glide: glide, cut: cut, animNow: animationTime)
        }

        if followEdge {
            for i in flatNodes.indices where !flatNodes[i].el.layout.scrollAxes.isEmpty && flatNodes[i].el.layout.stickBottom {
                let path = flatNodes[i].path
                if scrollCommands.released.contains(path) { continue }
                scrollRequestsState.stepNewTail(viewport: path, key: flatNodes[i].key ?? path)
                if wasPinnedToBottom.contains(path) {
                    if !cut && !snaps {
                        if slice2State.scrollSlacks[path] == nil {
                            slice2State.scrollSlacks[path] = ScrollSlack.landed(window: (viewport.x, viewport.y))
                        }
                        slice2State.scrollSlacks[path]?.follow = true
                    }
                } else {
                    let maxExt = scrollMaxExtents[path] ?? .zero
                    applyScrollOffset(path: path, next: Vec2(scrollOffsets[path]?.x ?? 0, maxExt.y), glide: cut ? nil : MotionTokens.GLIDE)
                }
            }
        }

        var reveals = pendingScrollReveals
        pendingScrollReveals.removeAll(keepingCapacity: true)
        let bottoms = pendingScrollBottoms
        pendingScrollBottoms.removeAll(keepingCapacity: true)
        let pages = pendingScrollPages
        let directPages = scrollCommands.directPages
        scrollCommands.directPages.removeAll(keepingCapacity: true)
        pendingScrollPages.removeAll(keepingCapacity: true)
        // Jumps a landing re-commit places again come first; this commit's own requests follow.
        let offsets = scrollKeyLandings.take(pendingScrollOffsets)
        pendingScrollOffsets.removeAll(keepingCapacity: true)

        resolveFieldKeyFollow()
        let followCaret = pendingCaretFollow
        pendingCaretFollow = false
        let destination = !bottoms.isEmpty || !pages.isEmpty || !offsets.isEmpty
        let landing = reveals.isEmpty && !destination && !followCaret && !virtualRevealLandings.isEmpty
        if landing {
            reveals = virtualRevealLandings
        } else if destination || reveals.contains(where: { !$0.unlessVisible }) {
            scrollRequestsState.stepCancel()
        } else if followCaret {
            dropCaretScrollHolds()
        }
        virtualRevealLandings.removeAll(keepingCapacity: true)

        for req in reveals {
            let vIdx: Int
            let vPath: String
            let cur: Vec2
            let vpH: Double
            let itemH: Double
            let itemTop: Double
            var estimated = false
            var targetIndex: Int?

            // A virtual row estimate can stand in for an unmounted descendant. Once mounted,
            // the requested element or highlight supplies its own bounds (`reveal_row_once`).
            func inScope(_ i: Int) -> Bool {
                guard let parent = flatNodes[i].parentIndex else { return true }
                return Self.inScrollRevealScope(req.scope, path: flatNodes[parent].path)
            }
            if let tIdx = flatNodes.indices.first(where: {
                let node = flatNodes[$0]
                return selectsElementSelector(req.key, path: node.path, key: node.key)
                    && !subtreeExiting($0) && inScope($0)
            }) ?? traceIndex(req.key, accepting: inScope),
               let foundVIdx = findScrollViewportIndex(forNode: tIdx, verticalOnly: true, scope: req.scope) {
                vIdx = foundVIdx
                vPath = flatNodes[vIdx].path
                let vpRect = flatNodes[vIdx].targetRect
                let hit = scrollTarget(in: tIdx, highlight: req.highlight)
                targetIndex = hit.nodeIndex
                cur = scrollOffsets[vPath] ?? .zero
                vpH = Double(vpRect.height)
                itemH = Double(hit.rect.height)
                itemTop = revealContentTop(node: hit.nodeIndex, rect: hit.rect, viewport: vIdx, offset: cur.y)
            } else if let hlHit = resolveTextHighlightRevealTarget(scope: req.scope, key: req.key),
                      let foundVIdx = findScrollViewportIndex(forNode: hlHit.nodeIndex, verticalOnly: true, scope: req.scope) {
                vIdx = foundVIdx
                vPath = flatNodes[vIdx].path
                let vpRect = flatNodes[vIdx].targetRect
                cur = scrollOffsets[vPath] ?? .zero
                vpH = Double(vpRect.height)
                targetIndex = hlHit.nodeIndex
                itemH = Double(hlHit.rect.height)
                itemTop = revealContentTop(node: hlHit.nodeIndex, rect: hlHit.rect, viewport: vIdx, offset: cur.y)
            } else if let vHit = resolveVirtualRowBounds(forKey: req.key, scope: req.scope),
                      flatNodes[vHit.vIdx].el.layout.scrollAxes.contains(.vertical) {
                vIdx = vHit.vIdx
                vPath = flatNodes[vIdx].path
                cur = vHit.cur
                vpH = Double(flatNodes[vIdx].targetRect.height)
                itemH = vHit.itemH
                itemTop = vHit.itemTop
                estimated = true
            } else {
                if let (hxPath, nextX) = revealRowX(scope: req.scope, key: req.key) {
                    let curXScroll = scrollOffsets[hxPath] ?? .zero
                    applyScrollOffset(path: hxPath, next: Vec2(nextX, curXScroll.y), glide: (req.animated && !snaps) ? MotionTokens.GLIDE : nil)
                }
                continue
            }

            let margin = Double(flatNodes[vIdx].el.scrollMarginPts)
            let stuckCover: Double = {
                var cover: Double = 0.0
                let vpRect = flatNodes[vIdx].targetRect
                let targetPath = targetIndex.map { flatNodes[$0].path }
                for hNode in flatNodes {
                    guard case .top = hNode.el.stickyConfig?.edge else { continue }
                    let shiftY = stuckShiftsByPath[hNode.path]?.y ?? 0
                    guard shiftY > 0.01 else { continue }
                    // Must belong to this viewport
                    var pCur = hNode.parentIndex
                    var belongs = false
                    while let pi = pCur {
                        if !flatNodes[pi].el.layout.scrollAxes.isEmpty {
                            belongs = (pi == vIdx)
                            break
                        }
                        pCur = flatNodes[pi].parentIndex
                    }
                    guard belongs else { continue }
                    let isHolder = targetPath.map { $0 == hNode.path || $0.hasPrefix(hNode.path + "/") } ?? false
                    if isHolder {
                        let dTop = itemTop - Double(cur.y)
                        if dTop >= -0.5 && dTop + itemH <= vpH + 0.5 {
                            cover = -1.0 // signal already visible in stuck holder
                            break
                        }
                        continue
                    }
                    let drawnBottom = Double(hNode.targetRect.bottom) + Double(shiftY)
                    cover = max(cover, drawnBottom - Double(vpRect.top))
                }
                return cover
            }()
            if stuckCover < 0 { continue }

            let visible = visibleViewportBand(start: Double(flatNodes[vIdx].targetRect.top), height: vpH)
            let cover = max(0, stuckCover - visible.inset)
            let top = itemTop - visible.inset - cover
            let height = itemH + cover
            let maxY = preciseScrollMax(path: vPath).y
            let revealY = preciseScrollOffset(path: vPath).y
            let reveal = ScrollEdgeMath.reveal(offset: revealY, top: top, height: height,
                                               viewport: visible.height, margin: margin)
            if req.unlessVisible && !landing && !estimated
                && abs(min(maxY, max(0, reveal)) - revealY) <= 0.5 {
                // An already-visible destination must not interrupt coast.
                continue
            }
            if req.unlessVisible && !landing {
                scrollRequestsState.stepCancel(viewport: vPath)
            }
            let rawY = req.center
                ? max(0, min(maxY, top - max(0, visible.height - height) * 0.5))
                : reveal
            let destY = estimated || landing || abs(rawY - revealY) > 1e-6
                ? snapReveal(path: vPath, horizontal: false, raw: rawY, start: top, size: height,
                             viewport: visible.height, margin: margin, estimated: estimated)
                : rawY

            if estimated, req.animated, !landing, !snaps, !cut, !reducedMotion,
               beginEstimatedReveal(req, viewport: vIdx, from: revealY, to: destY, maximum: maxY,
                                    at: animationTime, cancelHolds: false) {
                continue
            }
            let eff = scrollRequestsState.stepPlace(
                first: !landing,
                scope: req.scope,
                key: req.key,
                highlight: req.highlight,
                detached: scrollCommands.released.contains(vPath),
                viewport: vPath,
                center: req.center,
                atEnd: false,
                from: revealY,
                to: destY
            )
            // Multiple reveals share this pass. A later target may look
            // visible only because the earlier jump used estimated heights.
            // Re-evaluate it in request order after mounting the new rows.
            let verifyAfterJump = !landing && estimated && !virtualRevealLandings.isEmpty
            if case .move(let targetY) = eff {
                dropSlackAwayFromEnd(targetY, path: vPath)
                noteScrollSource(.programmatic, path: vPath)
                // An instant reveal can replace every row under a still pointer.
                // Keep it unlit until the first mounted placement settles. The
                // correction pass must not extend the hold.
                let jumped = applyScrollOffsetRequest(path: vPath, x: nil, y: Float(targetY),
                    glide: (req.animated && !snaps) ? MotionTokens.GLIDE : nil, cut: cut, animNow: animationTime,
                    holdHover: estimated && !landing && !req.animated)
                let precise = !scrollGlidingPaths.contains(vPath) && preserveRevealOffset(path: vPath, y: targetY)
                if (jumped || precise || verifyAfterJump) && !activeVirtualPaths.isEmpty {
                    virtualRevealLandings.append(req)
                    // The committed layout can already contain a destination
                    // row while its local origin is still projected against
                    // the old camera. A Float translation over the entire
                    // document would erase the row's local displacement.
                    if !landing, wideScrollLayouts[vPath] != nil, Float(targetY - revealY).ulp >= 1.0 / 64.0 {
                        needsCommit = true
                        commitWhyPending |= CommitWhy.virtual
                    }
                }
            } else if verifyAfterJump {
                virtualRevealLandings.append(req)
            }
            if let (hxPath, nextX) = revealRowX(scope: req.scope, key: req.key) {
                let curXScroll = scrollOffsets[hxPath] ?? .zero
                applyScrollOffset(path: hxPath, next: Vec2(nextX, curXScroll.y), glide: (req.animated && !snaps) ? MotionTokens.GLIDE : nil)
            }
        }

        if followCaret {
            selectionState.pendingFollowCaret = false
            followCaretIfNeeded()
        }
        for req in bottoms {
            if let vIdx = scrollViewportForOffset(key: req.key, x: nil, y: 0) {
                let path = flatNodes[vIdx].path
                let maxExt = scrollMaxExtents[path] ?? .zero
                let cur = scrollOffsets[path] ?? .zero
                _ = scrollRequestsState.stepPlace(
                    first: true,
                    scope: nil,
                    key: req.key,
                    viewport: path,
                    center: false,
                    atEnd: true,
                    from: Double(cur.y),
                    to: Double(maxExt.y)
                )
                scrollCommands.released.remove(path)
                if flatNodes[vIdx].el.scrollBottomStop != nil { commandedBottomStops.insert(path) }
                scrollRequestsState.cancelGlide(viewport: path)
                noteScrollSource(.programmatic, path: path)
                let bottom = preciseScrollMax(path: path).y
                let snapsToRow = !flatNodes[vIdx].el.layout.stickBottom && scrollSnaps[path]?.active(false) == true
                let end = snapsToRow ? snapOffset(path: path, horizontal: false, raw: bottom) : bottom
                applyScrollOffsetRequest(path: path, x: nil, y: Float(end),
                    glide: req.animated && !snaps ? MotionTokens.GLIDE : nil,
                    cut: cut, animNow: animationTime, holdHover: false)
                if scrollGlidingPaths.contains(path), scrollOffsetAims[path]?.lanes[1] != nil {
                    if !snapsToRow {
                        // The end, unlike a named snap point, can move as rows measure.
                        scrollCommands.bottomGlides.insert(path)
                    }
                } else {
                    _ = setPreciseScrollY(end, path: path)
                }
                if !activeVirtualPaths.isEmpty && virtualListsNeedWindowUpdate() { needsCommit = true }
            }
        }

        for (pageIndex, req) in pages.enumerated() {
            let vIdxOpt = findScrollNode(bySelector: req.key)
                ?? resolveVirtualRowBounds(forKey: req.key, scope: nil).map(\.vIdx)
            if let vIdx = vIdxOpt {
                let path = flatNodes[vIdx].path
                let cur = preciseScrollOffset(path: path)
                let maximum = preciseScrollMax(path: path).y
                let vpH = scrollViewportSizes[path]?.y ?? flatNodes[vIdx].targetRect.height
                scrollRequestsState.cancelGlide(viewport: path)
                // The viewport is local, but a page can start millions of
                // points into a rebased document. Keep the residual on both axes.
                let raw = min(maximum, max(0, cur.y + Double(req.pages) * Double(vpH * 0.9)))
                let snapped = snapOffset(path: path, horizontal: false, raw: raw,
                                         start: cur.y, direction: raw - cur.y)
                let nextY = min(maximum, max(0, snapped))
                dropSlackAwayFromEnd(nextY, path: path)
                let offset = Vec2(Float(cur.x), setPreciseScrollY(nextY, path: path))
                applyScrollOffset(path: path, next: offset, glide: nil)
                if maximum - nextY > 1 { wasPinnedToBottom.remove(path) }
                if directPages.contains(pageIndex) { markScrollMovedByHand(path: path) }
                else {
                    scrollMovedByHand.insert(path)
                    noteScrollSource(.programmatic, path: path)
                }
                if !activeVirtualPaths.isEmpty {
                    needsCommit = true
                }
            }
        }

        for landing in offsets {
            let req = landing.request
            if req.anchor || req.centerAnchor {
                if let anchor = anchoredScrollOffset(req) {
                    scrollKeyLandings.land(landing)
                    let viewport = flatNodes[anchor.viewport].path
                    let jump = ScrollOffsetRequest(key: req.key, x64: nil, y64: anchor.offset)
                    applyOffset(jump, to: viewport, cut: true, at: animationTime)
                } else if req.centerAnchor && centerUnmountedVirtualItem(key: req.key, centerY: req.y ?? 0, at: animationTime) {
                    scrollKeyLandings.land(landing)
                }
            } else if let vIdx = scrollViewportForOffset(key: req.key, x: req.x, y: req.y) {
                let path = flatNodes[vIdx].path
                // Only the axes the request names move (`offset.rs`: `r.x` / `r.y`).
                let moved = applyOffset(req, to: path, cut: cut || snaps, at: animationTime)
                if req.hand { handScrollBegan(path: path, moved: moved, at: now) }
            }
        }

        if destination || cut {
            scrollRequestsState.stepDestination()
        }

        if !scrollSnaps.isEmpty { _ = settleScrollSnaps(at: now) }
        dispatchScrollCallbacks(at: now, cut: cut || snaps)
    }

    /// The same threshold is used for ordinary frame delivery and retained
    /// scroll boundaries. A portal inherits from its authoring parent.
    internal func farFromBottomThreshold(_ viewport: Int, minimum: Float, frameKey: String?) -> Float {
        let node = flatNodes[viewport]
        if node.el.fixedScrollTailGap { return max(0, minimum) }
        if let frameKey {
            var cursor = viewport
            var remaining = flatNodes.count
            while remaining > 0, let index = portalOwnerIndex(cursor) ?? flatNodes[cursor].parentIndex {
                let parent = flatNodes[index]
                if parent.key == frameKey { return max(parent.localRect.height, minimum) }
                cursor = index
                remaining -= 1
            }
        }
        return max(node.localRect.height, minimum)
    }

    internal func dispatchScrollCallbacks(at now: Double, cut: Bool = false) {
        dispatchScrollThresholds(at: now, afterPaint: false)
    }

    /// A direct wheel delta can update the geometry between frames. Retained
    /// observers describe only the final painted offset, so coalesce those
    /// deltas before queuing the next turn's actions.
    internal func dispatchScrollThresholds(at now: Double, afterPaint: Bool) {
        for i in layoutObservers.scrollReports {
            let node = flatNodes[i]
            guard (node.el._cold?.retainedLayerSpec != nil) == afterPaint else { continue }
            if node.isHidden || subtreeExiting(i) { continue }
            let path = node.path
            let cur = preciseScrollOffset(path: path)
            let maxExt = preciseScrollMax(path: path)
            if let onAtBottom = node.el.handlers.atBottomReport {
                let isAtBottom = cur.y >= maxExt.y - 1
                if atBottomStates[node.nodeId] != isAtBottom {
                    atBottomStates[node.nodeId] = isAtBottom
                    dispatchScrollEndReport(onAtBottom, node: node, kind: .atBottom, value: isAtBottom, at: now)
                }
            }
            if let farSpec = node.el.handlers.farFromBottomReport {
                let threshold = farFromBottomThreshold(i, minimum: farSpec.min, frameKey: farSpec.frameKey)
                let layoutEnd = slice2State.scrollModes[path]?.hand.laid ?? maxExt.y
                let isFar = min(maxExt.y, layoutEnd) - cur.y > Double(threshold)
                if farFromBottomStates[node.nodeId] != isFar {
                    farFromBottomStates[node.nodeId] = isFar
                    dispatchScrollEndReport(farSpec.handler, node: node, kind: .farFromBottom, value: isFar, at: now)
                }
            }
        }
        guard afterPaint else { return }
        for i in layoutObservers.scrollReports {
            let node = flatNodes[i]
            guard let spec = node.el.handlers.nearTopReport, !node.isHidden, !subtreeExiting(i) else { continue }
            let near = preciseScrollOffset(path: node.path).y < Double(spec.threshold)
            if nearTopStates[node.nodeId] != near {
                nearTopStates[node.nodeId] = near
                dispatchScrollEndReport(spec.handler, node: node, kind: .nearTop, value: near, at: now)
            }
        }
    }

    private func dispatchScrollEndReport(_ report: (inout State, Bool) -> Bool, node: borrowing FlatNode,
                                         kind: ScrollThresholdKind, value: Bool, at now: Double) {
        // Swift's ordinary bottom reports have historically been synchronous.
        // A retained viewport must drain its reports *before* the host arms
        // the next pose, and headless captures settle between drawing and input.
        if queuesGeometryReports || kind == .nearTop || node.el._cold?.retainedLayerSpec != nil {
            pendingScrollThresholds.append((node.path, kind, value))
            return
        }
        let changed: Bool
        if let scope = turnScope {
            var scopedResult = false
            scope(&state) { scopedResult = report(&$0, value) }
            changed = scopedResult
        } else {
            changed = report(&turnState, value)
        }
        if changed { dirtyCommit(at: now, inputChange: false) }
    }

    internal func dispatchScrollOffsetObserverIfChanged(
        for node: borrowing FlatNode,
        at now: Double = 0.0,
        instant: Bool = false,
        drawnOverride: Vec2? = nil
    ) {
        guard !node.isHidden, !subtreeExiting(node.index) else { return }
        let chrome = node.el.handlers.scrollChrome
        guard chrome != nil || node.el.handlers.onScrollOffset != nil || node.el.handlers.onScroll != nil else { return }
        let path = node.path
        let cur = scrollOffsets[path] ?? .zero
        let maxExt = scrollMaxExtents[path] ?? .zero
        let vp = scrollViewportSizes[path] ?? Vec2(node.targetRect.width, node.targetRect.height)
        let drawn: Vec2
        if let d = drawnOverride {
            drawn = Vec2(
                abs(d.x - vp.x) > 0.05 ? d.x : vp.x,
                abs(d.y - vp.y) > 0.05 ? d.y : vp.y
            )
        } else if let pres = scene.presented(node.nodeId)?.rect {
            drawn = Vec2(
                abs(pres.width - vp.x) > 0.05 ? pres.width : vp.x,
                abs(pres.height - vp.y) > 0.05 ? pres.height : vp.y
            )
        } else {
            drawn = vp
        }
        // The watcher reports the logical offset plus the room being held under a growth stack.
        let slack = slice2State.scrollSlacks[path]?.height ?? 0
        var pos = ScrollPos(
            offset: Vec2(cur.x, cur.y + slack),
            max: maxExt,
            viewport: vp,
            drawn: drawn,
            direction: node.flow == .rtl ? .rtl : .ltr,
            source: takeScrollSource(path: path)
        )
        pos.offset64 = preciseScrollOffset(path: path) + SIMD2(0, Double(slack))
        pos.max64 = preciseScrollMax(path: path)
        _ = chrome?.pollExpiredPoseHold(at: now)
        let observer = node.el.handlers.onScrollOffset
        let byHand = takeScrollHand(path: path)
        let isNewHandler = consumeNewScrollOffsetHandlerToken(path: path, token: node.el.handlers.onScrollOffsetToken)
        let notify = (observer != nil || node.el.handlers.onScroll != nil)
            && (isNewHandler || !ScrollWatch.sameGeometry(lastScrollOffsetReports[path], pos))
        // Record both decisions before callbacks. A user observer can update a
        // Live read by the same viewport's chrome during this frame.
        var chromeMoved: Bool?
        if let chrome {
            let watch: ScrollChromeWatch
            if let current = scrollWatchBindings[path]?.chrome {
                watch = current
            } else {
                watch = ScrollChromeWatch()
                scrollWatchBindings[path, default: ScrollWatchBinding()].chrome = watch
            }
            chromeMoved = watch.accept(pos, from: chrome as AnyObject, byHand: byHand)
        }
        if notify {
            lastScrollOffsetReports[path] = pos
            if let observer {
                dispatchScrollOffsetWithWatch(path: path, pos: pos, instant: instant, now: now,
                                              byHand: byHand, handler: observer)
            }
        }
        if let chrome, let moved = chromeMoved {
            ScrollWatch.withState(scrolled: moved, instant: instant, now: now) {
                chrome.onNormalScroll(pos, scrolled: moved, instant: instant, now: now)
            }
        }
        if notify {
            if let onScroll = node.el.handlers.onScroll {
                var tx = makeTx(at: now, source: node.index)
                if let scope = turnScope {
                    scope(&state) { s in onScroll(&s, pos, &tx) }
                } else {
                    invokeInputHandler(&tx) { state, tx in onScroll(&state, pos, &tx) }
                }
                applyTx(tx, at: now, markDirtyIfNotLiveOnly: !tx.liveOnlyRequested, liveOnlyLabel: "onScroll")
            }
        }
    }

    internal func tellScrollOffsetsAfterSceneFrame(at now: Double, instant: Bool) {
        for i in layoutObservers.scrollReports {
            dispatchScrollOffsetObserverIfChanged(for: flatNodes[i], at: now, instant: instant)
        }
    }

    internal func stepScrollSlacks(frameOut: FrameOutput, at now: Double) -> Bool {
        let dt: Float = slice2State.scrollLastSlackTickAt.map { Float(max(0, min(1, now - $0))) } ?? (1.0 / 60.0)
        slice2State.scrollLastSlackTickAt = now
        guard !layoutObservers.bottomViewports.isEmpty else {
            slice2State.scrollExtraYByPath.removeAll(keepingCapacity: true)
            return false
        }

        var anyMoving = false
        for i in layoutObservers.bottomViewports {
            let vNode = flatNodes[i]
            let path = vNode.path
            var slack = slice2State.scrollSlacks[path] ?? ScrollSlack.landed(window: (viewport.x, viewport.y))
            let pinned = wasPinnedToBottom.contains(path)

            guard !vNode.isHidden, !subtreeExiting(i) else { continue }
            if !pinned && slack.height == 0 && !slack.moving {
                slack.edges = nil
                slack.follow = false
                slice2State.scrollSlacks[path] = slack
                slice2State.scrollExtraYByPath[path] = 0
                continue
            }

            // Find growth-stack child (`scroll_stack`), else child with deepest bottom (`scroll_content`).
            let directChildren = layoutObservers.bottomChildren[i] ?? []
            let stackChild = directChildren.first {
                flatNodes[$0].el.growthSpec != nil || flatNodes[$0].el.foldGlideSpec != nil
            }
            let cIdxOpt = stackChild ?? directChildren.max { a, b in
                flatNodes[a].targetRect.bottom < flatNodes[b].targetRect.bottom
            }

            guard let cIdx = cIdxOpt,
                  let viewRect = frameOut.poseIndex[vNode.nodeId]?.rect,
                  let cRect = frameOut.poseIndex[flatNodes[cIdx].nodeId]?.rect else {
                slack = ScrollSlack.landed(window: slack.window)
                slice2State.scrollSlacks[path] = slack
                slice2State.scrollExtraYByPath[path] = 0
                continue
            }

            let curOff = scrollOffsets[path]?.y ?? 0
            let maxY = scrollMaxExtents[path]?.y ?? 0
            let cNode = flatNodes[cIdx]
            // Scene reports presented edges on its subpixel grid. Compare both ends on that
            // grid so a settled row and viewport cannot generate scroll slack from rounding.
            let contentTarget = snapRect(cNode.targetRect, pixelScale: scene.store.pixelScale)
            let viewTarget = snapRect(vNode.targetRect, pixelScale: scene.store.pixelScale)
            let lag = (cRect.top - contentTarget.top) - (viewRect.bottom - viewTarget.bottom)
            let trailingSpace = growthStacks[cNode.path]?.trailingSpace ?? 0
            let scrollOverflow = cNode.targetRect.bottom + curOff - vNode.targetRect.bottom
            let short = trailingSpace - scrollOverflow
            let wasHeld = slice2State.scrollHeldByPath[path] ?? false

            let stuckOff: Float?
            if pinned {
                let end = Float(collapsedScrollTail(path: path, stackPath: cNode.path) ?? .infinity)
                if wasHeld && (short <= 0.5 || lag - short >= -0.5) {
                    stuckOff = min(end, scrollOverflow) + lag
                } else if maxY > 0 {
                    stuckOff = max(0, min(end, maxY) + lag)
                } else {
                    let at = min(end, scrollOverflow) + lag
                    stuckOff = at > 0 ? at : nil
                }
            } else {
                stuckOff = nil
            }
            let effOffset = stuckOff ?? curOff
            let bottomOff = scrollOverflow + lag
            slice2State.scrollHeldByPath[path] = abs(effOffset - bottomOff) < 0.5

            let grown = slice2State.growthGrownByScrollPath.removeValue(forKey: path) ?? 0
            if let spec = cNode.el.growthSpec, !reducedMotion, !vNode.el.hasInstantChanges, !cNode.el.hasInstantChanges {
                let growing: Bool
                if let stack = growthStacks[cNode.path] {
                    growing = growthStackGrowing(stack)
                } else {
                    let prefix = cNode.path + "/"
                    growing = slice2State.growthRowPathByKey.contains { key, path in
                        guard path.hasPrefix(prefix), let track = growthRows[key]?.track else { return false }
                        return track.target > track.h + 1.0 / 128.0
                    }
                }
                let prevSlackH = slack.track.h
                let top = viewRect.top
                let bottom = viewRect.bottom
                let previous = preciseScrollOffset(path: path).y
                if !pinned {
                    let folded = slack.fold(into: previous, maximum: preciseScrollMax(path: path).y)
                    if folded != previous {
                        var offset = scrollOffsets[path] ?? .zero
                        offset.y = setPreciseScrollY(folded, path: path)
                        scrollOffsets[path] = offset
                    }
                    slack.edges = SIMD2(top, bottom)
                    slack.follow = false
                    slack.stepped = false
                    slice2State.scrollSlacks[path] = slack
                    slice2State.scrollExtraYByPath[path] = slack.height
                    if slack.height != 0 && !scrollCommands.released.contains(path) { anyMoving = true }
                    continue
                }
                slack.stepEdges(SIMD2(top, bottom), held: wasHeld,
                    short: short, limit: cRect.top + cNode.targetRect.height - trailingSpace,
                    offset: curOff, grown: grown, growing: growing, now: now)
                if slack.follow && (!scene.store.isAnimating(vNode.nodeId, Props.FRAME) ||
                    (abs(top - vNode.targetRect.top) < 0.01 && abs(bottom - vNode.targetRect.bottom) < 0.01)) {
                    slack.follow = false
                }
                slack.settle(growing: growing, now: now, dt: dt, spec: spec)
                slack.stepped = abs(slack.track.h - prevSlackH) > 1e-5
                if slack.stepped { noteScrollSource(.programmatic, path: path) }
            } else {
                slack = ScrollSlack.landed(window: slack.window)
            }

            slice2State.scrollSlacks[path] = slack
            let exactOffset = effOffset + slack.height
            slice2State.scrollExtraYByPath[path] = exactOffset - curOff
            if slack.moving {
                anyMoving = true
            }
        }
        return anyMoving
    }

    // MARK: - Focus & Reveal Selected

    internal func checkFocusAndRevealSelected() {
        defer { suppressSelectionEffectsFromHoverCommit = false }
        // Record hover-driven selection edges without moving keyboard focus or scrolling.
        let followsSelection = !isDispatchingHover && !suppressSelectionEffectsFromHoverCommit
        var newFocus: Int?
        var selectedPaths: Set<String> = []
        for i in layoutObservers.focusSelected {
            let node = flatNodes[i]
            selectedPaths.insert(node.path)
            // A roving group's selected member determines the Tab entry
            // point. Mounting an already selected member must not take focus
            // from another control. syncFollows handles a focused group, and
            // Swift's explicit focus + reveal pair still tracks selection.
            if followsSelection && node.el.focusable && !lastFocusSelectedPaths.contains(node.path)
                && (node.el.isRevealSelected || findFocusGroupAncestor(of: i) == nil) && canFocusIndex(i) {
                newFocus = i
            }
        }
        lastFocusSelectedPaths = selectedPaths

        var revealPaths: Set<String> = []
        for i in layoutObservers.revealSelected {
            let node = flatNodes[i]
            // Virtual containers reveal a row above, never the entire list.
            if activeVirtualPaths.contains(node.path) { continue }
            revealPaths.insert(node.path)
            if followsSelection && !lastRevealSelectedPaths.contains(node.path) {
                pendingScrollReveals.append(.intoView(scope: nil, key: node.key ?? node.path))
            }
        }
        lastRevealSelectedPaths = revealPaths
        if let i = newFocus {
            focusedPath = flatNodes[i].path
            focusedKey = flatNodes[i].key
        }
    }
}
