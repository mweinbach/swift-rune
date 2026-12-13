import Foundation
import Rune
import RunePerf

typealias KitSourceKey = TextUTF8Key

/// A byte-bounded cache. Keep the previous and current commit even above budget, and
/// evict older items by recency to three quarters of the target. Shared caches also
/// remember a live sibling window when another window reuses the same entry.
public final class BudgetCache<Key: Hashable & Sendable, Value: Sendable>: @unchecked Sendable {
    private struct Slot {
        var value: Value
        var bytes: Int
        var gaugeBytes: Int
        var touchedAt: TimeInterval
        var used: UInt64
        var commit: UInt64
        var previousLive: UInt64
    }

    private let lock = NSLock()
    private var map: [Key: Slot] = [:]
    private var currentBytes = 0
    private var payloadBytes = 0
    private let limit: Int
    private let entryLimit: Int
    private let strictLimit: Bool
    private let frameGeneration: @Sendable () -> UInt64
    private let perRuntime: Bool
    private let lease: MemoryLease?
    private var clock: UInt64 = 0
    private var manualGeneration: UInt64?
    private var generation: UInt64 { manualGeneration ?? frameGeneration() }
    private var shared: Bool { !perRuntime && manualGeneration == nil }
    private var exhausted: UInt64 = 0
    private var lastSweep: UInt64 = 0

    public convenience init(limitBytes: Int, gauge: MemoryGauge? = nil) {
        self.init(limitBytes: limitBytes, entryLimit: .max, frameGeneration: Rune.commitGeneration,
                  perRuntime: false, gauge: gauge)
    }

    /// Use in a runtime slot so sibling windows cannot age this cache.
    public static func perRuntime(limitBytes: Int, gauge: MemoryGauge? = nil) -> BudgetCache {
        BudgetCache(limitBytes: limitBytes, entryLimit: .max, frameGeneration: Rune.runtimeCommitGeneration,
                    perRuntime: true, gauge: gauge)
    }

    convenience init(
        limitBytes: Int, entryLimit: Int, frameGeneration: @escaping @Sendable () -> UInt64,
        perRuntime: Bool = false, gauge: MemoryGauge? = nil
    ) {
        self.init(limitBytes: limitBytes, entryLimit: entryLimit, frameGeneration: frameGeneration,
                  perRuntime: perRuntime, gauge: gauge, strictLimit: false)
    }

    init(
        limitBytes: Int, entryLimit: Int, frameGeneration: @escaping @Sendable () -> UInt64,
        perRuntime: Bool = false, gauge: MemoryGauge? = nil, strictLimit: Bool
    ) {
        self.entryLimit = max(1, entryLimit)
        self.strictLimit = strictLimit
        self.frameGeneration = frameGeneration
        self.limit = max(0, limitBytes)
        self.perRuntime = perRuntime
        self.lease = gauge.map { .empty(gauge: $0) }
    }

    /// Selects a manual commit clock for callers managing their own frame lifecycle.
    public func advanceCommit() { lock.withLock { manualGeneration = generation &+ 1 } }
    public var commitGeneration: UInt64 { lock.withLock { generation } }
    public var bytes: Int { lock.withLock { currentBytes } }
    public var count: Int { lock.withLock { map.count } }
    public var capacity: Int { lock.withLock { map.capacity } }
    public var keys: [Key] { lock.withLock { Array(map.keys) } }
    internal var gaugeBytes: Int { Int(lease?.bytes ?? 0) }
    internal var gaugePayloadBytes: Int { lock.withLock { payloadBytes } }
    internal var tableBytes: Int { lock.withLock { tableBytesLocked } }

    /// The dictionary's payload arrays and one byte per occupied or spare
    /// bucket for its hash and occupancy metadata. Shared source leases are
    /// accounted for separately from this storage.
    private var tableBytesLocked: Int {
        let (size, overflow) = map.capacity.multipliedReportingOverflow(by: MemoryLayout<(Key, Slot)>.stride + 1)
        return overflow ? Int.max : size
    }

    #if os(WASI)
    internal static var staleWallAge: TimeInterval { .infinity }
    private static var wallTime: TimeInterval { 0 }
    #else
    #if os(iOS) || os(Android)
    internal static var staleWallAge: TimeInterval { 15 }
    #else
    internal static var staleWallAge: TimeInterval { 60 }
    #endif
    private static var wallTime: TimeInterval { ProcessInfo.processInfo.systemUptime }
    #endif

    public func get(_ key: Key) -> Value? { get(key, atWall: Self.wallTime) }

    internal func get(_ key: Key, atWall wall: TimeInterval) -> Value? {
        lock.withLock {
            guard let index = map.index(forKey: key) else { return nil }
            let now = generation
            clock &+= 1
            let previous = map.values[index].commit
            if shared && previous != now && isLiveCommit(previous) {
                map.values[index].previousLive = previous
            }
            map.values[index].used = clock
            map.values[index].touchedAt = wall
            map.values[index].commit = now
            return map.values[index].value
        }
    }

