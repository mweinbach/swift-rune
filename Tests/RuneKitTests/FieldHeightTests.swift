import Testing
@testable import Rune
@testable import RuneKit

@Suite("Value clipping and scrubbing fill the height of each field")
@MainActor
struct FieldHeightTests {
    private struct Form {
        var text = TextEdit("Search")
        var number = NumberFieldState(10)
    }

    @Test(arguments: [false, true])
    func textInput(withIcon: Bool) throws {
        let kit = Kit.neutral(dark: true)
        let rt = Runtime(state: Form(), viewport: Vec2(240, 100), systemDark: true) { _, cx in
            var field = TextInput<Form>(key: "field", \.text).height(36)
            if withIcon { field = field.leadingIcon(kit.glyph.clear) }
            return col().p(8).child(field.build(kit, cx: cx))
        }
        rt.frame(at: 0)
        try checkGeometry(rt)
    }

    @Test(arguments: [false, true])
    func numberField(withPrefix: Bool) throws {
        let kit = Kit.neutral(dark: true)
        let rt = Runtime(state: Form(), viewport: Vec2(240, 100), systemDark: true) { s, cx in
            var field = NumberField<Form>(key: "field", s.number, \.number)
                .height(36).scrub().stepper()
            if withPrefix { field = field.prefix("X") }
            return col().p(8).child(field.build(kit, cx: cx))
        }
        rt.frame(at: 0)
        try checkGeometry(rt)
        let target = try #require(rt.element(byKey: withPrefix ? "prefix" : "scrub")).rect
        #expect(target[1] == 8)
        #expect(target[3] == 36)
        let stepper = try #require(rt.element(byKey: "stepper")).rect
        #expect(stepper[1] + stepper[3] / 2 == 26)
    }

    private func checkGeometry(_ rt: Runtime<Form>) throws {
        let value = try #require(rt.element(byKey: "value")).rect
        #expect(value[1] == 8)
        #expect(value[3] == 36)
        let editor = try #require(rt.element(byKey: "field-input")).rect
        #expect(editor[3] < value[3])
        #expect(editor[1] + editor[3] / 2 == 26)
    }
}
