import XCTest
@testable import RuneMotion

/// Upstream 84d1f5837 `rune-motion/src/looping_tests.rs`: looping scale and box-shadow keyframes,
/// plus `Sequence::fps` / `ShadowSequence::fps` pacing.
final class Sync3355GraphicsMotionLoopTests: XCTestCase {
    /// `scale_loop_pulses_paces_cools_and_respects_reduced_motion`
    func testScaleLoopPulsesPacesCoolsAndRespectsReducedMotion() {
        let spec = LoopSpec.scale(period: 1.0, delay: 0.0, low: 0.8, high: 1.2)
        var track = LoopTrack(spec: spec, now: 0.0)
        XCTAssertFalse(track.isFinite)
        XCTAssertNil(track.frameInterval())
        XCTAssertEqual(track.scale(at: 0.0, reduced: false)!, 0.8, accuracy: 1e-5)
        XCTAssertEqual(track.scale(at: 0.5, reduced: false)!, 1.2, accuracy: 1e-5)
        XCTAssertEqual(track.scale(at: 1.0, reduced: false)!, 0.8, accuracy: 1e-5)
        XCTAssertEqual(track.scale(at: 0.5, reduced: true)!, 0.8, accuracy: 1e-5)
        let paced = spec.fps(20.0)
        XCTAssertEqual(paced.kind, .scalePaced(low: 0.8, high: 1.2, fps: 20.0))
        XCTAssertEqual(LoopTrack(spec: paced, now: 0.0).frameInterval(), 1.0 / 20.0)
        XCTAssertEqual(paced.fps(Cycle.DISPLAY_RATE), spec)
        track.retime(spec: LoopSpec.scale(period: 2.0, delay: 0.0, low: 0.8, high: 1.2), at: 0.5)
        XCTAssertEqual(track.scale(at: 0.5, reduced: false)!, 1.2, accuracy: 1e-4)
        track.setEnabled(false, at: 0.5)
        XCTAssertEqual(track.scale(at: 2.0, reduced: false)!, 1.0, accuracy: 1e-3)
    }

    /// `shadow_sequence_repeating_release_hold_fps_and_reduced_motion`
    func testShadowSequenceRepeatingReleaseHoldFpsAndReducedMotion() {
        let ring: [ShadowBeat] = [
            ShadowBeat(at: 0.0).offset(0.0, 1.0).blur(2.0).spread(0.0).alpha(0.6),
            ShadowBeat(at: 1.0).offset(0.0, 1.0).blur(12.0).spread(10.0).alpha(0.0).easing(.linear),
        ]
        let seq = ShadowSequence(frames: ring).repeating().fps(24.0)
        let spec = LoopSpec.shadow(seq)
        var track = LoopTrack(spec: spec, now: 0.0)
        XCTAssertFalse(track.isFinite)
        XCTAssertEqual(track.frameInterval(), 1.0 / 24.0)
        let (mid, w) = track.shadowPose(at: 0.5, reduced: false)!
        XCTAssertEqual(mid.blur, 7.0, accuracy: 1e-4)
        XCTAssertEqual(mid.spread, 5.0, accuracy: 1e-4)
        XCTAssertEqual(mid.alpha, 0.3, accuracy: 1e-4)
        XCTAssertEqual(w, 1.0)
        let (red, rw) = track.shadowPose(at: 0.5, reduced: true)!
        XCTAssertEqual(red, ring[0])
        XCTAssertEqual(rw, 1.0)
        track.setEnabled(false, at: 0.5)
        let (_, wCool) = track.shadowPose(at: 2.0, reduced: false)!
        XCTAssertLessThan(wCool, 1e-3)

        let pulse: [Beat] = [
            Beat(at: 0.0).scale(0.8),
            Beat(at: 0.5).scale(1.0).easing(.linear),
            Beat(at: 1.0).scale(0.8).easing(.linear),
        ]
        let pacedSeq = LoopSpec.sequence(MotionSequence(frames: pulse).repeating()).fps(30.0)
        XCTAssertEqual(LoopTrack(spec: pacedSeq, now: 0.0).frameInterval(), 1.0 / 30.0)
        XCTAssertNil(LoopTrack(spec: pacedSeq.fps(0.0), now: 0.0).frameInterval())

        let hold = LoopTrack(spec: .shadow(ShadowSequence(frames: ring)), now: 0.0)
        XCTAssertTrue(hold.isFinite)
        XCTAssertEqual(hold.shadowPose(at: 2.0, reduced: false)!.beat, ring[1])
        XCTAssertEqual(hold.shadowPose(at: 0.5, reduced: true)!.beat, ring[1])

        let rel = LoopTrack(spec: .shadow(ShadowSequence(frames: ring).delay(0.2).release()), now: 0.0)
        XCTAssertTrue(rel.isFinite)
        XCTAssertNil(rel.shadowPose(at: 0.1, reduced: false))
        XCTAssertNotNil(rel.shadowPose(at: 0.7, reduced: false))
        XCTAssertNil(rel.shadowPose(at: 1.5, reduced: false))
        XCTAssertNil(rel.shadowPose(at: 0.7, reduced: true))
    }

