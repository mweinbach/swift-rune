import Foundation

// MARK: - Sticky section headers across virtual rows (upstream 4cea3d170)
//
// `El.virtualStickyHeaders` keeps the active section header of a flat `virtualRows` /
// `virtualize` list mounted and pinned at the top of its viewport after it scrolls out of the
// window: at most one header above the window (`pinnedHeader`) is mounted out of flow at its exact
// logical list y (`padTop + prefix(h)`), leaving the window's spacers, gaps and growth order alone,
// and every header's vertical sticky box spans its section (`prefix(h)` up to the end of the row
// before the next header, or the list's end), so the next header pushes it out.

extension RuntimeVirtualListState {
    /// Replaces the sticky header rows, returning whether they changed (`set_sticky_headers`).
    @discardableResult
    mutating func setStickyHeaders(_ headers: [Int]?) -> Bool {
        let changed = stickyHeaders != headers
        stickyHeaders = headers
        return changed
    }

    /// Whether row `index` is a registered sticky header (`is_sticky_header`).
    func isStickyHeader(_ index: Int) -> Bool {
        guard let hs = stickyHeaders else { return false }
        return Self.binarySearch(hs, index) != nil
    }

    /// Logical bottom (list content coordinates, without `padTop`) of the section started by
    /// sticky header `header`: the bottom of the last row before the next header, or the bottom
    /// of the whole list for the final section. `nil` when `header` is not a registered header
    /// (`VirtualList::section_end`).
    func sectionEnd(_ header: Int, prefix: some VirtualPrefix) -> Float? {
        sectionEndWide(header, prefix: prefix).map(Float.init)
    }

    func sectionEndWide(_ header: Int, prefix: some VirtualPrefix) -> Double? {
        guard let hs = stickyHeaders, header < lastKeys.count, let pos = Self.binarySearch(hs, header) else { return nil }
        let next = pos + 1 < hs.count ? hs[pos + 1] : nil
        let nextFull = axis.gridRows.nextFullRow(after: header)
        let endRow = min(next ?? lastKeys.count, nextFull ?? lastKeys.count, lastKeys.count)
        if let tree = prefix.indexTree { return tree.rowEnd(endRow) }
        return Double(rowEnd(endRow, prefix: prefix))
    }

    /// The single sticky header strictly above `mounted.lowerBound` that must stay mounted out of
    /// flow so the active section's header stays visible (`compute_pinned_header`). `nil` when the
    /// window itself begins a section or precedes the first header.
    func computePinnedHeader(mounted: Range<Int>) -> Int? {
        guard let hs = stickyHeaders, !hs.isEmpty, !mounted.isEmpty else { return nil }
        let idx = hs.partitionPoint { $0 < mounted.lowerBound }
        guard idx > 0 else { return nil }
        let h = hs[idx - 1]
        if h >= lastKeys.count || (idx < hs.count && hs[idx] == mounted.lowerBound) { return nil }
        if let next = axis.gridRows.nextFullRow(after: h), next <= mounted.lowerBound { return nil }
        return h
    }

    /// Whether row `index` is mounted: in the window or the pinned header (`is_mounted`).
    func isMounted(_ index: Int) -> Bool {
        lastMountedRange.contains(index) || pinnedHeader == index
    }

    /// Every mounted row index in ascending order, the pinned header first (`mounted_indices`).
    var mountedIndices: [Int] {
        (pinnedHeader.map { [$0] } ?? []) + Array(lastMountedRange)
    }

    private static func binarySearch(_ sorted: [Int], _ value: Int) -> Int? {
        let i = sorted.partitionPoint { $0 < value }
        return i < sorted.count && sorted[i] == value ? i : nil
    }
}

extension Array where Element == Int {
    /// The first index whose element fails `belongs` on a partitioned array (`partition_point`).
    fileprivate func partitionPoint(_ belongs: (Int) -> Bool) -> Int {
        var lo = 0
        var hi = count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if belongs(self[mid]) { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }
}

extension Runtime {
    /// A sticky section header's vertical sticky box within its virtual list: from its own row's
    /// top to its section's end, given the list's content top `origin` in the same coordinates
    /// (`sticky_frame_of` / `target_shift`). `nil` when `node` is not a registered header row.
    internal func virtualStickySectionBox(node: FlatNode, parent: FlatNode, origin: Float) -> (top: Float, bottom: Float)? {
        guard let list = virtualLists[parent.path], list.stickyHeaders != nil,
              let key = node.el.storageKeyId, let row = list.rowPlaces.index(of: key) else { return nil }
        let est = parent.el.effectiveVirtualEstimate
        let (prefix, _) = list.computeOffsets(estimated: est)
        guard row < prefix.count, let end = list.sectionEndWide(row, prefix: prefix) else { return nil }
        // A rebased list omits its leading spacer. Compute the local section
        // bounds before narrowing so adjacent headers still meet at high offsets.
        return (Float(Double(origin) + (prefix.wide(row) - list.layoutOrigin)),
                Float(Double(origin) + (end - list.layoutOrigin)))
    }
}

extension Runtime.CachedVirtualRow {
    /// The same retained row under a new layout identity, for a header mounted out of flow
    /// (`ListPlan::can_reuse_row`): the layout replays a row root's prepared span only for the
    /// identity it recorded, so an in-flow span never lays out the pinned header or back.
    func pinnedOutOfFlow() -> Runtime.CachedVirtualRow {
        Runtime.CachedVirtualRow(
            el: el, memoizedRootOwner: nil, layoutProjection: nil, memoIds: memoIds,
            containsVirtual: containsVirtual, reusableForRelayout: reusableForRelayout,
            reads: reads, trackedReads: trackedReads, envHash: envHash, providedIDs: providedIDs
        )
    }
}
