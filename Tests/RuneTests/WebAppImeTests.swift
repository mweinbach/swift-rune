import Foundation
import Testing
@testable import Rune

@Suite("Web IME for app-drawn editors") @MainActor
struct WebAppImeTests {
    @Test func everyFocusAndCursorCombination() {
        for focused in [false, true] {
            for editable in [false, true] {
                for area in [false, true] {
                    for secure in [false, true] {
                        let target = WebImeTarget.classify(
                            hasFocusedInput: focused, editable: editable,
                            hasImeArea: area, secure: secure
                        )
                        let expected: WebImeTarget = editable ? .field
                            : (!focused && area && !secure ? .appCursor : .none)
                        #expect(target == expected)
                    }
                }
            }
        }
    }

    @Test func convertsRangesAndRejectsMalformedCommits() {
        #expect(WebImeTarget.parse(phase: "enabled") == .enabled)
        #expect(WebImeTarget.parse(phase: "disabled") == .disabled)
        #expect(WebImeTarget.parse(phase: "unknown") == nil)
        #expect(WebImeTarget.parse(phase: nil) == nil)
        let cases: [(String, Int?, Int?, Range<Int>?)] = [
            ("", 0, 0, nil), ("日本", 0, 1, 0..<3), ("日本", 2, 1, 3..<6),
            ("a😀b", 1, 3, 1..<5), ("a😀b", 2, 3, 6..<6), ("ab", 0, 99, 2..<2),
            ("か", nil, nil, 3..<3), ("é", -1, 0, 2..<2), ("e\u{301}", 1, 2, 1..<3)
        ]
        for (text, start, end, range) in cases {
            let event = WebImeTarget.parse(phase: "preedit", text: text, start: start, end: end)
            #expect(event == .preedit(.init(text: text, cursorUTF8: range)))
        }
        #expect(WebImeTarget.parse(phase: "commit", text: "") == nil)
        #expect(WebImeTarget.parse(phase: "commit", text: "👨‍👩‍👧‍👦") == .commit("👨‍👩‍👧‍👦"))
    }

    @Test func acceptsFinishingAnExistingCompositionButRejectsStaleInput() {
        let mark = Ime.preedit(.init(text: "か", cursorUTF8: 0..<3))
        let clear = Ime.preedit(.init(text: ""))
        let commit = Ime.commit("家")
        for event in [mark, clear, commit, .enabled, .disabled] {
            #expect(WebImeTarget.appCursor.accepts(event, composing: false))
        }
        #expect(!WebImeTarget.appCursor.accepts(.select(0..<1), composing: false))
        for target in [WebImeTarget.field, .none] {
            for composing in [true, false] {
                #expect(target.accepts(.disabled, composing: composing))
                #expect(!target.accepts(.enabled, composing: composing))
                #expect(!target.accepts(mark, composing: composing))
                #expect(target.accepts(clear, composing: composing) == composing)
                #expect(target.accepts(commit, composing: composing) == composing)
            }
        }
    }

    private struct Document {
        var caret = false
        var locked = false
        var secure = false
        var field = TextEdit("")
        var events: [Ime] = []
    }

