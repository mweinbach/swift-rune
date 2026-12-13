import Testing
@testable import RuneMotion

struct FallibleSpringTests {
    @Test func validInputsMatchAuthoredSprings() throws {
        #expect(Spring.tryNew(duration: 1e-6) == Spring.none)
        #expect(Spring.tryNew(duration: 0.5, bounce: 0.3) == Spring.bouncy)
        #expect(Spring.tryFromResponse(0.5, dampingFraction: 0.9) == Spring.fromResponse(0.5, dampingFraction: 0.9))
        #expect(Spring.tryFromOmegaZeta(omega: 12, zeta: 1.5) == Spring.fromOmegaZeta(omega: 12, zeta: 1.5))
        #expect(Spring.tryFromMotion(visualDuration: 0.5) == Spring.fromMotion(visualDuration: 0.5))
        let huge = Float.greatestFiniteMagnitude
        let scaled = try #require(Spring.tryFromStiffnessDamping(stiffness: huge, damping: huge, mass: huge))
        #expect(scaled == Spring.tryFromOmegaZeta(omega: 1, zeta: 0.5))
        #expect(Spring.tryFromStiffnessDamping(stiffness: 200, damping: 10) == Spring.fromStiffnessDamping(stiffness: 200, damping: 10))
    }

    @Test func validBounceSurvivesDurationChangesWithoutRounding() throws {
        for bounce: Float in [-Float(1).nextDown, -0.9999, 0.9999, Float(1).nextDown] {
            let spring = try #require(Spring.tryNew(duration: 0.5, bounce: bounce))
            #expect(Spring(duration: 0.5, bounce: bounce) == spring)
            #expect(spring.withDuration(0.75).bounce == bounce)
            #expect(spring.scaledDuration(2).dampingRatio == spring.dampingRatio)
            #expect(Spring.fromMotion(visualDuration: 0.5, bounce: bounce).bounce == bounce)
        }
        for ratio: Float in [1e-6, 1e6] {
            #expect(Spring.tryFromResponse(0.5, dampingFraction: ratio)
                    == Spring.fromResponse(0.5, dampingFraction: ratio))
        }
    }

    @Test func nonthrowingInitializerStillClampsOutOfRangeValues() {
        for value: Float in [1, 5, .infinity] {
            #expect(Spring(duration: 0.5, bounce: value).bounce == 0.999)
            #expect(Spring(duration: 0.5, bounce: -value).bounce == -0.999)
            #expect(Spring.tryNew(duration: 0.5, bounce: value) == nil)
            #expect(Spring.tryNew(duration: 0.5, bounce: -value) == nil)
        }
        #expect(Spring(duration: -1).duration == 1e-6)
    }

    @Test func rejectedValuesNeverProduceInvalidSprings() {
        for x: Float in [.nan, .infinity, -.infinity, -1, 0] {
            #expect(Spring.tryNew(duration: x) == nil)
            #expect(Spring.tryFromResponse(x, dampingFraction: 0.5) == nil)
            #expect(Spring.tryFromResponse(0.5, dampingFraction: x) == nil)
            #expect(Spring.tryFromOmegaZeta(omega: x, zeta: 1) == nil)
            #expect(Spring.tryFromOmegaZeta(omega: 1, zeta: x) == nil)
            #expect(Spring.tryFromStiffnessDamping(stiffness: x, damping: 1) == nil)
            #expect(Spring.tryFromStiffnessDamping(stiffness: 1, damping: x) == nil)
            #expect(Spring.tryFromStiffnessDamping(stiffness: 1, damping: 1, mass: x) == nil)
            #expect(Spring.tryFromMotion(visualDuration: x) == nil)
        }
        for bounce: Float in [.nan, .infinity, -.infinity, -1, 1] {
            #expect(Spring.tryNew(duration: 0.5, bounce: bounce) == nil)
            #expect(Spring.tryFromMotion(visualDuration: 0.5, bounce: bounce) == nil)
        }
        for x: Float in [1e-18, 1e4, .greatestFiniteMagnitude] {
            #expect(Spring.tryNew(duration: x) == nil)
            #expect(Spring.tryFromResponse(x, dampingFraction: 1) == nil)
        }
        #expect(Spring.tryFromOmegaZeta(omega: .leastNonzeroMagnitude, zeta: 1) == nil)
        #expect(Spring.tryFromStiffnessDamping(stiffness: .leastNonzeroMagnitude, damping: 1) == nil)
    }

    @Test func veryShortAndOverdampedSamplesStayFiniteAndKeepMoving() throws {
        var direct = Spring.none
        direct.duration = 1e-18
        for spring in [Spring.none, direct] {
            let initial = spring.sample(from: 0, velocity: 0, target: 10, at: 0)
            #expect(initial.position == 0 && initial.velocity == 0)
            let rest = spring.sample(from: 0, velocity: 0, target: 10, at: 1 / 60)
            #expect(rest.position == 10 && rest.velocity == 0)
        }
        let spring = try #require(Spring.tryNew(duration: 0.5, bounce: -0.9999))
        #expect(spring.bounce == -0.9999)
        var previous: Float = -1
        for t: Float in [0, 1 / 60, 0.1, 1, 10, 100, 1000, 10_000] {
            let state = spring.sample(from: 0, velocity: 0, target: 1, at: t)
            #expect(state.position > previous && (0...1).contains(state.position))
            #expect(state.velocity.isFinite && state.velocity >= 0)
            previous = state.position
        }
        #expect(previous > 0.99)
        #expect(spring.settlingDuration().isFinite && spring.settlingDuration() > 0)
    }
}

struct ClockFollowTests {
    @Test func finiteTrackOptInAndPresentedStart() {
        let plain = LoopSpec.slide(period: 4, from: .zero, to: Vec2(-1, 0)).easing(.linear)
        let clock = plain.followClock()
        #expect(!plain.followClock && clock.followClock)
        var keep = LoopTrack.withTimes(plain, times: 1, now: 0)
        var synced = LoopTrack.withTimes(clock, times: 1, now: 0)
        keep.advance(by: 0.75)
        synced.advance(by: 0.75)
        #expect(keep.phase(at: 1.25) == 0.3125)
        #expect(synced.phase(at: 1.25) == 0.5)
        #expect(!synced.isActive(at: 3.25))
        var future = clock
        future.delay = 2
        var delayed = LoopTrack.withTimes(future, times: 1, now: 0)
        delayed.advance(by: 0.75)
        #expect(delayed.pendingStart(at: 1) == 1.25)
        #expect(delayed.phase(at: 3.25) == 0.5)
        var shrunk = clock
        shrunk.period = 2.5
        synced.retimeWithTimesAt(spec: shrunk, times: 1, at: 1, start: 1.5)
        #expect(synced.phase(at: 1.5) == 0)
        #expect(abs(synced.phase(at: 2) - 0.2) < 1e-9)
        #expect(!synced.isActive(at: 4))
    }

    @Test func activeBlurTracksThePresencePhase() {
        let id = NodeId(7)
        var scene = Scene()
        let box = NodeSpec(.fromXYWH(0, 0, 20, 20)).transition(.blur(sigma: 2))
        #expect(scene.activePresenceBlur(id) == 0)
        scene.insertDelayed(id, box, .animated, delay: 0.04)
        _ = scene.frameAt(0)
        #expect(scene.activePresenceBlur(id) > 0)
        _ = scene.frameAt(1)
        #expect(scene.activePresenceBlur(id) == 0)
    }
}
