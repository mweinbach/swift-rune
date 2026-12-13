import Foundation
import Testing
@testable import Rune

@Suite("Playground animation time")
struct PlaygroundTimeTests {
    private struct Sample {
        let clock: Double
        let txClock: Double
        let scaled: Double
    }
    private struct Probe {
        var samples: [Sample] = []
        var presses = 0
    }
    private let dt = 1.0 / 60.0

    private func open(scale: Float = 1, claimPeriod: Bool = false) throws -> Runtime<Int> {
        var story = Story<Probe>(path: "Motion/PollClock", { Probe() }) { _, cx in
            cx.timeScale(scale)
            return text("poll").key("poll-clock")
        }.poll { state, clock, play in
            state.samples.append(Sample(clock: clock, txClock: play.tx.clock, scaled: play.tx.t()))
            play.wakeAfter(0)
            return false
        }
        if claimPeriod { story = story.trigger(".", "Claim") { state, _ in state.presses += 1 } }
        let host = PlaygroundHost<Int>().enabled(true)
            .sizes([("Desktop Wide", Vec2(1280, 800))])
            .story(story)
            .story(Story<Probe>(path: "Other", { Probe() }) { _, _ in text("other") })
        let app = App<Int>("stage time", size: Vec2(840, 550), init: { 0 }, view: { _, _ in el() }).playground(host)
        let runtime = app.headlessRuntime(size: Vec2(840, 550), env: Env(systemDark: false, scale: 1))
        try runtime.openPlayground(at: "PollClock")
        _ = runtime.frame(at: 0)
        return runtime
    }

    private func send(_ request: PlaygroundRequest, to runtime: Runtime<Int>) {
        runtime.playgroundLive?.enqueue(request)
        runtime.applyPlaygroundIfNeeded(at: runtime.currentTime)
        _ = runtime.frame(at: runtime.currentTime)
    }

    private func advance(_ rt: Runtime<Int>) throws -> Sample {
        _ = rt.frame(at: rt.currentTime + dt)
        return try #require(rt.playgroundState(as: Probe.self)?.samples.last)
    }

    @Test func presetsAreIndependentOfAuthoredScaleAndQueuedStepsAreConsumedOnce() {
        var time = PlaygroundStageTime()
        time.setScale(2)
        time.setStoryScale(0.5)
        #expect(time.composedScale == 0.125)
        time.setScale(Int.max)
        #expect(time.label == "¼×")
        time.step()
        #expect(time.takeStep(open: true) == 0)
        time.setPaused(true)
        time.step()
        time.step()
        #expect(time.composedScale == 0)
        #expect(time.takeStep(open: true) == dt * 0.25)
        #expect(time.takeStep(open: true) == 0)
        time.step()
        #expect(time.takeStep(open: false) == 0)
        #expect(time.pendingSteps == 0)
        time.reset()
        #expect(time.isDefault && time.composedScale == 0.5)
    }

    @Test func txSamplesScaledStageTimeWhileItsWallClockContinues() throws {
        #expect(Tx().t() == 0)
        let runtime = try open()
        _ = try advance(runtime)
        let a = try advance(runtime)
        let b = try advance(runtime)
        #expect(a.clock == a.txClock && b.clock == b.txClock)
        #expect(abs((b.txClock - a.txClock) - dt) < 1e-9)
        #expect(abs((b.scaled - a.scaled) - dt) < 1e-9)

        send(.timeScale(2), to: runtime)
        let slowA = try advance(runtime)
        let slowB = try advance(runtime)
        #expect(abs((slowB.txClock - slowA.txClock) - dt) < 1e-9)
        #expect(abs((slowB.scaled - slowA.scaled) - dt * 0.25) < 1e-9)
        send(.paused(true), to: runtime)
        let hold = try advance(runtime)
        _ = try advance(runtime)
        let later = try advance(runtime)
        #expect(later.txClock > hold.txClock + dt)
        #expect(later.scaled == hold.scaled)

        _ = runtime.keyDown(.init(key: .text(".")), at: runtime.currentTime)
        #expect(runtime.nextWakeDeadline == runtime.currentTime)
        _ = runtime.frame(at: runtime.currentTime)
        let stepped = try advance(runtime)
        #expect(abs((stepped.scaled - hold.scaled) - dt * 0.25) < 1e-9)
        let after = try advance(runtime)
        #expect(after.scaled == stepped.scaled)
    }

    @Test func storyOverrideDoesNotCompoundAndRestoresOnSwitch() throws {
        let runtime = try open(scale: 0.5)
        send(.timeScale(2), to: runtime)
        for _ in 0..<4 {
            runtime.update { _, tx in tx.commit() }
            _ = try advance(runtime)
            #expect(runtime.timeScale == 0.125)
        }
        try runtime.openPlayground(at: "Other")
        #expect(runtime.timeScale == 0.25)
        runtime.closePlayground()
        #expect(runtime.timeScale == 1)
    }

    @Test func claimedPeriodWinsAndControlsFitBesidePresets() throws {
        let runtime = try open(claimPeriod: true)
        send(.size(1), to: runtime)
        send(.paused(true), to: runtime)
        let before = try advance(runtime)
        _ = runtime.keyDown(.init(key: .text(".")), at: runtime.currentTime)
        let after = try advance(runtime)
        #expect(before.scaled == after.scaled)
        #expect(runtime.playgroundState(as: Probe.self)?.presses == 1)
        for key in ["playground-time-pause", "playground-time-step", "playground-time-scale",
                    "playground-reduce-motion", "playground-theme"] {
            let rect = try #require(runtime.element(byKey: key)?.rect)
            #expect(rect[2] >= PlaygroundConst.control - 0.5)
            #expect(rect[0] + rect[2] <= PlaygroundConst.sidebar + 0.5)
        }
    }
}
