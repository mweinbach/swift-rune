import Foundation
import RuneMotion

/// How a commit measures, decided once before it starts (`runtime/commit/relayout.rs`).
public enum ResizeCommitKind: Equatable, Sendable {
    /// Run the view and flatten what it returns.
    case rebuild
    /// Only the window resized: lay the last commit's tree out again at the new size.
    case relayout
    /// Only virtual windows moved: keep mounted subtrees and build rows that enter.
    case remount
    /// Only one or more retained region builders need a fresh state snapshot.
    case retained
}

/// Environment snapshot that a cached view build depends on (`Reuse` in `relayout.rs`).
internal struct ResizeBuildEnv: Equatable, Sendable {
    var pixelScale: Float
    var srgbBlend: Bool
    var systemDark: Bool
    var hostReducedMotion: Bool
    var timeScale: Float
    var windowFocused: Bool
    var playgroundAttached: Bool
    var titlebarInset: Float
    var scrollBarOverlay: Bool
    var primaryPointer: PrimaryPointer = .hover
    var pointerMode: PointerMode = .free
    var hasNativeMenubar: Bool = false
    var themeRevision: UInt64 = 0
    var hotOverlayRevision: UInt64 = 0
}

/// Snapshot of the last full `runViewPass` output retained for resize-only `.relayout`.
internal final class ResizeCachedViewBuild<State> {
    var viewRootEl: El<State>
    var expandedRootEl: El<State>
    var virtualExpansion: Runtime<State>.VirtualExpansionContext
    var helpLook: HelpLook?
    var env: ResizeBuildEnv
    var fitHeight: Bool
    var reads: [LayoutReadEntry]
    var caretRead: Bool
    var viewport: Vec2
    var viewportRead: Bool
    /// The `Cx.windowSize` the cached build was built at, and whether the view (or a memo it
    /// reused) read it (`Reuse::window_size`/`window_size_read`, `61151c174`).
    var windowSize: Vec2 = .zero
    var windowReadAxes: WindowReadAxes = []
    var memoEnvHash: UInt64
    var viewOnlyMemoIds: Set<MemoEntryID>
    var virtualRowCache: [String: [String: Runtime<State>.CachedVirtualRow]]

    init(
        viewRootEl: El<State>,
        expandedRootEl: El<State>,
        virtualExpansion: Runtime<State>.VirtualExpansionContext,
        helpLook: HelpLook?,
        env: ResizeBuildEnv,
        fitHeight: Bool,
        reads: [LayoutReadEntry],
        caretRead: Bool,
        viewport: Vec2,
        viewportRead: Bool,
        memoEnvHash: UInt64 = 0,
        viewOnlyMemoIds: Set<MemoEntryID> = [],
        virtualRowCache: [String: [String: Runtime<State>.CachedVirtualRow]] = [:]
    ) {
        self.viewRootEl = viewRootEl
        self.expandedRootEl = expandedRootEl
        self.virtualExpansion = virtualExpansion
        self.helpLook = helpLook
        self.env = env
        self.fitHeight = fitHeight
        self.reads = reads
        self.caretRead = caretRead
        self.viewport = viewport
        self.viewportRead = viewportRead
        self.memoEnvHash = memoEnvHash
        self.viewOnlyMemoIds = viewOnlyMemoIds
        self.virtualRowCache = virtualRowCache
    }
}

extension RuntimeVirtualListState {
    /// Measured rows still mounted outside the desired overscan (`VirtualList::spare`).
    func spare(offset: Float, viewport: Float, prefix: some VirtualPrefix, count: Int, pinned: Bool) -> Float {
        guard !pinned, count > 0 else { return 0 }
        let bounds = overscanBounds(offset: offset, viewport: viewport, prefix: prefix, count: count, pinned: false)
        let lo = min(count, lastMountedRange.lowerBound)
        let hi = min(count, lastMountedRange.upperBound)
        let above = prefix.wide(min(bounds.targetLo, hi)) - prefix.wide(min(lo, bounds.targetLo))
        let below = rowEndWide(hi, prefix: prefix) - rowEndWide(min(max(bounds.targetHi, lo), hi), prefix: prefix)
        return Float(max(0, above) + max(0, below))
    }

    /// Whether the viewport has approached a mounted edge (`VirtualList::needs_window`).
    func needsWindow(offset: Float, viewport: Float, prefix: some VirtualPrefix, count: Int, pinned: Bool) -> Bool {
        guard count > 0 else { return false }
        if deferredOverscan && viewport > 0 { return true }
        if pinned { return lastMountedRange.upperBound != count || (viewport > 0 && wantsMoreFrames) }
        let lo = min(count, lastMountedRange.lowerBound)
        let hi = min(count, lastMountedRange.upperBound)
        let edge = Double(viewport) * Double(edgeScreens)
        let top = preciseOffset(offset)
        return (lo > 0 && top < Double(padTop) + rowEndWide(lo, prefix: prefix) + edge) ||
            (hi < count && top + Double(viewport) > Double(padTop) + prefix.wide(hi) - edge)
    }
}

