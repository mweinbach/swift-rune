import Testing
@testable import Rune

@MainActor
@Suite("Append-only virtual rows")
struct AppendOnlyVirtualRowsTests {
    private struct App {
        var keys: [String]
        var version = 0
        init(_ count: Int) { keys = (0..<count).map { "r\($0)" } }
    }

    private final class Keys {
        var calls: [Int] = []
        func read(_ state: StateRef, _ index: Int) -> String {
            calls.append(index)
            let app: App = state.downcast()
            return app.keys[index]
        }
    }

    private func runtime(
        _ count: Int, probes: Keys, append: Bool = true, versioned: Bool = true, grid: Bool = false
    ) -> Runtime<App> {
        let rt = Runtime(state: App(count), viewport: Vec2(160, 80)) { s, _ -> El<App> in
            var list: El<App> = col().key("rows").wFull().virtualOverscan(0)
                .virtualRowsAppendOnly(append)
            if versioned { list = list.virtualRowsVersion(s.version) }
            if grid {
                list = list.virtualGridErased(count: s.keys.count, cellSize: (40, 20), key: probes.read) { _, _ in
                    el().size(40, 20)
                }
            } else {
                list = list.virtualRowsErased(count: s.keys.count, estimatedRowHeight: 20, key: probes.read) { _, _ in
                    el().wFull().h(20)
                }
            }
            return col().key("scroll").sizeFull().scrollY(stickBottom: false).child(list)
        }
        rt.frame(at: 0)
        rt.settleAll()
        rt.frame(at: 0.01)
        probes.calls = []
        return rt
    }

    @Test func boundedPrefixProbesAndOnlyNewSuffixWithOrWithoutVersion() throws {
        let calls = Keys()
        let full = runtime(1_000, probes: calls, append: false)
        full.update(at: 0.05) { app, _ in app.keys.append("extra") }
        full.frame(at: 0.06)
        #expect(calls.calls == Array(0...1_000))
        for versioned in [false, true] {
            for count in [1, 2, 1_000, 20_000] {
                let rt = runtime(count, probes: calls, versioned: versioned)
                let old = try #require(rt.virtualLists.values.first)
                rt.update(at: 0.05) { app, _ in app.keys += ["a", "b", "c"] }
                rt.frame(at: 0.06)
                #expect(calls.calls.count < 30)
                let sentinels = Set([0, count / 2, count - 1])
                #expect(sentinels.isSubset(of: Set(calls.calls)))
                #expect(Array(calls.calls.filter { $0 >= count }) == [count, count + 1, count + 2])
                let new = try #require(rt.virtualLists.values.first)
                #expect(new.lastKeys.count == count + 3 && new.rowPlaces.index(of: "c") == count + 2)
                #expect(old.lastKeys.count == count && old.rowPlaces.index(of: "a") == nil)
                #expect(new.measuredByKey["r0"] == old.measuredByKey["r0"])
            }
        }
    }

    @Test func versionChangesShrinkAndDuplicateSuffixUseFullScan() throws {
        let calls = Keys()
        let rt = runtime(100, probes: calls)
        rt.update(at: 0.1) { app, _ in
            app.keys[20] = "new"
            app.keys.append("end")
            app.version += 1
        }
        rt.frame(at: 0.1)
        #expect(calls.calls == Array(0..<101))
        #expect(rt.virtualLists.values.first?.rowPlaces.index(of: "new") == 20)
        calls.calls = []
        rt.update(at: 0.2) { app, _ in app.keys.removeLast(3) }
        rt.frame(at: 0.2)
        #expect(calls.calls == Array(0..<98))
        rt.update(at: 0.3) { app, _ in app.keys += ["r5", "dup", "dup"] }
        rt.frame(at: 0.3)
        let list = try #require(rt.virtualLists.values.first)
        #expect(list.lastKeys.count == 101)
        #expect(list.rowPlaces.index(of: "r5") == 5)
        #expect(list.rowPlaces.index(of: "r5#dup1") == 98)
        #expect(list.rowPlaces.index(of: "dup") == 99)
        #expect(list.rowPlaces.index(of: "dup#dup1") == 100)
    }

