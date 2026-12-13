import Testing
@testable import Rune

@Suite("Elapsed-time expiry of unmounted memos")
struct MemoColdAgeTests {
    private let age = MemoRetention.ageLimit
    private func populate(_ cache: MemoCache, key: String = "root") {
        MemoScope.enter(cache: cache, envHash: 0) {
            let _: El<Void> = memo(key, deps: 1) {
                col().child(memo("branch", deps: 1) {
                    col().child(memo("leaf", deps: 1) { text("contents") })
                })
            }
        }
    }

    @Test func stampsTheFirstTransitionAndZeroIsAValidClockReading() {
        let cache = MemoCache()
        populate(cache)
        cache.keepSince(cache.advancePass(), now: 0)
        cache.keepSince(cache.advancePass(), now: 9)
        let retained = cache.coldBytes
        #expect(retained > 0)
        #expect(cache.trimUnused(now: age.nextDown) == 0)
        #expect(cache.coldBytes == retained)
        #expect(cache.trimUnused(now: age) == 3)
        #expect(cache.coldBytes == 0)
        #expect(cache.liveBytes == 0)
    }

    @Test func nonfiniteUnstampedBackwardAndOverflowingClockReadingsNeverExpire() {
        for initial in [Double.nan, .infinity, -.infinity, -.greatestFiniteMagnitude] {
            let cache = MemoCache()
            populate(cache)
            cache.keepSince(cache.advancePass(), now: initial)
            cache.keepSince(cache.advancePass(), now: 0)
            #expect(cache.trimUnused(now: .greatestFiniteMagnitude) == 0)
            #expect(cache.coldCount == 3)
        }
        let cache = MemoCache()
        populate(cache)
        cache.keepSince(cache.advancePass(), now: 10)
        for time in [Double.nan, .infinity, -.infinity, -100, 9, 10 + age - 0.01] {
            #expect(cache.trimUnused(now: time) == 0)
        }
        #expect(cache.trimUnused(now: 10 + age) == 3)
    }

    @Test func nestedAndDigestHitsReviveTheWholeTreeAndResetAging() {
        let cache = MemoCache()
        func visit() {
            MemoScope.enter(cache: cache, envHash: 0) {
                let _: El<Void> = cached((1, 2)) {
                    col().child(memo("item", deps: 1) {
                        col().child(cached(43) { text("by digest") })
                    })
                }
            }
            cache.keepSince(cache.currentPass, now: 3)
        }
        visit()
        let bytes = cache.liveBytes
        let builds = cache.builds
        #expect(cache.liveLen == 3)
        cache.keepSince(cache.advancePass(), now: 0)
        #expect(cache.coldBytes == bytes)
        visit()
        #expect(cache.builds == builds)
        #expect(cache.liveLen == 3)
        #expect(cache.liveBytes == bytes)
        #expect(cache.trimUnused(now: age * 2) == 0)
        cache.keepSince(cache.advancePass(), now: 6)
        #expect(cache.trimUnused(now: age + 5) == 0)
        #expect(cache.trimUnused(now: age + 6) == 3)
    }

    @Test func dropsYoungerColdParentsWhileProtectingDescendantsOfLiveRoots() {
        let cache = MemoCache()
        populate(cache)
        populate(cache, key: "selected")
        cache.keepSince(cache.advancePass(), now: 0)
        let pass = cache.advancePass()
        // A partial projection touches only the parent IDs. Its nested leaf
        // remains cold while the enclosing entries receive a younger stamp.
        cache.touchEntries(ids: ["root", "root/branch", "selected"], pass: pass)
        cache.keepSince(pass, now: 10)
        let next = cache.advancePass()
        cache.touchEntries(ids: ["selected"], pass: next)
        cache.keepSince(next, now: 12)
        #expect(cache.liveLen == 1)
        #expect(cache.coldCount == 5)
        #expect(cache.trimUnused(now: age + 1) == 3)
        #expect(cache.liveLen == 1)
        #expect(cache.coldCount == 2)
        let before = cache.builds
        populate(cache, key: "selected")
        #expect(cache.liveLen == 3)
        #expect(cache.builds == before)
        #expect(cache.coldBytes == 0)
        populate(cache)
        #expect(cache.builds == before + 3)
    }

    @Test func trimReconcilesLeasesWithoutDiscardingYoungerEntries() {
        let cache = MemoCache()
        populate(cache)
        cache.keepSince(cache.advancePass(), now: 0)
        let old = cache.coldBytes
        populate(cache, key: "other")
        let young = cache.liveBytes
        cache.keepSince(cache.advancePass(), now: 10)
        #expect(cache.coldBytes == old + young)
        #expect(cache.trimUnused(now: age + 4) == 3)
        #expect(cache.coldBytes == young)
        #expect(cache.trimUnused(now: 10 + age) == 3)
        #expect(cache.coldBytes == 0)
    }

    @Test func activeTrimDuringSustainedDrawingExpiresAHiddenTabWithoutAViewBuild() {
        var builds = 0
        let rt = Runtime(state: "one", viewport: Vec2(140, 60), pixelScale: 1) { tab, _ in
            builds += 1
            return memo(tab, deps: 0) { text(tab) }
        }
        _ = rt.frame(at: 0)
        rt.update { tab, tx in tab = "two"; tx.instant() }
        _ = rt.frame(at: 1)
        #expect(rt.memo.liveLen == 1)
        #expect(rt.memo.coldCount == 1)
        let count = builds
        rt.currentTime = age + 0.99
        rt.trimUnused()
        #expect(rt.memo.coldCount == 1)
        rt.currentTime = age + 1
        rt.trimUnused()
        #expect(rt.memo.coldCount == 0)
        #expect(rt.memo.liveLen == 1)
        #expect(builds == count)
    }
}
