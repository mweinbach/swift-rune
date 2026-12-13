import Foundation

/// A batch outlives the caller's handle while a worker owns its decoder. State changes are
/// published under one condition. Decoders, frame releases, sample observers and wakers
/// always run outside that condition.
@available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
internal final class ThumbnailStripBatch: @unchecked Sendable {
    private enum Phase { case queued, running, done }
    private let condition = NSCondition()
    private var phase = Phase.queued
    private var states: [ThumbnailSlotState]
    private var metrics: StripBatchStats
    private var settled = 0
    private var ready = 0
    private var previews = 0
    private var wakeGeneration: UInt64 = 0
    private let waker = WakerSlot()
    private let callback: StripSampleCallback?
    private let pending: [(slot: Int, pts: RationalTime)]
    private let size: ThumbnailSizeSpec
    private let progressive: Bool
    private let center: RationalTime?
    private weak var owner: ThumbnailPoolState?

    let asset: ThumbnailAssetId
    let timestamps: [RationalTime]
    let generation: UInt64
    let cancelToken: StripCancelToken

    init(_ request: ThumbnailStripRequest, generation: UInt64, cancel: StripCancelToken,
         pool: ThumbnailPoolState, shutdown: Bool) {
        self.generation = generation
        cancelToken = cancel
        owner = pool
        asset = request.assetId
        timestamps = request.timestamps
        size = request.sizeSpec
        progressive = request.progressive ?? pool.config.progressiveKeyframes
        center = request.viewportCenter
        callback = request.onSample
        var initial: ThumbnailStripError?
        if shutdown { initial = .poolShutdown }
        else {
            do { try request.sizeSpec.validate() }
            catch { initial = error }
        }
        var slots: [ThumbnailSlotState] = []
        var work: [(Int, RationalTime)] = []
        var stats = StripBatchStats(totalSlots: timestamps.count)
        slots.reserveCapacity(timestamps.count)
        for (index, pts) in timestamps.enumerated() {
            if let error = initial ?? (pts < .zero ? .invalidTimestamp(pts) : nil) {
                slots.append(.failed(error))
                settled += 1
                continue
            }
            if let hit = pool.cache.getBest(asset, pts: pts, sizeSpec: size, allowPreview: progressive) {
                if hit.quality.isExact {
                    slots.append(.ready(hit))
                    stats.cacheHits += 1
                    settled += 1
                    ready += 1
                    continue
                }
                slots.append(.preview(hit))
                stats.previewHits += 1
                stats.previewsDelivered += 1
                previews += 1
            } else {
                slots.append(.pending)
            }
            work.append((index, pts))
        }
        states = slots
        metrics = stats
        pending = work
        if let wake = request.waker { waker.set { wake.wake() } }
    }

    var isDone: Bool { condition.withLock { phase == .done } }
    var completed: Int { condition.withLock { settled } }
    var readyCount: Int { condition.withLock { ready } }
    var previewCount: Int { condition.withLock { previews } }
    var stats: StripBatchStats { condition.withLock { metrics } }
    var slots: [ThumbnailSlotState] { condition.withLock { states } }

    func slot(_ index: Int) -> ThumbnailSlotState? {
        condition.withLock { states.indices.contains(index) ? states[index] : nil }
    }

    func setWaker(_ value: Waker?) {
        if let value { waker.set { value.wake() } } else { waker.set(nil) }
        waker.tell(condition.withLock { wakeGeneration })
    }

    func wait() {
        #if !os(WASI)
        condition.withLock {
            while phase != .done { condition.wait() }
        }
        #endif
    }

    func cancel() {
        cancelToken.cancel()
        if cancelIfQueued() { owner?.pruneCancelled() }
    }

    private func claim() -> Bool {
        condition.withLock {
            guard phase == .queued else { return false }
            phase = .running
            return true
        }
    }

    @discardableResult
    func cancelIfQueued() -> Bool {
        guard claim() else { return false }
        finish(cancelled: true)
        return true
    }

