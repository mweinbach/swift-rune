import Foundation
import Testing
@testable import RuneMotion

@Suite("Sync 3086 RuneMotion Parity (13ad3445c, 5e4946b7e, 29ffe62bb)")
struct Sync3086MotionTests {
    // MARK: - LoopSpec.fps (5e4946b7e — looping_tests.rs)

    @Test("rotation_fps_paces_interval_normalizes_preserves_phase_and_keeps_default")
    func rotationFpsPacesIntervalNormalizesPreservesPhaseAndKeepsDefault() {
        // Default rotation stays at display rate with no independent timer.
        let plain = LoopSpec.rotation(period: 1.0)
        #expect(plain.kind == .rotation)
        #expect(LoopTrack(spec: plain, now: 0.0).frameInterval() == nil)

        // Paced rotation carries its rate and reports the timer interval.
        let paced = LoopSpec.rotation(period: 1.0).fps(24.0)
        #expect(paced.kind == .rotationPaced(fps: 24.0))
        var track = LoopTrack(spec: paced, now: 0.0)
        #expect(track.spec == paced)
        #expect(track.frameInterval() == 1.0 / 24.0)
        #expect(!track.isFinite)
        #expect(track.offset(at: 0.25, reduced: false) == nil)
        #expect(track.motion(at: 0.25, reduced: false) == nil)
        #expect(track.pose(at: 0.25, reduced: false) == nil)
        #expect(abs(track.sample(at: 0.25, reduced: false) - (.pi / 2.0)) < 1e-6)
        #expect(track.sample(at: 0.25, reduced: true) == 0.0, "reduced motion holds 0 rad")

        // Small positive values clamp to 1.0 Hz; DISPLAY_RATE, <= 0, and non-finite return to display rate.
        #expect(LoopSpec.rotation(period: 1.0).fps(0.25).kind == .rotationPaced(fps: 1.0))
        #expect(LoopTrack(spec: LoopSpec.rotation(period: 1.0).fps(0.25), now: 0.0).frameInterval() == 1.0)
        for raw: Float in [Cycle.DISPLAY_RATE, -12.0, .nan, .infinity, -.infinity] {
            #expect(paced.fps(raw) == plain, "raw \(raw) returns to continuous rotation")
            let literal = LoopSpec(period: 1.0, delay: 0.0, kind: .rotationPaced(fps: raw))
            #expect(LoopTrack(spec: literal, now: 0.0).frameInterval() == nil, "literal \(raw) normalizes")
        }
        let smallLiteral = LoopSpec(period: 1.0, delay: 0.0, kind: .rotationPaced(fps: 0.25))
        #expect(LoopTrack(spec: smallLiteral, now: 0.0).frameInterval() == 1.0)

        // Retiming between paced, continuous, and other periods/rates preserves presented phase.
        let before1 = track.phase(at: 0.37)
        track.retime(spec: LoopSpec.rotation(period: 0.5).fps(12.0), at: 0.37)
        #expect(abs(track.phase(at: 0.37) - before1) < 1e-12)
        #expect(track.frameInterval() == 1.0 / 12.0)
        let before2 = track.phase(at: 0.61)
        track.retime(spec: LoopSpec.rotation(period: 0.5), at: 0.61)
        #expect(abs(track.phase(at: 0.61) - before2) < 1e-12)
        #expect(track.frameInterval() == nil)

        // Delayed paced rotation waits on pendingStart, and withTimes ignores times.
        var delayed = paced
        delayed.delay = 0.5
        let dtTrack = LoopTrack.withTimes(delayed, times: 2, now: 1.0)
        #expect(!dtTrack.isFinite)
        #expect(dtTrack.times == nil)
        #expect(dtTrack.pendingStart(at: 1.0) == 1.5)
        #expect(!dtTrack.isActive(at: 1.4))
        #expect(dtTrack.isActive(at: 1.5))
        #expect(dtTrack.frameInterval() == 1.0 / 24.0)

        // Opacity cycles and slides accept `.fps(...)`. A simple opacity pulse stays unpaced.
        let c = Cycle(period: 1.0, phase: 0.0, stops: [(0.0, 0.2), (1.0, 1.0)], still: 0.5, fps: Cycle.DISPLAY_RATE)
        let pacedCycle = LoopSpec.cycle(c).fps(24.0)
        #expect(LoopTrack(spec: pacedCycle, now: 0.0).frameInterval() == 1.0 / 24.0)
        #expect(LoopTrack(spec: pacedCycle.fps(Cycle.DISPLAY_RATE), now: 0.0).frameInterval() == nil)
        let slide = LoopSpec.slide(period: 1.0, from: Vec2(-1.0, 0.0), to: Vec2(2.0, 0.0))
        #expect(LoopTrack(spec: slide.fps(24.0), now: 0.0).frameInterval() == 1.0 / 24.0)
        let fade = LoopSpec.opacity(period: 1.0, delay: 0.0, low: 0.2, high: 1.0)
        #expect(fade.fps(24.0) == fade)
    }