extension Runtime {
    /// A virtual row's solved coordinates can be replayed directly only
    /// when no fitted child depends on the current available room.
    internal static func hasReusableRowGeometry(_ rootEl: borrowing El<State>) -> Bool {
        if rootEl.layout.aspectFit != nil || rootEl.anchor?.fit == true || rootEl.pixelsPayload != nil || rootEl.hasAutoLineWidgets {
            return false
        }
        if let memo = rootEl.memoLayoutChildren, memo.matches(rootEl.children) {
            return !memo.traits.contains(.mutableRowGeometry)
        }
        guard !rootEl.children.isEmpty else { return true }
        var stack = rootEl.children
        while let el = stack.popLast() {
            if el.layout.aspectFit != nil || el.anchor?.fit == true || el.pixelsPayload != nil || el.hasAutoLineWidgets {
                return false
            }
            if let memo = el.memoLayoutChildren, memo.matches(el.children) {
                if memo.traits.contains(.mutableRowGeometry) { return false }
            } else if !el.children.isEmpty {
                stack.append(contentsOf: el.children)
            }
        }
        return true
    }

    internal func currentResizeBuildEnv() -> ResizeBuildEnv {
        ResizeBuildEnv(
            pixelScale: pixelScale,
            srgbBlend: srgbBlend,
            systemDark: systemDark,
            hostReducedMotion: cxSettings.hostReducedMotion,
            timeScale: cxSettings.viewTimeScale,
            windowFocused: windowFocused,
            playgroundAttached: playgroundHost != nil,
            titlebarInset: cxSettings.titlebarInset,
            scrollBarOverlay: cxSettings.scrollBarsState.isOverlay,
            primaryPointer: cxSettings.primaryPointer,
            pointerMode: pointerMode,
            hasNativeMenubar: cxSettings.hasNativeMenubar,
            themeRevision: cxSettings.themeRevision,
            hotOverlayRevision: hotOverlayRevision
        )
    }

    /// During a fast virtual scroll the previous window's rows can still
    /// be fading outside the viewport. They have detached snapshots and
    /// need no model reads. A full resize, an authored transition or a
    /// non-virtual exit still takes the conservative rebuild path.
    private var onlyRecyclingVirtualRows: Bool {
        guard !pendingResizeRelayout, !pendingGrowthRelayout,
              !activeVirtualPaths.isEmpty, !exitPaintSlots.isEmpty else { return false }
        var roots: Set<String> = []
        for (id, slot) in exitPaintSlots {
            guard let owner = mountedNode(slot.parent), let root = exitingSnapshots[id],
                  !owner.el.hasChildExitOverride, owner.el.foldGlideSpec == nil else { return false }
            if let portal = root.el.portalMeta {
                // Once a row's popup is gone, its fading snapshot belongs
                // to the overlay in paint order but still to the row for
                // remount eligibility. Never admit unrelated overlay exits.
                guard owner.el._cold?.portalData?.overlayTarget?.name == portal.target.name,
                      activeVirtualPaths.contains(where: { portal.ownerPath.hasPrefix($0 + "/") })
                else { return false }
            } else {
                guard activeVirtualPaths.contains(owner.path),
                      owner.el.virtualEstimate != nil else { return false }
            }
            roots.insert(root.path)
        }
        for (id, node) in exitingSnapshots {
            guard node.el.transition == nil, node.el.flightId == nil,
                  node.el.enterDelay == 0, node.el.foldGlideSpec == nil else { return false }
            if exitPaintSlots[id] != nil { continue }
            // An omitted ancestor owns the paint slot for the whole subtree.
            var path = node.path[...]
            var found = false
            while let slash = path.lastIndex(of: "/") {
                path = path[..<slash]
                if roots.contains(String(path)) { found = true; break }
            }
            if !found { return false }
        }
        return true
    }

    /// Decides how the next commit measures (`runtime/commit/relayout.rs:commit_kind`).
    public func nextCommitKind(tx: Tx = Tx()) -> ResizeCommitKind {
        if retainedRegions.pending {
            guard stateUnchangedSinceBuild, !pendingResizeRelayout, !pendingGrowthRelayout,
                  retainedBlocker(tx.commitKind) == nil else { return .rebuild }
            if perfWatch.cause & CommitWhy.virtual != 0 {
                // A targeted invalidation can coincide with the next offscreen
                // fill. A covered viewport needs no row replacement this tick.
                // The splice validates the measured window again before publish.
                guard perfWatch.cause == (CommitWhy.retained | CommitWhy.virtual),
                      retainedRegions.hasRowRegions, windowedItems.live.isEmpty, !lastViewReadScroll,
                      pendingScrollOffsets.isEmpty, pendingScrollBottoms.isEmpty,
                      activeVirtualPaths.contains(where: { virtualLists[$0]?.wantsMoreFrames == true }),
                      !anyVirtualListNeedsWindow(visibleOnly: true) else { return .rebuild }
            }
            return .retained
        }
        guard let cached = cachedResizeBuild else { return .rebuild }
        let unchanged = stateUnchangedSinceBuild
            && !pendingCommitKind.lands
            && !tx.commitKind.lands
            && !resizeReadMovedFlag
            && (!hasActiveExitingNodes || onlyRecyclingVirtualRows)
            && cached.env == currentResizeBuildEnv()
            && cached.fitHeight == fitHeight
            && playgroundHost == nil
            && !windowSizeMovedSinceBuild(cached)
        guard unchanged else { return .rebuild }
        if pendingResizeRelayout || pendingGrowthRelayout {
            if cached.viewportRead && cached.viewport != viewport {
                return .rebuild
            }
            // Re-solving the authored tree resets aspect-fit and anchor
            // clamps. Only a changed ratio requires new picture styles.
            return pixelAspectsUnchanged ? .relayout : .rebuild
        }
        // Row portal entries are regenerated from the authored row cache and
        // relocated after windowing. They require a full *layout* remount,
        // but the surrounding view and its handlers are still reusable.
        return (!activeVirtualPaths.isEmpty || !windowedItems.live.isEmpty)
            && (!retainedRegions.hasRowRegions || !cached.virtualRowCache.isEmpty) ? .remount : .rebuild
    }

