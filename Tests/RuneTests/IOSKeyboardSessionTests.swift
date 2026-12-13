import Foundation
import Testing
@testable import Rune

@Suite("iOS text traits, responder identity and composition")
@MainActor
struct IOSKeyboardSessionTests {
    struct Model {
        var a = TextEdit()
        var b = TextEdit()
        var mode = InputMode.text
        var disabled = false
        var readOnly = false
        var secure = false
        var modal = false
        var appEditor: String?
        var events: [Ime] = []
        var submitted: [String] = []
        var advance = false
    }

    private func make(_ focus: String? = "a", app: String? = nil) -> Runtime<Model> {
        let runtime = Runtime(state: Model(appEditor: app), viewport: Vec2(320, 180)) { state, _ in
            var root = col().w(320).h(180)
                .child(textInput(key: "a", \Model.a).w(280).h(44).singleLine()
                    .inputMode(state.mode).autofill(.username).secure(state.secure)
                    .disabled(state.disabled).readOnly(state.readOnly)
                    .onSubmit { s, value, tx in
                        s.submitted.append(value)
                        if s.advance { tx.focus("b") }
                    })
                .child(textInput(key: "b", \Model.b).w(280).h(44).singleLine(false))
            if let key = state.appEditor { root = root.child(el().key(key).size(2, 20).imeCursor()) }
            if state.modal { root = root.child(el().key("sheet").size(80, 80).modal(true).modalTrap()) }
            return root
        }
        runtime.onIme = { model, event, _ in model.events.append(event); return true }
        _ = runtime.frame(at: 0)
        if let focus {
            runtime.update(at: 0.001) { _, tx in tx.focus(focus) }
            _ = runtime.frame(at: 0.01)
        }
        return runtime
    }

    private func opened(_ runtime: Runtime<Model>) throws -> (IOSKeyboardSession, IOSKeyboardToken) {
        var state = IOSKeyboardSession()
        let update = state.sync(runtime.iosKeyboardSample())
        let active = try #require(state.active)
        #expect(update.effects == [.open(active.id, active.traits)])
        return (state, active.id)
    }

