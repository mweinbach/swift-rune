import Testing
import RuneMotion
@testable import Rune

@Suite("Growth pace, pause and staged fold convergence")
struct GrowthPaceConvergenceTests {
    private func advance(_ track: inout GrowTrack, _ count: Int) {
        for _ in 0..<count {
            track.step(spring: Growth.spring, edge: .feather, carryingTail: false)
        }
    }

    private func settle(_ track: inout GrowTrack) {
        for _ in 0..<480 where track.moving { advance(&track, 2) }
        #expect(!track.moving)
    }

    @Test func onlyRestTimeCountsTowardRestart() {
        var track = GrowTrack.settled(20)
        track.setKind(streaming: true, whole: false, glide: nil)
        for frame in 0..<70 {
            if frame.isMultiple(of: 6) { track.retarget(track.target + 18) }
            advance(&track, 2)
        }
        #expect(track.age > Growth.Pace.restartAfter)
        #expect(track.restAge == 0)
        settle(&track)
        advance(&track, 6)
        #expect(track.restAge > 0 && track.restAge < Growth.Pace.restartAfter)
        let before = track.rate
        track.retarget(track.target + 20)
        guard case .climbing(_, 0, _, _) = track.pace else {
            Issue.record("A brief pause should carry the stream through.")
            return
        }
        #expect(track.restAge == 0)
        settle(&track)
        var sleeping = track
        sleeping.advanceRest(0.6)
        advance(&track, 144)
        #expect(abs(track.restAge - sleeping.restAge) < 1e-5)
        #expect(abs(track.rate - sleeping.rate) < 1e-4)
        #expect(abs(track.rawRate - sleeping.rawRate) < 1e-4)
        #expect(track.restAge > Growth.Pace.restartAfter)
        #expect(track.rawRate < before * 0.25 && track.rate < before * 0.4)
        track.retarget(track.target + 20)
        guard case .climbing(_, let restart, _, _) = track.pace else {
            Issue.record("A rested stream should resume climbing.")
            return
        }
        #expect(restart > 0)
    }

    @Test func newLinesEaseInAndRewrapBrakesInsteadOfReversingInstantly() {
        let boost = Growth.Pace.mountBoost
        #expect(boost(0, 2.5) == 2.5)
        #expect(boost(24, 2.5) == 2.5)
        #expect(boost(36, 2.5) == 1.25)
        #expect(boost(48, 2.5) == 0)
        #expect(boost(80, 2.5) == 0)
        #expect(abs(boost(39.99, 2.5) - boost(40.01, 2.5)) < 0.01)
        var track = GrowTrack.settled(40)
        track.setKind(streaming: true, whole: false, glide: nil)
        track.retarget(160)
        advance(&track, 6)
        let prior = track.a
        #expect(prior > 50)
        track.retarget(track.h - 24)
        advance(&track, 1)
        #expect(track.a > 0)
        #expect(prior - track.a <= Growth.Pace.jBrake * Growth.substep + 0.001)
    }

    @Test func visibleStageEndsAtSettleToleranceWhileOffscreenHandoffUsesOnePoint() {
        let glide = FoldGlide(spring: Spring(duration: 0.2, bounce: 0))
        for stage in [GrowTrack.Stage.stopAt(395), .rideTo(395)] {
            var track = GrowTrack.settled(394.5)
            track.setKind(streaming: false, whole: false, glide: (glide, .infinity))
            track.retarget(395)
            track.stage = stage
            advance(&track, 1)
            #expect(track.isStaged && track.h < 394.9)
        }

        var outside = GrowTrack.settled(299.5)
        outside.setKind(streaming: false, whole: false, glide: (glide, 300))
        outside.retarget(395)
        #expect(outside.stage == .stopAt(300))
        advance(&outside, 1)
        #expect(!outside.isStaged && outside.h == 395)

        var fold = GrowTrack.settled(138)
        fold.setKind(streaming: false, whole: false, glide: (glide, .infinity))
        fold.retarget(395)
        fold.rideUp(257)
        #expect(fold.isStaged)
        var tailSpeed: Float?
        for _ in 0..<120 where fold.moving {
            let prior = fold.h
            advance(&fold, 4)
            if prior > 380 {
                if let tailSpeed { #expect(fold.h - prior <= tailSpeed + Growth.settle) }
                tailSpeed = fold.h - prior
            }
        }
        #expect(tailSpeed != nil)
        #expect(!fold.isStaged && !fold.moving)
        #expect(fold.h == 395 && fold.v == 0)
    }

    @Test func largeCoordinatesStillConvergeAtSlowSpeed() {
        let glide = FoldGlide(spring: Spring(duration: 1, bounce: 0))
        let cases: [(GrowTrack.Stage, GrowTrack.Lift)] = [
            (.stopAt(65_002), .none),
            (.rideTo(65_002), .none),
            (.rideTo(65_002), .easing(a: 65_002, b: -1)),
        ]
        for (stage, lift) in cases {
            var track = GrowTrack.settled(65_000)
            track.setKind(streaming: false, whole: false, glide: (glide, .infinity))
            track.retarget(65_002)
            track.stage = stage
            track.lift = lift
            var frames = 0
            while track.moving && frames < 240 {
                advance(&track, 4)
                frames += 1
            }
            #expect(frames > 15 && frames < 240)
            #expect(!track.isStaged && !track.moving)
            #expect(track.h == 65_002 && track.v == 0)
        }
    }
}
