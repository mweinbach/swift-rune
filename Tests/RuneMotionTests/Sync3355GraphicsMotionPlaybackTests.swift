// Port of upstream `crates/rune-motion/src/rate_tests.rs` (d2a6e65a9) and
// `crates/rune-motion/src/playback_tests.rs` (2ba27b264).

import XCTest
@testable import RuneMotion

final class Sync3355GraphicsMotionPlaybackTests: XCTestCase {
    private func hashOf<T: Hashable>(_ v: T) -> Int {
        var h = Hasher()
        v.hash(into: &h)
        return h.finalize()
    }

    private func near(_ a: Double, _ b: Double, _ eps: Double = 1e-9, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertLessThan(abs(a - b), eps, "\(a) != \(b)", file: file, line: line)
    }

    // MARK: rate_tests.rs

    func testAnimRateDefaultsNormalizesAndComputesSteps() {
        XCTAssertEqual(AnimRate.iconDefault.fps, 30.0)
        XCTAssertFalse(AnimRate.iconDefault.isDisplayRate)
        XCTAssertEqual(AnimRate.iconDefault.stepSecs, 1.0 / 30.0)

        XCTAssertEqual(AnimRate.displayRate.fps, Cycle.DISPLAY_RATE)
        XCTAssertTrue(AnimRate.displayRate.isDisplayRate)
        XCTAssertNil(AnimRate.displayRate.stepSecs)

        for raw: Float in [Cycle.DISPLAY_RATE, -0.0, -12.0, .nan, .infinity, -.infinity] {
            let r = AnimRate.fromFps(raw)
            XCTAssertEqual(r, AnimRate.displayRate, "raw \(raw) normalizes to DISPLAY_RATE")
            XCTAssertTrue(r.isDisplayRate)
            XCTAssertNil(r.stepSecs)
            XCTAssertEqual(hashOf(r), hashOf(AnimRate.displayRate))
        }

        for small: Float in [1e-30, 0.25, 0.99, 1.0] {
            let r = AnimRate.fromFps(small)
            XCTAssertEqual(r.fps, 1.0, "small positive \(small) clamps to 1.0 Hz")
            XCTAssertEqual(r.stepSecs, 1.0)
        }

        for hz: Float in [12.0, 30.0, 60.0, 120.0] {
            let r = AnimRate(fps: hz)
            XCTAssertEqual(r.fps, hz)
            XCTAssertFalse(r.isDisplayRate)
            XCTAssertEqual(r.stepSecs, 1.0 / Double(hz))
        }
    }

    // MARK: playback_tests.rs

