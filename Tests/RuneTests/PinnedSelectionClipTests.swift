import Rune
import RuneMotion
import Testing

@MainActor
struct PinnedSelectionClipTests {
    @Test("A pinned cell stays visible and selectable after its layout clip has scrolled out",
          arguments: [false, true])
    func dragAcrossPinnedChild(native: Bool) throws {
        let rt = Runtime(state: (), viewport: Vec2(220, 80)) { _, _ in
            let textCell: El<Void> = text("Anchor title").key("title").size(160, 22).selectable()
            let label: El<Void> = row().size(180, 24).clipSoft(0).stickyLeft().child(textCell)
            let group: El<Void> = row().size(700, 30).selectionGroup().child(label)
            return col().key("viewport").sizeFull().scrollX().child(group)
        }
        func tick(_ time: Double) {
            if native { _ = rt.renderFrame(at: time) }
            else { _ = rt.frame(at: time) }
        }
        tick(0)
        rt.update { _, tx in tx.scrollToInstant("viewport", x: 340, y: 0) }
        tick(0.01)
        tick(0.02)
        let cell = try #require(rt.element(byKey: "title"))
        #expect(abs(cell.rect[0]) < 0.5)
        #expect(cell.visible[2] == cell.rect[2])
        #expect(cell.visible[3] == cell.rect[3])
        let y = cell.rect[1] + cell.rect[3] / 2
        let start = Vec2(cell.rect[0] + 0.5, y)
        let end = Vec2(cell.rect[0] + cell.rect[2] - 1, y)
        rt.pointerMove(to: start, at: 0.03)
        rt.pointerDown(at: start, at: 0.04)
        rt.pointerMove(to: end, at: 0.06)
        tick(0.07)
        rt.pointerUp(at: end, at: 0.08)
        #expect(rt.selectedText() == "Anchor title")
    }

    @Test("A clipped label follows its moving slot before it reaches the new layout bounds",
          arguments: [false, true])
    func clipMovesWithItsParent(native: Bool) throws {
        let rt = Runtime(state: false, viewport: Vec2(320, 60), pixelScale: 2) { changed, _ in
            row().sizeFull().motion(Spring(duration: 0.4, bounce: 0))
                .child(el().key("space").size(changed ? 190 : 20, 24))
                .child(col().key("slot").size(54, 24).clipSoft(0)
                    .child(text("42").key("digit").size(36, 18)))
        }
        func tick(_ time: Double) {
            if native { _ = rt.renderFrame(at: time) }
            else { _ = rt.frame(at: time) }
        }
        tick(0)
        rt.update(at: 0.1) { changed, _ in changed = true }
        var moving = 0
        for i in 0...30 {
            tick(0.1 + Double(i) / 120)
            let slot = try #require(rt.element(byKey: "slot"))
            let digit = try #require(rt.element(byKey: "digit"))
            if slot.rect[0] > 21 && slot.rect[0] < 120 {
                moving += 1
                #expect(abs(digit.rect[0] - slot.rect[0]) < 0.5)
                #expect(abs(digit.visible[2] - 36) < 0.5)
                #expect(abs(digit.visible[3] - 18) < 0.5)
            }
        }
        #expect(moving > 0)
    }
}
