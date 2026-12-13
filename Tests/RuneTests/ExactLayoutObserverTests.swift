import Testing
@testable import Rune

@MainActor
@Suite("Precision and display-scale changes in layout observers")
struct ExactLayoutObserverTests {
    @Test func exactHandlerSurvivesChainingAndNormalReplacementRestoresDeadband() {
        var regular: [Float] = []
        var exact: [Float] = []
        var chained: [Float] = []
        var replaced: [Float] = []
        let rt = Runtime(state: Float(100), viewport: Vec2(300, 200), pixelScale: 1) { width, _ in
            col().sizeFull()
                .child(el().key("regular").size(width, 20)
                    .onLayoutAny { rect, tx in regular.append(rect[2]); tx.liveOnly() })
                .child(el().key("exact").size(width, 20)
                    .onLayoutAnyExact { rect, tx in exact.append(rect[2]); tx.liveOnly() }
                    .chainOnLayoutTx { _, rect, tx in chained.append(rect[2]); tx.liveOnly() })
                .child(el().key("replaced").size(width, 20)
                    .onLayoutAnyExact { _, _ in Issue.record("Replaced callback ran") }
                    .onLayoutAny { rect, tx in replaced.append(rect[2]); tx.liveOnly() })
        }
        rt.frame(at: 0)
        for i in 1...5 {
            rt.update { width, tx in width = 100 + Float(i) * 0.125; tx.instant() }
            rt.frame(at: Double(i) / 10)
        }
        rt.frame(at: 1)
        #expect(exact == [100, 100.125, 100.25, 100.375, 100.5, 100.625])
        #expect(chained == exact)
        #expect(regular == [100, 100.625])
        #expect(replaced == regular)
    }

    @Test func changingScaleReissuesLocalAndDrawnBoundsOnly() {
        var laid: [Float] = [], drawn: [Float] = [], exact: [Float] = []
        var screen = [[Float]]()
        let size = Vec2(300, 200)
        let rt = Runtime(state: (), viewport: size, pixelScale: 1) { _, _ in
            col().sizeFull()
                .child(el().key("card").size(120, 40)
                    .onLayoutAny { _, tx in laid.append(tx.scale()); tx.liveOnly() }
                    .onDrawnLayoutTx { _, _, tx in drawn.append(tx.scale()); tx.liveOnly() }
                    .onScreenLayoutTx { _, rect, tx in screen.append(rect); tx.liveOnly() })
                .child(el().key("empty").size(0, 0)
                    .onLayoutAnyExact { _, tx in exact.append(tx.scale()); tx.liveOnly() })
        }
        rt.frame(at: 0)
        rt.frame(at: 0.1)
        #expect(laid == [1] && exact == [1] && drawn == [1])
        rt.setViewport(size, pixelScale: 2)
        rt.frame(at: 0.2)
        rt.frame(at: 0.3)
        #expect(laid == [1, 2])
        #expect(exact == [1, 2])
        #expect(drawn == [1, 2])
        #expect(screen.count == 1)
    }
}
