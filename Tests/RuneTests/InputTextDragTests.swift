import Testing
@testable import Rune

@Suite("Text selection drag and drop")
@MainActor
struct InputTextDragTests {
    private struct Form {
        var a = TextEdit("hello world")
        var b = TextEdit("receiver")
        var preview = TextEdit("hello world")
        var password = TextEdit("hello world")
        var suppressed = TextEdit("hello world")
        var custom = TextEdit("receiver")
        var changes: [String] = []
        var cap: Int?
        var reject = false
    }

    private func runtime(_ field: String = "a", cap: Int? = nil, reject: Bool = false) -> Runtime<Form> {
        let rt = Runtime(state: Form(cap: cap, reject: reject), viewport: Vec2(320, 230), pixelScale: 1) { s, _ in
            let a = textInput(key: "a", \Form.a).size(280, 26).singleLine()
                .onInputChange { state, _ in state.changes.append("a") }
            let b = textInput(key: "b", \Form.b).size(280, 26).singleLine()
                .inputBudget(s.cap.map(InputBudget.chars))
                .onInputChange { state, _, _ in
                    state.changes.append("b")
                    return state.reject
                }
            return col().sizeFull().gap(6).child(a).child(b)
                .child(textInput(key: "preview", \Form.preview).size(280, 26).singleLine().readOnly())
                .child(textInput(key: "password", \Form.password).size(280, 26).singleLine().secure())
                .child(textInput(key: "suppressed", \Form.suppressed).size(280, 26).singleLine().dragSelection(false))
                .child(textInput(key: "custom", \Form.custom).size(280, 26).singleLine()
                    .onDropText { state, text, _ in state.changes.append(text) })
        }
        rt.dispatchFocus(true, at: 0)
        _ = rt.renderFrame(at: 0)
        rt.update(at: 0.01) { _, tx in tx.focus(field) }
        _ = rt.renderFrame(at: 0.01)
        rt.update(at: 0.02) { s, _ in
            switch field {
            case "preview": s.preview.setSelection(anchor: 6, focus: 11)
            case "password": s.password.setSelection(anchor: 6, focus: 11)
            case "suppressed": s.suppressed.setSelection(anchor: 6, focus: 11)
            default: s.a.setSelection(anchor: 6, focus: 11)
            }
        }
        _ = rt.renderFrame(at: 0.02)
        return rt
    }

    private func point(_ rt: Runtime<Form>, _ key: String, _ byte: Int) throws -> Vec2 {
        let node = try #require(rt.flatNodes.first { $0.key == key })
        let rect = rt.presentedRectByPath[node.path] ?? node.targetRect
        let edit = try #require(node.el.handlers.activeEditLens(in: rt.state)?.get(rt.state))
        let insets = node.el.textContentInsets(scale: rt.pixelScale)
        let width = rect.width - insets.left - insets.right
        let shaped = rt.inputCaretLayout(node, edit: edit, innerWidth: width).0
        let caret = rt.textSystem.caretRect(in: shaped, utf8Offset: byte, pixelScale: rt.pixelScale)
        return Vec2(rect.left + insets.left + max(0.25, caret.x), rect.top + insets.top + caret.y + caret.w / 2)
    }

    @discardableResult
    private func press(_ rt: Runtime<Form>, _ field: String = "a") throws -> Vec2 {
        let start = try point(rt, field, 8)
        rt.pointerMove(to: start, at: 0.04)
        rt.pointerDown(at: start, at: 0.05)
        return start
    }

    @Test func clickDefersSelectionCollapseUntilRelease() throws {
        let rt = runtime()
        let start = try press(rt)
        #expect(rt.state.a.selectedText == "world")
        #expect(rt.inputTextDrag?.active == false)
        rt.pointerUp(at: start, at: 0.06)
        #expect(!rt.state.a.hasSelection)
        #expect(rt.state.a.cursor == 8)
        #expect(rt.state.changes.isEmpty)
    }

    @Test func withinFieldMoveShowsCaretAndUndoesAtomically() throws {
        let rt = runtime()
        let dest = try point(rt, "a", 0)
        try press(rt)
        rt.pointerMove(to: dest, at: 0.07)
        #expect(rt.textDragDropCaret?.byte == 0)
        let snapshot = rt.frameSnapshot(at: 0.09).snapshot
        #expect(snapshot.commands.contains { if case .caret = $0 { return true }; return false })
        rt.pointerUp(at: dest, at: 0.11)
        #expect(rt.state.a.text == "worldhello ")
        #expect(rt.state.changes == ["a"])
        #expect(rt.textDragDropCaret == nil)
        var edit = rt.state.a
        let undone = edit.undo()
        #expect(undone && edit.text == "hello world")
    }

