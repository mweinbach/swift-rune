import Foundation
import Testing
@testable import RuneMotion

@Suite("Separate transition timing, exit delays and projected rotation")
struct PresenceCurveTests {
    private let id = NodeId(54)
    private let rect = MotionRect.fromXYWH(0, 0, 120, 80)

    @Test func independentEffectsStayOnTheirOwnCurve() throws {
        var scene = Scene()
        scene.setTransitionMotion(id, enter: Curve.linear(0.4), exit: Curve.linear(0.5))
        scene.setTransitionOpacityMotion(id, enter: Curve.linear(0.1), exit: Curve.linear(0.1))
        var t = Transition.blurReplace()
        t.insertion.draw = 0
        scene.insert(id, NodeSpec(rect).transition(t), .animated)
        _ = scene.frameAt(0)
        _ = scene.frameAt(0.05)
        let mid = try #require(scene.presented(id))
        #expect(abs(mid.opacity - 0.5) < 0.001)
        #expect(abs(mid.blur - 0.75) < 0.001)
        #expect(abs(mid.transform.sx - 0.965) < 0.001)
        #expect(abs(mid.draw - 0.125) < 0.001)
        _ = scene.frameAt(0.15)
        let early = try #require(scene.presented(id))
        #expect(early.opacity == 1 && early.blur == 0 && early.transform.sx < 1)
        #expect(early.phase == .entering)
        _ = scene.frameAt(0.41)
        #expect(scene.phase(id) == .present)
        scene.remove(id)
        let out = scene.frameAt(0.52)
        #expect(out.exited == [id])
        #expect(scene.transitionOpacityMotion.isEmpty)
    }

    @Test func fadeOutlivesSpatialMotion() throws {
        var scene = Scene()
        scene.setTransitionMotion(id, enter: Curve.linear(0.08), exit: Curve.linear(0.08))
        scene.setTransitionOpacityMotion(id, enter: Curve.linear(0.32), exit: Curve.linear(0.32))
        let spec = NodeSpec(rect).transition(.scale(0.9).combined(with: .offset(x: 20)))
        scene.insert(id, spec, .animated)
        _ = scene.frameAt(0)
        _ = scene.frameAt(0.16)
        let mid = try #require(scene.presented(id))
        #expect(mid.rect.left == 0 && mid.phase == .entering)
        #expect(abs(mid.opacity - 0.5) < 0.001)
        _ = scene.frameAt(0.33)
        #expect(scene.phase(id) == .present)
        scene.remove(id)
        let halfway = scene.frameAt(0.49)
        #expect(halfway.exited.isEmpty)
        let leaving = try #require(scene.presented(id))
        #expect(leaving.rect.left == 20 && leaving.isExiting)
        #expect(abs(leaving.opacity - 0.5) < 0.001)
        let out = scene.frameAt(0.66)
        #expect(out.exited == [id])
    }

    @Test func delayedOpacityWithAnInstantExit() throws {
        var scene = Scene()
        scene.setTransitionMotion(id, enter: Anim<Float>.instant, exit: Anim<Float>.instant)
        scene.setTransitionOpacityMotion(id, enter: Anim<Float>.instant, exit: Curve.linear(0.2).delay(0.1))
        scene.insert(id, NodeSpec(rect).transition(.opacity), .initial)
        _ = scene.frameAt(0)
        scene.remove(id)
        _ = scene.frameAt(0.05)
        #expect(scene.isExiting(id) && scene.presented(id)?.opacity == 1)
        _ = scene.frameAt(0.2)
        let mid = try #require(scene.presented(id))
        #expect(abs(mid.opacity - 0.5) < 0.001)
        let out = scene.frameAt(0.31)
        #expect(out.exited == [id])
    }

    @Test func defaultCurveAllocatesNoEffectsTrack() throws {
        var scene = Scene()
        scene.setTransitionMotion(id, enter: Curve.linear(0.4), exit: Curve.linear(0.2))
        scene.insert(id, NodeSpec(rect).transition(.scale(0.9)), .animated)
        _ = scene.frameAt(0)
        _ = scene.frameAt(0.2)
        let mid = try #require(scene.presented(id))
        #expect(!scene.store.has(id, Props.PRESENCE_OPACITY))
        #expect(abs(mid.opacity - 0.5) < 0.001)
        #expect(abs(mid.transform.sx - 0.95) < 0.001)
    }

    @Test func overrideDoesNotChangeDefaultPropertyIDs() {
        #expect(Props.BORDER.id == PropId(12))
        #expect(Props.ROTATE_Y.id == PropId(107))
        #expect(Props.PRESENCE_OPACITY.id != Props.BORDER.id)
    }

