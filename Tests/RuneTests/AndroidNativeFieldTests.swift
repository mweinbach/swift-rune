import Foundation
import Testing
@testable import Rune

@Suite("Android input connections and autofill")
@MainActor
struct AndroidNativeFieldTests {
    struct Model {
        var draft = TextEdit("A😀B")
        var password = TextEdit("secret")
        var otp = TextEdit("")
        var hint = Autofill.oneTimeCode
        var editable = true
        var mode = InputMode.text
    }

    private func make(_ focus: String) -> Runtime<Model> {
        let runtime = Runtime(state: Model(), viewport: Vec2(360, 240), pixelScale: 3) { state, _ in
            col().size(360, 240).gap(10)
                .child(textInput(key: "draft", \Model.draft).size(200, 40)
                    .inputMode(state.mode).readOnly(!state.editable))
                .child(textInput(key: "otp", \Model.otp).size(200, 40)
                    .singleLine().inputMode(.numeric).autofill(state.hint))
                .child(textInput(key: "pw", \Model.password).size(200, 40)
                    .singleLine().secure().autofill(.currentPassword))
        }
        _ = runtime.frame(at: 0)
        runtime.update(at: 0.005) { _, tx in tx.focus(focus) }
        _ = runtime.frame(at: 0.01)
        return runtime
    }

    @Test func androidAutofillStringsAndExplicitOff() throws {
        let expected: [(Autofill, String?)] = [
            (.off, nil), (.username, "username"), (.email, "emailAddress"), (.currentPassword, "password"),
            (.newPassword, "newPassword"), (.oneTimeCode, "smsOTPCode"), (.name, "personName"),
            (.givenName, "personGivenName"), (.familyName, "personFamilyName"), (.tel, "phoneNumber"),
            (.organization, nil), (.url, nil), (.streetAddress, "streetAddress"), (.postalCode, "postalCode"),
            (.country, "addressCountry")
        ]
        for (hint, name) in expected {
            let config = try #require(AndroidEditor.config(mode: .text, singleLine: true, secure: false, autofill: hint))
            #expect(config.autofillHint == name)
            #expect(config.autofillOff == (hint == .off))
        }
        #expect(!AndroidEditorConfig.defaultMultiline.autofillOff)
    }

    @Test func scaledBoundsAndOtpAreReconciledAcrossFrames() throws {
        let runtime = make("otp")
        let first = AndroidNativeField.sample(runtime)
        let mirror = try #require(first.mirror)
        let bounds = try #require(first.boundsPx)
        #expect(bounds.count == 4 && bounds[2] - bounds[0] == 600 && bounds[3] - bounds[1] == 120)
        #expect(first.inputType == AndroidInputType.typeClassNumber)
        #expect(first.autofillHint == "smsOTPCode")
        let message = AndroidNativeEdit(key: mirror.key, session: mirror.session, text: "123456", hint: first.autofillHint)
        #expect(runtime.androidNativeEdit("autofill", edit: message, at: 0.02))
        #expect(runtime.state.otp.text == "123456")
        runtime.update(at: 0.03) { state, _ in state.hint = .off }
        _ = runtime.frame(at: 0.04)
        let off = AndroidNativeField.sample(runtime)
        #expect(off.autofillHint == nil && off.autofillOff)
        #expect(!runtime.androidNativeEdit("autofill", edit: message, at: 0.05))
        #expect(first.persistent() != off.persistent())
    }

    @Test func passwordFillReplacesValueWithoutPublishingTheSecret() throws {
        let runtime = make("pw")
        let snapshot = AndroidNativeField.sample(runtime)
        let mirror = try #require(snapshot.mirror)
        #expect(mirror.secure && mirror.text.isEmpty && mirror.anchor == 0 && mirror.focus == 0)
        #expect(snapshot.autofillHint == "password")
        #expect(snapshot.imeOptions & AndroidEditorInfo.imeFlagNoPersonalizedLearning != 0)
        var edit = AndroidNativeEdit(key: mirror.key, session: mirror.session, text: "猫🚀", hint: "password")
        #expect(runtime.androidNativeEdit("autofill", edit: edit, at: 0.02))
        #expect(runtime.state.password.text == "猫🚀")
        #expect(!runtime.androidNativeEdit("preedit", edit: edit, at: 0.03))
        let data = try JSONEncoder().encode(AndroidNativeField.sample(runtime))
        #expect(!String(decoding: data, as: UTF8.self).contains("猫"))
        edit.before = 1
        edit.after = 0
        edit.points = true
        #expect(runtime.androidNativeEdit("secureDelete", edit: edit, at: 0.04))
        #expect(runtime.state.password.text == "猫")
        edit.text = "🐈"
        #expect(runtime.androidNativeEdit("secureInsert", edit: edit, at: 0.05))
        #expect(runtime.state.password.text == "猫🐈")
    }

