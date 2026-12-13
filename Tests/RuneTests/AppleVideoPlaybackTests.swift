import Foundation
import Testing
@testable import Rune

@Suite("AVPlayer seeks and playback recovery")
struct AppleVideoPlaybackTests {
    typealias P = AppleVideoPlayback

    @Test func frameZeroAndBufferingNeverRestartASecondClip() {
        func check(_ current: Double, _ duration: Double, _ notice: Bool = false,
                   waiting: Bool = false, rate: Float = 0) -> P.PlaybackCheck {
            P.classify(waiting: waiting, paused: rate == 0, rate: rate, didPlayToEnd: notice,
                       current: current, duration: duration)
        }
        #expect(check(0, 65, true, waiting: true) == .running)
        #expect(check(0, 65, true, rate: 1) == .running)
        #expect(check(0, 65, true) == .resume)
        #expect(check(12, 65) == .resume)
        #expect(check(64.5, 65) == .resume)
        #expect(check(64.95, 65) == .ended)
        #expect(check(0.95, 1) == .ended)
        #expect(check(0, 0.05, true) == .ended)
        #expect(check(60, 65, true) == .ended)
        #expect(!P.nearClipEnd(.nan, duration: 10))
        #expect(!P.nearClipEnd(120, duration: .infinity))
        #expect(P.resumeDue(last: nil, now: 0))
        #expect(!P.resumeDue(last: 0, now: 0.099))
        #expect(P.resumeDue(last: 0, now: 0.1))
    }

    @Test func onlyCurrentExactSeekRetriesAndPublishesAFloor() {
        var seek: P.PendingSeek? = .init(seq: 2, target: 25, exact: true, started: 1, playAfter: 1.5)
        func done(_ seq: UInt64, _ current: Double, _ finished: Bool) -> P.SeekDecision {
            P.resolveSeek(&seek, seq: seq, finished: finished, current: current,
                          duration: 10, frameDuration: 1.0 / 30, now: 4)
        }
        #expect(done(1, 0, false) == .ignore)
        #expect(seek?.retries == 0)
        for (i, current) in [10.0, 9.8, .nan].enumerated() {
            #expect(done(2, current, i > 0) == .retry(seq: 2, target: 10, exact: true))
            #expect(seek?.started == 4 && seek?.retries == i + 1)
        }
        #expect(done(2, 8, true) == .done(playAfter: 1.5, floor: 10, drifted: true))
        #expect(seek == nil)
        #expect(done(2, 10, true) == .ignore)
        seek = .init(seq: 3, target: 7, exact: false, started: 3, playAfter: nil)
        #expect(done(3, 5.5, true) == .done(playAfter: nil, floor: 5.5, drifted: false))
        seek = .init(seq: 4, target: 7, exact: true, started: 3, playAfter: 1)
        #expect(done(4, 6.96, true) == .done(playAfter: 1, floor: 7, drifted: false))
        seek = .init(seq: 5, target: 6, exact: true, started: 3, playAfter: nil)
        #expect(P.expireSeek(&seek, now: 4.99) == nil)
        #expect(P.expireSeek(&seek, now: 5) == .init(playAfter: nil, floor: 6, exact: true))
        #expect(seek == nil)
    }

    @Test func exactFloorSurvivesPrerollAndUnresolvedSeeksCanUnlockEarly() throws {
        #expect(P.PlaybackFloor(target: .nan, allowEarlyUnlock: true) == nil)
        #expect(P.PlaybackFloor(target: 0, allowEarlyUnlock: false) == nil)
        for early in [false, true] {
            var floor = try #require(P.PlaybackFloor(target: 8, allowEarlyUnlock: early))
            #expect(floor.noteFrame(.infinity) == false)
            #expect(floor.noteFrame(5) == false)
            #expect(floor.noteFrame(5.2) == false)
            #expect(floor.noteFrame(4.1) == false)
            #expect(floor.noteFrame(5.2) == false)
            #expect(floor.noteFrame(5.4) == early)
            #expect(floor.noteFrame(8) == true)
            #expect(!floor.caughtUp(raw: 7.9, current: 8))
            #expect(!floor.caughtUp(raw: 8, current: nil))
            #expect(floor.caughtUp(raw: 8, current: 8.1))
        }
    }

