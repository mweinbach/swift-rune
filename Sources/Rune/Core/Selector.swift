import Foundation

/// Dependency graph diagnostics for checked selector evaluation.
public enum SelectorError: Error, Equatable, CustomStringConvertible {
    case cycle([String])
    case requiresComputation
    case requiresAdHoc

    public var description: String {
        switch self {
        case let .cycle(names): return "Selector cycle " + names.joined(separator: " -> ")
        case .requiresComputation: return "A computed selector is required for read and revalidate"
        case .requiresAdHoc: return "An ad-hoc selector is required for get and getOrCompute"
        }
    }
}

/// A cleanup-friendly weak reference for invalidating an owned selector.
public struct SelectorInvalidator {
    private let reference: SelectorReference
    public let id: UInt64

    internal init(id: UInt64, source: any SelectorPull) {
        self.id = id
        reference = SelectorReference(source)
    }

    public var isAlive: Bool { reference.target != nil }

    @discardableResult
    public func invalidate() -> Bool {
        guard let target = reference.target else { return false }
        target.invalidate()
        return true
    }
}

/// A cached output with a dynamic set of dependencies. A computed selector
/// owns its producer, so an observer can verify it without rebuilding. An
/// ad-hoc selector accepts a producer per call and keeps just the last result.
/// Selectors, like views, are local to their executor.
public final class RuneSelector<Value>: SelectorPull, CustomDebugStringConvertible {
    private struct Entry {
        let key: AnyHashable?
        let value: Value
        let reads: TrackedReads
    }

    private typealias Equal = (Value, Value) throws -> Bool
    private let compute: (() throws -> Value)?
    private let equal: Equal?
    private var signal: TrackedToken?
    private var entry: Entry?
    private var dirty = true
    private var active = false
    internal private(set) var validationEpoch: UInt64 = 0

    public let label: String?
    public private(set) var revision: UInt64 = 0
    public private(set) var evaluations: UInt64 = 0
    public private(set) var validations: UInt64 = 0
    public private(set) var cutoffs: UInt64 = 0

    public init() {
        label = nil
        compute = nil
        equal = nil
    }

    private init(label: String?, _ compute: @escaping () throws -> Value, equal: Equal?) {
        self.label = label
        self.compute = compute
        self.equal = equal
    }

    deinit {
        if let token = signal { TrackedIDGenerator.remove(token.id) }
    }

    public static func computed(_ compute: @escaping () -> Value) -> RuneSelector<Value> where Value: Equatable {
        RuneSelector(label: nil, compute, equal: ==)
    }

    public static func computedNamed(
        _ name: String, _ compute: @escaping () -> Value
    ) -> RuneSelector<Value> where Value: Equatable {
        RuneSelector(label: name, compute, equal: ==)
    }

    public static func computedWithEq(
        _ compute: @escaping () -> Value, eq: @escaping (Value, Value) -> Bool
    ) -> RuneSelector<Value> {
        RuneSelector(label: nil, compute, equal: eq)
    }

    public static func computedAlways(_ compute: @escaping () -> Value) -> RuneSelector<Value> {
        RuneSelector(label: nil, compute, equal: nil)
    }

    /// Error-propagating counterpart for producers with recoverable failures.
    /// Use checkedRead when a producer can throw or a dependency can cycle.
    public static func computedThrowing(
        _ name: String? = nil, _ compute: @escaping () throws -> Value,
        eq: ((Value, Value) throws -> Bool)? = nil
    ) -> RuneSelector<Value> {
        RuneSelector(label: name, compute, equal: eq)
    }

    private var token: TrackedToken {
        if let signal { return signal }
        let created = TrackedIDGenerator.allocate(selector: SelectorReference(self))
        signal = created
        return created
    }

    public var id: UInt64 { token.id }
    public var depCount: Int { active ? 0 : entry?.reads.count ?? 0 }
    public static func ptrEq(_ lhs: RuneSelector<Value>, _ rhs: RuneSelector<Value>) -> Bool { lhs === rhs }
    public func ptrEq(_ other: RuneSelector<Value>) -> Bool { self === other }

    public var debugDescription: String {
        let state = active ? "evaluating" : entry == nil ? "empty" : "cached"
        return "RuneSelector(\(label ?? "unnamed"), revision \(revision), \(state))"
    }

    /// Does not evaluate or subscribe to the result.
    public func peek() -> Value? { active ? nil : entry?.value }
    public func invalidator() -> SelectorInvalidator { SelectorInvalidator(id: id, source: self) }

    public func invalidate() {
        guard signal != nil || compute != nil else { return }
        dirty = true
        validationEpoch = 0
        TrackedIDGenerator.invalidate()
    }

    public func clear() {
        precondition(!active, "Cannot clear a selector while evaluating it")
        let previous = entry
        entry = nil
        invalidate()
        if previous != nil { revision += 1 }
        withExtendedLifetime(previous) {}
    }

    private func enter() throws {
        let key = token.id
        try TrackedRecorder.enterSelector(key, name: label ?? "Selector(\(key))")
        active = true
    }

    private func leave() {
        active = false
        TrackedRecorder.leaveSelector()
    }

    private func stamp(_ reads: TrackedReads, at epoch: UInt64) {
        validationEpoch = !dirty && reads.verified(at: epoch) ? epoch : 0
    }

    /// Check dependencies without evaluating this selector's own producer.
    public func isDirty() -> Bool {
        guard !dirty, let entry, !active else { return true }
        let now = TrackedIDGenerator.epoch
        if now != 0 && validationEpoch == now { return false }
        do { try enter() } catch { return true }
        defer { leave() }
        validations &+= 1
        if entry.reads.changed() { return true }
        stamp(entry.reads, at: now)
        return dirty
    }

