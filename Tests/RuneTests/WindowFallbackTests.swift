import Testing
@testable import Rune

/// runtime/input/keymap/window_fallback_tests.rs
@Suite("Opt-in window shortcuts across modal and key-layer boundaries")
struct WindowFallbackTests {
    private struct Model {
        var open = true
        var takeAction = false
        var takeInput = false
        var edit = TextEdit("")
        var log: [String] = []
        var keys: [String] = []
    }

    private func ctrl(_ c: Character) -> KeyEvent { KeyEvent(key: .command(c), mods: Mods(ctrl: true)) }
    private func textKey(_ text: String) -> KeyEvent { KeyEvent(key: .text(text)) }

    private func global(_ spec: String, _ id: String) -> KeyBinding {
        KeyBinding(KeySequence(spec), action: id).scope(.windowFallback)
    }

    private func window(_ map: Keymap, platform: KeyPlatform = .linux, field: Bool = true,
                        layer: Bool = false) -> Runtime<Model> {
        let rt = Runtime(state: Model(), viewport: Vec2(320, 220)) { m, _ -> El<Model> in
            var root: El<Model> = col().sizeFull().keyContext("Workspace")
            for id in ["settings", "shared", "workspace", "local", "select", "typing", "go", "deep", "kill"] {
                root = root.onActionID(id) { state, _ in state.log.append("root." + id); return true }
            }
            guard m.open else { return root }
            var modal: El<Model> = col().size(280, 160).key("modal").keyContext("Modal")
                .modal(clickOutside: true) { $0.open = false }
                .onActionID("inside") { m, _ in m.log.append("modal.inside"); return m.takeAction }
                .onActionID("shared") { m, _ in m.log.append("modal.shared"); return m.takeAction }
            if layer {
                modal = modal.keyLayer { m, e, _ in
                    if e.key == .command("k") { m.keys.append("layer") }
                    return false
                }
            }
            let target: El<Model>
            if field {
                target = textInput(key: "target", \Model.edit).size(220, 40).singleLine().autofocus()
                    .onInputKey { m, e, _ in
                        if e.key == .command("k") { m.keys.append("input") }
                        if m.takeInput && e.key == .command(",") { m.log.append("input"); return true }
                        return false
                    }
            } else {
                target = el().key("target").size(220, 40).focusable().autofocus()
                    .onKey { m, e, _ in
                        if e.key == .command("k") { m.keys.append("control") }
                        return false
                    }
            }
            return root.child(modal.child(target))
        }
        rt.globalOnKey = { state, ev, _ in
            if ev.key == .command("k") { state.keys.append("app") }
            return false
        }
        rt.setKeyPlatform(platform)
        rt.setKeymap(map)
        _ = rt.frame(at: 0)
        return rt
    }

    private func key(_ rt: Runtime<Model>, _ ev: KeyEvent, at t: Double) {
        _ = rt.keyDown(ev, at: t)
        _ = rt.frame(at: t)
    }

    @Test func windowContextIsAvailableOnlyToOptedInBindings() {
        let map = Keymap().bind("ctrl+p", "local").bind("ctrl+o", when: "Workspace", "workspace")
            .withBinding(global("ctrl+comma", "settings"))
            .withBinding(global("ctrl+.", "workspace").when(KeyPredicate("Workspace && Modal")))
        let rt = window(map)
        #expect(rt.focusedKey == "target")
        #expect(rt.activeKeyContext().hasTag("Modal"))
        #expect(!rt.activeKeyContext().hasTag("Workspace"))
        #expect(!rt.isActionAvailable("settings"))
        #expect(!rt.dispatchAction("settings"))
        for (i, c) in ",.po".enumerated() { key(rt, ctrl(c), at: Double(i + 1) / 100) }
        #expect(rt.state.log == ["root.settings", "root.workspace"])
        rt.update(at: 0.1) { m, tx in m.open = false; m.log = []; tx.instant() }
        _ = rt.frame(at: 0.2)
        for (i, c) in "po,".enumerated() { key(rt, ctrl(c), at: 0.3 + Double(i) / 100) }
        #expect(rt.state.log == ["root.local", "root.workspace", "root.settings"])
    }

    @Test func localThenFieldThenWindowWithOnlyOneCallPerActionAndNode() {
        let map = Keymap().bind("ctrl+comma", when: "Modal", "inside")
            .bind("ctrl+;", "shared").bind("ctrl+;", "shared")
            .withBinding(global("ctrl+comma", "settings")).withBinding(global("ctrl+;", "shared"))
            .withBinding(global("ctrl+/", "go")).unbind("ctrl+/")
        let rt = window(map)
        rt.state.takeAction = true
        key(rt, ctrl(","), at: 0.1)
        #expect(rt.state.log == ["modal.inside"])
        rt.state.takeAction = false
        rt.state.takeInput = true
        rt.state.log = []
        key(rt, ctrl(","), at: 0.2)
        #expect(rt.state.log == ["modal.inside", "input"])
        rt.state.takeInput = false
        rt.state.log = []
        key(rt, ctrl(","), at: 0.3)
        #expect(rt.state.log == ["modal.inside", "root.settings"])
        rt.state.log = []
        key(rt, ctrl(";"), at: 0.4)
        #expect(rt.state.log == ["modal.shared", "root.shared"])
        rt.state.log = []
        key(rt, ctrl("/"), at: 0.5)
        #expect(rt.state.log.isEmpty)
    }

