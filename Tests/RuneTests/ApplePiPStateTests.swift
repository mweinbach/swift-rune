import Foundation
import Testing
@testable import Rune

@Suite("AVKit picture in picture")
struct ApplePiPStateTests {
    typealias P = ApplePiP

    @Test func entryRequiresVideoPlaybackSupportAndReadiness() {
        for kind in [MediaKind.video, .audio] {
            for playback in [false, true] {
                for supported in [false, true] {
                    for failed in [false, true] {
                        for phase in [P.Phase.ready, .detached, .preparing(startWhenPossible: true),
                                      .active(possible: false), .starting(cancel: false)] {
                            let result = phase.canEnter(kind: kind, playbackEnabled: playback,
                                                        failed: failed, supported: supported)
                            let allowed = phase == .ready || phase == .starting(cancel: false)
                            #expect(result == (kind == .video && playback && supported && !failed && allowed))
                        }
                    }
                }
            }
        }
    }

    @Test func activeStateFollowsDelegateAcknowledgementsAndRestoration() {
        let slot = P.Slot()
        #expect(!slot.isInterested && !slot.phase.isActive && !slot.phase.pinsPlayer)
        slot.markInterested()
        #expect(slot.isInterested)
        #expect(slot.step(.attached(possible: true)).array == [.wakeViews])
        #expect(slot.phase == .ready)
        #expect(slot.step(.requestStart).array == [.unpark, .resetStall, .startController])
        #expect(!slot.phase.isActive && slot.phase.pinsPlayer)
        #expect(slot.step(.didStart).array == [.unpark, .resetStall, .wakeViews])
        #expect(slot.phase.isActive)
        #expect(slot.step(.didStart).isEmpty)
        #expect(slot.step(.possibleChanged(false)).array == [.wakeViews])
        #expect(slot.phase == .active(possible: false))
        #expect(slot.step(.requestStop).array == [.stopController])
        #expect(slot.phase.isActive && !slot.phase.canEnter)
        #expect(slot.step(.restoreUI).array == [.wakeViews])
        #expect(slot.step(.requestStop).isEmpty && slot.step(.stopTimedOut).isEmpty)
        #expect(slot.step(.didStop(possible: true)).array == [.syncPlayback, .resetStall, .maybePark, .wakeViews])
        #expect(slot.phase == .ready)
        #expect(slot.step(.detached).array == [.wakeViews])
        #expect(slot.step(.didStop(possible: false)).isEmpty)
        #expect(slot.phase == .detached)
    }

    @Test func unacknowledgedStopsRetryAndOnlyTheCurrentEpochMayRecycle() {
        let slot = P.Slot()
        #expect(!slot.armStopFallback(epoch: 0))
        for _ in 0..<3 {
            _ = slot.step(.didStart)
            #expect(slot.step(.requestStop).array == [.stopController])
            let epoch = slot.stopEpoch
            #expect(slot.armStopFallback(epoch: epoch))
            #expect(slot.step(.requestStop).array == [.stopController])
            #expect(!slot.armStopFallback(epoch: epoch))
            #expect(slot.step(.stopTimedOut).array == [.recycleController])
            #expect(slot.step(.willStop).isEmpty)
            #expect(slot.step(.requestStop).isEmpty)
            #expect(slot.step(.stopTimedOut).isEmpty)
            _ = slot.step(.didStop(possible: true))
            #expect(slot.stopEpoch != epoch && !slot.armStopFallback(epoch: epoch))
        }
    }

    @Test func deferredStartAndCancellationNeverShowAnOptimisticActiveState() {
        let slot = P.Slot()
        #expect(slot.step(.attached(possible: false)).isEmpty)
        #expect(slot.step(.requestStart).array == [.unpark])
        #expect(slot.phase.pinsPlayer && !slot.phase.suppressesStallRecovery)
        #expect(slot.step(.requestStart).isEmpty)
        #expect(slot.step(.requestStop).array == [.maybePark])
        #expect(!slot.phase.pinsPlayer)
        _ = slot.step(.requestStart)
        #expect(slot.step(.possibleChanged(true)).array == [.resetStall, .startController, .wakeViews])
        #expect(slot.step(.requestStop).isEmpty)
        #expect(slot.phase == .starting(cancel: true))
        #expect(!slot.phase.isActive)
        #expect(slot.step(.didStart).array == [.unpark, .resetStall, .stopController, .wakeViews])
        #expect(slot.phase == .stopping(possible: true, acknowledged: false))
        #expect(slot.step(.possibleChanged(false)).array == [.wakeViews])
        #expect(slot.step(.didStop(possible: false)).array == [.syncPlayback, .resetStall, .maybePark, .wakeViews])
        #expect(slot.phase == .preparing(startWhenPossible: false))
    }

