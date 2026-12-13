#if !os(WASI)
import Testing
@testable import Rune

@Suite("Window shadow refresh at display and Core Animation boundaries")
struct MacWindowShadowTests {
    private func check(_ shadow: inout MacWindowShadowState, landed: UInt64, invalidates: Bool) {
        let refresh = shadow.turn(landed: landed)
        #expect(refresh == invalidates)
    }

    @Test func firstShowWaitsForDisplayAndOrdinaryFramesDoNotResample() {
        var shadow = MacWindowShadowState()
        shadow.shown()
        #expect(shadow.watching)
        check(&shadow, landed: 0, invalidates: false)
        shadow.presented(1, transactional: false)
        check(&shadow, landed: 0, invalidates: false)
        check(&shadow, landed: 1, invalidates: true)
        #expect(!shadow.watching)
        for seq in UInt64(2)...10 {
            shadow.presented(seq, transactional: false)
            check(&shadow, landed: seq, invalidates: false)
        }
    }

    @Test func resizeSupersedesPendingDisplayAndCachedReveal() {
        var shadow = MacWindowShadowState()
        shadow.shown()
        shadow.presented(1, transactional: false)
        shadow.redraw()
        shadow.shown()
        check(&shadow, landed: 1, invalidates: false)
        for seq in UInt64(2)...6 {
            shadow.presented(seq, transactional: false)
            shadow.redraw()
            check(&shadow, landed: seq, invalidates: false)
        }
        shadow.presented(7, transactional: false)
        check(&shadow, landed: 6, invalidates: false)
        check(&shadow, landed: 7, invalidates: true)
        check(&shadow, landed: 7, invalidates: false)
    }

    @Test func hiddenPrewarmAndRevealResampleTheirOwnCommittedFrames() {
        var shadow = MacWindowShadowState()
        shadow.redraw()
        shadow.presented(1, transactional: false)
        check(&shadow, landed: 1, invalidates: true)
        shadow.shown()
        #expect(shadow.needsWake(landed: 1))
        check(&shadow, landed: 1, invalidates: true)
        shadow.redraw()
        shadow.presented(2, transactional: false)
        shadow.hidden()
        #expect(!shadow.watching)
        check(&shadow, landed: 2, invalidates: false)
        shadow.shown()
        check(&shadow, landed: 2, invalidates: true)
    }

    @Test func zeroTimestampLandsWithoutChangingTimedPresentation() {
        let log = DrawablePresentLog(traced: false)
        var shadow = MacWindowShadowState()
        shadow.redraw()
        shadow.presented(1, transactional: false)
        log.watch(shadow.watching)
        #expect(!shadow.needsWake(landed: log.landed))
        let wake = log.presented(1, hostTime: 0)
        #expect(wake)
        #expect(log.onScreen == 0 && log.landed == 1)
        #expect(shadow.needsWake(landed: log.landed))
        check(&shadow, landed: log.landed, invalidates: true)
        check(&shadow, landed: log.landed, invalidates: false)
    }

    @Test func transactionCommitsOnNextTurnEvenWithoutMetalCallback() {
        var shadow = MacWindowShadowState()
        shadow.redraw()
        shadow.presented(1, transactional: true)
        #expect(shadow.watching && shadow.needsWake(landed: 0))
        check(&shadow, landed: 0, invalidates: true)
        #expect(!shadow.watching)
        for seq in UInt64(2)...10 {
            shadow.presented(seq, transactional: true)
            #expect(!shadow.needsWake(landed: 0))
            check(&shadow, landed: 0, invalidates: false)
        }
        shadow.shown()
        #expect(shadow.needsWake(landed: 0))
        check(&shadow, landed: 0, invalidates: true)
    }

    @Test func transactionDuringLiveResizeCoalescesAndCannotAdvanceAsyncFrame() {
        var shadow = MacWindowShadowState()
        for seq in UInt64(1)...5 {
            shadow.redraw()
            shadow.presented(seq, transactional: true)
        }
        shadow.redraw()
        #expect(!shadow.needsWake(landed: 0))
        check(&shadow, landed: 0, invalidates: false)
        shadow.presented(6, transactional: true)
        #expect(shadow.needsWake(landed: 0))
        check(&shadow, landed: 0, invalidates: true)
        check(&shadow, landed: 0, invalidates: false)
        shadow.redraw()
        shadow.presented(7, transactional: false)
        #expect(!shadow.needsWake(landed: 6))
        check(&shadow, landed: 6, invalidates: false)
        check(&shadow, landed: 7, invalidates: true)
    }
}
#endif
