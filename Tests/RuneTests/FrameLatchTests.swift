// crates/rune/src/runtime/frame/latch.rs
import Testing
import RuneMotion
@testable import Rune

@Suite("Frame work requested by clean updates")
struct FrameLatchTests {
    private struct State {
        var keys: [Key] = []
        var polls: [Double] = []
    }

    private func runtime() -> Runtime<State> {
        let rt = Runtime(state: State(), viewport: Vec2(120, 100), pixelScale: 1,
                         onKey: { state, event, _ in
            state.keys.append(event.key)
            return true
        }) { _, _ in
            el().key("target").size(90, 70).focusable()
        }
        _ = rt.frame(at: 0)
        return rt
    }

    @Test func aLiveIntentWithoutSubscribersDoesNotMarkAnIdleFrameStale() {
        let rt = runtime()
        #expect(!rt.updateIf(at: 0) { _, tx in tx.liveOnly(); return false })
        #expect(!rt.hasPendingCommit)
        #expect(rt.updateIf(at: 0) { _, tx in
            tx.liveOnly()
            tx.sendKey(KeyEvent(key: .arrowRight))
            return false
        })
    }

    @Test func queuedKeysWakeTheFrameOnlyWhenTheQueueGrows() {
        let rt = runtime()
        let stale = rt.updateIf(at: 1) { _, tx in
            tx.sendKey(KeyEvent(key: .arrowRight))
            return false
        }
        #expect(stale)
        #expect(rt.state.keys.isEmpty)
        #expect(!rt.updateIf { _, _ in false })
        #expect(rt.updateIf { _, tx in
            tx.sendKey(KeyEvent(key: .arrowDown))
            return false
        })
        _ = rt.frame(at: 1)
        #expect(rt.state.keys == [.arrowRight, .arrowDown])
        #expect(!rt.hasPendingInput)
    }

    @Test func pointerOverrideModeAndTitlebarAreComparedBeforeApplying() {
        let rt = runtime()
        #expect(rt.updateIf { _, tx in tx.setCursor(.grab); return false })
        #expect(rt.cursorOverride == .grab)
        #expect(!rt.updateIf { _, tx in tx.setCursor(.grab); return false })
        #expect(rt.updateIf { _, tx in tx.setCursor(nil); return false })
        #expect(!rt.updateIf { _, tx in tx.setCursor(nil); return false })
        #expect(rt.updateIf { _, tx in tx.setPointerMode(.locked()); return false })
        #expect(rt.requestedPointerMode == .locked())
        #expect(!rt.updateIf { _, tx in tx.setPointerMode(.locked()); return false })
        #expect(rt.updateIf { _, tx in tx.setPointerMode(.free); return false })
        #expect(rt.updateIf { _, tx in tx.dragWindow(); return false })
    }

    @Test func cancellingAnIdlePointerDoesNotWakeWhileAVisiblePointerDoes() {
        let rt = runtime()
        #expect(!rt.updateIf { _, tx in tx.cancelPointer(); return false })
        rt.pointerMove(to: Vec2(35, 35), at: 1)
        #expect(rt.updateIf { _, tx in tx.cancelPointer(); return false })
    }

    @Test func unchangedRenderingOptionsAndSimpleShellEffectsLeaveTheViewAlone() {
        let rt = runtime()
        let commits = rt.commitCount
        let blend = rt.srgbBlend
        #expect(!rt.updateIf { _, tx in tx.setSrgbBlend(blend); return false })
        #expect(!rt.updateIf { _, tx in tx.setAnimatedImagesPaused(false); return false })
        #expect(!rt.updateIf { _, tx in
            tx.setTitle("clean")
            tx.copyText("copied")
            return false
        })
        #expect(rt.windowTitle == "clean")
        #expect(rt.clipboard.text == "copied")
        #expect(rt.commitCount == commits)
        #expect(rt.updateIf { _, tx in tx.setSrgbBlend(!blend); return false })
        #expect(rt.updateIf { _, tx in tx.setAnimatedImagesPaused(true); return false })
        #expect(!rt.updateIf { _, tx in tx.setAnimatedImagesPaused(true); return false })
        #expect(rt.updateIf { _, tx in tx.setWindowOpacity(0.5); return false })
    }

    @Test func standaloneRequestedPollArmsAgainstTheUpdateClockAndNeverRecurses() {
        let rt = runtime()
        rt.poll = { state, clock, _ in
            state.polls.append(clock)
            return false
        }
        let stale = rt.updateIf(at: 2) { _, tx in
            #expect(tx.clock == 2)
            tx.requestPoll()
            return false
        }
        #expect(!stale)
        #expect(rt.state.polls.isEmpty)
        #expect(rt.nextWakeDeadline == 2)
        rt.schedulePendingWakes(from: 2)
        #expect(rt.pollWakeDeadline() == 2)
        _ = rt.frame(at: 2)
        #expect(rt.state.polls == [2])
        #expect(rt.pollWakeDeadline() == nil)
    }

    @Test func transactionDefaultsToTheNativeClockButExplicitTimesStillWin() {
        let rt = runtime()
        rt.wallStart = RuneExecutionContext.hostUptime - 9
        var first: Double = 0
        rt.update { _, tx in first = tx.clock }
        #expect(first >= 9)
        let advanced = rt.updateIf { _, tx in
            #expect(tx.clock >= first)
            return false
        }
        let explicit = rt.updateIf(at: 4) { _, tx in
            #expect(tx.clock == 4)
            return false
        }
        #expect(!advanced && !explicit)
    }

    @Test func laterUpdateInvalidatesRestingTimerPollBeforeTheNextFrame() {
        let rt = runtime()
        rt.poll = { state, now, _ in
            state.polls.append(now)
            return true
        }
        #expect(rt.appWake(at: 2) == true)
        #expect(rt.state.polls == [2])
        #expect(!rt.updateIf(at: 3) { _, tx in tx.setTitle("new"); return false })
        _ = rt.frame(at: 3)
        #expect(rt.state.polls == [2, 3])
    }
}
