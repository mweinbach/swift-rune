import Foundation

/// Keyed reads and writes are cheap. Make full traversals visible to the
/// scalability tests, including traversals through a keys or values view.
struct ImageAtlasSlots<Key: Hashable & Sendable, Value: Sendable>: Sendable, Sequence {
    typealias Storage = [Key: Value]
    private var table = Storage()

    #if DEBUG
    private final class ScanCounter: @unchecked Sendable {
        let lock = NSLock()
        var count = 0
    }
    private let scans = ScanCounter()
    var visits: Int { scans.lock.withLock { scans.count } }
    #endif

    private func scanned() -> Storage {
        #if DEBUG
        scans.lock.withLock { scans.count &+= table.count }
        #endif
        return table
    }

    var count: Int { table.count }
    var capacity: Int { table.capacity }
    var isEmpty: Bool { table.isEmpty }
    var keys: Storage.Keys { scanned().keys }
    var values: Storage.Values { scanned().values }

    subscript(key: Key) -> Value? {
        _read { yield table[key] }
        _modify { yield &table[key] }
    }

    func makeIterator() -> Storage.Iterator { scanned().makeIterator() }

    mutating func updateValue(_ value: Value, forKey key: Key) -> Value? {
        table.updateValue(value, forKey: key)
    }

    mutating func removeValue(forKey key: Key) -> Value? { table.removeValue(forKey: key) }
    mutating func removeAll() { table.removeAll() }

    mutating func shrink() {
        if table.capacity > Swift.max(16, table.count * 2) {
            table = Dictionary(uniqueKeysWithValues: scanned().map { ($0.key, $0.value) })
        }
    }
}