    /// Explicitly marks the tree dirty as needing a full `view` rebuild (matching `Runtime::invalidate`).
    public func invalidate(at now: Double? = nil) {
        stateUnchangedSinceBuild = false
        pendingResizeRelayout = false
        pendingGrowthRelayout = false
        dirtyCommit(at: now ?? currentTime, external: true)
    }

    /// Computes the focused `TextEdit` caret rect in the laid-out `nodes`.
    internal func focusedCaretInfo(in nodes: [FlatNode], matching prevKeyPath: String? = nil) -> (keyPath: String, rect: [Float])? {
        let targetNode: FlatNode?
        if let kp = prevKeyPath {
            targetNode = nodes.first(where: { $0.path == kp })
        } else if let fk = focusedKey {
            targetNode = nodes.first(where: { matchesAuthoredKey($0.key, fk) })
        } else if let fp = focusedPath {
            targetNode = nodes.first(where: { $0.path == fp })
        } else {
            targetNode = nil
        }
        guard let node = targetNode,
              let edit = node.el.handlers.activeEditLens(in: state)?.get(state),
              focusedPath == node.path || matchesAuthoredKey(focusedKey, node.key) else {
            return nil
        }
        // `El.textGeometry` (`283900f48`): app-laid-out caret geometry in field-local points.
        if let lines = node.el.textGeometryLines {
            let shown = node.el.withEditDisplayOverrides(edit)
            let content = shown.display().text
            let offset = displayCaretByteOffset(for: shown, showingPlaceholder: false)
            if let g = TextGeometryLine.caret(lines: lines, content: content, at: offset) {
                if let r = presentedRectByPath[node.path], r.width > 0 || r.height > 0 {
                    let z = max(node.inheritedScale, 1e-4)
                    return (node.path, [r.left + g.x * z, r.top + g.y * z, 1.5, g.z * z])
                }
                return (node.path, [node.targetRect.left + g.x, node.targetRect.top + g.y, 1.5, g.z])
            }
        }
        let padL = node.el.layout.padding.left
        let padT = node.el.layout.padding.top
        let innerW = max(0, node.targetRect.width - padL - node.el.layout.padding.right)
        let (shaped, offset) = inputCaretLayout(node, edit: edit, innerWidth: innerW)
        let measuredCaret = textSystem.caretRect(
            in: shaped,
            utf8Offset: offset,
            upstream: edit.caretAffinity == .upstream,
            pixelScale: pixelScale
        )
        let rect: [Float] = [
            node.targetRect.left + padL + measuredCaret.x,
            node.targetRect.top + padT + measuredCaret.y,
            measuredCaret.z,
            measuredCaret.w,
        ]
        return (node.path, rect)
    }

    internal func caretMoved(from prev: (keyPath: String, rect: [Float])?, in nodes: [FlatNode]) -> Bool {
        guard let prev else { return focusedKey != nil || focusedPath != nil }
        guard let next = focusedCaretInfo(in: nodes, matching: prev.keyPath) else {
            return true
        }
        return LayoutReadConstants.rectsMoved(prev.rect, next.rect)
    }

    /// Checks whether a focused `TextEdit` caret moved since `lastCommittedCaret` during relayout.
    internal func caretMovedDuringRelayout(nodes: [FlatNode]) -> Bool {
        guard let cached = cachedResizeBuild, cached.caretRead else { return false }
        return caretMoved(from: cxSettings.lastCommittedCaret, in: nodes)
    }

