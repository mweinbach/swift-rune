import Testing
@testable import Rune

@Suite
@MainActor
struct TouchModalityTests {
    private struct Viewer {
        var visible = false
        var enters = 0
        var changes: [Bool] = []
        var taps: [Bool] = []
        var points: [Bool?] = []
        var doubles: [Bool] = []
        var moves: [Bool] = []
        var windowMoves = 0
        var holds = 0
    }

    private func viewer() -> Runtime<Viewer> {
        Runtime(state: Viewer(), viewport: Vec2(200, 200)) { _, _ in
            el().key("outer").size(200, 200)
                .onPointerMove { state, _, _ in state.windowMoves += 1 }
                .child(el().key("stage").size(200, 200)
                    .onHover { state, inside, _ in if inside { state.enters += 1 } }
                    .onHoverChange { state, inside, _ in state.changes.append(inside) }
                    .onPointerMoveLocal { (state: inout Viewer, event: PointerEvent, _: inout Tx) in
                        state.visible = true
                        state.moves.append(event.touch)
                    }
                    .onPress { state, tx in
                        state.visible.toggle()
                        state.taps.append(tx.touchTap())
                        state.points.append(tx.pressPoint()?.touch)
                    }
                    .onDoublePress { state, tx in state.doubles.append(tx.touchTap()) }
                    .onLongPress { state, event, _ in if event.touch { state.holds += 1 } })
        }
    }

    @Test(arguments: [true, false])
    func viewerSwapsControlsOnTapWithoutMouseMotion(native: Bool) {
        let rt = viewer()
        func draw(_ now: Double) {
            if native { _ = rt.renderFrame(at: now) } else { _ = rt.frame(at: now) }
        }
        draw(0)
        rt.touchDown(id: 1, at: Vec2(100, 100), time: 0)
        rt.touchUp(id: 1, at: Vec2(100, 100), time: 0.05)
        draw(0.06)
        #expect(rt.state.visible)
        rt.touchDown(id: 2, at: Vec2(100, 100), time: 0.4)
        draw(0.41)
        rt.touchMove(id: 2, at: Vec2(103, 102), time: 0.42)
        rt.touchUp(id: 2, at: Vec2(103, 102), time: 0.45)
        draw(0.46)
        #expect(!rt.state.visible)
        #expect(rt.state.taps == [true, true])
        #expect(rt.state.points == [true, true])
        #expect(rt.state.enters == 0)
        #expect(rt.state.changes.isEmpty)
        #expect(rt.state.moves.isEmpty)
        #expect(rt.state.windowMoves == 0)
        rt.pointerMove(to: Vec2(80, 80), at: 0.5)
        draw(0.51)
        #expect(rt.state.visible)
        #expect(rt.state.enters == 1)
        #expect(rt.state.changes == [true])
        #expect(rt.state.moves == [false])
        #expect(rt.state.windowMoves == 1)
    }

    @Test func mouseHoverEndsOnceOnTouchAndResumesOnRealMotion() {
        let rt = viewer()
        let p = Vec2(40, 40)
        _ = rt.frame(at: 0)
        rt.pointerMove(to: p, at: 0)
        _ = rt.frame(at: 0.05)
        rt.touchDown(id: 1, at: p, time: 0.10)
        rt.touchUp(id: 1, at: p, time: 0.15)
        rt.touchDown(id: 2, at: p, time: 0.20)
        rt.touchUp(id: 2, at: p, time: 0.25)
        _ = rt.frame(at: 0.26)
        #expect(rt.state.doubles == [true])
        #expect(rt.state.changes == [true, false])
        #expect(rt.state.moves == [false])
        #expect(rt.state.enters == 1)
        rt.pointerMove(to: p, at: 0.30)
        #expect(rt.state.moves == [false, false])
        #expect(rt.state.enters == 2)
        #expect(rt.state.changes == [true, false, true])
    }

    @Test func cancelledAndHeldContactsNeverAcquireHover() {
        let rt = viewer()
        let p = Vec2(40, 40)
        _ = rt.frame(at: 0)
        rt.touchDown(id: 1, at: p, time: 0)
        rt.touchCancel(id: 1, at: p, time: 0.02)
        _ = rt.frame(at: 0.03)
        rt.touchDown(id: 2, at: p, time: 0.04)
        _ = rt.frame(at: 1.2)
        rt.touchUp(id: 2, at: p, time: 1.3)
        _ = rt.frame(at: 1.4)
        #expect(rt.state.holds == 1)
        #expect(rt.state.taps.isEmpty)
        #expect(rt.state.changes.isEmpty)
        #expect(rt.state.enters == 0)
        #expect(rt.state.moves.isEmpty)
        #expect(rt.state.windowMoves == 0)
    }
}
