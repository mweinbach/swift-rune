import Testing
@testable import Rune

@Suite("Stationary scroll cards and bounded anchors")
struct StationaryScrollCardTests {
    private func box<S>(_ rt: Runtime<S>, _ key: String) throws -> [Float] {
        try #require(rt.presented(key)?.rect)
    }

    @Test(arguments: [false, true])
    func followsWrappedHeaderAndHoldsRoundedMaskDuringScroll(reference: Bool) throws {
        let rt = Runtime(state: (), viewport: Vec2(460, 300), pixelScale: 1.5) { _, _ in
            let head: El<Void> = text("Header words that wrap onto more lines when the window narrows")
                .key("head").wrap(.wrap).wFull()
            let body: El<Void> = col().key("body").w(600).clipRounded(4).clipInScroll()
                .child(el().key("row0").size(600, 32).bg(.white))
            return col().key("decor").wFull().p(2)
                .child(el().key("bg").pin(top: 0, right: 2, left: 2).spanYOf("body"))
                .child(head)
                .child(col().key("scroll").wFull().scrollX().clipRounded(4).child(body))
        }
        var mask: SIMD4<Float>?
        func draw(_ t: Double) {
            if reference {
                let frame = rt.frame(at: t)
                if let layer = frame.primitives.last(where: { $0.kind == .layerBegin && $0.radii != .zero }) {
                    mask = SIMD4(layer.rect.x, layer.rect.y, layer.rect.x + layer.rect.z, layer.rect.y + layer.rect.w)
                }
            } else {
                let frame = rt.renderFrame(at: t)
                mask = frame.instances.first(where: { $0.params.y == KIND_RECT })?.clip
            }
        }
        draw(0)
        let first = try box(rt, "body")
        let bg = try box(rt, "bg")
        #expect(abs(bg[1] - first[1]) < 0.05 && abs(bg[3] - first[3]) < 0.05)
        rt.setViewport(Vec2(140, 300), pixelScale: 1.5)
        draw(0)
        let second = try box(rt, "body")
        let pinned = try box(rt, "bg")
        #expect(second[1] > first[1] + 8)
        #expect(abs(pinned[1] - second[1]) < 0.05 && abs(pinned[3] - second[3]) < 0.05)
        rt.wheelXY(60, second[1] + 8, dx: -160, dy: 0)
        for i in 1...30 { draw(Double(i) / 60) }
        let scrolled = try box(rt, "row0")
        #expect(scrolled[0] < -100)
        let stationary = try #require(mask)
        #expect(abs(stationary.x - pinned[0] * 1.5) < 1)
        #expect(abs(stationary.z - (pinned[0] + pinned[2]) * 1.5) < 1)
    }

    @Test func spanResolvesInsideTheParentAndMovesItsSubtree() throws {
        let rt = Runtime(state: 30, viewport: Vec2(520, 240), pixelScale: 1) { height, _ in
            let covering: El<Int> = el().key("bg").pin(top: 0, right: 4, left: 4).spanYOf("body")
                .child(el().key("body").absolute(x: 3, y: 6).size(8, 8))
                .child(el().key("follower").absolute(x: 11, y: 9).size(12, 12))
            return col().wFull()
                .child(el().key("body").size(280, 30))
                .child(col().key("panel").w(200).child(covering)
                    .child(el().size(140, 20))
                    .child(col().key("inner").wFull().child(el().key("body").wFull().h(Float(height)))))
                .child(el().key("unknown").absolute(x: 3, y: 5).size(11, 19).spanYOf("absent"))
        }
        _ = rt.frame(at: 0)
        #expect(try box(rt, "bg") == [4, 50, 192, 30])
        #expect(try box(rt, "follower") == [15, 59, 12, 12])
        #expect(try box(rt, "unknown") == [3, 5, 11, 19])
        rt.update(at: 0.01) { h, tx in h = 86; tx.instant() }
        _ = rt.frame(at: 0.01)
        #expect(try box(rt, "bg") == [4, 50, 192, 86])
    }

