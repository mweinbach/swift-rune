import Foundation
#if !os(WASI)
import Dispatch
#endif
import Testing
@testable import Rune

@Suite("Bounded animation worker scheduling")
struct AnimationWorkerTests {
    private enum Fault: Error { case codec }

    private final class Source: AnimationFrameSource {
        var opens = 0
        var stepped = 0
        var finished: [Int] = []
        var bytes = 0
        var failOpen = false
        var failStep: Int?
        var failFinish = false

        func open(stream: StreamAnimationMotion) throws -> Cursor {
            if failOpen { throw Fault.codec }
            opens += 1
            return Cursor(source: self, retainedBytes: bytes)
        }
    }

    private struct Cursor: AnimationFrameCursor {
        let source: Source
        let retainedBytes: Int
        var index = 0

        mutating func nextRaw() throws -> Int? {
            if source.failStep == index { throw Fault.codec }
            source.stepped += 1
            defer { index += 1 }
            return index
        }

        func finishRaw(stream: StreamAnimationMotion, raw: Int) throws -> [ImageMipLevel] {
            if source.failFinish { throw Fault.codec }
            source.finished.append(raw)
            return [.init(width: 1, height: 1, rgba: Data([UInt8(raw), 0, 0, 255]))]
        }
    }

    private typealias Engine = AnimationWorkerEngine<Source>

    private func stream() -> StreamAnimationMotion {
        .init(format: .gif, encodedBytes: Data(), maxPx: nil, limits: .new(),
              iccTransform: nil, ends: (1...16).map(Double.init), plays: nil)
    }

    private func request(
        _ stream: StreamAnimationMotion, _ frame: Int, wake: Bool = false
    ) throws -> Engine.Command {
        let effects = stream.stepForTest(.request(target: frame, wake: wake))
        guard case .enqueue(let generation) = effects.first else {
            Issue.record("Expected a new decoder turn")
            throw Fault.codec
        }
        return .decode(stream: stream, generation: generation)
    }

    private func expectCached(_ stream: StreamAnimationMotion, _ frame: Int) {
        guard case .exact(let mips) = stream.snapshotOrFallback(frame: frame) else {
            Issue.record("Expected a completed frame")
            return
        }
        #expect(mips.first?.rgba == Data([UInt8(frame), 0, 0, 255]))
    }

    private func decode(_ stream: StreamAnimationMotion, _ frame: Int, on engine: Engine) throws {
        let command = try request(stream, frame)
        engine.handle(command, hasWaiters: { false }, requeue: { _ in Issue.record("Unexpected contention") })
        expectCached(stream, frame)
    }

    private func result(_ index: Int, generation: UInt64 = 0) -> StreamAnimationSlotState.Event {
        let pixel = ImageMipLevel(width: 1, height: 1, rgba: Data([UInt8(index), 0, 0, 255]))
        return .finish(generation: generation, outcome: .frame(index: index, mips: [pixel], reachedTarget: true))
    }

    @Test func staleDecodedPixelsAndFailureCannotCancelNewWakeAfterTrim() {
        var slot = StreamAnimationSlotState(totalFrames: 6)
        #expect(slot.step(.request(target: 1, wake: false)) == [.enqueue(generation: 0)])
        #expect(slot.begin(generation: 0) == .decode(target: 1))
        #expect(slot.step(.trim) == [.release(beforeGeneration: 1)])
        #expect(slot.step(.request(target: 2, wake: true)) == [.enqueue(generation: 1)])
        #expect(slot.begin(generation: 0) == .skip)
        #expect(slot.step(result(1)).isEmpty)
        #expect(slot.phase == .requested(target: 2, wake: true))
        #expect(slot.begin(generation: 1) == .decode(target: 2))
        #expect(slot.step(.finish(generation: 0, outcome: .failed(failedIndex: 1))).isEmpty)
        #expect(slot.validFrames == 6 && slot.heldIndices == (nil, nil) && slot.gaugeBytes == 0)
        #expect(slot.step(result(2, generation: 1)) == [.notify])
        #expect(slot.heldIndices == (nil, 2) && slot.gaugeBytes == 4)
    }

