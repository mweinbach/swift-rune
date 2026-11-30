import Foundation
import Rune

/// Bounded per-viewport `onScroll` deduplication and coalescing (`crates/rune-luau/src/scroll.rs`).
///
/// Layout reports scroll offsets mid-frame through `El.onScrollOffset`, which also re-fires
/// whenever a re-render attaches a new closure. Keeping the last delivered `(offset, max)` per
/// viewport tree path suppresses unchanged re-renders so idle scripts stay idle, while coalescing
/// pending moves per path so each `Script.poll` delivers only the newest `ScrollPos`.
internal struct LuauScrollSnapshot: Sendable, Equatable {
    var offset: Vec2
    var max: Vec2

    init(offset: Vec2, max: Vec2) {
        self.offset = offset
        self.max = max
    }

    init(pos: ScrollPos) {
        self.offset = pos.offset
        self.max = pos.max
    }
}

/// One coalesced scroll notification waiting for the next `Script.poll`.
internal struct LuauPendingScroll: @unchecked Sendable {
    var fn: LuauValue
    var vmID: UInt64
    var key: String?
    var pos: ScrollPos
    var snap: LuauScrollSnapshot
}

/// Per-script bounded scroll deduplication and coalescing state (`scroll::ScrollState`).
internal struct LuauScrollState: @unchecked Sendable {
    /// Maximum number of distinct scroll viewport paths tracked per script (`scroll::TRACK_CAP`).
    static let trackCap: Int = 1024

    /// Last `(offset, max)` delivered per viewport path, with a monotonic touch sequence for
    /// oldest-entry eviction past `trackCap`.
    private var last: [String: (snap: LuauScrollSnapshot, seq: UInt64)] = [:]
    /// Coalesced pending scroll notifications keyed by viewport path (newest `ScrollPos` wins).
    private var pending: [String: LuauPendingScroll] = [:]
    /// Insertion order of `pending` keys for deterministic delivery.
    private var order: [String] = []
    private var seq: UInt64 = 0

    /// Clears all tracked and pending scroll state (on VM swap / hot reload).
    mutating func clear() {
        last.removeAll()
        pending.removeAll()
        order.removeAll()
        seq = 0
    }

    /// Records a scroll report for `path`. Returns `true` when a new or changed event is now
    /// pending and the host should wake the window for the next poll.
    mutating func queue(
        path: String,
        fn: LuauValue,
        vmID: UInt64,
        key: String?,
        pos: ScrollPos
    ) -> Bool {
        let snap = LuauScrollSnapshot(pos: pos)
        if let entry = last[path], entry.snap == snap {
            seq &+= 1
            last[path] = (snap: entry.snap, seq: seq)
            if pending.removeValue(forKey: path) != nil {
                order.removeAll { $0 == path }
            }
            return false
        }
        if var entry = pending[path] {
            let unchanged = entry.snap == snap
            entry.fn = fn
            entry.vmID = vmID
            entry.key = key
            entry.pos = pos
            entry.snap = snap
            pending[path] = entry
            return !unchanged
        }
        if pending.count >= Self.trackCap, let oldest = order.first {
            order.removeFirst()
            pending.removeValue(forKey: oldest)
        }
        order.append(path)
        pending[path] = LuauPendingScroll(fn: fn, vmID: vmID, key: key, pos: pos, snap: snap)
        return true
    }

    /// Drains all pending scroll events in deterministic order.
    mutating func takePending() -> [(String, LuauPendingScroll)] {
        guard !pending.isEmpty else { return [] }
        let drainedOrder = order
        let drainedPending = pending
        order.removeAll(keepingCapacity: false)
        pending.removeAll(keepingCapacity: false)
        var out: [(String, LuauPendingScroll)] = []
        out.reserveCapacity(drainedOrder.count)
        for path in drainedOrder {
            if let item = drainedPending[path] {
                out.append((path, item))
            }
        }
        return out
    }

    /// Records `snap` as the last delivered scroll state for `path`, evicting the least-recently
    /// seen entry if the map is at `trackCap`.
    mutating func recordLast(path: String, snap: LuauScrollSnapshot) {
        seq &+= 1
        if last[path] != nil {
            last[path] = (snap: snap, seq: seq)
            return
        }
        if last.count >= Self.trackCap {
            if let oldest = last.min(by: { $0.value.seq < $1.value.seq })?.key {
                last.removeValue(forKey: oldest)
            }
        }
        last[path] = (snap: snap, seq: seq)
    }

    internal var lastCount: Int { last.count }
    internal var pendingCount: Int { pending.count }
}
