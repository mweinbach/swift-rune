import Testing
@testable import Rune

@Suite("Unmounted memo retention")
struct MemoRetentionTests {
    private func visit(_ cache: MemoCache, _ key: String, revision: Int = 0) -> Bool {
        cache.getOrBuild(id: key, deps: revision) { () -> El<Void> in text(key) }.hit
    }

    @Test func crossTabReuseHonorsChangesAndRestDropsOnlyInactiveEntries() {
        let rt = Runtime(state: ("alpha", 1), viewport: Vec2(150, 64), pixelScale: 1) { state, _ in
            memo(state.0, deps: state.1) { text(state.0) }
        }
        func open(_ tab: String, _ revision: Int) {
            rt.update { state, tx in state = (tab, revision); tx.instant() }
            _ = rt.frame(at: rt.currentTime + 0.1)
        }
        _ = rt.frame(at: 0)
        let initial = rt.memo.builds
        open("beta", 1)
        #expect(rt.memo.liveLen == 1)
        #expect(rt.memo.coldCount == 1)
        #expect(rt.memo.builds == initial + 1)
        open("alpha", 1)
        #expect(rt.memo.builds == initial + 1)
        open("beta", 2)
        #expect(rt.memo.builds == initial + 2)
        rt.rest()
        #expect(rt.memo.len == 1)
        #expect(rt.memo.coldBytes == 0)
        open("alpha", 1)
        #expect(rt.memo.builds == initial + 3)
    }

    @Test func platformBudgetsBoundBothPressureAndMaximumAge() {
        #if os(iOS) || os(Android) || os(WASI)
        #expect(MemoRetention.grace == 16)
        #expect(MemoRetention.entryLimit == 256)
        #expect(MemoRetention.byteLimit == 2 << 20)
        #expect(MemoRetention.ageLimit == 15)
        #else
        #expect(MemoRetention.grace == 128)
        #expect(MemoRetention.entryLimit == 2_048)
        #expect(MemoRetention.byteLimit == 3 << 20)
        #expect(MemoRetention.ageLimit == 120)
        #endif
    }

    @Test func graceCountsViewCommitsAndSkipsPartialPasses() {
        let cache = MemoCache()
        #expect(!visit(cache, "first"))
        cache.keepSince(cache.currentPass)
        for _ in 0..<MemoRetention.grace { cache.keepSince(cache.advancePass()) }
        #expect(cache.len == 1)
        #expect(cache.liveLen == 0)
        for _ in 0..<100 { cache.keepSince(cache.nextPass()) }
        #expect(cache.coldCount == 1)
        cache.keepSince(cache.advancePass())
        #expect(cache.len == 0)
        #expect(!visit(cache, "first"))
        cache.keepSince(cache.advancePass(), now: 2, grace: 0)
        #expect(cache.len == 0)
    }

    @Test func entryAndByteLimitsPreferRecentlyUnmountedAndNestedEntries() {
        let cache = MemoCache()
        #expect(!visit(cache, "old"))
        cache.keepSince(cache.advancePass())
        for i in 0..<MemoRetention.entryLimit { _ = visit(cache, "new-\(i)") }
        cache.keepSince(cache.advancePass())
        #expect(cache.coldCount == MemoRetention.entryLimit)
        #expect(visit(cache, "new-0"))
        #expect(!visit(cache, "old"))
        cache.clear()

        _ = visit(cache, "alpha")
        let one = cache.liveBytes
        cache.keepSince(cache.advancePass())
        _ = visit(cache, "bravo")
        cache.keepSince(cache.advancePass(), now: 4, byteLimit: one)
        #expect(cache.coldBytes == one)
        #expect(visit(cache, "bravo"))
        #expect(!visit(cache, "alpha"))
        cache.clear()

        func nested(_ dependency: Int) {
            MemoScope.enter(cache: cache, envHash: 1) {
                let _: El<Void> = memo("parent", deps: dependency) {
                    col().child(memo("nested", deps: 0) { text("kept") })
                }
            }
        }
        nested(1)
        cache.keepSince(cache.advancePass(), now: 0, countLimit: 1)
        #expect(cache.len == 1)
        let before = cache.cacheCounts
        nested(2)
        #expect(cache.cacheCounts.hits == before.hits + 1)
    }