    @Test func intermediateFramePromotesAcrossLoopAndReschedulesPendingWake() {
        var slot = StreamAnimationSlotState(totalFrames: 10)
        _ = slot.step(.request(target: 8, wake: true))
        #expect(slot.begin(generation: 0) == .decode(target: 8))
        #expect(slot.step(result(8)) == [.notify])
        _ = slot.select(target: 8, nextFrame: 9)
        #expect(slot.begin(generation: 0) == .decode(target: 9))
        #expect(slot.step(.request(target: 2, wake: true)).isEmpty)
        #expect(slot.step(.request(target: 2, wake: false)).isEmpty)
        #expect(slot.phase == .decoding(target: 9, wake: false, pending: .init(target: 2, wake: true)))
        #expect(slot.step(result(9)) == [.enqueue(generation: 0), .notify])
        let (display, effects) = slot.select(target: 2, nextFrame: 3)
        guard case .streamed(let index, let mips) = display else {
            Issue.record("Expected a late frame crossing the loop boundary")
            return
        }
        #expect(index == 9 && mips.first?.rgba.first == 9 && effects.isEmpty)
        #expect(slot.heldIndices == (9, nil) && slot.phase == .requested(target: 2, wake: true))
        #expect(slot.begin(generation: 0) == .decode(target: 2))
        #expect(slot.step(result(7)) == [.notify])
        _ = slot.select(target: 3, nextFrame: 4)
        #expect(slot.heldIndices == (9, 7))
        #expect(slot.phase == .requested(target: 3, wake: true))
        #expect(StreamAnimationSlotState.isStrictlyBetween(shown: .max - 2, candidate: 1, target: 2, len: .max))
        #expect(!StreamAnimationSlotState.isStrictlyBetween(shown: 1, candidate: .max - 1, target: 2, len: .max))
    }

    @Test func failedSeekRequeuesOnlyValidPendingTargetsAndDropsInvalidCache() {
        var slot = StreamAnimationSlotState(totalFrames: 8)
        _ = slot.step(.request(target: 5, wake: false))
        _ = slot.begin(generation: 0)
        #expect(slot.step(result(5)).isEmpty)
        _ = slot.select(target: 5, nextFrame: 6)
        #expect(slot.begin(generation: 0) == .decode(target: 6))
        _ = slot.step(.request(target: 2, wake: true))
        let effects = slot.step(.finish(generation: 0, outcome: .failed(failedIndex: 3)))
        #expect(effects == [.enqueue(generation: 0)])
        #expect(slot.validFrames == 3 && slot.phase == .requested(target: 2, wake: true))
        #expect(slot.heldIndices == (nil, nil) && slot.gaugeBytes == 0)
        #expect(slot.step(.request(target: 3, wake: true)).isEmpty)
        #expect(slot.begin(generation: 0) == .decode(target: 2))
        #expect(slot.step(.finish(generation: 0, outcome: .failed(failedIndex: 0))) == [.notify])
        #expect(slot.validFrames == 1 && slot.phase == .idle)
    }

    @Test func releaseOnlyQueueDoesNotInterruptLongDecode() throws {
        let source = Source()
        let engine = Engine(source: source)
        let motion = stream()
        var queue = Engine.PendingQueue()
        queue.pushBack(try request(motion, 10))
        queue.pushBack(.release(id: 7, beforeGeneration: 0))
        let popped = queue.popFront()
        let first = try #require(popped)
        engine.handle(first, hasWaiters: { queue.hasQueuedDecode }, requeue: { queue.pushBack($0) })
        #expect(!queue.hasQueuedDecode && queue.count == 1)
        #expect(source.stepped == 11 && source.opens == 1 && source.finished == [10])
        #expect(engine.decoderNextIndex(id: motion.id) == 11)
        expectCached(motion, 10)
    }

    @Test func fourFrameQuantumYieldsToAnActualWaitingDecode() throws {
        let source = Source()
        let engine = Engine(source: source)
        let a = stream(), b = stream()
        var queue = Engine.PendingQueue()
        queue.pushBack(try request(a, 9, wake: true))
        queue.pushBack(try request(b, 1, wake: true))
        func turn() throws {
            let popped = queue.popFront()
            let command = try #require(popped)
            engine.handle(command, hasWaiters: { queue.hasQueuedDecode }, requeue: { queue.pushBack($0) })
        }
        try turn()
        #expect(engine.decoderNextIndex(id: a.id) == 4)
        #expect(queue.hasQueuedDecode && queue.count == 2)
        expectCached(a, 3)
        try turn()
        expectCached(b, 1)
        try turn()
        expectCached(a, 9)
        #expect(queue.isEmpty && !queue.hasQueuedDecode)
        #expect(source.finished == [3, 1, 9])
    }

    @Test func rewindReopensAndLateReleaseCannotCloseNewerCursor() throws {
        let source = Source()
        let engine = Engine(source: source)
        let motion = stream()
        try decode(motion, 5, on: engine)
        try decode(motion, 2, on: engine)
        #expect(source.opens == 2 && engine.decoderNextIndex(id: motion.id) == 3)
        let stale = Engine.Command.release(id: motion.id, beforeGeneration: 1)
        engine.handle(stale, hasWaiters: { false }, requeue: { _ in })
        #expect(!engine.hasDecoder(id: motion.id))
        motion.trim()
        try decode(motion, 2, on: engine)
        engine.handle(stale, hasWaiters: { false }, requeue: { _ in })
        #expect(engine.hasDecoder(id: motion.id))
    }

