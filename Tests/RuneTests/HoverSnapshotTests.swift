import Testing
@testable import Rune

@MainActor @Suite
struct HoverSnapshotTests {
    private func paint<S>(_ rt: Runtime<S>, _ native: Bool, _ t: Double) {
        if native { _ = rt.renderFrame(at: t) } else { _ = rt.frame(at: t) }
    }

    @Test(arguments: [false, true])
    func transactionSeesAllAuthoredAncestorsLinksAndUnkeyedHits(native: Bool) throws {
        let rt = Runtime(state: (), viewport: Vec2(300, 260)) { _, _ in
            el().sizeFull()
                .child(el().key("list").absolute(x: 4, y: 4).size(160, 32)
                    .child(el().key("row/0").sizeFull()
                        .child(el().key("edit").size(72, 24).hit())
                    ))
                .child(el().key("popover").absolute(x: 4, y: 44).size(160, 32)
                    .child(el().size(140, 22).hit()))
                .child(el().key("article").absolute(x: 4, y: 84).size(160, 32)
                    .child(text("Read docs").key("body").size(140, 22).link(TextLink(0..<9, id: "docs-link"))))
                .child(el().absolute(x: 4, y: 124).size(140, 22).hit())
        }
        paint(rt, native, 0)
        rt.pointerMove(to: Vec2(280, 240), at: 0.01)
        #expect(rt.makeTx(at: 0.01).hovered() == nil)
        rt.pointerMove(to: Vec2(23, 13), at: 0.02)
        let edit = rt.makeTx(at: 0.02)
        #expect(edit.hovered() == "edit")
        #expect(edit.isHovered("list"))
        #expect(edit.isHovered("row/0"))
        #expect(edit.isHovered("list/row/0"))
        #expect(edit.isHovered("list/row/0/edit"))
        #expect(!edit.isHovered("list/edit"))
        #expect(!edit.isHovered("popover/edit"))
        #expect(!edit.isHovered(""))
        #expect(!edit.isHovered("0"))
        rt.pointerMove(to: Vec2(20, 55), at: 0.03)
        let unkeyed = rt.makeTx(at: 0.03)
        #expect(unkeyed.hovered() == "popover")
        #expect(!unkeyed.isHovered("list"))
        #expect(edit.hovered() == "edit")
        let body = try #require(rt.flatNodes.first { $0.key == "body" })
        let box = try #require(rt.linkBoxesByPath[body.path]?.first?.windowRects.first)
        rt.pointerMove(to: Vec2(box.x + box.z / 2, box.y + box.w / 2), at: 0.04)
        let link = rt.makeTx(at: 0.04)
        #expect(link.hovered() == "docs-link")
        #expect(link.isHovered("docs-link"))
        #expect(link.isHovered("article/body/docs-link"))
        #expect(link.isHovered("body"))
        #expect(!link.isHovered("list/docs-link"))
        rt.pointerMove(to: Vec2(20, 134), at: 0.05)
        #expect(rt.makeTx(at: 0.05).hovered()?.hasPrefix("#") == true)
    }

    @Test(arguments: [false, true])
    func paintOrderDecorationsAndOcclusion(native: Bool) {
        let rt = Runtime(state: true, viewport: Vec2(240, 160)) { passes, _ in
            let back: El<Bool> = el().key("card").absolute(x: 0, y: 0).size(100, 100)
                .child(el().key("badge").size(50, 20))
            let shield: El<Bool> = el().key("shield").absolute(x: 0, y: 0).size(200, 100)
                .hit().hoverPassesBelow(passes)
            return el().sizeFull()
                .child(back)
                .child(el().key("tab").absolute(x: 100, y: 10).size(76, 40).hit())
                .child(shield)
                .child(el().key("menu").absolute(x: 147, y: 20).size(36, 24).hit())
                .child(el().absolute(x: 0, y: 0).sizeFull().bg(.white))
        }
        paint(rt, native, 0)
        rt.pointerMove(to: Vec2(10, 10), at: 0.01)
        let card = rt.makeTx(at: 0.01)
        #expect(card.hovered() == "badge")
        #expect(card.isHovered("card"))
        #expect(!card.isHovered("shield"))
        rt.pointerMove(to: Vec2(120, 23), at: 0.02)
        #expect(rt.makeTx(at: 0.02).hovered() == "tab")
        rt.pointerMove(to: Vec2(150, 24), at: 0.03)
        let menu = rt.makeTx(at: 0.03)
        #expect(menu.hovered() == "menu")
        #expect(!menu.isHovered("tab"))
        rt.update(at: 0.04) { passes, tx in passes = false; tx.instant() }
        paint(rt, native, 0.04)
        rt.pointerMove(to: Vec2(120, 23), at: 0.05)
        #expect(rt.makeTx(at: 0.05).hovered() == "shield")
    }

    @Test(arguments: [false, true])
    func nestedOverlapsUsePaintOrderAndReadOnce(native: Bool) {
        let rt = Runtime(state: (), viewport: Vec2(120, 120)) { _, _ in
            el().key("parent").sizeFull().hit()
                .child(el().key("first").size(100, 100).absolute(x: 0, y: 0).paintOrder(3))
                .child(el().key("second").size(100, 100).absolute(x: 0, y: 0).paintOrder(1))
                .child(el().key("third").size(100, 100).absolute(x: 0, y: 0).paintOrder(2))
        }
        paint(rt, native, 0)
        rt.pointerMove(to: Vec2(50, 50), at: 0.01)
        let snap = rt.hoverSnapshot()
        let recomputes = rt.hoverCache.recomputes
        for i in 0..<200 {
            let tx = rt.makeTx(at: 0.01 + Double(i) / 120)
            #expect(tx.hovered() == "first")
            #expect(tx.isHovered("parent/second"))
            #expect(tx.isHovered("third"))
        }
        #expect(rt.hoverSnapshot() === snap)
        #expect(rt.hoverCache.recomputes == recomputes)
        rt.pointerTelemetry.touchEventId = 42
        #expect(rt.makeTx(at: 2).hovered() == nil)
        rt.pointerTelemetry.touchEventId = nil
        rt.inputMachines.pressedLeft = true
        #expect(rt.makeTx(at: 3).hovered() == nil)
    }
}
