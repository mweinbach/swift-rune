import Foundation

/// A stable signal identity detached from its value. Recording a token never
/// retains the cell. After the last owner dies, old recordings are stale even
/// if the same storage slot has already been allocated to a new value.
public struct TrackedToken: Hashable, Sendable {
    public let id: UInt64
    internal let key: UInt64

    public var version: UInt64 { TrackedIDGenerator.version(key: key) }
    public func record() { TrackedRecorder.record(id: id, version: version) }
}

/// Selectors are window-local. A read list may cross threads, but validating
/// it elsewhere must not run a view closure on the wrong thread.
internal enum DependencyCheck { case holds, missed, needsPull }

internal protocol SelectorPull: AnyObject {
    func checkInline(_ version: UInt64, epoch: UInt64) -> DependencyCheck
    var validationEpoch: UInt64 { get }
    func validatedRevision() -> UInt64?
    func invalidate()
}

internal final class SelectorReference: @unchecked Sendable {
    private weak var selector: (any SelectorPull)?
    private let execution = TrackedRecorder.execution
    init(_ selector: any SelectorPull) { self.selector = selector }
    var target: (any SelectorPull)? { execution == TrackedRecorder.execution ? selector : nil }
}

/// Logical identities are monotonic even when storage slots are recycled.
/// The owning slab serializes allocations under its lock.
internal struct TrackedIDCounter {
    private(set) var next: UInt64

    mutating func allocate() -> UInt64? {
        guard next != .max else { return nil }
        defer { next += 1 }
        return next
    }
}

private final class VersionSlab: @unchecked Sendable {
    struct Slot {
        var generation: UInt32 = 1
        var version: UInt64 = 0
        var selector: SelectorReference?
    }
    let lock = NSLock()
    private var ids = TrackedIDCounter(next: 1)
    var locations: [UInt64: UInt32] = [:]
    var free: [UInt32] = []
    var slots: [Slot] = []
    var epoch: UInt64 = 1

    func allocate(_ source: SelectorReference?) -> TrackedToken {
        lock.lock()
        defer { lock.unlock() }
        guard let id = ids.allocate() else { preconditionFailure("Tracked identity count exhausted") }
        let index: UInt32
        if let recycled = free.popLast() {
            index = recycled
            slots[Int(index)].generation += 1
            slots[Int(index)].version = 0
            slots[Int(index)].selector = source
        } else {
            guard let next = UInt32(exactly: slots.count) else {
                preconditionFailure("Tracked slot count exhausted")
            }
            index = next
            slots.append(Slot(selector: source))
        }
        locations[id] = index
        return TrackedToken(id: id, key: UInt64(slots[Int(index)].generation) << 32 | UInt64(index))
    }

    func remove(_ id: UInt64) {
        lock.lock()
        defer { lock.unlock() }
        guard let index = locations.removeValue(forKey: id) else { return }
        let i = Int(index)
        slots[i].selector = nil
        slots[i].version = .max
        // Odd generations are live. Retire a slot before its key can repeat.
        slots[i].generation += 1
        if slots[i].generation < UInt32.max - 1 { free.append(index) }
        advance()
    }

    func advance() {
        // Zero disables epoch shortcuts after an overflow.
        if epoch != 0 { epoch &+= 1 }
    }

    func keyVersion(_ key: UInt64) -> UInt64 {
        let i = Int(UInt32(truncatingIfNeeded: key))
        guard slots.indices.contains(i), slots[i].generation == UInt32(key >> 32) else { return .max }
        return slots[i].version
    }

    func item(_ id: UInt64) -> Slot? {
        guard let index = locations[id] else { return nil }
        return slots[Int(index)]
    }
}

internal enum TrackedIDGenerator {
    private static let table = VersionSlab()

    static func allocate(selector: SelectorReference? = nil) -> TrackedToken { table.allocate(selector) }
    static func remove(_ id: UInt64) { table.remove(id) }
    static var epoch: UInt64 { table.lock.withLock { table.epoch } }
    static func invalidate() { table.lock.withLock { table.advance() } }

    /// Keep the high bit clear for live versions, including after rollover.
    static func nextVersion(after current: UInt64) -> UInt64 {
        (current &+ 1) & (UInt64.max >> 1)
    }

    static func setVersion(_ version: UInt64, for id: UInt64) {
        table.lock.withLock {
            if let i = table.locations[id] {
                table.slots[Int(i)].version = version
                table.advance()
            }
        }
    }

    static func version(key: UInt64) -> UInt64 {
        table.lock.withLock { table.keyVersion(key) }
    }

    static func version(for id: UInt64) -> UInt64 {
        guard let item = table.lock.withLock({ table.item(id) }) else { return .max }
        if let source = item.selector { return source.target?.validatedRevision() ?? .max }
        return item.version
    }

