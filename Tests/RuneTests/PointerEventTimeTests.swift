import Foundation
import Testing
@testable import Rune

@Suite
@MainActor
struct PointerEventTimeTests {
    private struct Events {
        var drags: [Drag] = []
        var moves: [PointerPress] = []
        var wheels: [WheelEvent] = []
    }

    private func pad() -> Runtime<Events> {
        let rt = Runtime(state: Events(), viewport: Vec2(300, 300), pixelScale: 1) { _, _ in
            el().size(300, 300).touchDragsAtOnce()
                .onDrag { state, drag, _ in state.drags.append(drag) }
                .onPointerMove { state, point, _ in state.moves.append(point) }
        }
        _ = rt.frame(at: 0)
        return rt
    }

    @Test func multipleSamplesBetweenFramesPreserveTouchEpoch() {
        let rt = pad()
        let p = Vec2(100, 100)
        rt.touchDown(id: 1, at: p, time: 0.000)
        rt.touchMove(id: 1, at: Vec2(140, 100), time: 0.016)
        rt.touchMove(id: 1, at: Vec2(220, 100), time: 0.032)
        rt.touchUp(id: 1, at: Vec2(220, 100), time: 0.040)
        _ = rt.frame(at: 1 / 60)
        #expect(rt.state.drags.map(\.phase) == [.down, .move, .move, .up])
        #expect(rt.state.drags.map(\.time) == [0, 0.016, 0.032, 0.040])
        let base = 12345.67
        rt.touchDown(id: 2, at: p, time: base)
        rt.touchMove(id: 2, at: Vec2(140, 100), time: base + 0.012)
        rt.touchCancel(id: 2, at: Vec2(140, 100), time: base + 0.025)
        #expect(rt.state.drags.suffix(3).map(\.time) == [base, base + 0.012, base + 0.025])
        #expect(rt.state.drags.last?.isCancelled == true)
        #expect(rt.state.drags.allSatisfy { $0.touch })
        #expect(rt.state.moves.isEmpty)
    }

    @Test func changedLiftPositionEmitsOneFinalMove() {
        let rt = pad()
        rt.touchDown(id: 1, at: Vec2(100, 100), time: 5)
        rt.touchMove(id: 1, at: Vec2(140, 100), time: 5.010)
        rt.touchUp(id: 1, at: Vec2(180, 100), time: 5.025)
        #expect(rt.state.drags.map(\.phase) == [.down, .move, .move, .up])
        #expect(rt.state.drags.map(\.time) == [5, 5.010, 5.025, 5.025])
        #expect(rt.state.drags.map(\.window.x) == [100, 140, 180, 180])
    }

    @Test func mouseSamplesRespectLiveArrivalScopesAndVirtualClock() {
        let rt = pad()
        rt.pointerDown(at: Vec2(10, 10), at: 0)
        rt.pointerMove(to: Vec2(40, 10), at: 0.016)
        rt.pointerUp(at: Vec2(40, 10), at: 0.040)
        #expect(rt.state.drags.map(\.time) == [0, 0.016, 0.040])
        rt.wallStart = 100
        InputTime.withArrival(100.125) { rt.pointerDown(at: Vec2(10, 10), at: 1) }
        InputTime.withArrival(100.25) { rt.pointerMove(to: Vec2(40, 10), at: 1) }
        InputTime.withArrival(100.5) { rt.pointerUp(at: Vec2(40, 10), at: 1) }
        #expect(rt.state.drags.suffix(3).map(\.time) == [0.125, 0.25, 0.5])
        #expect(!rt.state.drags.contains { $0.touch })
    }

    @Test func slopClaimsKeepTheOriginalDownClockAndKind() {
        let rt = Runtime(state: Events(), viewport: Vec2(300, 300)) { _, _ in
            col().size(300, 300).claimsDragAxis(true)
                .onDrag { state, drag, _ in state.drags.append(drag) }
                .onEdgeDrag(.left, width: 20) { state, drag, _ in state.drags.append(drag) }
                .child(el().size(300, 300).onPress { _ in })
        }
        _ = rt.frame(at: 0)
        rt.touchDown(id: 1, at: Vec2(5, 50), time: 50)
        rt.touchMove(id: 1, at: Vec2(8, 50), time: 50.100)
        rt.touchMove(id: 1, at: Vec2(40, 50), time: 50.116)
        rt.touchUp(id: 1, at: Vec2(40, 50), time: 50.132)
        #expect(rt.state.drags.map(\.time) == [50, 50.116, 50.132])
        #expect(rt.state.drags.allSatisfy { $0.touch && $0.edge == .left })
        rt.touchDown(id: 2, at: Vec2(100, 50), time: 80)
        rt.touchMove(id: 2, at: Vec2(124, 50), time: 80.050)
        rt.touchUp(id: 2, at: Vec2(124, 50), time: 80.075)
        #expect(rt.state.drags.suffix(3).map(\.time) == [80, 80.050, 80.075])
        #expect(rt.state.drags.suffix(3).allSatisfy { $0.touch && $0.edge == nil })
    }

    @Test func wheelClockPreservesExplicitTimeAndTouchPhases() {
        let rt = Runtime(state: Events(), viewport: Vec2(300, 300)) { _, _ in
            el().size(300, 300).onWheel { state, wheel, _ in
                state.wheels.append(wheel)
                return true
            }
        }
        _ = rt.frame(at: 1)
        for stamp: Double? in [0, 1.008, 1.016, nil, .nan, .infinity] {
            rt.wheelEvent(WheelEvent(dx: 0, dy: -10, x: 50, y: 50, time: stamp), now: 1)
        }
        #expect(rt.state.wheels.compactMap(\.time) == [0, 1.008, 1.016, 1, 1, 1])
        rt.touchDown(id: 1, at: Vec2(110, 150), time: 20)
        rt.touchDown(id: 2, at: Vec2(190, 150), time: 20.01)
        rt.touchMove(id: 1, at: Vec2(130, 150), time: 20.04)
        rt.touchMove(id: 2, at: Vec2(210, 150), time: 20.05)
        rt.touchUp(id: 2, at: Vec2(210, 150), time: 20.06)
        rt.touchUp(id: 1, at: Vec2(130, 150), time: 20.07)
        let samples = rt.state.wheels.filter(\.touch)
        #expect(samples.first?.phase == .began)
        #expect(samples.first?.time == 20.04)
        #expect(samples.contains { $0.phase == .changed && $0.time == 20.05 })
        #expect(samples.last?.phase == .ended)
        #expect(samples.last?.time == 20.06)
    }

    @Test func invalidStampsFallBackToTheRuntimeClockAndEscapeExtrapolates() {
        let rt = pad()
        _ = rt.frame(at: 10)
        rt.touchDown(id: 1, at: Vec2(100, 100), time: .nan)
        rt.touchMove(id: 1, at: Vec2(140, 100), time: .infinity)
        rt.touchCancel(id: 1, at: Vec2(140, 100), time: .nan)
        #expect(rt.state.drags.map(\.time) == [10, 10, 10])
        rt.touchDown(id: 2, at: Vec2(100, 100), time: 10_000)
        rt.touchMove(id: 2, at: Vec2(140, 100), time: 10_000.012)
        _ = rt.frame(at: 10.5)
        #expect(rt.escapeDrag(at: 10.5))
        #expect(rt.state.drags.last?.time == 10_000.512)
        #expect(rt.state.drags.last?.isCancelled == true)
        #expect(rt.state.drags.last?.isEscaped == true)
        #expect(rt.state.drags.last?.touch == true)
    }
}