    @Test func drawnCursorAndOrdinaryFieldsHandOffOneEmptyProxy() throws {
        let spec = AppSpec<Document>(title: "IME", size: Vec2(320, 200), state: Document()) { state, _ in
            col().size(320, 200)
                .child(el().size(200, 28).secure(state.secure).readOnly(state.locked)
                    .child(textInput(key: "field", \.field).size(200, 28)))
                .child(text("App-drawn document").key("doc").size(300, 60).selectable(true).caretBrowsing(true))
                .child(state.caret ? el().size(2, 18).imeCursor() : el())
        }
        let host = WebAppHost(spec: spec)
        host.runtime.onIme = { state, event, _ in state.events.append(event); return true }
        let browser = WebBrowserSession(host)
        func sync(_ time: Double) {
            _ = host.runtime.frame(at: time)
            host.syncField(activate: false)
        }
        func send(_ data: String, at now: Double) -> Bool {
            browser.send(Data(data.utf8), at: now)
        }
        sync(0)
        host.runtime.update(at: 0.1) { _, tx in tx.focus("doc") }
        sync(0.11)
        #expect(host.runtime.webImeTarget == .none)
        #expect(host.fieldMirror == nil)
        #expect(!send(#"{"kind":"ime","phase":"commit","text":"drop"}"#, at: 0.12))
        host.runtime.update(at: 0.2) { state, _ in state.caret = true }
        sync(0.21)
        #expect(host.runtime.webImeTarget == .appCursor)
        let proxy = try #require(host.fieldMirror)
        #expect(proxy.appIme && proxy.key.isEmpty && proxy.text.isEmpty)
        #expect(proxy.caret == host.runtime.imeCursorArea)
        #expect(browser.takeField() != nil)
        host.syncField(activate: false)
        #expect(browser.takeField() == nil)
        #expect(send(#"{"kind":"ime","phase":"enabled"}"#, at: 0.22))
        #expect(send(#"{"kind":"ime","phase":"preedit","text":"日本","start":0,"end":1}"#, at: 0.23))
        #expect(send(#"{"kind":"ime","phase":"commit","text":"日本"}"#, at: 0.24))
        let expected: [Ime] = [.enabled, .preedit(.init(text: "日本", cursorUTF8: 0..<3)), .commit("日本")]
        #expect(host.runtime.state.events == expected)
        #expect(send(#"{"kind":"ime","phase":"preedit","text":"か","start":"bad","end":1}"#, at: 0.25))
        host.runtime.update(at: 0.3) { _, tx in tx.focus("field") }
        sync(0.31)
        let field = try #require(host.fieldMirror)
        #expect(!field.appIme && !field.key.isEmpty)
        #expect(send(#"{"kind":"ime","phase":"disabled"}"#, at: 0.32))
        let ending: [Ime] = [.preedit(.init(text: "か", cursorUTF8: 3..<3)), .preedit(.init(text: "")), .disabled]
        #expect(host.runtime.state.events == expected + ending)
        #expect(!send(#"{"kind":"ime","phase":"commit","text":"stale"}"#, at: 0.33))
        #expect(host.runtime.state.field.text.isEmpty)
        host.runtime.update(at: 0.4) { state, _ in state.locked = true }
        sync(0.41)
        #expect(host.fieldMirror == nil)
        host.runtime.update(at: 0.5) { state, _ in
            state.locked = false
            state.secure = true
            state.field = TextEdit("secret")
        }
        sync(0.51)
        let secure = try #require(host.fieldMirror)
        #expect(secure.secure && !secure.appIme && secure.text.isEmpty)
        host.runtime.update(at: 0.6) { _, tx in tx.blur() }
        sync(0.61)
        #expect(host.fieldMirror?.appIme == true)
        host.runtime.update(at: 0.7) { state, _ in state.caret = false }
        sync(0.71)
        #expect(host.fieldMirror == nil)
    }
}

extension WebAppImeTests {
    @Test func replacementOfACommittedWordDuringReconversion() throws {
        let spec = AppSpec<Document>(title: "Reconversion", size: Vec2(320, 80),
            state: Document(field: TextEdit("🦀 hello "))) { _, _ in
            textInput(key: "field", \.field).size(300, 40).autofocus()
        }
        let host = WebAppHost(spec: spec)
        let session = WebBrowserSession(host)
        _ = host.runtime.frame(at: 0)
        host.syncField(activate: false)
        let key = try #require(host.fieldMirror?.key)
        func send(_ phase: String, _ text: String, start: Int = 0, end: Int = 6, at time: Double) throws -> Bool {
            let event: [String: Any] = [
                "kind": phase, "key": key, "base": 5, "expected": "hello ",
                "start": start, "end": end, "text": text, "anchor": text.utf16.count, "focus": text.utf16.count
            ]
            return session.send(try JSONSerialization.data(withJSONObject: event), at: time)
        }
        #expect(try send("preedit", "hello", at: 0.05))
        #expect(host.runtime.state.field.text == "🦀 hello ")
        #expect(host.runtime.state.field.display().text == "🦀 hello")
        #expect(try send("preedit", "help", at: 0.1))
        #expect(host.runtime.state.field.display().text == "🦀 help")
        #expect(try send("edit", "help", at: 0.15))
        let committed = host.runtime.state.field
        #expect(committed.text == "🦀 help")
        #expect(committed.preedit == nil)
        #expect(committed.cursor == committed.text.utf8.count)
        #expect(try !send("edit", "stale", at: 0.2))
        #expect(host.runtime.state.field.text == committed.text)
    }

