import Testing
import RuneMotion
@testable import Rune

@Suite("Expiry of inactive row measurements")
struct ParkedVirtualTrimTests {
    private func rows(_ count: Int) -> RuntimeVirtualListState {
        var list = RuntimeVirtualListState()
        list.lastKeys = (0..<count).map { "r\($0)" }
        list.measuredByKey["r0"] = 24
        return list
    }

    @Test func ordinaryExpiryDropsOnlyOldEntriesAndRetainsTheWarmViewport() {
        let age = MemoRetention.ageLimit
        var recent = RecentVirtualLists()
        recent.park(rows(10), path: "old")
        recent.stampPending(at: 0)
        recent.park(rows(30), path: "fresh")
        recent.stampPending(at: 10)
        recent.trimUnused(now: age.nextDown)
        #expect(recent.keyCount == 40)
        recent.trimUnused(now: age)
        #expect(recent.lookup("old") == nil)
        #expect(recent.lookup("fresh")?.measuredByKey["r0"] == 24)
        #expect(recent.keyCount == 30)
        recent.trimUnused(now: age + 10)
        #expect(recent.count == 0)
        #expect(recent.estimatedBytes == 0)
    }

    @Test func invalidClockCannotEvictPendingOrUnstampedMeasurements() {
        let age = MemoRetention.ageLimit
        var recent = RecentVirtualLists()
        recent.park(rows(2), path: "unknown")
        recent.stampPending(at: .nan)
        recent.park(rows(3), path: "fresh")
        recent.stampPending(at: 3)
        recent.park(rows(4), path: "pending")
        recent.trimUnused(now: .nan)
        recent.trimUnused(now: .infinity)
        recent.trimUnused(now: -.infinity)
        #expect(recent.keyCount == 9)
        recent.trimUnused(now: 3 + age)
        #expect(recent.keyCount == 6)
        recent.trimUnused(now: -200)
        #expect(recent.keyCount == 6)
        recent.trimUnused(now: 3 + 2 * age)
        #expect(recent.keyCount == 2)
        #expect(recent.lookup("unknown") != nil)
    }

    @Test func sweepsReturnEmptyAndSparseCapacityWithoutVisitingActiveRows() {
        var recent = RecentVirtualLists()
        for i in 0..<RecentVirtualLists.entryLimit {
            recent.park(rows(1), path: "list-\(i)")
        }
        for i in 1..<RecentVirtualLists.entryLimit {
            recent.remove("list-\(i)")
        }
        let sparse = recent.estimatedBytes
        recent.trimUnused(now: 10)
        #expect(recent.count == 1)
        #expect(recent.estimatedBytes < sparse)
        recent.remove("list-0")
        recent.trimUnused(now: .nan)
        #expect(recent.estimatedBytes == 0)
    }

    @Test func runtimeSweepUpdatesMemoryAndPreservesMountedKeys() throws {
        let rt = Runtime<Int>(state: 0, viewport: Vec2(240, 160)) { tab, _ in
            let list: El<Int> = col().wFull().key("list-\(tab)").growth().instantChanges()
                .virtualRows(count: 200, estimatedRowHeight: 24, key: { _, i in "r\(i)" }) {
                    _, _ in el().wFull().h(24)
                }
            return col().sizeFull().key("scroll").scrollY(stickBottom: false).child(list)
        }
        _ = rt.frame(at: 0)
        let hidden = try #require(rt.virtualLists.keys.first)
        rt.update(at: 2) { state, tx in state = 1; tx.instant() }
        _ = rt.frame(at: 2)
        let shown = try #require(rt.virtualLists.keys.first)
        let mounted = try #require(rt.virtualLists[shown]?.lastMountedRange)
        #expect(rt.recentVirtuals.lookup(hidden) != nil)
        let bytes = rt.virtualsEstimatedBytes
        let commits = rt.viewCommitCount
        rt.currentTime = 2 + MemoRetention.ageLimit
        rt.trimUnused()
        #expect(rt.recentVirtuals.isEmpty)
        #expect(rt.virtualsEstimatedBytes < bytes)
        #expect(rt.commitGauges.virtuals.bytes == Int64(rt.virtualsEstimatedBytes))
        #expect(rt.virtualLists[shown]?.lastMountedRange == mounted)
        #expect(rt.virtualLists[shown]?.lastKeys.count == 200)
        #expect(rt.viewCommitCount == commits)
    }
}
