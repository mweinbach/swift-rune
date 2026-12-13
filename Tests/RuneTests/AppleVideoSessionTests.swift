import Testing
@testable import Rune

@Suite("AVPlayer transport and parking")
struct AppleVideoSessionTests {
    @Test func aFrameZeroPauseOnAnotherPlayerCannotRestartTheFirstLoop() {
        var first = AppleVideoSession()
        #expect(first.setRate(1, current: 4.2, now: 0) == .start(1))
        first.noteFrame(4.2, now: 0.02)
        #expect(first.setRate(0, current: 4.2, now: 0.03) == .pause)

        var second = AppleVideoSession()
        #expect(second.setRate(1, current: 0, now: 0) == .start(1))
        second.didPlayToEnd = true
        for t in [0.08, 0.11, 0.18, 0.22] {
            let action = second.inspect(waiting: false, paused: true, rate: 0,
                                        current: 0, duration: 120, localVideo: true, pip: .detached, now: t)
            #expect(action == ((t == 0.11 || t == 0.22) ? .start(1) : .none))
        }
        #expect(!second.didPlayToEnd)
        #expect(second.stalls.recreates == 0)
        #expect(first.desiredRate == 0)
        #expect(first.shownSinceSeek == 4.2)
        #expect(first.inspect(waiting: false, paused: true, rate: 0, current: 4.2, duration: 120,
                              localVideo: true, pip: .detached, now: 1) == .none)
        second.didPlayToEnd = true
        #expect(second.inspect(waiting: false, paused: true, rate: 0, current: 119.8, duration: 120,
                               localVideo: true, pip: .detached, now: 119.8) == .ended)
    }

    @Test func deferredPlaybackBelongsOnlyToTheNewestSeekAndTracksRateChanges() {
        var session = AppleVideoSession()
        #expect(session.seek(to: 9.5, exact: true, playAfter: nil, now: 0) == .seek(seq: 1, at: 9.5, exact: true))
        #expect(session.setRate(1, current: 0, now: 0.01) == .none)
        #expect(session.pendingSeek?.playAfter == 1)
        #expect(session.frameTime(raw: 0, current: 0) == 9.5)
        #expect(session.seek(to: 12, exact: true, playAfter: 1, now: 0.02) == .seek(seq: 2, at: 12, exact: true))
        #expect(session.setRate(1.5, current: 0, now: 0.03) == .none)
        #expect(session.seekDone(seq: 1, finished: true, current: 9.5, duration: 60, frameDuration: 0.04,
                                 stillPlaying: true, now: 0.04) == .none)
        #expect(session.pendingSeek?.target == 12)
        #expect(session.seekDone(seq: 2, finished: true, current: 11.2, duration: 60, frameDuration: 0.04,
                                 stillPlaying: true, now: 0.05) == .seek(seq: 2, at: 12, exact: true))
        #expect(session.seekDone(seq: 2, finished: true, current: 12, duration: 60, frameDuration: 0.04,
                                 stillPlaying: true, now: 0.06) == .start(1.5))
        #expect(session.frameTime(raw: 0, current: 0) == 12)
        session.noteFrame(11.9, now: 0.07)
        #expect(session.frameTime(raw: 11.9, current: 11.9) == 12)
        session.noteFrame(12.1, now: 0.10)
        #expect(session.floor == nil)
        #expect(session.frameTime(raw: 12.1, current: 12.15) == 12.15)
        _ = session.seek(to: 4, exact: true, playAfter: 1.5, now: 1)
        #expect(session.setRate(0, current: 12.15, now: 1.01) == .pause)
        #expect(session.pendingSeek?.playAfter == nil)
        #expect(session.seekDone(seq: 3, finished: true, current: 4, duration: 60, frameDuration: nil,
                                 stillPlaying: false, now: 1.1) == .none)
        #expect(session.desiredRate == 0)
        #expect(session.frameTime(raw: 4, current: 4) == 4)
    }

    @Test func timeoutsAvoidBlockingPlaybackAndLateCompletionsCannotUndoAStep() {
        var session = AppleVideoSession()
        _ = session.seek(to: 9, exact: false, playAfter: 1.25, now: 0)
        #expect(session.expireSeek(current: 7, now: 1.999) == .none)
        #expect(session.expireSeek(current: 7, now: 2) == .start(1.25))
        #expect(session.floor?.target == 7)
        #expect(session.floor?.allowEarlyUnlock == true)
        #expect(session.pendingSeek == nil)
        _ = session.seek(to: 9, exact: true, playAfter: 1, now: 3)
        #expect(session.expireSeek(current: 7, now: 5) == .start(1))
        #expect(session.floor?.target == 9)
        session.noteFrame(7, now: 5.01)
        session.noteFrame(7.1, now: 5.02)
        session.noteFrame(7.2, now: 5.03)
        #expect(session.floor == nil)
        _ = session.seek(to: 7.4, exact: true, playAfter: 1, now: 6)
        session.beginStep()
        #expect(session.pendingSeek == nil)
        #expect(session.seekDone(seq: 3, finished: true, current: 7.4, duration: 60, frameDuration: nil,
                                 stillPlaying: true, now: 6.05) == .none)
        #expect(session.desiredRate == 0)
        #expect(session.shownSinceSeek == nil)
    }

    @Test func stallRecoveryRestartsAtTheLatestFrameAndRespectsFloatingPlayback() {
        for waiting in [true, false] {
            var session = AppleVideoSession()
            #expect(session.setRate(1, current: 12, now: 0) == .start(1))
            session.noteFrame(12.1, now: 0.01)
            #expect(session.inspect(waiting: waiting, paused: false, rate: 1, current: 12, duration: 60,
                                    localVideo: true, pip: .detached, now: 0.22) == .start(1))
            #expect(session.inspect(waiting: waiting, paused: false, rate: 1, current: 12, duration: 60,
                                    localVideo: true, pip: .detached, now: 0.7) == .recreate(at: 12.1))
            #expect(session.stalls.recreates == 1)
            #expect(session.inspect(waiting: waiting, paused: false, rate: 1, current: 12, duration: 60,
                                    localVideo: true, pip: .active(possible: true), now: 4) == .none)
            #expect(session.inspect(waiting: waiting, paused: false, rate: 1, current: 12, duration: 60,
                                    localVideo: true, pip: .detached, now: 7) == .none)
            session.adoptedPiPTransport(.pause, current: 12, now: 7.1)
            #expect(session.desiredRate == 0)
            #expect(session.stalls.recreates == 0)
            session.adoptedPiPTransport(.play(rate: 1.25), current: 12, now: 7.2)
            #expect(session.desiredRate == 1.25)
            #expect(session.lastResume == 7.2)
        }
    }

    @Test func abandonedPausedSeekingAndLoadingAreReclaimableUnlessPinned() {
        var session = AppleVideoSession()
        var settle = VideoPhases.Settle()
        func canRelease(_ t: Double, playing: Bool = false, audio: Bool = false, loading: Bool = false,
                        pending: Bool = false, pip: ApplePiP.Phase = .detached) -> Bool {
            session.evictable(playing: playing, hasPlayer: true, isAudio: audio, loading: loading,
                              pendingControl: pending, settle: settle, pip: pip, now: t)
        }
        #expect(canRelease(0, loading: true, pending: true))
        #expect(!canRelease(0, playing: true))
        #expect(!canRelease(0, audio: true, loading: true))
        #expect(!canRelease(0, loading: true, pip: .active(possible: true)))
        #expect(!canRelease(0, pending: true))
        settle.seek(to: 4, exact: true, now: 0)
        #expect(!canRelease(0))
        #expect(!canRelease(2))
        #expect(canRelease(2.001))
        _ = session.seek(to: 4, exact: true, playAfter: 1, now: 0)
        _ = session.setRate(0, current: 2, now: 0.01)
        #expect(canRelease(0.1))
        #expect(!canRelease(0.1, pip: .starting(cancel: false)))
        settle.snap(attempt: AttemptToken(), to: 5, frames: 1, now: 0)
        #expect(!canRelease(0.1))
        #expect(canRelease(2.001))
        #expect(!canRelease(2.001, pip: .preparing(startWhenPossible: true)))
        settle.clear()
        #expect(canRelease(2.01, audio: true))
    }

    @Test func aSecondVideoDrainsOnlyOtherEvictablePausedVideos() {
        let session = AppleVideoSession()
        var pendingSeek = VideoPhases.Settle()
        pendingSeek.seek(to: 0.5, exact: true, now: 0)
        func action(active: Bool = false, keepActive: Bool = false, playing: Bool = false,
                    loaded: Bool = true, audio: Bool = false, loading: Bool = false,
                    seeking: Bool = false, pip: ApplePiP.Phase = .detached) -> AppleVideoSession.ParkingAction {
            session.parkedAction(active: active, keepActive: keepActive, playing: playing,
                                 hasPlayer: loaded, isAudio: audio, loading: loading, pendingControl: false,
                                 settle: seeking ? pendingSeek : .init(), pip: pip, now: 0.1)
        }
        #expect(action(active: true) == .unpark)
        #expect(action(active: true, keepActive: true) == .keep)
        #expect(action() == .release)
        #expect(action(loading: true) == .release)
        #expect(action(seeking: true) == .keep)
        #expect(action(audio: true) == .keep)
        #expect(action(playing: true, audio: true) == .unpark)
        #expect(action(playing: true) == .unpark)
        #expect(action(loaded: false) == .unpark)
        #expect(action(pip: .active(possible: true)) == .unpark)
        var control = VideoPhases.PhaseControl()
        control.open(.success(.init(duration: 1, size: (64, 36), frame: 1.0 / 30.0, sound: false)))
        _ = VideoPhases.phaseStep(&control, .playerMade(created: 0))
        _ = VideoPhases.phaseStep(&control, .item(.ready, now: 0))
        _ = VideoPhases.phaseStep(&control, .framed(shown: 0.5))
        control.time = 0.5
        _ = VideoPhases.phaseStep(&control, .parked)
        #expect(control.state == .ready)
        #expect(control.time == 0.5)
        #expect(control.presented == 0.5)
        #expect(control.duration == 1)
        #expect(control.size?.0 == 64 && control.size?.1 == 36)
        #expect(!control.stage.hasPlayer)
    }
}
