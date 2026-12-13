import Foundation
import RunePerf
#if os(Android)
import Android
#endif

/// A reusable cache slot and a generation allocated across every cache in this process.
public struct DynamicIconID: Hashable, Sendable {
    public let slot: UInt32
    public let generation: UInt64

    fileprivate init(slot: UInt32, generation: UInt64) {
        self.slot = slot
        self.generation = generation
    }
}

public typealias DynamicIconId = DynamicIconID

public struct DynamicIconLimits: Equatable, Sendable {
    public static let defaultMaxEntries = 512
    public static let defaultMaxBytes = 4 * 1024 * 1024
    public static let defaultShrinkMinCapacity = 32
    public static let `default` = DynamicIconLimits()

    public var maxEntries: Int
    public var maxBytes: Int
    public var shrinkMinCapacity: Int

    public init(maxEntries: Int = defaultMaxEntries, maxBytes: Int = defaultMaxBytes,
                shrinkMinCapacity: Int = defaultShrinkMinCapacity) {
        self.maxEntries = max(0, maxEntries)
        self.maxBytes = max(0, maxBytes)
        self.shrinkMinCapacity = max(0, shrinkMinCapacity)
    }

    fileprivate var normalized: Self {
        Self(maxEntries: maxEntries, maxBytes: maxBytes, shrinkMinCapacity: shrinkMinCapacity)
    }
}

public enum DynamicIconError: Error, Equatable, Sendable, CustomStringConvertible {
    case invalidSVG(SVGDiagnostic)
    case exceedsByteBudget(bytes: Int, maxBytes: Int)
    case zeroCapacity

    public var description: String {
        switch self {
        case .invalidSVG(let diagnostic): return "Invalid icon SVG. \(diagnostic)"
        case .exceedsByteBudget(let bytes, let limit):
            return "The icon needs \(bytes) bytes and the cache budget is \(limit) bytes."
        case .zeroCapacity: return "The dynamic icon cache has zero capacity."
        }
    }
}

/// A bounded set of owned SVG icons. Slots are stable while occupied, even when the
/// backing buffers shrink. A doubly linked list keeps recency updates and eviction O(1).
public final class DynamicIconCache: @unchecked Sendable {
    private final class Entry {
        let id: DynamicIconID
        let icon: OwnedIcon
        let bytes: Int
        var previous: Int?
        var next: Int?

        init(slot: Int, icon: OwnedIcon) {
            self.id = DynamicIconID(slot: UInt32(slot), generation: DynamicIconCache.generations.next())
            self.icon = icon
            self.bytes = icon.approxBytes
        }
    }

    private static let generations = IconGeneration()
    private let lease = MemoryLease.empty(gauge: TextMemory.dynamicIcons)
    private var bucketCapacity = 0
    private let lock = NSLock()
    private var budget: DynamicIconLimits
    private var slots: [Entry?] = []
    private var free: [Int] = []
    private var byContent: [UInt64: [Int]] = [:]
    private var head: Int?
    private var tail: Int?
    private var retainedBytes = 0
    private var evicted: UInt64 = 0
    private let onEvict: (@Sendable (UInt64) -> Void)?

    public convenience init(limits: DynamicIconLimits = .default) {
        self.init(limits: limits, onEvict: nil)
    }

    init(limits: DynamicIconLimits, onEvict: (@Sendable (UInt64) -> Void)?) {
        self.budget = limits.normalized
        self.onEvict = onEvict
    }

    public var limits: DynamicIconLimits { lock.withLock { budget } }
    public var count: Int { lock.withLock { slots.count - free.count } }
    public var isEmpty: Bool { count == 0 }
    public var len: Int { count }
    var gaugeBytes: Int { Int(lease.bytes) }

    private func syncGauge() {
        // Keep accounting O(1) even during large registration bursts.
        let slotStorage = slots.capacity * MemoryLayout<Entry?>.stride
        let links = (free.capacity + bucketCapacity) * MemoryLayout<Int>.stride
        let table = byContent.capacity * MemoryLayout<(UInt64, [Int])>.stride
        let entries = (slots.count - free.count) * MemoryLayout<(DynamicIconID, OwnedIcon, Int, Int?, Int?)>.stride
        lease.set(Int64(retainedBytes + slotStorage + links + table + entries))
    }
    public var bytes: Int { lock.withLock { retainedBytes } }
    public var evictions: UInt64 { lock.withLock { evicted } }
    public var slotCapacity: Int { lock.withLock { slots.capacity } }

    /// Reject a bad document before evicting any existing icon.
    public func registerSVG(
        _ name: String, _ raw: String, limits: SVGLimits = .defaultIcon
    ) throws -> DynamicIconID {
        do {
            return try registerOwned(OwnedIcon.fromRestrictedSVG(name, raw, limits: limits))
        } catch let error as SVGDiagnostic {
            throw DynamicIconError.invalidSVG(error)
        }
    }

    public func registerParts(_ name: String, view: Float, body: String) throws -> DynamicIconID {
        try registerOwned(OwnedIcon(name: name, view: view, body: body))
    }

