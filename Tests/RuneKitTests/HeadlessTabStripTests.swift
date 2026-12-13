import Foundation
import Rune
import RuneKit
import Testing

@MainActor
@Suite("Headless tab selection, lane geometry and keyboard routes")
struct HeadlessTabStripTests {
    @Test func closingAndNeighborChoice() {
        #expect(nextActiveAfterClose(count: 1, closed: 0, active: 0) == nil)
        #expect(nextActiveAfterClose(count: 3, closed: 1, active: nil) == nil)
        for (closed, active, next) in [(0, 0, 0), (1, 1, 1), (2, 2, 1), (0, 2, 1), (2, 0, 0)] {
            #expect(nextActiveAfterClose(count: 3, closed: closed, active: active) == next)
        }
        let ids = ["a", "b", "c", "d"]
        #expect(nextActiveAfterCloseID(ids, closedID: "b", activeID: "b") == "c")
        #expect(nextActiveAfterCloseID(ids, closedID: "d", activeID: "d") == "c")
        #expect(nextActiveAfterCloseID(ids, closedID: "a", activeID: "c") == "c")
        #expect(nextActiveAfterCloseID(["only"], closedID: "only", activeID: "only") == nil)
        #expect(nextEnabledAfterClose(count: 4, closed: 1, active: 1) { $0 == 2 } == 2)
        #expect(nextEnabledAfterClose(count: 3, closed: 1, active: 1) { $0 == 2 } == 0)
        #expect(nextEnabledAfterClose(count: 2, closed: 0, active: 0) { $0 == 1 } == nil)
        #expect(selectTabIndex(count: 3, requested: 7) { $0 == 0 } == 1)
        #expect(selectTabIndex(count: 3, requested: 1) { _ in true } == nil)
    }

