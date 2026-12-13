import Testing
@testable import Rune

@Suite("Window focus and keyboard loss")
@MainActor
struct KeyboardFocusLossTests {
    struct State {
        var app: [Bool] = []
        var window: [Bool] = []
        var physicalLosses = 0
        var observedLosses = 0
        var fn: [Bool] = []
        var edit = TextEdit()
    }

    private func runtime(_ field: Bool = false) -> Runtime<State> {
        let rt = Runtime(
            state: State(), viewport: Vec2(200, 60),
            onKey: { s, key, _ in
                if case .modifier(.fn, pressed: let down) = key.key { s.fn.append(down) }
                return true
            }
        ) { _, _ in
            let target: El<State> = field
                ? textInput(key: "field", \State.edit).singleLine()
                : el().key("field").focusable(true)
            return target.w(180).h(32)
                .onWindowFocus { s, focused, _ in s.window.append(focused) }
                .onPhysicalInput { s, event, _ in
                    if case .focusLost = event { s.physicalLosses += 1 }
                    return false
                }
                .onFocusLost { s, _ in s.observedLosses += 1 }
        }
        rt.onFocus = { s, focused, _ in s.app.append(focused) }
        rt.setModifierKeys(true)
        _ = rt.frame(at: 0)
        rt.update { _, tx in tx.focus("field") }
        _ = rt.frame(at: 0.01)
        _ = rt.consumeImeReset()
        return rt
    }

    @Test func repeatBlurOnlyClearsNewUnfocusedInput() {
        let rt = runtime()
        rt.dispatchFocus(false, at: 0.02)
        _ = rt.frame(at: 0.03)
        #expect(rt.state.app == [false])
        #expect(rt.state.window == [false])
        #expect(rt.state.physicalLosses == 1 && rt.state.observedLosses == 1)

        let locked = KeyModifierState().withCapsLock(true)
        rt.setKeyModifierState(locked.withHyper(true).withAltGraph(true).withXkbMeta(true))
        _ = rt.physicalWithFallback(.key(key: .fn, mods: .none, pressed: true, repeat: false),
                                    fallbackKey: nil, at: 0.04)
        let shift = Mods(shift: true)
        _ = rt.physicalWithFallback(.modifiers(shift), fallbackKey: nil, at: 0.05)
        #expect(rt.inputMachines.currentMods == shift)
        #expect(rt.state.fn == [true])
        rt.dispatchFocus(false, at: 0.06)
        _ = rt.frame(at: 0.07)
        #expect(rt.inputMachines.currentMods == .none)
        #expect(rt.keyModifierState() == locked)
        #expect(rt.state.fn == [true, false])
        #expect(rt.state.physicalLosses == 2 && rt.state.observedLosses == 2)
        #expect(rt.state.app == [false] && rt.state.window == [false])

        let commits = rt.commitCount
        rt.windowFocus(false, at: 0.08)
        #expect(!rt.keysQueued)
        _ = rt.frame(at: 0.09)
        #expect(rt.commitCount == commits && rt.state.physicalLosses == 2)
        rt.update { _, tx in tx.blur() }
        _ = rt.frame(at: 0.10)
        #expect(rt.state.physicalLosses == 2 && rt.state.observedLosses == 2)
    }

    @Test func physicallyHeldKeysWithoutModifierFlagsRearmLoss() {
        let rt = runtime()
        rt.windowFocus(false, at: 0.02)
        _ = rt.physicalWithFallback(.key(key: .keyA, mods: .none, pressed: true, repeat: false),
                                    fallbackKey: KeyEvent(key: .text("a")), at: 0.03)
        #expect(rt.inputMachines.hasHeldPhysicalKeys)
        #expect(rt.keysLost(at: 0.04))
        #expect(rt.keysQueued && rt.hasPendingDispatch)
        rt.drainHiddenInput(at: 0.05)
        #expect(!rt.inputMachines.hasHeldPhysicalKeys && !rt.keysQueued)
        #expect(rt.state.physicalLosses == 2 && rt.state.observedLosses == 2)
        #expect(!rt.keysLost(at: 0.06))
    }

    @Test func repeatedLossCommitsNewPreeditWithoutAnotherPhysicalEdge() {
        let rt = runtime(true)
        _ = rt.ime(.preedit(ImePreedit(text: "ni")), at: 0.02)
        _ = rt.frame(at: 0.03)
        #expect(rt.state.edit.preedit != nil)
        #expect(rt.keysLost(at: 0.04))
        #expect(rt.imeReset && rt.keysQueued)
        _ = rt.frame(at: 0.05)
        #expect(rt.state.edit.preedit == nil && rt.state.edit.text == "ni")
        _ = rt.consumeImeReset()
        _ = rt.ime(.preedit(ImePreedit(text: "hao")), at: 0.06)
        #expect(rt.keysLost(at: 0.06))
        #expect(rt.imeReset && rt.keysQueued)
        rt.drainHiddenInput(at: 0.07)
        #expect(rt.state.edit.preedit == nil && rt.state.edit.text == "nihao")
        #expect(rt.state.physicalLosses == 1 && rt.state.observedLosses == 1)
        _ = rt.consumeImeReset()
        #expect(!rt.keysLost())
        #expect(!rt.imeReset && !rt.keysQueued)

        rt.windowFocus(false, at: 0.08)
        _ = rt.ime(.preedit(ImePreedit(text: "!")), at: 0.09)
        rt.windowFocus(false, at: 0.10)
        _ = rt.frame(at: 0.11)
        #expect(rt.state.edit.preedit == nil && rt.state.edit.text == "nihao!")
        #expect(rt.state.window == [false] && rt.state.app == [false])
    }

    @Test func lossChecksTheBoundEditorBeforeViewRebuild() {
        let rt = runtime(true)
        _ = rt.keysLost()
        _ = rt.frame(at: 0.02)
        _ = rt.consumeImeReset()
        rt.update { state, _ in state.edit.setPreedit("ni") }
        #expect(rt.keysLost() && rt.imeReset && rt.keysQueued)
        _ = rt.frame(at: 0.03)
        #expect(rt.state.edit.preedit == nil && rt.state.edit.text == "ni")
        _ = rt.ime(.preedit(ImePreedit(text: "hao")), at: 0.04)
        _ = rt.frame(at: 0.05)
        _ = rt.consumeImeReset()
        rt.update { state, _ in _ = state.edit.finishPreedit() }
        #expect(!rt.keysLost())
        #expect(!rt.imeReset && !rt.keysQueued)
        _ = rt.frame(at: 0.06)
        #expect(rt.state.edit.text == "nihao")

        rt.inputMachines.hostIme.emptyPreedit = true
        #expect(rt.keysLost() && rt.imeReset)
        _ = rt.frame(at: 0.07)
        #expect(!rt.hasActiveOrQueuedImeComposition())
    }
}
