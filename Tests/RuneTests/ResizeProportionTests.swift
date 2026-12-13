import Testing
@testable import Rune

@Suite("Virtual lists retain their scroll proportion on viewport resize")
struct ResizeProportionTests {
    private struct Deck {
        var count = 50
        var enabled = true
        var noAnchor = false
        var anchor = false
        var sticky = false
        var known = true
        var fixed: Vec2? = nil
        var split = false
        var header = false
        var scale: Float = 0.5
    }

    private func runtime(_ deck: Deck = Deck(), reports: @escaping (ScrollPos) -> Void = { _ in }) -> Runtime<Deck> {
        Runtime<Deck>(state: deck, viewport: Vec2(800, 600), pixelScale: 1) { state, cx in
            let width = cx.windowSize().0
            let height = (state.split ? state.fixed?.x ?? width : width) * state.scale
            var list: El<Deck> = col().key("rows").w(3000).gap(10).growth()
                .virtualRows(count: state.count, estimatedRowHeight: 400, key: { _, i in "s\(i)" }) { _, _ in
                    El<Deck>().wFull().h(height)
                }
            if state.known { list = list.virtualRowHeights { _, _ in height } }
            var view: El<Deck> = col().key("scroll").wFull().hFull()
                .scrollY(stickBottom: state.sticky).scrollXY()
                .scrollResizeProportion(state.enabled)
                .scrollAnchor(state.anchor)
                .noScrollAnchor(state.noAnchor)
                .onScrollOffset(reports)
            if let size = state.fixed { view = view.size(size.x, size.y) }
            if state.header { view = view.child(El<Deck>().key("header").wFull().h(width * 0.25)) }
            view = view.child(list)
            if state.fixed != nil { return col().wFull().hFull().child(view) }
            return view
        }
    }

    private func settle(_ rt: Runtime<Deck>, _ time: Double) {
        for n in 0..<20 {
            _ = rt.frame(at: time + Double(n) / 60)
            if !rt.hasPendingCommit && !rt.isAnimating { break }
        }
    }

    private func place(_ rt: Runtime<Deck>, ratio: Double = 0.5) {
        settle(rt, 0)
        let offset = ratio * rt.scrollMax64(forKey: "scroll").y
        rt.update(at: 1) { _, tx in tx.scrollToYF64("scroll", offset) }
        settle(rt, 1)
        #expect(abs(rt.scrollOffset64(forKey: "scroll").y - offset) < 0.001)
    }

    private func assertRatio(_ rt: Runtime<Deck>, _ wanted: Double = 0.5, sourceLocation: SourceLocation = #_sourceLocation) {
        let limit = rt.scrollMax64(forKey: "scroll").y
        let offset = rt.scrollOffset64(forKey: "scroll").y
        #expect(abs(offset - limit * wanted) < 0.001, sourceLocation: sourceLocation)
    }

    @Test func builderIsOptInAndCanBeDisabledAgain() {
        let plain: El<Int> = col().scrollXY()
        #expect(!plain.scrollResizeProportionEnabled)
        var enabled = plain.scrollResizeProportion()
        #expect(enabled.scrollResizeProportionEnabled)
        #expect(!plain.scrollResizeProportionEnabled)
        enabled.setScrollResizeProportion(false)
        #expect(!enabled.scrollResizeProportionEnabled)
    }

    @Test func wideningShrinkingAndRoundTripsDoNotRequireFollowUpCommits() {
        for noAnchor in [false, true] {
            let rt = runtime(Deck(noAnchor: noAnchor))
            place(rt)
            for (n, w) in [Float(1600), 400, 800].enumerated() {
                let time = Double(n + 2)
                let before = rt.commitCount
                rt.setViewport(Vec2(w, 600))
                _ = rt.frame(at: time)
                #expect(rt.scrollMax64(forKey: "scroll").y == Double(w * 25 + 490 - 600))
                assertRatio(rt)
                #expect(rt.element(byKey: "s24") != nil || rt.element(byKey: "s25") != nil)
                #expect(rt.commitCount == before + 1)
                #expect(!rt.virtualListsNeedWindowUpdate())
                for frame in 1...3 { _ = rt.frame(at: time + Double(frame) / 60) }
                #expect(rt.commitCount == before + 1)
            }
        }
    }

    @Test func responsiveHeaderContributesToMeasuredOverflow() {
        let rt = runtime(Deck(header: true))
        place(rt, ratio: 0.35)
        rt.setViewport(Vec2(1200, 750))
        _ = rt.frame(at: 2)
        #expect(rt.scrollMax64(forKey: "scroll").y == 30_000 + 490 + 300 - 750)
        assertRatio(rt, 0.35)
        #expect(!rt.virtualListsNeedWindowUpdate())
    }

    @Test func explicitSplitPaneResizeDoesNotRequireAWindowResize() {
        let rt = runtime(Deck(fixed: Vec2(450, 360), split: true))
        place(rt, ratio: 0.6)
        rt.update(at: 2) { state, _ in state.fixed = Vec2(650, 540) }
        _ = rt.frame(at: 2)
        #expect(rt.scrollMax64(forKey: "scroll").y == 16_250 + 490 - 540)
        assertRatio(rt, 0.6)
    }

