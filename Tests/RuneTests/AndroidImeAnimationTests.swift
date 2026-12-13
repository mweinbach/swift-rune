import Foundation
import Testing
@testable import Rune

@Suite("Android IME WindowInsets animation")
struct AndroidImeAnimationTests {
    @Test func safeAreaStaysLiveWhileKeyboardFollowsOnlyProgress() {
        var state = AndroidMachineState()
        func step(_ event: AndroidMachineEvent) -> [AndroidMachineEffect] {
            AndroidMachine.step(&state, event: event).array
        }
        _ = step(.resumed)
        _ = step(.surfaceCreated(widthPx: 1080, heightPx: 1800, scale: 3, dark: false))
        _ = step(.frame)
        _ = step(.frameDone(animating: false))
        #expect(step(.imeAnimation(.start)).isEmpty)
        #expect(step(.insetsChanged(safeAreaPx: SIMD4(96, 0, 72, 0), keyboardPx: 900, scale: 3)) == [
            .setSafeArea(SIMD4(32, 0, 24, 0)), .scheduleFrame
        ])
        #expect(state.keyboardInset == 0)
        #expect(step(.imeAnimation(.progress(keyboardPx: 300, scale: 3))) == [.setKeyboardInset(100)])
        #expect(step(.imeAnimation(.progress(keyboardPx: 300, scale: 3))).isEmpty)
        #expect(step(.imeAnimation(.progress(keyboardPx: 800, scale: 2))) == [.setKeyboardInset(400)])
        #expect(step(.imeAnimation(.end(settledKeyboardPx: nil, scale: 3))) == [.setKeyboardInset(300)])
        #expect(!state.imeInsetAnimation.isActive && state.keyboardInset == 300)
    }

    @Test func cancelledPreparationReleasesPendingValueAndNeverSuppressesALaterApply() {
        var animation = AndroidImeInsetAnimation()
        #expect(animation.step(.prepare) == nil)
        #expect(animation.isPrepared)
        #expect(animation.windowInsets(keyboard: 220) == nil)
        #expect(!animation.isPrepared)
        #expect(animation.step(.cancelPrepare) == 220)
        #expect(animation.step(.cancelPrepare) == nil)
        _ = animation.step(.prepare)
        #expect(animation.windowInsets(keyboard: 90) == nil)
        #expect(animation.windowInsets(keyboard: 110) == 110)
        #expect(animation.step(.cancelPrepare) == nil)
        #expect(animation.step(.end(settledKeyboardPx: nil, scale: 1)) == nil)
        #expect(animation.step(.end(settledKeyboardPx: 360, scale: 2)) == 180)
    }

    @Test func interruptedShowToHideReversalSettlesOnlyAfterFinalEnd() {
        var animation = AndroidImeInsetAnimation()
        _ = animation.step(.start)
        #expect(animation.windowInsets(keyboard: 240) == nil)
        #expect(animation.step(.progress(keyboardPx: 280, scale: 2)) == 140)
        _ = animation.step(.prepare)
        #expect(animation.windowInsets(keyboard: 0) == nil)
        _ = animation.step(.start)
        #expect(animation.activeCount == 2)
        #expect(animation.step(.end(settledKeyboardPx: nil, scale: 2)) == nil)
        #expect(animation.step(.progress(keyboardPx: 88, scale: .nan)) == 88)
        #expect(animation.step(.progress(keyboardPx: -1, scale: 0)) == 0)
        #expect(animation.step(.end(settledKeyboardPx: nil, scale: 2)) == 0)
        #expect(animation.activeCount == 0 && animation.pendingSettledKeyboard == nil)
    }

    @Test func detachDropsPreparedAndInFlightSamples() {
        var state = AndroidMachineState()
        _ = AndroidMachine.step(&state, event: .imeAnimation(.start))
        _ = AndroidMachine.step(&state, event: .imeAnimation(.prepare))
        _ = AndroidMachine.step(&state, event: .insetsChanged(safeAreaPx: .zero, keyboardPx: 300, scale: 2))
        #expect(state.imeInsetAnimation.isActive && state.imeInsetAnimation.isPrepared)
        _ = AndroidMachine.step(&state, event: .detachForConfigChange)
        #expect(state.imeInsetAnimation == AndroidImeInsetAnimation())
        _ = AndroidMachine.step(&state, event: .reattachActivity)
        _ = AndroidMachine.step(&state, event: .imeAnimation(.end(settledKeyboardPx: nil, scale: 2)))
        #expect(state.keyboardInset == 0)
        _ = AndroidMachine.step(&state, event: .imeAnimation(.prepare))
        _ = AndroidMachine.step(&state, event: .destroy)
        #expect(state.imeInsetAnimation == AndroidImeInsetAnimation())
    }

    @MainActor @Test func liveViewPacketsPreserveKeyboardTargetAcrossPageSwitch() {
        let shared = AndroidImeInsetSession()
        let settings = AndroidHostSettings(ime: shared)
        let rt = Runtime(state: 0, viewport: Vec2(320, 480)) { _, _ in el() }
        func send(_ op: String, _ bytes: [UInt8] = []) -> Bool? {
            settings.apply(op, data: Data(bytes), to: rt)
        }
        #expect(send("imeAnimationPrepare") == false)
        let layout = Data(#"{"safe":[0,0,48,0],"ime":500,"density":2}"#.utf8)
        #expect(settings.apply("windowInsets", data: layout, to: rt) == true)
        #expect(rt.keyboardInset() == 0)
        #expect(send("imeAnimationStart") == false)
        #expect(send("imeAnimationProgress", [1, 2, 3]) == nil)
        #expect(send("imeAnimationProgress", [220,0,0,0,0,0,0,64]) == true)
        #expect(rt.keyboardInset() == 110)
        let next = AndroidHostSettings(ime: shared)
        let end = Data([255,255,255,255,0,0,0,64])
        #expect(next.apply("imeAnimationEnd", data: end, to: rt) == true)
        #expect(rt.keyboardInset() == 250)
        #expect(rt.viewport == Vec2(320, 480))
    }
}
