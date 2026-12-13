import RuneMotion
import Testing
@testable import Rune

// #6642, runtime/scroll/sticky_tests.rs.
@Suite("Giving sticky folds and bottom pinning")
struct KeepFoldEndTests {
    private struct Page {
        var open = true
        var tail: Float
    }

    private func session(tail: Float) -> Runtime<Page> {
        let rt = Runtime(state: Page(tail: tail), viewport: Vec2(400, 600), pixelScale: 1.25) { page, _ in
            let fold: El<Page> = col().wFull().key("fold").foldGlide(Spring(duration: 0.2, bounce: 0))
                .child(el().key("head").h(28).stickyTop(0))
                .child(el().h(page.open ? 1600 : 0))
            let rows = col().wFull().growth(.default)
                .child(el().key("above").h(300))
                .child(fold)
                .child(el().key("after").h(page.tail))
            return col().key("v").size(400, 600).scrollY(stickBottom: true).child(rows)
        }
        _ = rt.frame(at: 0)
        return rt
    }

    private func settle(_ rt: Runtime<Page>, hz: Int = 60) {
        let start = rt.currentTime
        for i in 1...(2 * hz) { _ = rt.frame(at: start + Double(i) / Double(hz)) }
    }

    private func scrollAway(_ rt: Runtime<Page>, hz: Int = 60) throws {
        settle(rt, hz: hz)
        rt.wheelXY(120, 220, dx: 0, dy: 800, at: rt.currentTime)
        settle(rt, hz: hz)
        let head = try #require(rt.element(byKey: "head"))
        #expect(rt.scrollPinned(forKey: "v") == false)
        #expect(abs(head.rect[1]) < 0.05)
    }

    private func close(_ rt: Runtime<Page>) {
        rt.update { page, tx in
            page.open = false
            tx.keepOnScreen("head")
            tx.animated()
        }
    }

    @Test(arguments: [60, 30], [Float(100), 260, 272, 273, 450, 950])
    func explicitKeepFollowsTheEndOnlyAfterExhaustingSpace(hz: Int, tail: Float) throws {
        let rt = session(tail: tail)
        try scrollAway(rt, hz: hz)
        close(rt)
        settle(rt, hz: hz)
        let expectedY = min(max(600 - tail - 28, 0), 300)
        let head = try #require(rt.element(byKey: "head"))
        #expect(abs(head.rect[1] - expectedY) < 0.05)
        let shouldPin = tail != 950
        #expect(rt.scrollPinned(forKey: "v") == shouldPin)
        rt.update { page, tx in page.tail += 800; tx.animated() }
        settle(rt, hz: hz)
        #expect(rt.scrollPinned(forKey: "v") == shouldPin)
        #expect(rt.scrollAtBottom(forKey: "v") == shouldPin)
    }

    @Test(arguments: [Float(100), 272])
    func explicitKeepAfterInstantScroll(tail: Float) throws {
        let rt = session(tail: tail)
        rt.update { _, tx in tx.scrollToInstant("v", x: 0, y: 560) }
        settle(rt)
        #expect(rt.scrollPinned(forKey: "v") == false)
        let head = try #require(rt.element(byKey: "head"))
        #expect(abs(head.rect[1]) < 0.05)
        close(rt)
        settle(rt)
        #expect(rt.scrollPinned(forKey: "v") == true)
    }

    @Test func ordinaryShrinkLeavesTheReaderDetached() throws {
        let rt = session(tail: 100)
        try scrollAway(rt)
        rt.update { page, tx in page.open = false; tx.instant() }
        settle(rt)
        #expect(rt.scrollPinned(forKey: "v") == false)
        rt.update { page, tx in page.tail += 800; tx.instant() }
        settle(rt)
        #expect(rt.scrollPinned(forKey: "v") == false)
        #expect(rt.scrollAtBottom(forKey: "v") == false)
    }

    @Test(arguments: [false, true])
    func upwardWheelInterruptsCollapseUntilAnotherDownwardWheel(notched: Bool) throws {
        let rt = session(tail: 100)
        try scrollAway(rt)
        close(rt)
        for _ in 0..<2 { _ = rt.frame(at: rt.currentTime + 1.0 / 60) }
        if notched {
            rt.wheelEvent(WheelEvent(dy: 600, notch: true, x: 120, y: 220), now: rt.currentTime)
        } else {
            rt.wheelXY(120, 220, dx: 0, dy: 600, at: rt.currentTime)
        }
        #expect(!rt.scrollRequestsState.hasKeeps)
        settle(rt)
        #expect(rt.scrollPinned(forKey: "v") == false)
        rt.update { page, tx in page.tail += 800; tx.animated() }
        settle(rt)
        #expect(rt.scrollPinned(forKey: "v") == false)
        #expect(rt.scrollAtBottom(forKey: "v") == false)
        rt.wheelXY(120, 220, dx: 0, dy: -900, at: rt.currentTime)
        settle(rt)
        #expect(rt.scrollPinned(forKey: "v") == true)
    }
}