    public func registerOwned(_ icon: OwnedIcon) throws -> DynamicIconID {
        var removed: [UInt64] = []
        let result: DynamicIconID = try lock.withLock {
            guard budget.maxEntries > 0 else { throw DynamicIconError.zeroCapacity }
            let cost = icon.approxBytes
            guard cost <= budget.maxBytes else {
                throw DynamicIconError.exceedsByteBudget(bytes: cost, maxBytes: budget.maxBytes)
            }
            if let bucket = byContent[icon.contentHash] {
                for index in bucket {
                    if let entry = slots[index], entry.icon.sameContent(icon) {
                        touch(index, entry)
                        return entry.id
                    }
                }
            }
            makeRoom(entries: budget.maxEntries - 1, bytes: budget.maxBytes - cost, removed: &removed)
            let index: Int
            if let unused = free.popLast() {
                index = unused
            } else {
                index = slots.count
                slots.append(nil)
            }
            let entry = Entry(slot: index, icon: icon)
            slots[index] = entry
            retainedBytes += cost
            let oldCapacity = byContent[icon.contentHash]?.capacity ?? 0
            byContent[icon.contentHash, default: []].append(index)
            bucketCapacity += (byContent[icon.contentHash]?.capacity ?? 0) - oldCapacity
            pushFront(index, entry)
            syncGauge()
            return entry.id
        }
        notify(removed)
        return result
    }

    public func get(_ id: DynamicIconID) -> OwnedIcon? {
        lock.withLock {
            guard let entry = lookup(id) else { return nil }
            touch(Int(id.slot), entry)
            return entry.icon
        }
    }

    public func peek(_ id: DynamicIconID) -> OwnedIcon? {
        lock.withLock { lookup(id)?.icon }
    }

    public func contains(_ id: DynamicIconID) -> Bool {
        lock.withLock { lookup(id) != nil }
    }

    @discardableResult public func remove(_ id: DynamicIconID) -> OwnedIcon? {
        let icon: OwnedIcon? = lock.withLock {
            guard let entry = lookup(id) else { return nil }
            let icon = removeEntry(Int(id.slot), entry)
            syncGauge()
            return icon
        }
        if let icon { onEvict?(icon.id) }
        return icon
    }

    /// The predicate may consult this cache. A concurrent replacement never inherits a
    /// removal decision made for the previous generation in its slot.
    public func retain(_ keep: (DynamicIconID, OwnedIcon) throws -> Bool) rethrows {
        let snapshot = lock.withLock { slots.compactMap { $0 } }
        for entry in snapshot where try !keep(entry.id, entry.icon) {
            remove(entry.id)
        }
        trim()
    }

    public func setLimits(_ limits: DynamicIconLimits) {
        var removed: [UInt64] = []
        lock.withLock {
            budget = limits.normalized
            makeRoom(entries: budget.maxEntries, bytes: budget.maxBytes, removed: &removed)
            compact()
        }
        notify(removed)
    }

    public func clear() {
        let removed: [UInt64] = lock.withLock {
            let ids = onEvict == nil ? [] : slots.compactMap { $0?.icon.id }
            slots.removeAll(keepingCapacity: true)
            free.removeAll(keepingCapacity: true)
            byContent.removeAll(keepingCapacity: true)
            bucketCapacity = 0
            head = nil
            tail = nil
            retainedBytes = 0
            compact()
            return ids
        }
        notify(removed)
    }

    public func trim() {
        lock.withLock { compact() }
    }

    private func notify(_ ids: [UInt64]) {
        guard let onEvict else { return }
        for id in ids { onEvict(id) }
    }

    private func lookup(_ id: DynamicIconID) -> Entry? {
        guard let index = Int(exactly: id.slot), slots.indices.contains(index),
              let entry = slots[index], entry.id == id else { return nil }
        return entry
    }

    private func unlink(_ entry: Entry) {
        if let previous = entry.previous { slots[previous]?.next = entry.next }
        else { head = entry.next }
        if let next = entry.next { slots[next]?.previous = entry.previous }
        else { tail = entry.previous }
        entry.previous = nil
        entry.next = nil
    }

    private func pushFront(_ index: Int, _ entry: Entry) {
        entry.next = head
        if let head { slots[head]?.previous = index }
        else { tail = index }
        head = index
    }

    private func touch(_ index: Int, _ entry: Entry) {
        guard index != head else { return }
        unlink(entry)
        pushFront(index, entry)
    }

    private func makeRoom(entries: Int, bytes: Int, removed: inout [UInt64]) {
        while slots.count - free.count > entries || retainedBytes > bytes {
            guard let index = tail, let entry = slots[index] else { break }
            let icon = removeEntry(index, entry)
            if evicted < .max { evicted += 1 }
            if onEvict != nil { removed.append(icon.id) }
        }
    }

    private func removeEntry(_ index: Int, _ entry: Entry) -> OwnedIcon {
        unlink(entry)
        slots[index] = nil
        free.append(index)
        retainedBytes -= entry.bytes
        let hash = entry.icon.contentHash
        let oldCapacity = byContent[hash]?.capacity ?? 0
        byContent[hash]?.removeAll { $0 == index }
        if byContent[hash]?.isEmpty == true { byContent.removeValue(forKey: hash) }
        bucketCapacity += (byContent[hash]?.capacity ?? 0) - oldCapacity
        return entry.icon
    }

    /// Trim only the vacant suffix. Relocating a live slot would invalidate a public ID.
    private func compact() {
        let before = slots.count
        while !slots.isEmpty && slots[slots.count - 1] == nil { slots.removeLast() }
        if before > slots.count {
            free.removeAll(keepingCapacity: true)
            for index in slots.indices.reversed() where slots[index] == nil { free.append(index) }
        }
        func shrink<T>(_ array: inout [T]) {
            let target = max(budget.shrinkMinCapacity, array.count * 2)
            if array.capacity > target {
                var next: [T] = []
                next.reserveCapacity(target)
                next.append(contentsOf: array)
                array = next
            }
        }
        shrink(&slots)
        shrink(&free)
        let target = max(budget.shrinkMinCapacity, byContent.count * 2)
        if byContent.capacity > target {
            var next = [UInt64: [Int]](minimumCapacity: target)
            for (hash, bucket) in byContent { next[hash] = bucket }
            byContent = next
        }
        syncGauge()
    }
}