    @Test func onlyMatchingDocumentAndLiveConnectionCanEdit() throws {
        let runtime = make("draft")
        let first = try #require(AndroidNativeField.sample(runtime).mirror)
        var intent = AndroidNativeEdit(key: first.key, session: first.session, text: "A中B",
                                       expected: first.text, base: 0, anchor: 2, focus: 2)
        #expect(runtime.androidNativeEdit("edit", edit: intent, at: 0.02))
        #expect(runtime.state.draft.text == "A中B" && runtime.state.draft.cursor == 4)
        // Even an empty expected prefix must not authorize a stale replacement.
        intent.expected = ""
        #expect(!runtime.androidNativeEdit("edit", edit: intent, at: 0.03))
        intent.expected = "A中B"
        intent.text = "late"
        runtime.update(at: 0.04) { _, tx in tx.focus("otp") }
        _ = runtime.frame(at: 0.05)
        runtime.update(at: 0.06) { _, tx in tx.focus("draft") }
        _ = runtime.frame(at: 0.07)
        #expect(!runtime.androidNativeEdit("edit", edit: intent, at: 0.08))
        intent.session = runtime.androidInputSession
        runtime.update(at: 0.09) { state, _ in state.editable = false }
        _ = runtime.frame(at: 0.10)
        #expect(!runtime.androidNativeEdit("edit", edit: intent, at: 0.11))
        #expect(AndroidNativeField.sample(runtime).mirror == nil)
        runtime.update(at: 0.12) { state, _ in state.editable = true; state.mode = .none }
        _ = runtime.frame(at: 0.13)
        #expect(AndroidEditor.activeConfig(for: runtime) == nil)
        #expect(runtime.state.draft.text == "A中B")
    }

    @Test func runtimeClosedAndNativeFinishedCompositionsDiffer() throws {
        let runtime = make("draft")
        _ = AndroidEditor.sample(from: runtime)
        let first = runtime.androidInputSession
        let marked = AndroidTextInputAction.ime(.preedit("かな", cursorUTF8: nil, clauses: []))
        #expect(AndroidInput.applyTextInput(marked, to: runtime, at: 0.02))
        #expect(AndroidInput.applyTextInput(.finishCompositionFromIme, to: runtime, at: 0.03))
        #expect(runtime.androidInputSession == first && !runtime.imeReset)
        #expect(AndroidInput.applyTextInput(marked, to: runtime, at: 0.04))
        #expect(runtime.finishComposition(at: 0.05))
        #expect(runtime.androidInputSession != first && runtime.imeReset)
    }

    @Test func switchingAppEditorsRetiresTheOldComposition() throws {
        struct Custom {
            var name = "first"
            var secret = false
            var events: [Ime] = []
        }
        let runtime = Runtime(state: Custom(), viewport: Vec2(300, 200)) { state, _ in
            el().key(state.name).size(10, 22).imeCursor().imePurpose(state.secret ? .password : .normal)
        }
        runtime.onIme = { state, ime, _ in state.events.append(ime); return true }
        _ = runtime.frame(at: 0)
        let first = try #require(AndroidNativeField.sample(runtime).mirror)
        #expect(first.app && !first.secure)
        let old = AndroidNativeEdit(key: first.key, session: first.session, text: "あ")
        #expect(runtime.androidNativeEdit("preedit", edit: old, at: 0.01))
        _ = runtime.frame(at: 0.02)
        _ = AndroidNativeField.sample(runtime)
        #expect(runtime.isAnyImeComposing && runtime.state.events.count == 1)
        runtime.update(at: 0.03) { s, _ in s.name = "second" }
        _ = runtime.frame(at: 0.04)
        let next = try #require(AndroidNativeField.sample(runtime).mirror)
        #expect(next.session != first.session && next.key != first.key)
        #expect(!runtime.isAnyImeComposing)
        #expect(runtime.state.events == [.preedit(ImePreedit(text: "あ", cursorUTF8: 3..<3)),
                                         .preedit(ImePreedit(text: ""))])
        #expect(!runtime.androidNativeEdit("appCommit", edit: old, at: 0.05))
        let new = AndroidNativeEdit(key: next.key, session: next.session, text: "draft")
        #expect(runtime.androidNativeEdit("preedit", edit: new, at: 0.06))
        runtime.update(at: 0.07) { s, _ in s.secret = true }
        _ = runtime.frame(at: 0.08)
        let secure = AndroidNativeField.sample(runtime)
        #expect(secure.mirror?.secure == true)
        #expect(secure.imeOptions & AndroidEditorInfo.imeFlagNoPersonalizedLearning != 0)
        #expect(!runtime.isAnyImeComposing)
        #expect(!runtime.androidNativeEdit("appCommit", edit: new, at: 0.09))
    }

    @Test func utf8WindowNeverSplitsScalarsOrLineEndings() throws {
        var edit = TextEdit("A\r\n😀漢B\r\nC", multiline: true)
        edit.setSelection(anchor: 3, focus: 7)
        let window = try #require(edit.imeTextWindow(previousStart: 2, maxBytes: 6))
        #expect(window.startUTF8 == 3 && window.text == "😀" && window.selectionUTF8 == 0..<4)
        #expect(edit.imeTextWindow(maxBytes: 3) == nil)
        #expect(edit.imeTextWindow(previousStart: Int.min, maxBytes: .max)?.text == edit.text)
        #expect(edit.imeTextWindow(maxBytes: -1) == nil)
        let clipped = try #require(TextEdit.imeWindow(in: "A\r\nB", selection: 0..<0, previousStart: 0, maxBytes: 2))
        #expect(clipped.text == "A")
        edit.setPreedit("あ")
        #expect(edit.imeTextWindow() == nil)
        edit.cancelPreedit()
        edit.isSecure = true
        #expect(edit.imeTextWindow() == nil)
    }
}
