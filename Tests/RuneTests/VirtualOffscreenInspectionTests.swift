import Testing
@testable import Rune

@MainActor
struct VirtualOffscreenInspectionTests {
    private func make(virtual: Bool) -> Runtime<Void> {
        let rt = Runtime(state: (), viewport: Vec2(160, 80)) { _, _ in
            var rows: El<Void> = col().key("rows").wFull().role(.list)
            if virtual { rows = rows.virtualize(20).virtualOverscan(3) }
            for i in 0..<20 {
                rows = rows.child(
                    row().key("row-\(i)").h(20).wFull().rounded(2).bg(.black)
                        .role(.option).itemSelected(i == 4).focusable().testId("item-\(i)")
                        .positionInSet(i + 1, size: 20).description("Item \(i)")
                        .child(text("Row \(i)").key("text-\(i)").font(TextStyle(size: 12)))
                )
            }
            return col().size(160, 80).key("port").scrollY().child(rows)
        }
        rt.frame(at: 0)
        return rt
    }

    @Test func individualAndBulkReportsPreserveOverscanGeometryAndAccessibility() throws {
        let list = make(virtual: true)
        let reference = make(virtual: false)
        for key in ["row-4", "row-5", "text-5"] {
            let info = try #require(list.element(byKey: key))
            let full = try #require(reference.element(byKey: key))
            #expect(info.visible[3] == 0)
            #expect(info.visible == full.visible && info.rect == full.rect)
            #expect(info.focusable == full.focusable && info.focused == full.focused)
            #expect(info.a11yInput == full.a11yInput && info.testId == full.testId)
            #expect(info.itemSelected == full.itemSelected && info.role == full.role)
            #expect(info.a11yDescription == full.a11yDescription)
            #expect(info.effectiveFill == full.effectiveFill && info.baseFill == full.baseFill)
            #expect(info.layout == full.layout && info.inset == full.inset)
            #expect(info.cornerRadii == full.cornerRadii && info.textStyle == full.textStyle)
            #expect(info.textSize == full.textSize && info.textCut == full.textCut)
        }
        let single = try #require(list.element(byKey: "row-5"))
        let snapshot = list.elements()
        #expect(snapshot.first { $0.key == "row-5" } == single)
        // The accessibility input carries a zero-based position for native readers.
        #expect(single.a11yInput?.positionInSet == 5 && single.a11yInput?.sizeOfSet == 20)
        list.update(at: 0.1) { _, tx in
            tx.scrollToInstant("port", x: 0, y: 80)
            tx.focus("row-5")
        }
        list.frame(at: 0.1)
        let active = try #require(list.element(byKey: "row-5"))
        #expect(active.visible[3] == 20 && active.focused)
        #expect(active.a11yInput == single.a11yInput && active.testId == "item-5")
        #expect(snapshot.first { $0.key == "row-5" }?.visible[3] == 0)
    }
}