    public func peek(_ key: Key) -> Value? { lock.withLock { map[key]?.value } }

    @discardableResult
    public func remove(_ key: Key) -> Bool { take(key) != nil }

    /// Transfer array storage to a growing document without forcing a copy.
    func take(_ key: Key) -> Value? {
        lock.withLock {
            guard let old = map.removeValue(forKey: key) else { return nil }
            currentBytes -= old.bytes
            payloadBytes -= old.gaugeBytes
            shrinkSparse()
            syncLease()
            return old.value
        }
    }

    public func usedNow(_ key: Key) -> Bool {
        lock.withLock {
            let now = generation
            return now > 0 && map[key]?.commit == now
        }
    }

    /// Return whether this insertion caused another entry to be evicted.
    @discardableResult
    public func insert(_ key: Key, value: Value, bytes: Int) -> Bool {
        insert(key, value: value, bytes: bytes, gaugeBytes: bytes, atWall: Self.wallTime)
    }

    /// Charge the full entry to the eviction budget, but exclude storage
    /// already tracked by a shared source object from this cache's lease.
    @discardableResult
    internal func insertWithWeights(_ key: Key, value: Value, bytes: Int, gaugeBytes: Int) -> Bool {
        insert(key, value: value, bytes: bytes, gaugeBytes: gaugeBytes, atWall: Self.wallTime)
    }

    @discardableResult
    internal func insert(_ key: Key, value: Value, bytes: Int, atWall wall: TimeInterval) -> Bool {
        insert(key, value: value, bytes: bytes, gaugeBytes: bytes, atWall: wall)
    }

    private func insert(_ key: Key, value: Value, bytes: Int, gaugeBytes: Int, atWall wall: TimeInterval) -> Bool {
        lock.withLock {
            let now = generation
            var removed = false
            if currentBytes > limit / 2 && now >= lastSweep && now - lastSweep >= 64 {
                removed = sweepStale(now, wall: wall)
            }
            clock &+= 1
            var previousLive: UInt64 = 0
            if let old = map[key] {
                currentBytes -= old.bytes
                payloadBytes -= old.gaugeBytes
                if shared {
                    if old.commit != now && isLiveCommit(old.commit) { previousLive = old.commit }
                    else if isLiveCommit(old.previousLive) { previousLive = old.previousLive }
                }
            }
            let cost = min(max(0, bytes), Int.max - currentBytes)
            let payload = min(max(0, gaugeBytes), Int.max - payloadBytes)
            map[key] = Slot(value: value, bytes: cost, gaugeBytes: payload, touchedAt: wall,
                            used: clock, commit: now, previousLive: previousLive)
            currentBytes += cost
            payloadBytes += payload
            if currentBytes > limit || map.count > entryLimit {
                if strictLimit {
                    removed = evictBounded(now, keeping: key) || removed
                } else if now == 0 || exhausted != now {
                    removed = evict(now) || removed
                }
            }
            syncLease()
            return removed
        }
    }

    /// Keep entries used by a window's most recent commit. Per-runtime and manual clocks
    /// retain only their own latest commit.
    public func rest() {
        lock.withLock { restLocked(generation, shared: shared) }
    }

    public func rest(at generation: UInt64) {
        lock.withLock { restLocked(generation, shared: false) }
    }

    private func restLocked(_ now: UInt64, shared: Bool) {
        lastSweep = now
        exhausted = 0
        map = map.filter { _, slot in
            if shared { return isLiveCommit(slot.commit) || isLiveCommit(slot.previousLive) }
            return now > 0 && slot.commit == now
        }
        currentBytes = map.values.reduce(0) { $0 + $1.bytes }
        payloadBytes = map.values.reduce(0) { $0 + $1.gaugeBytes }
        shrinkSparse(force: true)
        syncLease()
    }

    /// Expire idle entries even when few commits have elapsed. An active
    /// sibling window and the current commit always keep their entries.
    public func trimUnused() { trimUnused(atWall: Self.wallTime) }
    public func trimUnused(at generation: UInt64) {
        lock.withLock { trimLocked(generation, wall: Self.wallTime) }
    }
    internal func trimUnused(atWall wall: TimeInterval) {
        lock.withLock { trimLocked(generation, wall: wall) }
    }

    /// Compact retained payloads without promoting their recency, moving a
    /// window's live commit, or affecting the age of untouched siblings.
    /// Only for values whose entire storage counts towards this lease.
    internal func compactPayloads(
        quietOnly: Bool, atWall wall: TimeInterval? = nil, _ shrink: (inout Value) -> Int
    ) {
        lock.withLock {
            let now = generation
            let time = wall ?? Self.wallTime
            var index = map.startIndex
            while index != map.endIndex {
                let commit = map.values[index].commit
                let quiet = (now >= commit && now - commit >= 64) ||
                    time - map.values[index].touchedAt >= Self.staleWallAge
                if !quietOnly || (now > 0 && commit > 0 && quiet) {
                    let size = max(0, shrink(&map.values[index].value))
                    currentBytes += size - map.values[index].bytes
                    payloadBytes += size - map.values[index].gaugeBytes
                    map.values[index].bytes = size
                    map.values[index].gaugeBytes = size
                }
                map.formIndex(after: &index)
            }
            syncLease()
        }
    }

