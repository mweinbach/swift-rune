import Foundation
import Testing
@testable import Rune
import RuneMotion

/// Upstream 0fe180b4b: `rune-core/src/growth/tests.rs` additions (the C^2 streaming climb, the
/// zero-tail feather and the monotonic-alpha law) and `runtime/commit/apply/growth.rs`'s
/// `rides_from_end` unit test.
@Suite("Sync3355 runtime virtual growth: C^2 integrator")
struct Sync3355RuntimeVirtualGrowthIntegratorTests {
    private static let growth = Growth.spring

    private static func step(_ t: inout GrowTrack, _ edge: StreamEdge = .feather, _ n: Int = 1) {
        for _ in 0..<n { t.step(spring: growth, edge: edge, carryingTail: false) }
    }

    @Test("a paused stream picks up without a sluggish quarter second")
    func aPausedStreamPicksUpWithoutASluggishQuarterSecond() {
        // The stream rests (its rate decays to nothing) and then a word lands: the pace floor, not
        // the stale rate, sets how quickly it starts again.
        var t = GrowTrack.settled(0)
        t.setKind(streaming: true, whole: false, glide: nil)
        Self.step(&t, .feather, 240)
        #expect(!t.moving)
        t.retarget(5)
        Self.step(&t, .feather, 24)
        #expect(t.h > 0.6, "0.1 s after a pause it has climbed \(t.h), not a tenth of a point")
    }

    @Test("a paused stream's feather collapses in a tenth of a second")
    func aPausedStreamsFeatherCollapsesInATenthOfASecond() {
        var t = GrowTrack.settled(100)
        t.mask = StreamEdge.feather.maskMax
        Self.step(&t, .feather, 24)
        #expect(t.mask <= 14.0, "0.1 s after the stream stops the feather is already thinning: \(t.mask)")
        Self.step(&t, .feather, 24)
        #expect(t.mask == 0.0, "0.2 s after it stops it is gone, before the stream could visibly restart")
    }

    @Test("streaming feather top never moves upward")
    func streamingFeatherTopNeverMovesUpward() {
        var t = GrowTrack.settled(0)
        t.linearEdge = true
        t.setKind(streaming: true, whole: false, glide: nil)
        var edge = StreamEdge.feather
        edge.maskMax = 32
        edge.floor = 22
        edge.shrink = 110
        edge.trail = 16
        edge.accel = 1100
        var bestOpaque: Float = 0
        var failures: [String] = []
        for target: Float in [22.4, 44.8, 67.2, 112.2, 132.2] {
            t.retarget(target)
            for _ in 0..<80 {
                Self.step(&t, edge)
                let opaqueTop = t.h - t.mask
                if opaqueTop + 1e-3 < bestOpaque {
                    failures.append("feather top moved upward (flash!): \(bestOpaque) -> \(opaqueTop) (h=\(t.h), mask=\(t.mask))")
                }
                bestOpaque = max(bestOpaque, opaqueTop)
            }
        }
        #expect(failures.isEmpty, "\(failures.prefix(3))")
    }

    @Test("streaming block jump stays jerk bounded")
    func streamingBlockJumpStaysJerkBounded() {
        var t = GrowTrack.settled(0)
        t.linearEdge = true
        t.setKind(streaming: true, whole: false, glide: nil)
        var edge = StreamEdge.feather
        edge.maskMax = 32
        edge.floor = 22
        edge.shrink = 110
        edge.trail = 18
        edge.accel = 1000
        t.retarget(22.4)
        Self.step(&t, edge, 48)
        t.retarget(67.4) // +45 pt code card mount in a single frame
        var maxStep60: Float = 0
        for _ in 0..<40 {
            let prev = t.h
            Self.step(&t, edge, 4) // 1 frame at 60 fps (4 substeps)
            maxStep60 = max(maxStep60, t.h - prev)
        }
        #expect(maxStep60 < 4.5, "code card mount lurched too hard: \(maxStep60) pt/frame")
    }