    @Test func failureUnpinsThePlayerAndUserClosureSyncsPlayback() {
        let slot = P.Slot()
        _ = slot.step(.attached(possible: true))
        _ = slot.step(.requestStart)
        #expect(slot.step(.failedToStart(possible: false)).array == [.maybePark, .wakeViews])
        #expect(!slot.phase.isActive && !slot.phase.pinsPlayer)
        _ = slot.step(.possibleChanged(true))
        _ = slot.step(.didStart)
        _ = slot.step(.willStop)
        #expect(slot.phase.isActive)
        #expect(slot.step(.didStop(possible: true)).array == [.syncPlayback, .resetStall, .maybePark, .wakeViews])
        #expect(P.layerBounds(nil) == [320, 180])
        #expect(P.layerBounds((0, 1080)) == [320, 180])
        #expect(P.layerBounds((1920, 1080)) == [1920, 1080])
    }

    private func pausedAV() -> P.PlaybackSnapshot {
        .init(controlPlaying: true, controlPaused: false, hasPendingControl: false, appliedRate: 1,
              desiredRate: 1, hasPendingSeek: false, avWaiting: false, avPaused: true, avPlaying: false,
              avRate: 0, didPlayToEnd: false, current: 3.5, duration: 10)
    }

    @Test func bufferingSeekingEndsAndPendingEditsDoNotCountAsPauses() {
        let sample = pausedAV()
        #expect(P.classify(sample) == .pause)
        for field in [\P.PlaybackSnapshot.avWaiting, \.hasPendingControl, \.hasPendingSeek, \.didPlayToEnd] {
            var changed = sample
            changed[keyPath: field] = true
            #expect(P.classify(changed) == .none)
        }
        var changed = sample
        changed.current = 9.99
        #expect(P.classify(changed) == .none)
        changed = sample
        changed.avRate = 1
        #expect(P.classify(changed) == .none)
        changed = sample
        changed.appliedRate = nil
        #expect(P.classify(changed) == .none)
        changed = sample
        changed.desiredRate = 0
        #expect(P.classify(changed) == .none)
    }

    @Test func systemTransportEditsUpdateControlAndAppliedRateOnlyOnce() {
        var state = VideoPhases.PhaseControl()
        state.duration = 10
        state.run = .playing(anchorClock: nil, anchorTime: nil)
        state.time = 3
        state.stage = .ready(created: 1, muted: true, volume: 1, rate: 1, settle: .init(), shown: 3)
        var sample = pausedAV()
        let paused = P.apply(P.classify(sample), to: &state, current: sample.current)
        #expect(paused && state.run == .paused && state.time == 3.5)
        #expect(state.generation == 1)
        #expect(!P.apply(.pause, to: &state, current: 0))
        #expect(state.stage == .ready(created: 1, muted: true, volume: 1, rate: 0, settle: .init(), shown: 3))
        sample.controlPlaying = false
        sample.controlPaused = true
        sample.appliedRate = 0
        sample.desiredRate = 0
        sample.avPlaying = true
        sample.avPaused = false
        sample.avRate = 1.5
        let sync = P.classify(sample)
        #expect(sync == .play(rate: 1.5))
        let played = P.apply(sync, to: &state, current: 12)
        #expect(played && state.isPlaying && state.time == 10 && state.cursor == .offBoundary)
        #expect(state.generation == 2)
        #expect(state.stage == .ready(created: 1, muted: true, volume: 1, rate: 1.5, settle: .init(), shown: 3))
        for rate in [Float.infinity, .nan, 0, -1] {
            sample.avRate = rate
            #expect(P.classify(sample) == .none)
        }
    }
}

#if os(macOS) && canImport(AVKit)
import ObjectiveC

extension ApplePiPStateTests {
    @MainActor
    @Test func avKitCanInvokeEveryRequiredDelegateCallback() {
        for name in [
            "pictureInPictureControllerDidStartPictureInPicture:",
            "pictureInPictureControllerWillStopPictureInPicture:",
            "pictureInPictureControllerDidStopPictureInPicture:",
            "pictureInPictureController:failedToStartPictureInPictureWithError:",
            "pictureInPictureController:restoreUserInterfaceForPictureInPictureStopWithCompletionHandler:"
        ] {
            let selector = NSSelectorFromString(name)
            #expect(class_getInstanceMethod(ApplePictureInPicture.self, selector) != nil)
        }
    }
}
#endif
