import Testing
@testable import RuneMotion

@Suite("Choreography and first presentation")
struct ChoreographyFirstUseTests {
    private let box = MotionRect.fromXYWH(0, 0, 20, 20)
    private let spring = Spring(duration: 0.2, bounce: 0)

    @Test func dormantTracksPublishOnceAndSeedTheNextStep() throws {
        let custom = Prop<Float>.custom(64, .other, name: "custom")
        let id = NodeId(42)
        var scene = Scene()
        scene.insert(id, NodeSpec(box), .initial)
        _ = scene.frameAt(0)
        var sequence = Choreography()
        let first = sequence.step(.now()) { ops in
            ops.animate(id, Props.UNIFORM_SCALE, to: 1.5, anim: .spring(spring))
            ops.animate(id, Props.OPACITY, to: 0.4, anim: .spring(spring))
            ops.animate(id, Props.OFFSET, to: Vec2(14, -6), anim: Anim(curve: .easeInOut(0.2)))
            ops.animate(id, Props.ROTATION, to: 0.75, anim: Anim(curve: .linear(0.15)))
            ops.animate(id, Props.BLUR, to: Blur(4), anim: .instant)
            ops.animate(id, custom, to: 3.25, anim: .spring(spring))
        }
        sequence.tick(store: &scene.store, at: 0.1)
        #expect(scene.store.activeLen == 0)
        let frame = scene.frame()
        #expect(frame.changed.contains { $0.id == id })
        #expect(scene.paintChanged.contains(id))
        let props = [Props.UNIFORM_SCALE.id, Props.OPACITY.id, Props.OFFSET.id,
                     Props.ROTATION.id, Props.BLUR.id, custom.id]
        for prop in props {
            #expect(scene.store.touched().filter { $0.0 == id && $0.1 == prop }.count == 1)
        }
        #expect(scene.store.get(id, custom) == 3.25)
        let shown = try #require(scene.presented(id))
        #expect(shown.scale == Vec2(1.5, 1.5))
        #expect(shown.opacity == 0.4)
        #expect(shown.rect == .fromXYWH(14, -6, 20, 20))
        #expect(shown.rotate == 0.75)
        #expect(shown.blur == 4)
        let next = sequence.step(.arrived(first).after(0.2)) { ops in
            ops.animate(id, Props.UNIFORM_SCALE, to: 2, anim: .spring(spring))
            ops.animate(id, Props.OFFSET, to: Vec2(24, 10), anim: Anim(curve: .linear(0.2)))
        }
        sequence.tick(store: &scene.store, at: 0.2)
        #expect(sequence.startTime(of: next) != nil)
        _ = scene.frame()
        sequence.tick(store: &scene.store, at: 0.4)
        _ = scene.frame()
        let middle = try #require(scene.presented(id))
        #expect(middle.scale.x > 1.5 && middle.scale.x < 2)
        #expect(middle.rect.left > 14 && middle.rect.left < 24)
        _ = scene.frameAt(2)
        #expect(sequence.isDone(in: scene.store))
        let end = try #require(scene.presented(id))
        #expect(abs(end.scale.x - 2) < 0.001)
        #expect(end.rect == .fromXYWH(24, 10, 20, 20))
    }

