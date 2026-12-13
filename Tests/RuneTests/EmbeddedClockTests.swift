// crates/rune/src/platform/embed_frame_tests.rs
import Testing
@testable import Rune

@Suite("Embedded frame cadence", .serialized)
struct EmbeddedClockTests {
    private struct State {
        var width: Float = 12
        var polls = 0
    }

    private final class Animated: Compositor {
        typealias State = EmbeddedClockTests.State
        var isAnimating: Bool { true }
        func render(frame: CompositorFrame<State>) { frame.drawUI() }
    }

    private func host() throws -> LayerHost<State> {
        var spec = AppSpec(size: Vec2(300, 40), state: State()) { state, _ in
            el().sizeFull().child(el().key("box").size(state.width, 8).animateLayout())
        }
        spec.poll = { state, _, _ in state.polls += 1; return false }
        let config = EmbedHostConfig(initialSize: spec.size)
        #if canImport(Metal) && canImport(QuartzCore)
        return try LayerHost(spec: spec, scale: 1, config: config)
        #else
        return LayerHost(spec: spec, scale: 1, config: config)
        #endif
    }

    @Test func compositorKeepsRealTimeAndAMissedDrawableDoesNotAdvanceTheClock() throws {
        let layer = try host().withCompositor(Animated())
        let clock = layer.frameTiming.clock
        let interval = 1.0 / 60
        #expect(layer.frame(at: 1).drew)
        let before = layer.runtime.state.polls
        let timedOut = layer.evaluateFrame(at: 1 + interval / 2, presenter: layer, forceRedraw: true) { _ in
            .missed(.timeout)
        }
        #expect(timedOut.animating && !timedOut.drew)
        #expect(clock.lastTarget == 1)
        #expect(layer.runtime.state.polls == before + 1)
        let drawn = layer.frame(at: 1 + interval)
        #expect(drawn.drew && drawn.animating)
        #expect(abs(clock.lastStep.total - interval) < 1e-9)
        #expect(clock.lastStep.dt == FrameClock.resumeStep)
    }

    @Test func hostRequiresAnExplicitMotionCauseForUnpromptedUpdates() throws {
        let layer = try host()
        #expect(layer.runtime.motionNeedsCause)
        _ = layer.frame(at: 0)
        layer.update { state, _ in state.width = 212 }
        _ = layer.frame(at: 1.0 / 60)
        #expect(layer.runtime.element(byKey: "box")?.rect[2] == 212)
        layer.update { state, tx in
            state.width = 12
            tx.animated()
            tx.motion(MotionTokens.SNAPPY)
        }
        _ = layer.frame(at: 2.0 / 60)
        let width = try #require(layer.runtime.element(byKey: "box")?.rect[2])
        #expect(width > 12 && width <= 212)
        #expect(layer.runtime.isAnimating)
    }

    @Test func freshMotionWaitsForLateSubmissionOnReferenceAndProductionPaths() throws {
        func sample(overrun: Double, render: Bool) throws -> Float {
            let layer = try host()
            let runtime = layer.runtime
            // Rust's clock test constructs Runtime::new directly. Unlike a
            // production host it starts springs for unprompted model updates.
            runtime.motionNeedsCause = false
            func draw(_ target: Double, late: Double = 0) {
                let result = layer.evaluateFrame(at: target, presenter: layer, forceRedraw: true,
                                                 submittedAt: target + late) { _ in
                    if render { _ = runtime.renderFrame(at: target) }
                    else { _ = runtime.frame(at: target) }
                    layer.frameTiming.didUpdate(runtime, at: target)
                    return .presented
                }
                #expect(result.drew)
            }
            let tick = 1.0 / 60.0
            draw(0)
            layer.update { state, tx in
                state.width = 212
                tx.closeWindow()
            }
            draw(tick, late: overrun)
            #expect(!runtime.closeWindowRequested)
            draw(2 * tick + 0.05)
            #expect(runtime.state.polls == 3)
            let element = try #require(runtime.element(byKey: "box"))
            return element.rect[2]
        }

        for render in [false, true] {
            let late = try sample(overrun: 0.05, render: render)
            let normal = try sample(overrun: 0, render: render)
            #expect(normal - late > 5)
        }
    }
}
