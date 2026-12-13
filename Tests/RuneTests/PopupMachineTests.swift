// crates/rune/src/popup/popup_tests.rs, exercised through the public backend API.
import Testing
import Rune
import RuneMotion

@Suite("Native popup transitions")
struct PopupMachineTests {
    let placement = PopupPlacement.atPoint(Vec2(5, 7), size: Vec2(80, 20))
    let a = MotionRect.fromXYWH(2, 7, 80, 20)
    let b = MotionRect.fromXYWH(12, 14, 90, 30)

    private func opening(parent: PopupParent = .rootWindow, grab: PopupSerial? = nil,
                         restore: Bool = true) -> PopupState {
        var state = PopupState.closed
        #expect(!state.isOpen && !state.isMapped)
        let event = PopupEvent.open(parent: parent, requested: placement, scaleFactor: .nan,
                                    grabAttached: grab != nil, triggerSerial: grab, returnFocusOnDismiss: restore)
        #expect(Popup.step(&state, event).isEmpty)
        #expect(state.phase == .pendingConfigure && state.scaleFactor == 1)
        #expect(state.popupParent == parent)
        return state
    }

    private func mapped() -> PopupState {
        var state = opening()
        _ = state.step(.configured(rect: a, serial: 1))
        _ = state.step(.frameCommitted(configureSerial: 1))
        return state
    }

