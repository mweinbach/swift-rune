import Testing
@testable import Rune
@testable import RuneMotion

@Suite("Hover and group scale")
struct InteractionScaleParityTests {
    private func draw<S>(_ rt: Runtime<S>, _ t: Double, _ native: Bool) {
        if native { _ = rt.renderFrame(at: t) } else { _ = rt.frame(at: t) }
    }

    @Test("Spring exercises no new view commits and propagates to descendants", arguments: [false, true])
    func spring(_ native: Bool) throws {
        let rt = Runtime<Void>(state: (), viewport: Vec2(320, 120)) { _, _ in
            row().size(320, 120).children([
                el().key("tile").size(100, 100).bg(.black).hoverGroup().hoverScale(1.15)
                    .child(el().key("dot").size(20, 20).bg(.white).groupOpacity(0.1, 1)),
                el().key("neighbor").size(100, 100).bg(.white)
            ])
        }
        draw(rt, 0, native)
        let id = try #require(rt.flatNodes.first { $0.key == "tile" }?.nodeId)
        let count = rt.commitCount
        let rest = try #require(rt.element(byKey: "tile"))
        let neighbor = try #require(rt.element(byKey: "neighbor"))
        #expect(!rt.scene.store.has(id, Props.HOVER_SCALE))
        rt.pointerMove(to: Vec2(50, 50), at: 0)
        draw(rt, 0.016, native)
        let rising = try #require(rt.element(byKey: "tile"))
        #expect(rising.scale > 1 && rising.scale < 1.15)
        #expect(rising.moving)
        #expect(rt.element(byKey: "dot")?.opacity == 1)
        #expect(rt.element(byKey: "neighbor")?.rect == neighbor.rect)
        for n in 2...100 { draw(rt, Double(n) / 60, native) }
        let grown = try #require(rt.element(byKey: "tile"))
        #expect(abs(grown.scale - 1.15) < 0.0001)
        #expect(abs(grown.rect[0] + 7.5) < 0.01)
        #expect(abs(grown.rect[2] - 115) < 0.01)
        #expect(grown.target == rest.target)
        #expect(rt.element(byKey: "dot")?.scale == grown.scale)
        #expect(!grown.moving)
        rt.pointerMove(to: Vec2(250, 30), at: 1.7)
        draw(rt, 1.716, native)
        let leaving = try #require(rt.element(byKey: "tile"))
        #expect(leaving.scale > 1 && leaving.scale < 1.15)
        for n in 104...195 { draw(rt, Double(n) / 60, native) }
        #expect(rt.element(byKey: "tile")?.scale == 1)
        #expect(rt.commitCount == count)
    }

    @Test("Timed curves honor origin and fall back to inherited motion", arguments: [false, true])
    func timing(_ native: Bool) throws {
        let rt = Runtime<Void>(state: (), viewport: Vec2(240, 240)) { _, _ in
            let enter = Anim<Float>(curve: .linear(0.2))
            let exit = Anim<Float>(curve: .linear(0.4))
            return col().size(240, 240).hoverMotionWithin(enter, exit).child(
                el().key("tile").size(100, 100).origin(0, 0).bg(.white)
                    .hoverScale(1.2).tokenHoverMotion(.instant, .instant))
        }
        draw(rt, 0, native)
        rt.pointerMove(to: Vec2(50, 50), at: 0)
        draw(rt, 0, native)
        draw(rt, 0.1, native)
        let mid = try #require(rt.element(byKey: "tile"))
        #expect(abs(mid.scale - 1.1) < 0.01)
        #expect(mid.rect[0] == 0 && mid.rect[1] == 0)
        draw(rt, 0.25, native)
        let end = try #require(rt.element(byKey: "tile"))
        #expect(abs(end.rect[2] - 120) < 0.1)
        rt.pointerMove(to: Vec2(200, 50), at: 0.25)
        draw(rt, 0.25, native)
        draw(rt, 0.45, native)
        let tail = try #require(rt.element(byKey: "tile"))
        #expect(abs(tail.scale - 1.1) < 0.01)
    }

