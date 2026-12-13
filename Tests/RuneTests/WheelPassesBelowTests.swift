import Testing
@testable import Rune

@Suite("Overlay wheel routing")
struct WheelPassesBelowTests {
    private struct State {
        var passes = false
        var modal = false
        var below = [String]()
        var overlay = [String]()
        var bgHover = [Bool]()
        var hudHover = [Bool]()
        var wheel: Float = 0
        var magnify: Float = 0
        var rotate: Float = 0
    }

    private func overlay(_ passes: Bool) -> Runtime<State> {
        let rt = Runtime(state: State(passes: passes), viewport: Vec2(240, 220)) { s, _ -> El<State> in
            let under: El<State> = el().key("under").size(600, 600)
                .onPress { $0.below.append("primary") }
                .onSecondaryPress { s, _, _ in s.below.append("secondary") }
                .onHoverChange { s, inside, _ in s.bgHover.append(inside) }
            let viewport: El<State> = col().key("viewport").absolute(x: 0, y: 0).size(200, 200)
                .scroll().scrollXY()
                .onButton { s, button, _ in
                    guard button == .back else { return false }
                    s.below.append("back")
                    return true
                }
                .onEdgeDrag(.left, width: 32) { s, _, _ in s.below.append("edge") }
                .child(under)
            let hud: El<State> = el().key("overlay").absolute(x: 0, y: 0).size(160, 120).hit()
                .onPress { $0.overlay.append("primary") }
                .onHoverChange { s, inside, _ in s.hudHover.append(inside) }
                .wheelPassesBelow(s.passes)
            return col().wFull().hFull().child(viewport).child(hud)
        }
        _ = rt.frame(at: 0)
        return rt
    }

    @Test func wheelOptInDoesNotExposePointerTargetsUnderOverlay() {
        let plain: El<Void> = el()
        #expect(!plain.hasAuthoredHandlers && !plain.passesWheelBelow)
        #expect(plain.wheelPassesBelow().passesWheelBelow)
        #expect(!plain.passesWheelBelow)

        for passes in [true, false] {
            let rt = overlay(passes)
            let p = Vec2(12, 40)
            rt.pointerMove(to: p, at: 0.01)
            _ = rt.frame(at: 0.02)
            #expect(rt.state.hudHover == [true])
            #expect(rt.state.bgHover.isEmpty)
            rt.pointerDown(at: p, at: 0.03)
            rt.pointerUp(at: p, at: 0.04)
            rt.secondaryDown(at: p, at: 0.05)
            rt.secondaryUp(at: p, at: 0.06)
            rt.buttonDown(at: p, button: .back, at: 0.07)
            rt.buttonUp(at: p, button: .back, at: 0.08)
            rt.buttonDown(at: p, button: .middle, at: 0.09)
            #expect(rt.slice2State.autoscroll.cursor == nil)
            rt.buttonUp(at: p, button: .middle, at: 0.10)
            #expect(rt.matchEdgeDrag(at: Vec2(8, 40), touchId: 1, mods: .none) == nil)
            _ = rt.frame(at: 0.11)
            #expect(rt.state.overlay == ["primary"])
            #expect(rt.state.below.isEmpty)
            rt.wheelXY(p.x, p.y, 0, -48, now: 0.12)
            _ = rt.frame(at: 0.13)
            #expect(rt.scrollOffset(forKey: "viewport") == (passes ? Vec2(0, 48) : .zero))
            rt.wheelXY(p.x, p.y, -32, 0, now: 0.14)
            _ = rt.frame(at: 0.15)
            #expect(rt.scrollOffset(forKey: "viewport") == (passes ? Vec2(32, 48) : .zero))
            rt.wheelEvent(WheelEvent(dy: -20).at(p.x, p.y), now: 0.16)
            _ = rt.frame(at: 0.17)
            #expect(rt.scrollOffset(forKey: "viewport") == (passes ? Vec2(32, 68) : .zero))
            #expect(rt.state.bgHover.isEmpty)
        }
    }

    @Test func stackedHitLayersStopAtFirstBlockerIncludingRaisedChildrenAndAnchors() {
        let rt = Runtime(state: State(), viewport: Vec2(260, 200)) { _, _ -> El<State> in
            let list: El<State> = col().key("list").absolute(x: 0, y: 0).size(260, 200).scroll()
                .child(el().size(260, 800).onPress { $0.below.append("under") })
            let backdrop: El<State> = el().key("backdrop").absolute(x: 0, y: 0).size(260, 200).hit().wheelPassesBelow()
            let hud: El<State> = row().key("hud").absolute(x: 0, y: 0).size(200, 80).raise().hit().bg(.white).wheelPassesBelow()
                .child(el().key("decor").size(40, 80).bg(.white))
                .child(el().key("pass").size(50, 80).onPress { $0.overlay.append("pass") }.wheelPassesBelow())
                .child(el().key("block").size(50, 80).onPress { $0.overlay.append("block") })
            let popover: El<State> = el().key("popover").size(80, 60).bg(.white)
                .anchored("anchor", side: .bottom).hit().onPress { $0.overlay.append("popover") }.wheelPassesBelow()
            return col().wFull().hFull().child(list).child(backdrop).child(hud)
                .child(el().key("anchor").absolute(x: 0, y: 100).size(10, 10)).child(popover)
                .child(el().key("menu").absolute(x: 160, y: 100).size(80, 80).hit())
        }
        _ = rt.frame(at: 0)
        var now = 0.0
        func move(_ x: Float, _ y: Float, _ amount: Float, expecting target: Float, press: Bool = false) {
            now += 0.04
            if press {
                rt.pointerDown(at: Vec2(x, y), at: now - 0.03)
                rt.pointerUp(at: Vec2(x, y), at: now - 0.02)
            }
            rt.wheelXY(x, y, 0, -amount, now: now - 0.01)
            _ = rt.frame(at: now)
            #expect(rt.scrollOffset(forKey: "list") == Vec2(0, target))
        }
        move(20, 40, 25, expecting: 25)
        move(60, 40, 25, expecting: 50, press: true)
        move(115, 40, 25, expecting: 50)
        move(30, 130, 30, expecting: 80, press: true)
        move(200, 140, 30, expecting: 80)
        #expect(rt.state.overlay == ["pass", "popover"])
        #expect(rt.state.below.isEmpty)
    }