    @Test func copyUsesPlatformModifier() throws {
        for platform: KeyPlatform in [.mac, .linux, .windows] {
            let rt = runtime()
            rt.setKeyPlatform(platform)
            let dest = try point(rt, "a", 0)
            let mods = platform == .mac ? Mods(alt: true) : Mods(ctrl: true)
            try press(rt)
            rt.pointerMove(to: dest, mods: mods, at: 0.07)
            rt.pointerUp(at: dest, mods: mods, at: 0.09)
            #expect(rt.state.a.text == "worldhello world")
        }
    }

    @Test func selfDropAndCancellationPreserveSelection() throws {
        for cancel in [false, true] {
            let rt = runtime()
            let dest = try point(rt, "a", cancel ? 0 : 10)
            try press(rt)
            rt.pointerMove(to: dest, at: 0.07)
            if cancel { _ = rt.keyDown(KeyEvent(key: .escape), at: 0.08) }
            #expect(rt.textDragDropCaret == nil)
            rt.pointerUp(at: dest, at: 0.09)
            #expect(rt.state.a.text == "hello world")
            #expect(rt.state.a.selectedText == "world")
            #expect(rt.state.changes.isEmpty)
        }
    }

    @Test func movesAcrossInputsAndCopiesReadOnlySelections() throws {
        for source in ["a", "preview"] {
            let rt = runtime(source)
            let dest = try point(rt, "b", 2)
            try press(rt, source)
            rt.pointerMove(to: dest, at: 0.07)
            #expect(rt.textDragDropCaret?.byte == 2)
            rt.pointerUp(at: dest, at: 0.09)
            #expect(rt.focusedKey == "b")
            #expect(rt.state.b.text == "reworldceiver")
            #expect(rt.state.preview.text == "hello world")
            #expect(rt.state.a.text == (source == "a" ? "hello " : "hello world"))
            #expect(rt.state.changes == (source == "a" ? ["b", "a"] : ["b"]))
        }
    }

    @Test func failedDestinationDoesNotLoseSource() throws {
        for reject in [false, true] {
            let rt = runtime(cap: reject ? nil : 10, reject: reject)
            let dest = try point(rt, "b", 0)
            try press(rt)
            rt.pointerMove(to: dest, at: 0.07)
            rt.pointerUp(at: dest, at: 0.09)
            #expect(rt.state.a.text == "hello world")
            #expect(rt.state.b.text == "receiver")
        }
    }

    @Test func secureAndOptedOutFieldsDoNotStartTextDrags() throws {
        for source in ["password", "suppressed"] {
            let rt = runtime(source)
            rt.setOsDrag(true)
            try press(rt, source)
            #expect(rt.inputTextDrag == nil)
            rt.pointerMove(to: Vec2(-10, 12), at: 0.07)
            #expect(rt.takeDragOutStart() == nil)
        }
    }

    @Test func externalTextUsesHoveredCaretAndHonorsExplicitHandlers() throws {
        let rt = runtime()
        let dest = try point(rt, "b", 2)
        #expect(rt.dragText(at: dest, at: 0.07))
        #expect(rt.textDragDropCaret?.byte == 2)
        rt.dragFilesLeave(at: 0.08)
        #expect(rt.textDragDropCaret == nil)
        #expect(rt.dropText("d ", at: dest, at: 0.10))
        #expect(rt.state.b.text == "red ceiver")
        #expect(rt.textDragDropCaret == nil)
        let custom = try point(rt, "custom", 3)
        #expect(rt.dropText("custom", at: custom, at: 0.13))
        #expect(rt.state.custom.text == "receiver")
        #expect(rt.state.changes == ["b", "custom"])
        let preview = try point(rt, "preview", 2)
        #expect(!rt.dropText("prefix", at: preview, at: 0.15))
        #expect(rt.state.preview.text == "hello world")
    }

    @Test func systemMoveRevalidatesOriginalBytesBeforeDeletion() throws {
        for mode in ["copy", "move", "changed"] {
            let rt = runtime()
            rt.setOsDrag(true)
            try press(rt)
            rt.pointerMove(to: Vec2(-10, 12), at: 0.07)
            let request = try #require(rt.takeDragOutStart())
            #expect(request.item.text == "world")
            if mode == "changed" {
                rt.update(at: 0.08) { s, _ in
                    s.a.setText("hello joins")
                    s.a.setSelection(anchor: 6, focus: 11)
                }
            }
            rt.finishDragOut(mode == "copy" ? .copied : .moved, at: 0.10)
            let expected = mode == "copy" ? "hello world" : mode == "move" ? "hello " : "hello joins"
            #expect(rt.state.a.text == expected)
        }
    }
}
