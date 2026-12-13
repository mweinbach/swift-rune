import RuneHighlights

/// A small per-editor working set ordered from least to most recently used. The newest
/// session can exceed the soft limit on its own. Use evictOverBudget for a hard cap.
public struct SyntaxSessionPool<Key: Equatable>: Sequence {
    public typealias Element = (key: Key, session: SyntaxSession)
    public static var defaultMaxSessions: Int { 8 }
    public static var defaultMaxBytes: Int {
        #if os(WASI) && RUNE_BROWSER_ASSETS
        3 << 20
        #else
        16 << 20
        #endif
    }
    public let maxSessions: Int
    public let maxBytes: Int
    private var entries: [Element] = []

    public init(maxSessions: Int = 8, maxBytes: Int = SyntaxSessionPool<Key>.defaultMaxBytes) {
        self.maxSessions = Swift.max(1, maxSessions)
        self.maxBytes = Swift.max(0, maxBytes)
    }

    public var count: Int { entries.count }
    public var isEmpty: Bool { entries.isEmpty }
    public var capacity: Int { entries.capacity }
    public var totalBytes: Int { entries.reduce(0) { $0 + $1.session.memoryBytes } }
    public var oldestKey: Key? { entries.first?.key }
    public var keys: [Key] { entries.map(\.key) }
    public func makeIterator() -> IndexingIterator<[Element]> { entries.makeIterator() }
    public func contains(_ key: Key) -> Bool { entries.contains { $0.key == key } }
    public func peek(_ key: Key) -> SyntaxSession? { entries.first { $0.key == key }?.session }

    @discardableResult
    public mutating func open(
        _ key: Key, language: String?, source: String, config: SessionConfig = .init()
    ) -> SyntaxSession {
        let session: SyntaxSession
        if let active = promote(key) {
            session = active
            active.setConfig(config)
            active.resetWithLang(language, source)
        } else {
            #if os(WASI) && RUNE_BROWSER_ASSETS
            for entry in entries { entry.session.freezeIfReady() }
            #endif
            session = SyntaxSession(language: language, source: source, config: config)
            evict(incoming: session.memoryBytes) { _ in }
            entries.append((key, session))
        }
        enforceBudget()
        return session
    }

    public mutating func takeSession(_ key: Key) -> SyntaxSession? { remove(key) }

    /// Ownership handoff from a worker. Replacements are reported before pressure evictions.
    @discardableResult
    public mutating func putSession(
        _ key: Key, _ session: SyntaxSession, evicted: inout [Element]
    ) -> Int {
        let before = evicted.count
        if let index = entries.firstIndex(where: { $0.key == key }) {
            evicted.append(entries.remove(at: index))
        }
        evict(incoming: session.memoryBytes) { evicted.append($0) }
        entries.append((key, session))
        drainEvicted(&evicted)
        return evicted.count - before
    }

    public mutating func getMut(_ key: Key) -> SyntaxSession? {
        guard let active = promote(key) else { return nil }
        enforceBudget()
        return active
    }

    @discardableResult
    public mutating func withSession<Result>(
        _ key: Key, _ body: (SyntaxSession) throws -> Result
    ) rethrows -> Result? {
        guard let active = promote(key) else { return nil }
        defer { enforceBudget() }
        return try body(active)
    }

    @discardableResult
    public mutating func withSessionInto<Result>(
        _ key: Key, evicted: inout [Element], _ body: (SyntaxSession) throws -> Result
    ) rethrows -> Result? {
        guard let active = promote(key) else { return nil }
        defer { drainEvicted(&evicted) }
        return try body(active)
    }

    @discardableResult
    public mutating func remove(_ key: Key) -> SyntaxSession? {
        guard let index = entries.firstIndex(where: { $0.key == key }) else { return nil }
        return entries.remove(at: index).session
    }

    @discardableResult
    public mutating func removeMatchingInto(
        _ predicate: (Key) -> Bool, evicted: inout [Element]
    ) -> Int {
        let before = evicted.count
        entries.removeAll { pair in
            guard predicate(pair.key) else { return false }
            evicted.append(pair)
            return true
        }
        return evicted.count - before
    }

    @discardableResult
    public mutating func enforceBudget() -> Int { evict { _ in } }
    @discardableResult
    public mutating func drainEvicted(_ evicted: inout [Element]) -> Int { evict { evicted.append($0) } }
    @discardableResult
    public mutating func evictOverBudget() -> Int { evict(hard: true) { _ in } }
    @discardableResult
    public mutating func evictOverBudgetInto(_ evicted: inout [Element]) -> Int {
        evict(hard: true) { evicted.append($0) }
    }
    @discardableResult
    public mutating func evictOldest() -> Key? { popOldest()?.key }
    public mutating func popOldest() -> Element? { entries.isEmpty ? nil : entries.removeFirst() }
    public mutating func clear() { entries = [] }
    @discardableResult
    public mutating func clearInto(_ evicted: inout [Element]) -> Int {
        let removed = entries.count
        evicted.append(contentsOf: entries)
        clear()
        return removed
    }

    public mutating func trimUnused() {
        for (index, entry) in entries.enumerated() {
            let session = entry.session
            if index < entries.count - 1, session.freezeIfReady() { continue }
            session.shrinkScratch()
            session.compactIfBloated()
        }
        compactCapacity()
    }

    public mutating func compactCapacity() {
        let target = Swift.min(count * 2, maxSessions)
        if entries.isEmpty { entries = []; return }
        guard entries.capacity > target + 4 else { return }
        var compact: [Element] = []
        compact.reserveCapacity(target)
        compact.append(contentsOf: entries)
        entries = compact
    }

    private mutating func promote(_ key: Key) -> SyntaxSession? {
        guard let index = entries.firstIndex(where: { $0.key == key }) else { return nil }
        if index != count - 1 {
            let active = entries.remove(at: index)
            entries.append(active)
        }
        return entries.last?.session
    }

    @discardableResult
    private mutating func evict(
        incoming: Int? = nil, hard: Bool = false, _ onEviction: (Element) -> Void
    ) -> Int {
        let allowed = maxSessions - (incoming == nil ? 0 : 1)
        let keep = incoming == nil ? 1 : 0
        var bytes = totalBytes
        var removed = 0
        while removed < entries.count {
            let remaining = entries.count - removed
            if remaining <= allowed && (remaining <= keep || bytes <= maxBytes - (incoming ?? 0)) { break }
            let entry = entries[removed]
            bytes = Swift.max(0, bytes - entry.session.memoryBytes)
            onEviction(entry)
            removed += 1
        }
        entries.removeFirst(removed)
        if incoming == nil, entries.count == 1, bytes > maxBytes {
            let session = entries[0].session
            session.compactIfBloated()
            if hard, session.memoryBytes > maxBytes {
                onEviction(entries.removeLast())
                removed += 1
            }
        }
        if removed > 0 && incoming == nil { compactCapacity() }
        return removed
    }
}

extension SyntaxSessionPool: Sendable where Key: Sendable {}
