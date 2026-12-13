import Testing
@testable import Rune

@Suite("Video phase storage")
struct VideoPhaseStorageTests {
    @Test func commonPlaybackStatesFitTheUpstreamBounds() {
        #if _pointerBitWidth(_64)
        #expect(MemoryLayout<VideoPhases.Settle>.stride <= 40)
        #expect(MemoryLayout<VideoPhases.PhaseStage>.stride <= 88)
        #endif
        let unshown = VideoPhases.PhaseStage.ready(created: 0, muted: true, volume: 1, rate: 0, settle: .init(), shown: nil)
        let first = VideoPhases.PhaseStage.ready(created: 0, muted: true, volume: 1, rate: 0, settle: .init(), shown: 0)
        #expect(unshown.shown == nil)
        #expect(first.shown == 0)
        #expect(VideoPhases.PhaseStage.poster.shown == nil)
    }

    @Test func customDeadlinesAndAttemptTokensRoundTrip() {
        var state = VideoPhases.Settle()
        state.snap(attempt: AttemptToken(.max), to: 1.5, frames: -2, now: 5)
        #expect(state.deadline == 7)
        #expect(state.since == 5)
        #expect(state.snapAttempt == AttemptToken(.max))
        #expect(state.snapFrames == -2)
        #expect(state.isSnapping && state.isWaiting && state.exact)
        var copy = state
        copy.deadline = 9
        copy.since = 6
        #expect(copy.since == 6)
        #expect(copy.deadline == 9)
        copy.expire(now: 8)
        #expect(copy.isWaiting)
        copy.expire(now: 10)
        #expect(copy.isStill)
        #expect(copy.snapAttempt == nil)
        #expect(copy.deadline == nil)
        #expect(state.deadline == 7)
        state.snap(attempt: AttemptToken(), to: 2, frames: 1, now: 9)
        #expect(state.snapAttempt == AttemptToken())
        #expect(state.generation == 2)
        state.seek(to: 3, sameFrame: true, now: 11)
        #expect(state.isHolding && !state.isWaiting)
        #expect(state.snapAttempt == nil)
        #expect(state.deadline == nil)
        #expect(state.generation == 3)
    }
}
