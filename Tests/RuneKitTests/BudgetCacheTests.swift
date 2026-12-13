import Testing
import Rune
import RunePerf
@testable import RuneKit

@Suite("RuneKit cache ownership and aging", .serialized)
struct BudgetCacheTests {
    private typealias Cache = BudgetCache<String, Int>

    @Test func distinctBudgetAndLeaseWeightsSurviveOverwriteEvictionAndShutdown() {
        let gauge = MemoryGauge.heap("kit.test.lease", registry: nil)
        do {
            let cache = Cache(limitBytes: 512, gauge: gauge)
            cache.advanceCommit()
            cache.insertWithWeights("A", value: 0, bytes: 200, gaugeBytes: 12)
            cache.insertWithWeights("B", value: 1, bytes: 260, gaugeBytes: 16)
            cache.insertWithWeights("A", value: 2, bytes: 100, gaugeBytes: 7)
            #expect(cache.bytes == 360)
            #expect(cache.gaugePayloadBytes == 23)
            #expect(cache.tableBytes > 0)
            #expect(gauge.bytes == Int64(cache.tableBytes + 23))
            #expect(cache.take("B") == 1)
            #expect(cache.bytes == 100)
            #expect(gauge.bytes == Int64(cache.tableBytes + 7))
            cache.advanceCommit()
            cache.rest()
            #expect(cache.count == 0)
            #expect(cache.tableBytes == 0)
            #expect(gauge.bytes == 0)
            cache.insert("again", value: 3, bytes: 17)
            #expect(gauge.bytes == Int64(cache.tableBytes + 17))
        }
        #expect(gauge.bytes == 0)
    }

    @Test func targetedEvictionPinsVisibleSourceEvenInOneCommit() {
        let gauge = MemoryGauge.heap("kit.test.evict", registry: nil)
        let cache = Cache(limitBytes: 1024, gauge: gauge)
        cache.advanceCommit()
        for i in 0..<512 { cache.insertWithWeights(String(i), value: i, bytes: 50, gaugeBytes: 13) }
        let before = cache.capacity
        #expect(cache.get("1") == 1)
        cache.evictLRU(to: 150, keeping: "0")
        #expect(cache.keys.sorted() == ["0", "1", "511"])
        #expect(cache.bytes == 150)
        #expect(cache.capacity < before / 2)
        #expect(gauge.bytes == Int64(cache.tableBytes + 39))
        cache.evictLRU(to: 0, keeping: "0")
        #expect(cache.keys == ["0"])
        #expect(cache.bytes == 50)
        #expect(cache.gaugePayloadBytes == 13)
    }

    #if !os(WASI)
    @Test func wallTimeRefreshesOnHitsAndProtectsCurrentEvenAfterAStall() {
        #if os(iOS) || os(Android)
        #expect(Cache.staleWallAge == 15)
        #else
        #expect(Cache.staleWallAge == 60)
        #endif
        let age = Cache.staleWallAge
        let cache = Cache.perRuntime(limitBytes: 8192)
        cache.advanceCommit()
        cache.insert("abandoned", value: 1, bytes: 500, atWall: 0)
        cache.insert("refreshed", value: 2, bytes: 500, atWall: 0)
        cache.advanceCommit()
        #expect(cache.get("refreshed", atWall: 10) == 2)
        cache.advanceCommit()
        cache.insert("active", value: 3, bytes: 500, atWall: 11)
        cache.trimUnused(atWall: age - 0.01)
        #expect(cache.count == 3)
        cache.trimUnused(atWall: age)
        #expect(cache.peek("abandoned") == nil)
        #expect(cache.peek("refreshed") == 2)
        cache.trimUnused(atWall: age + 10)
        #expect(cache.peek("refreshed") == nil)
        cache.trimUnused(atWall: age * 10)
        #expect(cache.peek("active") == 3)
    }

    @Test func softTrimKeepsLiveSiblingsAfterSameKeyWasRetouched() {
        let shared = Cache(limitBytes: 8192)
        let sibling = Runtime<Int>(state: 0, viewport: .init(100, 100)) { _, _ in
            shared.insert("shared", value: 1, bytes: 16, atWall: 0)
            shared.insert("live", value: 2, bytes: 16, atWall: 0)
            return text("first")
        }
        let active = Runtime<Bool>(state: true, viewport: .init(100, 100)) { draw, _ in
            if draw {
                _ = shared.get("shared", atWall: 1)
                shared.insert("abandoned", value: 3, bytes: 16, atWall: 1)
            }
            return text("second")
        }
        sibling.frame(at: 0)
        active.frame(at: 0)
        active.update(at: 1) { state, _ in state = false }
        active.frame(at: 1)
        shared.trimUnused(atWall: Cache.staleWallAge + 1)
        #expect(shared.keys.sorted() == ["live", "shared"])
        withExtendedLifetime((sibling, active)) {}
    }
    #endif
}