    @Test func firstCueHonorsCompletionImpulseBothDelaysAndAFrozenClock() throws {
        let token = NodeId(10), delayed = NodeId(11), local = NodeId(14)
        let impulse = NodeId(12), frozen = NodeId(13)
        var scene = Scene()
        for id in [token, delayed, local, impulse, frozen] { scene.insert(id, NodeSpec(box), .initial) }
        scene.setTimeScale(frozen, 0)
        _ = scene.frameAt(0)
        var sequence = Choreography()
        sequence.step(.now()) { ops in
            ops.animate(token, Props.UNIFORM_SCALE, to: 1.5, anim: .spring(spring).completion(77))
            ops.animate(impulse, Props.UNIFORM_SCALE, to: 1.5, anim: .spring(spring).velocity(.uniform(6)))
            ops.animate(local, Props.UNIFORM_SCALE, to: 1.35, anim: .spring(spring).delay(0.5))
            ops.animate(frozen, Props.UNIFORM_SCALE, to: 1.75, anim: .spring(spring))
        }
        let cue = sequence.step(.at(0.5)) { ops in
            ops.animate(delayed, Props.UNIFORM_SCALE, to: 1.25, anim: .spring(spring))
        }
        for time in [0.1, 0.13, 0.59] {
            sequence.tick(store: &scene.store, at: time)
            let out = scene.frame()
            if time == 0.1 {
                #expect(out.events.contains { event in
                    if case let .completed(t, id, property, finished) = event {
                        return t == 77 && id == token && property == Props.UNIFORM_SCALE.id && finished
                    }
                    return false
                })
                #expect(scene.store.touched().filter { $0.0 == impulse && $0.1 == Props.UNIFORM_SCALE.id }.count == 1)
            }
            if time == 0.13 { #expect((scene.presented(impulse)?.scale.x ?? 0) > 1.54) }
            #expect(scene.presented(frozen)?.scale.x == 1.75)
            #expect(sequence.startTime(of: cue) == nil)
            for id in [delayed, local] {
                #expect(scene.store.get(id, Props.UNIFORM_SCALE) == nil)
                #expect(scene.presented(id)?.scale.x == 1)
            }
            #expect(!sequence.isDone(in: scene.store))
        }
        sequence.tick(store: &scene.store, at: 0.6)
        _ = scene.frame()
        #expect(sequence.startTime(of: cue) != nil)
        #expect(scene.presented(local)?.scale.x == 1.35)
        #expect(scene.presented(delayed)?.scale.x == 1.25)
        sequence.tick(store: &scene.store, at: 2)
        _ = scene.frame()
        #expect(sequence.isDone(in: scene.store))
        let end = try #require(scene.presented(impulse))
        #expect(abs(end.scale.x - 1.5) < 0.001)
    }

    @Test func nodeDelayWaitsForUnfreezeBeforeReleasingDependentSteps() {
        let a = NodeId(1), b = NodeId(2), c = NodeId(3)
        var store = AnimationStore()
        store.setNodeTimeScale(a, 0)
        var sequence = Choreography()
        let start = sequence.step(.now()) { $0.animate(a, Props.OPACITY, to: 0.3, anim: .instant.delay(0.5)) }
        let arrived = sequence.step(.arrived(start)) { $0.animate(b, Props.OPACITY, to: 0.5, anim: .instant) }
        let settled = sequence.step(.settled(start)) { $0.animate(c, Props.OPACITY, to: 0.7, anim: .instant) }
        sequence.tick(store: &store, at: 0)
        sequence.tick(store: &store, at: 5)
        #expect(sequence.startTime(of: arrived) == nil)
        #expect(sequence.startTime(of: settled) == nil)
        store.setNodeTimeScale(a, 0.5)
        sequence.tick(store: &store, at: 5.999)
        #expect(store.get(a, Props.OPACITY) == nil)
        #expect(!sequence.isDone(in: store))
        sequence.tick(store: &store, at: 6)
        #expect(store.get(a, Props.OPACITY) == 0.3)
        #expect(store.get(b, Props.OPACITY) == 0.5)
        #expect(store.get(c, Props.OPACITY) == 0.7)
        #expect(sequence.isDone(in: store))
    }

    @Test func directSeedsSurviveIdleCompactionIncludingEqualValueReassignment() throws {
        let id = NodeId(30)
        var scene = Scene()
        scene.insert(id, NodeSpec(box), .initial)
        scene.set(id, Props.UNIFORM_SCALE, 1)
        scene.store.set(id, Props.UNIFORM_SCALE, 1)
        _ = scene.frameAt(0)
        scene.shrinkToLive()
        #expect(scene.store.get(id, Props.UNIFORM_SCALE) == 1)
        var sequence = Choreography()
        sequence.step(.now()) { $0.animate(id, Props.UNIFORM_SCALE, to: 1.5, anim: .spring(spring)) }
        sequence.tick(store: &scene.store, at: 0.1)
        _ = scene.frame()
        _ = scene.frameAt(0.15)
        let middle = try #require(scene.presented(id))
        #expect(middle.scale.x > 1.05 && middle.scale.x < 1.45)
        _ = scene.frameAt(2)
        #expect(scene.presented(id)?.scale.x == 1.5)
    }

    @Test func phasesReducedMotionKeyframesAndFirstVelocityWritesReachPresentation() {
        let phased = NodeId(20), keyframed = NodeId(21), velocity = NodeId(22)
        var scene = Scene()
        for id in [phased, keyframed, velocity] { scene.insert(id, NodeSpec(box), .initial) }
        _ = scene.frameAt(0)
        var phases = ChoreographyPhaseAnimator()
            .phase { $0.animate(phased, Props.OPACITY, to: 1, anim: .spring(MotionTokens.SETTLE)) }
            .phase { ops in
                ops.animate(phased, Props.OPACITY, to: 0.5, anim: .spring(MotionTokens.SETTLE))
                ops.animate(phased, Props.UNIFORM_SCALE, to: 1.4, anim: .spring(MotionTokens.SETTLE))
            }
            .once()
        phases.tick(store: &scene.store, at: 0.1)
        _ = scene.frame()
        #expect(scene.presented(phased)?.scale.x == 1.4)
        _ = scene.frameAt(2)
        #expect(scene.presented(phased)?.opacity == 0.5)
        scene.setReducedMotion(true)
        let keys = Keyframes<Float>().linear(1.5, duration: 0.1).linear(1.5, duration: 0.1)
        _ = scene.store.playKeyframes(keyframed, Props.UNIFORM_SCALE, keys)
        _ = scene.store.animateWithVelocity(velocity, Props.UNIFORM_SCALE, to: 1.8, velocity: 0, anim: .instant)
        _ = scene.frameAt(2.1)
        #expect(scene.presented(keyframed)?.scale.x == 1.5)
        #expect(scene.presented(velocity)?.scale.x == 1.8)
    }
}
