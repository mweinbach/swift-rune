import Testing
import RuneMotion
@testable import Rune

@Suite("Retained virtual row tables")
struct ParkedVirtualListTests {
    private struct App {
        var tab = 0
        var version = 1
    }

    private func select(_ tab: Int, in runtime: Runtime<App>, time: Double) {
        runtime.update(at: time) { state, tx in
            state.tab = tab
            tx.instant()
        }
        _ = runtime.frame(at: time)
    }

    @Test func tabSwitchReusesStableKeysAndMeasurementsButRestAndClearMemoFlushTheTable() throws {
        var keyCalls = 0
        var heightCalls = 0
        let rt = Runtime<App>(state: App(), viewport: Vec2(400, 200)) { state, _ in
            let tab = state.tab
            let rows: El<App> = col().key("rows-\(tab)").wFull().growth().instantChanges()
                .virtualRows(count: tab == 0 ? 600 : 40, estimatedRowHeight: 40, key: { _, i in
                    if tab == 0 { keyCalls += 1 }
                    return "item-\(tab)-\(i)"
                }) { _, i in el().wFull().h(i == 0 ? 96 : 40) }
                .virtualRowsVersion(state.version)
                .virtualRowHeights { _, i in
                    if tab == 0 { heightCalls += 1 }
                    return i == 0 ? 96 : 40
                }
                .virtualRowHeightsVersion(state.version)
            return col().key("root").sizeFull().child(
                col().key("scroll-\(tab)").sizeFull().scrollY(stickBottom: false).child(rows))
        }
        _ = rt.frame(at: 0)
        let first = try #require(rt.virtualLists.keys.first)
        #expect(keyCalls == 600)
        #expect(heightCalls == 600)
        #expect(rt.virtualLists[first]?.measuredByKey["item-0-0"] == 96)
        #expect(rt.commitGauges.scene.bytes > 0)
        #expect(rt.commitGauges.layout.bytes > 0)
        #expect(rt.commitGauges.virtuals.bytes > 600 * MemoryLayout<String>.stride)
        select(1, in: rt, time: 1)
        #expect(rt.virtualLists[first] == nil)
        #expect(rt.recentVirtuals.lookup(first) != nil)
        #expect(rt.recentVirtuals.count == 1)
        let parkedSize = rt.recentVirtuals.estimatedBytes
        #expect(parkedSize > 0)
        keyCalls = 0
        heightCalls = 0
        select(0, in: rt, time: 2)
        #expect(keyCalls == 0)
        #expect(heightCalls == 0)
        #expect(rt.recentVirtuals.lookup(first) == nil)
        #expect(rt.virtualLists[first]?.measuredByKey["item-0-0"] == 96)
        select(1, in: rt, time: 3)
        rt.setViewport(Vec2(520, 200))
        _ = rt.frame(at: 3.5)
        select(0, in: rt, time: 4)
        #expect(keyCalls == 0)
        #expect(heightCalls == 600)
        select(1, in: rt, time: 5)
        rt.trimUnused()
        #expect(rt.recentVirtuals.count == 1)
        #expect(rt.commitGauges.virtuals.bytes == Int64(rt.virtualsEstimatedBytes))
        #expect(rt.commitGauges.scene.bytes == Int64(rt.scene.estimatedBytes))
        rt.rest(at: 6)
        #expect(rt.recentVirtuals.isEmpty)
        #expect(rt.recentVirtuals.estimatedBytes == 0)
        #expect(rt.commitGauges.virtuals.bytes == Int64(rt.virtualsEstimatedBytes))
        #expect(rt.commitGauges.scene.bytes == Int64(rt.scene.estimatedBytes))
        select(0, in: rt, time: 7)
        #expect(keyCalls == 600)
        #expect(!rt.recentVirtuals.isEmpty)
        rt.clearMemo()
        #expect(rt.recentVirtuals.isEmpty)
        #expect(rt.virtualLists[first]?.heightScans.isEmpty == true)
    }

