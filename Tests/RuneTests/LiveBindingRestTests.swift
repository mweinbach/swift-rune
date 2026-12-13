import Testing
import RuneMotion
@testable import Rune

@Suite("Live settle thresholds and clock sampling")
struct LiveBindingRestTests {
    private let enter = Spring(duration: 0.3, bounce: 0)
    private let leave = Spring(duration: 0.2, bounce: 0)

    @Test func defaultsExplicitDirectionsAndOrder() {
        let value = Live<Float>(0)
        let base = value.smooth(enter)
        #expect(base.enter?.restWithin == nil && base.leave == nil)
        let single = base.restWithin(0.25)
        #expect(single.enter?.restWithin == 0.25 && single.leave == nil)
        let early = single.rest(leave)
        let late = base.rest(leave).restWithin(0.25)
        #expect(early == late)
        #expect(early.enter?.restWithin == 0.25 && early.leave?.restWithin == 0.25)
        let explicit = Anim<Float>(curve: .spring(leave)).restWithin(0.05)
        let overridden = single.restWith(explicit)
        #expect(overridden.enter?.restWithin == 0.25 && overridden.leave?.restWithin == 0.05)
        let enterOnly = value.smoothWith(explicit).rest(leave)
        #expect(enterOnly.enter?.restWithin == 0.05 && enterOnly.leave?.restWithin == nil)
        let last = overridden.restWithin(0.5)
        #expect(last.enter?.restWithin == 0.5 && last.leave?.restWithin == 0.5)
        for invalid: Float in [0, -0.0, -1, .nan, .infinity, -.infinity] {
            let cleared = last.restWithin(invalid)
            #expect(cleared.enter?.restWithin == nil && cleared.leave?.restWithin == nil)
            #expect(cleared.rest(leave).leave?.restWithin == nil)
        }
        for bare in [value.binding, Tween<Float>.linear(from: 0, to: 1, duration: 1).binding] {
            let binding = bare.restWithin(1)
            #expect(binding.enter == nil && binding.leave == nil)
        }
    }

    @Test func quietTargetRetainsPublicationKindVelocityAndPulse() {
        let value = Live<Float>(0)
        let wake = LiveWake {}
        let token = value.subscribe(wake)
        value.setWithVelocity(4, velocity: 23)
        let before = value.source.readSnapshot()
        #expect(wake.takeVisible())
        value.storeQuiet(7)
        let after = value.source.readSnapshot()
        #expect(after.seq == before.seq && after.lanes.l0 == 7)
        guard case .moving(let to, let velocity) = after.op else {
            Issue.record("Expected a moving update")
            return
        }
        #expect(to.l0 == 7 && velocity.l0 == 23)
        #expect(!wake.takeVisible())
        value.pulse(active: 8, rest: 3, holdSeconds: 2)
        #expect(wake.takeVisible())
        value.storeQuiet(4)
        guard case .pulse(let active, let rest, let seconds) = value.source.readSnapshot().op else {
            Issue.record("Expected a pulse")
            return
        }
        #expect(active.l0 == 8 && rest.l0 == 4 && seconds == 2)
        #expect(!wake.takeVisible() && token.isActive)
    }

    @Test func typedSourcesAndReplacementPreserveBindingOrder() {
        let opacity = Live<Float>(1)
        let top = Live<Color>(.white)
        let bottom = Tween<Color>.linear(from: .black, to: .white, duration: 1)
        let tween = Tween<Float>.linear(from: 0, to: 1, duration: 1)
        let view: El<Int> = el().liveOpacity(opacity).liveGradient(top, bottom)
            .liveRotateY(tween).liveOpacity(tween)
        let bindings = view.liveBindings
        #expect(bindings.map(\.target) == [.opacity, .gradientTop, .gradientBottom, .rotateY])
        #expect(bindings.first?.source === tween.live.source)
        #expect(bindings[1].source === top.source)
        #expect(bindings[2].source === bottom.live.source)
    }

