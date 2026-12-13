import RuneMotion
import Testing
@testable import Rune

@Suite("Live pulse hold deadlines")
struct LivePulseDeadlineTests {
    private func draw(_ rt: Runtime<Bool>, at time: Double, native: Bool) {
        if native { _ = rt.renderFrame(at: time) }
        else { _ = rt.frame(at: time) }
    }

    @Test(arguments: [false, true], [Float(0.5), 1, 2])
    func settledHoldSleepsUntilTheScaledRelease(native: Bool, scale: Float) throws {
        let value = Live<Float>(0.2)
        let binding = value.smoothWith(Anim<Float>.instant).restWith(.linear(0.2))
        let rt = Runtime(state: true, viewport: Vec2(100, 60), pixelScale: 1) { _, cx in
            cx.timeScale(scale)
            return el().key("fade").sizeFull().bg(.white).liveOpacity(binding)
        }
        let wall = 1.0 / Double(scale)
        draw(rt, at: 0, native: native)
        value.pulse(active: 1, rest: 0.2, holdSeconds: 0.8)
        draw(rt, at: 0.1 * wall, native: native)
        let due = try #require(rt.wakeDeadline())
        let held = try #require(rt.element(byKey: "fade"))
        #expect(abs(due - 0.8 * wall) < 1e-6)
        #expect(abs(held.opacity - 1) < 1e-5)
        let settling = rt.isAnimating || rt.livePending
        #expect(!settling)
        #expect(rt.motionWakeDeadline() == due)
        #expect(rt.pollWakeDeadline() == nil)

        // A due release belongs to the renderer. A poll alone cannot
        // advance the opacity through its exit curve.
        let pollOnly = rt.restingWake(at: due)
        #expect(pollOnly == nil)
        draw(rt, at: due + 0.1 * wall, native: native)
        let fading = try #require(rt.element(byKey: "fade"))
        #expect(abs(fading.opacity - 0.6) < 0.02)
        let animating = rt.isAnimating
        #expect(animating)
        draw(rt, at: due + 0.3 * wall, native: native)
        let done = try #require(rt.element(byKey: "fade"))
        #expect(abs(done.opacity - 0.2) < 1e-5)
        let moving = rt.isAnimating || rt.livePending
        #expect(!moving)
        #expect(rt.wakeDeadline() == nil)
    }

    @Test func coveredOrPausedHoldsLeaveNoActiveFrameDeadline() throws {
        let value = Live<Float>(0.2)
        let binding = value.smoothWith(Anim<Float>.instant).restWith(.linear(0.2))
        let rt = Runtime(state: false, viewport: Vec2(100, 60), pixelScale: 1) { paused, cx in
            cx.timeScale(paused ? 0 : 1)
            return el().key("fade").sizeFull().bg(.white).liveOpacity(binding)
        }
        draw(rt, at: 0, native: true)
        value.pulse(active: 1, rest: 0.2, holdSeconds: 0.8)
        draw(rt, at: 0.1, native: true)
        let alarm = try #require(rt.wakeDeadline())
        rt.setLiveVisible(false, at: 0.1)
        #expect(rt.wakeDeadline() == nil)
        rt.setLiveVisible(true, at: 0.15)
        #expect(rt.wakeDeadline() == alarm)
        rt.update(at: 0.2) { paused, _ in paused = true }
        draw(rt, at: 0.2, native: true)
        #expect(rt.wakeDeadline() == nil)
        draw(rt, at: 10.2, native: true)
        let held = try #require(rt.element(byKey: "fade"))
        #expect(abs(held.opacity - 1) < 1e-5)
        rt.update(at: 10.2) { paused, _ in paused = false }
        draw(rt, at: 10.2, native: true)
        let resumed = try #require(rt.wakeDeadline())
        #expect(abs(resumed - alarm - 10) < 1e-6)
        draw(rt, at: resumed + 0.1, native: true)
        let fading = try #require(rt.element(byKey: "fade"))
        #expect(abs(fading.opacity - 0.6) < 0.02)
    }

    @Test(arguments: [false, true])
    func replacingTheBindingOrResettingAnimationsDropsTheOldAlarm(useTween: Bool) throws {
        let value = Live<Float>(0.2)
        let binding = value.smoothWith(Anim<Float>.instant).restWith(.linear(0.2))
        let tween = Tween<Float>.linear(from: 0.4, to: 0.7, duration: 0.1)
        let rt = Runtime(state: false, viewport: Vec2(100, 60), pixelScale: 1) { replaced, _ in
            el().key("fade").sizeFull().bg(.white).liveOpacity(replaced ? tween.binding : binding)
        }
        draw(rt, at: 0, native: true)
        value.pulse(active: 1, rest: 0.2, holdSeconds: 0.8)
        draw(rt, at: 0.1, native: true)
        let alarm = try #require(rt.wakeDeadline())
        #expect(abs(alarm - 0.8) < 1e-6)
        if useTween {
            rt.update(at: 0.2) { replacement, _ in replacement = true }
        } else {
            rt.hotReset(.animations, at: 0.2)
        }
        draw(rt, at: 0.2, native: true)
        draw(rt, at: 0.4, native: true)
        #expect(rt.wakeDeadline() == nil)
        draw(rt, at: 0.9, native: true)
        let shown = try #require(rt.element(byKey: "fade"))
        let expected: Float = useTween ? 0.7 : 0.2
        #expect(abs(shown.opacity - expected) < 1e-5)
        #expect(rt.wakeDeadline() == nil)
        let active = rt.livePending || rt.isAnimating
        #expect(!active)
    }

    @Test func anActiveEntranceStillAnimatesAndReplacementCancelsTheHold() throws {
        let value = Live<Float>(0.2)
        let binding = value.smoothWith(Anim<Float>(curve: .linear(0.2))).restWith(.linear(0.2))
        let rt = Runtime(state: true, viewport: Vec2(100, 60), pixelScale: 1) { _, _ in
            el().key("fade").sizeFull().bg(.white).liveOpacity(binding)
        }
        draw(rt, at: 0, native: true)
        value.pulse(active: 1, rest: 0.2, holdSeconds: 0.8)
        draw(rt, at: 0.1, native: true)
        let entering = rt.isAnimating
        #expect(entering)
        let first = try #require(rt.element(byKey: "fade"))
        #expect(abs(first.opacity - 0.6) < 0.02)
        draw(rt, at: 0.3, native: true)
        let resting = !rt.isAnimating
        #expect(resting)
        let due = try #require(rt.wakeDeadline())
        #expect(abs(due - 0.8) < 1e-6)
        rt.wakeAt(0.4)
        #expect(rt.wakeDeadline() == 0.4)
        draw(rt, at: 0.4, native: true)
        #expect(rt.wakeDeadline() == due)
        value.snap(0.35)
        draw(rt, at: 0.5, native: true)
        #expect(rt.wakeDeadline() == nil)
        draw(rt, at: 1.1, native: true)
        let last = try #require(rt.element(byKey: "fade"))
        #expect(abs(last.opacity - 0.35) < 1e-5)
    }
}
