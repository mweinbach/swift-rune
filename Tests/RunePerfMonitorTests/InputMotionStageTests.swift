import Testing
import Rune
import let RunePerf.latencyWindow
@testable import RunePerfMonitor

@Suite struct InputMotionStageTests {
    @Test func rollingTotalsEvictAndClearTheLastStageLanes() throws {
        var window = StatsWindow()
        var times = StageTimes()
        times.addStage(.input, duration: .microseconds(100))
        times.addStage(.motion, duration: .microseconds(300))
        times[nanos: exportStageCount - 1] = 10_000
        window.push(stages: times, cache: nil, inputToFrame: nil, uiAllocBytes: nil, breached: true)
        let first = try #require(window.meanStages)
        #expect(first.get(.input) == .microseconds(100))
        #expect(first.get(.motion) == .microseconds(300))
        #expect(first.other == .microseconds(10))
        #expect(window.dominantBreachStage == .motion)
        for _ in 0..<latencyWindow {
            window.push(stages: .init(), cache: nil, inputToFrame: nil, uiAllocBytes: nil, breached: false)
        }
        let empty = try #require(window.meanStages)
        #expect(empty.get(.input) == .zero && empty.get(.motion) == .zero && empty.other == .zero)
        #expect(window.dominantBreachStage == nil)
        window.clear()
        #expect(window.meanStages == nil)
    }

    @Test func nestedTextChargesNeitherInputNorMotion() throws {
        #expect(exportStageCount == 21)
        #expect(Array(stageNames.suffix(4)) == ["input", "motion", "a11y", "other"])
        #expect(defaultStageGroup(.input) == .host && defaultStageGroup(.motion) == .host)
        var reducer = AttemptReducer()
        let events: [(Double, FrameStage, StageBoundary)] = [
            (0, .redraw, .begin), (100, .runtime, .begin),
            (200, .input, .begin), (400, .text, .begin),
            (1000, .text, .end), (1500, .input, .end),
            (2000, .motion, .begin), (2100, .text, .begin),
            (2600, .text, .end), (3000, .paint, .begin),
            (4000, .paint, .end), (4500, .motion, .end),
            (4900, .runtime, .end), (5000, .redraw, .end)
        ]
        for (us, stage, boundary) in events {
            reducer.onStage(FrameStageEvent(at: us / 1_000_000, stage: stage, boundary: boundary, seq: 7))
        }
        let (times, _) = reducer.takeForEncoded(7)
        let t = try #require(times)
        #expect(t.get(.redraw) == .microseconds(200))
        #expect(t.get(.runtime) == .microseconds(1000))
        #expect(t.get(.input) == .microseconds(700))
        #expect(t.get(.motion) == .microseconds(1000))
        #expect(t.get(.text) == .microseconds(1100))
        #expect(t.get(.paint) == .microseconds(1000))
        #expect(t.group(.host) == .microseconds(2900))
        #expect(t.other == .zero)
    }
}