    @Test func utf16OffsetChecksProtectSurrogatesAndTheEndOfTheSnapshot() throws {
        let spec = AppSpec<Document>(title: "Offsets", size: Vec2(320, 80),
            state: Document(field: TextEdit("é🦀 tail"))) { _, _ in
            textInput(key: "field", \.field).size(300, 40).autofocus()
        }
        let host = WebAppHost(spec: spec)
        _ = host.runtime.frame(at: 0)
        host.syncField(activate: false)
        let key = try #require(host.fieldMirror?.key)
        func edit(_ start: Int, _ end: Int, base: Int = 2) -> Bool {
            host.handleFieldReplacement(key: key, base: base, expected: "🦀 ", start: start, end: end,
                                        text: "x", preedit: false, anchor: 1, focus: 1, at: 0.1)
        }
        #expect(!edit(1, 2))
        #expect(!edit(0, 4))
        #expect(!edit(2, 0))
        #expect(!edit(0, 2, base: 1))
        #expect(!edit(0, 2, base: Int.max))
        #expect(host.runtime.state.field.text == "é🦀 tail")
        #expect(edit(0, 2))
        #expect(host.runtime.state.field.text == "éx tail")
        #expect(host.runtime.state.field.cursor == 3)
    }

    @Test func domPositionsAndInternationalChordsReachTx() throws {
        struct Seen {
            var keys: [Key] = []
            var positions: [PhysicalKeyCode?] = []
            var bases: [Character?] = []
        }
        var spec = AppSpec<Seen>(title: "Keys", size: Vec2(100, 100), state: Seen()) { _, _ in el() }
        spec.onKey = { seen, event, tx in
            seen.keys.append(event.key)
            seen.positions.append(tx.physicalKey())
            seen.bases.append(tx.keyBase())
            return true
        }
        let host = WebAppHost(spec: spec)
        let session = WebBrowserSession(host)
        _ = host.runtime.frame(at: 0)
        let events: [(String, String, Bool, Bool)] = [
            ("Enter", "NumpadEnter", false, false), ("0", "Numpad0", false, false),
            ("<", "IntlBackslash", false, false), ("CapsLock", "CapsLock", false, false),
            ("BrowserBack", "BrowserBack", false, false), (" ", "Space", true, false),
            ("м", "KeyV", true, false), ("ö", "Semicolon", true, false), ("+", "Equal", true, true)
        ]
        for (index, event) in events.enumerated() {
            let message: [String: Any] = [
                "kind": "key", "key": event.0, "code": event.1, "ctrl": event.2, "shift": event.3
            ]
            _ = session.send(try JSONSerialization.data(withJSONObject: message), at: Double(index + 1))
        }
        let state = host.runtime.state
        #expect(state.keys == [.enter, .text("0"), .text("<"), .capsLock, .browserBack, .space,
                               .command("v"), .command(";"), .command("+")])
        let positions: [PhysicalKeyCode?] = [.numpadEnter, .numpad0, .intlBackslash, .capsLock,
                                              .browserBack, .space, .keyV, .semicolon, .equal]
        #expect(state.positions == positions)
        #expect(Array(state.bases.suffix(4)) == [" ", "м", "ö", nil])
    }
}
