import Testing
@testable import Rune

@Suite @MainActor
struct FocusedInputResponderTests {
    private struct Note {
        var body = TextEdit("hello 🧭")
        var keys = 0
        var changes: [String] = []
    }

    private func editor(readOnly: Bool = false, secureParent: Bool = false) -> Runtime<Note> {
        let rt = Runtime(state: Note(), viewport: Vec2(320, 120)) { _, _ in
            col().sizeFull().readOnly(readOnly).secure(secureParent)
                .child(textInput(key: "body", \Note.body).size(250, 50).autofocus(true)
                    .onChange { state, text, _ in state.changes.append(text) })
        }
        _ = rt.frame(at: 0)
        return rt
    }

    @Test
    func respondersBypassKeyboardCaptureAndUseLiveState() {
        let rt = editor()
        rt.onKeyCapture = { note, _, _ in note.keys += 1; return true }
        #expect(rt.keyDown(KeyEvent(key: .command("a"), mods: Mods(cmd: true)), at: 0.005))
        #expect(rt.state.keys == 1 && !rt.state.body.hasSelection)
        #expect(rt.performEditAction(.selectAll, at: 0.01))
        #expect(rt.state.body.selectedText == "hello 🧭")
        #expect(rt.canPerformEditAction(.cut))
        #expect(rt.performEditAction(.cut, at: 0.02))
        #expect(rt.state.body.text.isEmpty)
        #expect(!rt.canPerformEditAction(.cut))
        #expect(rt.canPerformEditAction(.undo))
        #expect(rt.performEditAction(.undo, at: 0.03))
        #expect(rt.state.body.text == "hello 🧭")
        #expect(rt.performEditAction(.redo, at: 0.04))
        #expect(rt.state.body.text.isEmpty)
        #expect(rt.state.keys == 1)
        #expect(rt.state.changes == ["", "hello 🧭", ""])
    }

    @Test
    func readOnlyAncestorPermitsCopyButRejectsAllWritePaths() {
        let rt = editor(readOnly: true)
        #expect(rt.hasFocusedTextInput)
        #expect(!rt.hasImeTarget)
        #expect(rt.pasteTarget == nil && !rt.acceptsPaste)
        #expect(rt.focusedImeWindow() == nil && rt.focusedImeSnapshot() == nil)
        #expect(!rt.makeTx(at: 0.01).textFocused())
        #expect(rt.performEditAction(.selectAll, at: 0.02))
        #expect(rt.canPerformEditAction(.copy))
        #expect(!rt.canPerformEditAction(.cut))
        #expect(!rt.canPerformEditAction(.paste))
        #expect(!rt.performEditAction(.cut, at: 0.03))
        #expect(rt.performEditAction(.copy, at: 0.04))
        _ = rt.keyDown(KeyEvent(key: .text("bad")), at: 0.05)
        _ = rt.dispatchImeEvent(.commit("bad"), at: 0.06)
        rt.paste("bad")
        _ = rt.frame(at: 0.07)
        #expect(rt.state.body.text == "hello 🧭")
        #expect(rt.state.changes.isEmpty)
    }

    @Test
    func secureDescendantNeverExportsSurroundingTextOrComposition() {
        let rt = editor(secureParent: true)
        #expect(rt.hasSecureFocus && rt.focusedSecureNonempty())
        #expect(rt.focusedImeWindow() == nil && rt.focusedImeSnapshot() == nil)
        #expect(rt.focusedPreedit() == nil && !rt.hasImeTarget)
        #expect(rt.performEditAction(.selectAll, at: 0.01))
        #expect(!rt.performEditAction(.copy, at: 0.02))
        #expect(!rt.performEditAction(.cut, at: 0.03))
        #expect(!rt.commitSecureText("", at: 0.04))
        #expect(rt.commitSecureText("✓", at: 0.05))
        #expect(rt.state.body.text == "✓")
        #expect(rt.state.body.preedit == nil)
        #expect(!rt.canPerformEditAction(.undo))
    }

    @Test
    func droppedLensHasNoStaleImeWindowOrPasteTarget() {
        struct Model { var body: TextEdit? = TextEdit("before") }
        let rt = Runtime(state: Model(), viewport: Vec2(200, 100)) { _, _ in
            textInput(key: "body", \Model.body).sizeFull().autofocus(true)
        }
        _ = rt.frame(at: 0)
        #expect(rt.focusedImeWindow()?.text == "before")
        rt.update(at: 0.01) { state, _ in state.body = nil }
        #expect(rt.focusedImeWindow() == nil && rt.focusedImeSnapshot() == nil)
        #expect(rt.pasteTarget == nil)
        #expect(!rt.performEditAction(.selectAll, at: 0.02))
        #expect(!rt.performEditAction(.cut, at: 0.03))
        #expect(rt.state.body == nil)
    }
}
