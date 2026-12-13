import Testing
@testable import Rune
import RuneMotion

@Suite("Pointer and trackpad velocity estimates")
struct TrackpadVelocityParityTests {
    typealias Track = TrackpadMomentum.VelocityTrack

    @Test(arguments: [0.0, 1e6, 1e9])
    func boundedRingPreservesConstantVelocityAfterWrap(_ epoch: Double) {
        #expect(MemoryLayout<Track>.size == 200)
        var samples = Track(at: epoch, pos: 1e6)
        for index in 1...64 {
            let t = epoch + Double(index) * 0.002
            samples.record(at: t, delta: -3, pos: 1e6 - 3 * Float(index))
            #expect(abs(samples.releaseVelocity(now: t) + 1500) < 1)
        }
        #expect(samples.releaseVelocity(now: epoch + 0.23) == 0)
        samples.record(at: epoch + 0.24, delta: 4, pos: 1e6 + 4)
        #expect(samples.releaseVelocity(now: epoch + 0.24) == 0)
    }

    @Test func ordinaryLeastSquaresRejectsOpposingEndSpikes() {
        var track = Track(at: 0, pos: 4)
        for i in 1...6 { track.record(at: Double(i) * 0.008, delta: i == 1 ? 4 : 8, pos: Float(i) * 8) }
        track.record(at: 0.056, delta: 4, pos: 52)
        #expect(abs(track.releaseVelocity(now: 0.056) - 916.67) < 1)
    }

    @Test(arguments: [Float(1), Float(-1)])
    func liftJitterAndRealReversal(_ direction: Float) {
        var track = Track(at: 0, pos: 0)
        for i in 1...6 { track.record(at: Double(i) * 0.008, delta: direction * 8, pos: direction * Float(i) * 8) }
        track.record(at: 0.052, delta: -direction, pos: direction * 47)
        #expect(direction * track.releaseVelocity(now: 0.054) > 850)
        track.record(at: 0.056, delta: direction, pos: direction * 48)
        for i in 1...4 {
            track.record(at: 0.056 + Double(i) * 0.008, delta: -3 * direction, pos: (48 - 3 * Float(i)) * direction)
        }
        #expect(abs(track.releaseVelocity(now: 0.088) + 375 * direction) < 1)
    }

    @Test func invalidSamplesIgnoredAndCoastsBounded() {
        var track = Track(at: .nan, pos: .infinity)
        track.record(at: 1, delta: 0, pos: 0)
        track.record(at: 1.016, delta: 8, pos: 8)
        track.record(at: 1.016, delta: 8, pos: 16)
        track.record(at: .nan, delta: 2, pos: 18)
        track.record(at: 1.018, delta: .infinity, pos: 8)
        track.record(at: 0.1, delta: 900, pos: 900)
        #expect(track.releaseVelocity(now: .nan) == 0)
        #expect(abs(track.releaseVelocity(now: 1.02) - 1000) < 0.5)
        track.record(at: 1.025, delta: 2000, pos: 2016)
        #expect(track.releaseVelocity(now: 1.026) == 8000)
        track.record(at: 2, delta: 0, pos: 0)
        track.record(at: 2.01, delta: 0.2, pos: 0.2)
        #expect(track.releaseVelocity(now: 2.01) == 0)
    }

    @Test func dragTracksTwoClocksAndIgnoresRepeatedAndInvalidPoints() {
        var drag = DragVelocity(at: 1e6, runtimeAt: 0, externalClock: true)
        for i in 1...24 {
            let time = Double(i) * 0.008
            drag.record(eventTime: 1e6 + time, now: time, delta: Vec2(8 * Float(i), -4 * Float(i)))
        }
        drag.record(eventTime: 1e6 + 0.193, now: 0.193, delta: Vec2(.nan, 0))
        drag.record(eventTime: 1e6 + 0.193, now: 0.193, delta: Vec2(192, -96))
        let steady = drag.velocity(eventTime: nil, now: 0.194)
        #expect(abs(steady.x - 1000) < 1 && abs(steady.y + 500) < 1)
        drag.record(eventTime: 1e6 + 0.196, now: 0.196, delta: Vec2(191, -95))
        let nearLift = drag.velocity(eventTime: 1e6 + 0.198, now: 0.198)
        #expect(nearLift.x > 800 && nearLift.y < -350)
        #expect(drag.velocity(eventTime: nil, now: 0.3) == .zero)
    }
}
