import Testing
@testable import Rune

@Suite("Dependencies of mounted and pinned virtual rows")
struct VirtualRowDependenciesTests {
    private final class Model {
        let cells = (0..<1_000).map(Tracked.init)
        let unrelated = Tracked(0)
        var calls = 0
        let bottom: Bool
        init(bottom: Bool) { self.bottom = bottom }
    }

    private func runtime(bottom: Bool = false) -> Runtime<Model> {
        let rt = Runtime(state: Model(bottom: bottom), viewport: Vec2(200, 120), pixelScale: 1) { state, _ in
            col().key("scroll").size(200, 120).scroll(stickBottom: state.bottom).child(
                region("rows") {
                    col().key("rows").wFull().selectionGroup(true).growth(.default).virtualOverscan(0, 0)
                        .virtualRows(state.cells.count, 20, key: { _, i in "r\(i)" }) { current, i in
                            current.calls += 1
                            return text("item \(current.cells[i].value)").key("text").h(20).selectable(true)
                        }
                }
            )
        }
        _ = rt.frame(at: 0)
        rt.settleAll()
        _ = rt.frame(at: 0)
        return rt
    }

    @Test func scrollOnlyMountsReplaceReadsAndUnrelatedWritesKeepRows() throws {
        let rt = runtime()
        let list = try #require(rt.virtualSelectionSources.values.first)
        let deferred = try #require(list.source?.deferredReads)
        #expect(deferred.count == list.mounted.count)
        let built = rt.state.calls
        let before = rt.memo.builds
        rt.update { state, _ in state.unrelated.value += 1 }
        _ = rt.frame(at: 0.01)
        #expect(rt.memo.builds == before)
        #expect(rt.state.calls == built)
        #expect(rt.memo.observesTrackedCell(rt.state.cells[0].id))

        rt.wheel(WheelEvent(dx: 0, dy: -800), at: Vec2(100, 50), now: 0.02)
        _ = rt.frame(at: 0.02)
        let moved = try #require(rt.virtualSelectionSources[list.listPath])
        let first = moved.mounted.lowerBound
        #expect(first > 20)
        #expect(moved.source?.deferredReads === deferred)
        #expect(!rt.memo.observesTrackedCell(rt.state.cells[0].id))
        #expect(rt.memo.observesTrackedCell(rt.state.cells[first].id))
        #expect(deferred.count == moved.mounted.count)
        rt.update { state, _ in state.cells[0].value = 1111 }
        _ = rt.frame(at: 0.03)
        #expect(rt.memo.builds == before)
        rt.update { state, _ in state.cells[first].value = 2222 }
        _ = rt.frame(at: 0.04)
        #expect(rt.memo.builds == before + 1)
        #expect(rt.elements().contains { $0.text == "item 2222" })
    }

    @Test func copyProbesAreTransientAndSelectionPinsKeepOnlyTheEnds() throws {
        let rt = runtime()
        let list = try #require(rt.virtualSelectionSources.values.first)
        let deferred = try #require(list.source?.deferredReads)
        let count = deferred.count
        for i in 100..<200 {
            _ = rt.offscreenRowElement(source: list, at: i)
        }
        #expect(deferred.count == count)
        #expect(!rt.memo.observesTrackedCell(rt.state.cells[199].id))
        rt.update { _, tx in tx.selectAllText("rows") }
        _ = rt.frame(at: 0.01)
        let selected = try #require(rt.virtualSelectionSources[list.listPath])
        #expect(rt.virtualSelectionPinnedRows(list.listPath).contains("r999"))
        _ = rt.offscreenRowElement(source: selected, at: 999)
        #expect(deferred.count == selected.mounted.count + 1)
        #expect(rt.memo.observesTrackedCell(rt.state.cells[999].id))
        rt.update { _, tx in tx.clearTextSelection() }
        _ = rt.frame(at: 0.02)
        #expect(rt.virtualSelectionPinnedRows(list.listPath).isEmpty)
        #expect(!rt.memo.observesTrackedCell(rt.state.cells[999].id))
        #expect(deferred.count == selected.mounted.count)
    }

    @Test func upwardRemountsRemainBoundedAndCulledSignalsCannotInvalidateTheView() throws {
        let rt = runtime(bottom: true)
        let list = try #require(rt.virtualSelectionSources.values.first)
        let deferred = try #require(list.source?.deferredReads)
        #expect(deferred.snapshot[999] != nil)
        let rebuilds = rt.stats.rebuilds
        let mounts = rt.stats.remounts
        for step in 1...30 {
            let t = Double(step) / 60
            rt.wheel(WheelEvent(dx: 0, dy: 200), at: Vec2(100, 60), now: t)
            _ = rt.frame(at: t)
            let live = try #require(rt.virtualSelectionSources[list.listPath])
            #expect(deferred.count <= live.mounted.count + rt.virtualSelectionPinnedRows(list.listPath).count)
        }
        #expect(rt.stats.rebuilds == rebuilds)
        #expect(rt.stats.remounts > mounts)
        rt.state.cells[999].touch()
        #expect(deferred.snapshot[999] == nil)
        #expect(!rt.memo.hasInvalidatedReads(against: [:]))
    }
}
