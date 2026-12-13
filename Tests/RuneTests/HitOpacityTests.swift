// crates/rune/src/runtime/input/hit_tests.rs
import RuneMotion
import Testing
@testable import Rune

@Suite("First frame input opacity")
struct HitOpacityTests {
    private struct Model {
        var shown = false
        var modal = false
        var hits: [String] = []
        var moves = 0
        var enters = 0
        var hovers = 0
        var secondary = 0
    }

    private func paint(_ rt: Runtime<Model>, _ native: Bool, _ t: Double = 0) {
        if native { _ = rt.renderFrame(at: t) } else { _ = rt.frame(at: t) }
    }

    private func click(_ rt: Runtime<Model>, _ native: Bool, _ point: Vec2, at t: Double = 0) {
        rt.pointerDown(at: point, at: t)
        rt.pointerUp(at: point, at: t)
        paint(rt, native, t)
    }

    @Test(arguments: [false, true])
    func directAndNestedPressBeforeFirstVisibleSample(_ native: Bool) throws {
        let rt = Runtime(state: Model(), viewport: Vec2(120, 100)) { s, _ in
            var root: El<Model> = col().sizeFull()
            if s.shown {
                root = root.child(el().key("direct").size(100, 40).onClick { $0.hits.append("direct") })
                    .child(col().key("panel").size(100, 40)
                        .child(el().key("nested").size(100, 40).onClick { $0.hits.append("nested") }))
            }
            return root
        }
        paint(rt, native)
        rt.update { s, _ in s.shown = true }
        paint(rt, native)
        for key in ["direct", "nested"] {
            let p = try #require(rt.find(key))
            #expect(rt.presented(key)?.opacity == 0)
            #expect(rt.elementAt(p.x, p.y)?.key != key)
            #expect(rt.elementAtWith(p.x, p.y, pick: Pick().interactive())?.key == key)
            click(rt, native, p)
        }
        #expect(rt.state.hits == ["direct", "nested"])
    }

    @Test(arguments: [false, true])
    func hoverMoveSecondaryTouchDropWheelAndModal(_ native: Bool) throws {
        let rt = Runtime(state: Model(), viewport: Vec2(200, 120)) { s, _ in
            var root: El<Model> = col().sizeFull()
            if s.shown {
                let button: El<Model> = el().key("btn").absolute(x: 10, y: 10).size(80, 30)
                    .hit().cursor(.pointer).onClick { $0.hits.append("btn") }
                    .onHover { $0.hovers += 1 }
                    .onHoverChange { s, over, _ in if over { s.enters += 1 } }
                    .onPointerMove { s, _, _ in s.moves += 1 }
                    .onSecondaryPress { s, _, _ in s.secondary += 1 }
                root = root.child(button)
                    .child(el().key("drop").absolute(x: 100, y: 10).size(80, 30).onDropFiles { _, _, _ in })
                    .child(col().key("scroll").absolute(x: 10, y: 50).size(160, 60).scrollY(stickBottom: false)
                        .child(el().key("tall").size(160, 300)))
            }
            if s.modal {
                root = root.child(col().key("modal").absolute(x: 20, y: 20).size(160, 80).modal()
                    .child(el().key("confirm").size(100, 30).onClick { $0.hits.append("confirm") }))
            }
            return root
        }
        paint(rt, native)
        rt.update { s, _ in s.shown = true }
        paint(rt, native)
        let button = try #require(rt.find("btn"))
        let drop = try #require(rt.find("drop"))
        #expect(rt.elementAtWith(drop.x, drop.y, pick: Pick().dropTargets())?.key == "drop")
        #expect(rt.hitRegions().contains([10, 10, 90, 40]))
        rt.pointerMove(to: button, at: 0)
        #expect(rt.currentCursor() == .pointer)
        rt.secondaryDown(at: button)
        rt.secondaryUp(at: button)
        paint(rt, native)
        #expect(rt.state.moves == 1)
        #expect(rt.state.enters == 1)
        #expect(rt.state.hovers == 1)
        #expect(rt.state.secondary == 1)
        rt.touch(id: 1, phase: .started, at: button, time: 0)
        rt.touch(id: 1, phase: .ended, at: button, time: 0.01)
        paint(rt, native)
        #expect(rt.state.hits == ["btn"])
        let scroll = try #require(rt.find("scroll"))
        let before = try #require(rt.find("tall"))
        rt.wheelXY(scroll.x, scroll.y, dx: 0, dy: -40, at: 0)
        paint(rt, native, 1 / 60)
        let after = try #require(rt.find("tall"))
        #expect(after.y < before.y)
        rt.update { s, _ in s.modal = true }
        paint(rt, native, 1 / 60)
        let confirm = try #require(rt.find("confirm"))
        click(rt, native, confirm, at: 1 / 60)
        #expect(rt.state.hits == ["btn", "confirm"])
    }

