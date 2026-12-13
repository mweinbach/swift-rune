import Foundation

/// A selector needs the validation order of the whole memo, including
/// dependencies observed by deferred rows. The first eight edges occupy
/// temporary stack storage. Larger lists reuse a small per-thread overflow.
internal struct MemoDependencyScratch {
    struct Edge {
        let id: UInt64
        let version: UInt64
        var selector: SelectorReference?
    }
    private static let inlineCount = 8
    private let buffer: UnsafeMutableBufferPointer<Edge>
    private var initialized = 0
    private var overflow: [Edge] = []
    var count: Int { initialized + overflow.count }

    private init(buffer: UnsafeMutableBufferPointer<Edge>) { self.buffer = buffer }

    fileprivate static func withStorage(_ body: (inout Self) -> Bool) -> Bool {
        withUnsafeTemporaryAllocation(of: Edge.self, capacity: inlineCount) { buffer in
            var scratch = Self(buffer: buffer)
            defer {
                buffer.baseAddress?.deinitialize(count: scratch.initialized)
                if !scratch.overflow.isEmpty, scratch.count <= 64, scratch.overflow.capacity <= 64 {
                    scratch.overflow.removeAll(keepingCapacity: true)
                    TrackedRecorder.recycleValidationBuffer(scratch.overflow)
                }
            }
            return body(&scratch)
        }
    }

    fileprivate mutating func append(_ id: UInt64, _ version: UInt64) {
        let edge = Edge(id: id, version: version)
        if initialized < buffer.count {
            buffer.baseAddress!.advanced(by: initialized).initialize(to: edge)
            initialized += 1
        } else {
            if overflow.isEmpty { overflow = TrackedRecorder.takeValidationBuffer() }
            overflow.append(edge)
        }
    }

    subscript(index: Int) -> Edge {
        get { index < initialized ? buffer[index] : overflow[index - initialized] }
        set {
            if index < initialized { buffer[index] = newValue }
            else { overflow[index - initialized] = newValue }
        }
    }
}

/// An element can construct a lazy list while its memo is building. Row
/// dependencies arrive only when a window is mounted, and can be replaced
/// without rebuilding the owner during scrolling. Keep them separate from
/// immediate observations so unmounting a row also releases all of its reads.
internal struct MemoReadSet: Sendable {
    var immediate: [MemoRead] = []
    var deferred: [DeferredMemoReads] = []

    var isEmpty: Bool { immediate.isEmpty && deferred.isEmpty }
    var hasObservations: Bool {
        !immediate.isEmpty || deferred.contains { $0.hasObservations }
    }

    var hasTracked: Bool {
        immediate.contains { if case .tracked = $0 { true } else { false } }
            || deferred.contains { group in group.observedRows.values.contains { $0.hasTracked } }
    }

    mutating func record(_ group: DeferredMemoReads) {
        if !deferred.contains(where: { $0 === group }) { deferred.append(group) }
    }

    mutating func removeAll(keepingCapacity: Bool) {
        immediate.removeAll(keepingCapacity: keepingCapacity)
        deferred.removeAll(keepingCapacity: keepingCapacity)
    }

    /// A reused lazy row does not run its view closure again. Restore only
    /// its clock requests, leaving the dependency set owned by the row.
    func replayWallWakes(into clock: ViewWallClock?) {
        guard let clock, clock.hasRequestedWake else { return }
        for case .wallWake(let deadline) in immediate { clock.request(deadline) }
        for group in deferred { group.replayWallWakes(into: clock) }
    }

    func including(_ tracked: TrackedReads) -> Self {
        guard !tracked.isEmpty else { return self }
        var result = self
        result.immediate.append(contentsOf: tracked.memoReads)
        return result
    }

    /// Used under the cache lock. A layout projection can invoke arbitrary
    /// client code, just like a selector, so defer those evaluations.
    func checkInline(_ geometry: MemoGeometry, epoch: UInt64, reportKey: String? = nil) -> DependencyCheck {
        for read in immediate {
            switch read {
            case .tracked: continue
            case .layoutWith, .windowLayoutWith: return .needsPull
            default:
                if !read.matches(geometry) {
                    if let reportKey { RuneDiagnosticLog.miss(reportKey, read.missReason) }
                    return .missed
                }
            }
        }
        let result = TrackedIDGenerator.checkInline(immediate, epoch: epoch, reportKey: reportKey) {
            if case .tracked(let id, let version) = $0 { return (id, version) }
            return nil
        }
        guard result == .holds else { return result }
        for group in deferred {
            for child in group.observedRows.values {
                let next = child.checkInline(geometry, epoch: epoch, reportKey: reportKey)
                if next != .holds { return next }
            }
        }
        return .holds
    }

    func holds(against geometry: MemoGeometry?, settling: Bool = false) -> Bool {
        holds(against: geometry, settling: settling, reportKey: nil)
    }