    @Test func rejectsOversizedTablesAndReleasesMountedResources() {
        var recent = RecentVirtualLists()
        var list = RuntimeVirtualListState()
        list.lastKeys = (0..<10).map(String.init)
        list.setPos = VirtualRowSetPos { ($0 + 1, 10) }
        let released = { [weak held = list.setPos?.callback] in held == nil }
        list.lastMountedRange = 2..<6
        list.measuredByKey["2"] = 42
        list.lastAnchorKey = "2"
        for i in 0...16 { recent.park(list, path: "\(i)") }
        list.setPos = nil
        #expect(released())
        #expect(recent.count == 16)
        #expect(recent.keyCount == 160)
        #expect(recent.lookup("0") == nil)
        let latest = recent.lookup("16")
        #expect(latest?.lastMountedRange.isEmpty == true)
        #expect(latest?.lastAnchorKey == nil)
        #expect(latest?.measuredByKey["2"] == 42)
        recent.park(list, path: "5")
        #expect(recent.count == 16)
        #expect(recent.keyCount == 160)
        var large = RuntimeVirtualListState()
        large.lastKeys = (0...RecentVirtualLists.keyLimit).map(String.init)
        recent.park(large, path: "too-big")
        #expect(recent.lookup("too-big") == nil)
        large.lastKeys.removeLast()
        recent.park(large, path: "large")
        #expect(recent.count == 1)
        #expect(recent.keyCount == 65_536)
    }

    @Test func nonCommittingContentHeightProbeCannotConsumeParkedRows() throws {
        let rt = Runtime<App>(state: App(), viewport: Vec2(200, 100)) { state, _ in
            guard state.tab == 0 else { return el().h(32) }
            let rows: El<App> = col().key("rows").virtualRows(count: 30, estimatedRowHeight: 24,
                key: { _, i in "\(i)" }, build: { _, _ in el().h(24) })
            return col().key("vp").sizeFull().scrollY(stickBottom: false).child(rows)
        }
        _ = rt.frame(at: 0)
        let path = try #require(rt.virtualLists.keys.first)
        select(1, in: rt, time: 1)
        rt.update(at: 2) { state, _ in state.tab = 0 }
        let size = rt.recentVirtuals.estimatedBytes
        _ = rt.contentHeight()
        #expect(rt.recentVirtuals.lookup(path) != nil)
        #expect(rt.recentVirtuals.estimatedBytes == size)
        #expect(rt.virtualLists[path] == nil)
        _ = rt.frame(at: 2)
        #expect(rt.virtualLists[path] != nil)
        #expect(rt.recentVirtuals.lookup(path) == nil)
    }

    @Test func unversionedKeyAndHeightSourcesAreAlwaysRecheckedAfterUnparking() {
        var keyCalls = 0
        var heightCalls = 0
        let rt = Runtime<App>(state: App(), viewport: Vec2(200, 100)) { state, _ in
            guard state.tab == 0 else { return el().h(32) }
            let rows: El<App> = col().key("rows").wFull()
                .virtualRows(count: 300, estimatedRowHeight: 24, key: { state, i in
                    keyCalls += 1
                    return "\(state.version)-\(i)"
                }, build: { _, _ in el().h(24) })
                .virtualRowHeights { state, i in
                    heightCalls += 1
                    return i == 299 ? Float(state.version * 30) : 24
                }
            return col().key("vp").sizeFull().scrollY(stickBottom: false).child(rows)
        }
        _ = rt.frame(at: 0)
        select(1, in: rt, time: 1)
        keyCalls = 0
        heightCalls = 0
        rt.update(at: 2) { state, tx in
            state.tab = 0
            state.version = 2
            tx.instant()
        }
        _ = rt.frame(at: 2)
        #expect(keyCalls >= 300)
        #expect(heightCalls >= 300)
        #expect(rt.virtualLists.values.first?.lastKeys.first == "2-0")
        #expect(rt.virtualLists.values.first?.measuredByKey.resolved(at: 299) == 60)
    }
}
