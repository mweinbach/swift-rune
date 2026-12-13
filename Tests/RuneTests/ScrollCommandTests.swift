import Testing
import RuneMotion
@testable import Rune

@Suite
struct ScrollCommandTests {
    private struct Chat {
        var rows = 20
        var sticky = true
        var reports: [ScrollPos] = []
    }

    private func feed(rows: Int = 20, sticky: Bool = true, observe: Bool = false) -> Runtime<Chat> {
        let runtime = Runtime<Chat>(state: Chat(rows: rows, sticky: sticky), viewport: Vec2(300, 200)) { state, _ in
            var list: El<Chat> = col().key("chat").size(300, 200).scrollY(stickBottom: state.sticky)
                .children((0..<state.rows).map { el().key("r\($0)").size(300, 40).shrink(0) })
            if observe {
                list = list.onScroll { state, pos, tx in
                    state.reports.append(pos)
                    tx.liveOnly()
                }
            }
            return list
        }
        _ = runtime.frame(at: 0)
        return runtime
    }

    @Test func stickyReleaseIsIdleUntilAManualScrollRearmsFollow() {
        let rt = feed()
        #expect(rt.scrollPinned(forKey: "chat") == true)
        #expect(rt.scrollPinned(forKey: "r18") == true)
        #expect(rt.scrollPinned(forKey: "missing") == nil)
        #expect(rt.scrollOffset(forKey: "chat").y == 600)
        let commits = rt.commitCount
        let changed = rt.updateIf { _, tx in tx.releaseStickBottom("chat"); return false }
        #expect(changed)
        _ = rt.frame(at: 0.1)
        _ = rt.frame(at: 0.2)
        #expect(rt.commitCount == commits)
        #expect(!rt.isAnimating)
        #expect(rt.scrollPinned(forKey: "r18") == false)
        #expect(rt.scrollAtBottom(forKey: "r18") == true)
        rt.update { state, tx in state.rows = 25; tx.instant() }
        _ = rt.frame(at: 0.3)
        #expect(rt.scrollOffset(forKey: "chat").y == 600)
        #expect(rt.scrollAtBottom(forKey: "chat") == false)
        rt.wheelXY(150, 100, dx: 0, dy: -900, at: 0.4)
        _ = rt.frame(at: 0.4)
        #expect(rt.scrollOffset(forKey: "chat").y == 800)
        #expect(rt.scrollPinned(forKey: "chat") == true)
        rt.update { state, tx in state.rows = 30; tx.instant() }
        _ = rt.frame(at: 0.5)
        #expect(rt.scrollOffset(forKey: "chat").y == 1000)
    }

    @Test func noOverflowSameTurnGrowthAndBottomGlide() {
        let rt = feed(rows: 2)
        #expect(rt.scrollPinned(forKey: "chat") == true)
        rt.updateIf { _, tx in tx.releaseStickBottom("chat"); return false }
        _ = rt.frame(at: 0.1)
        rt.update { state, tx in state.rows = 20; tx.instant() }
        _ = rt.frame(at: 0.2)
        #expect(rt.scrollOffset(forKey: "chat").y == 0)
        #expect(rt.scrollPinned(forKey: "chat") == false)
        rt.update { _, tx in tx.scrollToBottomInstant("chat") }
        _ = rt.frame(at: 0.3)
        #expect(rt.scrollOffset(forKey: "chat").y == 600)
        #expect(rt.scrollPinned(forKey: "chat") == true)
        rt.update { state, tx in state.rows = 28; tx.instant(); tx.releaseStickBottom("chat") }
        _ = rt.frame(at: 0.4)
        #expect(rt.scrollOffset(forKey: "chat").y == 600)
        #expect(rt.scrollPinned(forKey: "chat") == false)
        rt.update { _, tx in tx.scrollToY("chat", 0) }
        _ = rt.frame(at: 0.5)
        rt.update { _, tx in tx.scrollToBottom("chat") }
        for i in 1...3 { _ = rt.frame(at: 0.5 + Double(i) / 60) }
        let mid = rt.scrollOffset(forKey: "chat").y
        #expect(mid > 10 && mid < 910)
        rt.updateIf { _, tx in tx.releaseStickBottom("chat"); return false }
        _ = rt.frame(at: 0.6)
        #expect(rt.scrollOffset(forKey: "chat").y == mid)
        #expect(rt.scrollPinned(forKey: "chat") == false)
        #expect(!rt.scrollStore.isAnimating)
    }