    @Test func negativeCrossingsAndALaggingVideoOutputNeverRewindTheClock() {
        #expect(P.useCurrentForQuery(raw: -1, current: 3, playing: false))
        #expect(P.useCurrentForQuery(raw: 2, current: 3, playing: true))
        #expect(!P.useCurrentForQuery(raw: 2, current: 3, playing: false))
        #expect(!P.useCurrentForQuery(raw: nil, current: .nan, playing: true))
        #expect(P.frameTime(raw: -1, current: 2, playing: false, floor: 10) == 2)
        #expect(P.frameTime(raw: 1, current: 2, playing: false, floor: 10) == 1)
        #expect(P.frameTime(raw: 1, current: 2, playing: true, floor: 10) == 10)
        #expect(P.frameTime(raw: 3, current: 2, playing: true, floor: 1) == 3)
        #expect(P.frameTime(raw: .nan, current: .infinity, playing: true, floor: nil) == 0)
        #expect(P.recreateResumeTime(control: 8, current: 3, floor: 7, shown: 6) == 8)
        #expect(P.recreateResumeTime(control: 1, current: -1, floor: 7, shown: 8.1) == 8.1)
    }

    private func sample(_ now: Double, current: Double = 0, raw: Double? = nil, local: Bool = true,
                        rate: Float = 1, pip: Bool = false, duration: Double = 71) -> P.StallSample {
        .init(isLocalVideo: local, desiredRate: rate, current: current, rawItemTime: raw,
              duration: duration, didPlayToEnd: false, pipActive: pip, now: now)
    }

    @Test func stalledLocalVideoNudgesThenRebuildsAtMostTwice() {
        var state = P.StallTracker()
        state.noteStart(current: 0, now: 0)
        #expect(state.observe(sample(0.1)) == .none)
        #expect(state.observe(sample(0.2)) == .nudge)
        #expect(state.observe(sample(0.3)) == .none)
        #expect(state.observe(sample(0.65)) == .recreate)
        #expect(state.recreates == 1)
        state.noteStart(current: 0, now: 1)
        #expect(state.observe(sample(1.7)) == .recreate)
        #expect(state.recreates == 2)
        state.noteStart(current: 0, now: 2)
        #expect(state.observe(sample(2.25)) == .nudge)
        #expect(state.observe(sample(5)) == .none)
        #expect(state.observe(sample(6, current: 0.3)) == .none)
        #expect(state.recreates == 0)
        state.setRecreates(100)
        #expect(state.recreates == 2)
        state.notePaused()
        #expect(state.recreates == 0)
    }

    @Test func stallDeadlinesScaleWithRateAndIgnoreRemoteOrFinishedPlayers() {
        var state = P.StallTracker()
        state.noteStart(current: 1, now: 0)
        #expect(state.observe(sample(0.2, current: 1, rate: 0.5)) == .none)
        #expect(state.observe(sample(0.4, current: 1, rate: 0.5)) == .nudge)
        #expect(state.observe(sample(0.65, current: 1, rate: 0.5)) == .none)
        #expect(state.observe(sample(1.3, current: 1, rate: 0.5)) == .recreate)
        state.noteStart(current: 0, now: 2)
        #expect(state.observe(sample(10, local: false)) == .none)
        #expect(state.observe(sample(11, duration: 0.05)) == .none)
        #expect(state.observe(sample(12, current: 70.95)) == .none)
        #expect(state.observe(sample(13, rate: 0)) == .none)
        #expect(state.observe(sample(14, current: .nan)) == .none)
    }

    @Test func prerollCanProgressBeforeTheRequestedTimeButNotForever() {
        var state = P.StallTracker()
        state.noteStart(current: 30, now: 0)
        for i in 0..<40 {
            let time = Double(i) / 10
            #expect(state.observe(sample(time, current: 30, raw: time - 0.5)) == .none)
        }
        #expect(state.observe(sample(4.2, current: 30, raw: 4)) == .nudge)
        #expect(state.observe(sample(5, current: 30, raw: 5)) == .recreate)
    }

    @Test func pictureInPictureAndTheFirstInlineFrameResetStallObservation() {
        var state = P.StallTracker()
        state.noteStart(current: 0, now: 0)
        #expect(state.observe(sample(5, pip: true)) == .none)
        #expect(state.observe(sample(15, pip: true)) == .none)
        #expect(state.observe(sample(25)) == .none)
        #expect(state.observe(sample(25.25)) == .nudge)
        #expect(state.observe(sample(25.75)) == .recreate)
    }
}
