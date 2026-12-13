import Testing
@testable import Rune
import RuneMotion

@Suite("Wheel dismissal through a non-modal overlay")
struct WheelDismissParityTests {
    private struct State {
        var open = true
        var closes = true
        var presses = 0
        var deltas: [Float] = []
        var mods = Mods.none
    }

    private func runtime(_ initial: State = State()) -> Runtime<State> {
        let rt = Runtime<State>(state: initial, viewport: Vec2(400, 240), pixelScale: 1, systemDark: true) { state, _ in
            let canvas: El<State> = el().key("canvas").size(400, 240)
                .onWheel { s, event, _ in s.deltas.append(event.dy); return true }
            var panel = col().size(400, 240).child(canvas)
            if state.open {
                let scrim: El<State> = el().key("scrim").absolute(x: 0, y: 0).size(400, 240)
                    .wheelDismissBelow(true)
                    .onClick { s, tx in
                        s.presses += 1
                        s.mods = tx.mods
                        if s.closes { s.open = false }
                    }
                panel = panel.child(scrim)
            }
            return panel
        }
        _ = rt.frame(at: 0)
        return rt
    }

    @Test func wheelDismissesAndRoutesToNewlyUncoveredTarget() {
        let rt = runtime()
        let mods = Mods(alt: true)
        rt.wheel(WheelEvent(dx: 0, dy: -17, mods: mods), at: Vec2(110, 50), now: 0.1)
        _ = rt.frame(at: 0.12)
        #expect(rt.state.presses == 1)
        #expect(rt.state.mods == mods)
        #expect(!rt.state.open)
        #expect(rt.state.deltas == [-17])
    }

    @Test func momentumAndEmptyPhasesNeverDismiss() {
        let rt = runtime()
        let p = Vec2(110, 50)
        rt.wheel(WheelEvent(dx: 0, dy: 0, phase: .began), at: p, now: 0.01)
        rt.wheel(WheelEvent(dx: 0, dy: -17, momentum: true), at: p, now: 0.02)
        rt.wheel(WheelEvent(dx: 0, dy: 0, phase: .ended), at: p, now: 0.03)
        _ = rt.frame(at: 0.05)
        #expect(rt.state.open)
        #expect(rt.state.presses == 0)
        #expect(rt.state.deltas.isEmpty)
    }

    @Test func survivingOverlayDoesNotLeakDelta() {
        let rt = runtime(State(closes: false))
        rt.wheel(WheelEvent(dx: 0, dy: -5), at: Vec2(15, 15), now: 0.1)
        _ = rt.frame(at: 0.12)
        #expect(rt.state.presses == 1)
        #expect(rt.state.open)
        #expect(rt.state.deltas.isEmpty)
    }
}