    func failIfQueued(_ error: ThumbnailStripError) {
        guard claim() else { return }
        apply(.failed(error), to: timestamps.indices)
        finish()
    }

    private func emit(_ event: StripSampleEvent) {
        try? callback?(event)
    }

    private func emit(_ value: ThumbnailSlotState, slot: Int) {
        switch value {
        case .preview(let sample): emit(.preview(slot: slot, sample: sample))
        case .ready(let sample): emit(.ready(slot: slot, sample: sample))
        case .failed(let error): emit(.failed(slot: slot, error: error))
        case .cancelled: emit(.cancelled(slot: slot))
        case .pending: break
        }
    }

    /// Returns true if any slots still need a decoder. All current cache hits are published
    /// before the first worker can run.
    func publishInitial() -> Bool {
        if callback != nil {
            for (index, value) in states.enumerated() { emit(value, slot: index) }
        }
        guard !pending.isEmpty else {
            finish()
            return false
        }
        return true
    }

    private func apply(_ value: ThumbnailSlotState, to indices: some Sequence<Int>, wake: Bool = true) {
        var changed: [Int] = []
        var retired: [ThumbnailSample] = []
        let current = condition.withLock {
            for index in indices where !states[index].isSettled {
                if value.isPreview && !states[index].isPending { continue }
                if case .preview(let old) = states[index] {
                    retired.append(old)
                    previews -= 1
                }
                states[index] = value
                if value.isPreview { previews += 1; metrics.previewsDelivered += 1 }
                if value.isReady { ready += 1 }
                if value.isSettled { settled += 1 }
                changed.append(index)
            }
            if !changed.isEmpty {
                if value.isReady { metrics.framesDecoded += 1 }
                if wake { wakeGeneration &+= 1 }
            }
            return wakeGeneration
        }
        withExtendedLifetime(retired) {}
        for index in changed { emit(value, slot: index) }
        if wake && !changed.isEmpty { waker.tell(current) }
    }

    private func finish(cancelled: Bool = false) {
        if cancelled {
            cancelToken.cancel()
            condition.withLock { metrics.cancelled = true }
            apply(.cancelled, to: timestamps.indices, wake: false)
        }
        owner?.recordCompletion(cancelled: cancelled)
        let (event, wake) = condition.withLock { () -> (StripSampleEvent, UInt64) in
            var cancelledCount = 0
            for case .cancelled in states { cancelledCount += 1 }
            let event = StripSampleEvent.batchFinished(generation: generation, ready: ready,
                                                       failed: settled - ready - cancelledCount, cancelled: cancelledCount)
            phase = .done
            wakeGeneration &+= 1
            condition.broadcast()
            return (event, wakeGeneration)
        }
        emit(event)
        waker.tell(wake)
    }

    func run(_ pool: ThumbnailPoolState) {
        guard claim() else { return }
        guard !cancelToken.isCancelled else { finish(cancelled: true); return }
        let session: any GopDecoderSession
        do {
            session = try pool.checkout(asset)
        } catch ThumbnailStripError.cancelled {
            finish(cancelled: true)
            return
        } catch {
            if cancelToken.isCancelled {
                finish(cancelled: true)
            } else {
                let mapped: ThumbnailStripError
                if case ThumbnailStripError.decoderOpenFailed(let reason) = error { mapped = .decoderOpenFailed(reason) }
                else { mapped = .decoderOpenFailed(String(describing: error)) }
                apply(.failed(mapped), to: timestamps.indices)
                finish()
            }
            return
        }
        if !cancelToken.isCancelled {
            let plan = planGopBatches(pending.map(\.pts), index: session.gopIndex,
                                      fallbackGopWindow: pool.config.fallbackGopWindow)
            condition.withLock {
                metrics.gopBatchesPlanned = plan.totalSeeks
                metrics.seeksSaved = plan.seeksSaved
            }
            pool.recordSavings(plan.seeksSaved)
            let order = center.map { plan.batchOrder(forViewport: $0) } ?? Array(plan.batches.indices)
            for index in order {
                if cancelToken.isCancelled { break }
                decode(plan.batches[index], session: session, pool: pool)
            }
        }
        pool.checkin(asset, session: session)
        finish(cancelled: cancelToken.isCancelled)
    }