    @Test func unrelatedRequestsAndHorizontalScrollDoNotSuppressVerticalProportion() {
        var reports: [ScrollPos] = []
        let rt = runtime { reports.append($0) }
        place(rt)
        reports.removeAll()
        rt.setViewport(Vec2(1100, 600))
        rt.update(at: 2) { _, tx in
            tx.scrollToX("scroll", 120)
            tx.scrollIntoView("elsewhere")
        }
        _ = rt.frame(at: 2)
        assertRatio(rt)
        #expect(rt.scrollOffset64(forKey: "scroll").x == 120)
        #expect(reports.last?.source == .programmatic)
        rt.setViewport(Vec2(1450, 600))
        rt.update(at: 3) { _, tx in tx.scrollToInstant("scroll", x: 0, y: 250) }
        _ = rt.frame(at: 3)
        #expect(rt.scrollOffset64(forKey: "scroll").y == 250)
        rt.setViewport(Vec2(840, 600))
        rt.update(at: 4) { _, tx in tx.scrollToBottomInstant("scroll") }
        _ = rt.frame(at: 4)
        assertRatio(rt, 1)
    }

    @Test func boundariesAndNonScrollingContentStayExact() {
        for ratio in [0.0, 1.0] {
            let rt = runtime()
            place(rt, ratio: ratio)
            rt.setViewport(Vec2(1440, 800))
            _ = rt.frame(at: 2)
            assertRatio(rt, ratio)
        }
        let rt = runtime(Deck(count: 1))
        settle(rt, 0)
        #expect(rt.scrollMax64(forKey: "scroll").y == 0)
        rt.setViewport(Vec2(1600, 600))
        _ = rt.frame(at: 2)
        #expect(rt.scrollMax64(forKey: "scroll").y == 200)
        assertRatio(rt, 0)
    }

    @Test func disabledStickyAndUnchangedViewportsRespectAnchorOptOut() {
        for deck in [
            Deck(enabled: false, noAnchor: true),
            Deck(noAnchor: true, sticky: true),
            Deck(noAnchor: true, known: false),
            Deck(noAnchor: true, fixed: Vec2(500, 400))
        ] {
            let rt = runtime(deck)
            place(rt)
            let initial = rt.scrollOffset64(forKey: "scroll").y
            rt.setViewport(Vec2(1600, 600))
            _ = rt.frame(at: 2)
            let after = rt.scrollOffset64(forKey: "scroll").y
            #expect(abs(after - initial) < 0.5)
        }
    }

    @Test func anchorAndOrdinaryHeightChangesKeepTheSameItem() {
        for explicit in [false, true] {
            let rt = runtime(Deck(anchor: explicit))
            place(rt)
            let top = rt.element(byKey: "s24")?.rect[1]
            if explicit {
                rt.setViewport(Vec2(1600, 600))
            } else {
                rt.update { state, _ in state.scale = 1 }
            }
            _ = rt.frame(at: 2)
            #expect(top != nil)
            #expect(rt.element(byKey: "s24")?.rect[1] == top)
            let after = rt.scrollOffset64(forKey: "scroll").y
            #expect(after == 19_545)
            #expect(abs(after - rt.scrollMax64(forKey: "scroll").y * 0.5) > 100)
        }
    }

    @Test func activeGlideFinishesAtItsOwnDestinationAcrossResize() throws {
        let rt = runtime(Deck(noAnchor: true))
        place(rt)
        let path = try #require(rt.flatNodes.first { $0.key == "scroll" }?.path)
        rt.update(at: 2) { _, tx in tx.scrollTo("scroll", x: 0, y: 1_000) }
        _ = rt.frame(at: 2)
        try #require(rt.scrollGlidingPaths.contains(path))
        rt.setViewport(Vec2(1_600, 600))
        _ = rt.frame(at: 2.01)
        for n in 1...180 {
            _ = rt.frame(at: 2.01 + Double(n) / 60)
            if !rt.hasPendingCommit && !rt.isAnimating { break }
        }
        let offset = rt.scrollOffset64(forKey: "scroll").y
        #expect(abs(offset - 1_000) < 1)
        #expect(!rt.scrollGlidingPaths.contains(path))
    }

    @Test func touchAndExplicitKeepsHavePriority() throws {
        let rt = runtime(Deck(noAnchor: true))
        place(rt)
        rt.touchDown(id: 1, at: Vec2(200, 200), time: 2)
        rt.touchMove(id: 1, at: Vec2(200, 180), time: 2.01)
        rt.touchMove(id: 1, at: Vec2(200, 160), time: 2.02)
        let touched = rt.scrollOffset64(forKey: "scroll").y
        rt.setViewport(Vec2(1600, 600))
        _ = rt.frame(at: 2.03)
        #expect(abs(rt.scrollOffset64(forKey: "scroll").y - touched) < 0.5)
        rt.touchUp(id: 1, at: Vec2(200, 160), time: 2.04, cancelled: true)
        let kept = runtime()
        place(kept)
        let top = try #require(kept.element(byKey: "s24")?.rect[1])
        kept.setViewport(Vec2(1600, 600))
        kept.update(at: 2) { _, tx in tx.keepOnScreen("s24") }
        _ = kept.frame(at: 2)
        let after = try #require(kept.element(byKey: "s24")?.rect[1])
        #expect(abs(after - top) < 1.5)
    }
}