    @Test func matchingSubmissionMakesTheLatestConfigureVisible() {
        var state = opening()
        #expect(state.step(.configured(rect: .fromXYWH(0, 0, -1, 2), serial: 0)).isEmpty)
        #expect(state.step(.scaleChanged(scaleFactor: 1.5)).array == [.updateBufferScale(scaleFactor: 1.5)])
        #expect(state.step(.scaleChanged(scaleFactor: 1.5)).isEmpty)
        let first = state.step(.configured(rect: .zero, serial: UInt32.max))
        #expect(first.array == [
            .ackConfigure(serial: UInt32.max),
            .commitWindowGeometry(width: 1, height: 1),
            .presentFrame(rect: .fromXYWH(0, 0, 1, 1), scaleFactor: 1.5, configureSerial: UInt32.max)
        ])
        #expect(state.step(.repositionRequested(placement: placement, token: 5)).isEmpty)
        #expect(state.commitOrigin == .initialMap)
        #expect(state.isOpen && !state.isMapped && state.rect == nil)
        _ = state.step(.configured(rect: a, serial: 0, scaleFactor: 2))
        #expect(state.step(.frameCommitted(configureSerial: UInt32.max)).isEmpty)
        #expect(state.step(.frameCommitted(configureSerial: 0)).array ==
            [.notifyPlaced(rect: a, scaleFactor: 2, configureSerial: 0)])
        #expect(state.isMapped && state.rect == a && state.configureSerial == 0)
        #expect(state.step(.frameCommitted(configureSerial: 0)).isEmpty)
        _ = state.step(.configured(rect: b, serial: 2, scaleFactor: .infinity))
        #expect(state.pendingRect == b && state.rect == a && state.scaleFactor == 1)
        #expect(state.isMapped && state.commitOrigin == .reconfigure(previousRect: a))
    }

    @Test func tokenAcknowledgedDuringAReactiveFrameAppliesToTheNextConfigure() {
        var state = mapped()
        let moved = state.step(.repositionRequested(placement: placement, token: 34))
        #expect(moved.array == [.sendReposition(placement: placement, token: 34)])
        _ = state.step(.configured(rect: b, serial: 2))
        _ = state.step(.repositioned(token: 35))
        #expect(state.commitOrigin == .repositionReactive(token: 34, requested: placement, previousRect: a))
        _ = state.step(.repositioned(token: 34))
        #expect(state.commitOrigin == .repositionReactiveAcked(token: 34, requested: placement, previousRect: a))
        #expect(state.step(.frameCommitted(configureSerial: 2)).array ==
            [.notifyPlaced(rect: b, scaleFactor: 1, configureSerial: 2)])
        #expect(state.repositionPhase == .tokenAcked && state.rect == b)
        _ = state.step(.configured(rect: a, serial: 3))
        #expect(state.step(.frameCommitted(configureSerial: 3)).array ==
            [.notifyRepositioned(token: 34, rect: a, scaleFactor: 1, configureSerial: 3)])
        #expect(state.phase == .mapped && state.repositionToken == nil)
    }

    @Test func aRejectedReplacementRestoresThePendingCommit() {
        var state = mapped()
        _ = state.step(.repositionRequested(placement: placement, token: 1))
        _ = state.step(.repositioned(token: 1))
        _ = state.step(.repositionRequested(placement: placement, token: 2))
        #expect(state.priorReposition == .inFlight(token: 1, requested: placement, phase: .tokenAcked))
        _ = state.step(.repositionRejected)
        _ = state.step(.configured(rect: b, serial: 7))
        _ = state.step(.repositionRequested(placement: placement, token: 3))
        #expect(state.commitOrigin == .repositionSuperseding(
            token: 3, requested: placement, previousRect: a, prior: .reposition(token: 1)))
        _ = state.step(.repositionRejected)
        #expect(state.step(.frameCommitted(configureSerial: 7)).array ==
            [.notifyRepositioned(token: 1, rect: b, scaleFactor: 1, configureSerial: 7)])
    }

    @Test func reactiveConfigureSupersedesAnUnsubmittedFrame() {
        var state = mapped()
        _ = state.step(.configured(rect: a, serial: 2))
        _ = state.step(.repositionRequested(placement: placement, token: 2))
        _ = state.step(.repositioned(token: 2))
        _ = state.step(.repositionRequested(placement: placement, token: 3))
        _ = state.step(.repositionRejected)
        #expect(state.commitOrigin == .repositionReactiveAcked(token: 2, requested: placement, previousRect: a))
        _ = state.step(.configured(rect: b, serial: 3))
        #expect(state.commitOrigin == .reposition(token: 2, previousRect: a))
        #expect(state.step(.frameCommitted(configureSerial: 2)).isEmpty)
        #expect(state.step(.frameCommitted(configureSerial: 3)).array ==
            [.notifyRepositioned(token: 2, rect: b, scaleFactor: 1, configureSerial: 3)])
    }

    @Test func earlyDoneRejectsTheSerialAndDestroysAfterChildren() {
        var tracker = SerialTracker()
        let serial = tracker.record(seat: 1, serial: 0, kind: .keyboard)
        var state = opening(grab: serial)
        _ = state.step(.configured(rect: a, serial: 5))
        let effects = state.step(.compositorPopupDone(liveChildren: 2))
        #expect(effects.array == [
            .invalidateSerial(serial: serial),
            .cascadeDismissChildren(reason: .parentPopupDismissed)
        ])
        tracker.reject(serial)
        #expect(tracker.validate(serial) == .stale)
        #expect(state.isDismissing && !state.isMapped && !state.isOpen)
        #expect(state.dismissPhase == .awaitingChildren(remaining: 2))
        #expect(state.step(.frameCommitted(configureSerial: 5)).isEmpty)
        #expect(state.step(.nativeDestroyed).isEmpty)
        #expect(state.step(.childDismissed).isEmpty)
        #expect(state.step(.childDismissed).array == [.destroyNativePopup])
        #expect(state.step(.childDismissed).isEmpty)
        #expect(state.dismissPhase == .destroyingNative)
        #expect(state.step(.nativeDestroyed).array ==
            [.notifyDismissed(reason: .grabRejected), .restoreParentKeyboardFocus])
        #expect(state.step(.nativeDestroyed).isEmpty)
        #expect(state.isDismissed && state.popupParent == nil)
    }

    @Test func focusReturnDependsOnOwnershipAndReason() {
        for root in [true, false] {
            var state = opening(parent: root ? .rootWindow : .popup(PopupId(raw: 9)))
            _ = state.step(.keyboardFocusChanged(focused: true))
            #expect(state.step(.surfaceFailed(liveChildren: 0)).array == [.destroyNativePopup])
            let effects = state.step(.nativeDestroyed)
            #expect(effects.array.contains(.restoreParentKeyboardFocus) == root)
        }
        var state = mapped()
        _ = state.step(.keyboardFocusChanged(focused: true))
        _ = state.step(.dismissRequested(reason: .parentDeactivated, liveChildren: 0))
        #expect(state.step(.nativeDestroyed).array == [.notifyDismissed(reason: .parentDeactivated)])
    }
}
