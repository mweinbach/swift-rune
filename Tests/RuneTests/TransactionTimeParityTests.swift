import Testing
@testable import Rune
@testable import RuneMotion

@Suite("Scaled animation time in handlers and polls")
struct TransactionTimeParityTests {
    private struct Sample {
        let logical: Double
        let clock: Double
        let t: Double
    }

    private struct State {
        var samples: [Sample] = []
        var speed: Float = 0.5
    }

    @Test("Changing the view time scale changes animation time independently of logical time")
    func pollClock() throws {
        let tx = Tx()
        #expect(tx.t() == 0)
        let rt = Runtime<State>(state: State(), viewport: Vec2(200, 100), pixelScale: 1) { state, cx in
            cx.timeScale(state.speed)
            return el()
        }
        rt.poll = { state, time, tx in
            state.samples.append(Sample(logical: time, clock: tx.clock, t: tx.t()))
            tx.wakeAfter(0)
            return false
        }
        let dt = 1.0 / 60
        _ = rt.frame(at: 0)
        _ = rt.frame(at: dt)
        _ = rt.frame(at: 2 * dt)
        let samples = rt.state.samples
        try #require(samples.count >= 2)
        let previous = samples[samples.count - 2], next = samples[samples.count - 1]
        #expect(previous.clock == previous.logical)
        #expect(next.clock == next.logical)
        #expect(abs(next.clock - previous.clock - dt) < 1e-9)
        #expect(abs(next.t - previous.t - 0.5 * dt) < 1e-9)
        let animationTime = rt.t
        rt.update(at: 2 * dt) { state, tx in
            #expect(tx.t() == animationTime)
            state.speed = 0
        }
        _ = rt.frame(at: 2 * dt)
        _ = rt.frame(at: 3 * dt)
        _ = rt.frame(at: 4 * dt)
        let held = try #require(rt.state.samples.last)
        #expect(held.t == animationTime)
        #expect(held.clock == 4 * dt)
        rt.update(at: 4 * dt) { state, tx in
            #expect(tx.t() == animationTime)
            state.speed = 2
        }
        _ = rt.frame(at: 4 * dt)
        _ = rt.frame(at: 5 * dt)
        #expect(abs(rt.t - animationTime - 2 * dt) < 1e-9)
    }
}
