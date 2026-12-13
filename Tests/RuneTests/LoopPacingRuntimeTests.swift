// crates/rune/src/runtime/tests/loop_sleep.rs
import Testing
import RuneMotion
@testable import Rune

@MainActor
@Suite("Loop deadlines, rotation cadence and host idle")
struct LoopPacingRuntimeTests {
    private struct Clock {
        var fps: Float = 24
        var delay: Double = 0
        var y: Float = 0
        var opacity: Float = 1
        var reduced = false
        var window: Float = 1
        var node: Float = 1
    }

    private func spinner(_ clock: Clock = Clock()) -> Runtime<Clock> {
        let source = SVGIcon(viewBox: 16, paths: ["M8 2A6 6 0 0 1 13.258 10.89"], strokeWidth: 2)
        return Runtime(state: clock, viewport: Vec2(100, 100)) { state, cx in
            cx.timeScale(state.window)
            cx.reducedMotion(state.reduced)
            var loop = LoopSpec.rotation(period: 1).fps(state.fps)
            loop.delay = state.delay
            return col().size(100, 100).clipSoft(0)
                .child(icon(source, size: 16).key("spinner").absolute(x: 0, y: state.y)
                    .color(.white).opacity(state.opacity).timeScale(state.node).looping(loop))
        }
    }

    private func angle(_ frame: RenderFrame) throws -> Float {
        try #require(frame.instances.first { $0.params.y == KIND_GLYPH }).params.x
    }

    @Test("Display-rate rotation and paced rotation request different host work")
    func rotationCadence() throws {
        let continuous = spinner(Clock(fps: Cycle.DISPLAY_RATE))
        _ = continuous.renderFrame(at: 0)
        #expect(continuous.isAnimating)
        #expect(continuous.wakeDeadline() == nil)
        #expect(continuous.cyclePaint.interval == nil)
        let rt = spinner()
        let first = rt.renderFrame(at: 0)
        #expect(!rt.isAnimating)
        let interval = 1.0 / 24.0
        let wake = try #require(rt.wakeDeadline())
        #expect(abs(wake - interval) < 1e-9)
        #expect(abs((rt.cyclePaint.interval ?? 0) - interval) < 1e-7)
        #expect(!WindowPacingConstants.timerWantsFrame(wakeDue: wake, nextFrame: 1.0 / 120.0))
        var last = try angle(first)
        #expect(last == 0)
        let commits = rt.stats.commits
        for i in 1...24 {
            let due = try #require(rt.wakeDeadline())
            #expect(abs(due - Double(i) * interval) < 1e-9)
            let turn = try angle(rt.renderFrame(at: due))
            #expect(!rt.isAnimating)
            let error = abs(turn - Float(due.truncatingRemainder(dividingBy: 1)) * 2 * Float.pi)
            #expect(min(error, abs(error - 2 * Float.pi)) < 1e-3, "frame \(i), t=\(due), angle=\(turn)")
            #expect(last != turn)
            last = turn
        }
        #expect((rt.wakeDeadline() ?? 0) > 1)
        #expect(rt.stats.commits == commits)
        rt.setLiveVisible(false)
        #expect(rt.wakeDeadline() == nil)
        _ = rt.renderFrame(at: 1.01)
        #expect(!rt.isAnimating && rt.wakeDeadline() == nil)
    }

    @Test("The clock scales angular speed independently of the timer interval")
    func pacedRotationRates() throws {
        let delayed = spinner(Clock(delay: 0.5))
        _ = delayed.renderFrame(at: 0)
        #expect(!delayed.isAnimating && delayed.wakeDeadline() == 0.5)
        _ = delayed.renderFrame(at: 0.5)
        #expect(abs((delayed.wakeDeadline() ?? 0) - (0.5 + 1.0 / 24)) < 1e-9)
        for state in [Clock(window: 0.5), Clock(node: 0.5)] {
            let rt = spinner(state)
            _ = rt.renderFrame(at: 0)
            #expect(!rt.isAnimating)
            let due = try #require(rt.wakeDeadline())
            #expect(abs(due - 1.0 / 24) < 1e-9)
            let turn = try angle(rt.renderFrame(at: due))
            #expect(abs(turn - .pi / 24) < 0.0001)
        }
        for state in [Clock(reduced: true), Clock(y: 220), Clock(opacity: 0.003),
                      Clock(window: 0), Clock(node: 0)] {
            let rt = spinner(state)
            _ = rt.renderFrame(at: 0)
            #expect(!rt.isAnimating, "\(state)")
            #expect(rt.wakeDeadline() == nil, "\(state)")
        }
    }

