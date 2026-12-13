import Testing
@testable import Rune
import RuneMotion

@Suite("Anchors mounted before their triggers")
struct AnchorOrderParityTests {
    private struct State {
        var option = 0
        var panel = 0
        var backdrop = 0
        var orphan = 0
    }

    private func runtime(_ tree: El<State>, width: Float = 600, height: Float = 400) -> Runtime<State> {
        Runtime(state: State(), viewport: Vec2(width, height), pixelScale: 1, systemDark: true) { _, _ in tree }
    }

    private func press(_ rt: Runtime<State>, _ point: Vec2, at time: Double) {
        rt.pointerDown(at: point, at: time)
        rt.pointerUp(at: point, at: time)
    }

    @Test(arguments: [false, true])
    func overlayHitsFirstEvenWhenPanelIsLater(_ native: Bool) {
        let option: El<State> = el().key("opt").size(120, 60).bg(.white).onClick { $0.option += 1 }
        let pop: El<State> = col().key("pop").size(120, 60).bg(.white)
            .anchored("trigger", side: .bottom, gap: 4).child(option)
        let panel: El<State> = col().key("panel").absolute(x: 80, y: 80).size(300, 220).bg(.black)
            .onClick { $0.panel += 1 }
            .child(el().key("trigger").absolute(x: 20, y: 20).size(100, 30))
        let rt = runtime(col().size(600, 400).children([pop, panel]))
        if native { _ = rt.renderFrame(at: 0) } else { _ = rt.frame(at: 0) }
        #expect(rt.element(byKey: "trigger")?.rect == [100, 100, 100, 30])
        #expect(rt.element(byKey: "pop")?.rect == [100, 134, 120, 60])
        #expect(rt.element(byKey: "opt")?.rect == [100, 134, 120, 60])
        press(rt, Vec2(160, 160), at: 0.01)
        _ = rt.frame(at: 0.02)
        #expect(rt.state.option == 1)
        #expect(rt.state.panel == 0)
    }

    @Test func chainedRootsResolveInDependencyOrder() throws {
        let outer: El<State> = col().key("outer").size(80, 30).bg(.white)
            .anchored("inner-anchor", side: .right, gap: 4)
        let inner: El<State> = col().key("inner").size(100, 40).bg(.black)
            .anchored("root-trigger", side: .bottom, gap: 4)
            .child(el().key("inner-anchor").size(100, 40))
        let trigger: El<State> = el().key("root-trigger").absolute(x: 50, y: 50).size(100, 20).bg(.white)
        let rt = runtime(col().size(600, 400).children([outer, inner, trigger]))
        _ = rt.frame(at: 0)
        #expect(rt.element(byKey: "inner")?.rect == [50, 74, 100, 40])
        #expect(rt.element(byKey: "outer")?.rect == [154, 74, 80, 30])
        let keys = rt.paintOrderPaths.compactMap { path in rt.nodeByPath[path].flatMap { rt.flatNodes[$0].key } }
        let first = try #require(keys.firstIndex(of: "root-trigger"))
        let second = try #require(keys.firstIndex(of: "inner"))
        let third = try #require(keys.firstIndex(of: "outer"))
        #expect(first < second && second < third)
    }

    @Test func unresolvedAndCyclicAnchorsAreInert() {
        func anchored(_ name: String, to trigger: String) -> El<State> {
            col().key(name).size(80, 30).bg(.white)
                .anchored(trigger, side: .bottom, gap: 4)
                .onClick { $0.orphan += 1 }
        }
        let tree = col().size(600, 400).children([
            anchored("missing", to: "absent"),
            anchored("wrapper", to: "inside").child(el().key("inside").size(20, 20)),
            anchored("a", to: "b"), anchored("b", to: "a")
        ])
        let rt = runtime(tree)
        _ = rt.frame(at: 0)
        for key in ["missing", "wrapper", "inside", "a", "b"] {
            #expect(rt.element(byKey: key)?.rect == [0, 0, 0, 0])
        }
        press(rt, Vec2(10, 10), at: 0.01)
        _ = rt.frame(at: 0.02)
        #expect(rt.state.orphan == 0)
    }

    @Test(arguments: [false, true])
    func backdropCoversZoomedTriggerBelowSurface(_ native: Bool) {
        let orphan: El<State> = el().key("orphan").wFull().hFull().anchoredBackdrop("absent")
            .onClick { $0.orphan += 1 }
        let backdrop: El<State> = el().key("backdrop").wFull().hFull().anchoredBackdrop("trigger")
            .onClick { $0.backdrop += 1 }
        let surface: El<State> = col().key("surface").size(80, 30)
            .anchored("trigger", side: .bottom, gap: 4)
            .onClick { $0.option += 1 }
        let page: El<State> = col().key("page").absolute(x: 40, y: 40).size(160, 100).scale(1.5).origin(0, 0)
            .child(el().key("trigger").absolute(x: 10, y: 10).size(40, 20).onClick { $0.panel += 1 })
        let rt = runtime(col().size(600, 400).children([orphan, backdrop, surface, page]))
        if native { _ = rt.renderFrame(at: 0) } else { _ = rt.frame(at: 0) }
        #expect(rt.element(byKey: "orphan")?.rect == [0, 0, 0, 0])
        #expect(rt.element(byKey: "backdrop")?.rect == [0, 0, 600, 400])
        #expect(rt.element(byKey: "trigger")?.rect == [55, 55, 60, 30])
        #expect(rt.element(byKey: "surface")?.rect == [55, 91, 120, 45])
        press(rt, Vec2(65, 101), at: 0.01)
        if native { _ = rt.renderFrame(at: 0.02) } else { _ = rt.frame(at: 0.02) }
        press(rt, Vec2(65, 65), at: 0.03)
        _ = rt.frame(at: 0.04)
        #expect(rt.state.option == 1)
        #expect(rt.state.backdrop == 1)
        #expect(rt.state.panel == 0)
        #expect(rt.state.orphan == 0)
    }

    @Test func forwardFitUsesLargerRoomAbove() throws {
        let rows: El<State> = col().key("rows").children((0..<40).map { el().key("row" + String($0)).size(100, 20) })
        let list = col().key("scroll").shrink().minH(0).scroll(ScrollSpec(stickBottom: false)).child(rows)
        let menu = col().key("menu").w(100).child(list).anchoredFit("target", side: .bottom, gap: 4)
        let tree = col().size(400, 300).child(menu)
            .child(el().key("target").absolute(x: 20, y: 200).size(100, 30))
        let rt = runtime(tree, width: 400, height: 300)
        _ = rt.frame(at: 0)
        let rect = try #require(rt.element(byKey: "menu")?.rect)
        #expect(rect[3] == 187)
        #expect(rect[1] >= 8 && rect[1] + rect[3] <= 196)
    }
}