    func testPlaybackBuildersNormalizeAndHashCanonically() {
        XCTAssertEqual(AnimPlayback(), AnimPlayback.auto)
        XCTAssertTrue(AnimPlayback.auto.isAuto)
        XCTAssertFalse(AnimPlayback.play().isAuto)
        XCTAssertTrue(AnimPlayback.play().isPlaying)
        XCTAssertTrue(AnimPlayback.paused().isPaused)

        XCTAssertEqual(AnimPlayback.progress(-0.5).explicitProgress, 0.0)
        XCTAssertEqual(AnimPlayback.progress(1.5).explicitProgress, 1.0)
        XCTAssertEqual(AnimPlayback.progress(.nan).explicitProgress, 0.0)
        XCTAssertEqual(AnimPlayback.progress(.infinity).explicitProgress, 1.0)
        XCTAssertEqual(AnimPlayback.progress(-.infinity).explicitProgress, 0.0)
        XCTAssertEqual(hashOf(AnimPlayback.progress(-0.0)), hashOf(AnimPlayback.progress(0.0)))

        XCTAssertEqual(AnimPlayback.seconds(-1.0).explicitSeconds, 0.0)
        XCTAssertEqual(AnimPlayback.seconds(.nan).explicitSeconds, 0.0)
        XCTAssertEqual(AnimPlayback.seconds(0.75).explicitSeconds, 0.75)
        XCTAssertEqual(hashOf(AnimPlayback.seconds(-0.0)), hashOf(AnimPlayback.seconds(0.0)))

        XCTAssertEqual(AnimPlayback.play().speed(.nan).speedFactor, 1.0)
        XCTAssertEqual(AnimPlayback.play().speed(-0.0).speedFactor.bitPattern, Float(0.0).bitPattern)
        XCTAssertEqual(AnimPlayback.play().speed(2.0).reverse().speedFactor, -2.0)
        XCTAssertEqual(AnimPlayback.play().speed(0.0).reverse().speedFactor, -1.0)
        XCTAssertEqual(AnimPlayback.play().speed(2.5).reversed(true).speedFactor, -2.5)
        XCTAssertEqual(AnimPlayback.play().speed(-2.5).reversed(false).speedFactor, 2.5)
        XCTAssertEqual(hashOf(AnimPlayback.play().speed(-0.0)), hashOf(AnimPlayback.play().speed(0.0)))

        XCTAssertEqual(AnimPlayback.play().resolveLoop(isIndefinite: false), .once)
        XCTAssertEqual(AnimPlayback.play().resolveLoop(isIndefinite: true), .loop)
        XCTAssertEqual(AnimPlayback.play().once().resolveLoop(isIndefinite: true), .once)
        XCTAssertEqual(AnimPlayback.play().looping().resolveLoop(isIndefinite: false), .loop)
        XCTAssertEqual(AnimPlayback.play().pingPong().resolveLoop(isIndefinite: false), .pingPong)
    }

    func testOnceForwardAndMidFlightReverseAndPauseResume() {
        var clock = PlaybackClock()
        let dur = 1.0

        let s0 = clock.advance(.play().once(), duration: dur, isIndefinite: false, now: 10.0, reducedMotion: false)
        near(s0.sampleT, 0.0)
        XCTAssertTrue(s0.advancing)
        XCTAssertEqual(s0.velocity, 1.0)

        let s1 = clock.advance(.play().once(), duration: dur, isIndefinite: false, now: 10.4, reducedMotion: false)
        near(s1.sampleT, 0.4)
        XCTAssertTrue(s1.advancing)

        let s2 = clock.advance(.paused(), duration: dur, isIndefinite: false, now: 10.5, reducedMotion: false)
        near(s2.sampleT, 0.5)
        XCTAssertFalse(s2.advancing)

        let s3 = clock.advance(.paused(), duration: dur, isIndefinite: false, now: 15.0, reducedMotion: false)
        near(s3.sampleT, 0.5)
        XCTAssertFalse(s3.advancing)

        let rev = AnimPlayback.play().once().speed(-2.0)
        let s4 = clock.advance(rev, duration: dur, isIndefinite: false, now: 15.0, reducedMotion: false)
        near(s4.sampleT, 0.5)
        XCTAssertTrue(s4.advancing)
        XCTAssertEqual(s4.velocity, -2.0)

        let s5 = clock.advance(rev, duration: dur, isIndefinite: false, now: 15.1, reducedMotion: false)
        near(s5.sampleT, 0.3)
        XCTAssertTrue(s5.advancing)

        let s6 = clock.advance(rev, duration: dur, isIndefinite: false, now: 15.3, reducedMotion: false)
        near(s6.sampleT, 0.0)
        XCTAssertFalse(s6.advancing)

        let s7 = clock.advance(.play().once().restart(1), duration: dur, isIndefinite: false, now: 16.0, reducedMotion: false)
        near(s7.sampleT, 0.0)
        XCTAssertTrue(s7.advancing)

        let s8 = clock.advance(.play().once().restart(1), duration: dur, isIndefinite: false, now: 17.5, reducedMotion: false)
        near(s8.sampleT, 1.0)
        XCTAssertFalse(s8.advancing)
        XCTAssertTrue(s8.holdEnd)

        let s9 = clock.advance(.play().once().reverse().restart(1), duration: dur, isIndefinite: false, now: 17.5, reducedMotion: false)
        near(s9.sampleT, 1.0)
        XCTAssertTrue(s9.advancing)
        XCTAssertTrue(s9.holdEnd)

        let s10 = clock.advance(.play().once().reverse().restart(1), duration: dur, isIndefinite: false, now: 17.75, reducedMotion: false)
        near(s10.sampleT, 0.75)
        XCTAssertTrue(s10.advancing)
    }