    @Test(arguments: [false, true])
    func delayedOpacityUsesOneDeadline(native: Bool) throws {
        func delayed(_ opacity: Float, _ scale: Float) -> Runtime<Void> {
            Runtime(state: (), viewport: Vec2(100, 100)) { _, cx in
                cx.timeScale(scale)
                return el().sizeFull().opacity(opacity)
                    .child(el().key("fader").size(20, 20).bg(.white)
                        .looping(.opacity(period: 1, delay: 2, low: 0, high: 1)))
            }
        }
        func paint(_ rt: Runtime<Void>, _ time: Double) {
            if native { _ = rt.renderFrame(at: time) } else { _ = rt.frame(at: time) }
        }
        let rt = delayed(1, 1)
        paint(rt, 0)
        #expect(!rt.isAnimating && rt.wakeDeadline() == 2)
        let commits = rt.stats.commits
        paint(rt, 1)
        #expect(!rt.isAnimating && rt.wakeDeadline() == 2)
        paint(rt, 2)
        #expect(rt.isAnimating)
        #expect(rt.stats.commits == commits)
        #expect(rt.wakeDeadline() == nil)
        let half = delayed(1, 0.5)
        paint(half, 0)
        #expect(!half.isAnimating && half.wakeDeadline() == 4)
        half.setLiveVisible(false)
        #expect(half.wakeDeadline() == nil)
        paint(half, 0.01)
        #expect(half.wakeDeadline() == nil)
        for dormant in [delayed(0, 1), delayed(1, 0)] {
            paint(dormant, 0)
            #expect(!dormant.isAnimating && dormant.wakeDeadline() == nil)
        }
    }

    @Test("An input frame during host idle does not shift the future loop start")
    func idleHost() throws {
        let rt = Runtime(state: (), viewport: Vec2(100, 100)) { _, _ in
            el().sizeFull().child(el().size(20, 20).bg(.white)
                .looping(.opacity(period: 1, delay: 2, low: 0, high: 1)))
        }
        _ = rt.frame(at: 0)
        rt.wallStart = RuneExecutionContext.hostUptime - 1
        _ = rt.frame(at: 1.0 / 120)
        #expect(!rt.isAnimating)
        let due = try #require(rt.wakeDeadline())
        #expect(abs(due - 2) < 0.001)
        rt.wallStart = RuneExecutionContext.hostUptime - 2
        _ = rt.frame(at: 1.0 / 120)
        #expect(rt.isAnimating)
        #expect(rt.wakeDeadline() == nil)
    }

    @Test(arguments: [false, true])
    func steppedWallCycleRunsOnAPausedClock(native: Bool) {
        for (window, node) in [(Float(0), Float(1)), (Float(1), Float(0))] {
            let rt = Runtime(state: (), viewport: Vec2(100, 100)) { _, cx in
                cx.timeScale(window)
                return el().sizeFull().child(el().size(20, 20).timeScale(node)
                    .cycle(period: 1, phase: 0, stops: [(0, 0.2), (0.5, 1), (1, 0.2)], still: 0.5, fps: 30))
            }
            if native { _ = rt.renderFrame(at: 0) } else { _ = rt.frame(at: 0) }
            #expect(!rt.isAnimating)
            #expect(abs((rt.wakeDeadline() ?? 0) - 1.0 / 30) < 1e-6)
        }
    }
}