    @Test func clearOverrideAfterCompaction() throws {
        var scene = Scene()
        scene.setTransitionMotion(id, enter: Curve.linear(0.2), exit: Curve.linear(0.2))
        scene.setTransitionOpacityMotion(id, enter: Curve.linear(0.1), exit: Curve.linear(0.5))
        scene.insertDelayed(id, NodeSpec(rect).transition(.opacity), .animated, delay: 0.1)
        _ = scene.frameAt(0)
        _ = scene.frameAt(0.15)
        let mid = try #require(scene.presented(id))
        #expect(abs(mid.opacity - 0.5) < 0.001)
        _ = scene.frameAt(0.5)
        scene.shrinkToLive()
        scene.clearTransitionOpacityMotion(id)
        scene.remove(id)
        _ = scene.frameAt(0.6)
        let exiting = try #require(scene.presented(id))
        #expect(abs(exiting.opacity - 0.5) < 0.001)
        let out = scene.frameAt(0.71)
        #expect(out.exited == [id])
    }

    @Test func reverseBothCurvesWithoutAJump() throws {
        var scene = Scene()
        scene.setTransitionMotion(id, enter: Curve.linear(0.6), exit: Curve.linear(0.4))
        scene.setTransitionOpacityMotion(id, enter: Curve.linear(0.2), exit: Curve.linear(0.3))
        let spec = NodeSpec(rect).transition(.blurReplace())
        scene.insert(id, spec, .animated)
        _ = scene.frameAt(0.1)
        let incoming = try #require(scene.presented(id))
        scene.remove(id)
        _ = scene.frameAt(0.1)
        let reversing = try #require(scene.presented(id))
        #expect(abs(reversing.opacity - incoming.opacity) < 0.001)
        #expect(abs(reversing.blur - incoming.blur) < 0.001)
        #expect(abs(reversing.scale.x - incoming.scale.x) < 0.001)
        _ = scene.frameAt(0.15)
        let outgoing = try #require(scene.presented(id))
        scene.insert(id, spec, .animated)
        _ = scene.frameAt(0.15)
        let revived = try #require(scene.presented(id))
        #expect(abs(revived.opacity - outgoing.opacity) < 0.001)
        #expect(abs(revived.blur - outgoing.blur) < 0.001)
        #expect(abs(revived.scale.x - outgoing.scale.x) < 0.001)
        _ = scene.frameAt(1)
        #expect(scene.phase(id) == .present)
    }

    @Test func staggerAddsToBothDelaysAndCancelsOnReinsert() throws {
        var scene = Scene()
        let exit: Anim<Float> = Curve.linear(0.2).delay(0.1)
        scene.setTransitionMotion(id, enter: Curve.linear(0.2), exit: exit)
        scene.setTransitionOpacityMotion(id, enter: Curve.linear(0.2), exit: exit)
        let spec = NodeSpec(rect).transition(.scale(0.9))
        scene.insert(id, spec, .initial)
        _ = scene.frameAt(0)
        scene.removeDelayed(id, delay: 0.25)
        _ = scene.frameAt(0.3)
        #expect(scene.isExiting(id) && scene.presented(id)?.opacity == 1)
        scene.insert(id, spec, .animated)
        _ = scene.frameAt(0.31)
        #expect(scene.phase(id) == .present)
        _ = scene.frameAt(0.5)
        #expect(!scene.store.isAnimating(id, Props.PRESENCE_OPACITY))
        scene.removeDelayed(id, delay: 0.25)
        _ = scene.frameAt(0.95)
        let exiting = try #require(scene.presented(id))
        #expect(abs(exiting.opacity - 0.5) < 0.001)
        #expect(abs(exiting.transform.sx - 0.95) < 0.001)
        let out = scene.frameAt(1.06)
        #expect(out.exited == [id])
    }

    @Test(arguments: [Float.nan, .infinity, -.infinity, -0.5])
    func invalidExitDelayIsImmediate(_ delay: Float) throws {
        var scene = Scene()
        scene.setTransitionMotion(id, enter: Curve.linear(0.2), exit: Curve.linear(0.2))
        scene.insert(id, NodeSpec(rect).transition(.opacity), .initial)
        _ = scene.frameAt(0)
        scene.removeDelayed(id, delay: delay)
        _ = scene.frameAt(0.1)
        let mid = try #require(scene.presented(id))
        #expect(abs(mid.opacity - 0.5) < 0.001)
    }