    @Test func groupsOccupyDisjointLanes() {
        var ranges = [4..<7, 0..<5, 10..<10]
        normalizeGroupRanges(&ranges, pinned: 2, count: 6)
        #expect(ranges == [2..<5, 5..<6, 6..<6])
        for (i, expected) in [0..<2, 0..<2, 2..<3, 3..<5, 3..<5, 5..<6].enumerated() {
            #expect(tabPartitionForGroups(index: i, count: 6, pinned: 2, isPinned: i < 2,
                                          groupRanges: [3..<5]) == expected)
        }
        let units = [0..<1, 1..<3, 3..<4, 4..<7]
        let groups = [false, true, false, true]
        let move = groupReorderDestination(unitIndex: 1, toUnit: 3, groupIndex: 0,
            range: 1..<3, unitRanges: units, unitIsGroup: groups)
        #expect(move.tab == 5 && move.group == 1)
        let back = groupReorderDestination(unitIndex: 3, toUnit: 0, groupIndex: 1,
            range: 4..<7, unitRanges: units, unitIsGroup: groups)
        #expect(back.tab == 0 && back.group == 0)
        var items = ["a", "b", "c", "d"]
        #expect(applyTabReorder(&items, from: 0, to: 2))
        #expect(items == ["b", "c", "a", "d"])
        #expect(applyGroupReorder(&items, from: 1..<3, to: 0))
        #expect(items == ["c", "a", "b", "d"])
        #expect(!applyGroupReorder(&items, from: 1..<7, to: 0))
        #expect(!applyTabReorder(&items, from: 0, to: 0))
    }

    @Test func variablePitchesAndReservedGroupRoom() {
        let pitch: [Float] = [80, 120, 60]
        let limits = laneDeltaBounds(pitch, index: 1, lo: 0, hi: 3)
        #expect(limits.min == -80 && limits.max == 60)
        for (from, distance, expected) in [(0, 59, 0), (0, 60, 1), (0, 150, 2), (2, -59, 2), (2, -60, 1)] {
            let slot = resolveReorderSlot(pitch, index: from, lo: 0, hi: 3, along: Float(distance))
            #expect(slot.to == expected)
            #expect(slot.delta == Float(distance))
        }
        for (distance, expected) in [(0, 1), (95, 1), (96, 2), (300, 3)] {
            #expect(landingSlotAlong([36, 100, 100], roomBefore: [0, 10, 0],
                                     pinned: 1, along: Float(distance)) == expected)
        }
        #expect(shrinkTabWidth(available: 250, unpinned: 2, pinned: 1, pinnedWidth: 36,
                              minWidth: 28, maxWidth: 224, gap: 6) == 101)
        #expect(clampTabWidth(500, minWidth: 40, maxWidth: 200) == 200)
        #expect(clampTabWidth(10, minWidth: 80, maxWidth: 40) == 80)
        let auto = tabStripDragAutoScroll(pointerAlong: 98, viewportStart: 0, viewportExtent: 100,
                                          scrollOffset: 5, maxScroll: 220, dt: 0.016)
        #expect(auto == computeAutoScrollAxis(98, viewportStart: 0, viewportExtent: 100,
                                             scrollOffset: 5, maxScroll: 220, dt: 0.016))
        #expect(auto != nil)
    }

    @Test func dragSlopFrozenLaneTearOutAndSwallow() {
        var drag = Headless.TabDragState()
        let pitch: [Float] = [40, 100, 100, 100]
        drag.setHovered("a")
        drag.widthLock = 101
        drag.beginPress(index: 1, pinned: false, pitches: pitch, lo: 1, hi: 4)
        drag.updateDrag(along: 2, cross: 1, cancelCross: 40)
        #expect(!drag.isDragging)
        drag.updateDrag(along: 65, cross: 0, cancelCross: 40)
        #expect(drag.isDragging)
        #expect(drag.draggedIndex == 1)
        #expect(drag.targetIndex == 2)
        drag.updateDrag(along: -120, cross: 0, cancelCross: 40)
        #expect(drag.targetIndex == 1)
        drag.updateDrag(along: 180, cross: 0)
        drag.updateDrag(along: .nan, cross: 0)
        #expect(drag.finishDrag(cancelled: false) == .reorder(from: 1, to: 3))
        #expect(drag.hovered == "a" && drag.widthLock == 101)
        #expect(!drag.isDragging)
        let swallow = drag.takeSwallowClick()
        #expect(swallow)
        let duplicate = drag.takeSwallowClick()
        #expect(!duplicate)
        drag.beginPress(index: 1, pinned: false, pitches: pitch, lo: 1, hi: 4)
        drag.updateDrag(along: 80, cross: 60, cancelCross: 40)
        #expect(drag.targetIndex == nil)
        #expect(drag.finishDrag(cancelled: false) == .cancelled(from: 1))
        drag.beginPress(index: 0, pinned: true, pitches: pitch, lo: 1, hi: 4)
        #expect(!drag.shouldSwallowClick)
        #expect(drag.phase == .idle)
    }

    private final class Driver<S> {
        let rt: Runtime<S>
        var now = 0.0
        init(_ rt: Runtime<S>) {
            self.rt = rt
            frame()
        }

        func step() -> Double { now += 0.016; return now }
        func frame() { _ = rt.frame(at: step()) }

        func focus(_ key: String) {
            rt.update(at: step()) { _, tx in tx.focus(key, ring: true) }
            frame()
        }
        func press(_ key: Key, _ mods: Mods = .none) {
            _ = rt.keyDown(KeyEvent(key: key, mods: mods), at: step())
            frame()
        }
        func click(_ key: String) throws {
            let p = try rt.findClickPoint(key)
            rt.pointerDown(at: p, at: step())
            rt.pointerUp(at: p, at: step())
            frame()
        }
        func node(_ key: String) throws -> [String: Any] {
            func find(_ node: [String: Any]) -> [String: Any]? {
                if node["key"] as? String == key { return node }
                for child in node["children"] as? [[String: Any]] ?? [] {
                    if let hit = find(child) { return hit }
                }
                return nil
            }
            let tree = try JSONSerialization.jsonObject(with: Data(rt.accessibilityJSON(pretty: false).utf8))
            return try #require(find((tree as? [String: Any]) ?? [:]), "Missing \(key)")
        }
    }

    private struct Model {
        var ids = ["pin", "Alpha", "Beta"]
        var selected = 1
        var closes: [String] = []
        var selections: [Int] = []
        var drag = Headless.TabDragState()
    }

    private func strip(vertical: Bool = false, closeStop: Bool = true) -> Driver<Model> {
        let lens = Headless.Lens(\Model.drag)
        let reorder = Headless.TabReorderHandler { (state: inout Model, from, to, _) in
            if applyTabReorder(&state.ids, from: from, to: to) { state.selected = to }
        }
        let rt = Runtime(state: Model(), viewport: Vec2(320, 126), pixelScale: 1) { state, _ in
            var strip = Headless.TabStrip<Model>("docs").label("Open documents")
                .orientation(vertical ? .vertical : .horizontal)
                .selected(state.selected).closeTabStop(closeStop).defaultPitch(88)
                .dragStateLens(state.drag, lens).cancelOutsideCross(30)
                .onSelectHandler(.new { (s: inout Model, i, _, _) in
                    s.selected = i
                    s.selections.append(i)
                })
                .onCloseHandler(.new { (s: inout Model, _, id, _) in s.closes.append(id) })
                .onReorderHandler(reorder)
                .renderTab { info in
                    row().size(88, 32)
                        .child(text(info.label).w(50))
                        .description(info.dragging ? "Moving" : (info.dropTarget ? "Target" : "Idle"))
                }
                .renderClose { _ in row().size(16, 16).child(text("x")) }
            for id in state.ids {
                strip = strip.tab(Headless.TabStripItem(id, id).pinned(id == "pin")
                    .closable(id != "pin").pitch(vertical ? 32 : 88))
            }
            return strip.build()
        }
        return Driver(rt)
    }

    @Test func closeActionsAndPinnedKeyboardReorder() throws {
        let d = strip()
        let rt = d.rt
        let list = try d.node("docs-tablist")
        #expect(list["role"] as? String == "tablist")
        #expect(list["orientation"] as? String == "horizontal")
        let close = try d.node("docs-close-1")
        #expect(close["role"] as? String == "button")
        #expect(close["name"] as? String == "Close Alpha")
        #expect((close["actions"] as? [String])?.contains("focus") == true)
        d.press(.tab)
        #expect(rt.focusedKey == "docs-tab-1")
        d.press(.arrowRight, Mods(alt: true))
        #expect(rt.state.ids == ["pin", "Beta", "Alpha"])
        #expect(rt.state.selected == 2)
        d.press(.arrowLeft, Mods(alt: true))
        d.press(.arrowLeft, Mods(alt: true))
        #expect(rt.state.ids == ["pin", "Alpha", "Beta"])
        #expect(rt.state.selected == 1)
        try d.click("docs-close-2")
        #expect(rt.state.closes == ["Beta"])
        #expect(rt.state.selections.isEmpty)
        let closeOff = try strip(closeStop: false).node("docs-close-1")
        #expect((closeOff["actions"] as? [String])?.contains("focus") != true)
    }

    @Test func verticalDragAndKeyboardReorder() throws {
        let d = strip(vertical: true)
        let rt = d.rt
        d.focus("docs-tab-1")
        d.press(.arrowDown, Mods(alt: true))
        #expect(rt.state.ids == ["pin", "Beta", "Alpha"])
        let first = try rt.findClickPoint("docs-tab-1")
        let target = Vec2(first.x, first.y + 32)
        rt.pointerDown(at: first, at: d.step())
        rt.pointerMove(to: target, at: d.step())
        d.frame()
        #expect(rt.state.drag.targetIndex == 2)
        #expect(rt.state.drag.draggedIndex == 1)
        rt.pointerUp(at: target, at: d.step())
        d.frame()
        #expect(rt.state.ids == ["pin", "Alpha", "Beta"])
        #expect(rt.state.selections.isEmpty)
        try d.click("docs-tab-1")
        #expect(rt.state.selections == [1])
    }

    @Test func manualAndHorizontalArrowsConsumeOnlyTheirAxis() {
        for vertical in [false, true] {
            let rt = Runtime(state: 0, viewport: Vec2(260, 146), pixelScale: 1) { value, _ in
                let tabs: Headless.Tabs<Int> = tabsBuilder("m", orientation: vertical ? .vertical : .horizontal)
                return tabs.activation(.manual).wrap(false).selected(value)
                    .tabs([.init("a", "Alpha"), .init("b", "Beta").disabled(true), .init("c", "Gamma")])
                    .renderTab { row().size(64, 24).child(text($0.label)) }
                    .onSelect { s, i, _ in s = i }
                    .build()
            }
            let d = Driver(rt)
            d.focus("m-tab-0")
            d.press(vertical ? .arrowDown : .arrowRight)
            #expect(rt.focusedKey == "m-tab-2")
            #expect(rt.state == 0)
            d.press(vertical ? .arrowRight : .arrowUp)
            d.press(vertical ? .arrowLeft : .arrowDown)
            d.press(vertical ? .arrowDown : .arrowRight)
            #expect(rt.focusedKey == "m-tab-2")
            #expect(rt.state == 0)
            d.press(.text(" "))
            #expect(rt.state == 2)
            d.press(.home)
            #expect(rt.focusedKey == "m-tab-0")
            #expect(rt.state == 2)
            d.press(.enter)
            #expect(rt.state == 0)
            d.press(.end)
            #expect(rt.focusedKey == "m-tab-2")
        }
    }

    @Test func explicitTriggerKeysLabelPanelsAndUnselectedTablistOmitsDanglingControls() throws {
        let rt = Runtime(state: 0, viewport: Vec2(260, 146), pixelScale: 1) { selected, _ in
            let parts = Headless.Tabs<Int>("custom").selected(selected)
                .tab(.init("a", "").trigger(row().key("a").label("Alpha custom").size(64, 24))
                       .panel(col().size(100, 24).child(text("Alpha body"))))
                .tab(.init("b", "").trigger(row().key("b").label("Beta custom").size(64, 24))
                       .panel(col().size(100, 24).child(text("Beta body"))))
                .onSelect { s, i, _ in s = i }.buildParts()
            let list = Headless.Tabs<Int>("other").selectedOpt(nil)
                .tab(.init("x", "One").trigger(row().size(50, 24)))
                .tab(.init("y", "Two").trigger(row().size(50, 24)).controls("a"))
                .buildTablist()
            var body = col().gap(8).child(parts.tablist)
            if let panel = parts.panel { body = body.child(panel) }
            return body.child(list)
        }
        let d = Driver(rt)
        let tab = try d.node("a")
        #expect(tab["controls"] as? [String] == ["custom-panel-0"])
        let panel = try d.node("custom-panel-0")
        #expect(panel["role"] as? String == "tabpanel")
        #expect(panel["name"] as? String == "Alpha custom")
        let first = try d.node("other-tab-0")
        #expect((first["states"] as? [String])?.contains("selected") != true)
        #expect(first["controls"] == nil)
        let second = try d.node("other-tab-1")
        #expect(second["controls"] as? [String] == ["a"])
        d.focus("a")
        d.press(.arrowRight)
        #expect(rt.focusedKey == "b")
        #expect(rt.state == 1)
        let next = try d.node("custom-panel-1")
        #expect(next["name"] as? String == "Beta custom")
    }
}
