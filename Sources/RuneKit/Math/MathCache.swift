import Foundation
import Rune
import RunePerf

// MARK: - Cache Key & Limits (`crates/rune-kit/src/math/cache.rs`)

internal enum MathCacheLimits: Sendable {
    internal static let maxCacheEntries = 256
    internal static let maxCacheBytes = 8 * 1024 * 1024
    internal static let keepCommits: UInt64 = 16
    internal static let maxFinished = 4096
    internal static let maxFinishedBytes = 1 * 1024 * 1024
    internal static let finishedOverhead = 64
    internal static let maxRows = 4096
    static let gauge = MemoryGauge.heap("rune.kit.math")
}

/// Exact cache key (no keyless `UInt64` hash collisions).
internal struct MathKey: Sendable, Equatable, Hashable {
    internal let source: TextUTF8Key
    internal var src: String { source.source }
    internal let emBits: UInt32
    internal let ink: MathRGBA8
    internal let scaleBits: UInt32

    internal init(src: String, bodyPt: Float, ink: Color, scale: Float) {
        self.source = TextUTF8Key(src)
        self.emBits = min(max(bodyPt, 8.0), 72.0).bitPattern
        self.ink = MathRGBA8(
            r: MathRGBA8.channel(ink.r),
            g: MathRGBA8.channel(ink.g),
            b: MathRGBA8.channel(ink.b),
            a: MathRGBA8.channel(ink.a)
        )
        self.scaleBits = min(max(scale, 0.5), 3.0).bitPattern
    }
}

// MARK: - O(1) Ring-Buffer Deque

internal struct MathDeque<Element> {
    private var storage: [Element?]
    private var head: Int = 0
    private var tail: Int = 0
    internal private(set) var count: Int = 0

    internal init(capacity: Int = 8) {
        let cap = max(capacity, 4)
        self.storage = [Element?](repeating: nil, count: cap)
    }

    internal var isEmpty: Bool { count == 0 }

    private mutating func grow() {
        let newCap = storage.count * 2
        var next = [Element?](repeating: nil, count: newCap)
        for i in 0..<count {
            next[i] = storage[(head + i) % storage.count]
        }
        storage = next
        head = 0
        tail = count
    }

    internal mutating func pushBack(_ element: Element) {
        if count == storage.count { grow() }
        storage[tail] = element
        tail = (tail + 1) % storage.count
        count += 1
    }

    internal mutating func pushFront(_ element: Element) {
        if count == storage.count { grow() }
        head = (head - 1 + storage.count) % storage.count
        storage[head] = element
        count += 1
    }

    internal mutating func popFront() -> Element? {
        guard count > 0 else { return nil }
        let elem = storage[head]
        storage[head] = nil
        head = (head + 1) % storage.count
        count -= 1
        return elem
    }

    internal mutating func drainAll() -> [Element] {
        var result: [Element] = []
        result.reserveCapacity(count)
        while let e = popFront() {
            result.append(e)
        }
        return result
    }

    internal func toArray() -> [Element] {
        var result: [Element] = []
        result.reserveCapacity(count)
        for i in 0..<count {
            if let e = storage[(head + i) % storage.count] {
                result.append(e)
            }
        }
        return result
    }
}

extension MathDeque: Sendable where Element: Sendable {}
extension MathDeque: Equatable where Element: Equatable {
    internal static func == (lhs: MathDeque<Element>, rhs: MathDeque<Element>) -> Bool {
        lhs.count == rhs.count && lhs.toArray() == rhs.toArray()
    }
}

// MARK: - O(1) Ordered Tick Map (Intrusive Doubly-Linked List)

/// Maintains strictly-increasing `tick` insertions in oldest-first order with O(1) append,
/// O(1) arbitrary removal by tick, and O(1) oldest pop — equivalent to Rust's `BTreeMap<u64, V>`
/// used for LRU ordering in `cache.rs`.
internal struct OrderedTickMap<Value: Sendable>: Sendable {
    private struct Node: Sendable {
        var tick: UInt64
        var value: Value
        var prev: UInt64?
        var next: UInt64?
    }

    private var nodes: [UInt64: Node] = [:]
    private var head: UInt64? = nil
    private var tail: UInt64? = nil

    internal var count: Int { nodes.count }
    internal var isEmpty: Bool { nodes.isEmpty }

