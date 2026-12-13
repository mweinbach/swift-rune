import Testing
@testable import Rune

@Suite("Roving keyboard focus over unmounted virtual rows")
struct VirtualFocusGroupTests {
    private struct Model {
        var pressed: [Int] = []
        var labels: [String] = (0..<200).map { "Item \($0)" }
    }

    private func make(_ role: ElementRole = .listbox, headers: Bool = false,
                      groupFocus: Bool = false, follows: Bool = false,
                      manual: Bool = false, exceptions: Set<Int> = []) -> Runtime<Model> {
        var model = Model()
        model.labels[0] = "Alpha"
        model.labels[120] = "Quartz"
        model.labels[150] = "Zephyr"
        model.labels[175] = "Zenith"
        let skipped: Set<Int> = headers ? [0, 5, 149, 199] : []
        if headers {
            model.labels[149] = "Z-Header"
            model.labels[150] = "Item 150"
            model.labels[151] = "Zebra"
        }
        let rt = Runtime(state: model, viewport: Vec2(240, 120)) { state, _ in
            var list: El<Model> = col().key("list").wFull().growth()
            if !groupFocus { list = list.role(role).focusGroup() }
            if follows { list = list.focusFollows() }
            if manual { list = list.noFocusFollows() }
            list = list.virtualRows(count: state.labels.count, estimatedRowHeight: 24,
                key: { _, i in "row-\(i)" }, build: { state, i in
                    var item: El<Model> = el().wFull().h(24).label(state.labels[i])
                    if skipped.contains(i) { return item }
                    item = item.role(role == .tabList ? .tab : .option).focusable(true)
                    if follows || manual { item = item.onPress { $0.pressed.append(i) } }
                    if exceptions.contains(i) { item = item.noFocusFollows() }
                    return item
                }).virtualOverscan(0, 0)
            if groupFocus {
                list = list.virtualRowLabelsErased { $0.downcast(Model.self).labels[$1] }
            } else {
                list = list.virtualRowLabels { $0.labels[$1] }
            }
            var box: El<Model> = col().wFull().h(120)
            if groupFocus { box = box.key("group").role(role).focusGroup().focusable(true) }
            return box.child(col().key("vp").wFull().h(120).scrollY().child(list))
        }
        _ = rt.frame(at: 0)
        let first = groupFocus ? "group" : headers ? "row-1" : "row-0"
        rt.update { _, tx in tx.focus(first, ring: true) }
        _ = rt.frame(at: 0)
        #expect(rt.focusedKey == first)
        return rt
    }

    private func move(_ rt: Runtime<Model>, _ key: Key, _ expected: Int, _ now: inout Double,
                      sourceLocation: SourceLocation = #_sourceLocation) {
        now += 0.016
        let handled = rt.keyDown(KeyEvent(key: key), at: now)
        _ = rt.frame(at: now)
        let target = "row-\(expected)"
        #expect(handled, "\(key) was not handled", sourceLocation: sourceLocation)
        #expect(rt.focusedKey == target, "\(key), expected \(target)", sourceLocation: sourceLocation)
        if let row = rt.element(byKey: target) {
            #expect(row.rect[1] >= -0.5 && row.rect[1] + row.rect[3] <= 120.5,
                    "\(key), \(target) is outside the viewport at \(row.rect)", sourceLocation: sourceLocation)
        } else {
            Issue.record("\(key) did not mount \(target)", sourceLocation: sourceLocation)
        }
        #expect((rt.virtualLists.values.first?.lastMountedRange.count ?? 200) < 20,
                sourceLocation: sourceLocation)
    }

    @Test func navigationCrossesTheMountedRangeAndSearchesAllLabels() {
        let rt = make()
        var now = 0.0
        #expect(rt.element(byKey: "row-199") == nil)
        move(rt, .end, 199, &now)
        move(rt, .home, 0, &now)
        for (key, index) in [(Key.pageDown, 4), (.pageDown, 8), (.pageDown, 12), (.pageUp, 8), (.pageUp, 4)] {
            move(rt, key, index, &now)
        }
        move(rt, .home, 0, &now)
        for i in 1...6 { move(rt, .arrowDown, i, &now) }
        for i in (0..<6).reversed() { move(rt, .arrowUp, i, &now) }
        move(rt, .text("z"), 150, &now)
        move(rt, .text("z"), 175, &now)
        move(rt, .home, 0, &now)
        move(rt, .text("z"), 150, &now)
        move(rt, .text("e"), 150, &now)
        move(rt, .text("n"), 175, &now)
    }

    @Test func wrapAndClampAtTheLogicalEnds() {
        var now = 0.0
        let wrap = make()
        move(wrap, .arrowUp, 199, &now)
        move(wrap, .arrowDown, 0, &now)
        let clamped = make(.list)
        move(clamped, .arrowUp, 0, &now)
        move(clamped, .end, 199, &now)
        move(clamped, .arrowDown, 199, &now)
        move(clamped, .home, 0, &now)
        for i in 1...6 { move(clamped, .arrowDown, i, &now) }
    }

    @Test func skipHeadersDuringArrowsAndSearchAndActivateOnlyLandedControls() {
        let rt = make(headers: true, follows: true)
        var now = 0.0
        move(rt, .end, 198, &now)
        move(rt, .home, 1, &now)
        #expect(rt.state.pressed == [198, 1])
        for i in 2...4 { move(rt, .arrowDown, i, &now) }
        move(rt, .arrowDown, 6, &now)
        move(rt, .text("z"), 151, &now)
        #expect(rt.state.pressed == [198, 1, 2, 3, 4, 6, 151])
    }

    @Test func ancestorGroupAndErasedLabels() {
        let rt = make(groupFocus: true)
        var now = 0.0
        move(rt, .end, 199, &now)
        rt.update { _, tx in tx.focus("group", ring: true) }
        _ = rt.frame(at: now)
        move(rt, .text("q"), 120, &now)
        rt.update { _, tx in tx.focus("group", ring: true) }
        _ = rt.frame(at: now)
        move(rt, .arrowDown, 0, &now)
    }

    @Test func manualTabsAndPerItemOverrides() {
        var now = 0.0
        let manual = make(.tabList, manual: true)
        move(manual, .arrowDown, 1, &now)
        move(manual, .end, 199, &now)
        #expect(manual.state.pressed.isEmpty)
        move(manual, .enter, 199, &now)
        #expect(manual.state.pressed == [199])
        let mixed = make(follows: true, exceptions: [1, 199])
        move(mixed, .arrowDown, 1, &now)
        #expect(mixed.state.pressed.isEmpty)
        move(mixed, .arrowDown, 2, &now)
        move(mixed, .end, 199, &now)
        #expect(mixed.state.pressed == [2])
        move(mixed, .arrowUp, 198, &now)
        move(mixed, .home, 0, &now)
        #expect(mixed.state.pressed == [2, 198, 0])
    }
}
