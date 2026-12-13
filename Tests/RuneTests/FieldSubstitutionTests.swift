import Testing
@testable import Rune

@Suite("Field substitution overrides")
@MainActor
struct FieldSubstitutionTests {
    private struct Model { var edit = TextEdit() }

    private func runtime(
        _ edit: TextEdit = TextEdit(),
        _ configure: @escaping (El<Model>) -> El<Model>
    ) -> Runtime<Model> {
        let rt = Runtime(state: Model(edit: edit), viewport: Vec2(380, 100)) { _, _ in
            configure(textInput(key: "body", \Model.edit).size(370, 80).autofocus(true))
        }
        _ = rt.frame(at: 0)
        return rt
    }

    private func type(_ string: String, in rt: Runtime<Model>) {
        var now = 0.0
        for scalar in string.unicodeScalars {
            now += 0.01
            _ = rt.keyDown(.init(key: .text(String(scalar))), at: now)
            _ = rt.frame(at: now + 0.001)
        }
    }

    @Test func scopedOverridesComposeWithModelAndPreserveItsSettings() {
        let rt = runtime(TextEdit().withSubstitutions(.none.withSmartDashes(true))) {
            $0.smartQuotes().textReplacement().textReplacements([.init("omw", "custom")])
        }
        Spell.withTestQuotes(.init(doubleOpen: "«", doubleClose: "»")) {
            Spell.withTestReplacements([.init("omw", "system"), .init("abc", "other")]) {
                type("\"omw\" -- abc ", in: rt)
            }
        }
        #expect(rt.state.edit.text == "«omw» – other ")
        #expect(rt.state.edit.substitutions() == .none.withSmartDashes(true))
        #expect(rt.state.edit.quoteStyle() == nil && rt.state.edit.textReplacements().isEmpty)
        #expect(rt.performEditAction(.undo, at: 1))
        #expect(rt.state.edit.text == "«omw» – abc ")
    }

    @Test func customEntriesTakePrecedenceAndImeCommitsExpandAtomically() {
        Spell.withTestReplacements([.init("omw", "system"), .init("ok", "yes")]) {
            let rt = runtime { $0.textSubstitutions(.prose).textReplacements([.init("omw", "local")]) }
            type("omw ", in: rt)
            #expect(rt.state.edit.text == "local ")
            _ = rt.dispatchImeEvent(.commit("ok"), at: 0.05)
            _ = rt.dispatchImeEvent(.commit(" "), at: 0.06)
            _ = rt.frame(at: 0.07)
            #expect(rt.state.edit.text == "local yes ")
            #expect(rt.performEditAction(.undo, at: 0.08))
            #expect(rt.state.edit.text == "local ok ")
        }
    }

    @Test func disabledModesAndPasswordsOverrideModelSettings() {
        for mode in [InputMode.email, .url, .decimal, .numeric, .tel, .none] {
            let rt = runtime(TextEdit().withSubstitutions(.prose)) {
                $0.textSubstitutions(.prose).inputMode(mode)
            }
            type("\"--", in: rt)
            #expect(rt.state.edit.text == "\"--")
            #expect(rt.state.edit.substitutions() == .prose)
        }
        let password = runtime(TextEdit().withSubstitutions(.prose)) {
            $0.secure().textSubstitutions(.prose)
        }
        type("\"--", in: password)
        #expect(password.state.edit.text == "\"--")
        let search = runtime { $0.inputMode(.search).smartDashes() }
        type("--", in: search)
        #expect(search.state.edit.text == "–")
    }
}
