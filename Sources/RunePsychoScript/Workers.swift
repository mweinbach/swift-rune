// rune-psychoscript/src/workers/mod.rs
import Foundation
#if os(Windows) || os(Linux)
import Synchronization
#endif
import Rune
#if canImport(Dispatch)
import Dispatch
#endif

struct QueuedCompletion: Sendable {
    let id: UInt64
    let generation: UInt64
    let result: Result<ScriptData, ScriptError>
    let charge: CompletionBudget.Charge?
}

/// Only owned data crosses threads. A candidate VM and the current VM may
/// both receive results until the hot reload commits or rolls back.
final class CompletionQueue: @unchecked Sendable {
    private let lock = NSLock()
    private let budget: CompletionBudget
    private var nextID: UInt64 = 0
    private var items = [QueuedCompletion]()
    private var dirty = false
    private var waker: Waker?
    private var closed = false
    private var live: UInt64?
    private var staged: UInt64?
    #if os(Windows) || os(Linux)
    // 0 is closed. During staging (or for a reserved ID) consult the lock.
    private let published = Atomic<UInt64>(.max)
    #endif

    init(_ limits: CompletionLimits = .default) { budget = CompletionBudget(limits) }
    var usage: CompletionUsage { budget.usage }
    var count: Int { lock.withLock { items.count } }
    var capacity: Int { lock.withLock { items.capacity } }
    func setWaker(_ waker: Waker) {
        let previous = lock.withLock {
            guard !closed else { return waker as Waker? }
            let old = self.waker
            self.waker = waker
            return old
        }
        withExtendedLifetime(previous) {}
    }
    func wake() { lock.withLock { waker }?.wake() }
    func mark() { lock.withLock { if !closed { dirty = true } } }
    func takeDirty() -> Bool { lock.withLock { defer { dirty = false }; return dirty } }

    private func acceptsLocked(_ generation: UInt64) -> Bool {
        !closed && (generation == live || generation == staged ||
            (live == nil && staged == nil && generation == 0))
    }
    func accepts(_ generation: UInt64) -> Bool {
        #if os(Windows) || os(Linux)
        let hint = published.load(ordering: .acquiring)
        if hint != .max { return hint != 0 && hint == generation }
        #endif
        return lock.withLock { acceptsLocked(generation) }
    }

    private func publishLocked() {
        #if os(Windows) || os(Linux)
        let stable = staged == nil && live != 0 ? live : nil
        published.store(closed ? 0 : (stable ?? .max), ordering: .releasing)
        #endif
    }

    // Keep room for two bursts of the current size and shrink only
    // beyond twice that capacity, as in workers/mod.rs::shrink_queue.
    private func shrinkLocked() {
        if items.isEmpty {
            if items.capacity > 8 { items = [] }
            return
        }
        let target = max(8, items.count * 2)
        if items.capacity > target * 2 {
            var smaller: [QueuedCompletion] = []
            smaller.reserveCapacity(target)
            smaller.append(contentsOf: items)
            items = smaller
        }
    }

    /// Stable partition of the surviving prefix. Keep the removed values
    /// alive until after unlocking, including their budget charges.
    private func reapLocked() -> [QueuedCompletion] {
        var kept = 0
        for read in items.indices where acceptsLocked(items[read].generation) {
            if kept != read { items.swapAt(kept, read) }
            kept += 1
        }
        if kept == 0 {
            let old = items
            items = []
            return old
        }
        let removed = Array(items[kept...])
        items.removeLast(items.count - kept)
        shrinkLocked()
        return removed
    }

    func beginStaging(_ generation: UInt64) {
        let removed: [QueuedCompletion] = lock.withLock {
            guard !closed, staged != generation else { return [] }
            let needsReap = staged != nil || live == nil
            staged = generation
            publishLocked()
            return needsReap ? reapLocked() : []
        }
        withExtendedLifetime(removed) {}
    }
    func commit(_ generation: UInt64) {
        let removed: [QueuedCompletion] = lock.withLock {
            guard !closed else { return [] }
            live = generation
            staged = nil
            publishLocked()
            return reapLocked()
        }
        withExtendedLifetime(removed) {}
    }
    func rollback(_ generation: UInt64) {
        let removed: [QueuedCompletion] = lock.withLock {
            guard !closed, staged == generation else { return [] }
            staged = nil
            publishLocked()
            return reapLocked()
        }
        withExtendedLifetime(removed) {}
    }
    func close() {
        let previous = lock.withLock {
            let old = (waker, items)
            closed = true
            publishLocked()
            waker = nil
            dirty = false
            items = []
            return old
        }
        // A callback's deinitializer can itself try to set or close a waker.
        withExtendedLifetime(previous) {}
    }

