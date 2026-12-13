import RuneMotion
import RunePerf

/// A short-lived table of measurements for lists hidden by a tab or route
/// change. Only key and extent data can be retained. The row builders, input
/// handlers and previously mounted trees stay with the active commit.
internal struct RecentVirtualLists: Sendable {
    static let entryLimit = 16
    static let keyLimit = 65_536

    private struct Entry: Sendable {
        let path: String
        let viewport: String
        let list: RuntimeVirtualListState
        // nil awaits publication. A non-finite clock at publication has
        // no known age and cannot authorize later expiry.
        var parkedAt: Double?
    }

    private var entries: [Entry] = []
    private(set) var keyCount = 0
    var count: Int { entries.count }
    var isEmpty: Bool { entries.isEmpty }

    mutating func park(_ list: RuntimeVirtualListState, path: String) {
        remove(path)
        let count = list.lastKeys.count
        guard count > 0, count <= Self.keyLimit else { return }
        while !entries.isEmpty && (entries.count >= Self.entryLimit || keyCount + count > Self.keyLimit) {
            keyCount -= entries.removeFirst().list.lastKeys.count
        }
        keyCount += count
        entries.append(Entry(path: path, viewport: list.scrollPath, list: list.parkedCopy()))
    }

    /// Speculative layout can read but never consume an entry. Publication of
    /// the committed active paths removes those entries transactionally.
    func lookup(_ path: String) -> RuntimeVirtualListState? {
        entries.first(where: { $0.path == path })?.list
    }

    mutating func remove(_ path: String) {
        if let index = entries.firstIndex(where: { $0.path == path }) {
            keyCount -= entries.remove(at: index).list.lastKeys.count
        }
    }

    func ownsViewport(_ path: String) -> Bool {
        entries.contains { $0.viewport == path }
    }

    /// Both a remounted list and an ordinary replacement at the parked
    /// path invalidate the previous list's measured rows.
    mutating func removeMounted(_ byPath: [String: Int]) {
        for index in entries.indices.reversed() where byPath[entries[index].path] != nil {
            keyCount -= entries.remove(at: index).list.lastKeys.count
        }
    }

    mutating func stampPending(at now: Double) {
        for index in entries.indices where entries[index].parkedAt == nil {
            entries[index].parkedAt = now
        }
    }

    /// Use the same monotonic clock and expiry window as the memo cache.
    /// A pending entry encountered outside a commit receives a full grace
    /// period on its first valid sweep. Trimming never consults active lists.
    mutating func trimUnused(now: Double) {
        if now.isFinite && !entries.isEmpty {
            stampPending(at: now)
            for index in entries.indices.reversed() {
                guard let timestamp = entries[index].parkedAt else { continue }
                let elapsed = now - timestamp
                guard elapsed.isFinite, elapsed >= MemoRetention.ageLimit else { continue }
                keyCount -= entries.remove(at: index).list.lastKeys.count
            }
        }
        if entries.isEmpty {
            entries = []
        } else if entries.capacity > 2 * entries.count {
            var compact: [Entry] = []
            compact.reserveCapacity(entries.count)
            compact.append(contentsOf: entries)
            entries = compact
        }
    }

    mutating func clear() { self = Self() }

    var estimatedBytes: Int {
        entries.reduce(entries.capacity * MemoryLayout<Entry>.stride) {
            $0 + $1.path.utf8.count + $1.viewport.utf8.count + $1.list.estimatedBytes
        }
    }
}

internal final class RuntimeCommitGauges {
    private static let nodesGauge = MemoryGauge.heap("rune.runtime.nodes")
    private static let interactionGauge = MemoryGauge.heap("rune.runtime.interaction")
    private static let layoutGauge = MemoryGauge.heap("rune.runtime.layout")
    private static let sceneGauge = MemoryGauge.heap("rune.runtime.scene")
    private static let paintGauge = MemoryGauge.heap("rune.runtime.paint")
    private static let textQuadGauge = MemoryGauge.heap("rune.runtime.text_quads")
    private static let virtualGauge = MemoryGauge.heap("rune.runtime.virtuals")

    let nodes = MemoryLease.empty(gauge: nodesGauge)
    let interaction = MemoryLease.empty(gauge: interactionGauge)
    let layout = MemoryLease.empty(gauge: layoutGauge)
    let scene = MemoryLease.empty(gauge: sceneGauge)
    let paint = MemoryLease.empty(gauge: paintGauge)
    let textQuads = MemoryLease.empty(gauge: textQuadGauge)
    let virtuals = MemoryLease.empty(gauge: virtualGauge)
}

