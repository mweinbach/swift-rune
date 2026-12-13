import RunePerf

/// A common gauge and independent leases let several windows share the same counter.
/// Layout storage is separate from discardable cache storage.
enum TextMemory {
    static let fonts = MemoryGauge.heap("rune.text.fonts")
    static let dynamicIcons = MemoryGauge.heap("rune.text.dynamic_icons")
    static let caches = MemoryGauge.heap("rune.text.caches")
    static let shaper = MemoryGauge.heap("rune.text.shaper")
    static let layouts = MemoryGauge.heap("rune.text.layouts")
    static let atlas = MemoryGauge.heap("rune.text.atlas")

    static func arrayBytes<Element>(_ array: borrowing [Element]) -> Int {
        array.capacity * MemoryLayout<Element>.stride
    }

    /// Short native strings fit in the String stored in the table itself.
    static func stringBytes(_ name: String) -> Int {
        let count = name.utf8.count
        return count < MemoryLayout<String>.size ? 0 : count
    }

    static func stringsBytes(_ names: [String]) -> Int {
        names.reduce(arrayBytes(names)) { $0 + stringBytes($1) }
    }
}

/// Cache eviction budgets count shaped payloads. The heap gauge must also
/// account for buckets retained after removal, including unused capacity.
internal final class TextLayoutLease: Sendable {
    private let lease = MemoryLease.empty(gauge: TextMemory.layouts)
    var bytes: Int { Int(lease.bytes) }

    static func mapBytes<Key, Value>(_ cache: borrowing [Key: Value]) -> Int {
        let capacity = cache.capacity
        guard capacity > 0 else { return 0 }
        // Native Swift dictionaries keep parallel key and value arrays
        // with a power-of-two bucket count and a word-aligned occupancy map.
        // Even a full table needs at least one empty probe bucket.
        let bits = Int.bitWidth - capacity.leadingZeroBitCount
        let buckets = 1 << bits
        let stride = MemoryLayout<Key>.stride + MemoryLayout<Value>.stride
        let metadata = ((buckets + UInt.bitWidth - 1) / UInt.bitWidth) * MemoryLayout<UInt>.stride
        return buckets * stride + metadata
    }

    func sync<Key, Value>(_ cache: borrowing [Key: Value], payload: UInt64) {
        let map = Self.mapBytes(cache)
        lease.set(Int64(clamping: payload + UInt64(map)))
    }
}
