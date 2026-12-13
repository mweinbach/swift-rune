import Testing
@testable import Rune

@Suite("Editable text focus during input and updates")
struct TextFocusedDispatchTests {
    private struct Form {
        var edit: TextEdit? = TextEdit("")
        var calls: [String: [Bool]] = [:]

        mutating func record(_ name: String, _ tx: Tx) {
            calls[name, default: []].append(tx.textFocused())
        }
    }

    private func runtime(readOnly: Bool = false, disabled: Bool = false) -> Runtime<Form> {
        let rt = Runtime(state: Form(), viewport: Vec2(320, 220), pixelScale: 1) { _, _ in
            let field = textInput(key: "field", \Form.edit)
                .size(180, 40).readOnly(readOnly).ariaDisabled(disabled)
                .onFocusChange { s, focused, tx in s.record(focused ? "enter" : "blur", tx) }
            let canvas: El<Form> = el().key("canvas").size(180, 40).preserveFocusOnPress()
                .onPointerMove { s, _, tx in s.record("move", tx) }
                .onHoverChange { s, _, tx in s.record("hover", tx) }
                .onWheel { s, _, tx in s.record("wheel", tx); return true }
                .onSecondaryPress { s, _, tx in s.record("secondary", tx) }
                .onDrag { s, _, tx in s.record("drag", tx) }
            let button: El<Form> = el().key("button").size(180, 40).focusable()
                .onPress { s, tx in s.record("button", tx) }
            return col().wFull().hFull().children([field, canvas, button])
                .onKeyPreview { s, _, tx in s.record("preview", tx); return false }
                .onKeyUp { s, _, tx in s.record("up", tx); return false }
        }
        rt.onKeyCapture = { s, _, tx in s.record("capture", tx); return false }
        rt.onKeyUpCapture = { s, _, tx in s.record("release", tx); return false }
        rt.onModifiers = { s, _, tx in s.record("mods", tx) }
        rt.poll = { s, _, tx in s.record("poll", tx); return false }
        _ = rt.frame(at: 0)
        return rt
    }

    @Test func dispatchReadsFocusAcrossKeyPointerModifierAndPollHandlers() throws {
        let rt = runtime()
        try rt.tryClick("field")
        #expect(rt.state.calls["enter"] == [true])
        let at = try #require(rt.find("canvas"))
        rt.state.calls = [:]
        _ = rt.keyDown(KeyEvent(key: .arrowUp), at: 0.1)
        _ = rt.keyUp(KeyEvent(key: .arrowUp), at: 0.11)
        _ = rt.physicalInput(.modifiers(Mods(shift: true)), at: 0.12)
        _ = rt.physicalInput(.modifiers(.none), at: 0.13)
        rt.pointerMove(to: at, at: 0.14)
        rt.wheelXY(at.x, at.y, dx: 0, dy: -12, at: 0.15)
        rt.pointerDown(at: at, button: .secondary, at: 0.16)
        rt.pointerUp(at: at, button: .secondary, at: 0.17)
        rt.pointerDown(at: at, at: 0.18)
        rt.pointerMove(to: Vec2(at.x + 20, at.y), at: 0.19)
        rt.pointerUp(at: Vec2(at.x + 20, at.y), at: 0.20)
        rt.update { s, tx in s.record("update", tx) }
        _ = rt.frame(at: 0.21)
        for event in ["capture", "preview", "up", "release", "mods", "move", "hover",
                      "wheel", "secondary", "drag", "poll", "update"] {
            let events = rt.state.calls[event] ?? []
            #expect(!events.isEmpty, "No \(event) events")
            #expect(events.allSatisfy { $0 }, "Lost focus in \(event)")
        }
        try rt.tryClick("button")
        #expect(rt.state.calls["blur"] == [false])
        #expect(rt.state.calls["button"] == [false])
    }

    @Test func unavailableReadOnlyAndDisabledFieldsDoNotReportEditableFocus() throws {
        for rt in [runtime(readOnly: true), runtime(disabled: true)] {
            try rt.tryClick("field")
            rt.update { s, tx in s.record("update", tx) }
            _ = rt.keyDown(KeyEvent(key: .arrowUp), at: 0.3)
            #expect(rt.state.calls["update"] == [false])
            #expect(rt.state.calls["capture"] == [false])
        }
        let rt = runtime()
        try rt.tryClick("field")
        rt.state.edit = nil
        rt.update { s, tx in s.record("unavailable", tx) }
        #expect(rt.state.calls["unavailable"] == [false])
        #expect(rt.inputVisualLine("field") == nil)
    }
}
