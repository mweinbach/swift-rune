// crates/rune/src/runtime/tests/live_size_frac.rs
import Testing
import RuneMotion
@testable import Rune

@MainActor
@Suite("Live fractions retained by exiting elements")
struct LiveFractionExitTests {
    private struct State {
        var visible = true
        var bound = true
        let width = Live<Float>(0.3)
        let height = Live<Float>(0.4)
    }

    private func make(smooth: Bool) -> Runtime<State> {
        Runtime(state: State(), viewport: Vec2(240, 180)) { model, _ in
            let root: El<State> = el().sizeFull()
            guard model.visible else { return root }
            let spring = Spring(duration: 0.2, bounce: 0)
            var bar: El<State> = el().key("bar").absolute(x: 10, y: 20).size(100, 100)
                .origin(0, 1).bg(.white).transition(.opacity)
                .transitionMotion(.instant, Anim(curve: .linear(0.3)))
            if model.bound {
                bar = bar.liveWFrac(smooth ? model.width.smooth(spring) : model.width.binding)
                    .liveHFrac(smooth ? model.height.smooth(spring) : model.height.binding)
            }
            return root.child(bar)
        }
    }

    @Test(arguments: [true, false])
    func retiringNodeKeepsThePresentedFractionButDropsTheSubscription(native: Bool) throws {
        let rt = make(smooth: false)
        rt.setPaintKeepStrict(true)
        func draw(_ t: Double) {
            if native { _ = rt.renderFrame(at: t) } else { _ = rt.frame(at: t) }
        }
        draw(0)
        let first = try #require(rt.element(byKey: "bar")).rect
        #expect(abs(first[2] - 30) < 0.01 && abs(first[3] - 40) < 0.01)
        rt.update { value, tx in value.visible = false; tx.animated() }
        draw(0)
        #expect(rt.element(byKey: "bar")?.rect == first)
        rt.state.width.set(0.95)
        rt.state.height.set(0.9)
        #expect(!rt.livePending)
        draw(0.05)
        #expect(rt.element(byKey: "bar")?.rect == first)
        draw(0.1)
        #expect(rt.element(byKey: "bar")?.rect == first)
        #expect(rt.paintKeepMismatches == 0)
        draw(0.4)
        #expect(rt.element(byKey: "bar") == nil)
        #expect(rt.liveStore.activeLen == 0)
    }

    @Test func springContinuesToItsOldTargetAndUnboundResurrectionUsesLayout() throws {
        let rt = make(smooth: true)
        func size(_ t: Double) throws -> SIMD2<Float> {
            _ = rt.renderFrame(at: t)
            let rect = try #require(rt.element(byKey: "bar")).rect
            return SIMD2(rect[2], rect[3])
        }
        _ = try size(0)
        rt.state.width.set(0.7)
        rt.state.height.set(0.7)
        let mid = try size(0.03)
        #expect(mid.x > 30 && mid.x < 70 && mid.y > 40 && mid.y < 70)
        rt.update { value, tx in value.visible = false; tx.animated() }
        #expect(try size(0.03) == mid)
        rt.state.width.set(0.05)
        rt.state.height.set(0.05)
        #expect(!rt.livePending)
        let later = try size(0.08)
        #expect(later.x > mid.x && later.y > mid.y)
        rt.update { value, _ in value.visible = true; value.bound = false }
        #expect(try size(0.08) == SIMD2(100, 100))
        #expect(try size(0.13) == SIMD2(100, 100))
    }
}