    @Test(arguments: [false, true])
    func authoredAndLiveZeroDelayedFrozenAndExitingIgnoreInput(_ native: Bool) {
        let live = Live<Float>(0)
        let rt = Runtime(state: Model(), viewport: Vec2(220, 100)) { s, _ in
            var root: El<Model> = col().sizeFull()
            if s.shown {
                root = root.child(el().key("zero").absolute(x: 0, y: 0).size(60, 30)
                    .opacity(0).onClick { $0.hits.append("zero") })
                    .child(col().absolute(x: 70, y: 0).size(60, 30).opacity(0)
                        .child(el().key("parent").size(60, 30).onClick { $0.hits.append("parent") }))
                    .child(el().key("live").absolute(x: 140, y: 0).size(60, 30)
                        .liveOpacity(live.binding).onClick { $0.hits.append("live") })
                    .child(el().key("delay").absolute(x: 0, y: 40).size(60, 30)
                        .enterDelay(0.5).onClick { $0.hits.append("delay") })
                    .child(el().key("frozen").absolute(x: 70, y: 40).size(60, 30)
                        .timeScale(0).onClick { $0.hits.append("frozen") })
            } else {
                root = root.child(el().key("exit").absolute(x: 140, y: 40).size(60, 30)
                    .onClick { $0.hits.append("exit") })
            }
            return root
        }
        paint(rt, native)
        rt.update { s, _ in s.shown = true }
        paint(rt, native)
        for y: Float in [15, 55] {
            for x: Float in [30, 100, 170] {
                click(rt, native, Vec2(x, y))
            }
        }
        #expect(rt.state.hits.isEmpty)
        paint(rt, native, 0.5)
        click(rt, native, Vec2(30, 55), at: 0.5)
        #expect(rt.state.hits == ["delay"])
    }

    @Test(arguments: [false, true])
    func hiddenGroupChildClipsToHoverScopeWithoutClippingNormalChild(_ native: Bool) {
        let rt = Runtime(state: Model(), viewport: Vec2(200, 80)) { s, _ in
            var row: El<Model> = col().key("row").absolute(x: 0, y: 0).size(100, 40).hoverGroup()
            if s.shown {
                row = row.child(el().key("overhang").absolute(x: 110, y: 0).size(40, 40)
                    .onClick { $0.hits.append("overhang") })
                    .child(el().key("reveal").absolute(x: 60, y: 0).size(80, 40).groupOpacity(0, 1)
                        .onClick { $0.hits.append("reveal") })
            }
            return col().sizeFull().child(row)
        }
        paint(rt, native)
        rt.update { s, _ in s.shown = true }
        paint(rt, native)
        click(rt, native, Vec2(105, 20))
        #expect(rt.state.hits.isEmpty)
        click(rt, native, Vec2(130, 20))
        #expect(rt.state.hits == ["overhang"])
        click(rt, native, Vec2(80, 20))
        #expect(rt.state.hits == ["overhang", "reveal"])
    }
}
