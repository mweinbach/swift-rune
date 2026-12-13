#if os(Linux)
import Rune
import RuneKit
import Testing

@MainActor
struct TextBoxMiddleClickTests {
    private struct Form {
        var input = TextEdit("alpha")
        var field = TextEdit("beta")
        var area = TextEdit("gamma")
        var grow = TextEdit("one\ntwo\nthree", multiline: true)
        var secret = TextEdit("hunter2")
        var disabled = TextEdit("locked")
        var readonly = TextEdit("fixed")
        var middleCount = 0
        var buttonCount = 0
    }

    @Test("Middle presses on field chrome target the editor before ancestor buttons or automatic scrolling")
    func middlePress() throws {
        let k = Kit.neutral(dark: true)
        let rt = Runtime(state: Form(), viewport: Vec2(400, 520)) { s, cx in
            let fields: El<Form> = col().wFull().gap(10)
                .pointerButtons([.middle])
                .onPress { $0.buttonCount += 1 }
                .child(TextInput(key: "ti", \Form.input)
                    .leadingIcon(k.glyph.search).clearButton().build(k))
                .child(TextField(key: "tf", "Field", \Form.field).copyable().build(k))
                .child(TextArea(key: "ta", \Form.area).build(k, cx: cx))
                .child(TextArea(key: "grow", \Form.grow).autoGrow(2, 2).build(k, cx: cx))
            let form: El<Form> = col().wFull().h(1200).p(12).gap(12)
                .onMiddlePress { $0.middleCount += 1 }
                .child(fields)
                .child(TextInput(key: "secret", \Form.secret).secure().build(k))
                .child(TextInput(key: "disabled", \Form.disabled).disabled().build(k))
                .child(TextInput<Form>(key: "readonly", s.readonly).build(k))
            return col().key("scroller").size(400, 520).scrollY().child(form)
        }
        var t = 0.0
        _ = rt.frame(at: t)
        func tick() {
            t += 1 / 60
            _ = rt.frame(at: t)
        }
        func rect(_ key: String) throws -> SIMD4<Float> {
            SIMD4(try #require(rt.elements().first { !$0.exiting && $0.key == key }).rect)
        }
        func press(_ point: Vec2, move: Bool = true) {
            rt.buttonDown(at: point, button: .middle, at: t)
            let end = move ? Vec2(point.x, point.y + 60) : point
            if move {
                rt.pointerMove(to: end, at: t)
                tick()
                if case .image = rt.currentCursor() { Issue.record("Field padding started automatic scrolling") }
            }
            rt.buttonUp(at: end, button: .middle, at: t)
            tick()
        }
        let leading = try rect("leading")
        press(Vec2(leading.x + leading.z / 2, leading.y + leading.w / 2))
        #expect(rt.state.input.focused && !rt.state.input.hasSelection && rt.state.input.cursor == 0)
        let field = try rect("tf-wrapper")
        press(Vec2(field.x + field.z - 32, field.y + 2))
        #expect(rt.state.field.focused && !rt.state.field.hasSelection && rt.state.field.cursor == 4)
        let area = try rect("ta")
        press(Vec2(area.x + area.z - 4, area.y + area.w - 4))
        #expect(rt.state.area.focused && !rt.state.area.hasSelection && rt.state.area.cursor == 5)
        let grow = try rect("grow")
        press(Vec2(grow.x + 2, grow.y + 2))
        #expect(rt.state.grow.focused && !rt.state.grow.hasSelection && rt.state.grow.cursor == 0)
        #expect(rt.state.middleCount == 0)
        #expect(rt.state.buttonCount == 0)

        for key in ["secret", "disabled", "readonly"] {
            let r = try rect(key)
            press(Vec2(r.x + 2, r.y + 2), move: false)
        }
        #expect(!rt.state.secret.focused && !rt.state.disabled.focused && !rt.state.readonly.focused)
        #expect(rt.state.secret.text == "hunter2")
        #expect(rt.state.disabled.text == "locked")
        #expect(rt.state.readonly.text == "fixed")
    }
}
#endif