    @Test func editingAndCompositionKeepFirstRefusal() {
        let map = Keymap().withBinding(global("a", "typing")).withBinding(global("g s", "go"))
            .withBinding(global("ctrl+a", "select")).withBinding(global("ctrl+comma", "settings"))
        let rt = window(map)
        for (i, c) in "ags".enumerated() { key(rt, textKey(String(c)), at: Double(i + 1) / 100) }
        #expect(rt.state.edit.text == "ags")
        #expect(rt.state.log.isEmpty && rt.pendingKeySequence() == nil)
        key(rt, ctrl("a"), at: 0.1)
        #expect(rt.state.edit.selectedText == "ags" && rt.state.log.isEmpty)
        _ = rt.ime(.preedit(ImePreedit(text: "か", cursorUTF8: 0..<3)), at: 0.2)
        _ = rt.frame(at: 0.2)
        key(rt, ctrl(","), at: 0.3)
        #expect(rt.state.log.isEmpty)
        _ = rt.ime(.commit("か"), at: 0.4)
        _ = rt.frame(at: 0.4)
        key(rt, ctrl(","), at: 0.5)
        #expect(rt.state.log == ["root.settings"])
    }

    @Test func chordResolutionCancellationAndLayerPriority() {
        let map = Keymap().chordTimeout(.milliseconds(500)).bind("ctrl+j m", "inside")
            .withBinding(global("ctrl+k s", "settings")).withBinding(global("ctrl+j s", "go"))
        let rt = window(map)
        rt.state.takeAction = true
        key(rt, ctrl("k"), at: 0.1)
        #expect(rt.pendingKeySequence()?.description == "ctrl+k")
        #expect(rt.keymapState.machine.pendingDeadline == 0.6)
        key(rt, textKey("s"), at: 0.2)
        #expect(rt.state.log == ["root.settings"])
        #expect(rt.pendingKeySequence() == nil && rt.state.edit.text.isEmpty)
        key(rt, ctrl("k"), at: 0.3)
        key(rt, textKey("x"), at: 0.4)
        #expect(rt.pendingKeySequence() == nil && rt.state.edit.text == "x")
        key(rt, ctrl("j"), at: 0.5)
        key(rt, textKey("m"), at: 0.6)
        key(rt, ctrl("j"), at: 0.7)
        key(rt, textKey("s"), at: 0.8)
        #expect(rt.state.log == ["root.settings", "modal.inside"])
        #expect(rt.state.edit.text == "xs")
        key(rt, ctrl("k"), at: 1)
        key(rt, KeyEvent(key: .escape), at: 1.1)
        #expect(rt.pendingKeySequence() == nil && rt.state.open)
        key(rt, KeyEvent(key: .escape), at: 1.2)
        #expect(!rt.state.open)
    }

    @Test func pendingExactOnTimeoutRemembersDecliningLocalHandlers() {
        let map = Keymap().chordTimeout(.milliseconds(400))
            .bind("ctrl+k", "shared").withBinding(global("ctrl+k", "shared"))
            .withBinding(global("ctrl+k s", "settings"))
        let rt = window(map)
        key(rt, ctrl("k"), at: 0.1)
        #expect(rt.state.log == ["modal.shared"] && rt.pendingKeySequence() != nil)
        _ = rt.frame(at: 0.6)
        #expect(rt.pendingKeySequence() == nil)
        #expect(rt.state.log == ["modal.shared", "root.shared"])
    }

    @Test(arguments: [false, true])
    func mismatchAndTimeoutOnlyReplayTheUnvisitedHandlers(_ field: Bool) {
        let map = Keymap().chordTimeout(.milliseconds(400))
            .withBinding(global("ctrl+k s", "settings")).withBinding(global("ctrl+k g s", "deep"))
        let rt = window(map, field: field, layer: field)
        let before = field ? ["input", "layer"] : ["control"]
        key(rt, ctrl("k"), at: 0.1)
        #expect(rt.state.keys == before)
        key(rt, textKey("x"), at: 0.2)
        #expect(rt.pendingKeySequence() == nil && rt.state.keys == before + ["app"])
        rt.state.keys = []
        key(rt, ctrl("k"), at: 0.3)
        _ = rt.frame(at: 0.8)
        #expect(rt.pendingKeySequence() == nil && rt.state.keys == before + ["app"])
        rt.state.keys = []
        key(rt, ctrl("k"), at: 1)
        key(rt, textKey("g"), at: 1.1)
        key(rt, textKey("x"), at: 1.2)
        #expect(rt.state.keys == before + ["app"])
        if field { #expect(rt.state.edit.text == "xgx") }
    }

    @Test func windowsAreIndependentAndMacTextCommandsWin() {
        let map = Keymap().withBinding(global("cmd+comma", "settings")).withBinding(global("ctrl+k", "kill"))
        let first = window(map, platform: .mac)
        let second = window(Keymap(), platform: .mac)
        first.update(at: 0.01) { state, _ in
            state.edit = TextEdit("draft")
            state.edit.setCursor(utf8Offset: 0)
        }
        _ = first.frame(at: 0.01)
        for rt in [second, first] { key(rt, KeyEvent(key: .command(","), mods: Mods(cmd: true)), at: 0.1) }
        key(first, ctrl("k"), at: 0.2)
        #expect(first.state.log == ["root.settings"])
        #expect(first.state.edit.text.isEmpty)
        #expect(second.state.log.isEmpty)
    }
}