    @Test func rangeTweenSamplesThroughTheFinalFrame() throws {
        let tween = Tween<Float>.linear(from: 12, to: 36, duration: 1)
        let rt = Runtime(state: 0, viewport: Vec2(100, 60)) { _, _ in
            el().key("meter").size(80, 20).rangeValue(Double(0), min: 2, max: 100).liveRangeValue(tween)
        }
        func value(_ time: Double) throws -> Double {
            _ = rt.frame(at: time)
            let current = try #require(rt.flatNodes.first { $0.key == "meter" }?.el.effectiveA11yRange)
            #expect(current.min == 2 && current.max == 100)
            return current.value
        }
        #expect(try value(0) == 12)
        let count = rt.commitCount
        let revision = rt.accessibilityLiveRevision
        #expect(try value(0.5) == 24)
        #expect(rt.accessibilityLiveRevision > revision)
        #expect(try value(1) == 36)
        #expect(rt.commitCount == count && !rt.livePending)
    }

    @Test func quietUpdatesLatchWithoutNewSequence() throws {
        let width = Live<Float>(50)
        let opacity = Live<Float>(1)
        let rt = Runtime(state: 0, viewport: Vec2(200, 100)) { _, _ in
            row().sizeFull().child(el().key("a").h(12).liveWidth(width).liveOpacity(opacity.binding))
        }
        _ = rt.frame(at: 0)
        let commits = rt.commitCount
        width.storeQuiet(125)
        #expect(!rt.livePending)
        // A sibling property triggers a latch. The width is new even
        // though its own revision has not changed.
        opacity.set(0.8)
        #expect(rt.livePending)
        _ = rt.frame(at: 0.02)
        #expect(rt.element(byKey: "a")?.rect[2] == 125)
        #expect(rt.commitCount == commits)
    }

    @Test func tweenEndpointsAndReadOnlyProbe() {
        let max = Float.greatestFiniteMagnitude
        let wide = LiveSource.LinearTweenSpec(from: MotionLanes(-max), duration: 1)
        #expect(wide.sample(to: MotionLanes(max), elapsed: -1).value.l0 == -max)
        #expect(wide.sample(to: MotionLanes(max), elapsed: 0.5).value.l0 == 0)
        #expect(wide.sample(to: MotionLanes(max), elapsed: 1).value.l0 == max)
        #expect(!wide.sample(to: MotionLanes(max), elapsed: 1).active)
        let rt = Runtime(state: 0, viewport: Vec2(100, 100)) { _, _ in el() }
        let tween = Tween<Float>.linear(from: 3, to: 33, duration: 1).live.source
        let instant = Tween<Float>.linear(from: 3, to: 33, duration: 0).live.source
        rt.currentTime = 100
        #expect(rt.peekLiveScalar(tween) == 3)
        #expect(rt.peekLiveScalar(instant) == 33)
        rt.currentTime = 400
        #expect(rt.peekLiveScalar(tween) == 3)
        #expect(rt.attachLiveTween(tween) == 400)
        rt.currentTime = 400.5
        #expect(rt.peekLiveScalar(tween) == 18)
        #expect(rt.attachLiveTween(tween) == 400)
        #expect(LiveProperty.width.isLayoutSize && LiveProperty.height.isLayoutSize)
        #expect(!LiveProperty.widthFrac.isLayoutSize && !LiveProperty.iconProgress.isLayoutSize)
    }

    @Test func readOnlyLiveTextProbeDoesNotAdvanceRevision() {
        let text = LiveText("one")
        var seen: UInt64?
        #expect(text.isDirty(seen))
        #expect(text.readMode(&seen)?.text == "one")
        #expect(!text.isDirty(seen))
        text.set("two")
        #expect(text.isDirty(seen))
        #expect(text.readMode(&seen)?.text == "two")
        #expect(!text.isDirty(seen))
    }
}