    @Test("Group and local keyboard focus obey pointer-only scopes", arguments: [false, true])
    func keyboard(_ native: Bool) throws {
        let rt = Runtime<Void>(state: (), viewport: Vec2(260, 100)) { _, _ in
            row().size(260, 100).children([
                row().key("scope").size(140, 80).hoverGroup().hoverMotion(.instant, .instant).children([
                    el().key("a").size(80, 60).bg(.black).focusable(true)
                        .hoverScale(1.05).hoverMotion(.instant, .instant),
                    el().key("mark").size(40, 40).bg(.white).groupScale(1.1)
                ]),
                el().key("b").size(80, 60).bg(.black).focusable(true)
                    .hoverGroupPointer().hoverScale(1.3).hoverMotion(.instant, .instant)
            ])
        }
        draw(rt, 0, native)
        _ = rt.keyDown(KeyEvent(key: .tab), at: 0.01)
        draw(rt, 0.02, native)
        #expect(rt.element(byKey: "a")?.scale == 1.05)
        #expect(rt.element(byKey: "mark")?.scale == 1.1)
        _ = rt.keyDown(KeyEvent(key: .tab), at: 0.03)
        draw(rt, 0.04, native)
        #expect(rt.element(byKey: "a")?.scale == 1)
        #expect(rt.element(byKey: "mark")?.scale == 1)
        #expect(rt.element(byKey: "b")?.scale == 1)
    }

    @Test("Growing and shrinking leave hit testing at the resting edge", arguments: [false, true])
    func hitAtRest(_ native: Bool) throws {
        for k: Float in [0.5, 1.5] {
            let rt = Runtime<Void>(state: (), viewport: Vec2(260, 120)) { _, _ in
                row().size(260, 120).child(
                    el().key("a").size(100, 100).bg(.black).hoverScale(k).hoverMotion(.instant, .instant)
                        .onClick { _, _ in })
            }
            draw(rt, 0, native)
            for index in 1...4 {
                let t = Double(index) / 100
                rt.pointerMove(to: Vec2(99, 50), at: t)
                draw(rt, t, native)
                #expect(rt.element(byKey: "a")?.scale == k)
                #expect(rt.hitTest(at: Vec2(99, 50))?.node.key == "a")
                #expect(rt.hitTest(at: Vec2(101, 50))?.node.key != "a")
            }
            rt.pointerMove(to: Vec2(101, 50), at: 0.05)
            draw(rt, 0.05, native)
            #expect(rt.element(byKey: "a")?.scale == 1)
        }
    }

    @Test("Both tracks compose with base, clear on removal and respect accessibility settings", arguments: [false, true])
    func compose(_ native: Bool) throws {
        let rt = Runtime<Int>(state: 0, viewport: Vec2(240, 180)) { state, _ in
            var tile = El<Int>().key("tile").size(100, 100).bg(.black).scale(1.1)
            if state != 3 { tile = tile.hoverScale(1.2).groupScale(1.3).hoverMotion(.instant, .instant) }
            return row().size(240, 180).hoverGroup().hoverMotion(.instant, .instant)
                .disabled(state == 1).inert(state == 2).child(tile)
        }
        draw(rt, 0, native)
        rt.pointerMove(to: Vec2(40, 40), at: 0.01)
        draw(rt, 0.02, native)
        let id = try #require(rt.flatNodes.first { $0.key == "tile" }?.nodeId)
        let lit = try #require(rt.element(byKey: "tile"))
        #expect(abs(lit.scale - 1.1 * 1.2 * 1.3) < 0.001)
        rt.reducedMotion = true
        draw(rt, 0.03, native)
        #expect(rt.element(byKey: "tile")?.scale == 1.1)
        rt.reducedMotion = false
        for state in [1, 2, 3] {
            let t = Double(state) / 10
            rt.state = state
            rt.dirtyCommit(at: t)
            draw(rt, t, native)
            #expect(rt.element(byKey: "tile")?.scale == 1.1)
        }
        #expect(!rt.scene.store.has(id, Props.HOVER_SCALE))
        #expect(!rt.scene.store.has(id, Props.GROUP_SCALE))
    }

    @Test("Invalid and identity scale do not allocate a modifier")
    func sanitize() {
        for k: Float in [.nan, .infinity, -.infinity, 0, -2, 1] {
            let tile = El<Void>().hoverScale(k).groupScale(k)
            #expect(tile._cold?.hoverScale == nil)
            #expect(tile._cold?.groupScale == nil)
        }
    }
}
