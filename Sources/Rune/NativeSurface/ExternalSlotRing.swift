/// A lease outlives encoding and is relinquished by the completion callback.
/// The cache holds only a weak reference, so dropping a pending command also
/// releases its slot without a callback into the renderer.
internal final class ExternalSlotLease: Sendable {}

internal enum ExternalSlotLookup<Value> {
    case hit(value: Value, lease: ExternalSlotLease)
    case inUse
    case miss
}

/// Small renderer-owned LRU. A concurrently sampled key bypasses the cache.
/// Keep one oversized entry to permit steady playback of a single large frame.
internal struct ExternalSlotRing<Key, Value> {
    private struct Entry {
        let key: Key
        let value: Value
        let bytes: UInt64
        weak var lease: ExternalSlotLease?
    }

    private let maxEntries: Int
    private let maxBytes: UInt64
    private var entries: [Entry] = []

    init(maxEntries: Int, maxBytes: UInt64) {
        self.maxEntries = max(1, maxEntries)
        self.maxBytes = maxBytes
    }

    var count: Int { entries.count }

    var totalBytes: UInt64 {
        entries.reduce(UInt64(0)) { sum, entry in sum + min(entry.bytes, .max - sum) }
    }

    mutating func clear() { entries.removeAll(keepingCapacity: true) }

    @discardableResult
    mutating func retainLive(_ keep: (Key) -> Bool) -> Bool {
        let before = entries.count
        entries.removeAll { $0.lease == nil && !keep($0.key) }
        return before > entries.count
    }

    mutating func lookup(where matches: (Key) -> Bool, fits: (Value) -> Bool) -> ExternalSlotLookup<Value> {
        guard let index = entries.firstIndex(where: { matches($0.key) }) else { return .miss }
        guard entries[index].lease == nil else { return .inUse }
        var entry = entries.remove(at: index)
        guard fits(entry.value) else { return .miss }
        let lease = ExternalSlotLease()
        entry.lease = lease
        entries.append(entry)
        return .hit(value: entry.value, lease: lease)
    }

    mutating func insert(_ key: Key, bytes: UInt64, value: Value) -> ExternalSlotLease? {
        while entries.count >= maxEntries || (!entries.isEmpty && saturatedSum(totalBytes, bytes) > maxBytes) {
            guard let idle = entries.firstIndex(where: { $0.lease == nil }) else { return nil }
            entries.remove(at: idle)
        }
        let lease = ExternalSlotLease()
        entries.append(Entry(key: key, value: value, bytes: bytes, lease: lease))
        return lease
    }

    private func saturatedSum(_ a: UInt64, _ b: UInt64) -> UInt64 { a + min(.max - a, b) }
}
