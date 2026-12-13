import Testing
@testable import Rune

@Suite("Bottom request measurement and reporting")
struct ScrollBottomLandingTests {
    struct State {
        var shown = true
        var reports: [Bool] = []
    }

    private func tick(_ rt: Runtime<State>, _ count: Int = 1) {
        for _ in 0..<count { _ = rt.frame(at: rt.currentTime + 1.0 / 120) }
    }

    @Test(arguments: [false, true])
    func instantVirtualTailProbeDoesNotMountTheInterveningDocument(tight: Bool) throws {
        final class Tracker {
            var rows: Set<Int> = []
        }
        let tracker = Tracker()
        let rt = Runtime(state: (), viewport: Vec2(400, 160), pixelScale: 1) { _, _ in
            var rows: El<Void> = col().key("rows").wFull().growth().virtualRows(
                301, 32, key: { _, i in "r\(i)" }
            ) { _, i in
                tracker.rows.insert(i)
                return row().wFull().h(i == 0 ? 30 : 35).child(el().key("cell-\(i)").size(88, 34))
            }
            if tight { rows = rows.virtualOverscan(0.5, 0.25) }
            return col().key("scroll").sizeFull().scrollY().child(rows)
        }
        _ = rt.frame(at: 0)
        #expect(rt.element(byKey: "cell-0") != nil)
        tracker.rows.removeAll()
        rt.update(at: 0.01) { _, tx in tx.scrollToBottomInstant("scroll") }
        _ = rt.frame(at: 0.02)
        let range = try #require(rt.virtualLists.values.first?.lastMountedRange)
        #expect(range.upperBound == 301)
        #expect(range.count <= 32)
        #expect(!tracker.rows.contains(150))
        #expect(rt.element(byKey: "cell-0") == nil)
        let last = try #require(rt.element(byKey: "cell-300"))
        #expect(last.visible[3] > 33)
        for i in 1...12 { _ = rt.frame(at: 0.02 + Double(i) / 60) }
        #expect(rt.element(byKey: "cell-150") == nil)
        #expect(rt.element(byKey: "cell-300") != nil)
    }

    @Test(arguments: [true, false], [true, false])
    func distantVirtualTailIsMeasuredBeforeTheTrip(animated: Bool, sticky: Bool) throws {
        let rt = Runtime<State>(state: State(), viewport: Vec2(300, 300), pixelScale: 1) { _, _ in
            let rows = (0..<600).map { i -> El<State> in
                let height: Float = i >= 590 ? 150 : 40 + Float(i % 3) * 10
                return el().key("r\(i)").wFull().h(height)
            }
            return col().key("scroll").size(300, 300).scrollY(stickBottom: sticky)
                .child(col().key("stack").wFull().growth().virtualize(60).children(rows))
                .onAtBottom { state, at in state.reports.append(at) }
        }
        _ = rt.frame(at: 0)
        rt.updateIf { _, tx in tx.scrollToY("scroll", 0); return false }
        tick(rt, 5)
        #expect(rt.element(byKey: "r599") == nil)
        let path = try #require(rt.element(byKey: "scroll")).path
        func limit() -> Double { rt.preciseScrollMax(path: path).y }
        func gap() -> Double { limit() - rt.scrollOffset64(forKey: "scroll").y }
        rt.updateIf { _, tx in
            if animated { tx.scrollToBottom("scroll") }
            else { tx.scrollToBottomInstant("stack") }
            return false
        }
        tick(rt)
        if animated {
            let end = limit()
            #expect(gap() > 0 && gap() <= 600.5)
            var frameCount = 0
            var changed = false
            while rt.isAnimating && frameCount < 240 {
                tick(rt)
                frameCount += 1
                if end != limit() { changed = true }
            }
            #expect(!changed)
            #expect((11..<240).contains(frameCount))
        }
        #expect(abs(gap()) < 0.05)
        tick(rt, 10)
        #expect(abs(gap()) < 0.05)
        #expect(rt.state.reports.last == true)
        #expect(rt.element(byKey: "r599") != nil)
    }

    @Test(arguments: [true, false])
    func stickyViewportOwnsItsBottomWhilePlainScrollsSnap(sticky: Bool) {
        let rt = Runtime<State>(state: State(), viewport: Vec2(300, 200), pixelScale: 1) { _, _ in
            col().key("viewport").size(300, 200).scrollY(stickBottom: sticky)
                .scrollSnapType(.yMandatory)
                .child(el().key("first").size(300, 200).scrollSnapAlign(.start))
                .child(el().key("last").size(300, 200).scrollSnapAlign(.start))
                .child(el().key("tail").size(300, 100))
        }
        _ = rt.frame(at: 0)
        rt.updateIf { _, tx in tx.scrollToY("viewport", 0); return false }
        tick(rt)
        rt.updateIf { _, tx in tx.scrollToBottomInstant("viewport"); return false }
        tick(rt, 3)
        #expect(rt.scrollOffset(forKey: "viewport").y == (sticky ? 300 : 200))
    }

    @Test func farFromBottomUnderFollowsPortalOwner() {
        let rt = Runtime<State>(state: State(), viewport: Vec2(400, 600), pixelScale: 1) { _, _ in
            let pop: El<State> = col().key("viewport").size(200, 100).scrollY()
                .onFarFromBottomUnder(20, frame: "pane") { state, far in state.reports.append(far) }
                .child(el().key("content").wFull().h(300))
            return col().sizeFull()
                .child(el().key("pane").size(300, 400).portal("popup", pop))
                .child(el().key("layer").size(300, 180).overlayTarget("popup"))
        }
        _ = rt.frame(at: 0)
        tick(rt, 2)
        #expect(rt.state.reports == [false])
    }

    @Test func hiddenScrollDefersItsFirstReportUntilShown() {
        var state = State()
        state.shown = false
        let rt = Runtime<State>(state: state, viewport: Vec2(300, 200)) { state, _ in
            col().sizeFull().child(
                col().key("scroll").size(300, 200).scrollY().hidden(!state.shown)
                    .child(el().size(300, 500))
                    .onAtBottom { state, at in state.reports.append(at) })
        }
        _ = rt.frame(at: 0)
        tick(rt)
        #expect(rt.state.reports.isEmpty)
        rt.update { state, tx in state.shown = true; tx.instant() }
        tick(rt, 2)
        #expect(rt.state.reports == [false])
    }
}