    internal mutating func append(tick: UInt64, value: Value) {
        if nodes[tick] != nil {
            _ = remove(tick: tick)
        }
        let node = Node(tick: tick, value: value, prev: tail, next: nil)
        if let oldTail = tail {
            nodes[oldTail]?.next = tick
        } else {
            head = tick
        }
        tail = tick
        nodes[tick] = node
    }

    @discardableResult
    internal mutating func remove(tick: UInt64) -> Value? {
        guard let node = nodes.removeValue(forKey: tick) else { return nil }
        if let prev = node.prev {
            nodes[prev]?.next = node.next
        } else {
            head = node.next
        }
        if let next = node.next {
            nodes[next]?.prev = node.prev
        } else {
            tail = node.prev
        }
        return node.value
    }

    internal mutating func popFirst() -> (UInt64, Value)? {
        guard let h = head, let val = remove(tick: h) else { return nil }
        return (h, val)
    }

    internal func firstValue(where predicate: (Value) -> Bool) -> Value? {
        var cur = head
        while let t = cur, let node = nodes[t] {
            if predicate(node.value) {
                return node.value
            }
            cur = node.next
        }
        return nil
    }

    internal mutating func trim() {
        if nodes.capacity > max(8, 2 * nodes.count) {
            nodes = Dictionary(uniqueKeysWithValues: nodes.map { ($0.key, $0.value) })
        }
    }

    internal func allValues() -> [Value] {
        var out: [Value] = []
        out.reserveCapacity(nodes.count)
        var cur = head
        while let t = cur, let node = nodes[t] {
            out.append(node.value)
            cur = node.next
        }
        return out
    }

    internal func allEntries() -> [(UInt64, Value)] {
        var out: [(UInt64, Value)] = []
        out.reserveCapacity(nodes.count)
        var cur = head
        while let t = cur, let node = nodes[t] {
            out.append((node.tick, node.value))
            cur = node.next
        }
        return out
    }
}


// MARK: - MathCache

internal enum MathCacheEntry: Sendable {
    case pending
    case failed
    case ready(RenderedMath)
}

internal struct MathCachedItem: Sendable {
    internal var entry: MathCacheEntry
    /// The UI thread's `commitGeneration()` when a view last drew it.
    internal var used: UInt64
    /// Its place in `MathCache.order`.
    internal var tick: UInt64
}

/// A render the worker queue had no room for, sent when it has.
internal struct MathWaitingJob: Sendable, Equatable {
    internal var key: MathKey
    internal var emPt: Float
    internal var ink: Color
    internal var scale: Float
}

/// Bounded LRU bitmap cache for display & inline math (`cache.rs`).
internal struct MathCache: Sendable {
    internal var entries: [MathKey: MathCachedItem] = [:]
    private var order = OrderedTickMap<MathKey>()
    private var tick: UInt64 = 0
    internal var renderedSrcs: [TextUTF8Key: Int] = [:]
    private var lease = MemoryLease.empty(gauge: MathCacheLimits.gauge)
    internal var gaugeBytes: Int { Int(lease.bytes) }

    private mutating func syncGauge() {
        if !isKnownUniquelyReferenced(&lease) {
            lease = MemoryLease.empty(gauge: MathCacheLimits.gauge)
        }
        lease.set(Int64(totalBytes))
    }
    internal var totalBytes: Int = 0
    /// The latest commit a view drew math in.
    internal var commit: UInt64 = 0
    internal var finished = MathFinished()
    internal var waiting = MathDeque<MathWaitingJob>()

    internal init() {}

    /// A Swift String lookup shares the request's UTF-8 storage. Only hits
    /// with an available bitmap move to the back of the LRU.
    internal mutating func hit(_ key: MathKey, commit: UInt64) -> MathStatus? {
        guard let index = entries.index(forKey: key) else { return nil }
        entries.values[index].used = commit
        switch entries.values[index].entry {
        case .ready(let value):
            touch(key)
            return .ready(value)
        case .pending: return .pending
        case .failed: return .failed
        }
    }

    /// Marks `key` most recently used.
    internal mutating func touch(_ key: MathKey) {
        guard var c = entries[key] else { return }
        tick &+= 1
        let k = order.remove(tick: c.tick) ?? key
        c.tick = tick
        order.append(tick: tick, value: k)
        entries[key] = c
    }

    internal mutating func removeEntry(_ key: MathKey) {
        if takeEntry(key) != nil { syncGauge() }
    }

