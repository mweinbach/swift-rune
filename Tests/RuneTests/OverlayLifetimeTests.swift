// SPDX-License-Identifier: MIT
import Testing
@testable import Rune

@Suite("Overlay focus and visibility lifetime")
struct OverlayLifetimeTests {
    private struct State {
        var field = TextEdit("Rune")
        var fieldLosses = 0
        var windows: [Bool] = []
        var callbacks: [Bool] = []
    }

    private func panel(_ policy: OverlayKeyPolicy, closeOnBlur: Bool = false) -> OverlayHandle<State> {
        let spec = OverlaySpec(name: "focus", size: Vec2(180, 40), makeState: { State() }) { _, _ in
            el().size(180, 40)
                .onWindowFocus { state, focused, _ in state.windows.append(focused) }
                .child(textInput(key: "editor", \State.field)
                    .label("Editor").size(160, 32).autofocus(true)
                    .onFocusLost { state, _ in state.fieldLosses += 1 })
        }
        let options = OverlayOptions(keyPolicy: policy)
        return OverlayHandle(configured: spec.configured(options).onFocus { state, focused, tx in
            state.callbacks.append(focused)
            if !focused && closeOnBlur { tx.closeWindow() }
        }, inCanvas: true)
    }

    @Test func hidingAKeyPanelBlursOnceAndAllowsTheNextShowToReceiveFocus() {
        for policy in [OverlayKeyPolicy.onDemand, .exclusive] {
            let panel = panel(policy, closeOnBlur: true)
            defer { panel.close() }
            panel.show()
            _ = panel.runtime.frame(at: 0)
            #expect(panel.runtime.hasFocusedTextInput)
            #expect(panel.deliverNativeFocus(true, at: 0.1))
            #expect(!panel.deliverNativeFocus(true, at: 0.2))
            panel.hide()
            #expect(!panel.runtime.closeWindowRequested)
            #expect(!panel.runtime.windowFocused)
            #expect(panel.runtime.state.fieldLosses == 1)
            #expect(!panel.deliverNativeFocus(false, at: 0.3))
            #expect(!panel.deliverNativeFocus(true, at: 0.4))
            #expect(panel.runtime.state.callbacks == [true, false])
            #expect(panel.runtime.state.windows == [true, false])
            panel.show()
            _ = panel.runtime.frame(at: 0.5)
            #expect(panel.deliverNativeFocus(true, at: 0.6))
            #expect(panel.isVisible)
            panel.hide()
            #expect(panel.runtime.state.callbacks == [true, false, true, false])
            #expect(panel.runtime.state.windows == [true, false, true, false])
        }
    }

    @Test func aHiddenPanelDoesNotSynthesizeAWindowBlurFromItsInitialCaret() {
        for policy in [OverlayKeyPolicy.onDemand, .exclusive, .none] {
            let panel = panel(policy)
            defer { panel.close() }
            panel.show()
            _ = panel.runtime.frame(at: 0)
            #expect(panel.runtime.caretWindowFocused)
            #expect(!panel.deliverNativeFocus(false, at: 0.1))
            if policy == .none {
                #expect(!panel.deliverNativeFocus(true, at: 0.2))
                #expect(panel.runtime.nonactivatingOverlay)
            }
            panel.hide()
            #expect(panel.runtime.state.callbacks.isEmpty)
            #expect(panel.runtime.state.windows.isEmpty)
            #expect(panel.runtime.state.fieldLosses == 0)
        }
    }

    @Test func aHiddenNonActivatingOverlayAppliesTheNextSystemSettingsAtomically() {
        let handle = panel(.none)
        defer { handle.close() }
        #expect(handle.runtime.systemReducedTransparency() == SystemPreferences.reducedTransparency())
        #expect(handle.runtime.systemIncreasedContrast() == SystemPreferences.increasedContrast())
        let transparency = !handle.runtime.systemReducedTransparency()
        let contrast = !handle.runtime.systemIncreasedContrast()
        var prefs = SystemPreferences.current()
        prefs.reducedMotion = !handle.runtime.systemReducedMotion()
        prefs.fullKeyboardAccess = !handle.runtime.fullKeyboardAccess()
        let settings = OverlayAppearance(highContrast: contrast, preferences: prefs,
                                         reducedTransparency: transparency, textScale: 1.5)
        #expect(handle.applySystemAppearance(settings))
        #expect(!handle.applySystemAppearance(settings))
        handle.show()
        _ = handle.runtime.frame(at: 0)
        #expect(handle.runtime.systemReducedTransparency() == transparency)
        #expect(handle.runtime.systemReducedMotion() == prefs.reducedMotion)
        #expect(handle.runtime.systemIncreasedContrast() == contrast)
        #expect(handle.runtime.systemTextScale() == 1.5)
        #expect(handle.runtime.fullKeyboardAccess() == prefs.fullKeyboardAccess)
    }
}
