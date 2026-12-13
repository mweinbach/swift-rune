import Rune
import RuneKit
import Testing

@MainActor
struct ToastCountdownClockTests {
    private struct Model {
        var timer: ToastTimer = .running(due: 4)
        var now: Double = 0
    }

    private func runtime(_ model: Model, view: @escaping () -> Void = {}) -> Runtime<Model> {
        let kit = Kit.neutral(dark: true)
        return Runtime(state: model, viewport: Vec2(600, 400)) { state, _ in
            view()
            let card = Toast<Model>("saved", "Saved").width(200)
                .countdown(state.timer, totalSecs: 4, now: state.now).build(kit)
            return col().wFull().hFull().child(ToastRegion<Model>().toast(card).build(kit))
        }
    }

    private func width(_ rt: Runtime<Model>) throws -> Float {
        try #require(rt.elements().first { $0.key == "progress-fill" && !$0.exiting }).visible[2]
    }

    @Test func countdownNeedsNoIntermediateViewBuilds() throws {
        var builds = 0
        let rt = runtime(Model()) { builds += 1 }
        _ = rt.frameStep(dt: 0)
        #expect(abs(try width(rt) - 200) < 0.5)
        for _ in 0..<128 { _ = rt.frameStep(dt: 1 / 64) }
        #expect(abs(try width(rt) - 100) < 1)
        #expect(builds == 1)
        for _ in 0..<128 { _ = rt.frameStep(dt: 1 / 64) }
        #expect(try width(rt) < 0.5)
        #expect(builds == 1)
        #expect(!rt.isAnimating)
    }

    @Test func clockGapConsumesTheDelayThenCountsDown() throws {
        let rt = runtime(Model(timer: .running(due: 6)))
        _ = rt.frameStep(dt: 0)
        _ = rt.frameAfterGap(1)
        #expect(abs(try width(rt) - 200) < 0.5)
        _ = rt.frameAfterGap(3)
        #expect(abs(try width(rt) - 100) < 1)
        _ = rt.frameAfterGap(3)
        #expect(try width(rt) < 0.5)
    }

    @Test func pauseDoesNotUseWallTimeAndAnotherDeadlineRestarts() throws {
        let rt = runtime(Model())
        _ = rt.frameStep(dt: 0)
        _ = rt.frameAfterGap(1)
        rt.update(at: 1) { state, _ in state.timer = .paused(left: 3) }
        _ = rt.frameStep(dt: 0)
        _ = rt.frameAfterGap(8)
        #expect(abs(try width(rt) - 150) < 0.5)
        rt.update(at: 9) { state, _ in state.timer = .running(due: 12); state.now = 9 }
        _ = rt.frameStep(dt: 0)
        _ = rt.frameAfterGap(1)
        #expect(abs(try width(rt) - 100) < 1)
        rt.update(at: 10) { state, _ in state.timer = .running(due: 13); state.now = 10 }
        _ = rt.frameStep(dt: 0)
        #expect(abs(try width(rt) - 150) < 0.5)
    }
}