    /// Synchronizes virtual list `__v_top_spacer` / `__v_bot_spacer` heights in `el` from `lists`.
    /// Returns `true` if any spacer height changed by more than `0.05`pt.
    private static func syncVirtualSpacers(
        in el: inout El<State>,
        parentPath: String = "",
        siblingIndex: Int = 0,
        siblingKeysSeen: inout [String: Int],
        lists: [String: RuntimeVirtualListState]
    ) -> Bool {
        let seg: String
        if let rk = el.storageKeyId {
            let c = siblingKeysSeen[rk, default: 0]
            siblingKeysSeen[rk] = c + 1
            seg = c == 0 ? "@\(rk)" : "@\(rk)#dup\(c)"
        } else {
            seg = "\(siblingIndex)"
        }
        let path = parentPath.isEmpty ? (el.storageKeyId.map { "/@\($0)" } ?? "/0") : "\(parentPath)/\(seg)"
        var changed = false

        if let vState = lists[path] {
            let est = el.effectiveVirtualEstimate
            let count = vState.lastKeys.count
            let mounted = vState.lastMountedRange
            let (prefix, total) = vState.computeOffsets(estimated: est)
            let lo = max(0, min(count, mounted.lowerBound))
            let hi = max(lo, min(count, mounted.upperBound))
            let (newTopH, newBotH) = vState.spacerHeights(mounted: lo..<hi, prefix: prefix, total: total)
            let horizontal = vState.axis.horizontal
            for idx in el.children.indices {
                if el.children[idx].keyId == "__v_top_spacer" {
                    let cur = (horizontal ? el.children[idx].layout.width : el.children[idx].layout.height).resolve(against: 0) ?? 0
                    if abs(cur - newTopH) > 0.05 {
                        if horizontal { el.children[idx].layout.width = .points(newTopH) } else { el.children[idx].layout.height = .points(newTopH) }
                        changed = true
                    }
                } else if el.children[idx].keyId == "__v_bot_spacer" {
                    let cur = (horizontal ? el.children[idx].layout.width : el.children[idx].layout.height).resolve(against: 0) ?? 0
                    if abs(cur - newBotH) > 0.05 {
                        if horizontal { el.children[idx].layout.width = .points(newBotH) } else { el.children[idx].layout.height = .points(newBotH) }
                        changed = true
                    }
                }
            }
        }

        var childSeen: [String: Int] = [:]
        for idx in el.children.indices {
            if syncVirtualSpacers(
                in: &el.children[idx],
                parentPath: path,
                siblingIndex: idx,
                siblingKeysSeen: &childSeen,
                lists: lists
            ) {
                changed = true
            }
        }
        return changed
    }

    /// Returns true if any active virtual list's mounted window no longer covers its current scroll viewport.
    internal func anyVirtualListNeedsWindow(visibleOnly: Bool = false) -> Bool {
        for listPath in activeVirtualPaths {
            guard let index = nodeByPath[listPath], !flatNodes[index].isHidden,
                  !subtreeExiting(index) else { continue }
            guard var vState = virtualLists[listPath] else { return true }
            let est = nodeByPath[listPath].map { flatNodes[$0].el.effectiveVirtualEstimate } ?? 40
            let scrollIdx = nodeByPath[listPath].flatMap {
                Self.virtualListScrollIndex(listIdx: $0, list: vState, byPath: nodeByPath, nodes: flatNodes)
            }
            let scrollPath = scrollIdx.map { flatNodes[$0].path } ?? listPath
            let vpH = max(1, vState.axisMain(scrollViewportSizes[scrollPath]) ?? vState.axisMain(viewport))
            let stickyPin = !vState.axis.horizontal && nodeByPath[scrollPath].map { flatNodes[$0].el.layout.stickBottom } == true
                && wasPinnedToBottom.contains(scrollPath)
            let (prefix, total) = vState.computeOffsets(estimated: est)
            let scrollY = stickyPin && !vState.nested ? max(0, vState.top + vState.extent(total: total) - vpH) : (vState.axisMain(scrollOffsets[scrollPath]) ?? 0)
            vState.setCamera(preciseScrollOffset(path: scrollPath))
            let (offsetY, pinned) = vState.at(scrollY, pinned: stickyPin, total: total)
            // Explicit offsets and scroll-key requests must synchronously
            // repair visible gaps. Deferred overscan belongs to later frames.
            // Other lists in this same commit still test their ordinary edge.
            if visibleOnly || vState.deferredOverscan {
                if vState.leavesVisibleGap(offset: offsetY, viewport: vpH, prefix: prefix, pinned: pinned) { return true }
            } else if vState.needsWindow(offset: offsetY, viewport: vpH, prefix: prefix, count: vState.lastKeys.count, pinned: pinned) {
                return true
            }
        }
        return false
    }