    @Test func codecFailuresClampTimelineAndLeaveOtherStreamsHealthy() throws {
        let source = Source()
        let engine = Engine(source: source)
        for stage in 0..<3 {
            let failed = stream()
            source.failOpen = stage == 0
            source.failStep = stage == 1 ? 3 : nil
            source.failFinish = stage == 2
            failed.attachThrowingNotifier { throw Fault.codec }
            let command = try request(failed, 5, wake: true)
            engine.handle(command, hasWaiters: { false }, requeue: { _ in })
            #expect(failed.effectiveEnds.count == [1, 3, 5][stage])
            #expect(!engine.hasDecoder(id: failed.id))
        }
        source.failFinish = false
        let healthy = stream()
        try decode(healthy, 3, on: engine)
        #expect(healthy.effectiveEnds.count == 16)
    }

    @Test func cursorCountBoundPreservesRecentlyAdvancedStream() throws {
        let source = Source()
        let engine = Engine(source: source)
        let streams = (0..<40).map { _ in stream() }
        for motion in streams.prefix(32) { try decode(motion, 1, on: engine) }
        try decode(streams[0], 2, on: engine)
        #expect(engine.decoderLoad.count == 32 && source.opens == 32)
        for motion in streams.dropFirst(32) {
            try decode(motion, 1, on: engine)
            #expect(engine.decoderLoad.count == 32)
        }
        #expect(engine.hasDecoder(id: streams[0].id) && !engine.hasDecoder(id: streams[1].id))
        try decode(streams[1], 2, on: engine)
        #expect(source.opens == 41 && engine.decoderNextIndex(id: streams[1].id) == 3)
    }

    @Test func canvasByteBudgetAllowsOneOversizeCursorUntilTheNextOpen() throws {
        let source = Source()
        let engine = Engine(source: source)
        let streams = (0..<6).map { _ in stream() }
        let capacity = 64 * 1_024 * 1_024
        let quarter = capacity / 4 + 1
        #expect(Engine.maxDecoderBytes == capacity)
        source.bytes = quarter
        for (index, motion) in streams.enumerated() {
            try decode(motion, 1, on: engine)
            #expect(engine.decoderLoad.count == min(index + 1, 3))
            #expect(engine.decoderLoad.bytes <= capacity)
        }
        #expect(streams.suffix(3).allSatisfy { engine.hasDecoder(id: $0.id) })
        let huge = stream()
        source.bytes = Int.max
        try decode(huge, 1, on: engine)
        try decode(huge, 4, on: engine)
        #expect(engine.decoderLoad.count == 1 && engine.decoderLoad.bytes == Int.max)
        #expect(engine.decoderNextIndex(id: huge.id) == 5)
        source.bytes = quarter
        try decode(streams[0], 2, on: engine)
        #expect(engine.decoderLoad.count == 1 && engine.decoderLoad.bytes == quarter)
        engine.handle(.release(id: streams[0].id, beforeGeneration: 1), hasWaiters: { false }, requeue: { _ in })
        #expect(engine.decoderLoad.count == 0 && engine.decoderLoad.bytes == 0)
    }

    #if !os(WASI)
    private final class DropProbe: Sendable {
        let queue: StreamAnimationWorker.WorkerQueue
        let finished: DispatchSemaphore
        init(_ queue: StreamAnimationWorker.WorkerQueue, _ finished: DispatchSemaphore) {
            self.queue = queue
            self.finished = finished
        }
        deinit {
            // Imitate the final StreamMotion release returning to its worker.
            queue.releaseIfRunning(id: 42, beforeGeneration: 1)
            finished.signal()
        }
    }

    @Test func droppingLastStreamReferenceCanReenterStoppedQueue() throws {
        let queue = StreamAnimationWorker.WorkerQueue()
        let finished = DispatchSemaphore(value: 0)
        func load() {
            let motion = stream()
            motion.attachNotifier { [probe = DropProbe(queue, finished)] in withExtendedLifetime(probe) {} }
            queue.enqueue(stream: motion, generation: 0, spawn: { false })
            queue.releaseIfRunning(id: motion.id, beforeGeneration: 1)
        }
        load()
        #expect(queue.state().queued == 2)
        DispatchQueue.global().async {
            _ = queue.runWithGuard(spawn: { false }) { throw Fault.codec }
        }
        try #require(finished.wait(timeout: .now() + 3) == .success)
        #expect(!queue.state().running && queue.state().queued == 0)
    }

    @Test func failureRetiresQueuedStreamsAfterUnlockAndRetriesLater() {
        let queue = StreamAnimationWorker.WorkerQueue(running: false)
        let motion = stream()
        var spawned = 0
        queue.enqueue(stream: motion, generation: 0) { spawned += 1; return false }
        #expect(spawned == 1 && !queue.state().running && queue.state().queued == 0)
        queue.releaseIfRunning(id: motion.id, beforeGeneration: 0)
        #expect(queue.state().queued == 0)
        queue.enqueue(stream: motion, generation: 0) { spawned += 1; return true }
        #expect(spawned == 2 && queue.state().running && queue.state().queued == 1)
        let success = queue.runWithGuard(spawn: { spawned += 1; return false }) {
            throw Fault.codec
        }
        #expect(!success && spawned == 3 && !queue.state().running && queue.state().queued == 0)
    }
    #endif
}
