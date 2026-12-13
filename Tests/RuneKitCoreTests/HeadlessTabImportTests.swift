import Testing
import RuneHeadless

@Suite struct HeadlessTabImportTests {
    @Test func standaloneBuildersAndLaneHelpers() {
        struct App {
            var drag = TabDragState()
            var ids = ["a", "b"]
        }
        var model = App()
        model.drag.beginPress(index: 0, pinned: false, pitches: [120, 120], lo: 0, hi: 2)
        model.drag.updateDrag(along: TAB_DRAG_SLOP + 60, cross: 0)
        #expect(model.drag.targetIndex == 1)
        let strip = TabStrip<App>("s").dragState(model.drag, \App.drag)
            .tabs([TabStripItem("a", "A"), TabStripItem("b", "B")])
            .onReorder { state, from, to in
                applyTabReorder(&state.ids, from: from, to: to)
            }
        #expect(strip.build().keyId == "s-tablist")
        let tabs: Tabs<App> = tabsBuilder("t", orientation: .horizontal)
        #expect(tabs.tab(TabItem("a", "A")).buildTablist().keyId == "t-tablist")
        let commit: TabDragCommit = model.drag.finishDrag(cancelled: false)
        #expect(commit == .reorder(from: 0, to: 1))
        #expect(nextActiveAfterCloseID(model.ids, closedID: "a", activeID: "a") == "b")
    }
}
