import Foundation
import Testing
@testable import Rune

@Suite("GOP thumbnail strip pool")
struct ThumbnailStripPoolTests {
    private enum Failure: Error { case injected }

    @available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
    private final class Decoder: GopDecoderSession {
        let gopIndex = GopIndex.uniform(gopDuration: RationalTime(2, 1)!, mediaDuration: RationalTime(60, 1)!)
        let sourceGeometry = try! DisplayGeometry(codedSize: (1_920, 1_080), orient: .rotate90CW)
        let owner: Factory

        init(_ factory: Factory) { owner = factory }
        deinit { owner.close() }

        func decodeGopBatch(_ request: GopDecodeRequest, cancel: StripCancelToken,
                            onFrame: (DecodedThumbnail) -> Void) throws {
            let layout = try resolveThumbnailLayout(sourceGeometry, spec: request.sizeSpec)
            owner.begin(request)
            defer { owner.end() }
            func frame(_ pts: RationalTime, _ quality: ThumbnailQuality) throws {
                let bytes = try ByteFrame(width: layout.width, height: layout.height, format: .rgba,
                                          color: .srgb, planes: [Data(count: Int(layout.estimatedRGBABytes))])
                let frame = try VideoFrame(bytes: bytes, frameId: owner.nextFrame(), pts: pts)
                onFrame(.init(requestedPts: pts, actualPts: pts, frame: frame, layout: layout, quality: quality))
            }
            if request.emitKeyframePreview { try frame(request.seekPts, .keyframePreview) }
            try owner.pause(request.assetId)
            if request.assetId == 96 { throw ThumbnailStripError.cancelled }
            if request.assetId == 97 { throw Failure.injected }
            for (index, pts) in request.targets.enumerated() {
                if cancel.isCancelled { throw ThumbnailStripError.cancelled }
                if index == 1 && request.assetId == 98 { return }
                try frame(pts, .exact)
            }
        }
    }

    @available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
    private final class Factory: GopDecoderFactory, @unchecked Sendable {
        private let condition = NSCondition()
        private var blocked: ThumbnailAssetId?
        private var requests: [GopDecodeRequest] = []
        private var opens = 0, closes = 0, frameId: UInt64 = 0
        private var current = 0, high = 0
        private var paused = false

        init(blocking: ThumbnailAssetId? = nil) { blocked = blocking }
        var seeks: [GopDecodeRequest] { condition.withLock { requests } }
        var openCount: Int { condition.withLock { opens } }
        var maxConcurrent: Int { condition.withLock { high } }
        func nextFrame() -> UInt64 { condition.withLock { frameId += 1; return frameId } }

        func open(_ assetId: ThumbnailAssetId) throws -> any GopDecoderSession {
            if assetId == 99 { throw Failure.injected }
            condition.withLock { opens += 1 }
            return Decoder(self)
        }
        func close() {
            condition.withLock { closes += 1; condition.broadcast() }
        }
        func begin(_ request: GopDecodeRequest) {
            condition.withLock {
                requests.append(request)
                current += 1
                high = max(high, current)
            }
        }
        func end() { condition.withLock { current -= 1 } }

        func pause(_ asset: ThumbnailAssetId) throws {
            let deadline = Date(timeIntervalSinceNow: 5)
            try condition.withLock {
                while blocked == asset {
                    paused = true
                    condition.broadcast()
                    guard condition.wait(until: deadline) else { throw Failure.injected }
                }
            }
        }
        func resume() {
            condition.withLock { blocked = nil; condition.broadcast() }
        }

        private func wait(_ done: () -> Bool) -> Bool {
            let deadline = Date(timeIntervalSinceNow: 4)
            return condition.withLock {
                while !done() {
                    if !condition.wait(until: deadline) { return false }
                }
                return true
            }
        }
        func waitPaused() -> Bool { wait { paused } }
        func waitClosed() -> Bool { wait { opens == closes } }
    }

