import Testing
@testable import Rune

@MainActor
@Suite("Selection from group whitespace")
struct SelectionGroupSpaceTests {
    private typealias Doc = Runtime<Int>
    private let first = "Alpha beta gamma"
    private let second = "Delta epsilon zeta"

    private func make(_ body: @escaping () -> El<Int>) -> Doc {
        let rt = Doc(state: 0, viewport: Vec2(320, 240), pixelScale: 1) { _, _ in body() }
        _ = rt.frame(at: 0)
        return rt
    }

    private func document() -> Doc {
        make { [first, second] in
            col().key("doc").sizeFull().p(24).gap(20).selectionGroup()
                .child(text(first).key("p1").selectable())
                .child(text(second).key("p2").selectable())
        }
    }

    private func center(_ rt: Doc, _ key: String) throws -> Vec2 {
        let r = try #require(rt.element(byKey: key)?.rect)
        return Vec2(r[0] + r[2] / 2, r[1] + r[3] / 2)
    }

    private func drag(_ rt: Doc, from: Vec2, to: Vec2, time: Double) {
        rt.pointerDown(at: from, at: time)
        rt.pointerMove(to: to, at: time + 0.01)
        rt.pointerUp(at: to, at: time + 0.02)
    }

    @Test func horizontalPaddingAndOuterMargins() throws {
        let rt = document()
        let a = try center(rt, "p1")
        let b = try center(rt, "p2")
        rt.pointerDown(at: Vec2(8, a.y), at: 0.1)
        #expect(rt.textSelection() == nil)
        #expect(!rt.selectionState.coordinator.phase.isDragging)
        #expect(!rt.observePointer(at: Vec2(11, a.y), at: 0.11))
        #expect(rt.textSelection() == nil)
        #expect(rt.observePointer(at: b, at: 0.12))
        rt.pointerUp(at: b, at: 0.13)
        let copied = try #require(rt.selectedText())
        #expect(copied.hasPrefix(first + "\n"))
        #expect(copied.count > first.count + 1)
        #expect(!rt.virtualSelectionBackward())
        rt.pointerDown(at: Vec2(312, a.y), at: 1)
        #expect(rt.selectedText() == nil)
        rt.pointerUp(at: Vec2(26, a.y), at: 1.1)
        #expect(rt.selectedText()?.hasSuffix("gamma") == true)
        #expect(rt.virtualSelectionBackward())
        drag(rt, from: Vec2(a.x, 7), to: Vec2(310, b.y), time: 2)
        #expect(rt.selectedText() == first + "\n" + second)
        drag(rt, from: Vec2(b.x, b.y + 36), to: Vec2(3, a.y), time: 3)
        #expect(rt.selectedText() == first + "\n" + second)
        #expect(rt.virtualSelectionBackward())
    }

    @Test func gapPicksNearestBandAndBareClickDoesNotPlaceCaret() throws {
        let rt = document()
        let p = try #require(rt.element(byKey: "p1")?.rect)
        let gapTop = p[1] + p[3]
        let a = try center(rt, "p1"), b = try center(rt, "p2")
        drag(rt, from: Vec2(70, gapTop + 17), to: Vec2(312, b.y), time: 0.1)
        #expect(rt.selectedText() == second)
        drag(rt, from: Vec2(70, gapTop + 3), to: Vec2(5, a.y), time: 1)
        #expect(rt.selectedText() == first)
        #expect(rt.virtualSelectionBackward())
        rt.pointerDown(at: Vec2(70, gapTop + 11), at: 2)
        rt.pointerUp(at: Vec2(73, gapTop + 12), at: 2.1)
        #expect(rt.textSelection() == nil)
    }

    @Test func whitespaceDoesNotTakeFocusAwayFromScrollView() throws {
        let rt = make {
            col().key("scroll").sizeFull().scroll(stickBottom: false).focusable()
                .child(col().key("doc").wFull().h(260).p(24).selectionGroup()
                    .child(text("first").selectable()))
        }
        rt.pointerDown(at: Vec2(10, 110), at: 0.1)
        rt.pointerUp(at: Vec2(11, 113), at: 0.2)
        #expect(rt.textSelection() == nil)
        #expect(rt.focusedKey == "scroll")
    }

    @Test func fingerAndNonPrimaryPressCannotArmEmptySpace() throws {
        let rt = document()
        let a = try center(rt, "p1"), b = try center(rt, "p2")
        let from = Vec2(8, a.y)
        rt.touchDown(id: 91, at: from, time: 0.1)
        rt.touchMove(id: 91, at: b, time: 0.12)
        rt.touchUp(id: 91, at: b, time: 0.15)
        #expect(rt.textSelection() == nil)
        rt.pointerDown(at: from, button: .secondary, at: 1)
        rt.pointerMove(to: b, at: 1.1)
        rt.pointerUp(at: b, button: .secondary, at: 1.2)
        #expect(rt.textSelection() == nil)
    }

    @Test func innermostGroupAndBlockedControls() throws {
        let rt = make {
            col().sizeFull().selectionGroup()
                .child(text("outer").key("outside").selectable())
                .child(col().key("nest").wFull().h(96).p(16).selectionGroup()
                    .child(text("inside").key("inside").selectable()))
                .child(row().key("control").size(150, 20).focusable())
                .child(row().key("blocked").size(150, 20).role(.button))
                .child(row().key("disabled").size(150, 20).selectionEnabled(false))
                .child(text("tail").key("tail").selectable())
        }
        let inside = try center(rt, "inside"), tail = try center(rt, "tail")
        drag(rt, from: Vec2(6, inside.y), to: tail, time: 0.1)
        #expect(rt.selectedText() == "inside")
        for (i, name) in ["control", "blocked", "disabled"].enumerated() {
            let point = try center(rt, name)
            drag(rt, from: point, to: tail, time: 1 + Double(i))
            #expect(rt.selectedText() == nil)
        }
        let empty = make { col().sizeFull().selectionGroup() }
        drag(empty, from: Vec2(3, 6), to: tail, time: 0.1)
        #expect(empty.selectedText() == nil)
    }

    @Test func listMarkerArmsFromTheFirstBodyByte() throws {
        let rt = make {
            col().sizeFull().selectionGroup().role(.list)
                .child(row().wFull().role(.listItem)
                    .child(text("•").w(24).key("marker").role("list-marker"))
                    .child(text("first word").key("body").selectable()))
        }
        let m = try center(rt, "marker")
        rt.pointerDown(at: m, at: 0.1)
        rt.pointerUp(at: m, at: 0.15)
        #expect(rt.textSelection() == nil)
        rt.pointerDown(at: m, at: 0.3)
        rt.pointerUp(at: m, at: 0.35)
        #expect(rt.selectedText()?.hasPrefix("first") == true)
        drag(rt, from: m, to: Vec2(310, m.y), time: 1)
        #expect(rt.selectedText() == "first word")
    }
}