    @Test func traitsMapEveryInputModeAndPurpose() throws {
        let modes: [InputMode] = [.text, .url, .email, .numeric, .tel, .decimal, .search, .none]
        for mode in modes {
            for secure in [false, true] {
                for single in [false, true] {
                    let value = IOSKeyboardTraits(mode: mode, singleLine: single, secure: secure, autofill: .oneTimeCode)
                    if mode == .none { #expect(value == nil); continue }
                    let traits = try #require(value)
                    #expect(traits.secure == secure && traits.singleLine == single)
                    #expect(traits.autofill == .oneTimeCode)
                    #expect(traits.corrections == (!secure && (mode == .text || mode == .search)))
                    #expect(traits.capitalizeSentences == (!secure && mode == .text))
                    let keyboard: IOSKeyboardTraits.Keyboard = switch mode {
                    case .numeric: .number
                    case .tel: .phone
                    case .decimal: .decimal
                    case .url: secure ? .standard : .url
                    case .email: secure ? .standard : .email
                    default: .standard
                    }
                    #expect(traits.keyboard == keyboard)
                    let action: IOSKeyboardTraits.ReturnKey = mode == .search ? .search :
                        (!single ? .standard : (keyboard == .url ? .go : .done))
                    #expect(traits.returnKey == action)
                }
            }
        }
        for purpose in [ImePurpose.normal, .password, .terminal] {
            let traits = IOSKeyboardTraits(purpose: purpose)
            #expect(traits.secure == (purpose == .password))
            #expect(traits.corrections == (purpose == .normal))
            #expect(traits.autofill == nil && traits.returnKey == .standard)
        }
    }

    @Test func synchronousReadbackDictationAutocorrectionAndSubmit() throws {
        let runtime = make()
        var (state, id) = try opened(runtime)
        #expect(state.active?.traits.autofill == .username)
        let dictation = try #require(state.mutate(id) { $0.insert("hello wurld") })
        #expect(state.active?.document.text == "hello wurld" && runtime.state.a.text.isEmpty)
        runtime.deliverIOSKeyboard(dictation, at: 0.02)
        let correction = try #require(state.mutate(id) { $0.replace(6..<11, with: "世界") })
        runtime.deliverIOSKeyboard(correction, at: 0.03)
        let submit = try #require(state.mutate(id) { $0.insert("\r") })
        runtime.deliverIOSKeyboard(submit, at: 0.04)
        _ = runtime.frame(at: 0.05)
        #expect(runtime.state.a.text == "hello 世界")
        #expect(runtime.state.submitted == ["hello 世界"])
        #expect(runtime.state.events.isEmpty)
        let result = state.sync(runtime.iosKeyboardSample())
        #expect(result.effects.isEmpty)
    }

    @Test func queuedEditsAreScopedToFocusEvenOnSamePath() throws {
        let runtime = make()
        var (state, id) = try opened(runtime)
        let stale = try #require(state.mutate(id) { $0.insert("stale") })
        runtime.update(at: 0.02) { _, tx in tx.focus("b") }
        #expect(!runtime.deliverIOSKeyboard(stale, at: 0.03))
        _ = runtime.frame(at: 0.04)
        let next = state.sync(runtime.iosKeyboardSample())
        let current = try #require(state.active)
        #expect(next.effects == [.retire(id, resign: false), .open(current.id, current.traits)])
        #expect(next.closed == stale.target && id != current.id)
        let invalid = state.mutate(id) { $0.insert("no") }
        #expect(invalid == nil)
        let b = try #require(state.mutate(current.id) { $0.insert("late") })
        runtime.update(at: 0.05) { _, tx in tx.blur() }
        _ = runtime.frame(at: 0.06)
        runtime.update(at: 0.07) { _, tx in tx.focus("b") }
        _ = runtime.frame(at: 0.08)
        #expect(!runtime.deliverIOSKeyboard(b, at: 0.09))
        #expect(runtime.state.a.text.isEmpty && runtime.state.b.text.isEmpty)
        let closed = state.sync(nil)
        #expect(closed.effects == [.retire(current.id, resign: true)])
    }

    @Test func staleEditsRespectDisablementReadOnlyInputModeModalAndSecrecy() throws {
        for flag in 0..<5 {
            let runtime = make()
            var (state, id) = try opened(runtime)
            let old = try #require(state.mutate(id) { $0.insert("stale") })
            runtime.update(at: 0.02) { value, _ in
                switch flag {
                case 0: value.disabled = true
                case 1: value.readOnly = true
                case 2: value.mode = .none
                case 3: value.modal = true
                default: value.secure = true
                }
            }
            _ = runtime.frame(at: 0.03)
            #expect(!runtime.deliverIOSKeyboard(old, at: 0.04))
            #expect(runtime.state.a.text.isEmpty)
            let update = state.sync(runtime.iosKeyboardSample())
            #expect(update.closed == old.target)
            if flag == 0 {
                // Disabling a focused control hands focus to the next tab
                // stop. The replacement gets a clean session of its own.
                let next = try #require(state.active)
                #expect(runtime.focusedKey == "b")
                #expect(next.id != id && runtime.state.b.text.isEmpty)
                #expect(state.mutate(id) { $0.insert("late") } == nil)
                let insert = try #require(state.mutate(next.id) { $0.insert("new") })
                #expect(runtime.deliverIOSKeyboard(insert, at: 0.05))
                #expect(runtime.state.b.text == "new" && runtime.state.a.text.isEmpty)
            } else if flag == 4 {
                let fresh = try #require(state.active)
                #expect(fresh.traits.secure && fresh.id != id)
                let secret = try #require(state.mutate(fresh.id) { $0.insert("秘密") })
                runtime.deliverIOSKeyboard(secret, at: 0.05)
                #expect(runtime.state.a.text == "秘密" && runtime.state.events.isEmpty)
                #expect(state.active?.document.text == "")
            } else {
                #expect(state.active == nil)
            }
        }
    }

    @Test func runtimeFinishRotatesButUIKitUnmarkKeepsIdentity() throws {
        let runtime = make()
        var (state, id) = try opened(runtime)
        let begin = try #require(state.mutate(id) { $0.setMarked("한", selectionUTF16: NSRange(location: 1, length: 0)) })
        runtime.deliverIOSKeyboard(begin, at: 0.02)
        _ = runtime.consumeImeReset()
        let unmark = try #require(state.mutate(id) { $0.unmark() })
        runtime.deliverIOSKeyboard(unmark, at: 0.03)
        #expect(runtime.state.a.text == "한" && !runtime.imeReset)
        #expect(runtime.iosKeyboardSample()?.target == begin.target)
        runtime.deliverIOSKeyboard(begin, at: 0.04)
        let stale = try #require(state.mutate(id) { $0.insert("late") })
        #expect(runtime.finishComposition(at: 0.05))
        #expect(!runtime.deliverIOSKeyboard(stale, at: 0.06))
        #expect(runtime.state.a.text == "한한")
        #expect(runtime.iosKeyboardSample()?.target != begin.target)
    }

    @Test func traitChangesWaitForCompositionAndDocumentUpdatesDoNotLoop() throws {
        let runtime = make()
        var (state, id) = try opened(runtime)
        let begin = try #require(state.mutate(id) { $0.setMarked("に", selectionUTF16: NSRange(location: 1, length: 0)) })
        runtime.deliverIOSKeyboard(begin, at: 0.02)
        runtime.update(at: 0.03) { value, _ in value.mode = .email }
        _ = runtime.frame(at: 0.04)
        let deferred = state.sync(runtime.iosKeyboardSample())
        #expect(deferred.effects.isEmpty)
        #expect(state.active?.traits.keyboard == .standard)
        let unmark = try #require(state.mutate(id) { $0.unmark() })
        #expect(unmark.reload?.keyboard == .email)
        runtime.deliverIOSKeyboard(unmark, at: 0.05)
        runtime.update(at: 0.06) { value, _ in value.a = TextEdit("external") }
        _ = runtime.frame(at: 0.07)
        let report = state.sync(runtime.iosKeyboardSample())
        let repeatReport = state.sync(runtime.iosKeyboardSample())
        #expect(report.effects == [.notify(id)])
        #expect(repeatReport.effects.isEmpty)
    }

    @Test func externalResignCommitsAndOnlyAFreshFieldTapReopens() throws {
        let runtime = make()
        var (state, id) = try opened(runtime)
        let begin = try #require(state.mutate(id) { $0.setMarked("好", selectionUTF16: NSRange(location: 1, length: 0)) })
        runtime.deliverIOSKeyboard(begin, at: 0.02)
        #expect(IOSKeyboardSession().dismissActive() == nil)
        #expect(state.dismissActive() == .dismiss(id))
        // No state transition until the correct responder confirms resignation.
        #expect(state.dismissActive() == .dismiss(id))
        let close = state.resigned(id)
        #expect(state.dismissActive() == nil)
        let target = try #require(close)
        #expect(runtime.closeIOSKeyboard(target, at: 0.03))
        _ = runtime.frame(at: 0.04)
        #expect(runtime.state.a.text == "好")
        let old = state.mutate(id) { $0.insert("no") }
        #expect(old == nil)
        let idle = state.sync(runtime.iosKeyboardSample(), fieldTap: runtime.takeFieldTap())
        #expect(idle.effects.isEmpty)
        runtime.touch(id: 1, phase: .started, at: Vec2(14, 20), time: 0.05)
        #expect(!runtime.takeFieldTap())
        runtime.touch(id: 1, phase: .ended, at: Vec2(14, 20), time: 0.06)
        _ = runtime.frame(at: 0.07)
        let tapped = state.sync(runtime.iosKeyboardSample(), fieldTap: runtime.takeFieldTap())
        #expect(tapped.effects.contains(.reopen(id)))
        #expect(!runtime.takeFieldTap())
    }

    @Test func abandonedAppEditorClearsWithoutCommittingAndNeverReceivesFieldIME() throws {
        let runtime = make(nil, app: "app1")
        var (state, id) = try opened(runtime)
        let send = try #require(state.mutate(id) { $0.setMarked("あ", selectionUTF16: NSRange(location: 1, length: 0)) })
        runtime.deliverIOSKeyboard(send, at: 0.02)
        _ = runtime.frame(at: 0.03)
        #expect(runtime.isAnyImeComposing)
        runtime.update(at: 0.04) { s, _ in s.appEditor = "app2" }
        _ = runtime.frame(at: 0.05)
        let switched = state.sync(runtime.iosKeyboardSample())
        #expect(switched.closed == send.target && state.active?.document.marked == nil)
        runtime.closeIOSKeyboard(send.target, at: 0.06)
        #expect(runtime.state.events == [.preedit(ImePreedit(text: "あ", cursorUTF8: 3..<3)), .preedit(ImePreedit(text: ""))])
        let second = try #require(state.active?.id)
        let app = try #require(state.mutate(second) { $0.setMarked("app", selectionUTF16: NSRange(location: 3, length: 0)) })
        runtime.deliverIOSKeyboard(app, at: 0.07)
        runtime.update(at: 0.08) { _, tx in tx.focus("a") }
        _ = runtime.frame(at: 0.09)
        let changed = state.sync(runtime.iosKeyboardSample())
        #expect(changed.closed == app.target)
        let field = try #require(state.active?.id)
        let pre = try #require(state.mutate(field) { $0.setMarked("field", selectionUTF16: NSRange(location: 5, length: 0)) })
        runtime.deliverIOSKeyboard(pre, at: 0.10)
        runtime.closeIOSKeyboard(app.target, at: 0.11)
        #expect(runtime.state.a.preedit?.text == "field")
        let finish = try #require(state.mutate(field) { $0.unmark() })
        runtime.deliverIOSKeyboard(finish, at: 0.12)
        #expect(runtime.state.a.text == "field")
        for event in runtime.state.events {
            if case .commit(let value) = event { #expect(value != "field") }
            if case .preedit(let preedit) = event { #expect(preedit.text != "field") }
        }
    }

    @Test func appTargetFollowsCommittedTreeAndModalScope() throws {
        let runtime = make("a", app: "canvas")
        guard case .field = runtime.iosKeyboardSample()?.target else {
            Issue.record("A writable field takes priority over the app cursor")
            return
        }
        runtime.update(at: 0.02) { state, _ in state.mode = .none }
        _ = runtime.frame(at: 0.03)
        #expect(runtime.iosKeyboardSample() == nil)
        runtime.update(at: 0.04) { state, _ in state.mode = .text; state.readOnly = true }
        _ = runtime.frame(at: 0.05)
        runtime.imeCursorArea = nil
        guard case .app(let path, _) = runtime.iosKeyboardSample()?.target else {
            Issue.record("A read-only field must not own the app keyboard")
            return
        }
        #expect(runtime.currentNodeIndex(path).map { runtime.flatNodes[$0].key } == "canvas")
        #expect(AndroidEditor.activeConfig(for: runtime) == .defaultMultiline)
        runtime.update(at: 0.06) { state, _ in state.modal = true }
        _ = runtime.frame(at: 0.07)
        runtime.imeCursorArea = [0, 0, 1, 22]
        #expect(runtime.iosKeyboardSample() == nil)
        #expect(AndroidEditor.activeConfig(for: runtime) == nil)
    }

    @Test func recheckBetweenEditsProtectsNextField() throws {
        let runtime = make()
        runtime.update(at: 0.02) { s, _ in s.advance = true }
        _ = runtime.frame(at: 0.03)
        let sample = try #require(runtime.iosKeyboardSample())
        let edits = IOSKeyboardSession.Delivery(target: sample.target, secure: false,
                                               edits: [.key(.enter), .key(.text("late"))], reload: nil)
        runtime.deliverIOSKeyboard(edits, at: 0.04)
        _ = runtime.frame(at: 0.05)
        #expect(runtime.focusedKey == "b")
        #expect(runtime.state.b.text.isEmpty)
    }

    @Test func fullDocumentBridgePreservesSelectionInsidePreeditAndBoundsPartialSurrogates() {
        let runtime = make("b")
        runtime.update(at: 0.02) { state, _ in state.b = TextEdit("abc\nA🌏B", multiline: true) }
        _ = runtime.frame(at: 0.03)
        #expect(IOSTextInputBridge.text(in: runtime, utf16Range: 6..<7) == "🌏")
        #expect(IOSTextInputBridge.setSelection(in: runtime, utf16Range: 5..<6, at: 0.04))
        #expect(IOSTextInputBridge.setMarkedText(in: runtime, "🙂好", selectedUTF16Range: NSRange(location: 1, length: Int.max), at: 0.05))
        #expect(IOSTextInputBridge.snapshot(of: runtime)?.displayText == "abc\nA🙂好B")
        #expect(IOSTextInputBridge.setSelection(in: runtime, utf16Range: 7..<8, at: 0.06))
        #expect(runtime.state.b.preedit?.cursor == 4..<7)
        #expect(IOSTextInputBridge.deleteBackward(in: runtime, at: 0.07))
        #expect(runtime.state.b.preedit?.text == "🙂")
        #expect(IOSTextInputBridge.replace(in: runtime, utf16Range: 4..<7, with: "OK", at: 0.08))
        #expect(runtime.state.b.text == "abc\nOKB")
    }
}
