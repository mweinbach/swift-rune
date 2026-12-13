import Testing
@testable import Rune

@Suite("Resolved anchor reads")
struct AnchorPlacementReadTests {
    private final class Seen {
        var calls = 0
        var placed: (Side, Align)?
        var sub: (Side, Align)?
        var viaMemo = 0
        var viaCx = 0
    }

    @Test func sideAndAlignmentReadPhysicalEdgesIncludingRTL() {
        let cases: [(Vec2, Side, Align, Bool, Side, Align)] = [
            (Vec2(40, 40), .bottom, .start, false, .bottom, .start),
            (Vec2(40, 250), .bottom, .start, false, .top, .start),
            (Vec2(40, 10), .top, .start, false, .bottom, .start),
            (Vec2(310, 80), .right, .start, false, .left, .start),
            (Vec2(10, 80), .left, .start, false, .right, .start),
            (Vec2(340, 40), .bottom, .start, false, .bottom, .end),
            (Vec2(10, 40), .bottom, .end, false, .bottom, .start),
            (Vec2(80, 260), .right, .start, false, .right, .end),
            (Vec2(80, 10), .right, .end, false, .right, .start),
            (Vec2(40, 80), .right, .start, true, .left, .start),
            (Vec2(340, 80), .right, .start, true, .right, .start),
            (Vec2(40, 80), .bottom, .start, true, .bottom, .end),
            (Vec2(340, 80), .bottom, .start, true, .bottom, .start)
        ]
        for (at, side, align, rtl, expectedSide, expectedAlign) in cases {
            let rt = Runtime(state: Seen(), viewport: Vec2(400, 300), pixelScale: 1) { seen, cx in
                seen.placed = cx.anchorPlacement("pop")
                return col().dir(rtl ? .rtl : .ltr).sizeFull()
                    .child(el().key("trigger").absolute(x: at.x, y: at.y).size(40, 24))
                    .child(col().key("pop").size(120, 80).anchored("trigger", side: side, align: align, gap: 4))
            }
            _ = rt.frame(at: 0)
            #expect(rt.state.placed?.0 == expectedSide, "\(side) at \(at), rtl \(rtl)")
            #expect(rt.state.placed?.1 == expectedAlign, "\(align) at \(at), rtl \(rtl)")
        }
    }

    @Test func submenusFollowFlippedParentWithinTheSameFrame() {
        let rt = Runtime(state: Seen(), viewport: Vec2(500, 300), pixelScale: 1) { seen, cx in
            seen.placed = cx.anchorPlacement("parent")
            seen.sub = cx.anchorPlacement("child")
            return col().sizeFull()
                .child(el().key("btn").absolute(x: 420, y: 60).size(60, 24))
                .child(col().key("parent").size(120, 80).anchored("btn", side: .right, gap: 4)
                    .child(el().key("item").size(120, 30)))
                .child(col().key("child").size(100, 50)
                    .anchored("item", side: seen.placed?.0 ?? .right, gap: 4))
        }
        _ = rt.frame(at: 0)
        #expect(rt.state.placed?.0 == .left && rt.state.placed?.1 == .start)
        #expect(rt.state.sub?.0 == .left && rt.state.sub?.1 == .start)
    }

    @Test func unknownOrdinaryUnresolvedAndCyclicReadsDoNotCauseRetries() {
        let rt = Runtime(state: Seen(), viewport: Vec2(400, 300)) { seen, cx in
            seen.calls += 1
            for key in ["missing", "ordinary", "orphan", "a", "b"] {
                #expect(cx.anchorPlacement(key) == nil)
            }
            return col().sizeFull().child(el().key("ordinary").size(40, 20))
                .child(col().key("orphan").size(40, 20).anchored("unknown", side: .bottom))
                .child(col().key("a").size(40, 20).anchored("b", side: .bottom))
                .child(col().key("b").size(40, 20).anchored("a", side: .bottom))
        }
        _ = rt.frame(at: 0)
        #expect(rt.state.calls == 1)
    }

    @Test func resizingOnlyWakesReadersWhenThePlacementChanges() {
        let rt = Runtime(state: Seen(), viewport: Vec2(600, 300), pixelScale: 1) { seen, cx in
            seen.calls += 1
            seen.placed = cx.anchorPlacement("pop")
            return col().sizeFull().child(el().key("trigger").absolute(x: 300, y: 60).size(40, 24))
                .child(col().key("pop").size(120, 50).anchored("trigger", side: .right, gap: 4))
        }
        _ = rt.frame(at: 0)
        let initial = rt.state.calls
        #expect(rt.state.placed?.0 == .right)
        rt.setViewport(Vec2(560, 300))
        _ = rt.frame(at: 0.01)
        #expect(rt.state.placed?.0 == .right && rt.state.calls == initial)
        rt.setViewport(Vec2(400, 300))
        _ = rt.frame(at: 0.02)
        #expect(rt.state.placed?.0 == .left)
        #expect(rt.state.calls == initial + 1)
    }

    @Test func cachedReadersSurviveStableScrollAndRebuildOnceWhenFlipped() {
        let rt = Runtime(state: Seen(), viewport: Vec2(400, 300), pixelScale: 1) { state, cx in
            let rows: [El<Seen>] = (0..<30).map { i in el().key(i == 8 ? "trigger" : "row-\(i)").size(200, 30) }
            let scroll: El<Seen> = col().key("scroll").size(220, 300).scrollY().child(col().key("rows").children(rows))
            let pop: El<Seen> = col().key("pop").size(100, 80).anchored("trigger", side: .bottom, gap: 4)
            let context: El<Seen> = memo("context", 0) {
                state.viaCx += 1
                state.placed = cx.anchorPlacement("pop")
                return text(String(describing: state.placed))
            }
            let free: El<Seen> = memo("free", 0) {
                state.viaMemo += 1
                state.sub = anchorPlacement("pop")
                return text(String(describing: state.sub))
            }
            return col().sizeFull().child(scroll).child(pop).child(context).child(free)
        }
        _ = rt.frame(at: 0)
        #expect(rt.state.placed?.0 == .top && rt.state.sub?.0 == .top)
        let initialCx = rt.state.viaCx
        let initialMemo = rt.state.viaMemo
        rt.update(at: 0.01) { state, _ in state.calls += 1 }
        _ = rt.frame(at: 0.01)
        let commits = rt.viewCommitCount
        var t = 0.01
        func wheel(_ delta: Float) {
            rt.wheelXY(100, 100, dx: 0, dy: delta, at: t)
            for _ in 0..<4 {
                t += 1.0 / 120
                _ = rt.frame(at: t)
            }
        }
        wheel(-20)
        #expect(rt.viewCommitCount == commits)
        #expect(rt.state.viaCx == initialCx && rt.state.viaMemo == initialMemo)
        wheel(-140)
        #expect(rt.state.placed?.0 == .bottom && rt.state.sub?.0 == .bottom)
        #expect(rt.viewCommitCount == commits + 1)
        #expect(rt.state.viaCx == initialCx + 1 && rt.state.viaMemo == initialMemo + 1)
        wheel(-20)
        #expect(rt.viewCommitCount == commits + 1)
        #expect(rt.state.viaCx == initialCx + 1 && rt.state.viaMemo == initialMemo + 1)
    }
}
