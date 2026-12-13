// crates/rune/src/platform/ios/{keyboard,machine_tests}.rs
import Testing
@testable import Rune

@Suite struct IOSKeyboardAnimationTests {
    private func attached() -> IOSHostState {
        var state = IOSHostState()
        _ = IOSHostMachine.step(&state, .windowAttached(viewport: [390, 844], scale: 3,
                                                       dark: false, safeArea: [59, 0, 34, 0]))
        return state
    }

    @Test func keyboardFramesConvertToLocalOverlapAndHidesOverrideStaleEndRects() {
        let view = SIMD4<Float>(0, 0, 390, 844)
        for (raw, curve) in [0, 1, 2, 3, 7, -1].map({ ($0, KeyboardCurve.fromUIKitRaw($0)) }) {
            let info = IOSKeyboardGeometry.notification(view: view, begin: [0, 760, 390, 84],
                end: [0, 500, 390, 344], duration: 0.25, rawCurve: raw, hiding: false)
            #expect(info.beginInset == 84)
            #expect(info.endInset == 344)
            #expect(info.curve == curve)
            #expect(info.duration == 0.25)
        }
        let hide = IOSKeyboardGeometry.notification(view: view, begin: nil, end: [0, 500, 390, 344],
                                                    duration: nil, rawCurve: nil, hiding: true)
        #expect(hide.beginInset == 0 && hide.endInset == 0 && hide.duration == 0)
        #expect(hide.curve == .iosKeyboard)
        for seconds in [Double.nan, .infinity, -.infinity, -0.1, 0, .greatestFiniteMagnitude] {
            #expect(IOSKeyboardGeometry.sanitizeAnimationDuration(seconds) == 0)
        }
        #expect(IOSKeyboardGeometry.sanitizeAnimationDuration(120) == 5)
    }

    @Test func replacementAndImmediateSampleCanSettleTheSameTarget() {
        var state = attached()
        let event = IOSHostEvent.keyboardInsetAnimated(begin: 0, end: 336, duration: 0.25, curve: .easeOut)
        let expected = IOSHostEffect.animateKeyboardInset(target: 336, duration: 0.25, curve: .easeOut)
        #expect(IOSHostMachine.step(&state, event).contains(expected))
        #expect(state.keyboardInsetAnimating && state.keyboardInset == 336)
        #expect(IOSHostMachine.step(&state, event).contains(expected))
        #expect(IOSHostMachine.step(&state, .keyboardInsetChanged(336)).contains(.setKeyboardInset(336)))
        #expect(!state.keyboardInsetAnimating)
        #expect(IOSHostMachine.step(&state, .keyboardInsetChanged(336)).isEmpty)
        _ = IOSHostMachine.step(&state, event)
        let immediate = IOSHostEvent.keyboardInsetAnimated(begin: 300, end: 336, duration: .nan, curve: .linear)
        #expect(IOSHostMachine.step(&state, immediate).contains(.setKeyboardInset(336)))
        #expect(!state.keyboardInsetAnimating)
        _ = IOSHostMachine.step(&state, event)
        _ = IOSHostMachine.step(&state, .frameDone(animating: false, wakeAfterSecs: nil))
        #expect(!state.keyboardInsetAnimating)
    }

    @Test func detachedViewsRememberOnlyTheTargetAndRespectReducedMotion() {
        var state = IOSHostState()
        let event = IOSHostEvent.keyboardInsetAnimated(begin: 0, end: 220, duration: 0.4, curve: .linear)
        #expect(IOSHostMachine.step(&state, event).isEmpty)
        #expect(state.keyboardInset == 220 && !state.keyboardInsetAnimating)
        let effects = IOSHostMachine.step(&state, .windowAttached(viewport: [390, 844], scale: 3,
                                                                  dark: false, safeArea: .zero))
        #expect(effects.contains(.setKeyboardInset(220)))
        _ = IOSHostMachine.step(&state, event)
        _ = IOSHostMachine.step(&state, .reduceMotionChanged(true))
        #expect(IOSHostMachine.step(&state, event).contains(.setKeyboardInset(220)))
        #expect(!state.keyboardInsetAnimating)
        _ = IOSHostMachine.step(&state, .reduceMotionChanged(false))
        _ = IOSHostMachine.step(&state, event)
        _ = IOSHostMachine.step(&state, .windowDetached)
        #expect(!state.keyboardInsetAnimating)
    }

    @Test func swiftBottomSafeAreaFollowsTheSampleAndRestoresThePhysicalInset() {
        let runtime = Runtime(state: 0, viewport: Vec2(390, 844)) { _, _ in el() }
        runtime.setIOSKeyboardSafeArea([59, 0, 34, 0])
        runtime.stepKeyboardInset(at: 0)
        runtime.animateKeyboardInset(224, duration: 1, curve: .linear)
        runtime.stepKeyboardInset(at: 0.5)
        #expect(runtime.cxSettings.safeAreaInsets == SIMD4(59, 0, 112, 0))
        runtime.setIOSKeyboardSafeArea([0, 40, 22, 40])
        #expect(runtime.cxSettings.safeAreaInsets == SIMD4(0, 40, 112, 40))
        runtime.setKeyboardInset(0)
        #expect(runtime.cxSettings.safeAreaInsets == SIMD4(0, 40, 22, 40))
        #expect(!runtime.keyboardInsetAnimating())
    }
}