    // MARK: - Scene.animateWithVelocity & AnimationStore.setWithVelocity (13ad3445c)

    @Test("scene_animate_with_velocity_starts_spring_at_given_velocity")
    func sceneAnimateWithVelocityStartsSpringAtGivenVelocity() {
        let id = NodeId(42)
        let spring = Spring(duration: 0.3, bounce: 0.0)

        func run(_ startMotion: (inout Scene) -> Void) -> (pos: Float, vel: Float) {
            var scene = Scene()
            let spec = NodeSpec(id: id, rect: MotionRect.fromXYWH(0, 0, 50, 50), offset: Vec2(100.0, 0.0))
            scene.insert(id, spec, .initial)
            _ = scene.frameAt(0.0)
            startMotion(&scene)
            var t: Double = 0.0
            for _ in 0..<3 {
                t += 1.0 / 120.0
                _ = scene.frameAt(t)
            }
            let pos = scene.get(id, Props.OFFSET)?.x ?? .nan
            let vel = scene.store.sampleVelocity(id, Props.OFFSET)?.x ?? 0.0
            return (pos, vel)
        }

        let fromRest = run { scene in
            scene.animate(id, Props.OFFSET, to: Vec2(0.0, 0.0), spring: spring)
        }
        let movingToward = run { scene in
            scene.animateWithVelocity(id, Props.OFFSET, to: Vec2(0.0, 0.0), velocity: Vec2(-2000.0, 0.0), spring: spring)
        }
        let movingAway = run { scene in
            scene.animateWithVelocity(id, Props.OFFSET, to: Vec2(0.0, 0.0), velocity: Vec2(2000.0, 0.0), anim: Anim(curve: .spring(spring)))
        }

        #expect(fromRest.pos > 0.0 && fromRest.pos < 100.0)
        #expect(movingToward.pos < fromRest.pos - 10.0)
        #expect(movingToward.vel < fromRest.vel)
        #expect(movingAway.pos > fromRest.pos)
    }

    @Test("scene_animate_with_velocity_kicks_from_base_even_when_target_equals_base")
    func sceneAnimateWithVelocityKicksFromBaseWhenTargetEqualsBase() {
        let id = NodeId(99)
        var scene = Scene()
        scene.insert(id, NodeSpec(id: id, rect: MotionRect.fromXYWH(0, 0, 40, 40)), .initial)
        _ = scene.frameAt(0.0)

        // Base offset is (0, 0) and target is (0, 0), but velocity is non-zero.
        scene.animateWithVelocity(
            id,
            Props.OFFSET,
            to: Vec2.zero,
            velocity: Vec2(500.0, 0.0),
            spring: Spring(duration: 0.3, bounce: 0.0)
        )
        _ = scene.frameAt(1.0 / 60.0)
        let kicked = scene.get(id, Props.OFFSET)?.x ?? 0.0
        #expect(kicked > 1.0, "non-zero velocity should kick away from base even when target == base")

        // Unknown node id is a no-op.
        scene.animateWithVelocity(NodeId(9999), Props.OFFSET, to: Vec2(10, 0), velocity: Vec2(100, 0), spring: Spring(duration: 0.2, bounce: 0.0))
        #expect(scene.get(NodeId(9999), Props.OFFSET) == nil)
    }

    @Test("store_set_with_velocity_advances_time_and_honors_retarget_audit_safety")
    func storeSetWithVelocityAndRetargetAuditSafety() {
        var store = AnimationStore()
        let id = NodeId(7)
        let spring = Spring(duration: 0.3, bounce: 0.0)
        store.snap(id, Props.OFFSET, to: Vec2(100, 0))
        store.setWithVelocity(id, Props.OFFSET, to: Vec2(0, 0), velocity: Vec2(-1500, 0), anim: .spring(spring), at: 1.0)
        #expect(store.now == 1.0)
        store.sample(at: 1.0 + 1.0 / 60.0)
        let afterFast = store.get(id, Props.OFFSET)?.x ?? 100
        #expect(afterFast < 85.0)

        // Retarget with audit disabled and enabled (29ffe62bb safety parity).
        store.auditRetargets(false)
        store.animate(id, Props.OFFSET, to: Vec2(50, 0), anim: .spring(spring))
        #expect(store.takeRetargetAudit().lanes == 0)

        store.auditRetargets(true)
        store.sample(at: 1.0 + 2.0 / 60.0)
        store.animate(id, Props.OFFSET, to: Vec2(10, 0), anim: .spring(spring))
        let audit = store.takeRetargetAudit()
        #expect(audit.lanes == 1)
        #expect(audit.maxVelocityError < 1e-3)
    }
}