    private func decode(_ batch: GopBatch, session: any GopDecoderSession, pool: ThumbnailPoolState) {
        var slots: [RationalTime: [Int]] = [:]
        var all: [Int] = []
        slots.reserveCapacity(batch.targetCount)
        all.reserveCapacity(batch.slotCount)
        for target in batch.targets {
            let original = target.slots.map { pending[$0].slot }
            slots[target.pts] = original
            all.append(contentsOf: original)
        }
        let request = GopDecodeRequest(assetId: asset, seekPts: batch.seekPts, nextKeyframePts: batch.nextKeyframePts,
                                       targets: batch.targetTimestamps, sizeSpec: size, emitKeyframePreview: progressive)
        var missing = ThumbnailStripError.decodeFailed("decoder did not produce frame for requested timestamp")
        do {
            try session.decodeGopBatch(request, cancel: cancelToken) { decoded in
                self.receive(decoded, request: request, slots: slots, cache: pool.cache)
            }
        } catch ThumbnailStripError.cancelled {
            cancelToken.cancel()
        } catch let error as ThumbnailStripError {
            missing = error
        } catch let error as FrameError {
            missing = .invalidFrame(error)
        } catch {
            missing = .decodeFailed(String(describing: error))
        }
        condition.withLock { metrics.gopBatchesDecoded += 1 }
        pool.recordGop()
        if !cancelToken.isCancelled { apply(.failed(missing), to: all) }
    }

    private func receive(_ decoded: DecodedThumbnail, request: GopDecodeRequest,
                         slots: [RationalTime: [Int]], cache: ThumbnailStripCache) {
        guard !cancelToken.isCancelled else { return }
        func sample(_ pts: RationalTime) -> ThumbnailSample {
            .init(assetId: asset, requestedPts: pts, actualPts: decoded.actualPts,
                  frame: decoded.frame, layout: decoded.layout, quality: decoded.quality)
        }
        let key = ThumbnailCacheKey(assetId: asset, pts: decoded.requestedPts, sizeSpec: size, quality: decoded.quality)
        let value = sample(decoded.requestedPts)
        cache.insert(key, sample: value)
        if decoded.quality.isPreview && decoded.requestedPts == request.seekPts {
            // Store the preview only once. Every target gets the same frame reference.
            for pts in request.targets {
                if cancelToken.isCancelled { break }
                if let indices = slots[pts] { apply(.preview(sample(pts)), to: indices) }
            }
        } else if let indices = slots[decoded.requestedPts] {
            apply(decoded.quality.isExact ? .ready(value) : .preview(value), to: indices)
        }
    }
}

@available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
public final class ThumbnailStripHandle: Sendable {
    private let batch: ThumbnailStripBatch
    internal init(_ batch: ThumbnailStripBatch) { self.batch = batch }
    deinit { batch.cancel() }

    public var count: Int { batch.timestamps.count }
    public var isEmpty: Bool { batch.timestamps.isEmpty }
    public var isDone: Bool { batch.isDone }
    public var isCancelled: Bool { batch.cancelToken.isCancelled }
    public var completed: Int { batch.completed }
    public var readyCount: Int { batch.readyCount }
    public var previewCount: Int { batch.previewCount }
    public var generation: UInt64 { batch.generation }
    public var requestedTimestamps: [RationalTime] { batch.timestamps }
    public var stats: StripBatchStats { batch.stats }
    public var slots: [ThumbnailSlotState] { batch.slots }
    public func slot(_ index: Int) -> ThumbnailSlotState? { batch.slot(index) }
    public func setWaker(_ waker: Waker?) { batch.setWaker(waker) }
    public func cancel() { batch.cancel() }
    public func wait() { batch.wait() }
}