    /// Re-evaluation occurs only after a dependency change or an explicit
    /// invalidation. An equal output keeps its identity but always adopts
    /// the newly observed dependencies. Switching a borrowed key is itself
    /// observable even when the two outputs compare equal.
    private func evaluate(
        key: AnyHashable?, producer: () throws -> Value, equals: Equal?
    ) throws -> (value: Value, changed: Bool) {
        let previous = entry
        let now = TrackedIDGenerator.epoch
        if !active, !dirty, let previous, previous.key == key, now != 0, validationEpoch == now {
            return (previous.value, false)
        }
        try enter()
        var candidate: Value?
        defer {
            leave()
            // Deinitializers may read or invalidate this selector.
            withExtendedLifetime(previous) {}
            withExtendedLifetime(candidate) {}
        }
        if !dirty, let previous, previous.key == key {
            validations &+= 1
            if !previous.reads.changed() && !dirty {
                stamp(previous.reads, at: now)
                return (previous.value, false)
            }
        }
        let changedKey = previous.map { $0.key != key } ?? false
        if changedKey { TrackedIDGenerator.invalidate() }
        // A failed borrowed-key computation may have displaced a still-valid
        // key. Restore its invalidation state and preserve invalidations
        // raised by the attempted computation itself.
        let wasDirty = dirty
        dirty = false
        validationEpoch = 0
        let start = TrackedIDGenerator.epoch
        TrackedRecorder.pushEmpty()
        let value: Value
        do {
            value = try producer()
        } catch {
            _ = TrackedRecorder.pop()
            dirty = dirty || wasDirty
            throw error
        }
        candidate = value
        let reads = TrackedReads(entries: TrackedRecorder.pop())
        evaluations &+= 1
        var output = value
        var changed = true
        if let previous, let equals {
            do {
                if try TrackedRecorder.paused({ try equals(previous.value, value) }) {
                    output = previous.value
                    changed = changedKey
                }
            } catch {
                dirty = dirty || wasDirty
                throw error
            }
        }
        entry = Entry(key: key, value: output, reads: reads)
        if changed { revision += 1 } else { cutoffs &+= 1 }
        stamp(reads, at: start)
        return (output, changed)
    }

    private func record() {
        if TrackedRecorder.isRecording {
            TrackedRecorder.record(id: token.id, version: revision)
        }
    }

    internal func checkInline(_ version: UInt64, epoch: UInt64) -> DependencyCheck {
        guard let entry, !active, version == revision else { return .missed }
        let changed: DependencyCheck = compute == nil ? .missed : .needsPull
        if dirty { return changed }
        if epoch != 0 && validationEpoch == epoch { return .holds }
        active = true
        defer { active = false }
        validations &+= 1
        switch entry.reads.checkInline(epoch) {
        case .holds:
            validationEpoch = epoch
            return .holds
        case .missed: return changed
        case .needsPull: return .needsPull
        }
    }

    internal func validatedRevision() -> UInt64? {
        guard entry != nil, !active else { return nil }
        if let compute {
            do { _ = try evaluate(key: nil, producer: compute, equals: equal) }
            catch { return nil }
            return dirty ? nil : revision
        }
        return isDirty() ? nil : revision
    }

    public func checkedRead() throws -> Value {
        guard let compute else { throw SelectorError.requiresComputation }
        let result = try evaluate(key: nil, producer: compute, equals: equal)
        record()
        return result.value
    }

    public func read() -> Value {
        do { return try checkedRead() } catch { preconditionFailure(String(describing: error)) }
    }

    @discardableResult
    public func revalidate() -> Bool {
        guard let compute else { preconditionFailure(SelectorError.requiresComputation.description) }
        do { return try evaluate(key: nil, producer: compute, equals: equal).changed }
        catch { preconditionFailure(String(describing: error)) }
    }

    public func checkedGet<K: Hashable>(
        _ key: K, _ producer: () throws -> Value, eq: ((Value, Value) throws -> Bool)? = nil
    ) throws -> Value {
        guard compute == nil else { throw SelectorError.requiresAdHoc }
        let result = try evaluate(key: AnyHashable(key), producer: producer, equals: eq)
        record()
        return result.value
    }

    public func get(_ compute: () -> Value) -> Value { getOrCompute(0, compute) }

    public func getOrCompute<K: Hashable>(_ key: K, _ compute: () -> Value) -> Value {
        do { return try checkedGet(key, compute) }
        catch { preconditionFailure(String(describing: error)) }
    }

    public func getEq(_ compute: () -> Value) -> Value where Value: Equatable {
        getOrComputeEq(0, compute)
    }

    public func getOrComputeEq<K: Hashable>(_ key: K, _ compute: () -> Value) -> Value where Value: Equatable {
        getOrComputeWithEq(key, compute, eq: ==)
    }

    public func getWithEq(_ compute: () -> Value, eq: @escaping (Value, Value) -> Bool) -> Value {
        getOrComputeWithEq(0, compute, eq: eq)
    }

    public func getOrComputeWithEq<K: Hashable>(
        _ key: K, _ compute: () -> Value, eq: @escaping (Value, Value) -> Bool
    ) -> Value {
        do { return try checkedGet(key, compute, eq: eq) }
        catch { preconditionFailure(String(describing: error)) }
    }
}

#if !canImport(ObjectiveC)
/// On Apple platforms use the portable spelling RuneSelector to avoid
/// shadowing ObjectiveC.Selector in native application code.
public typealias Selector<Value> = RuneSelector<Value>
#endif