    private mutating func takeEntry(_ key: MathKey) -> RenderedMath? {
        guard let c = entries.removeValue(forKey: key) else { return nil }
        _ = order.remove(tick: c.tick)
        if case .ready(let r) = c.entry {
            totalBytes = max(0, totalBytes - r.byteLen)
            if let count = renderedSrcs[key.source] {
                if count <= 1 {
                    renderedSrcs.removeValue(forKey: key.source)
                } else {
                    renderedSrcs[key.source] = count - 1
                }
            }
            return r
        }
        return nil
    }

    private func evictable(_ key: MathKey) -> Bool {
        guard let c = entries[key] else { return false }
        if case .pending = c.entry { return false }
        let (sum, overflow) = c.used.addingReportingOverflow(MathCacheLimits.keepCommits)
        let keptUntil = overflow ? UInt64.max : sum
        return keptUntil < commit
    }

    internal mutating func insert(_ key: MathKey, entry: MathCacheEntry) {
        _ = insertReturningEvicted(key, entry: entry)
    }

    /// Return the displaced textures so callers can drop their final
    /// references after releasing the process cache lock.
    internal mutating func insertReturningEvicted(_ key: MathKey, entry: MathCacheEntry) -> [RenderedMath] {
        let used = commit
        var evicted: [RenderedMath] = []
        if let previous = takeEntry(key) { evicted.append(previous) }
        if case .ready(let r) = entry {
            let (sum, ov) = totalBytes.addingReportingOverflow(r.byteLen)
            totalBytes = ov ? Int.max : sum
            renderedSrcs[key.source, default: 0] += 1
        }
        tick &+= 1
        order.append(tick: tick, value: key)
        entries[key] = MathCachedItem(entry: entry, used: used, tick: tick)
        while entries.count > MathCacheLimits.maxCacheEntries || totalBytes > MathCacheLimits.maxCacheBytes {
            guard let oldest = order.firstValue(where: { $0 != key && evictable($0) }) else { break }
            if let old = takeEntry(oldest) { evicted.append(old) }
        }
        syncGauge()
        return evicted
    }

    /// A new browser URL may recover jobs that failed against the old assets.
    /// Keep valid bitmaps and pending jobs in their current LRU positions.
    @discardableResult
    mutating func clearFailed() -> Bool {
        let failed = entries.compactMap { key, item -> MathKey? in
            if case .failed = item.entry { return key }
            return nil
        }
        for key in failed { removeEntry(key) }
        return !failed.isEmpty
    }

    internal mutating func clearBitmaps() { _ = takeBitmaps() }

    internal mutating func takeBitmaps() -> [RenderedMath] {
        let readyKeys: [MathKey] = entries.compactMap { key, item in
            if case .ready = item.entry { return key }
            return nil
        }
        let dropped = readyKeys.compactMap { takeEntry($0) }
        syncGauge()
        if entries.capacity > max(8, 2 * entries.count) {
            entries = Dictionary(uniqueKeysWithValues: entries.map { ($0.key, $0.value) })
        }
        if renderedSrcs.capacity > max(8, 2 * renderedSrcs.count) {
            renderedSrcs = Dictionary(uniqueKeysWithValues: renderedSrcs.map { ($0.key, $0.value) })
        }
        order.trim()
        return dropped
    }

    internal func lruKeys() -> [MathKey] {
        order.allValues()
    }
}

// MARK: - MathFinished

/// The finish count each source last finished at, bounded in sources and bytes, the oldest
/// finish dropped first (`cache.rs::Finished`).
internal struct MathFinished: Sendable {
    private var bySrc: [TextUTF8Key: UInt64] = [:]
    private var order = OrderedTickMap<String>()
    private var count: UInt64 = 0
    /// The newest count dropped: a source no longer listed reads as it, so a row that waited on
    /// a finish since dropped still sees its count move.
    private var floor: UInt64 = 0
    internal private(set) var bytes: Int = 0
    private let maxEntries: Int
    private let maxBytes: Int

    internal init(
        maxEntries: Int = MathCacheLimits.maxFinished,
        maxBytes: Int = MathCacheLimits.maxFinishedBytes
    ) {
        self.maxEntries = maxEntries
        self.maxBytes = maxBytes
    }

    internal var len: Int { bySrc.count }

    /// The count `src` last finished at, or the floor when it isn't listed.
    internal func get(_ src: String) -> UInt64 {
        bySrc[TextUTF8Key(src)] ?? floor
    }