    /// Validates that mounted virtual list ranges remain valid after a resize-only relayout,
    /// anchoring scroll offsets by the height delta above the first visible row (`anchor_virtuals` +
    /// `anchor_delta`). Returns `(ok, lists, anchoredScrollYs)`.
    internal func updateAndCheckVirtualRelayout(
        _ pass: MeasurePassResult, rewindowed: Set<String> = []
    ) -> (
        ok: Bool,
        lists: [String: RuntimeVirtualListState],
        anchoredScrollYs: [String: Float]
    ) {
        guard pass.virtualExpansion.anyVirtualList else { return (true, virtualLists, [:]) }
        var anchorInfoByList: [String: (scrollPath: String, scrollIdx: Int?, vpH: Float, stickyPin: Bool, oldOffsetY: Float, oldListY: Float, prefixBefore: VirtualOffsets, anchorIdx: Int?)] = [:]
        for listPath in activeVirtualPaths {
            guard let vBefore = virtualLists[listPath] else { return (false, virtualLists, [:]) }
            let est = pass.byPath[listPath].map { pass.nodes[$0].el.effectiveVirtualEstimate } ?? 40
            let scrollIdx = pass.byPath[listPath].flatMap {
                Self.virtualListScrollIndex(listIdx: $0, list: vBefore, byPath: pass.byPath, nodes: pass.nodes)
            }
            let scrollPath = scrollIdx.map { pass.nodes[$0].path } ?? listPath
            let vpH = scrollIdx.map { max(1, vBefore.axisExtent(pass.nodes[$0].targetRect)) } ?? max(1, vBefore.axisMain(viewport))
            let stickyPin = !vBefore.axis.horizontal && scrollIdx.map { pass.nodes[$0].el.layout.stickBottom } == true
                && wasPinnedToBottom.contains(scrollPath)
            let (prefixBefore, totalBefore) = vBefore.computeOffsets(estimated: est)
            let oldOffsetY = vBefore.axisMain(scrollOffsets[scrollPath]) ?? 0
            // `anchor_virtuals`: the list's own offset; one pinned, or nested and wholly above the
            // viewport's top, anchors nothing (`VirtualList::locate`).
            var located = vBefore
            let (oldListY, oldPinned) = located.locate(oldOffsetY, pinned: stickyPin, total: totalBefore)
            let vis = vBefore.visibleRange(offset: oldListY, viewport: vpH, prefix: prefixBefore, count: vBefore.lastKeys.count)
            // A pending keep or reveal owns this viewport through an animated resize. A horizontal
            // list keeps its offset through a resize (anchoring writes vertical offsets here).
            if let entry = resizeProportions[scrollPath], let scrollIdx, vBefore.isIndexed,
               vBefore.measuredByKey.hasSource(.known) {
                let rect = pass.nodes[scrollIdx].targetRect
                if ResizeProportion.differs(entry.size, Vec2(rect.width, rect.height)) {
                    return (false, virtualLists, [:])
                }
            }
            let anchorIdx = (oldPinned || located.passed || vBefore.axis.horizontal || scrollRequestsState.ownsAnchor(scrollPath))
                ? nil : vBefore.eligibleAnchorRow(in: vis)
            anchorInfoByList[listPath] = (scrollPath, scrollIdx, vpH, stickyPin, oldOffsetY, oldListY, prefixBefore, anchorIdx)
        }

        var tempLists = virtualLists
        for meta in pass.virtualExpansion.listMeta {
            guard var list = tempLists[meta.listPath] else { continue }
            for key in meta.mounted.mountedKeys {
                guard let index = pass.byPath["\(meta.listPath)/@\(key)"] else { continue }
                let height = list.axisExtent(pass.nodes[index].targetRect)
                if height > 0.5 { list.measuredByKey[key] = height }
            }
            tempLists[meta.listPath] = list
        }
        var anchoredScrollYs: [String: Float] = [:]
        for listPath in activeVirtualPaths {
            guard var vState = tempLists[listPath],
                  let info = anchorInfoByList[listPath] else { return (false, tempLists, [:]) }
            if Self.virtualGridReflows(vState, listIdx: pass.byPath[listPath], nodes: pass.nodes) { return (false, tempLists, [:]) }
            let est = pass.byPath[listPath].map { pass.nodes[$0].el.effectiveVirtualEstimate } ?? 40
            if let lIdx = pass.byPath[listPath], let sIdx = info.scrollIdx {
                Self.measureVirtualPlacement(&vState, listIdx: lIdx, scrollIdx: sIdx, nodes: pass.nodes)
            }
            vState.measuredByKey.prepareOffsets(estimated: est, gap: vState.gap)
            tempLists[listPath] = vState
            let (prefix, total) = vState.computeOffsets(estimated: est)
            let scrollY: Float
            if info.stickyPin {
                scrollY = vState.nested ? info.oldOffsetY : max(0, vState.top + vState.extent(total: total) - info.vpH)
            } else if let aIdx = info.anchorIdx, aIdx < prefix.count, aIdx < info.prefixBefore.count {
                let delta = prefix[aIdx] - info.prefixBefore[aIdx]
                let listY = max(0, min(max(0, vState.extent(total: total) - info.vpH), info.oldListY + delta))
                let candidate = max(0, info.oldOffsetY + listY - info.oldListY)
                scrollY = candidate
                if abs(candidate - info.oldOffsetY) > 0.05 {
                    anchoredScrollYs[info.scrollPath] = candidate
                }
            } else {
                scrollY = info.oldOffsetY
            }
            // `windows_move`: the list's own offset within its window (`VirtualList::at`).
            let (offsetY, pinned) = vState.at(scrollY, pinned: info.stickyPin, total: total)
            if rewindowed.contains(listPath) {
                // A retained builder already rebuilt this interior window.
                // It must cover the solved viewport now. Remaining overscan
                // follows the normal fill budget on subsequent remounts.
                guard info.scrollIdx != nil,
                      !vState.leavesVisibleGap(offset: offsetY, viewport: info.vpH, prefix: prefix, pinned: pinned)
                else { return (false, tempLists, [:]) }
                continue
            }
            if vState.spare(offset: offsetY, viewport: info.vpH, prefix: prefix, count: vState.lastKeys.count, pinned: pinned) > info.vpH {
                return (false, tempLists, [:])
            }
            if vState.needsWindow(offset: offsetY, viewport: info.vpH, prefix: prefix, count: vState.lastKeys.count, pinned: pinned) {
                // An outer resize or a targeted splice can arrive between
                // two fills in a fixed-size scrollport. Keep its covered
                // window through this solve and resume the fill afterward.
                let splicing = perfWatch.cause == (CommitWhy.retained | CommitWhy.virtual)
                guard pendingResizeRelayout || splicing, !pinned, !vState.nested, vState.isIndexed,
                      let previous = virtualLists[listPath], previous.viewport == info.vpH,
                      previous.top == vState.top, info.oldListY == offsetY, info.oldOffsetY == scrollY,
                      let index = info.scrollIdx, let prior = nodeByPath[info.scrollPath],
                      flatNodes[prior].targetRect.width == pass.nodes[index].targetRect.width,
                      flatNodes[prior].targetRect.height == pass.nodes[index].targetRect.height,
                      !vState.leavesVisibleGap(offset: offsetY, viewport: info.vpH, prefix: prefix, pinned: false)
                else { return (false, tempLists, [:]) }
            }
        }
        return (true, tempLists, anchoredScrollYs)
    }