    /// `Sequence::fps` / `ShadowSequence::fps` share `normalize_sequence_fps`.
    func testSequenceFpsNormalizes() {
        let beats: [Beat] = [Beat(at: 0.0), Beat(at: 1.0).scale(0.5)]
        XCTAssertEqual(MotionSequence(frames: beats).fps, Cycle.DISPLAY_RATE)
        XCTAssertEqual(MotionSequence(frames: beats).fps(0.25).fps, 1.0)
        XCTAssertEqual(MotionSequence(frames: beats).fps(-3.0).fps, Cycle.DISPLAY_RATE)
        XCTAssertEqual(MotionSequence(frames: beats).fps(.nan).fps, Cycle.DISPLAY_RATE)
        XCTAssertEqual(MotionSequence(frames: beats).fps(48.0).fps, 48.0)
        let ring: [ShadowBeat] = [ShadowBeat(at: 0.0), ShadowBeat(at: 0.5).blur(4.0)]
        XCTAssertEqual(ShadowSequence(frames: ring).fps(.infinity).fps, Cycle.DISPLAY_RATE)
        XCTAssertEqual(ShadowSequence(frames: ring).fps(0.5).fps, 1.0)
        // A sequence loop's own `fps` survives `LoopSpec.sequence` and paces its track.
        let spec = LoopSpec.sequence(MotionSequence(frames: beats).fps(12.0))
        XCTAssertEqual(LoopTrack(spec: spec, now: 0.0).frameInterval(), 1.0 / 12.0)
        // The scale loop reports through `sample` as a neutral opacity.
        let scale = LoopTrack(spec: .scale(period: 1.0, low: 0.5, high: 1.5), now: 0.0)
        XCTAssertEqual(scale.sample(at: 0.3, reduced: false), 1.0)
        XCTAssertNil(scale.shadowPose(at: 0.3, reduced: false))
        XCTAssertNil(LoopTrack(spec: .rotation(period: 1.0), now: 0.0).scale(at: 0.3, reduced: false))
    }

    /// `ShadowSequence::rest` and `sample` clamping.
    func testShadowSequenceRestAndSampleClamp() {
        let frames: [ShadowBeat] = [
            ShadowBeat(at: 0.0).blur(0.0).alpha(1.0),
            ShadowBeat(at: 1.0).offset(4.0, -2.0).blur(8.0).spread(-3.0).alpha(0.5).easing(.linear),
        ]
        let seq = ShadowSequence(frames: frames)
        XCTAssertEqual(seq.duration, 1.0)
        XCTAssertEqual(seq.rest(), frames[1])
        XCTAssertEqual(seq.release().rest(), ShadowBeat(at: 1.0))
        XCTAssertEqual(seq.repeating().rest(), frames[0])
        XCTAssertEqual(seq.sample(elapsed: -1.0), frames[0])
        XCTAssertEqual(seq.sample(elapsed: 5.0), frames[1])
        let half = seq.sample(elapsed: 0.5)
        XCTAssertEqual(half.x, 2.0, accuracy: 1e-5)
        XCTAssertEqual(half.y, -1.0, accuracy: 1e-5)
        XCTAssertEqual(half.blur, 4.0, accuracy: 1e-5)
        XCTAssertEqual(half.spread, -1.5, accuracy: 1e-5)
        XCTAssertEqual(half.alpha, 0.75, accuracy: 1e-5)
        XCTAssertEqual(half.at, 0.5)
        XCTAssertEqual(LoopSpec.shadow(seq.delay(0.25)).delay, 0.25)
        XCTAssertEqual(LoopSpec.shadow(seq).period, 1.0)
    }
}