    @Test func exitStaggerDoesNotDelayAnInterruptedEntrance() throws {
        var scene = Scene()
        scene.insert(id, NodeSpec(rect).transition(.offset(y: 12).combined(with: .opacity)), .animated)
        _ = scene.frameAt(0.05)
        let entering = try #require(scene.presented(id))
        #expect(entering.opacity > 0 && entering.opacity < 1)
        var plain = scene
        scene.removeDelayed(id, delay: 2)
        plain.remove(id)
        // With inherited velocity, the spring can keep moving in the old
        // direction briefly. Check that the exit follows its spring immediately.
        let start = MotionTokens.SETTLE.sample(from: 0, velocity: 0, target: 1, at: 0.05)
        for t in [0.05, 0.08, 0.1, 0.2, 0.4, 1] {
            let delayedFrame = scene.frameAt(t)
            let plainFrame = plain.frameAt(t)
            #expect(delayedFrame.exited == plainFrame.exited)
            #expect(scene.presented(id) == plain.presented(id))
            if t <= 0.2 {
                let exiting = try #require(scene.presented(id))
                let expected = MotionTokens.SETTLE_EXIT.sample(
                    from: start.position, velocity: start.velocity, target: 0, at: Float(t - 0.05))
                #expect(abs(exiting.opacity - expected.position) < 1e-5)
                if t == 0.2 { #expect(exiting.opacity < entering.opacity) }
            }
        }
        #expect(scene.presented(id) == nil)
        scene.insertDelayed(id, NodeSpec(rect).transition(.opacity), .animated, delay: 0.3)
        _ = scene.frameAt(1.1)
        scene.removeDelayed(id, delay: 0.3)
        let out = scene.frameAt(1.11)
        #expect(out.exited == [id])
    }

    @Test func reducedMotionDropsSpatialChannels() throws {
        var scene = Scene()
        scene.setReducedMotion(true)
        scene.setTransitionOpacityMotion(id, enter: Curve.linear(0.1), exit: Curve.linear(0.1))
        scene.insert(id, NodeSpec(rect).transition(.blurReplace()), .animated)
        _ = scene.frameAt(0.05)
        let mid = try #require(scene.presented(id))
        #expect(abs(mid.opacity - 0.5) < 0.002)
        #expect(mid.transform.sx == 1 && mid.blur == 0)
    }

    @Test func declarativeRotationAndExitDelaySurviveRetainedCommits() throws {
        var scene = Scene()
        var spec = NodeSpec(id: id, rect: rect, rotate: 0.2, rotateY: 0.5,
                            rotateYAnim: Anim<Float>(curve: .linear(0.2)), transition: .opacity)
        scene.setTransitionMotion(id, enter: Curve.linear(0.2), exit: Curve.linear(0.2))
        scene.commit([spec], at: 0, initialCut: true)
        _ = scene.frameAt(0)
        #expect(scene.presented(id)?.rotateY == 0.5)
        spec.rotateY = 1.5
        spec.exitDelay = 0.25
        scene.commit([spec], at: 0.1)
        _ = scene.frameAt(0.2)
        let turning = try #require(scene.presented(id))
        #expect(abs(turning.rotateY - 1) < 0.001)
        #expect(turning.rotate == 0.2 && turning.isMoving)
        scene.shrinkToLive()
        _ = scene.frameAt(0.35)
        #expect(scene.presented(id)?.rotateY == 1.5)
        scene.commit([], at: 0.4)
        _ = scene.frameAt(0.6)
        #expect(scene.isExiting(id) && scene.presented(id)?.opacity == 1)
        _ = scene.frameAt(0.75)
        let exiting = try #require(scene.presented(id))
        #expect(abs(exiting.opacity - 0.5) < 0.001)
    }

    @Test func restWithinUsesOnlyTheRemainingPositionEnvelope() {
        let eps = Eps(position: 0.5)
        let decay = Layer.decay(rate: 80, at: 0, velocity: 800, eps: eps)
        #expect(abs(decay.end - log(20.0) / 80.0) < 1e-8)
        let coupled = Layer.decay(rate: 80, at: 0, velocity: 800, eps: Eps(pos: 0.5, vel: 5))
        #expect(decay.end < coupled.end)
        for zeta: Float in [0.65, 1, 1.8] {
            let spring = Spring.fromOmegaZeta(omega: 60, zeta: zeta)
            let free = Layer.springUnbounded(spring, at: 0, offset: 0, v0: 900)
            let bounded = Layer.spring(spring, at: 0, offset: 0, v0: 900, eps: eps)
            let coupled = Layer.spring(spring, at: 0, offset: 0, v0: 900, eps: Eps(pos: 0.5, vel: 5))
            #expect(bounded.end > 0 && bounded.end < coupled.end)
            for sample in 0...100 {
                let t = bounded.end + Double(sample) / 500
                #expect(abs(free.sample(at: t).offset) <= 0.5001)
            }
        }
    }
}