    /// Runs resize-only relayout reusing the cached `El` tree (`runtime/commit/relayout.rs:relayout`).
    /// Returns `nil` when relayout detects a moved layout/caret read or shifted virtual window,
    /// cleanly falling back to a full `view` pass.
    internal func tryRelayoutPass(
        at now: Double,
        cut: Bool,
        commitKind: TxCommit,
        commitMotion: MotionSource?,
        commitColorSpring: Spring?,
        commitCut: Bool,
        prevMountedIds: Dictionary<NodeId, Int>.Keys,
        rewindowed: Set<String> = [],
        observeLiveLayout: ((_ readsMoved: Bool, _ retryViewports: [String: Vec2]?) -> Void)? = nil,
        rejectRetainedLayout: ((MeasurePassResult) -> Bool)? = nil
    ) -> MeasurePassResult? {
        guard let cached = cachedResizeBuild else { return nil }
        let collector = LayoutReadCollector(rects: layoutSeen.rects)
        let savedVirtuals = virtualLists
        let savedScrollOffsets = scrollOffsets
        let savedScrollMaxExtents = scrollMaxExtents
        let savedScrollViewportSizes = scrollViewportSizes
        let savedScrollContentSizes = scrollContentSizes
        let savedWasPinned = wasPinnedToBottom
        let savedGrowthRows = growthRows
        let savedGrowthStacks = growthStacks
        let savedLastGrowthStepTime = lastGrowthStepTime

        var expandedRoot = cached.expandedRootEl
        if cached.virtualExpansion.anyVirtualList {
            var rootSeen: [String: Int] = [:]
            if Self.syncVirtualSpacers(in: &expandedRoot, siblingKeysSeen: &rootSeen, lists: virtualLists) {
                retainedLayout.discardLivePatch()
            }
        }

        var pass = buildMeasureResult(
            rootEl: expandedRoot,
            expandedContextOverride: cached.virtualExpansion,
            passHelpLook: cached.helpLook,
            collector: collector,
            at: now,
            cut: cut,
            commitKind: commitKind,
            commitMotion: commitMotion,
            commitColorSpring: commitColorSpring,
            commitCut: commitCut,
            prevMountedIds: prevMountedIds,
            isResizeRelayout: pendingResizeRelayout,
            isLiveRelayout: observeLiveLayout != nil
        )
        pass.reads = cached.reads

        let (virtualOk, measuredLists, anchoredScrollYs) = updateAndCheckVirtualRelayout(pass, rewindowed: rewindowed)
        let readsMoved = (!cached.reads.isEmpty && evaluateLayoutMoved(reads: cached.reads, nodes: pass.nodes, force: false))
            || caretMovedDuringRelayout(nodes: pass.nodes)
            || fieldSelectionReadsMoved(in: pass.nodes)
        // A live publication is allowed to land this geometry immediately
        // and invalidate its readers separately. When a changed viewport
        // uncovers rows, seed its same-frame remount with the new extent.
        observeLiveLayout?(readsMoved, virtualOk ? nil : scrollViewportSizes)
        if (readsMoved && observeLiveLayout == nil) || !virtualOk || rejectRetainedLayout?(pass) == true {
            virtualLists = savedVirtuals
            scrollOffsets = savedScrollOffsets
            scrollMaxExtents = savedScrollMaxExtents
            scrollViewportSizes = savedScrollViewportSizes
            scrollContentSizes = savedScrollContentSizes
            wasPinnedToBottom = savedWasPinned
            growthRows = savedGrowthRows
            growthStacks = savedGrowthStacks
            lastGrowthStepTime = savedLastGrowthStepTime
            return nil
        }

        if cached.virtualExpansion.anyVirtualList {
            var rootSeen: [String: Int] = [:]
            let spacerChanged = Self.syncVirtualSpacers(
                in: &expandedRoot,
                siblingKeysSeen: &rootSeen,
                lists: measuredLists
            )
            virtualLists = measuredLists
            if spacerChanged || !anchoredScrollYs.isEmpty {
                scrollOffsets = savedScrollOffsets
                for (scrollPath, newY) in anchoredScrollYs {
                    let prevX = scrollOffsets[scrollPath]?.x ?? 0
                    let nextOff = Vec2(prevX, newY)
                    scrollOffsets[scrollPath] = nextOff
                    let nid = NodeId.hash("scroll:\(scrollPath)")
                    scrollStore.snap(nid, Props.SCROLL, to: nextOff)
                }
                scrollMaxExtents = savedScrollMaxExtents
                scrollViewportSizes = savedScrollViewportSizes
                scrollContentSizes = savedScrollContentSizes
                wasPinnedToBottom = savedWasPinned
                growthRows = savedGrowthRows
                growthStacks = savedGrowthStacks
                lastGrowthStepTime = savedLastGrowthStepTime
                pass = buildMeasureResult(
                    rootEl: expandedRoot,
                    expandedContextOverride: cached.virtualExpansion,
                    passHelpLook: cached.helpLook,
                    collector: collector,
                    at: now,
                    cut: cut,
                    commitKind: commitKind,
                    commitMotion: commitMotion,
                    commitColorSpring: commitColorSpring,
                    commitCut: commitCut,
                    prevMountedIds: prevMountedIds
                )
                pass.reads = cached.reads
            }
            cachedResizeBuild?.expandedRootEl = expandedRoot
            for meta in cached.virtualExpansion.listMeta where !meta.mounted.mountedKeys.isEmpty {
                activeVirtualPaths.insert(meta.listPath)
            }
        }
        partitionRelayoutSpans(pass)
        return pass
    }