    private func trimLocked(_ now: UInt64, wall: TimeInterval) {
        if now != 0 { _ = sweepStale(now, wall: wall) }
        shrinkSparse()
        syncLease()
    }

    public func clear() {
        lock.withLock {
            map = [:]
            currentBytes = 0
            payloadBytes = 0
            exhausted = 0
            lastSweep = 0
            syncLease()
        }
    }

    private func syncLease() {
        guard let lease else { return }
        let (total, overflow) = payloadBytes.addingReportingOverflow(tableBytesLocked)
        lease.set(Int64(overflow ? Int.max : total))
    }

    private func sweepStale(_ now: UInt64, wall: TimeInterval) -> Bool {
        lastSweep = now
        let shared = self.shared
        let stale = map.compactMap { key, slot -> Key? in
            guard slot.commit != 0, slot.commit != now else { return nil }
            let oldCommit = slot.commit < now && now - slot.commit > 1024
            guard oldCommit || wall - slot.touchedAt >= Self.staleWallAge else { return nil }
            if shared && (isLiveCommit(slot.commit) || isLiveCommit(slot.previousLive)) { return nil }
            return key
        }
        for key in stale {
            if let old = map.removeValue(forKey: key) {
                currentBytes -= old.bytes
                payloadBytes -= old.gaugeBytes
            }
        }
        if !stale.isEmpty {
            exhausted = 0
            shrinkSparse()
        }
        return !stale.isEmpty
    }

    private func shrinkSparse(force: Bool = false) {
        if map.isEmpty {
            if force || map.capacity > (strictLimit ? 8 : 16) { map = [:] }
            return
        }
        let target = max(strictLimit ? 4 : 8, map.count * 2)
        if map.capacity > target * (force ? 1 : 2) {
            map = Dictionary(uniqueKeysWithValues: map.map { ($0.key, $0.value) })
        }
    }

    /// Verified Markdown streams keep their latest row even if it alone
    /// exceeds the budget. Drop older commits first, then evict live rows
    /// only to enforce the hard count or byte limit.
    private func evictBounded(_ now: UInt64, keeping key: Key) -> Bool {
        let prior = map.count
        let order = map.keys.filter { $0 != key }.sorted { map[$0]!.used < map[$1]!.used }
        for coldOnly in [true, false] {
            let target = coldOnly ? (limit / 4) * 3 : limit
            for candidate in order {
                if map.count <= entryLimit && currentBytes <= target { break }
                guard let slot = map[candidate] else { continue }
                if coldOnly && now > 0 && slot.commit >= now - 1 { continue }
                currentBytes -= slot.bytes
                payloadBytes -= slot.gaugeBytes
                map.removeValue(forKey: candidate)
            }
        }
        shrinkSparse()
        return prior != map.count
    }

    /// A large editor can pin its own visible entry while discarding other
    /// documents, including recent ones, to meet a hard memory target.
    internal func evictLRU(to maxBytes: Int, keeping key: Key) {
        lock.withLock {
            guard currentBytes > maxBytes else { return }
            let candidates = map.keys.filter { $0 != key }.sorted { map[$0]!.used < map[$1]!.used }
            for candidate in candidates {
                guard currentBytes > maxBytes else { break }
                if let old = map.removeValue(forKey: candidate) {
                    currentBytes -= old.bytes
                    payloadBytes -= old.gaugeBytes
                    exhausted = 0
                }
            }
            shrinkSparse()
            syncLease()
        }
    }

    private func evict(_ now: UInt64) -> Bool {
        func keep(_ slot: Slot) -> Bool { now > 0 && slot.commit >= now - 1 }
        let old = map.values.compactMap { keep($0) ? nil : ($0.used, $0.bytes, $0.gaugeBytes) }
            .sorted { $0.0 < $1.0 }
        let target = currentBytes > limit ? (limit / 4) * 3 : currentBytes
        var remaining = map.count
        var cutoff: UInt64?
        for (used, bytes, payload) in old {
            if currentBytes <= target && remaining <= entryLimit { break }
            remaining -= 1
            currentBytes -= bytes
            payloadBytes -= payload
            cutoff = used
        }
        // Once all available candidates have been removed this commit, no subsequent
        // insertion can create an older candidate until the next commit.
        if now > 0 && (currentBytes > target || remaining > entryLimit) { exhausted = now }
        guard let cutoff else { return false }
        map = map.filter { _, slot in keep(slot) || slot.used > cutoff }
        shrinkSparse()
        return true
    }
}
