import Foundation
import Testing
#if os(Linux) || os(Windows)
import Dispatch
#endif
@testable import Rune

@Suite("Spell cache heap attribution")
struct SpellGaugeTests {
    @Test func checkedRangeReplacementAndOverflowBalanceStorage() {
        #expect(SpellCacheMemory.gauge.name == "rune.spell.caches")
        #expect(SpellCacheMemory.gauge.kind == .heap)
        var cache = SpellRangeCache<Int>()
        let memory = SpellCacheMemory()
        for i in 0..<300 { cache.insert([0..<3], for: i, keyBytes: 0) }
        let initial = cache.bytes
        let large = Array(repeating: 1..<2, count: 512)
        cache.insert(large, for: 0, keyBytes: 0)
        memory.sync(cache.bytes)
        #expect(memory.bytes == cache.bytes && memory.bytes > initial)
        cache.insert([0..<3], for: 0, keyBytes: 0)
        memory.sync(cache.bytes)
        #expect(cache.bytes == initial && memory.bytes == initial)
        #expect(SpellCacheMemory.gauge.bytes >= initial)
        cache.clearOverflow(limit: 256)
        memory.sync(cache.bytes)
        #expect(cache.bytes == 0 && cache.capacity == 0 && memory.bytes == 0)
    }

    @Test func asyncSentenceStorageTransfersToTheCacheAndResetsOnInvalidation() {
        let session = SpellSentenceSession(dispatcher: { _, _, _ in true })
        let arrival = SpellArrival()
        let text = String(repeating: "misspelled ", count: 500)
        #expect(session.gaugeBytes == 0)
        _ = session.request(text, wake: arrival)
        #expect(session.gaugeBytes >= text.utf8.count)
        let result = session.deliver(1, spans: [.init(offsetUTF16: 0, lengthUTF16: 10,
                                                      suggestions: ["alternative spelling"])])
        #expect(result && session.gaugeBytes >= text.utf8.count)
        #expect(session.misspelledUTF8Ranges(in: text) == [0..<10])
        let retained = session.gaugeBytes
        _ = session.request(text, wake: arrival)
        #expect(session.gaugeBytes == retained)
        _ = session.request(text + "again", wake: arrival)
        #expect(session.gaugeBytes > retained)
        session.cancel(2)
        #expect(session.gaugeBytes == retained)
        session.invalidate()
        #expect(session.gaugeBytes == 0 && session.pendingCount == 0)
        #expect(!session.deliver(2, spans: []))
        #expect(session.gaugeBytes == 0)
    }

    #if os(Linux) || os(Windows)
    @Test func largePasteReleasesWordLineAndWorkerQueueCapacityAfterReplay() {
        let entered = DispatchSemaphore(value: 0)
        let resume = DispatchSemaphore(value: 0)
        let ready = DispatchSemaphore(value: 0)
        let worker = SpellWorker()
        let arrival = SpellArrival()
        let receiver = LiveWake { ready.signal() }
        arrival.install(receiver)
        let text = (0...8_192).map { "unrecognised-longword-\($0)" }.joined(separator: "\n")
        let check: SpellWorker.Check = { _ in
            entered.signal()
            _ = resume.wait(timeout: .now() + 10)
            return [0..<3]
        }
        _ = worker.request(text, wake: arrival, check: check)
        #expect(entered.wait(timeout: .now() + 10) == .success)
        let high = worker.gaugeBytes
        #expect(high > text.utf8.count && worker.cacheCapacities.asked >= 8_192)
        resume.signal()
        withExtendedLifetime(receiver) {
            #expect(ready.wait(timeout: .now() + 10) == .success)
        }
        #expect(worker.cacheCapacities.asked <= 512)
        let marked = worker.request(text, wake: arrival, check: check)
        #expect(marked == [0..<3])
        let retained = worker.cacheCapacities
        #expect(retained.known <= 512 && retained.lines <= 512)
        #expect(worker.gaugeBytes < high / 2)
        worker.invalidate()
        #expect(worker.gaugeBytes == 0)
    }
    #endif
}