    func testLoopAndPingPongForwardAndReverse() {
        let dur = 1.0

        var c = PlaybackClock()
        let lp = AnimPlayback.play().looping().speed(2.0)
        near(c.advance(lp, duration: dur, isIndefinite: false, now: 0.0, reducedMotion: false).sampleT, 0.0)
        near(c.advance(lp, duration: dur, isIndefinite: false, now: 0.3, reducedMotion: false).sampleT, 0.6)
        let wrap = c.advance(lp, duration: dur, isIndefinite: false, now: 0.7, reducedMotion: false)
        near(wrap.sampleT, 0.4)
        XCTAssertTrue(wrap.advancing)

        var cr = PlaybackClock()
        let revLp = AnimPlayback.play().looping().reverse()
        let r0 = cr.advance(revLp, duration: dur, isIndefinite: false, now: 0.0, reducedMotion: false)
        near(r0.sampleT, 1.0)
        XCTAssertTrue(r0.holdEnd)
        near(cr.advance(revLp, duration: dur, isIndefinite: false, now: 0.25, reducedMotion: false).sampleT, 0.75)
        near(cr.advance(revLp, duration: dur, isIndefinite: false, now: 1.25, reducedMotion: false).sampleT, 0.75)

        var pp = PlaybackClock()
        let mode = AnimPlayback.play().pingPong()
        near(pp.advance(mode, duration: dur, isIndefinite: false, now: 0.0, reducedMotion: false).sampleT, 0.0)
        near(pp.advance(mode, duration: dur, isIndefinite: false, now: 0.5, reducedMotion: false).sampleT, 0.5)
        let apex = pp.advance(mode, duration: dur, isIndefinite: false, now: 1.0, reducedMotion: false)
        near(apex.sampleT, 1.0)
        XCTAssertTrue(apex.holdEnd)
        XCTAssertEqual(apex.velocity, -1.0)
        let back = pp.advance(mode, duration: dur, isIndefinite: false, now: 1.5, reducedMotion: false)
        near(back.sampleT, 0.5)
        XCTAssertEqual(back.velocity, -1.0)
        let trough = pp.advance(mode, duration: dur, isIndefinite: false, now: 2.0, reducedMotion: false)
        near(trough.sampleT, 0.0)
        XCTAssertEqual(trough.velocity, 1.0)
        near(pp.advance(mode, duration: dur, isIndefinite: false, now: 2.25, reducedMotion: false).sampleT, 0.25)

        let peeked = pp.peek(mode, duration: dur, isIndefinite: false, now: 2.75, reducedMotion: false)
        near(peeked.sampleT, 0.75)
        near(pp.position, 0.25)
    }

