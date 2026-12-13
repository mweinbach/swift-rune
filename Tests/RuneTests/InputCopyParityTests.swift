import Testing
@testable import Rune

@Suite("Input copy and cut dispatch")
@MainActor
struct InputCopyParityTests {
    private struct Model {
        var field = TextEdit("Open ").rich(true)
        var calls: [Bool] = []
        var changed = 0
    }

    @Test("A synthetic command shortcut copies substituted plain text and preserves rich pill HTML")
    func pills() {
        let board = Clipboard(kind: .memory)
        var model = Model()
        model.field.insertPill(id: "service", label: "@Service")
        model.field.insert(" now.")
        model.field.selectAll()
        let runtime = Runtime(state: model, viewport: Vec2(250, 80)) { _, _ in
            textInput(key: "field", \Model.field).sizeFull()
                .pillCopyText { $0 == "service" ? "https://example.com" : nil }
                .onInputCopy { state, cut, _ in state.calls.append(cut); return nil }
                .onInputChange { state, _, _ in state.changed += 1; return false }
        }
        runtime.useClipboard(board)
        runtime.setKeyPlatform(.linux)
        _ = runtime.frame(at: 0)
        runtime.update(at: 0.01) { _, tx in tx.focus("field") }
        _ = runtime.frame(at: 0.02)
        #expect(runtime.keyDown(KeyEvent(key: .command("c"), mods: Mods(cmd: true)), at: 0.03))
        let copy = board.readRich(sanitizeUntrustedHTML: false).content
        #expect(copy.text == "Open https://example.com now.")
        #expect(copy.html?.contains(#"<span data-pill="service">@Service</span>"#) == true)
        #expect(runtime.state.calls == [false])
        #expect(runtime.state.changed == 0 && runtime.state.field.hasSelection)
        #expect(runtime.keyDown(KeyEvent(key: .command("x"), mods: Mods(ctrl: true)), at: 0.04))
        let cut = board.readRich(sanitizeUntrustedHTML: false).content
        #expect(cut.text == copy.text && cut.html == copy.html)
        #expect(runtime.state.calls == [false, true])
        #expect(runtime.state.changed == 1 && runtime.state.field.text.isEmpty)
    }

    @Test("Copy fallback rereads the current edit and a custom payload wins")
    func hookSelection() {
        var model = Model()
        model.field.selectAll()
        let runtime = Runtime(state: model, viewport: Vec2(200, 60)) { _, _ in
            textInput(key: "field", \Model.field).sizeFull().autofocus()
                .onInputCopy { state, cut, _ in
                    state.calls.append(cut)
                    state.field.setSelection(anchor: 1, focus: 3)
                    return cut ? ClipboardContent("custom") : nil
                }
        }
        _ = runtime.frame(at: 0)
        _ = runtime.keyDown(KeyEvent(key: .command("c")), at: 0.01)
        #expect(runtime.takeCopyRequest() == "pe")
        #expect(runtime.state.field.selectedUTF8Range == 1..<3)
        _ = runtime.keyDown(KeyEvent(key: .command("x")), at: 0.02)
        #expect(runtime.takeCopyRequest() == "custom")
        #expect(runtime.state.field.text == "On ")
        #expect(runtime.state.calls == [false, true])
    }

    @Test("A menu copy invokes the same hook as a keyboard shortcut")
    func menu() {
        var model = Model()
        model.field.selectAll()
        let runtime = Runtime(state: model, viewport: Vec2(200, 60)) { _, _ in
            textInput(key: "field", \Model.field).sizeFull().autofocus()
                .onInputCopy { state, cut, _ in state.calls.append(cut); return ClipboardContent("menu") }
        }
        _ = runtime.frame(at: 0)
        guard let node = runtime.flatNodes.first(where: { $0.key == "field" }) else {
            Issue.record("The focused field must be mounted")
            return
        }
        var tx = Tx()
        runtime.applyBuiltinFieldMenuPick(targetPath: node.path, pickedId: "copy", wordRange: nil,
                                          word: nil, suggestions: [], capturedLanguages: [], tx: &tx, at: 0.1)
        #expect(runtime.takeCopyRequest() == "menu")
        #expect(runtime.state.calls == [false])
    }

    @Test("Secure ancestors block copying before the hook executes")
    func secureAncestor() {
        var model = Model()
        model.field.selectAll()
        let runtime = Runtime(state: model, viewport: Vec2(200, 60)) { _, _ in
            col().sizeFull().secure().child(
                textInput(key: "field", \Model.field).sizeFull().autofocus()
                    .onInputCopy { state, cut, _ in state.calls.append(cut); return nil }
            )
        }
        _ = runtime.frame(at: 0)
        _ = runtime.keyDown(KeyEvent(key: .command("x")), at: 0.01)
        #expect(runtime.takeCopyRequest() == nil && runtime.state.calls.isEmpty)
        #expect(runtime.state.field.text == "Open ")
    }
}