    @Test func downwardWheelAtBottomOnlyRearmsWhenNotChained() {
        let rt = feed()
        rt.updateIf { _, tx in tx.releaseStickBottom("chat"); return false }
        _ = rt.frame(at: 0.1)
        rt.wheelXY(150, 50, dx: 0, dy: -60, at: 0.2)
        _ = rt.frame(at: 0.2)
        #expect(rt.scrollPinned(forKey: "chat") == true)
        let nested = Runtime<Int>(state: 0, viewport: Vec2(300, 200)) { _, _ in
            col().key("outer").size(300, 200).scrollY(stickBottom: false)
                .child(col().key("inner").size(300, 150).shrink(0).scrollY(stickBottom: true)
                    .child(el().size(300, 400).shrink(0)))
                .child(el().size(300, 300).shrink(0))
        }
        _ = nested.frame(at: 0)
        nested.updateIf { _, tx in tx.releaseStickBottom("inner"); return false }
        _ = nested.frame(at: 0.1)
        nested.wheelXY(150, 50, dx: 0, dy: -60, at: 0.2)
        _ = nested.frame(at: 0.2)
        #expect(nested.scrollOffset(forKey: "outer").y > 0)
        #expect(nested.scrollPinned(forKey: "inner") == false)
    }

    @Test func disablingStickinessAndReleasingPlainOrMissingViewport() {
        let rt = feed()
        rt.updateIf { _, tx in tx.releaseStickBottom("nope"); tx.stopScroll("chat"); return false }
        _ = rt.frame(at: 0.1)
        #expect(rt.scrollPinned(forKey: "chat") == true)
        rt.update { state, tx in state.sticky = false; tx.instant() }
        _ = rt.frame(at: 0.2)
        #expect(rt.scrollPinned(forKey: "chat") == false)
        rt.update { _, tx in tx.scrollTo("chat", x: 0, y: 0) }
        _ = rt.frame(at: 0.3)
        let before = rt.scrollOffset(forKey: "chat").y
        rt.updateIf { _, tx in tx.releaseStickBottom("chat"); return false }
        _ = rt.frame(at: 0.32)
        #expect(rt.scrollOffset(forKey: "chat").y < before)
    }

    @Test func glidePreJumpIsOptionalAndDisabledOnCut() {
        let rt = feed(rows: 100, sticky: false)
        let options = ScrollGlide().spring(MotionTokens.GLIDE).preJump(false).hand()
        rt.update { _, tx in tx.scrollToGlide("chat", x: 0, y: 3000, options: options) }
        // Swift uses absolute timestamps. Sample once at the request time and then advance.
        _ = rt.frame(at: 0)
        #expect(rt.scrollOffset(forKey: "chat").y == 0)
        _ = rt.frame(at: 0.02)
        let step = rt.scrollOffset(forKey: "chat").y
        #expect(step > 0 && step < 2600)
        rt.update { _, tx in tx.instant(); tx.scrollToGlide("chat", x: 0, y: 3600, options: options) }
        _ = rt.frame(at: 0.14)
        #expect(rt.scrollOffset(forKey: "chat").y == 3600)
        rt.update { _, tx in tx.scrollToGlide("chat", x: 0, y: 0) }
        _ = rt.frame(at: 0.16)
        let jumped = rt.scrollOffset(forKey: "chat").y
        #expect(jumped > 0 && jumped <= 400)
    }

    @Test func directAndProgrammaticJumpsReportDistinctSources() {
        let rt = feed(sticky: false, observe: true)
        rt.update { _, tx in tx.scrollToY("chat", 20) }
        _ = rt.frame(at: 0.1)
        #expect(rt.state.reports.last?.source == .programmatic)
        rt.update { _, tx in tx.scrollBarTo("chat", x: 0, y: 100) }
        _ = rt.frame(at: 0.2)
        #expect(rt.state.reports.last?.source == .direct)
        rt.update { _, tx in tx.scrollPage("chat", 1) }
        _ = rt.frame(at: 0.3)
        #expect(rt.state.reports.last?.source == .programmatic)
        rt.update { _, tx in tx.scrollBarPage("chat", -1) }
        _ = rt.frame(at: 0.4)
        #expect(rt.state.reports.last?.source == .direct)
        let count = rt.state.reports.count
        _ = rt.frame(at: 0.5)
        #expect(rt.state.reports.count == count)
    }

    @Test func mergingRequestsPreservesPrecisionAndPageOrigins() {
        var a = Tx()
        a.scrollPage("chat", 1)
        a.releaseStickBottom("a")
        var b = Tx()
        b.scrollBarPage("chat", -1)
        b.releaseStickBottom("chat")
        b.scrollToInstantF64("chat", x: 16_777_217.25, y: 33_554_433.125)
        b.scrollToAnchor(ScrollAnchor("item", localOffset: 9.25))
        a.merge(b)
        #expect(a.directScrollPages == [1])
        #expect(a.scrollReleaseKeys == ["a", "chat"])
        #expect(a.scrollOffsetRequests.first?.x64 == 16_777_217.25)
        #expect(a.scrollOffsetRequests.first?.y64 == 33_554_433.125)
        #expect(a.scrollOffsetRequests.last?.anchor == true)
        #expect(a.scrollOffsetRequests.last?.y64 == -9.25)
    }
}
