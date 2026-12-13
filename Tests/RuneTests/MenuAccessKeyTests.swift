import Testing
@testable import Rune

@MainActor
@Suite("Menu keyboard cues, activation and focus restoration")
struct MenuAccessKeyTests {
    private struct State {
        var keys: [Key] = []
        var latched: [Bool] = []
        var sources: [PhysicalKeyCode?] = []
        var byKeys: [Bool] = []
        var rtl: [Bool] = []
        var disabled = false
    }

    private func fixture() -> Runtime<State> {
        let rt = Runtime(state: State(), viewport: Vec2(200, 110)) { state, _ in
            col().sizeFull()
                .child(el().key("editor").size(100, 32).focusable(true))
                .child(row().key("menu").size(200, 32).dir(.rtl).disabled(state.disabled)
                    .onMenuBarKey { state, event, tx in
                        state.keys.append(event.key)
                        state.latched.append(tx.keyboardCuesLatched())
                        state.sources.append(tx.physicalKey())
                        state.byKeys.append(tx.byKeys)
                        state.rtl.append(tx.keyDirection() == .rtl)
                        if tx.keyboardCuesLatched() {
                            tx.restoreMenuReturnFocus()
                            tx.setKeyboardCues(false)
                        } else {
                            tx.saveMenuReturnFocus()
                            tx.focus("file", ring: true)
                            tx.setKeyboardCues(true)
                        }
                        return true
                    }
                    .child(el().key("file").size(100, 32).focusable(true)))
                .child(text(keyboardCuesVisible() ? "show" : "hide").key("cues"))
        }
        rt.setKeyboardCues(false)
        _ = rt.frame(at: 0)
        rt.update(at: 0.001) { _, tx in tx.focus("editor", ring: false) }
        _ = rt.frame(at: 0.002)
        return rt
    }

    private func alt(_ rt: Runtime<State>, pressed: Bool, at now: Double) {
        _ = rt.physicalWithFallback(.key(key: .altLeft, mods: Mods(alt: pressed), pressed: pressed, repeat: false),
                                    fallbackKey: nil, at: now)
    }

    @Test func altTapWorksWithoutOptingIntoModifierHandlers() {
        let rt = fixture()
        #expect(!rt.modifierKeys())
        #expect(rt.focusedKey == "editor")
        #expect(!rt.keyboardCues())
        alt(rt, pressed: true, at: 0.01)
        _ = rt.frame(at: 0.02)
        #expect(rt.keyboardCues())
        #expect(rt.element(byKey: "cues")?.text == "show")
        #expect(!keyboardCuesVisible())
        // Native hosts often deliver flags-changed before the physical up.
        _ = rt.physicalWithFallback(.modifiers(.none), fallbackKey: nil, at: 0.03)
        alt(rt, pressed: false, at: 0.031)
        _ = rt.frame(at: 0.04)
        #expect(rt.state.keys == [.modifier(.altLeft, pressed: false)])
        #expect(rt.state.sources == [.altLeft])
        #expect(rt.focusedKey == "file")
        #expect(rt.focusVisible)
        #expect(rt.keyboardCues())
        alt(rt, pressed: true, at: 0.05)
        alt(rt, pressed: false, at: 0.06)
        _ = rt.frame(at: 0.07)
        #expect(rt.state.latched == [false, true])
        #expect(rt.state.byKeys == [true, true])
        #expect(rt.state.rtl == [true, true])
        #expect(rt.focusedKey == "editor")
        #expect(!rt.keyboardCues())
        #expect(rt.element(byKey: "cues")?.text == "hide")
    }

    @Test func logicalAltF10AndAltLetterUseTheSameBar() {
        let rt = fixture()
        #expect(rt.keyDown(KeyEvent(key: .modifier(.altRight, pressed: true), mods: Mods(alt: true)), at: 0.01))
        #expect(rt.keyDown(KeyEvent(key: .modifier(.altRight, pressed: false)), at: 0.02))
        _ = rt.frame(at: 0.03)
        #expect(rt.focusedKey == "file")
        #expect(rt.keyDown(KeyEvent(key: .f(10)), at: 0.04))
        _ = rt.frame(at: 0.05)
        #expect(rt.focusedKey == "editor")
        #expect(rt.keyDown(KeyEvent(key: .f(10)), isRepeat: true, at: 0.06))
        _ = rt.keyDown(KeyEvent(key: .f(10), mods: Mods(shift: true)), at: 0.07)
        #expect(rt.state.keys.count == 2)
        #expect(rt.keyDown(KeyEvent(key: .text("F"), mods: Mods(alt: true)), at: 0.08))
        #expect(rt.state.keys == [.modifier(.altRight, pressed: false), .f(10), .text("F")])
    }

    @Test func altGraphFocusLossAndOtherKeysCancelTaps() {
        let rt = fixture()
        _ = rt.physicalWithFallback(.key(key: .altRight, mods: Mods(alt: true), pressed: true, repeat: false),
                                    fallbackKey: nil, logicalModifier: .altGraph, at: 0.01)
        #expect(!rt.keyboardCues())
        rt.setKeyModifierState(KeyModifierState().withAltGraph(true))
        _ = rt.keyDown(KeyEvent(key: .text("F"), mods: Mods(alt: true)), at: 0.02)
        rt.setKeyModifierState(KeyModifierState())
        alt(rt, pressed: true, at: 0.03)
        _ = rt.physicalWithFallback(.focusLost, fallbackKey: nil, at: 0.04)
        alt(rt, pressed: false, at: 0.05)
        #expect(!rt.keyboardCues())
        alt(rt, pressed: true, at: 0.06)
        _ = rt.physicalWithFallback(.key(key: .arrowUp, mods: Mods(alt: true), pressed: true, repeat: false),
                                    fallbackKey: nil, at: 0.07)
        alt(rt, pressed: false, at: 0.08)
        #expect(rt.state.keys.isEmpty)
        rt.update(at: 0.09) { state, _ in state.disabled = true }
        _ = rt.frame(at: 0.10)
        _ = rt.keyDown(KeyEvent(key: .f(10)), at: 0.11)
        #expect(rt.state.keys.isEmpty)
    }

    @Test func systemPreferenceWinsAndCueScopeIsRestored() {
        let rt = fixture()
        rt.setKeyboardCues(true)
        rt.update(at: 0.1) { _, tx in tx.setKeyboardCues(false) }
        _ = rt.frame(at: 0.11)
        #expect(rt.keyboardCues())
        #expect(rt.element(byKey: "cues")?.text == "show")
        #expect(!keyboardCuesVisible())
        withKeyboardCues(true) {
            #expect(keyboardCuesVisible())
            withKeyboardCues(false) { #expect(!keyboardCuesVisible()) }
            #expect(keyboardCuesVisible())
        }
        #expect(!keyboardCuesVisible())
    }
}