    /// `src` finished: it gets the next count, and the oldest go past the bounds.
    internal mutating func record(_ src: String) {
        count &+= 1
        let n = count
        if let old = bySrc.updateValue(n, forKey: TextUTF8Key(src)) {
            _ = order.remove(tick: old)
        } else {
            bytes += src.utf8.count + MathCacheLimits.finishedOverhead
        }
        order.append(tick: n, value: src)
        while order.count > 1 && (bySrc.count > maxEntries || bytes > maxBytes) {
            guard let (at, oldest) = order.popFirst() else { break }
            dropSrc(at: at, src: oldest)
        }
    }

    /// Keeps only the sources `keep` says to.
    internal mutating func retain(_ keep: (String) -> Bool) {
        let gone = order.allEntries().filter { !keep($0.1) }
        for (at, src) in gone {
            _ = order.remove(tick: at)
            dropSrc(at: at, src: src)
        }
    }

    private mutating func dropSrc(at: UInt64, src: String) {
        bySrc.removeValue(forKey: TextUTF8Key(src))
        bytes = max(0, bytes - (src.utf8.count + MathCacheLimits.finishedOverhead))
        floor = max(floor, at)
    }

    /// Brings each waiting source's count up to date; true when any moved.
    internal func advance(_ waiting: inout [(String, UInt64)]) -> Bool {
        var moved = false
        for i in waiting.indices {
            let now = get(waiting[i].0)
            if now != waiting[i].1 {
                waiting[i].1 = now
                moved = true
            }
        }
        return moved
    }
}

// MARK: - MathRows

/// The rows `KitMath.collect` built, the least recently built or waiting dropped first (`cache.rs::Rows`).
internal struct MathRows: Sendable {
    private struct Row: Sendable {
        var waiting: [(String, UInt64)]
        var version: UInt64
        var tick: UInt64
    }

    private typealias RowKey = (runtime: UInt64, key: TextUTF8Key)
    private var rows: [UInt64: [TextUTF8Key: Row]] = [:]
    private var count = 0
    private var order = OrderedTickMap<RowKey>()
    private var tick: UInt64 = 0
    private let max: Int

    internal init(limit: Int = MathCacheLimits.maxRows) {
        self.max = Swift.max(limit, 1)
    }

    internal var len: Int { count }
    internal var runtimeBuckets: Int { rows.count }

    internal func contains(_ key: String, runtimeID: UInt64 = 0) -> Bool {
        rows[runtimeID]?[TextUTF8Key(key)] != nil
    }

    /// Build this row in its own window, evicting across runtime buckets
    /// only when the overall bound is reached.
    internal mutating func setWaiting(
        _ key: String, _ waiting: [(String, UInt64)], runtimeID: UInt64 = 0
    ) {
        let lookup = TextUTF8Key(key)
        tick &+= 1
        if var row = rows[runtimeID]?[lookup] {
            row.waiting = waiting
            moveTo(&row, tick: tick)
            rows[runtimeID]?[lookup] = row
            return
        }
        while count >= max {
            guard let (_, oldest) = order.popFirst() else { break }
            if rows[oldest.runtime]?.removeValue(forKey: oldest.key) != nil { count -= 1 }
            if rows[oldest.runtime]?.isEmpty == true { rows.removeValue(forKey: oldest.runtime) }
        }
        order.append(tick: tick, value: (runtimeID, lookup))
        rows[runtimeID, default: [:]][lookup] = Row(waiting: waiting, version: 0, tick: tick)
        count += 1
    }

    /// A waiting row stays live while its host memo checks its version.
    internal mutating func version(
        _ key: String, runtimeID: UInt64 = 0,
        advance: (inout [(String, UInt64)]) -> Bool
    ) -> UInt64 {
        let lookup = TextUTF8Key(key)
        guard var row = rows[runtimeID]?[lookup] else { return 0 }
        guard !row.waiting.isEmpty else { return row.version }
        tick &+= 1
        moveTo(&row, tick: tick)
        if advance(&row.waiting) { row.version &+= 1 }
        rows[runtimeID]?[lookup] = row
        return row.version
    }

    private mutating func moveTo(_ row: inout Row, tick newTick: UInt64) {
        if let k = order.remove(tick: row.tick) { order.append(tick: newTick, value: k) }
        row.tick = newTick
    }
}
