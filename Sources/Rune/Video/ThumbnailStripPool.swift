import Foundation
#if canImport(Dispatch)
import Dispatch
#endif

/// Max heap ordered by descending priority, FIFO among equal priorities. Batches never retain
/// their public handles, so dropping the last handle can cancel a queued or running decode.
@available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
private struct ThumbnailStripQueue {
    private struct Job {
        let batch: ThumbnailStripBatch
        let priority: UInt32
        let sequence: UInt64

        func precedes(_ other: Job) -> Bool {
            priority == other.priority ? sequence < other.sequence : priority > other.priority
        }
    }

    private var heap: [Job] = []
    private var sequence: UInt64 = 0
    var count: Int { heap.count }

    mutating func push(_ batch: ThumbnailStripBatch, priority: UInt32) {
        heap.append(Job(batch: batch, priority: priority, sequence: sequence))
        sequence &+= 1
        var index = heap.count - 1
        while index > 0 {
            let parent = (index - 1) / 2
            if !heap[index].precedes(heap[parent]) { break }
            heap.swapAt(index, parent)
            index = parent
        }
    }

    private mutating func siftDown(_ start: Int) {
        var index = start
        while index < heap.count / 2 {
            var child = 2 * index + 1
            if child + 1 < heap.count && heap[child + 1].precedes(heap[child]) { child += 1 }
            if !heap[child].precedes(heap[index]) { break }
            heap.swapAt(index, child)
            index = child
        }
    }

    mutating func pop() -> ThumbnailStripBatch? {
        guard let last = heap.popLast() else { return nil }
        guard !heap.isEmpty else { return last.batch }
        let result = heap[0].batch
        heap[0] = last
        siftDown(0)
        return result
    }

    mutating func drain(cancelledOnly: Bool) -> [ThumbnailStripBatch] {
        var removed: [ThumbnailStripBatch] = []
        heap.removeAll { item in
            if cancelledOnly && !item.batch.cancelToken.isCancelled { return false }
            removed.append(item.batch)
            return true
        }
        if !removed.isEmpty {
            for index in (0..<(heap.count / 2)).reversed() { siftDown(index) }
        }
        return removed
    }
}

@available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
internal final class ThumbnailPoolState: @unchecked Sendable {
    private struct Idle {
        let asset: ThumbnailAssetId
        let session: any GopDecoderSession
    }

    let config: ThumbnailPoolConfig
    let cache: ThumbnailStripCache
    let generation = StripGeneration()
    private let open: @Sendable (ThumbnailAssetId) throws -> any GopDecoderSession
    private let lock = NSLock()
    private var scopes: [StripScopeId: StripGeneration] = [:]
    private var queue = ThumbnailStripQueue()
    private var idle: [Idle] = []
    private var counters = ThumbnailPoolStats()
    private var stopped = false

    init(_ config: ThumbnailPoolConfig, cache: ThumbnailStripCache,
         factory: @escaping @Sendable (ThumbnailAssetId) throws -> any GopDecoderSession) {
        self.config = config
        self.cache = cache
        open = factory
    }

    var stats: ThumbnailPoolStats {
        var snapshot = lock.withLock {
            var stats = counters
            stats.queuedBatches = queue.count
            stats.idleDecoders = idle.count
            return stats
        }
        snapshot.cache = cache.stats
        snapshot.globalGeneration = generation.current
        return snapshot
    }

    func recordCompletion(cancelled: Bool) {
        lock.withLock {
            if cancelled { counters.totalBatchesCancelled &+= 1 }
            else { counters.totalBatchesCompleted &+= 1 }
        }
    }
    func recordSavings(_ count: Int) { lock.withLock { counters.totalSeeksSaved &+= UInt64(count) } }
    func recordGop() { lock.withLock { counters.totalGopBatchesExecuted &+= 1 } }

    func scope(_ id: StripScopeId) -> StripGeneration {
        lock.withLock {
            if let value = scopes[id] { return value }
            let value = StripGeneration()
            scopes[id] = value
            return value
        }
    }

    func checkout(_ asset: ThumbnailAssetId) throws -> any GopDecoderSession {
        let entry = lock.withLock { () -> Idle? in
            guard !stopped, let index = idle.lastIndex(where: { $0.asset == asset }) else { return nil }
            return idle.remove(at: index)
        }
        if let entry { return entry.session }
        if lock.withLock({ stopped }) { throw ThumbnailStripError.cancelled }
        return try open(asset)
    }

    func checkin(_ asset: ThumbnailAssetId, session: any GopDecoderSession) {
        let retired = lock.withLock { () -> Idle? in
            guard !stopped && config.maxIdleDecoders > 0 else { return nil }
            idle.append(.init(asset: asset, session: session))
            return idle.count > config.maxIdleDecoders ? idle.removeFirst() : nil
        }
        withExtendedLifetime(retired) {}
    }

