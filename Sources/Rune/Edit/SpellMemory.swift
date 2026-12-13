import Foundation
import RunePerf

/// Cache operations hold their existing owner lock. Independent leases keep a
/// worker's counters from replacing a second window's contribution.
final class SpellCacheMemory {
    static let gauge = MemoryGauge.heap("rune.spell.caches")
    static let resetCapacity = 256
    private let lease = MemoryLease.empty(gauge: gauge)
    private var last: Int = 0

    var bytes: Int { Int(lease.bytes) }

    func sync(_ bytes: Int) {
        guard last != bytes else { return }
        last = bytes
        lease.set(Int64(bytes))
    }

    static func tableBytes<T>(_ set: borrowing Set<T>) -> Int {
        let count = set.capacity
        guard count > 0 else { return 0 }
        let buckets = 1 << (Int.bitWidth - count.leadingZeroBitCount)
        return buckets * MemoryLayout<T>.stride
            + ((buckets + UInt.bitWidth - 1) / UInt.bitWidth) * MemoryLayout<UInt>.stride
    }

    // Small Data payloads fit inside the table entry.
    static func dataBytes(_ word: Data) -> Int {
        word.count < MemoryLayout<Data>.size - 1 ? 0 : word.count
    }
}

/// Keep payload charges incremental. Cache reads do not walk the table or
/// touch the process gauge, and replacing a value releases its old ranges.
struct SpellRangeCache<Key: Hashable> {
    private var entries = [Key: [Range<Int>]]()
    private var payloadBytes = 0

    var count: Int { entries.count }
    var capacity: Int { entries.capacity }
    var bytes: Int { TextLayoutLease.mapBytes(entries) + payloadBytes }

    subscript(_ key: Key) -> [Range<Int>]? { entries[key] }

    mutating func insert(_ ranges: [Range<Int>], for key: Key, keyBytes: Int) {
        if let old = entries.updateValue(ranges, forKey: key) {
            payloadBytes -= TextMemory.arrayBytes(old)
        } else {
            payloadBytes += keyBytes
        }
        payloadBytes += TextMemory.arrayBytes(ranges)
    }

    mutating func reset() {
        entries = [:]
        payloadBytes = 0
    }

    /// An overflowing table must not pin the bucket storage of a large paste.
    mutating func clearOverflow(limit: Int, incoming: Int = 0) {
        if entries.count + incoming > limit { reset() }
    }
}
