// crates/rune/src/{el/virtual_list/mounted_tests,memo/key_digest_tests}.rs
import Testing
@testable import Rune

@MainActor
@Suite("Warm virtual tabs and row memo namespaces")
struct WarmVirtualTabTests {
    @Test func staleOrEmptyViewportNeverClobbersLastValidMeasurement() {
        var list = RuntimeVirtualListState()
        list.rememberViewport(720, in: Vec2(900, 1000))
        list = list.parkedCopy()
        #expect(list.viewport == 0)
        for extent: Float in [0, .nan, .infinity, -1] {
            list.viewport = extent
            list = list.parkedCopy()
            #expect(list.lastMeasuredViewport == 720)
        }
        list.viewport = 640
        #expect(list.parkedCopy().lastMeasuredViewport == 640)
    }

    private final class Rows {
        var built: [Int] = []
    }

    @Test func tabSwitchStartsWithMeasuredViewportAndOnlyOneGuardRow() throws {
        let rows = Rows()
        let rt = Runtime(state: 0, viewport: Vec2(600, 1000)) { tab, _ in
            let list: El<Int> = col().key("rows-\(tab)").wFull().growth()
                .virtualRows(count: 100, estimatedRowHeight: 50, key: { _, i in "t\(tab)-r\(i)" }) { _, i in
                    if tab == 0 { rows.built.append(i) }
                    return el().wFull().h(50).bg(.white)
                }
            return col().sizeFull()
                .child(col().key("header").wFull().child(el().wFull().h(100)))
                .child(col().key("scroll-\(tab)").wFull().grow(1).minH(0).scrollY(stickBottom: true).child(list))
                .child(col().key("composer").wFull().child(el().wFull().h(200)))
        }
        func run() {
            for _ in 0..<80 where rt.isAnimating || rt.hasPendingCommit {
                _ = rt.frame(at: rt.currentTime + 1 / 120)
            }
        }
        func open(_ tab: Int) throws -> RuntimeVirtualListState {
            rows.built.removeAll()
            rt.update(at: rt.currentTime) { state, tx in state = tab; tx.instant() }
            _ = rt.frame(at: rt.currentTime + 1 / 120)
            return try #require(rt.virtualLists.values.first { $0.lastKeys.first == "t\(tab)-r0" })
        }
        _ = rt.frame(at: 0)
        run()
        #expect(rt.virtualLists.values.first?.lastMeasuredViewport == 700)
        let first = try open(1)
        #expect(first.wantsMoreFrames)
        run()
        let restored = try open(0)
        #expect(restored.lastMountedRange == 85..<100)
        #expect(rows.built.count == 15)
        #expect(restored.deferredOverscan && restored.wantsMoreFrames)
        run()
        #expect(rt.virtualLists.values.first?.deferredOverscan == false)
        _ = try open(1)
        run()
        rt.setViewport(Vec2(600, 800))
        _ = rt.frame(at: rt.currentTime + 1 / 120)
        run()
        let resized = try open(0)
        #expect(resized.lastMountedRange == 83..<100)
        #expect(rows.built.count == 17)
        #expect(resized.lastMeasuredViewport == 500)
        run()
        _ = try open(1)
        run()
        let smaller = try open(0)
        #expect(smaller.lastMountedRange == 89..<100)
        #expect(rows.built.count == 11)
    }

    @Test func virtualAndRetainedIdentityStayPrivateAndEvictionUsesPublicNames() {
        let cache = MemoCache()
        var builds = 0
        for _ in 0..<2 {
            MemoScope.enter(cache: cache, envHash: 0) {
                guard let scope = MemoScope.current else { return }
                for (list, key, region) in [
                    ("tab-a/rows", "row/zero", 0), ("tab-a/rows", "r1", 0),
                    ("tab-b/rows", "row/zero", 0), ("tab-a/rows", "row/zero", 1), ("tab-a/rows", "row/zero", 2)
                ] {
                    scope.virtualRow = (list, key)
                    scope.prefixStack = region == 0 ? [] : ["\u{1f}retained.\(region)"]
                    let card: El<Void> = memo("card", deps: 1) {
                        builds += 1
                        if region != 0 { return text("Region \(region)") }
                        let inner: El<Void> = memo("inner", deps: 2) { text(list + key) }
                        return col().child(inner)
                    }
                    #expect(card.keyId == "card")
                    #expect(card._cold?.memoInspection?.path == "card")
                    if region == 0 {
                        #expect(card.children.first?._cold?.memoInspection?.path == "card/inner")
                    }
                }
            }
            #expect(cache.len == 8)
            #expect(builds == 5)
        }
        cache.evictPrefix("rows")
        #expect(cache.len == 8)
        cache.evictPrefix("card")
        #expect(cache.len == 0)
    }
}
