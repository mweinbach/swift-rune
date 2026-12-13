import Testing
@testable import Rune

@Suite("Input amendments in the runtime")
struct RuntimeAmendTextTests {
    private struct Form {
        var edit: TextEdit
        var events: [SIMD2<Int>] = []
        var changed: [String] = []
    }

    private func make(_ text: String, caret: Int = 0, digits: Bool = false) -> Runtime<Form> {
        var field = TextEdit(text)
        field.focused = true
        field.setCaret(caret)
        let rt = Runtime(state: Form(edit: field), viewport: Vec2(200, 40)) { _, _ in
            textInput(key: "code", \Form.edit).singleLine().size(200, 40)
                .onInputChange { state, _ in
                    let draft = state.edit.text
                    let amended = digits
                        ? draft.filter { $0.isASCII && $0.isNumber }
                        : draft.map { $0 == "i" ? "İ" : $0.uppercased() }.joined()
                    state.edit.amendText(amended)
                    state.changed.append(state.edit.text)
                }
                .onInputSelection { state, _ in
                    state.events.append(SIMD2(state.edit.anchor, state.edit.cursor))
                }
        }
        _ = rt.frame(at: 0)
        return rt
    }

    private func key(_ rt: Runtime<Form>, _ key: Key, _ mods: Mods = .none) {
        _ = rt.keyDown(KeyEvent(key: key, mods: mods), at: 0)
        _ = rt.frame(at: 0)
    }

    @Test func unicodeExpansionPasteImeUndoAndRedo() {
        let rt = make("")
        for input in ["a", "i", "c"] { key(rt, .text(input)) }
        #expect(rt.state.edit.text == "AİC")
        #expect(rt.state.edit.cursor == 4)
        #expect(rt.state.edit.historyLen().undo == 1)
        #expect(rt.state.events == [SIMD2(1, 1), SIMD2(3, 3), SIMD2(4, 4)])
        key(rt, .command("z"), Mods(cmd: true))
        #expect(rt.state.edit.text.isEmpty && rt.state.edit.cursor == 0)
        #expect(rt.state.edit.historyLen().redo == 1)
        key(rt, .command("z"), Mods(shift: true, cmd: true))
        #expect(rt.state.edit.text == "AİC" && rt.state.edit.cursor == 4)
        #expect(rt.state.edit.historyLen().undo == 1)
        rt.paste("de")
        _ = rt.frame(at: 0)
        #expect(rt.state.edit.text == "AİCDE" && rt.state.edit.cursor == 6)
        #expect(rt.state.edit.historyLen().undo == 2)
        #expect(rt.state.events.last == SIMD2(6, 6))
        let changes = rt.state.changed.count
        _ = rt.ime(.preedit(ImePreedit(text: "fg", cursorUTF8: 2..<2)), at: 0)
        _ = rt.frame(at: 0)
        #expect(rt.state.changed.count == changes)
        #expect(rt.state.edit.preedit?.text == "fg")
        _ = rt.ime(.commit("fg"), at: 0)
        _ = rt.frame(at: 0)
        #expect(rt.state.edit.text == "AİCDEFG" && rt.state.edit.cursor == 8)
        #expect(rt.state.edit.historyLen().undo == 3)
        #expect(rt.state.events.last == SIMD2(8, 8))
        key(rt, .command("z"), Mods(cmd: true))
        #expect(rt.state.edit.text == "AİCDE")
    }

    @Test func rejectedLettersDoNotCreateUndoOrSelectionChanges() {
        let rt = make("12", caret: 1, digits: true)
        key(rt, .text("x"))
        #expect(rt.state.edit.text == "12" && rt.state.edit.cursor == 1)
        #expect(rt.state.edit.historyLen().undo == 0)
        #expect(rt.state.events.isEmpty)
        for input in ["9", "z", "8"] { key(rt, .text(input)) }
        #expect(rt.state.edit.text == "1982" && rt.state.edit.cursor == 3)
        #expect(rt.state.events == [SIMD2(2, 2), SIMD2(3, 3)])
        #expect(rt.state.edit.historyLen().undo == 1)
        key(rt, .command("z"), Mods(cmd: true))
        #expect(rt.state.edit.text == "12" && rt.state.edit.cursor == 1)
    }

    @Test func cutAndUndoNotifyOnceAndObserversSeeCommittedCarets() {
        let rt = make("OK", caret: 2)
        _ = rt.performEditAction(.selectAll, at: 0)
        _ = rt.performEditAction(.cut, at: 0)
        _ = rt.performEditAction(.undo, at: 0)
        #expect(rt.state.events == [SIMD2(0, 2), .zero, SIMD2(0, 2)])
        #expect(rt.state.changed == ["", "OK"])
    }
}
