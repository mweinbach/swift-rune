import Rune
import RuneMotion
import Testing
@testable import RuneLab

@Suite("Lab stage gestures and frame readout")
struct LabInteractionTests {
    private func drag(_ state: inout LabState, _ phase: DragPhase, _ start: Vec2, by delta: Vec2 = .zero,
                      cancelled: Bool = false) {
        // Include a stage margin so cancellation exercises the window-to-canvas conversion.
        let point = Vec2(start.x + 10 + delta.x, start.y + 15 + delta.y)
        let input = Drag(window: point, local: point, delta: delta,
                         startLocal: Vec2(start.x + 10, start.y + 15),
                         size: Vec2(canvasWidth + 20, canvasHeight + 30),
                         phase: phase, isCancelled: cancelled)
        var tx = Tx()
        onStageDrag(&state, input, &tx)
    }

    @Test func returningToThePressPointDoesNotRepeatAnAction() {
        var state = LabState()
        state.scene = .pulses
        let origin = Vec2(5, 10)
        drag(&state, .down, origin)
        drag(&state, .move, origin, by: Vec2(10, 10))
        drag(&state, .move, origin)
        drag(&state, .up, origin)
        #expect(state.shots.live(at: 0, life: 3).count == 1)
    }

    @Test func shutterAndFlingUseTheSameTimedTrack() {
        var state = LabState()
        state.scene = .motion
        let start = Vec2(cardRest.x + 32, cardRest.y + 24)
        drag(&state, .down, start)
        for i in 1...5 {
            state.now = Double(i) * 0.01
            drag(&state, .move, start, by: Vec2(Float(2 * i), 0))
        }
        #expect(state.draggingCard)
        #expect(abs(state.cardVelocity.velocity().x - 200) < 0.1)
        #expect(abs(state.cardPosition(at: 0.04).x - cardRest.x - 8) < 0.01)
        drag(&state, .up, start, by: Vec2(10, 0))
        #expect(!state.draggingCard)
        let expected = Gesture.project(x: cardRest.x + 10, velocity: 200)
        #expect(abs(state.card.target.x - expected) < 0.1)
        #expect(abs(state.card.target.y - cardRest.y) < 0.1)
    }

    @Test func cancellationRestoresTheGrabbedValueAndClearsVelocity() {
        var state = LabState()
        state.scene = .motion
        let start = Vec2(cardRest.x + 13, cardRest.y + 7)
        drag(&state, .down, start)
        state.now = 0.01
        drag(&state, .move, start, by: Vec2(-400, 110))
        #expect(state.card.target.x < 0)
        drag(&state, .up, start, by: Vec2(-400, 110), cancelled: true)
        #expect(state.card.target == cardRest)
        #expect(state.cardVelocity.velocity() == .zero)
        #expect(!state.draggingCard)
        state.scene = .lamp
        drag(&state, .down, lampRest)
        drag(&state, .move, lampRest, by: Vec2(90, -20))
        #expect(state.lamp != lampRest)
        drag(&state, .up, lampRest, cancelled: true)
        #expect(state.lamp == lampRest)
    }

    @Test func readoutExcludesRebuildsAndSleepsWhenIdle() throws {
        var readout = LabReadout()
        var previous = LabPerf()
        func sample(_ t: Double, _ ms: Double, live: Bool, rebuilt: Bool = false) -> LabPerf? {
            let value = readout.frame(now: t, pointer: nil, animating: live, cpuMs: ms,
                                      rebuilt: rebuilt, draws: 3, previous: previous)
            if let value { previous = value }
            return value
        }
        #expect(sample(0, 400, live: false, rebuilt: true) == nil)
        let first = try #require(sample(0.1, 1, live: true))
        #expect(first.live && first.cpuMs == 1 && first.gpuMs == nil)
        readout.observe(.gpuTime(CompletedGpuTime(seq: 1, gpuUs: 2000)))
        #expect(sample(0.2, 12, live: true) == nil)
        readout.observe(.gpuTime(CompletedGpuTime(seq: 2, gpuUs: 3000)))
        let mean = try #require(sample(0.4, 4, live: true))
        #expect(mean.cpuMs == 8 && mean.gpuMs == 2.5 && mean.draws == 3)
        let stop = try #require(sample(0.41, 5, live: false))
        #expect(!stop.live && stop.gpuMs == 2.5)
        #expect(sample(2, 6, live: false) == nil)
    }
}