    @Test func boundedAnchorHelperHonorsSafeInsetsAndFiniteEdges() {
        let cases: [([Float], Side, Align)] = [
            ([20, 550, 60, 570], .bottom, .start), ([740, 100, 780, 130], .right, .start),
            ([12, 20, 52, 40], .bottom, .end), ([200, 200, 260, 224], .top, .center)
        ]
        for (t, side, align) in cases {
            let bounded = anchorRectIn(t, size: (120, 80), side: side, align: align, gap: 4, bounds: [0, 0, 800, 600])
            #expect(bounded == anchorRect(t, size: (120, 80), side: side, align: align, gap: 4, window: (800, 600)))
        }
        #expect(anchorRectIn([380, 100, 480, 130], size: (256, 80), side: .right, align: .start, gap: 4,
                             bounds: [100, 0, 500, 600]) == [120, 100, 376, 180])
        #expect(anchorRectIn([105, 80, 125, 100], size: (100, 40), side: .bottom, align: .center, gap: 4,
                             bounds: [100, 50, 300, 250]) == [108, 104, 208, 144])
        let extremes: [((Float, Float), [Float])] = [
            ((0, 0), [100, 50, 400, 300]), ((2000, 2000), [100, 50, 400, 300]), ((80, 40), [100, 100, 100, 100])
        ]
        for (size, extent) in extremes {
            let output = anchorRectIn([150, 120, 190, 144], size: size, side: .bottom, align: .start, gap: 4, bounds: extent)
            #expect(output.allSatisfy { $0.isFinite })
        }
    }

    @Test(arguments: [false, true], [false, true])
    func anchorIgnoresHiddenAndDescendantBoundariesOnEveryPaint(reference: Bool, fit: Bool) throws {
        let rt = Runtime(state: (), viewport: Vec2(600, 300), pixelScale: 1) { _, _ in
            let trigger: El<Void> = el().key("trigger").absolute(x: 300, y: 60).size(40, 24)
            let hidden: El<Void> = el().key("hidden").hidden(true)
                .child(el().key("pane").size(80, 20))
            let body: El<Void> = col().key("popup").size(120, 50).bg(.black)
                .child(el().key("pane").size(8, 8))
            let popup = fit
                ? body.anchoredFit("trigger", side: .right, align: .start, gap: 4)
                : body.anchored("trigger", side: .right, align: .start, gap: 4)
            let pane: El<Void> = col().key("pane").absolute(x: 100, y: 0).size(300, 300)
            return col().sizeFull().child(trigger).child(hidden).child(popup.anchoredIn("pane")).child(pane)
        }
        // The actual pane ends at x=400, so the popup must flip left of the
        // trigger. Neither an earlier hidden match nor its own child qualifies.
        for time in [0.0, 0.01, 0.02] {
            if reference { _ = rt.frame(at: time) }
            else { _ = rt.renderFrame(at: time) }
            #expect(try box(rt, "popup") == [176, 60, 120, 50])
        }
    }

    @Test func overlaysHonorForwardReferencesWindowIntersectionAndWrapScrollArea() throws {
        func card(_ size: Vec2, _ key: String = "card") -> El<Void> {
            col().key(key).size(size.x, size.y).anchored("trig", side: .right, align: .start, gap: 4)
        }
        let forward = Runtime(state: (), viewport: Vec2(700, 400), pixelScale: 1) { _, _ in
            col().sizeFull().child(card(Vec2(200, 60)).anchoredIn("later"))
                .child(col().key("later").absolute(x: 100, y: 50).size(320, 200)
                    .child(el().key("trig").absolute(x: 240, y: 40).size(60, 24)))
        }
        _ = forward.frame(at: 0)
        #expect(try box(forward, "card") == [136, 90, 200, 60])

        let oversize = Runtime(state: (), viewport: Vec2(400, 300), pixelScale: 1) { _, _ in
            col().sizeFull().child(col().key("wide").absolute(x: 50, y: 20).size(650, 260)
                .child(el().key("trig").absolute(x: 290, y: 60).size(40, 24)))
                .child(card(Vec2(120, 50)).anchoredIn("wide"))
        }
        _ = oversize.frame(at: 0)
        #expect(try box(oversize, "card") == [216, 80, 120, 50])

        let invalid = Runtime(state: (), viewport: Vec2(600, 300), pixelScale: 1) { _, _ in
            col().sizeFull().child(el().key("trig").absolute(x: 300, y: 60).size(40, 24))
                .child(card(Vec2(120, 50), "missing").anchoredIn("absent"))
                .child(card(Vec2(120, 50), "self").anchoredIn("self"))
                .child(card(Vec2(120, 50), "plain"))
        }
        _ = invalid.frame(at: 0)
        for key in ["missing", "self", "plain"] { #expect(try box(invalid, key) == [344, 60, 120, 50]) }

        let wrapped = Runtime(state: (), viewport: Vec2(800, 400), pixelScale: 1) { _, _ in
            let area = card(Vec2(160, 60), "inner").anchoredIn("pane").wrapScrollArea()
            return row().sizeFull().child(col().key("pane").absolute(x: 100, y: 0).size(300, 400)
                .child(el().key("trig").absolute(x: 220, y: 60).size(60, 24)))
                .child(area.outer.child(area.viewport))
        }
        _ = wrapped.frame(at: 0)
        #expect(try box(wrapped, "inner-scroll-area") == [156, 60, 160, 60])
    }

    @Test func panelsFlipAndClampBothAxes() throws {
        let rt = Runtime(state: (), viewport: Vec2(600, 400), pixelScale: 1) { _, _ in
            let pane: El<Void> = col().key("pane").absolute(x: 100, y: 80).size(260, 200)
                .child(el().key("right").absolute(x: 200, y: 20).size(40, 24))
                .child(el().key("left").absolute(x: 4, y: 100).size(20, 24))
            return col().sizeFull().child(pane)
                .child(col().key("flip").size(120, 50).anchored("right", side: .bottom, align: .start, gap: 4).anchoredIn("pane"))
                .child(col().key("shift").size(120, 50).anchored("left", side: .bottom, align: .center, gap: 4).anchoredIn("pane"))
        }
        _ = rt.frame(at: 0)
        #expect(try box(rt, "flip") == [220, 128, 120, 50])
        #expect(try box(rt, "shift") == [108, 208, 120, 50])
    }

    @Test func anchoredFitUsesAvailableRoomInsideThePane() throws {
        let rt = Runtime(state: (), viewport: Vec2(800, 600), pixelScale: 1) { _, _ in
            let pane: El<Void> = col().key("panel").absolute(x: 80, y: 100).size(280, 220)
                .child(el().key("v").absolute(x: 20, y: 150).size(80, 24))
                .child(el().key("h").absolute(x: 210, y: 40).size(50, 24))
            let children: [El<Void>] = (0..<30).map { el().key("line\($0)").size(100, 20) }
            let list: El<Void> = col().key("scroll").shrink().minH(0).scrollY().child(col().children(children))
            let menu: El<Void> = col().key("menu").w(100).child(list)
                .anchoredFit("v", side: .bottom, align: .start, gap: 4).anchoredIn("panel")
            let card: El<Void> = col().key("card").h(40).child(el().size(400, 40).shrink())
                .anchoredFit("h", side: .right, align: .start, gap: 4).anchoredIn("panel")
            return col().sizeFull().child(pane).child(menu).child(card)
        }
        _ = rt.frame(at: 0)
        let menu = try box(rt, "menu")
        #expect(menu[3] == 137)
        #expect(menu[1] >= 108 && menu[1] + menu[3] <= 246)
        let card = try box(rt, "card")
        #expect(card[2] == 197)
        #expect(card[0] >= 88 && card[0] + card[2] <= 286)
    }

    @Test func scrolledBoundaryMaintainsTheFlippedSide() throws {
        let rt = Runtime(state: (), viewport: Vec2(600, 400), pixelScale: 1) { _, _ in
            let pane: El<Void> = col().key("pane").size(300, 260)
                .child(el().key("trig").absolute(x: 20, y: 170).size(80, 24))
            let scroll: El<Void> = col().key("scroller").size(400, 400).scrollY()
                .child(el().size(300, 200)).child(pane).child(el().size(300, 300))
            return col().sizeFull().child(scroll).child(col().key("card").size(100, 80)
                .anchored("trig", side: .bottom, align: .start, gap: 4).anchoredIn("pane"))
        }
        _ = rt.frame(at: 0)
        #expect(try box(rt, "card") == [20, 286, 100, 80])
        rt.wheelXY(100, 100, dx: 0, dy: -150)
        for i in 1...4 { _ = rt.frame(at: Double(i) / 120) }
        #expect(try box(rt, "pane") == [0, 50, 300, 260])
        #expect(try box(rt, "card") == [20, 136, 100, 80])
    }

    @Test(arguments: [false, true])
    func listAndDrawerChooseTheRightBoundary(_ bounded: Bool) throws {
        final class Observation { var placement: (Side, Align)? }
        let value = Observation()
        let rt = Runtime(state: value, viewport: Vec2(800, 600), pixelScale: 1) { state, cx in
            state.placement = cx.anchorPlacement("card")
            let list: El<Observation> = col().key("list").absolute(x: 100, y: 0).size(400, 600)
                .child(el().key("trig").absolute(x: 300, y: 100).size(90, 30))
            let card: El<Observation> = col().key("card").size(256, 80)
                .anchored("trig", side: .right, align: .start, gap: 8)
            return col().sizeFull().child(list).child(col().key("drawer").absolute(x: 500, y: 0).size(300, 600))
                .child(bounded ? card.anchoredIn("list") : card)
        }
        _ = rt.frame(at: 0)
        #expect(try box(rt, "card") == [bounded ? 136 : 498, 100, 256, 80])
        #expect(value.placement?.0 == (bounded ? .left : .right))
        #expect(value.placement?.1 == .start)
    }
}