    static func isPull(_ id: UInt64) -> Bool {
        table.lock.withLock { table.item(id)?.selector != nil }
    }

    /// Snapshot direct cells at frame close, as in ReadScope. Do not recurse
    /// through a selector here. Its recorded output is the value the caller saw.
    static func snapshot(_ entries: inout [(id: UInt64, version: UInt64)]) {
        guard !entries.isEmpty else { return }
        table.lock.withLock {
            for i in entries.indices {
                let item = table.item(entries[i].id)
                if item?.selector == nil { entries[i].version = item?.version ?? .max }
            }
        }
    }

    /// A single bulk lock for direct cells. Pull edges run in exact first
    /// read order after unlocking, so changing a guard short-circuits branches
    /// which may no longer be valid to evaluate.
    /// Pure validation for the common path. Visit raw signals once under
    /// the slab lock, then walk selectors in recorded order. No memo-entry
    /// copies, temporary dependency arrays or author closures are required.
    static func checkInline<Element>(
        _ reads: [Element], epoch: UInt64, reportKey: String? = nil,
        state: (Element) -> (id: UInt64, version: UInt64)?
    ) -> DependencyCheck {
        if reads.isEmpty { return .holds }
        var hasPull = false
        let failed: (id: UInt64, version: UInt64)? = table.lock.withLock {
            for value in reads {
                guard let read = state(value) else { continue }
                guard read.version != .max, let item = table.item(read.id) else { return read }
                if item.selector != nil { hasPull = true }
                else if read.version != item.version { return read }
            }
            return nil
        }
        if let failed {
            if let reportKey { RuneDiagnosticLog.miss(reportKey, "state \(failed.id) v\(failed.version)") }
            return .missed
        }
        if hasPull {
            for value in reads {
                guard let read = state(value) else { continue }
                guard let item = table.lock.withLock({ table.item(read.id) }) else { return .missed }
                if let source = item.selector {
                    let result = source.target?.checkInline(read.version, epoch: epoch) ?? .missed
                    if result == .missed, let reportKey {
                        RuneDiagnosticLog.miss(reportKey, "selector \(read.id) r\(read.version)")
                    }
                    if result != .holds { return result }
                }
            }
        }
        return .holds
    }

    /// Resolve all direct versions under one lock. A selector can invoke
    /// the application recursively, so retain only its weak handle here
    /// and pull in first-read order after releasing the slab.
    static func firstMiss(in reads: inout MemoDependencyScratch) -> Int? {
        guard reads.count > 0 else { return nil }
        var hasSelectors = false
        let failed: Int? = table.lock.withLock {
            for index in 0..<reads.count {
                let read = reads[index]
                guard read.version != .max, let item = table.item(read.id) else { return index }
                if let selector = item.selector {
                    reads[index].selector = selector
                    hasSelectors = true
                } else if item.version != read.version { return index }
            }
            return nil
        }
        guard failed == nil && hasSelectors else { return failed }
        for index in 0..<reads.count {
            let read = reads[index]
            if let source = read.selector, source.target?.validatedRevision() != read.version { return index }
        }
        return nil
    }

    static func allHold(_ reads: [(id: UInt64, version: UInt64)]) -> Bool {
        if reads.isEmpty { return true }
        var pending: [(SelectorReference, UInt64)] = []
        let direct = table.lock.withLock {
            for read in reads {
                guard read.version != .max, let item = table.item(read.id) else { return false }
                if let source = item.selector { pending.append((source, read.version)) }
                else if item.version != read.version { return false }
            }
            return true
        }
        guard direct else { return false }
        for (source, expected) in pending where source.target?.validatedRevision() != expected { return false }
        return true
    }

    static func verified(_ reads: [(id: UInt64, version: UInt64)], at epoch: UInt64) -> Bool {
        var pending: [SelectorReference] = []
        let stable = table.lock.withLock {
            guard epoch != 0, epoch == table.epoch else { return false }
            for read in reads {
                guard read.version != .max, let item = table.item(read.id) else { return false }
                if let source = item.selector { pending.append(source) }
                else if item.version != read.version { return false }
            }
            return true
        }
        return stable && pending.allSatisfy { $0.target?.validationEpoch == epoch }
    }
}

internal struct OrderedTrackedFrame {
    private(set) var entries: [(id: UInt64, version: UInt64)] = []
    private var indices: [UInt64: Int] = [:]

    mutating func record(_ id: UInt64, _ version: UInt64) {
        if let prior = indices[id] {
            entries[prior].version = version
        } else {
            indices[id] = entries.count
            entries.append((id, version))
        }
    }

    mutating func finish() -> [(id: UInt64, version: UInt64)] {
        TrackedIDGenerator.snapshot(&entries)
        return entries
    }
}
