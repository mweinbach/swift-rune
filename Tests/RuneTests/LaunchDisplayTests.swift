import Testing
@testable import Rune

@Suite("First display recovery and launch drawable limits")
struct LaunchDisplayTests {
    @Test func firstDisplayOrResetCancelsRecovery() {
        for event in [LaunchDisplayEvent.drawableDisplayed, .reset] {
            var state = LaunchDisplay.settled
            #expect(state.step(.launchFramePresented(hasConfirmation: true)) == nil)
            #expect(state.awaitingDisplay && state.watchesSkip)
            #expect(state.step(event) == nil)
            #expect(state.step(.uncovered) == nil)
            #expect(!state.awaitingDisplay && !state.watchesSkip)
        }
    }

    @Test func coveredLaunchDefersSkippedRedrawUntilOrderIn() {
        var state = LaunchDisplay.settled
        state.step(.launchFramePresented(hasConfirmation: true))
        for _ in 0..<3 {
            #expect(state.step(.drawableSkipped(uncovered: false)) == nil)
            #expect(state.step(.launchFramePresented(hasConfirmation: true)) == nil)
            #expect(state == .awaitingDisplay(skipped: true, hasConfirmation: true))
            #expect(!state.watchesSkip)
        }
        #expect(state.step(.uncovered) == .redrawNow)
        #expect(state.step(.uncovered) == nil)
        #expect(state.step(.drawableSkipped(uncovered: true)) == nil)
        #expect(state == .redrawnAfterUncover)
        #expect(state.awaitingDisplay && !state.watchesSkip)
        state.step(.drawableDisplayed)
        #expect(state == .settled)
    }

    @Test func confirmedDrawableCanLandAfterRepeatedUncoverWithoutAnotherEncode() {
        var state = LaunchDisplay.settled
        state.step(.launchFramePresented(hasConfirmation: true))
        for _ in 0..<3 {
            #expect(state.step(.uncovered) == nil)
            #expect(state.watchesSkip)
        }
        #expect(state.step(.drawableDisplayed) == nil)
        #expect(state == .settled)
    }

    @Test func skippedWhileVisibleOrMissingConfirmationRequestsOneImmediateRecovery() {
        for confirmed in [false, true] {
            var state = LaunchDisplay.settled
            state.step(.launchFramePresented(hasConfirmation: confirmed))
            #expect(state.watchesSkip == confirmed)
            if confirmed {
                #expect(state.step(.uncovered) == nil)
                #expect(state.step(.drawableSkipped(uncovered: true)) == .redrawNow)
            } else {
                #expect(state.step(.uncovered) == .redrawNow)
            }
            #expect(state.step(.uncovered) == nil)
            #expect(state.step(.drawableSkipped(uncovered: true)) == nil)
            #expect(state.step(.launchFramePresented(hasConfirmation: confirmed)) == nil)
            #expect(state == .redrawnAfterUncover)
            state.step(.reset)
            #expect(state == .settled)
        }
    }

    @Test func temporaryHookTracksFirstDisplayAndAnyRemainingConsumers() {
        for n in 0..<16 {
            let persistent = n & 1 != 0
            let visible = n & 2 != 0
            let panel = n & 4 != 0
            let displayed = n & 8 != 0
            let attach = shouldAttachLaunchHook(hasPersistentLog: persistent, visible: visible,
                                                isPanel: panel, onDisplayRecorded: displayed)
            #expect(attach == (!persistent && (!displayed || (visible && !panel))))
        }
        for n in 0..<32 {
            let detach = shouldDetachTemporaryHook(hasPersistentLog: n & 1 != 0, hasShadow: n & 2 != 0,
                                                   hasPendingAfterPresented: n & 4 != 0,
                                                   launchDisplay: n & 8 != 0 ? .redrawnAfterUncover : .settled,
                                                   displayed: n & 16 != 0)
            #expect(detach == (n == 16))
        }
    }

    @Test func firstIdleOrOneSecondRestoresSteadyLatencyExactlyOnce() {
        for idle in [false, true] {
            var latency = 2
            var state = LaunchDrawables.cap(&latency)
            #expect(latency == 1 && state.isCapped)
            #expect(state.settle(idle: false, now: 30) == nil)
            #expect(state.settle(idle: false, now: 30.999) == nil)
            #expect(state.settle(idle: idle, now: idle ? 30.999 : 31) == 2)
            #expect(state.settle(idle: true, now: 32) == nil)
            #expect(state == .steady)
        }
    }

    @Test func switchingToLowerLatencyDuringLaunchCancelsRestoration() {
        var latency = 2
        var state = LaunchDrawables.cap(&latency)
        #expect(state.settle(idle: false, now: 4) == nil)
        #expect(state.syncTarget(9, current: 1) == nil)
        #expect(state == .capped(steady: 2, since: 4))
        #expect(state.syncTarget(0, current: 1) == nil)
        #expect(state == .steady)
        #expect(state.settle(idle: true, now: 5) == nil)
        #expect(state.syncTarget(2, current: 1) == 2)
        #expect(state.syncTarget(1, current: 2) == 1)
        #expect(state.syncTarget(2, current: 2) == nil)
        let uncapped = LaunchDrawables.cap(&latency)
        #expect(uncapped == .steady && latency == 1)
    }
}
