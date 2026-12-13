import Testing
@testable import Rune

@Suite struct OverlayAfterHiddenTests {
    @Test func aShowInvalidatesTheReplyToAnEarlierUnmap() {
        var phase = OverlayAfterHiddenPhase.idle
        func apply(_ event: OverlayAfterHiddenEvent) -> [OverlayAfterHiddenEffect] {
            stepOverlayAfterHidden(phase: &phase, event: event)
        }
        #expect(apply(.queued(hidden: false, usesSync: true)).isEmpty)
        #expect(phase == .waitingForHide)
        #expect(apply(.hidden(usesSync: true, surfaceDestroyed: true)) == [.startSync])
        #expect(phase == .waitingSync)
        #expect(apply(.queued(hidden: true, usesSync: true)).isEmpty)
        #expect(apply(.hidden(usesSync: true, surfaceDestroyed: false)).isEmpty)
        #expect(apply(.hidden(usesSync: true, surfaceDestroyed: true)) == [.startSync])
        #expect(apply(.shown) == [.cancelSync])
        #expect(apply(.syncAnswered).isEmpty)
        #expect(phase == .waitingForHide)
        #expect(apply(.hidden(usesSync: true, surfaceDestroyed: true)) == [.startSync])
        #expect(apply(.syncAnswered) == [.runCallbacks])
        #expect(apply(.syncAnswered).isEmpty)
        #expect(phase == .idle)
        #expect(apply(.queued(hidden: true, usesSync: true)) == [.startSync])
        #expect(apply(.syncFailed) == [.cancelSync, .dropCallbacks])
        #expect(phase == .idle)
        #expect(apply(.queued(hidden: true, usesSync: true)) == [.startSync])
        #expect(apply(.cancel) == [.cancelSync, .dropCallbacks])
        #expect(apply(.cancel).isEmpty)
    }

    @Test func aCallbackQueuesAnotherTurnWithoutReenteringItself() {
        var phase = OverlayAfterHiddenPhase.idle
        func apply(_ event: OverlayAfterHiddenEvent) -> [OverlayAfterHiddenEffect] {
            stepOverlayAfterHidden(phase: &phase, event: event)
        }
        #expect(apply(.queued(hidden: true, usesSync: false)) == [.wake])
        #expect(apply(.aboutToWaitHidden).isEmpty)
        #expect(apply(.newTurn).isEmpty)
        #expect(phase == .readyToRun)
        #expect(apply(.shown).isEmpty)
        #expect(apply(.aboutToWaitHidden).isEmpty)
        #expect(apply(.hidden(usesSync: false, surfaceDestroyed: false)) == [.wake])
        for _ in 0..<3 {
            #expect(apply(.newTurn).isEmpty)
            #expect(apply(.aboutToWaitHidden) == [.runCallbacks])
            #expect(apply(.queued(hidden: true, usesSync: false)) == [.wake])
            #expect(apply(.aboutToWaitHidden).isEmpty)
        }
        #expect(apply(.cancel) == [.dropCallbacks])
    }

    @Test func closeCancelsCaptureAndPresentationButNeverRunsAfterHidden() {
        let spec = OverlaySpec(name: "after-hidden", size: Vec2(64, 32), makeState: { [String]() }) { _, _ in
            el().sizeFull()
        }
        let panel = OverlayHandle(configured: ConfiguredOverlay(spec: spec), inCanvas: true)
        panel.show()
        _ = panel.present(at: 0)
        panel.afterHidden { state, _ in state.append("hidden") }
        panel.afterPresented { state, outcome, _ in
            if case .discarded = outcome { state.append("discarded") }
        }
        panel.updateTx { _, tx in
            tx.captureFrame { (state: inout [String], result, _) in
                if case .failure(.windowClosed) = result { state.append("closed") }
            }
        }
        panel.close()
        panel.close()
        panel.flushAfterHiddenTurn()
        #expect(panel.present(at: 1) == nil)
        #expect(!panel.runtime.liveVisible)
        #expect(!panel.overlayPresence.isDrawing)
        #expect(panel.readState { $0.sorted() } == ["closed", "discarded"])
    }
}
