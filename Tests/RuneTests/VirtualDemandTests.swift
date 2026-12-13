import Testing
@testable import Rune

@Suite("Hidden virtual windows and selection accounting")
struct VirtualDemandTests {
    private struct Model {
        var hidden = false
        var ranges = [Range<Int>]()
    }

    private func list() -> Runtime<Model> {
        Runtime(state: Model(), viewport: Vec2(160, 100), pixelScale: 1) { state, _ in
            col().key("pane").sizeFull().hidden(state.hidden)
                .child(col().key("viewport").sizeFull().scrollY().child(
                    col().key("list").wFull().growth().virtualRows(
                        count: 2_000, estimatedRowHeight: 20, key: { _, i in "row-\(i)" },
                        build: { _, _ in el().wFull().h(20) })
                        .onVisibleRows { state, range in
                            state.ranges.append(range)
                            return false
                        }))
        }
    }

    @Test("An indexed list hidden mid-fill cannot rearm the scheduler or publish a zero range")
    func hiddenWhileFilling() throws {
        let rt = list()
        _ = rt.frame(at: 0)
        let path = try #require(rt.activeVirtualPaths.first)
        // The initial visible-range action is drained at the next frame.
        _ = rt.frame(at: 0.001)
        let reports = rt.state.ranges
        #expect(!reports.isEmpty)
        #expect(rt.virtualFill.isFilling)
        rt.update { state, tx in
            state.hidden = true
            tx.instant()
        }
        _ = rt.frame(at: 0.01)
        #expect(rt.virtualFill.phase == .idle)
        #expect(rt.virtualFill.armedWake == nil)
        #expect(!rt.lastVirtualFillWanted)
        // Retention can keep a stale demand bit on an out-of-view list.
        rt.virtualLists[path]?.wantsMoreFrames = true
        #expect(!rt.virtualListsNeedWindowUpdate())
        _ = rt.frame(at: 0.20)
        #expect(rt.state.ranges == reports)
        #expect(rt.animSources & AnimSource.virtualFill == 0)

        rt.update { state, tx in
            state.hidden = false
            tx.instant()
            tx.scrollToInstant("viewport", x: 0, y: 400)
        }
        for i in 1...8 { _ = rt.frame(at: 0.2 + Double(i) / 60) }
        let visible = try #require(rt.state.ranges.last)
        #expect(visible.lowerBound == 20)
        #expect(!visible.isEmpty)
        #expect(rt.virtualFill.phase == .idle)
    }

    @Test("Pinned text and its row storage count toward the retained-window budget")
    func pinAccounting() throws {
        let rt = list()
        _ = rt.frame(at: 0)
        let source = try #require(rt.virtualSelectionSources.values.first)
        let before = rt.virtualsEstimatedBytes
        let body = String(repeating: "ø", count: 20_000)
        source.pinnedRows.rows["row-500"] = text(body).key("row-500").selectable()
        let during = rt.virtualsEstimatedBytes
        #expect(during >= before + body.utf8.count)
        source.pinnedRows.rows.removeAll()
        #expect(rt.virtualsEstimatedBytes == before)
    }
}