    @Test func singleLargePayloadEvictsEnclosingMemosEvenWhenTheParentIsSmall() {
        let cache = MemoCache()
        MemoScope.enter(cache: cache, envHash: 1) {
            let _: El<Void> = memo("parent", deps: 1) {
                col().child(memo("large", deps: 1) {
                    text(String(repeating: "x", count: MemoRetention.byteLimit))
                })
            }
            let _: El<Void> = memo("small", deps: 0) { text("safe") }
        }
        #expect(cache.liveBytes > MemoRetention.byteLimit)
        cache.keepSince(cache.advancePass())
        #expect(cache.coldCount == 1)
        #expect(cache.coldBytes < 32 << 10)
        cache.evictPrefix("small")
        #expect(cache.len == 0)
    }

    @Test func protectedTextAndDeviceResourcesNeverBecomeCold() {
        let cache = MemoCache()
        MemoScope.enter(cache: cache, envHash: 1) {
            let _: El<Void> = memo("secure", deps: 1) { text("secret").secure() }
            let _: El<Void> = memo("inline", deps: 0) { col().child(text("token").secure()) }
            let _: El<Void> = memo("portal", deps: 0) {
                el().portal("outside", text("popup").secure())
            }
            let _: El<Void> = memo("surface", deps: 1) { nativeSurface(NativeSurface()) }
            let _: El<Void> = memo("nested", deps: 0) {
                col().child(memo("image", deps: 1) { pixels(Pixels()) })
            }
            let _: El<Void> = memo("menu", deps: 1) { el().imageMenu(.init(pixels: Pixels())) }
            let _: El<Void> = memo("still", deps: 0) { text("keep") }
        }
        #expect(cache.len == 8)
        cache.keepSince(cache.advancePass())
        #expect(cache.coldCount == 1)
        cache.evictPrefix("still")
        #expect(cache.len == 0)
        #expect(cache.coldBytes == 0)
    }

    @Test func releasesCapturedObjectsOutsideTheCacheLock() {
        final class Capture {
            weak var owner: MemoCache?
            init(_ owner: MemoCache) { self.owner = owner }
            deinit { _ = owner?.cacheCounts }
        }
        let cache = MemoCache()
        weak var released: Capture?
        func install(_ version: Int) {
            let capture = Capture(cache)
            released = capture
            let _: El<Void> = memo("item", deps: version, cache: cache) {
                text("content").onPress { _, _ in _ = capture.owner }
            }
        }
        install(1)
        #expect(released != nil)
        install(2)
        cache.keepSince(cache.advancePass())
        #expect(released != nil)
        cache.flushCold()
        #expect(released == nil)
        install(3)
        cache.clear()
        #expect(released == nil)
    }

    @Test func liveAndColdLeasesTransferOnHitsReplacementAndExplicitInvalidation() {
        let cache = MemoCache()
        _ = visit(cache, "entry")
        let payload = cache.liveBytes
        #expect(payload > MemoryLayout<El<Void>>.stride)
        #expect(cache.coldBytes == 0)
        cache.keepSince(cache.advancePass())
        #expect(cache.liveBytes == 0)
        #expect(cache.coldBytes == payload)
        #expect(visit(cache, "entry"))
        #expect(cache.coldBytes == 0)
        #expect(cache.liveBytes == payload)
        cache.keepSince(cache.advancePass())
        #expect(!visit(cache, "entry", revision: 1))
        #expect(cache.liveBytes == payload)
        #expect(cache.coldBytes == 0)
        cache.invalidate(id: "entry")
        #expect(cache.liveBytes == 0)
        let _: El<Int> = memo("entry", deps: 0, cache: cache) {
            text(String(repeating: "字", count: 512)).onPress { $0 += 1 }
        }
        #expect(cache.liveBytes >= payload + MemoryLayout<ElementHandlers<Int>>.stride + 1500)
        cache.clear()
        #expect(cache.coldBytes == 0)
        #expect(cache.liveBytes == 0)
    }
}