    func testReducedMotionPausesAutomaticPlayButHonorsExplicitSeeksAndOptionalSnap() {
        let dur = 0.8
        var c = PlaybackClock()

        let p = c.advance(.play(), duration: dur, isIndefinite: false, now: 1.0, reducedMotion: true)
        XCTAssertEqual(p.sampleT, 0.0)
        XCTAssertFalse(p.advancing)

        let snapFwd = c.advance(.play().once().snapOnReducedMotion(true), duration: dur, isIndefinite: false, now: 1.5, reducedMotion: true)
        near(snapFwd.sampleT, 0.8)
        XCTAssertFalse(snapFwd.advancing)
        XCTAssertTrue(snapFwd.holdEnd)

        let snapRev = c.advance(.play().once().reverse().snapOnReducedMotion(true), duration: dur, isIndefinite: false, now: 2.0, reducedMotion: true)
        XCTAssertEqual(snapRev.sampleT, 0.0)
        XCTAssertFalse(snapRev.advancing)

        let snapLoop = c.advance(.play().looping().snapOnReducedMotion(true), duration: dur, isIndefinite: false, now: 2.5, reducedMotion: true)
        XCTAssertEqual(snapLoop.sampleT, 0.0)
        XCTAssertFalse(snapLoop.advancing)

        let seekP = c.advance(.progress(0.5), duration: dur, isIndefinite: false, now: 3.0, reducedMotion: true)
        near(seekP.sampleT, 0.4)
        XCTAssertFalse(seekP.advancing)

        let seekS = c.advance(.seconds(0.25), duration: dur, isIndefinite: false, now: 3.5, reducedMotion: true)
        near(seekS.sampleT, 0.25)
        XCTAssertFalse(seekS.advancing)
    }

    func testTransitionsFromAutoAndExplicitSeekAndZeroSpeedOrDuration() {
        let dur = 1.0

        // Auto finite -> Pause -> Reverse is continuous.
        var c = PlaybackClock()
        let a0 = c.advance(.auto, duration: dur, isIndefinite: false, now: 5.0, reducedMotion: false)
        near(a0.sampleT, 0.0)
        XCTAssertTrue(a0.advancing)
        let a1 = c.advance(.auto, duration: dur, isIndefinite: false, now: 5.3, reducedMotion: false)
        near(a1.sampleT, 0.3)
        let p = c.advance(.paused(), duration: dur, isIndefinite: false, now: 5.4, reducedMotion: false)
        near(p.sampleT, 0.4)
        XCTAssertFalse(p.advancing)
        let r = c.advance(.play().once().reverse(), duration: dur, isIndefinite: false, now: 5.6, reducedMotion: false)
        near(r.sampleT, 0.4)
        XCTAssertTrue(r.advancing)
        let r2 = c.advance(.play().once().reverse(), duration: dur, isIndefinite: false, now: 5.8, reducedMotion: false)
        near(r2.sampleT, 0.2)

        // Explicit seek -> Play continues from sought position.
        var s = PlaybackClock()
        let sk = s.advance(.progress(0.6), duration: dur, isIndefinite: false, now: 1.0, reducedMotion: false)
        near(sk.sampleT, 0.6, 1e-6)
        XCTAssertFalse(sk.advancing)
        let go = s.advance(.play().once(), duration: dur, isIndefinite: false, now: 2.0, reducedMotion: false)
        near(go.sampleT, 0.6, 1e-6)
        XCTAssertTrue(go.advancing)
        let go2 = s.advance(.play().once(), duration: dur, isIndefinite: false, now: 2.2, reducedMotion: false)
        near(go2.sampleT, 0.8, 1e-6)

        // Zero speed holds position and does not advance.
        let z = s.advance(.play().speed(0.0), duration: dur, isIndefinite: false, now: 3.0, reducedMotion: false)
        XCTAssertFalse(z.advancing)
        XCTAssertEqual(z.velocity, 0.0)

        // Zero-duration clip stays finite and non-advancing; explicit seconds still works.
        var zc = PlaybackClock()
        let zd = zc.advance(.play().looping(), duration: 0.0, isIndefinite: true, now: 1.0, reducedMotion: false)
        XCTAssertEqual(zd.sampleT, 0.0)
        XCTAssertFalse(zd.advancing)
        let zs = zc.advance(.seconds(0.5), duration: 0.0, isIndefinite: false, now: 2.0, reducedMotion: false)
        near(zs.sampleT, 0.5)
        XCTAssertFalse(zs.advancing)
    }
}
