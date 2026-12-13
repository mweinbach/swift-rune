import Testing
@testable import Rune
@testable import RuneMotion

@Suite("Window and per-control pointer focus policy")
struct KeyboardOnlyFocusParityTests {
    struct Model {
        var keyboardOnly = true
        var field = TextEdit("field")
        var pressed: [String] = []
        var secondary: [String] = []
    }

    private func controls(_ keyboard: Bool = true) -> Runtime<Model> {
        let rt = Runtime<Model>(state: Model(keyboardOnly: keyboard), viewport: Vec2(240, 340), pixelScale: 1) { state, cx in
            if state.keyboardOnly { cx.keyboardFocusOnly() }
            cx.webFocus()
            func button(_ key: String) -> El<Model> {
                el().key(key).size(140, 28).role(.button)
                    .onClick { state in state.pressed.append(key) }
                    .onSecondaryClick { state, _, _ in state.secondary.append(key) }
            }
            let panel: El<Model> = col().key("panel").size(180, 72).focusable().focusOnPress()
                .child(button("nested"))
                .child(textInput(key: "field", \Model.field).size(140, 28)
                    .onSecondaryClick { state, _, _ in state.secondary.append("field") })
            return col().size(240, 340).children([
                button("normal"),
                button("opt").focusOnPress(),
                button("kbd then press").keyboardFocusOnly().focusOnPress(),
                button("press then kbd").focusOnPress().keyboardFocusOnly(),
                el().key("plain").size(140, 28).hit().focusOnPress(),
                button("preserve").focusOnPress().preserveFocusOnPress(),
                panel
            ])
        }
        _ = rt.frame(at: 0)
        return rt
    }

    private func click(_ rt: Runtime<Model>, _ key: String, secondary: Bool = false) throws {
        let rect = try #require(rt.element(byKey: key)?.rect)
        let pos = Vec2(rect[0] + 5, rect[1] + 8)
        let now = rt.currentTime + 0.25
        if secondary {
            rt.secondaryDown(at: pos, at: now)
            rt.secondaryUp(at: pos, at: now)
        } else {
            rt.pointerDown(at: pos, at: now)
            rt.pointerUp(at: pos, at: now)
        }
        _ = rt.frame(at: now)
    }

    @Test("The latest element rule wins and passive boxes stay passive")
    func precedence() throws {
        let rt = controls(false)
        try click(rt, "normal")
        #expect(rt.focusedKey == "normal")
        try click(rt, "opt")
        #expect(rt.focusedKey == "opt")
        try click(rt, "plain")
        #expect(rt.focusedKey == nil)
        try click(rt, "kbd then press")
        #expect(rt.focusedKey == "kbd then press")
        try click(rt, "press then kbd")
        #expect(rt.focusedKey == nil)
    }

    @Test("Pointer callbacks still run. Primary presses blur, and fields focus normally")
    func pointerPolicy() throws {
        let rt = controls()
        try click(rt, "normal")
        #expect(rt.focusedKey == nil)
        #expect(rt.state.pressed == ["normal"])
        try click(rt, "normal", secondary: true)
        #expect(rt.focusedKey == nil)
        #expect(rt.state.secondary == ["normal"])
        try click(rt, "opt", secondary: true)
        #expect(rt.focusedKey == "opt")
        #expect(rt.state.secondary == ["normal", "opt"])
        try click(rt, "normal")
        #expect(rt.focusedKey == nil)
        try click(rt, "nested")
        #expect(rt.focusedKey == "panel")
        try click(rt, "field")
        #expect(rt.focusedKey == "field")
        try click(rt, "preserve")
        #expect(rt.focusedKey == "field")
        try click(rt, "normal")
        #expect(rt.focusedKey == nil)
        try click(rt, "field", secondary: true)
        #expect(rt.state.secondary.last == "field")
        #expect(rt.focusedKey != "panel")
    }

    @Test("Tab and explicit focus stay independent. The policy can vary between windows and commits")
    func dynamic() throws {
        let rt = controls()
        let other = controls(false)
        _ = rt.keyDown(KeyEvent(key: .tab), at: 0.01)
        _ = rt.frame(at: 0.01)
        #expect(rt.focusedKey == "normal")
        rt.update(at: 0.02) { _, tx in tx.focus("press then kbd") }
        _ = rt.frame(at: 0.02)
        #expect(rt.focusedKey == "press then kbd")
        try click(rt, "normal")
        try click(other, "normal")
        #expect(rt.focusedKey == nil)
        #expect(other.focusedKey == "normal")
        rt.update(at: 0.4) { state, _ in state.keyboardOnly = false }
        _ = rt.frame(at: 0.4)
        try click(rt, "normal")
        #expect(rt.focusedKey == "normal")
    }
}
