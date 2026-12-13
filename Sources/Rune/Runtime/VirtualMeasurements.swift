/// Cached heights and estimates are keyed independently. When a source is
/// absent it consumes no per-row storage. A suffix scan retains earlier reads
/// so changing a tracked value read by a prepended row still invalidates it.
internal struct VirtualHeightScan: Sendable {
    var version: UInt64?
    var metrics: UInt64
    var count: Int
    var reads: [TrackedReads]
}

internal enum VirtualHeightInput: Sendable {
    case known
    case estimate

    var storageKey: String {
        switch self {
        case .known: "virtualRowHeights"
        case .estimate: "virtualRowEstimates"
        }
    }

    func normalized(_ raw: Float?, wholeRows: Bool) -> Float? {
        guard let raw, raw.isFinite else { return nil }
        switch self {
        case .known:
            return max(0, wholeRows ? raw.rounded() : raw)
        case .estimate:
            guard raw > 0, raw <= 1_000_000 else { return nil }
            return wholeRows ? max(1, raw.rounded()) : raw
        }
    }
}

extension Runtime {
    /// Scan the list's item heights without building offscreen rows. The axis
    /// adapter has grouped grid items by this point, so query original tile
    /// indices and take the largest known extent of each wrapped grid row.
    internal func readVirtualHeightSources(
        _ el: borrowing El<State>, list: inout RuntimeVirtualListState, previousKeys: [String],
        remount: Bool, envHash: UInt64, cross: Float, pass: UInt64,
        path: String = "", estimated: Float = 20, pinned: Bool = false,
        forceAll: Bool = false, allowOffscreen: Bool = true, exact: VirtualExactNeed? = nil
    ) {
        let columns = max(1, list.axis.gridCols)
        let count = list.axis.isGrid ? list.axis.gridTiles.keys.count : list.lastKeys.count
        let rows = list.lastKeys.count
        let wholeRows = el.layout.wholeRows
        var hash = Hasher()
        hash.combine(envHash)
        hash.combine(pixelScale)
        hash.combine(cxSettings.zoomState.k)
        hash.combine(columns)
        hash.combine(list.axis.horizontal)
        hash.combine(cross)
        // The viewport's current cross bound and the list's authored bound
        // are distinct. A parent outside a held memo can change either one.
        hash.combine(list.axis.horizontal ? viewport.y : viewport.x)
        if !list.axis.horizontal { hash.combine(virtualWidthBound(el.layout, available: cross)) }
        hash.combine(textSystem.textEpoch)
        hash.combine(wholeRows)
        let metrics = UInt64(bitPattern: Int64(hash.finalize()))
        if reconcileVirtualSources(
            el, list: &list, path: path, metrics: metrics, previousKeys: previousKeys, remount: remount,
            estimated: estimated, pinned: pinned, forceAll: forceAll, allowOffscreen: allowOffscreen,
            exact: exact, pass: pass
        ) { return }
        let appendOnly = !list.axis.isGrid && el._cold?.virtualRowsAppendOnly == true
        let sameOrAppend = list.lastKeys == previousKeys
            || (appendOnly && list.lastKeys.starts(with: previousKeys))
        for input in [VirtualHeightInput.known, .estimate] {
            let key = input.storageKey
            guard let callback = el.runtimeExtra(key) as? (State, Int) -> Float? else {
                if input == .estimate && list.axis.gridRows.isActive {
                    if list.heightScans.removeValue(forKey: input) != nil {
                        list.measuredByKey.clearSource(input)
                    }
                    list.measuredByKey.seedGridEstimates(list.axis.gridRows)
                    continue
                }
                if list.heightScans.removeValue(forKey: input) != nil || list.measuredByKey.hasSource(input) {
                    if list.measuredByKey.clearSource(input) { list.heightScans[.estimate] = nil }
                }
                continue
            }
            let version = el.runtimeExtra(key + "Version") as? UInt64
            var start = 0
            var reads: [TrackedReads] = []
            if let prior = list.heightScans[input], (remount || version != nil),
               prior.version == version, prior.metrics == metrics, sameOrAppend,
               prior.reads.allSatisfy({ $0.allHold() }) {
                if prior.count == count || (prior.count < count && appendOnly && prior.reads.count <= 16) {
                    reads = prior.reads
                    start = prior.count
                }
            }
            if start < count || rows == 0 {
                let (values, tracked) = trackedReads {
                    var result = VirtualRowHeights(count: rows)
                    for row in (start / columns)..<rows {
                        if input == .estimate && list.measuredByKey.heights[row] != nil { continue }
                        let items = list.axis.itemRange(ofRows: row..<(row + 1))
                        var value: Float?
                        for item in items {
                            if let height = input.normalized(callback(state, item), wholeRows: wholeRows) {
                                value = max(value ?? height, height)
                            }
                        }
                        result[row] = value ?? (input == .estimate ? list.axis.gridRows.fullRow(row)?.height : nil)
                    }
                    return result
                }
                if !tracked.isEmpty { reads.append(tracked) }
                if list.measuredByKey.applySource(input, values: values, start: start / columns) {
                    list.heightScans[.estimate] = nil
                }
                list.heightScans[input] = VirtualHeightScan(
                    version: version, metrics: metrics, count: count, reads: reads)
            }
            for recorded in reads {
                recorded.read()
                memo.appendViewReads(recorded.memoReads, pass: pass)
            }
        }
    }
}

/// A projection of a sparse extent index. Keep the Swift Float subscript for
/// layout callers and perform all logical-coordinate operations in Double.
internal struct VirtualOffsets: RandomAccessCollection, Sendable {
    let extents: RowExtentIndex
    var startIndex: Int { 0 }
    var endIndex: Int { extents.count + 1 }
    subscript(index: Int) -> Float { Float(extents.offset(of: index)) }
    static func == (a: Self, b: [Float]) -> Bool { a.elementsEqual(b) }
}

/// Prefix sums already built by callers and sparse virtual-list offsets share
/// the same selection, mounting and overscan algorithms.
internal protocol VirtualPrefix: RandomAccessCollection where Element == Float, Index == Int {
    func wide(_ row: Int) -> Double
    var indexTree: RowExtentIndex? { get }
}

extension VirtualOffsets: VirtualPrefix {
    func wide(_ row: Int) -> Double { extents.offset(of: row) }
    var indexTree: RowExtentIndex? { extents }
}

extension Array: VirtualPrefix where Element == Float {
    func wide(_ row: Int) -> Double { Double(self[row]) }
    var indexTree: RowExtentIndex? { nil }
}
