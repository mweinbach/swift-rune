import Testing
@testable import Rune

@Suite("Tab entry into scrolled focus groups")
struct FocusTabViewTests {
    private func makeRuntime(selected: Int, negative: Bool = false, skipEdges: Bool = false,
                             enabled: Bool = true, nested: Bool = false) -> Runtime<Int> {
        let rt = Runtime<Int>(state: selected, viewport: Vec2(300, 460)) { selected, cx in
            cx.tabIntoView(enabled)
            let rows: [El<Int>] = (0..<10).map { i in
                el().key("row\(i)").size(300, 40).shrink(0).focusable(true)
                    .focusSelected(selected == i).tabIndex(negative && i != selected ? -1 : 0)
                    .inert(skipEdges && i == 3).disabled(skipEdges && i == 5)
            }
            let list: El<Int> = col().key("list").size(300, 100).scrollY()
                .role(.list).focusGroup().children(rows)
            let page: El<Int> = col().key("page").size(300, 400).scrollY().children([
                el().size(300, 150), list,
            ])
            return col().size(300, 460).children([
                el().key("before").size(80, 20).focusable(true),
                nested ? page : list,
                el().key("after").size(80, 20).focusable(true),
            ])
        }
        rt.tabVisitsControls = true
        _ = rt.frame(at: 0)
        rt.update(at: 0.01) { _, tx in tx.scrollToInstant("list", x: 0, y: 120) }
        _ = rt.frame(at: 0.02)
        #expect(rt.scrollOffset(forKey: "list").y == 120)
        return rt
    }

    private func checkEntry(_ rt: Runtime<Int>, first: Int, last: Int) {
        #expect(rt.keyDown(KeyEvent(key: .tab), at: 0.03))
        #expect(rt.focusedKey == "before")
        #expect(rt.keyDown(KeyEvent(key: .tab), at: 0.04))
        #expect(rt.focusedKey == "row\(first)")
        _ = rt.frame(at: 0.05)
        #expect(rt.scrollOffset(forKey: "list").y == 120)
        #expect(rt.keyDown(KeyEvent(key: .tab), at: 0.06))
        #expect(rt.focusedKey == "after")
        let back = KeyEvent(key: .tab, mods: Mods(shift: true))
        #expect(rt.keyDown(back, at: 0.07))
        #expect(rt.focusedKey == "row\(last)")
        #expect(rt.keyDown(back, at: 0.08))
        #expect(rt.focusedKey == "before")
    }

    @Test func enterAtFirstAndLastVisibleRovingMember() {
        checkEntry(makeRuntime(selected: 0), first: 3, last: 5)
        checkEntry(makeRuntime(selected: 9, negative: true), first: 3, last: 5)
        checkEntry(makeRuntime(selected: 0, nested: true), first: 3, last: 5)
        checkEntry(makeRuntime(selected: 0, skipEdges: true), first: 4, last: 4)
    }

    @Test func preserveVisibleSelectionAndRespectOptIn() {
        checkEntry(makeRuntime(selected: 4), first: 4, last: 4)
        let rt = makeRuntime(selected: 0, enabled: false)
        #expect(rt.keyDown(KeyEvent(key: .tab), at: 0.03))
        #expect(rt.keyDown(KeyEvent(key: .tab), at: 0.04))
        #expect(rt.focusedKey == "row0")
    }
}
