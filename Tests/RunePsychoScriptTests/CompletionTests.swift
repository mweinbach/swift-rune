import Foundation
import Rune
import Testing
@testable import RunePsychoScript
#if canImport(Dispatch)
import Dispatch
#endif

@Suite("PsychoScript completion budgets and reloads")
struct CompletionTests {
    @Test func budgetChargesUntilConsumedIncludingEmptyBuffers() throws {
        #expect(CompletionLimits.default == CompletionLimits(maxEntries: 64, maxBytes: 256 << 20))
        let queue = CompletionQueue(.init(maxEntries: 1, maxBytes: 4))
        queue.commit(1)
        let first = queue.job(for: 1)
        try first.tryComplete(["buffers": [.bytes([2,3]), .bytes([4,5])]])
        #expect(!first.isLive)
        #expect(queue.usage == CompletionUsage(entries: 1, bytes: 4))
        let second = queue.job(for: 1)
        do {
            try second.tryComplete(.bytes([]))
            Issue.record("accepted an empty buffer over the entry limit")
        } catch {
            guard case .budgetExceeded(let retry, let reason) = error else { throw error }
            #expect(retry === second && retry.isLive)
            #expect(reason == .entries(limit: 1))
            try retry.tryComplete("fallback")
        }
        let replies = queue.take(1)
        #expect(replies.count == 2 && queue.count == 0)
        #expect(try replies[1].result.get() == "fallback")
        withExtendedLifetime(replies) { #expect(queue.usage.bytes == 4) }
    }

    @Test func deepPayloadExceededAndRetryRejects() throws {
        let queue = CompletionQueue(.init(maxEntries: 8, maxBytes: 5))
        var deep = ScriptData.bytes([1,2,3,4,5,6])
        for _ in 0..<200 { deep = .map(["child": .list([deep])]) }
        let completer = queue.job(for: 0)
        do {
            try completer.tryComplete(deep)
            Issue.record("underestimated nested bytes")
        } catch {
            guard case .budgetExceeded(let retry, let reason) = error else { throw error }
            #expect(reason == .bytes(requested: 6, used: 0, limit: 5))
            retry.complete(deep)
        }
        #expect(queue.usage == .init())
        #expect(!completer.isLive)
        let reply = try #require(queue.take(0).first)
        #expect(throws: ScriptError.self) { try reply.result.get() }
    }

    @Test func generationsSupportRollbackAndCommit() throws {
        let q = CompletionQueue()
        q.beginStaging(1)
        let kept = q.job(for: 1)
        q.commit(1)
        q.beginStaging(2)
        try q.job(for: 1).tryComplete(.bytes([1]))
        try q.job(for: 2).tryComplete(.bytes([2,3]))
        #expect(q.usage == CompletionUsage(entries: 2, bytes: 3))
        let stale = q.job(for: 2)
        q.rollback(2)
        #expect(!stale.isLive && kept.isLive)
        #expect(q.usage == CompletionUsage(entries: 1, bytes: 1))
        #expect(throws: CompleteError.self) { try stale.tryComplete(3) }
        q.beginStaging(3)
        let fresh = q.job(for: 3)
        q.commit(3)
        #expect(q.usage == .init() && q.count == 0)
        #expect(!kept.isLive && fresh.isLive)
        try fresh.tryComplete(.bytes([1,2]))
        q.close()
        #expect(q.usage == .init() && q.count == 0)
        q.commit(4)
        #expect(!q.job(for: 4).isLive)
    }

    @Test func generationReapingShrinksBurstsAndPreservesFIFO() throws {
        let queue = CompletionQueue()
        queue.commit(1)
        queue.beginStaging(2)
        for i in 0..<200 {
            queue.job(for: 1).complete(.integer(Int64(i)))
            if i == 40 { queue.job(for: 2).complete(1001) }
            if i == 90 { queue.job(for: 2).complete(1002) }
        }
        #expect(queue.capacity >= 202)
        queue.commit(2)
        #expect(queue.count == 2 && queue.capacity <= 16)
        let kept = queue.take(2)
        let values = try kept.map { try $0.result.get() }
        #expect(values == [.integer(1001), .integer(1002)])
        #expect(queue.capacity == 0)
    }

    @Test func restartingAStageAndLateRollbackPreserveOnlyLiveJobs() throws {
        let queue = CompletionQueue()
        queue.commit(1)
        queue.beginStaging(2)
        queue.job(for: 1).complete(.bytes([1]))
        queue.job(for: 2).complete(.bytes([2, 3]))
        queue.beginStaging(3)
        queue.job(for: 3).complete(.bytes([4, 5, 6]))
        queue.rollback(2)
        #expect(queue.accepts(1) && !queue.accepts(2) && queue.accepts(3))
        #expect(queue.usage == .init(entries: 2, bytes: 4))
        queue.rollback(3)
        #expect(queue.usage == .init(entries: 1, bytes: 1))
        queue.close()
        queue.commit(4)
        #expect(!queue.accepts(4) && queue.count == 0)
        #expect(queue.usage == .init(entries: 0, bytes: 0))
    }

    @Test func droppedCompleterResolvesNullAndWakerMayReenter() throws {
        let q = CompletionQueue()
        q.setWaker(Waker { [weak q] in q?.setWaker(Waker()) })
        _ = q.job(for: 0)
        #expect(q.takeDirty())
        #expect(!q.takeDirty())
        let result = try #require(q.take(0).first)
        #expect(try result.result.get() == .nil)
        q.close()
    }

    #if canImport(Dispatch) && !os(WASI)
    @Test func concurrentSubmissionsCannotOverbookOrDoubleSettle() throws {
        let q = CompletionQueue(.init(maxEntries: 12, maxBytes: 40))
        DispatchQueue.concurrentPerform(iterations: 128) { i in
            let reply = q.job(for: 0)
            reply.complete(.bytes([1,2,3,4]))
            reply.complete(.integer(Int64(i)))
        }
        #expect(q.usage == .init(entries: 10, bytes: 40))
        #expect(q.count == 128)
        let replies = q.take(0)
        #expect(replies.count(where: { (try? $0.result.get())?.asBytes != nil }) == 10)
        #expect(Set(replies.map(\.id)).count == replies.count)
    }

    @Test func multipleProducersCanRaceForOneCompleter() throws {
        let queue = CompletionQueue()
        let reply = queue.job(for: 0)
        DispatchQueue.concurrentPerform(iterations: 32) { i in
            reply.complete(.integer(Int64(i)))
        }
        #expect(queue.count == 1 && !reply.isLive)
    }

    @Test func backgroundPoolRunsOffCallerAndLimitsConcurrency() throws {
        final class Peak: @unchecked Sendable {
            let lock = NSLock()
            var active = 0, maximum = 0, count = 0
            func enter() { lock.withLock { active += 1; maximum = max(maximum, active) } }
            func exit() { lock.withLock { active -= 1; count += 1 } }
        }
        let batch = DispatchGroup(), started = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        let peak = Peak()
        for _ in 0..<12 {
            batch.enter()
            spawnBlocking {
                peak.enter()
                started.signal()
                _ = release.wait(timeout: .now() + 8)
                peak.exit()
                batch.leave()
            }
        }
        for _ in 0..<4 { #expect(started.wait(timeout: .now() + 4) == .success) }
        for _ in 0..<12 { release.signal() }
        #expect(batch.wait(timeout: .now() + 8) == .success)
        #expect(peak.lock.withLock { peak.maximum == 4 && peak.count == 12 })
    }
    #endif
}