    @Test func middleMismatchRepairsOnceAndLateMountDiagnosesUnprobedMismatch() {
        PerfWarn.$testLog.withValue(PerfWarn.WarningLog()) {
            let calls = Keys()
            let rt = runtime(1_000, probes: calls)
            for index in 0..<2 {
                let replacement = "changed-\(index)"
                rt.update(at: 0.1) { app, _ in
                    app.keys[500] = replacement
                    app.keys.append("end-\(index)")
                }
                rt.frame(at: 0.1)
                #expect(rt.virtualLists.values.first?.rowPlaces.index(of: replacement) == 500)
                #if DEBUG
                let log = PerfWarn.takeTestLog().filter { $0.contains("append-only") }
                #expect(log.count == (index == 0 ? 1 : 0))
                if let line = log.first {
                    #expect(line.contains("row 500") && line.contains(replacement) && line.contains("r500"))
                }
                #endif
            }
        }
        #if DEBUG
        PerfWarn.$testLog.withValue(PerfWarn.WarningLog()) {
            let rt = runtime(1_000, probes: Keys())
            rt.update(at: 0.1) { app, _ in
                app.keys[333] = "changed-333"
                app.keys.append("end")
            }
            rt.frame(at: 0.1)
            #expect(PerfWarn.takeTestLog().filter { $0.contains("append-only") }.isEmpty)
            rt.update(at: 0.2) { _, tx in tx.scrollToYF64("scroll", 333 * 20) }
            rt.frame(at: 0.2)
            rt.settleAll()
            let log = PerfWarn.takeTestLog().filter { $0.contains("append-only") }
            #expect(log.count == 1 && log.first?.contains("changed-333") == true)
        }
        #endif
    }

    @Test func appendedTilesRecomputeThePartialRowAfterASectionBreak() throws {
        let rt = Runtime(state: 8, viewport: Vec2(160, 180)) { count, _ -> El<Int> in
            let grid: El<Int> = col().key("tiles").wFull().virtualRowsAppendOnly()
                .virtualRowsVersion(1)
                .virtualGrid(count: count, cellSize: (40, 20), key: { _, i in "item-\(i)" }) { _, i in
                    el().wFull().h(i == 8 ? 47 : 20)
                }.virtualGridFullRows([2])
            return col().key("scroll").sizeFull().scrollY().child(grid)
        }
        _ = rt.frame(at: 0)
        rt.settleAll()
        let before = try #require(rt.virtualLists.values.first)
        #expect(before.lastKeys.count == 4)
        // Index 2 ends its own full row. The last tile is alone despite the
        // count being an exact multiple of the four columns.
        #expect(before.axis.row(of: 7) == 3)
        for (step, count) in [9, 12, 8].enumerated() {
            rt.update { value, _ in value = count }
            _ = rt.frame(at: Double(step + 1) / 10)
            rt.settleAll()
            let list = try #require(rt.virtualLists.values.first)
            #expect(list.lastKeys[3] == before.lastKeys[3])
            #expect(list.lastKeys.count == (count == 12 ? 5 : 4))
            #expect(list.measuredByKey.resolved(at: 3) == (count > 8 ? 47 : 20))
        }
    }

    @Test func appendToPartialGridRowRefreshesTileKeysAndMountsWithoutFullKeyScan() throws {
        let calls = Keys()
        let rt = runtime(9, probes: calls, grid: true)
        let previous = try #require(rt.virtualLists.values.first)
        #expect(previous.lastKeys.count == 3)
        rt.update(at: 0.1) { app, _ in app.keys += ["new-9", "new-10"] }
        rt.frame(at: 0.1)
        let added = try #require(rt.virtualLists.values.first)
        #expect(added.lastKeys.count == 3)
        #expect(added.axis.gridTiles.index(of: "new-10") == 10)
        #expect(rt.presented("new-10") != nil)
        #expect(added.lastKeys.last == previous.lastKeys.last)
        #expect(calls.calls.filter { $0 >= 9 } == [9, 10])
        let wide = runtime(2_000, probes: calls, grid: true)
        wide.update(at: 0.1) { app, _ in app.keys.append("tail") }
        wide.frame(at: 0.1)
        #expect(calls.calls.count < 80 && calls.calls.contains(2_000))
    }
}
