// rune-psychoscript/src/absent.rs

/// A nil render still yields an empty element to Rune's memo cache. Remember
/// these misses so a cache hit can return nil. Eviction changes the memo key.
struct AbsentCache {
    private struct Entry {
        var generation: UInt64 = 0
        var hashes = [UInt64]()
    }
    private var entries: [String: Entry] = [:]
    private var count = 0

    func generation(_ id: String) -> UInt64 { entries[id]?.generation ?? 0 }
    func contains(_ id: String, _ hash: UInt64) -> Bool { entries[id]?.hashes.contains(hash) == true }
    mutating func recordAbsent(_ id: String, _ hash: UInt64) -> Bool {
        guard !contains(id, hash) else { return false }
        if let entry = entries[id], entry.hashes.count >= 64 {
            count -= entry.hashes.count
            entries[id] = Entry(generation: entry.generation &+ 1)
            return false
        }
        guard count < 256, entries[id] != nil || entries.count < 256 else { return true }
        entries[id, default: Entry()].hashes.append(hash)
        count += 1
        return false
    }
    mutating func recordPresent(_ id: String, _ hash: UInt64) {
        if let entry = entries[id], entry.hashes.contains(hash) {
            count -= entry.hashes.count
            entries[id] = Entry(generation: entry.generation &+ 1)
        }
    }
    mutating func trim() {
        entries = entries.mapValues { entry in
            Entry(generation: entry.generation, hashes: entry.hashes.map { $0 })
        }
    }
    var retainedBytes: Int {
        entries.reduce(entries.capacity * MemoryLayout<(String, Entry)>.stride) { size, pair in
            size + pair.key.utf8.count + pair.value.hashes.capacity * MemoryLayout<UInt64>.stride
        }
    }
}