    func take(_ generation: UInt64) -> [QueuedCompletion] {
        var taken = lock.withLock {
            let queued = items
            items = []
            return queued
        }
        taken.removeAll { $0.generation != generation }
        return taken
    }
    func trim() {
        lock.withLock {
            if items.isEmpty { items = [] }
            else { shrinkLocked() }
        }
    }
    func job(for generation: UInt64) -> Completer {
        lock.withLock {
            nextID &+= 1
            return Completer(id: nextID, generation: generation, queue: self)
        }
    }

    fileprivate func enqueue(_ id: UInt64, _ generation: UInt64,
                             _ result: Result<ScriptData, ScriptError>) throws {
        guard accepts(generation) else { throw CompleteError.closed }
        let bytes: Int?
        switch result {
        case .success(let data): bytes = data.binaryPayload
        case .failure: bytes = nil
        }
        let notify = try lock.withLock {
            guard acceptsLocked(generation) else { throw CompleteError.closed }
            let charge = try bytes.map { try budget.reserve($0).get() }
            items.append(QueuedCompletion(id: id, generation: generation, result: result, charge: charge))
            dirty = true
            return waker
        }
        notify?.wake()
    }
}

/// A thread-safe, single-use reply. Dropping a pending completer resolves its
/// promise with null. On a budget error the caller can retry with a small value.
public final class Completer: @unchecked Sendable {
    let id: UInt64
    private let generation: UInt64
    private let queue: CompletionQueue
    private let lock = NSLock()
    private var pending = true
    fileprivate init(id: UInt64, generation: UInt64, queue: CompletionQueue) {
        self.id = id
        self.generation = generation
        self.queue = queue
    }
    public var isLive: Bool { lock.withLock { pending } && queue.accepts(generation) }
    private func claim() -> Bool {
        lock.withLock { defer { pending = false }; return pending }
    }
    public func tryComplete(_ value: ScriptData) throws(CompleteError) {
        guard claim() else { throw .closed }
        do { try queue.enqueue(id, generation, .success(value)) }
        catch let reason as BudgetExceeded {
            lock.withLock { pending = true }
            throw .budgetExceeded(completer: self, reason: reason)
        } catch { throw .closed }
    }
    public func complete(_ value: ScriptData) {
        do { try tryComplete(value) }
        catch { if case .budgetExceeded(_, let reason) = error { reject(reason.description) } }
    }
    public func reject(_ message: String) {
        if claim() { try? queue.enqueue(id, generation, .failure(.runtime(message))) }
    }
    deinit {
        if claim() { try? queue.enqueue(id, generation, .success(.nil)) }
    }
}

#if canImport(Dispatch) && !os(WASI)
private final class BlockingPool: @unchecked Sendable {
    static let shared = BlockingPool()
    private let lock = NSLock()
    private var workers = 0
    private typealias Job = @Sendable () -> Void
    private var queued: [Job?] = []
    private var head = 0
    func submit(_ job: @escaping @Sendable () -> Void) {
        let start = lock.withLock {
            queued.append(job)
            guard workers < 4 else { return false }
            workers += 1
            return true
        }
        if start { DispatchQueue.global(qos: .userInitiated).async { [self] in drain() } }
    }
    private func next() -> Job? {
        lock.withLock {
            guard head < queued.count else {
                workers -= 1
                head = 0
                queued = []
                return nil
            }
            let job = queued[head]
            queued[head] = nil
            head += 1
            if head >= 128 && head >= queued.count / 2 {
                queued.removeFirst(head)
                head = 0
            }
            return job
        }
    }
    private func drain() { while let job = next() { job() } }
}
#endif

public func spawnBlocking(_ job: @escaping @Sendable () -> Void) {
    #if canImport(Dispatch) && !os(WASI)
    BlockingPool.shared.submit(job)
    #else
    RuneTask.spawn(name: "rune-psychoscript-worker", work: job)
    #endif
}