    /// A resize reuses the authored arrays, but the measured frames are new.
    /// Compare the actual retained slots, never the contents of a closure or
    /// a hash of the paint style. Replaced, mirrored and detached slots take
    /// the usual observer and paint paths. A stronger memo replay keeps its
    /// original coordinates, which may move in the previous node buffer.
    private func partitionRelayoutSpans(_ pass: MeasurePassResult) {
        let n = pass.nodes.count
        guard n > 1, n == flatNodes.count, pass.reusedFlatRanges.isEmpty else { return }
        let lists = pass.virtualExpansion.listMeta.compactMap { pass.byPath[$0.listPath] }
        let ranges = RelayoutPartition.ranges(count: n, lists: lists, parent: {
            pass.nodes[$0].ancestorIndex
        }, shared: { i in
            guard flatNodes[i].nodeId == pass.nodes[i].nodeId,
                  flatNodes[i].parentIndex == pass.nodes[i].parentIndex,
                  flatNodes[i].isHidden == pass.nodes[i].isHidden else { return false }
            return flatNodes[i].element.withValuePointer { old in
                pass.nodes[i].element.withValuePointer { old == $0 }
            }
        })
        pass.reusedFlatRanges = ranges
    }

    private enum RemountFallback: Error { case nestedVirtual }

