import Foundation
import Testing
@testable import Rune

@Suite("AVFoundation poster workers")
struct ApplePosterPoolTests {
    @Test func newestRequestSupersedesPreviousSeekAndPlaybackCancelsInFlightFrames() throws {
        var slot = ApplePosterSlot()
        #expect(slot.request(at: 0, generation: 0, wantsFrame: true) == true)
        let firstTicket = slot.next()
        let first = try #require(firstTicket)
        #expect(slot.request(at: 0, generation: 0, wantsFrame: true) == false)
        #expect(slot.request(at: 2, generation: 1, wantsFrame: true) == false)
        #expect(slot.request(at: 4, generation: 2, wantsFrame: true) == false)
        #expect(slot.finish(first) == false)
        let lastTicket = slot.next()
        let last = try #require(lastTicket)
        #expect(last.at == 4)
        #expect(last.generation == 2)
        #expect(slot.next() == nil)
        #expect(!slot.busy)
        // The result is waiting to be shown on the main thread.
        #expect(slot.request(at: 4, generation: 2, wantsFrame: true) == false)
        #expect(slot.request(at: 4, generation: 2, wantsFrame: false) == true)
        #expect(slot.finish(last) == false)
        let metadataTicket = slot.next()
        let metadata = try #require(metadataTicket)
        #expect(!metadata.wantsFrame)
        slot.cancel()
        #expect(slot.finish(metadata) == false)
        #expect(slot.next() == nil)
        #expect(slot.current == nil)
        #expect(slot.request(at: 8, generation: 3, wantsFrame: true) == true)
        #expect(slot.request(at: 9, generation: 4, wantsFrame: true) == false)
        let strandedTicket = slot.fail()
        let stranded = try #require(strandedTicket)
        #expect(!slot.busy)
        #expect(stranded.generation == 4)
        #expect(slot.finish(stranded) == true)
        #expect(slot.finish(stranded) == false)
        #expect(slot.request(at: 9, generation: 4, wantsFrame: true) == true)
    }

    #if !os(WASI)
    private final class Harness: @unchecked Sendable {
        private let lock = NSLock()
        private var queue = [ApplePosterPool.Work]()
        private var ran: [Int] = []
        private var failed: [Int] = []
        private var dead = Set<Int>()

        func store(_ worker: @escaping ApplePosterPool.Work) -> Bool {
            lock.withLock { queue.append(worker) }
            return true
        }

        func submit(_ value: Int, to pool: ApplePosterPool) {
            pool.enqueue(isLive: { self.lock.withLock { !self.dead.contains(value) } },
                         run: { self.lock.withLock { self.ran.append(value) } },
                         fail: { self.lock.withLock { self.failed.append(value) } })
        }

        func discard(_ value: Int) { _ = lock.withLock { dead.insert(value) } }
        func runNext() { lock.withLock { queue.removeFirst() }() }
        var count: Int { lock.withLock { queue.count } }
        var runs: [Int] { lock.withLock { ran } }
        var failures: [Int] { lock.withLock { failed } }
    }

    @Test func oneWorkerDrainsFIFOAndDropsDismissedClipsBeforeOpening() {
        let harness = Harness()
        let pool = ApplePosterPool(maxWorkers: 1, spawn: { harness.store($0) })
        for i in 0..<8 { harness.submit(i, to: pool) }
        #expect(harness.count == 1)
        harness.discard(5)
        harness.discard(7)
        harness.submit(8, to: pool)
        #expect(pool.counts.queued == 7)
        harness.discard(0)
        harness.runNext()
        #expect(harness.runs == [1, 2, 3, 4, 6, 8])
        #expect(pool.counts.workers == 0)
        #expect(pool.counts.queued == 0)
        #expect(harness.failures.isEmpty)
        harness.submit(9, to: pool)
        #expect(harness.count == 1)
        harness.runNext()
        #expect(harness.runs.last == 9)
    }

    @Test func manyClipsUseTwoWorkersAndBothExitWhenDrained() {
        let harness = Harness()
        let pool = ApplePosterPool(maxWorkers: 2, spawn: { harness.store($0) })
        for i in 0..<64 { harness.submit(i, to: pool) }
        #expect(harness.count == 2)
        #expect(pool.counts.workers == 2)
        harness.runNext()
        #expect(pool.counts.workers == 1)
        harness.runNext()
        #expect(pool.counts.workers == 0)
        #expect(pool.counts.queued == 0)
        #expect(harness.runs == Array(0..<64))
    }

    @Test func failedStartReleasesStrandedRequestsUnlessAnotherWorkerCanDrainThem() {
        let harness = Harness()
        let unusable = ApplePosterPool(maxWorkers: 2, spawn: { _ in false })
        harness.submit(1, to: unusable)
        #expect(unusable.counts.workers == 0)
        #expect(unusable.counts.queued == 0)
        #expect(harness.failures == [1])
        let oneWorker = ApplePosterPool(maxWorkers: 2, spawn: { worker in
            harness.count == 0 && harness.store(worker)
        })
        harness.submit(2, to: oneWorker)
        harness.submit(3, to: oneWorker)
        #expect(oneWorker.counts.workers == 1)
        #expect(harness.failures == [1])
        harness.runNext()
        #expect(harness.runs == [2, 3])
        #expect(oneWorker.counts.workers == 0)
    }
    #endif
}
