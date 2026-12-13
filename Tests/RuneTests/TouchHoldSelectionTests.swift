import Testing
@testable import Rune

@MainActor
@Suite("Long-press selection and touch-only descendant targeting")
struct TouchHoldSelectionTests {
    private func lines() -> Runtime<Int> {
        let rt = Runtime(state: 0, viewport: Vec2(320, 160), pixelScale: 1) { _, _ in
            col().key("group").sizeFull().selectionGroup()
                .child(text("alpha beta gamma").key("one").selectable().size(300, 28))
                .child(text("delta epsilon zeta").key("two").selectable().size(300, 28))
                .child(col().key("custom").size(250, 48).onSecondaryClick { value, _, _ in value += 1 })
        }
        _ = rt.frame(at: 0)
        return rt
    }

    @Test func desktopRightClickAndTouchChooseIndependently() throws {
        let rt = lines()
        #expect(!rt.textMenus)
        let p = Vec2(10, 12)
        rt.secondaryDown(at: p)
        rt.secondaryUp(at: p)
        _ = rt.frame(at: 0.01)
        #if os(macOS)
        #expect(rt.selectedText() == "alpha")
        #else
        #expect(rt.selectedText() == nil)
        #endif
        try rt.resolvePopup(nil)
        rt.clearTextSelectionPhase()
        _ = rt.frame(at: 0.02)
        rt.touchDown(id: 1, at: p, time: 0.03)
        _ = rt.frame(at: 0.63)
        #expect(rt.touchInMenu())
        rt.touchUp(id: 1, at: p, time: 0.64)
        _ = rt.frame(at: 0.65)
        #expect(rt.selectedText() == "alpha")
        try rt.resolvePopup("copy")
        _ = rt.frame(at: 0.66)
        #expect(rt.clipboard.text == "alpha")
    }