    /// Re-expands active virtual lists without re-running `view` or rebuilding already-mounted
    /// indexed rows (`runtime/commit/remount.rs`). Returns `nil` when fallback to full rebuild is needed.
    internal func tryVirtualRemountPass(
        at now: Double,
        cut: Bool,
        commitKind: TxCommit,
        commitMotion: MotionSource?,
        commitColorSpring: Spring?,
        commitCut: Bool,
        prevMountedIds: Dictionary<NodeId, Int>.Keys
    ) -> MeasurePassResult? {
        virtualRemountDiagnostics.blocker = nil
        // The caller reserves remount for unchanged viewports. Resize
        // eligibility would also exclude fitted popovers and images, which
        // remain valid during a scroll-only remount.
        guard let cached = cachedResizeBuild,
              !activeVirtualPaths.isEmpty || !windowedItems.live.isEmpty,
              !lastViewReadScroll,
              playgroundHost == nil,
              !cached.viewportRead || cached.viewport == viewport,
              !windowSizeMovedSinceBuild(cached) else {
            return nil
        }

        let savedVirtuals = virtualLists
        let savedActiveVirtualPaths = activeVirtualPaths
        let hadRowRegions = retainedRegions.hasRowRegions
        let savedScrollOffsets = scrollOffsets
        let savedScrollMaxExtents = scrollMaxExtents
        let savedScrollViewportSizes = scrollViewportSizes
        let savedScrollContentSizes = scrollContentSizes
        let savedWasPinned = wasPinnedToBottom
        let savedGrowthRows = growthRows
        let savedGrowthStacks = growthStacks
        let savedGrowthTime = lastGrowthStepTime

        func restoreSavedAndFallback() -> MeasurePassResult? {
            virtualLists = savedVirtuals
            activeVirtualPaths = savedActiveVirtualPaths
            retainedRegions.hasRowRegions = hadRowRegions
            scrollOffsets = savedScrollOffsets
            scrollMaxExtents = savedScrollMaxExtents
            scrollViewportSizes = savedScrollViewportSizes
            scrollContentSizes = savedScrollContentSizes
            wasPinnedToBottom = savedWasPinned
            growthRows = savedGrowthRows
            growthStacks = savedGrowthStacks
            lastGrowthStepTime = savedGrowthTime
            return nil
        }

        let preGeom = currentMemoGeometry()
        guard var pass = try? buildMeasureResult(
            rootEl: cached.viewRootEl,
            remountRowCache: cached.virtualRowCache,
            rowReuseMode: .remount,
            memoGeometryOverride: preGeom,
            passHelpLook: cached.helpLook,
            collector: LayoutReadCollector(rects: layoutSeen.rects),
            at: now,
            cut: cut,
            commitKind: commitKind,
            commitMotion: commitMotion,
            commitColorSpring: commitColorSpring,
            commitCut: commitCut,
            prevMountedIds: prevMountedIds,
            onRemountFallback: { throw RemountFallback.nestedVirtual }
        ) else {
            return restoreSavedAndFallback()
        }

        let stepped = savedGrowthTime != nil && savedGrowthTime != lastGrowthStepTime
        if prepareVirtualRemeasureAfterFullPass(
            pass,
            savedVirtuals: savedVirtuals,
            savedScrollOffsets: savedScrollOffsets,
            savedScrollMaxExtents: savedScrollMaxExtents,
            savedScrollViewportSizes: savedScrollViewportSizes,
            savedScrollContentSizes: savedScrollContentSizes,
            savedWasPinned: savedWasPinned,
            savedGrowthRows: stepped ? growthRows : savedGrowthRows
        ) {
            if !stepped { growthStacks = savedGrowthStacks }
            let remeasureCache = pass.virtualExpansion.builtVirtualRows
            guard let remeasure = try? buildMeasureResult(
                rootEl: cached.viewRootEl,
                retryingVirtualWindow: true,
                remountRowCache: remeasureCache,
                rowReuseMode: .remount,
                memoGeometryOverride: preGeom,
                passHelpLook: cached.helpLook,
                collector: LayoutReadCollector(rects: layoutSeen.rects),
                at: now,
                cut: cut,
                commitKind: commitKind,
                commitMotion: commitMotion,
                commitColorSpring: commitColorSpring,
                commitCut: commitCut,
                prevMountedIds: prevMountedIds,
                onRemountFallback: { throw RemountFallback.nestedVirtual }
            ) else {
                return restoreSavedAndFallback()
            }
            pass = remeasure
        }

        if evaluateLayoutMoved(reads: cached.reads, nodes: pass.nodes, force: false)
            || self.memo.hasInvalidatedReads(computing: { currentMemoGeometry(nodes: pass.nodes) })
            || (cached.caretRead && caretMoved(from: cxSettings.lastCommittedCaret, in: pass.nodes)) {
            // A real measurement completed. Its admission result counts
            // even when the changed projection also requires a view pass.
            retainedLayout.boundary.blocker?.record(&virtualRemountDiagnostics.blockers)
            return restoreSavedAndFallback()
        }

        // A retained row may be reused across a remount only while the
        // exact same host remains in the same list row. An entering or
        // departing owner requires a full build and fresh subscriptions.
        if hadRowRegions {
            for index in layoutObservers.retainedHosts {
                var row = index
                while let parent = flatNodes[row].parentIndex {
                    let list = flatNodes[parent]
                    if list.el._cold?.virtualItemsSource != nil { return restoreSavedAndFallback() }
                    if savedActiveVirtualPaths.contains(list.path) {
                        guard let key = flatNodes[row].el.storageKeyId,
                              let previous = cached.virtualRowCache[list.path]?[key],
                              previous.hasRetainedRegion,
                              pass.virtualExpansion.builtVirtualRows[list.path]?[key] === previous
                        else { return restoreSavedAndFallback() }
                        break
                    }
                    row = parent
                }
            }
        }
        var evictMemoIds: Set<MemoEntryID> = []
        for (listPath, oldMap) in cached.virtualRowCache {
            let newMap = pass.virtualExpansion.builtVirtualRows[listPath] ?? [:]
            for (rowKey, oldEntry) in oldMap where newMap[rowKey] == nil {
                evictMemoIds.formUnion(oldEntry.memoIds)
            }
        }
        if !evictMemoIds.isEmpty {
            var keptMemoIds = cached.viewOnlyMemoIds
            for rowMap in pass.virtualExpansion.builtVirtualRows.values {
                for entry in rowMap.values {
                    keptMemoIds.formUnion(entry.memoIds)
                }
            }
            evictMemoIds.subtract(keptMemoIds)
            self.memo.removeEntries(keys: evictMemoIds)
        }

        cached.expandedRootEl = pass.expandedRootEl
        cached.virtualExpansion = pass.virtualExpansion
        cached.virtualRowCache = pass.virtualExpansion.builtVirtualRows
        pass.reads = cached.reads
        pass.isVirtualRemount = true
        // A remount keeps its surviving label layouts. Their glyph draws independently check
        // shape and pen identity, atlas pages, ink, placement, and the current visible bounds.
        if labelDrawCommit == viewCommitCount - 1 { labelDrawCommit = viewCommitCount }
        return pass
    }
}


/// Partition an unchanged preorder into disjoint authored subtrees. A virtual
/// list can adjust its spacers, so split every ancestor on the way to its root.
/// Keep shallow containers separate so a changed main column never invalidates
/// a fixed sidebar. The reverse pass propagates cuts once per parent edge.
enum RelayoutPartition {
    static func ranges(
        count: Int, lists: [Int], parent: (Int) -> Int?, shared: (Int) -> Bool
    ) -> [(current: Range<Int>, previous: Range<Int>)] {
        guard count > 0 else { return [] }
        var split = [UInt8](repeating: 0, count: count)
        let single: UInt8 = 1, omitted: UInt8 = 2
        for list in lists where split.indices.contains(list) { split[list] = single }
        for i in split.indices.reversed() {
            let p = parent(i)
            if let p, p < 0 || p >= i { return [] }
            if !shared(i) {
                split[i] = omitted
            } else if i + 1 < count, parent(i + 1) == i,
                      i == 0 || p == 0 || p.flatMap(parent) == 0 {
                split[i] = single
            }
            if split[i] != 0, let p { split[p] = single }
        }
        var spans: [(current: Range<Int>, previous: Range<Int>)] = []
        var i = 0
        while i < count {
            if split[i] == omitted { i += 1; continue }
            let start = i
            i += 1
            if split[start] != single {
                while i < count, let p = parent(i), p >= start { i += 1 }
            }
            let range = start..<i
            spans.append((range, range))
        }
        return spans
    }
}