    @available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
    private final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var history: [StripSampleEvent] = []
        private var count = 0
        func add(_ event: StripSampleEvent) { lock.withLock { history.append(event) } }
        func wake() { lock.withLock { count += 1 } }
        var events: [StripSampleEvent] { lock.withLock { history } }
        var wakes: Int { lock.withLock { count } }
    }

    @available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
    @Test func slotOrderProgressiveEventsAndSeekSavings() throws {
        let log = Log(), factory = Factory()
        let pool = ThumbnailStripPool(factory: factory)
        let request = ThumbnailStripRequest(1).timestampsSecs([4.8, 0.5, 1.5, 4.2, 0.5, -0.1])
            .maxSize(320).onSample { event in
                _ = pool.stats
                log.add(event)
            }.waker(Waker { log.wake() })
        let handle = pool.samplesAtTimestampsSync(request)
        #expect(handle.isDone && handle.count == 6 && handle.completed == 6)
        #expect(handle.readyCount == 5 && handle.previewCount == 0)
        #expect(handle.stats.gopBatchesPlanned == 2 && handle.stats.gopBatchesDecoded == 2)
        #expect(handle.stats.seeksSaved == 2 && handle.stats.framesDecoded == 4)
        #expect(handle.stats.previewsDelivered == 5)
        #expect(factory.openCount == 1 && factory.seeks.count == 2)
        #expect(factory.seeks.map(\.targets) == [[RationalTime(1, 2)!, RationalTime(3, 2)!],
                                                [RationalTime(21, 5)!, RationalTime(24, 5)!]])
        #expect(handle.slot(1)?.sample?.frame === handle.slot(4)?.sample?.frame)
        #expect(handle.slot(-1) == nil && handle.slot(6) == nil)
        for slot in 0..<5 {
            let sample = try #require(handle.slot(slot)?.exactSample)
            #expect(sample.actualPts == request.timestamps[slot])
            #expect(sample.outputSize == [180, 320])
            let order = log.events.compactMap { event -> ThumbnailQuality? in
                switch event {
                case .preview(let i, _) where i == slot: return .keyframePreview
                case .ready(let i, _) where i == slot: return .exact
                default: return nil
                }
            }
            #expect(order == [.keyframePreview, .exact])
        }
        #expect(handle.slot(5)?.error == .invalidTimestamp(RationalTime(-1, 1)!))
        guard case .batchFinished(_, 5, 1, 0) = log.events.last else {
            Issue.record("Missing thumbnail completion event")
            return
        }
        let wakes = log.wakes
        #expect(wakes > 0)
        handle.setWaker(Waker { log.wake() })
        #expect(log.wakes == wakes + 1)
    }

    @available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
    @Test func idleReuseCacheHitsAndViewportOrder() {
        let factory = Factory()
        let config = ThumbnailPoolConfig(maxIdleDecoders: 1)
        let pool = ThumbnailStripPool(config: config, factory: factory)
        let request = ThumbnailStripRequest(2).timestampsSecs([0.2, 4.5, 9]).maxSize(32).viewportCenter(RationalTime(5, 1)!)
        let first = pool.samplesAtTimestampsSync(request)
        #expect(first.readyCount == 3)
        #expect(factory.seeks.map(\.seekPts) == [RationalTime(4, 1)!, RationalTime(8, 1)!, .zero])
        let again = pool.samplesAtTimestamps(request)
        #expect(again.isDone && again.stats.cacheHits == 3)
        #expect(factory.openCount == 1 && factory.seeks.count == 3)
        let partial = pool.samplesAtTimestampsSync(request.atSecs(4.8))
        #expect(partial.stats.cacheHits == 3 && partial.stats.framesDecoded == 1)
        #expect(factory.openCount == 1 && factory.seeks.count == 4)
        let leading = pool.samplesAtTimestampsSync(ThumbnailStripRequest(2).at(.zero).maxSize(32))
        #expect(leading.stats.previewHits == 1 && leading.readyCount == 1)
        #expect(pool.stats.idleDecoders == 1)
        #expect(pool.evictAsset(2) == 7)
        #expect(pool.cache.stats.residentEntries == 0 && pool.stats.idleDecoders == 0)
        #expect(factory.waitClosed())
    }

    @available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
    @Test func failuresCallbacksMissingFramesAndInvalidInputsSettle() throws {
        let pool = ThumbnailStripPool(factory: Factory())
        let invalid = pool.samplesAtTimestampsSync(.init(1).timestampsSecs([0, 1]).maxSize(0))
        #expect(invalid.completed == 2 && invalid.slot(1)?.error == .invalidTargetSize([0, 0]))
        let badTimes = pool.samplesAtTimestampsSync(.init(1).timestampsSecs([.nan, .infinity, -1, .greatestFiniteMagnitude]))
        #expect(badTimes.completed == 4 && badTimes.readyCount == 0)
        let open = pool.samplesAtTimestampsSync(.init(99).at(.zero))
        if case .decoderOpenFailed = open.slot(0)?.error {} else { Issue.record("Missing decoder open error") }
        let decode = pool.samplesAtTimestampsSync(.init(97).at(.zero).onSample { _ in throw Failure.injected })
        #expect(decode.isDone && decode.completed == 1 && decode.previewCount == 0)
        if case .decodeFailed = decode.slot(0)?.error {} else { Issue.record("Missing decode error") }
        let partial = pool.samplesAtTimestampsSync(.init(98).timestampsSecs([0.1, 0.2]).onSample { _ in
            throw Failure.injected
        })
        #expect(partial.slot(0)?.isReady == true && partial.slot(1)?.error != nil)
        let cancel = pool.samplesAtTimestampsSync(.init(96).at(.zero))
        #expect(cancel.isCancelled && cancel.stats.cancelled)
        let empty = pool.samplesAtTimestampsSync(.init(1))
        #expect(empty.isDone && empty.isEmpty)
        #expect(pool.stats.totalBatchesSubmitted == 7)
        #expect(pool.stats.totalBatchesCompleted == 6 && pool.stats.totalBatchesCancelled == 1)
    }

    @available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
    @Test func multipleTakesRunWithinWorkerAndIdleLimits() throws {
        let factory = Factory()
        let config = ThumbnailPoolConfig(maxWorkers: 3, maxIdleDecoders: 2, progressiveKeyframes: false)
        let pool = ThumbnailStripPool(config: config, factory: factory)
        let jobs = (1...6).map { id in
            pool.samplesAtTimestamps(.init(ThumbnailAssetId(UInt64(id))).timestampsSecs([0.2, 0.4, 0.6, 2.3, 2.6]).maxSize(48))
        }
        for job in jobs {
            job.wait()
            #expect(job.readyCount == 5 && job.stats.gopBatchesDecoded == 2 && job.stats.seeksSaved == 3)
        }
        #expect(factory.maxConcurrent <= 3)
        #expect(pool.stats.totalGopBatchesExecuted == 12 && pool.stats.totalSeeksSaved == 18)
        #expect(pool.stats.idleDecoders == 2)
        #expect(pool.clearIdleDecoders() == 2)
        #expect(factory.waitClosed())
    }

    #if !os(WASI)
    @available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
    @Test func sharedPreviewAndStaleScopedCancellation() throws {
        let factory = Factory(blocking: 1)
        defer { factory.resume() }
        let pool = ThumbnailStripPool(config: .init(maxWorkers: 1), factory: factory)
        let request = ThumbnailStripRequest(1).timestampsSecs([0.1, 0.2, 0.3, 0.4]).replaceScope(17)
        let first = pool.samplesAtTimestamps(request)
        try #require(factory.waitPaused())
        #expect(first.previewCount == 4 && first.readyCount == 0)
        #expect(first.slot(0)?.sample?.frame === first.slot(3)?.sample?.frame)
        #expect(pool.cache.stats.residentEntries == 1)
        #expect(pool.cache.stats.residentMemory.totalBytes == 320 * 180 * 4)
        let oldQueued = pool.samplesAtTimestamps(.init(3).at(.zero).scope(17))
        let independent = pool.samplesAtTimestamps(.init(4).at(.zero).scope(18))
        let replacement = pool.samplesAtTimestamps(.init(2).at(.zero).replaceScope(17).priority(20))
        #expect(replacement.generation == first.generation + 1)
        #expect(oldQueued.isDone && oldQueued.isCancelled)
        #expect(first.isCancelled && !independent.isCancelled)
        #expect(pool.stats.queuedBatches == 2)
        factory.resume()
        for handle in [first, replacement, independent] { handle.wait() }
        #expect(first.completed == 4 && first.stats.cancelled && first.previewCount == 0)
        #expect(replacement.readyCount == 1 && independent.readyCount == 1)
        #expect(factory.seeks.map(\.assetId) == [1, 2, 4])
        #expect(pool.stats.totalBatchesCancelled == 2)
    }

    @available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
    @Test func globalCancellationShutdownAndIdleCheckin() throws {
        let factory = Factory(blocking: 1)
        defer { factory.resume() }
        let pool = ThumbnailStripPool(config: .init(maxWorkers: 1), factory: factory)
        let active = pool.samplesAtTimestamps(.init(1).atSecs(0.5))
        try #require(factory.waitPaused())
        let queued = pool.samplesAtTimestamps(.init(2).atSecs(0.5))
        #expect(pool.advanceGlobalGeneration() == 1)
        #expect(active.isCancelled && queued.isCancelled && queued.isDone)
        let next = pool.samplesAtTimestamps(.init(3).atSecs(0.5))
        pool.shutdown()
        #expect(next.isCancelled && next.isDone)
        let late = pool.samplesAtTimestamps(.init(4).at(.zero))
        #expect(late.isDone && late.slot(0)?.error == .poolShutdown)
        factory.resume()
        active.wait()
        #expect(factory.waitClosed())
        #expect(pool.stats.idleDecoders == 0 && pool.stats.queuedBatches == 0)
        #expect(pool.stats.totalBatchesCancelled == 3 && pool.stats.totalBatchesCompleted == 1)
    }

    @available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
    @Test func droppingLastPoolAndBatchHandlesCancelsWorkers() throws {
        let factory = Factory(blocking: 1)
        defer { factory.resume() }
        var pool: ThumbnailStripPool? = ThumbnailStripPool(config: .init(maxWorkers: 1), factory: factory)
        let running = try #require(pool?.samplesAtTimestamps(.init(1).at(.zero)))
        try #require(factory.waitPaused())
        var queued = pool?.samplesAtTimestamps(.init(2).at(.zero))
        #expect(queued?.isDone == false && pool?.stats.queuedBatches == 1)
        queued = nil
        #expect(pool?.stats.totalBatchesCancelled == 1 && pool?.stats.queuedBatches == 0)
        pool = nil
        #expect(running.isCancelled)
        factory.resume()
        running.wait()
        #expect(factory.waitClosed())
    }
    #endif
}
