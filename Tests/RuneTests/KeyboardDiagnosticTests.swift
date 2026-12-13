import Testing
@testable import Rune

@Suite @MainActor
struct KeyboardDiagnosticTests {
    @Test
    func strictResolutionAndRuntimeOverrides() {
        for value in ["1", "true", "YES", " On "] {
            #expect(KeyDiagnostics.strictKeysEnabled(environment: ["RUNE_STRICT_KEYS": value]))
            #expect(KeyDiagnostics.strictKeysEnabled(environment: ["RUNE_KEYS_STRICT": value]))
        }
        for value in ["0", "false", "", "off"] {
            #expect(!KeyDiagnostics.strictKeysEnabled(environment: [
                "RUNE_STRICT_KEYS": value, "RUNE_KEYS_STRICT": "true"
            ]))
        }
        let runtime = Runtime(state: (), viewport: Vec2(100, 100)) { _, _ in el() }
        runtime.setStrictKeys(true)
        #expect(runtime.isStrictKeys())
        _ = runtime.frame(at: 0)
        runtime.setStrictKeys(false)
        #expect(!runtime.isStrictKeys())
    }

    @Test
    func duplicateReportsContainAllVirtualRowsAndPortalLocalParents() throws {
        let runtime = Runtime(state: (), viewport: Vec2(200, 200)) { _, _ in
            col().key("scroll").sizeFull().scrollY(stickBottom: false).child(
                col().key("rows").wFull().growth(.default)
                    .virtualRows(count: 3, estimatedRowHeight: 40, key: { _, i in i < 2 ? "same" : "unique" }) {
                        _, _ in el().h(20)
                    })
        }.strictKeys(false)
        _ = runtime.frame(at: 0)
        let row = try #require(runtime.duplicateKeys.first)
        #expect(runtime.duplicateKeys.count == 1)
        #expect(row.key == "same" && row.parentPath == "scroll/rows" && row.siblingCount == 3)

        let portal = Runtime(state: true, viewport: Vec2(200, 200)) { duplicate, _ in
            let menu: El<Bool> = col().key("menu")
                .child(el().key("act")).child(el().key(duplicate ? "act" : "other"))
            return col().key("root").sizeFull()
                .child(el().key("host").overlayTarget("layer"))
                .child(el().key("owner").portal("layer", menu))
        }.strictKeys(false)
        portal.enableKeyWarnings()
        _ = portal.frame(at: 0)
        let item = try #require(portal.duplicateKeys.first)
        #expect(portal.duplicateKeys.count == 1)
        #expect(item.key == "act" && item.parentPath == "menu" && item.siblingCount == 2)
        #expect(portal.siblingKeyWarnings().first?.key == "act")
        #expect(portal.flatNodes.contains { $0.key == "act#dup1" })
        #expect(!portal.keyWarnings.isEmpty)
        portal.update { state, _ in state = false }
        _ = portal.frame(at: 0.1)
        #expect(portal.duplicateKeys.isEmpty && portal.keyWarnings.isEmpty)
    }

    @Test
    func selectorSequencesUseWindowKillBufferAndBypassFallbackText() {
        struct Notes {
            var a = TextEdit("hello world")
            var b = TextEdit("say: ")
            var readOnly = TextEdit("readonly text")
        }
        let runtime = Runtime(state: Notes(), viewport: Vec2(300, 180)) { _, _ in
            col().sizeFull()
                .child(textInput(key: "a", \Notes.a).size(240, 40))
                .child(textInput(key: "b", \Notes.b).size(240, 40))
                .child(textInput(key: "readOnly", \Notes.readOnly).readOnly().size(240, 40))
        }
        _ = runtime.frame(at: 0)
        runtime.update { model, tx in model.a.setCursor(utf8Offset: 6); tx.focus("a") }
        _ = runtime.frame(at: 0.01)
        func send(_ selector: String, at time: Double) {
            let key = KeyEvent(key: .text("ƒ"), mods: Mods(alt: true))
            _ = runtime.keyDown(key, editingCommands: .fromMacosSelectors([selector]), at: time)
            _ = runtime.frame(at: time)
        }
        send("deleteToEndOfParagraph:", at: 0.02)
        #expect(runtime.state.a.text == "hello ")
        runtime.update { model, tx in model.b.setCursor(utf8Offset: 5); tx.focus("b") }
        _ = runtime.frame(at: 0.03)
        send("yank:", at: 0.04)
        #expect(runtime.state.b.text == "say: world")
        send("unknownCommand:", at: 0.05)
        #expect(runtime.state.b.text == "say: world")
        runtime.update { state, tx in state.readOnly.setCursor(utf8Offset: 0); tx.focus("readOnly") }
        _ = runtime.frame(at: 0.06)
        send("moveWordForward:", at: 0.07)
        #expect(runtime.state.readOnly.cursor > 0)
        send("deleteWordForward:", at: 0.08)
        #expect(runtime.state.readOnly.text == "readonly text")
    }

    @Test
    func directCommitAndTrailingSelectorFollowHostOrder() {
        struct Editor { var body = TextEdit("fn") }
        let rt = Runtime(state: Editor(), viewport: Vec2(200, 44)) { _, _ in
            textInput(key: "editor", \Editor.body).sizeFull().autofocus(true)
        }
        _ = rt.frame(at: 0)
        rt.update { state, _ in state.body.setCursor(utf8Offset: 2) }
        _ = rt.frame(at: 0.01)
        #expect(rt.dispatchImeEvent(.commit("()"), at: 0.02))
        _ = rt.keyDown(KeyEvent(key: .text(")")),
                       editingCommands: .fromMacosSelectors(["moveBackward:"]), at: 0.03)
        _ = rt.frame(at: 0.04)
        #expect(rt.state.body.text == "fn()")
        #expect(rt.state.body.cursor == 3 && rt.state.body.anchor == 3)
    }
}