    @Test func memoRefreshRetargetsWheelPinchAndRotation() {
        let rt = Runtime(state: State(), viewport: Vec2(200, 200)) { s, _ -> El<State> in
            let canvas: El<State> = el().key("canvas").absolute(x: 0, y: 0).size(200, 200)
                .onWheel { s, event, _ in s.wheel += event.dy; return true }
                .onMagnify { s, event, _ in s.magnify += event.delta; return true }
                .onRotate { s, event, _ in s.rotate += event.degrees; return true }
            let hud: El<State> = memo("overlay", deps: s.passes) {
                el().key("hud").absolute(x: 0, y: 0).size(120, 120).hit().wheelPassesBelow(s.passes)
            }
            return col().wFull().hFull().child(canvas).child(hud)
        }
        _ = rt.frame(at: 0)
        let p = Vec2(50, 50)
        #expect(!rt.hasMagnifyOrRotate(at: p))
        rt.update { s, _ in s.passes = true }
        _ = rt.frame(at: 0.05)
        #expect(rt.hasMagnifyOrRotate(at: p))
        rt.wheelEvent(WheelEvent(dy: -15).at(50, 50), now: 0.06)
        #expect(rt.magnifyEvent(MagnifyEvent(delta: 0.25).at(50, 50).phase(.began)))
        #expect(rt.magnifyEvent(MagnifyEvent().at(50, 50).phase(.ended)))
        #expect(rt.pinchWheel(dy: 100, at: p))
        #expect(rt.rotateEvent(RotateEvent(degrees: 12).at(50, 50).phase(.began)))
        #expect(rt.rotateEvent(RotateEvent().at(50, 50).phase(.ended)))
        _ = rt.frame(at: 0.09)
        #expect(rt.state.wheel == -15 && rt.state.magnify == 0.75 && rt.state.rotate == 12)
        rt.update { s, _ in s.passes = false }
        _ = rt.frame(at: 0.1)
        #expect(!rt.hasMagnifyOrRotate(at: p))
        #expect(!rt.pinchWheel(dy: 100, at: p))
        rt.wheelEvent(WheelEvent(dy: -30).at(50, 50), now: 0.2)
        _ = rt.frame(at: 0.3)
        #expect(rt.state.wheel == -15)
    }

    @Test func hoverAndWheelAreIndependentAndCannotCrossModal() {
        let rt = Runtime(state: State(), viewport: Vec2(240, 220)) { s, _ -> El<State> in
            let bg: El<State> = el().key("bg").size(200, 600).onPress { $0.below.append("bg") }
                .onHoverChange { s, inside, _ in s.bgHover.append(inside) }
            let scroller: El<State> = col().key("list").absolute(x: 0, y: 0).size(200, 200).scroll().child(bg)
            let hud: El<State> = el().key("hud").absolute(x: 0, y: 0).size(200, 200)
                .onPress { $0.overlay.append("hud") }.hoverPassesBelow().wheelPassesBelow()
            var root: El<State> = col().wFull().hFull().child(scroller).child(hud)
            if s.modal {
                let sheet: El<State> = col().key("dialog").absolute(x: 100, y: 20).size(100, 120).modal()
                    .child(col().key("inside").absolute(x: 0, y: 0).size(100, 120).scroll().child(el().size(100, 400)))
                    .child(el().key("inner").absolute(x: 0, y: 0).size(100, 60).hit().wheelPassesBelow())
                root = root.child(sheet)
            }
            return root
        }
        _ = rt.frame(at: 0)
        let p = Vec2(30, 30)
        rt.pointerMove(to: p, at: 0.01)
        rt.pointerDown(at: p, at: 0.02)
        rt.pointerUp(at: p, at: 0.03)
        rt.wheelXY(p.x, p.y, 0, -40, now: 0.04)
        _ = rt.frame(at: 0.05)
        #expect(rt.state.overlay == ["hud"] && rt.state.below.isEmpty)
        #expect(rt.state.bgHover == [true])
        #expect(rt.scrollOffset(forKey: "list").y == 40)
        rt.update { s, tx in s.modal = true; tx.instant() }
        _ = rt.frame(at: 0.2)
        rt.wheelXY(p.x, p.y, 0, -40, now: 0.21)
        _ = rt.frame(at: 0.22)
        #expect(rt.scrollOffset(forKey: "list").y == 40)
        rt.wheelXY(140, 40, 0, -35, now: 0.23)
        _ = rt.frame(at: 0.24)
        #expect(rt.scrollOffset(forKey: "inside").y == 35)
        #expect(rt.scrollOffset(forKey: "list").y == 40)
    }
}
