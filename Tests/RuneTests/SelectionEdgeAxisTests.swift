import Testing
@testable import Rune

@MainActor
@Suite("Held selection across horizontal scroll edges")
struct SelectionEdgeAxisTests {
    private let code = "let value = some_function(first_argument, second_argument, third_argument);"
    typealias Doc = Runtime<Int>

    private func make(_ direction: Direction, overflow: Bool = false, both: Bool = false) -> Doc {
        let rt = Doc(state: 1, viewport: Vec2(200, 120), pixelScale: 1) { [code] _, _ in
            let line: El<Int> = text(code).font(TextStyle(size: 14, weight: 400)).h(40).selectable().key("line")
            let inner = col().key("inner").dir(direction).wFull().h(40).scrollX().child(line)
            if both {
                return col().sizeFull().key("inner").scrollXY().child(line)
                    .child(col().w(100).h(overflow ? 400 : 10))
            }
            return col().sizeFull().key("outer").scroll(stickBottom: false).child(inner)
                .child(col().wFull().h(overflow ? 400 : 10))
        }
        _ = rt.frame(at: 0)
        _ = rt.frame(at: 0.1)
        return rt
    }

    @Test(arguments: [Direction.ltr, .rtl])
    func heldInCornerRunsToBothEnds(flow: Direction) throws {
        let rt = make(flow)
        let maximum = try #require(rt.scrollMaxF64(forKey: "inner")?.x)
        #expect(maximum > 100)
        #expect(rt.scrollMaxF64(forKey: "outer")?.y == 0)
        let reverse = flow == .rtl
        var t = 0.12
        func tick() {
            t += 1 / 60
            _ = rt.frame(at: t)
        }
        let past = Vec2(reverse ? -100 : 300, -40)
        rt.pointerDown(at: Vec2(reverse ? 199.5 : 0.5, 20), at: t)
        tick()
        rt.pointerMove(to: past, at: t)
        tick()
        for _ in 0..<10 {
            let before = try #require(rt.scrollOffsetF64(forKey: "inner")?.x)
            let caret = try #require(rt.selectionState.coordinator.phase.selection?.focus)
            tick()
            #expect((rt.scrollOffsetF64(forKey: "inner")?.x ?? -1) > before)
            let next = try #require(rt.selectionState.coordinator.phase.selection?.focus)
            #expect(reverse ? next <= caret : next >= caret)
        }
        for _ in 0..<240 where rt.hasActiveSelectableEdgeScroll { tick() }
        #expect(rt.scrollOffsetF64(forKey: "inner")?.x == maximum)
        #expect(!rt.hasActiveSelectableEdgeScroll)
        rt.pointerUp(at: past, at: t)
        tick()
        #expect(rt.selectedText() == code)
        let back = Vec2(reverse ? 300 : -100, 160)
        rt.pointerDown(at: Vec2(reverse ? 4 : 196, 20), at: t)
        tick()
        rt.pointerMove(to: back, at: t)
        tick()
        for _ in 0..<10 {
            let before = try #require(rt.scrollOffsetF64(forKey: "inner")?.x)
            tick()
            #expect((rt.scrollOffsetF64(forKey: "inner")?.x ?? maximum) < before)
        }
        rt.pointerUp(at: back, at: t)
        #expect(!rt.hasActiveSelectableEdgeScroll)
    }

    @Test(arguments: [false, true])
    func verticalMotionTakesPriorityWhenThereIsRoom(both: Bool) {
        let rt = make(.ltr, overflow: true, both: both)
        let vertical = both ? "inner" : "outer"
        #expect(rt.scrollMax64(forKey: vertical).y > 0)
        #expect(rt.scrollMax64(forKey: "inner").x > 100)
        rt.pointerDown(at: Vec2(10, 20), at: 0.2)
        rt.pointerMove(to: Vec2(300, 155), at: 0.21)
        for i in 1...5 { _ = rt.frame(at: 0.21 + Double(i) / 60) }
        #expect((rt.scrollOffsetF64(forKey: vertical)?.y ?? 0) > 0)
        #expect(rt.scrollOffsetF64(forKey: "inner")?.x == 0)
        rt.pointerUp(at: Vec2(300, 155), at: 0.4)
        #expect(!rt.hasActiveSelectableEdgeScroll)
    }
}