    // Keep reporting on the validation path itself. Re-evaluating selectors
    // to determine why a memo missed could run user code a second time.
    func holds(against geometry: MemoGeometry?, settling: Bool = false, reportKey: String?) -> Bool {
        guard !isEmpty else { return true }
        return MemoDependencyScratch.withStorage { states in
            guard collect(against: geometry, settling: settling, states: &states, reportKey: reportKey) else { return false }
            guard let index = TrackedIDGenerator.firstMiss(in: &states) else { return true }
            if let reportKey {
                let read = states[index]
                let reason = read.selector == nil ? "state \(read.id) v\(read.version)" : "selector \(read.id) r\(read.version)"
                RuneDiagnosticLog.miss(reportKey, reason)
            }
            return false
        }
    }

    private func collect(
        against geometry: MemoGeometry?, settling: Bool, states: inout MemoDependencyScratch, reportKey: String?
    ) -> Bool {
        for read in immediate {
            // A layout settle cannot affect window metrics. The stage can
            // also legitimately have different dimensions from the host.
            if settling, read.readsWindowMetrics { continue }
            if settling, case .wallWake = read { continue }
            if case .tracked(let id, let version) = read {
                states.append(id, version)
            } else if let geometry, !read.matches(geometry) {
                if let reportKey { RuneDiagnosticLog.miss(reportKey, read.missReason) }
                return false
            }
        }
        for group in deferred {
            for child in group.observedRows.values {
                if !child.collect(against: geometry, settling: settling, states: &states, reportKey: reportKey) { return false }
            }
        }
        return true
    }

    func observes(_ id: UInt64) -> Bool {
        for read in immediate {
            if case .tracked(let cell, _) = read, cell == id { return true }
        }
        return deferred.contains { group in group.observedRows.values.contains { $0.observes(id) } }
    }
}

/// One record per captured row source. Ancestors share this object on both
/// cache hits and misses. Query a copy-on-write snapshot before invoking any
/// selector or caller-supplied layout predicate.
internal final class DeferredMemoReads: @unchecked Sendable {
    // Manual-version memos pause direct signal recording. A nested region
    // or a geometry read remains reactive via the enclosing row's read set.
    private let tracksRawValues = TrackedRecorder.isRecording
    private let lock = NSLock()
    private var rows: [Int: MemoReadSet] = [:]
    private var readingRows = 0

    var snapshot: [Int: MemoReadSet] { lock.withLock { rows } }
    // A large static list can have many live rows but no dependencies.
    // Avoid walking that whole window on every ordinary memo hit.
    fileprivate var observedRows: [Int: MemoReadSet] {
        lock.withLock { readingRows > 0 ? rows : [:] }
    }
    var count: Int { lock.withLock { rows.count } }
    var hasObservations: Bool { observedRows.values.contains { $0.hasObservations } }

    fileprivate func replayWallWakes(into clock: ViewWallClock) {
        for row in observedRows.values { row.replayWallWakes(into: clock) }
    }

    static func capture() -> DeferredMemoReads? {
        guard let scope = MemoScope.current, !scope.isVerificationDryRun,
              scope.recordWebRows || !scope.readFrames.isEmpty || scope.virtualRow != nil else { return nil }
        let record = DeferredMemoReads()
        scope.record(deferred: record)
        return record
    }

    func record<R>(_ build: () throws -> R) rethrows -> (R, TrackedReads) {
        if tracksRawValues { return try trackedReads(build) }
        return (try TrackedRecorder.paused(build), TrackedReads())
    }

    func insert(_ reads: MemoReadSet, at index: Int) {
        // The replaced row may be the last owner of application data.
        lock.lock()
        let old = rows.updateValue(reads, forKey: index)
        if old?.isEmpty == false { readingRows -= 1 }
        if !reads.isEmpty { readingRows += 1 }
        withExtendedLifetime(old) { lock.unlock() }
    }

    /// A pinned row can outlive the window. Drop only those rows which are
    /// neither mounted nor pinned, without constructing a list-wide union.
    func retain(_ live: (Int) -> Bool) {
        lock.lock()
        var retired: [MemoReadSet] = []
        // Finish iterating before removing entries so a single cull does
        // not copy the entire dictionary to preserve its iterator.
        let victims = rows.keys.filter { !live($0) }
        for index in victims {
            if let item = rows.removeValue(forKey: index) {
                if !item.isEmpty { readingRows -= 1 }
                retired.append(item)
            }
        }
        if rows.capacity > max(64, rows.count * 4) {
            rows = Dictionary(uniqueKeysWithValues: rows.map { ($0.key, $0.value) })
        }
        withExtendedLifetime(retired) { lock.unlock() }
    }
}

extension MemoBuildScope {
    func record(deferred group: DeferredMemoReads) {
        if let clock = geometry.wallClock, clock.hasRequestedWake, !isVerificationDryRun {
            group.replayWallWakes(into: clock)
        }
        if readFrames.isEmpty {
            topLevelReads.record(group)
        } else {
            readFrames[readFrames.count - 1].record(group)
        }
    }
}