extension RuntimeVirtualListState {
    var estimatedBytes: Int {
        var result = rowPlaces.estimatedBytes + measuredByKey.estimatedBytes
        if axis.isGrid { result += axis.gridTiles.estimatedBytes + axis.gridRows.estimatedBytes }
        result += excludedAnchorKeys.capacity * MemoryLayout<String>.stride
        if let headers = stickyHeaders { result += headers.capacity * MemoryLayout<Int>.stride }
        if let mounted = lastMountedSnapshot {
            result += mounted.mountedKeys.capacity * MemoryLayout<String>.stride
        }
        result += heightScans.capacity * MemoryLayout<(VirtualHeightInput, VirtualHeightScan)>.stride
        for scan in heightScans.values { result += scan.reads.capacity * MemoryLayout<TrackedReads>.stride }
        return result
    }
}

extension Runtime {
    internal func finishVirtualRetention() {
        if !recentVirtuals.isEmpty {
            recentVirtuals.removeMounted(nodeByPath)
        }
        if commitCount <= 1 || commitCount.isMultiple(of: 16) { syncCommitGauges() }
    }

    internal func retireDetachedVirtualLists() {
        guard virtualLists.count > activeVirtualPaths.count else { return }
        let departing = Set(exitingSnapshots.values.compactMap {
            scene.contains($0.nodeId) && virtualLists[$0.path] != nil ? $0.path : nil
        })
        for path in virtualLists.keys.filter({ !activeVirtualPaths.contains($0) }).sorted() {
            if departing.contains(path), nodeByPath[path] == nil { continue }
            if let list = virtualLists.removeValue(forKey: path), nodeByPath[path] == nil {
                recentVirtuals.park(list, path: path)
            }
        }
        if !recentVirtuals.isEmpty { recentVirtuals.stampPending(at: nowClock()) }
        syncVirtualsGauge()
    }

    internal func clearVirtualHeightCaches() {
        recentVirtuals.clear()
        for path in virtualLists.keys {
            virtualLists[path]?.finishDeferredHeights()
            virtualLists[path]?.heightScans.removeAll()
        }
        syncVirtualsGauge()
    }

    /// Forget retained view and row-height results without discarding active
    /// measured geometry. The next commit consults its sources again.
    public func clearMemo() {
        memo.clear()
        layoutSeen.flushCold()
        clearVirtualHeightCaches()
        syncLayoutGauge()
    }

    internal var virtualsEstimatedBytes: Int {
        var bytes = recentVirtuals.estimatedBytes
        bytes += virtualLists.capacity * (MemoryLayout<(String, RuntimeVirtualListState)>.stride + 1)
        bytes += activeVirtualPaths.capacity * (MemoryLayout<String>.stride + 1)
        bytes += virtualInputs.capacity * (MemoryLayout<(String, VirtualInputEntry)>.stride + 1)
        for (path, list) in virtualLists { bytes += path.utf8.count + list.estimatedBytes }
        for key in virtualInputs.keys { bytes += key.utf8.count }
        bytes += virtualSelectionSources.capacity * (MemoryLayout<(String, VirtualSelectionSource)>.stride + 1)
        for source in virtualSelectionSources.values {
            // Count the retained stored row slots, without walking the whole
            // document or charging the shared row index a second time.
            bytes += source.storedChildren.capacity * MemoryLayout<El<State>>.stride
            let pins = source.pinnedRows.rows
            bytes += pins.capacity * (MemoryLayout<(String, El<State>)>.stride + 1)
            for (key, row) in pins {
                bytes += key.utf8.count + MemoFootprint.root(row).own - MemoryLayout<El<State>>.stride
            }
        }
        return bytes
    }

    internal func syncVirtualsGauge() {
        commitGauges.virtuals.set(Int64(virtualsEstimatedBytes))
    }

    internal func syncLayoutGauge() {
        commitGauges.layout.set(Int64(retainedLayout.estimatedStorageBytes + layoutSeen.estimatedBytes))
    }

    internal func syncCommitGauges() {
        syncVirtualsGauge()
        syncPaintGauge()
        commitGauges.nodes.set(Int64(nodesEstimatedBytes))
        commitGauges.scene.set(Int64(scene.estimatedBytes))
        syncInteractionGauge()
        syncLayoutGauge()
    }
}