    @Test(arguments: [false, true])
    func dragWidensAcrossRowsThenHandleNarrows(hostMenu: Bool) throws {
        let rt = lines()
        rt.textMenus = hostMenu
        let origin = Vec2(10, 12)
        rt.touchDown(id: 1, at: origin, time: 0)
        _ = rt.frame(at: 0.6)
        #expect(rt.touchInMenu() && rt.touchSuppressesActivation)
        #expect(rt.selectedText() == "alpha" && rt.hasPopup)
        let start = try #require(rt.touchSelectionSnapshot())
        if hostMenu { #expect(rt.takeTextMenu() != nil) }
        rt.touchMove(id: 1, at: Vec2(origin.x + 8, origin.y), time: 0.61)
        #expect(rt.touchInMenu() && rt.hasPopup)
        let end = Vec2(85, 40)
        rt.touchMove(id: 1, at: end, time: 0.65)
        _ = rt.frame(at: 0.66)
        #expect(rt.touchInSelectDrag() && rt.touchSuppressesActivation)
        #expect(rt.touchSelectionSnapshot() == nil && !rt.hasPopup)
        let widened = try #require(rt.selectedText())
        #expect(widened.contains("alpha beta gamma") && widened.contains("delta"))
        rt.touchUp(id: 1, at: end, time: 0.70)
        _ = rt.frame(at: 0.71)
        #expect(!rt.touchInSelectDrag() && rt.selectedText() == widened && rt.hasPopup)
        #expect(rt.dismissFrontTextMenu())
        let snap = try #require(rt.touchSelectionSnapshot())
        #expect(snap.kind == .selectableRange && snap.revision > start.revision)
        #expect(rt.touchHandleGrab(.start, windowX: snap.start.x, windowY: origin.y))
        #expect(rt.touchHandleDrag(windowX: 55, windowY: origin.y))
        rt.touchHandleRelease()
        _ = rt.frame(at: 0.72)
        let narrowed = try #require(rt.selectedText())
        #expect(narrowed.count < widened.count)
        #expect(rt.openSelectionTextMenu(at: end))
        guard case let .point(x, y) = rt.popupQueue.front?.anchor else {
            Issue.record("The handle menu did not have a point anchor")
            return
        }
        #expect(Vec2(x, y) == end)
        try rt.resolvePopup("copy")
        _ = rt.frame(at: 0.73)
        #expect(rt.clipboard.text == narrowed)
    }

    @Test func cancelKeepsTheLastRangeAndAnAppHoldDoesNotResumeIt() throws {
        let rt = lines()
        rt.touchDown(id: 1, at: Vec2(10, 12), time: 0)
        _ = rt.frame(at: 0.6)
        rt.touchMove(id: 1, at: Vec2(90, 40), time: 0.65)
        #expect(rt.touchInSelectDrag())
        let widened = try #require(rt.selectedText())
        rt.touchCancel(id: 1, at: .zero, time: 0.67)
        _ = rt.frame(at: 0.70)
        #expect(!rt.touchInSelectDrag() && !rt.hasPopup)
        #expect(rt.selectedText() == widened)
        let button = try #require(rt.find("custom"))
        rt.touchDown(id: 2, at: button, time: 1)
        _ = rt.frame(at: 1.61)
        #expect(rt.touchInMenu() && rt.state == 1)
        rt.touchMove(id: 2, at: Vec2(button.x + 40, button.y), time: 1.65)
        #expect(rt.touchInMenu() && !rt.touchInSelectDrag())
        rt.touchUp(id: 2, at: button, time: 1.7)
        #expect(!rt.hasPopup)
    }

    @Test func doubleTapAdvancesTheHandleRevision() throws {
        let rt = lines()
        let initial = rt.selectionState.coordinator.touchSelectionRevision
        let p = Vec2(10, 12)
        for n in 0...1 {
            let time = Double(n) * 0.12
            rt.touchDown(id: UInt64(n + 1), at: p, time: time)
            _ = rt.frame(at: time + 0.02)
            rt.touchUp(id: UInt64(n + 1), at: p, time: time + 0.05)
            _ = rt.frame(at: time + 0.06)
            if n == 0 { #expect(rt.selectedText() == nil) }
        }
        #expect(rt.selectedText() == "alpha")
        let snap = try #require(rt.touchSelectionSnapshot())
        #expect(snap.revision > initial && snap.kind == .selectableRange)
    }

    @Test func virtualWrapperResolvesOnlyItsOwnUncoveredDescendants() throws {
        let rt = Runtime(state: 0, viewport: Vec2(320, 200), pixelScale: 1) { _, _ in
            let list: El<Int> = col().key("vlist").wFull().growth(.default).virtualRows(
                // Mounted rows take the key from this callback, even if the builder supplies another.
                5, 32, key: { _, i in "row-\(i)" },
                build: { _, i in
                    var row: El<Int> = col().key("row-\(i)").wFull().h(32).hit()
                        .child(text("alpha beta row\(i)").key("txt-\(i)").selectable())
                    if i == 3 {
                        row = row.child(col().key("inner-cover").absolute(x: 0, y: 0).size(320, 32).fill(.white))
                    }
                    if i == 2 { row = row.onSecondaryClick { state, _, _ in state += 1 } }
                    return row
                })
            return col().sizeFull().selectionGroup()
                .child(col().key("scroll").size(320, 200).scrollY().child(list))
                .child(col().key("overlay").absolute(x: 0, y: 32).size(320, 32).hit())
        }
        _ = rt.frame(at: 0)
        func point(_ i: Int) throws -> Vec2 {
            let rect = try #require(rt.element(byKey: "txt-\(i)")).rect
            return Vec2(rect[0] + 10, rect[1] + rect[3] * 0.5)
        }
        func putWrapperOnTop(_ i: Int) throws {
            let path = try #require(rt.element(byKey: "row-\(i)")).path
            rt.paintOrderPaths = rt.paintOrderPaths + [path]
        }
        let first = try point(0)
        try putWrapperOnTop(0)
        #expect(rt.hitTest(at: first)?.node.el.keyId == "row-0")
        #expect(rt.secondaryTarget(at: first) == nil)
        let touch = try #require(rt.secondaryTarget(at: first, fromTouch: true))
        #expect(touch.path.hasSuffix("txt-0"))
        rt.touchDown(id: 1, at: first, time: 0)
        try putWrapperOnTop(0)
        _ = rt.frame(at: 0.60)
        rt.touchUp(id: 1, at: first, time: 0.61)
        _ = rt.frame(at: 0.62)
        #expect(rt.selectedText() == "alpha")
        try rt.resolvePopup(nil)
        rt.clearTextSelectionPhase()

        let covered = try point(1)
        #expect(rt.hitTest(at: covered)?.node.el.keyId == "overlay")
        #expect(rt.secondaryTarget(at: covered, fromTouch: true) == nil)
        let painted = try point(3)
        try putWrapperOnTop(3)
        #expect(rt.hitTest(at: painted)?.node.el.keyId == "row-3")
        #expect(rt.secondaryTarget(at: painted, fromTouch: true) == nil)
        let custom = try point(2)
        let target = try #require(rt.secondaryTarget(at: custom, fromTouch: true))
        #expect(target.path.hasSuffix("row-2"))
        rt.secondaryDown(at: custom)
        rt.secondaryUp(at: custom)
        #expect(rt.state == 1)
    }
}