    @Test("streaming C^2 zero overshoot and exact pause landing")
    func streamingC2ZeroOvershootAndExactPauseLanding() {
        // 5 tok/s + 3 s pause + single-line "Done." must land at exact 0.000 pt with zero overshoot
        // and zero residual feather.
        var t = GrowTrack.settled(0)
        t.setKind(streaming: true, whole: false, glide: nil)
        let edge = StreamEdge.feather
        t.retarget(22.4)
        var overshoots = 0
        for _ in 0..<720 { // 3 s pause while still streaming
            Self.step(&t, edge)
            if t.h > t.target + 1e-4 { overshoots += 1 }
        }
        #expect(overshoots == 0, "overshoot during pause")
        #expect(abs(t.target - t.h) < 0.05, "paused 1-line reply stalled short: \(t.target - t.h)")
        #expect(t.mask <= 0.01, "paused reply kept stale feather: \(t.mask)")
        // Resume into 300 tok/s burst (+22.4 pt every 45 ms), then end stream.
        for k in 2...12 {
            t.retarget(Float(k) * 22.4)
            for _ in 0..<11 {
                Self.step(&t, edge)
                if t.h > t.target + 1e-4 { overshoots += 1 }
            }
        }
        #expect(overshoots == 0, "overshoot during burst")
        t.setKind(streaming: false, whole: false, glide: nil)
        var frames60 = 0
        while t.moving && frames60 < 60 {
            Self.step(&t, edge, 4)
            frames60 += 1
        }
        #expect(!t.moving, "must settle within 1 s after burst")
        #expect(frames60 <= 12, "landing too slow after burst: \(frames60) frames")
        #expect(t.h == t.target)
        #expect(t.mask == 0.0)
    }

    /// `apply/growth.rs::tests::a_streaming_or_paced_row_never_rides_the_end`.
    @Test("a streaming or paced row never rides the end")
    func aStreamingOrPacedRowNeverRidesTheEnd() {
        let fold: (FoldGlide, Float) = (FoldGlide(spring: Spring(duration: 0.18, bounce: 0.0)), 900.0)
        var g = GrowTrack.settled(640)
        g.setKind(streaming: false, whole: true, glide: fold)
        g.retarget(120)
        _ = g.hideAbove(12)
        #expect(g.currentLift() > 0 && g.ridesFromEnd, "a lifted fold does ride the end")
        g.setKind(streaming: true, whole: false, glide: fold)
        #expect(g.currentLift() > 0 && !g.ridesFromEnd, "a streaming row keeps its lift but never rides the end: \(g)")
        g.setKind(streaming: false, whole: true, glide: fold)
        #expect(g.isPaced && !g.ridesFromEnd, "a row still climbing off its stream never rides the end")
    }

    /// `GrowTrack::ride_up_within` / `stop_at`: the spring's travel is capped at `sweep`.
    @Test("ride up within caps the spring's travel at the sweep")
    func rideUpWithinCapsTheSpringsTravel() {
        let fold: (FoldGlide, Float) = (FoldGlide(spring: Spring(duration: 0.18, bounce: 0.0)), .infinity)
        var g = GrowTrack.settled(28)
        g.setKind(streaming: false, whole: false, glide: fold)
        g.retarget(7028)
        g.rideUpWithin(7000, sweep: growthMaxEndSweep(viewportH: 200))
        let apex = min(Float(200) * 0.55, 320)
        let travel = g.stopAt.map { $0 - g.h }
        #expect(travel.map { abs($0 - apex) < 1e-3 } == true, "the spring stops \(apex) pt on, not \(String(describing: travel))")
        var uncapped = GrowTrack.settled(28)
        uncapped.setKind(streaming: false, whole: false, glide: fold)
        uncapped.retarget(100)
        uncapped.rideUp(50)
        #expect(uncapped.stopAt == 78, "an uncapped ride stops where its rise ends")
    }
}