    @discardableResult
    func clearIdle(_ asset: ThumbnailAssetId? = nil) -> Int {
        var retired: [Idle] = []
        lock.withLock {
            idle.removeAll { entry in
                guard asset == nil || asset == entry.asset else { return false }
                retired.append(entry)
                return true
            }
        }
        return retired.count
    }

    func shutdown() {
        let cancelled = lock.withLock { () -> [ThumbnailStripBatch] in
            guard !stopped else { return [] }
            stopped = true
            generation.advance()
            return queue.drain(cancelledOnly: false)
        }
        for batch in cancelled { batch.cancelIfQueued() }
        clearIdle()
    }

    func pruneCancelled() {
        let cancelled = lock.withLock { queue.drain(cancelledOnly: true) }
        for batch in cancelled { batch.cancelIfQueued() }
    }

    func submit(_ request: ThumbnailStripRequest, synchronous: Bool) -> ThumbnailStripHandle {
        let shutdown = lock.withLock {
            counters.totalBatchesSubmitted &+= 1
            return stopped
        }
        let global = generation.current
        let local: (StripGeneration, UInt64)? = request.scope.map { id in
            let epoch = scope(id)
            if request.replacesScope {
                let next = epoch.advance()
                pruneCancelled()
                return (epoch, next)
            }
            return (epoch, epoch.current)
        }
        let token = StripCancelToken(global: (generation, global), scope: local)
        let batch = ThumbnailStripBatch(request, generation: local?.1 ?? global, cancel: token,
                                        pool: self, shutdown: shutdown)
        let handle = ThumbnailStripHandle(batch)
        if batch.publishInitial() {
            if synchronous { batch.run(self) }
            else { enqueue(batch, priority: request.priority) }
        }
        return handle
    }

    private enum Submission { case stopped, stale, queued, launch }

    private func enqueue(_ batch: ThumbnailStripBatch, priority: UInt32) {
        let result: Submission = lock.withLock {
            if batch.cancelToken.isCancelled { return .stale }
            if stopped { return .stopped }
            queue.push(batch, priority: priority)
            guard counters.activeWorkers < max(1, config.maxWorkers) else { return .queued }
            counters.activeWorkers += 1
            return .launch
        }
        switch result {
        case .stale: batch.cancelIfQueued()
        case .stopped: batch.failIfQueued(.poolShutdown)
        case .queued: break
        case .launch:
            #if os(WASI)
            run()
            #elseif canImport(Dispatch)
            DispatchQueue.global(qos: .userInitiated).async { self.run() }
            #else
            Thread.detachNewThread { self.run() }
            #endif
        }
    }

    private func take() -> ThumbnailStripBatch? {
        lock.withLock {
            if !stopped, let next = queue.pop() { return next }
            counters.activeWorkers -= 1
            return nil
        }
    }

    private func run() {
        while let batch = take() { batch.run(self) }
    }
}

/// Shared bounded priority queue for progressive timeline strips. The synchronous API drives
/// the same cache, cancellation and delivery paths on the caller's thread.
@available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
public final class ThumbnailStripPool: Sendable {
    private let state: ThumbnailPoolState

    public init(config: ThumbnailPoolConfig = .init(), cache: ThumbnailStripCache? = nil,
                factory: @escaping @Sendable (ThumbnailAssetId) throws -> any GopDecoderSession) {
        state = .init(config, cache: cache ?? .init(budget: config.cacheBudget), factory: factory)
    }

    public convenience init(config: ThumbnailPoolConfig = .init(), cache: ThumbnailStripCache? = nil,
                            factory: any GopDecoderFactory) {
        self.init(config: config, cache: cache) { try factory.open($0) }
    }

    deinit { state.shutdown() }

    public var cache: ThumbnailStripCache { state.cache }
    public var config: ThumbnailPoolConfig { state.config }
    public var stats: ThumbnailPoolStats { state.stats }
    public var globalGeneration: UInt64 { state.generation.current }
    public func scopeGeneration(_ id: StripScopeId) -> UInt64 { state.scope(id).current }

    @discardableResult
    public func advanceScope(_ id: StripScopeId) -> UInt64 {
        let next = state.scope(id).advance()
        state.pruneCancelled()
        return next
    }

    @discardableResult
    public func advanceGlobalGeneration() -> UInt64 {
        let next = state.generation.advance()
        state.pruneCancelled()
        return next
    }

    public func samplesAtTimestamps(_ request: ThumbnailStripRequest) -> ThumbnailStripHandle {
        state.submit(request, synchronous: false)
    }

    public func samplesAtTimestampsSync(_ request: ThumbnailStripRequest) -> ThumbnailStripHandle {
        state.submit(request, synchronous: true)
    }

    @discardableResult
    public func evictAsset(_ id: ThumbnailAssetId) -> Int {
        state.clearIdle(id)
        return state.cache.evictAsset(id)
    }

    @discardableResult
    public func clearIdleDecoders() -> Int { state.clearIdle() }
    public func shutdown() { state.shutdown() }
}
