// crates/rune/src/runtime/input/{keymap_tests,keymap/focus_chain_tests}.rs
import Testing
@testable import Rune

@Suite("Runtime shortcut dispatch")
struct RuntimeKeymapTests {
    private enum Save: Action { static let id = "file.save" }
    private struct State {
        var log: [String] = []
        var mode = "normal"
        var modal = false
        var edit = TextEdit("")
        var physical: PhysicalKeyCode?
        var base: Character?
        var marker: KeyFallback?
    }

    private let size = Vec2(240, 160)
    private func ctrl(_ c: Character) -> KeyEvent { KeyEvent(key: .command(c), mods: Mods(ctrl: true)) }
    private func textKey(_ c: String) -> KeyEvent { KeyEvent(key: .text(c)) }

    private func editor(_ map: Keymap? = nil) -> Runtime<State> {
        let rt = Runtime<State>(state: State(), viewport: size) { state, _ in
            let field: El<State> = el().key("a").size(160, 60).focusable().autofocus()
                .keyContext("Editor").keyContextKV("mode", state.mode)
                .onAction(Save.self) { s, tx in
                    s.log.append(tx.keyRepeat() ? "repeat" : "save")
                    return true
                }
                .onActionID("comment") { s, _ in s.log.append("comment"); return true }
                .onKey { s, ev, tx in
                    s.log.append("key " + String(describing: ev.key))
                    s.physical = tx.physicalKey()
                    s.base = tx.keyBase()
                    s.marker = tx.keyFallback()
                    return true
                }
            var root: El<State> = col().size(240, 160).keyContext("Workspace")
                .child(field).child(el().key("b").size(160, 60).focusable())
            if state.modal {
                root = root.child(el().key("modal").size(100, 40).modal().focusable().keyContext("Modal"))
            }
            return root
        }
        rt.setKeyPlatform(.linux)
        if let map { rt.setKeymap(map) }
        _ = rt.frame(at: 0)
        return rt
    }

    private var map: Keymap {
        Keymap().bind("ctrl+k ctrl+s", when: "Editor && mode == normal", Save.self)
            .bind("g c c", "comment").chordTimeout(.milliseconds(600))
    }

    @Test func singleTwoAndThreeStrokeBindingsAndRepeat() {
        let rt = editor(map.bind("ctrl+s", Save.self))
        #expect(rt.canDispatchAction(Save.self))
        #expect(rt.keyDown(ctrl("s"), at: 0.01))
        #expect(rt.keyDown(ctrl("s"), isRepeat: true, at: 0.02))
        #expect(rt.keyDown(ctrl("k"), at: 0.03))
        #expect(rt.keyDown(ctrl("k"), isRepeat: true, at: 0.04))
        #expect(rt.pendingKeySequence()?.description == "ctrl+k")
        #expect(rt.keyDown(ctrl("s"), at: 0.05))
        #expect(rt.pendingKeySequence() == nil)
        #expect(rt.keyDown(textKey("g"), at: 0.1))
        #expect(rt.keyDown(textKey("c"), at: 0.11))
        #expect(rt.pendingKeySequence()?.description == "g c")
        #expect(rt.keyDown(textKey("c"), at: 0.12))
        _ = rt.frame(at: 0.13)
        #expect(rt.pendingKeySequence() == nil)
        #expect(rt.state.log == ["save", "repeat", "save", "comment"])
    }

    @Test func idleTimeoutReplaysTheOriginalPhysicalKey() throws {
        let rt = editor(map)
        let input = PhysicalInput.key(key: .keyK, mods: Mods(ctrl: true), pressed: true, repeat: false)
        #expect(rt.physicalInput(input, fallbackKey: ctrl("k"), baseChar: "k", at: 0.1))
        _ = rt.frame(at: 0.1)
        let due = try #require(rt.nextWakeDeadline(after: 0.1))
        #expect(abs(due - 0.7) < 1e-9)
        _ = rt.frame(at: 0.6)
        #expect(rt.state.log.isEmpty && rt.pendingKeySequence() != nil)
        _ = rt.frame(at: 0.71)
        #expect(rt.pendingKeySequence() == nil)
        #expect(rt.state.log == ["key " + String(describing: Key.command("k"))])
        #expect(rt.state.physical == .keyK && rt.state.base == "k")
        #expect(rt.currentPhysicalKey == nil && rt.currentKeyBase == nil)
    }

    @Test func lostContextCancelsWithoutReplay() {
        let rt = editor(map)
        #expect(rt.keyDown(ctrl("k"), at: 0.1))
        #expect(rt.pendingKeySequence() != nil)
        rt.update(at: 0.12) { s, _ in s.mode = "insert" }
        _ = rt.frame(at: 0.2)
        _ = rt.frame(at: 1)
        #expect(rt.pendingKeySequence() == nil)
        #expect(rt.state.log.isEmpty)
    }

    @Test func shorterExactMatchOnlyOnTimeoutOrMismatch() {
        let rt = editor(map.bind("ctrl+k", "comment"))
        #expect(rt.keyDown(ctrl("k"), at: 0.1))
        #expect(rt.state.log.isEmpty)
        _ = rt.frame(at: 0.8)
        #expect(rt.state.log == ["comment"])
        #expect(rt.keyDown(ctrl("k"), at: 1))
        #expect(rt.keyDown(ctrl("s"), at: 1.1))
        #expect(rt.state.log == ["comment", "save"])
        #expect(rt.keyDown(ctrl("k"), at: 1.2))
        #expect(rt.keyDown(textKey("g"), at: 1.3))
        #expect(rt.state.log == ["comment", "save", "comment"])
        #expect(rt.pendingKeySequence()?.description == "g")
    }

    @Test func mismatchReplaysPrefixOnceAndRoutesSecondKeyFresh() {
        let rt = editor(map.bind("ctrl+d", "comment"))
        rt.onKeyCapture = { s, _, _ in s.log.append("capture"); return false }
        #expect(rt.keyDown(ctrl("k"), at: 0.1))
        #expect(rt.keyDown(ctrl("d"), at: 0.12))
        #expect(rt.pendingKeySequence() == nil)
        #expect(rt.state.log == ["capture", "capture", "key " + String(describing: Key.command("k")), "comment"])
    }

    @Test func unhandledCompletionReplaysBothKeysWithoutRebindingTheLast() {
        let rt = editor(map.bind("ctrl+k ctrl+x", "missing").bind("ctrl+x", Save.self))
        #expect(rt.keyDown(ctrl("k"), at: 0.05))
        #expect(rt.keyDown(ctrl("x"), at: 0.1))
        #expect(rt.pendingKeySequence() == nil)
        #expect(rt.state.log == ["k", "x"].map { "key " + String(describing: Key.command(Character($0))) })
    }

    @Test func escapePointerFocusModalAndBlurCancel() {
        for kind in ["escape", "primary", "middle", "secondary", "touch", "focus", "modal", "blur", "explicit"] {
            let rt = editor(map)
            #expect(rt.keyDown(ctrl("k"), at: 0.1))
            #expect(rt.pendingKeySequence() != nil)
            switch kind {
            case "escape": #expect(rt.keyDown(KeyEvent(key: .escape), at: 0.2))
            case "focus": rt.update(at: 0.2) { _, tx in tx.focus("b") }
            case "modal": rt.update(at: 0.2) { s, _ in s.modal = true }
            case "blur": rt.windowFocus(false, at: 0.2)
            case "touch": rt.touch(id: 4, phase: .started, at: Vec2(12, 12), time: 0.2)
            case "explicit":
                #expect(rt.cancelPendingKeySequence())
                #expect(!rt.cancelPendingKeySequence())
            default:
                let button = PointerButton(rawValue: kind) ?? .back
                rt.buttonDown(at: Vec2(12, 12), button: button, at: 0.2)
                rt.buttonUp(at: Vec2(12, 12), button: button, at: 0.25)
            }
            _ = rt.frame(at: 0.3)
            #expect(rt.pendingKeySequence() == nil, "dismiss by \(kind)")
            _ = rt.frame(at: 1)
            #expect(rt.state.log.isEmpty, "no replay after \(kind)")
        }
    }

    @Test func captureAndPreviewPrecedeKeymapWhichPrecedesEditing() {
        let rt = Runtime<State>(state: State(), viewport: size) { _, _ in
            textInput(key: "input", \State.edit).size(200, 50).singleLine().autofocus()
                .onKeyPreview { s, event, _ in s.log.append("preview"); return event.key == .text("p") }
                .onActionID("take") { s, _ in s.log.append("take"); return true }
                .onInputKey { s, _, _ in s.log.append("input"); return false }
        }
        rt.onKeyCapture = { s, event, _ in s.log.append("capture"); return event.key == .text("a") }
        rt.setKeymap(Keymap().bindAlternatives("a, p, x, g s", "take"))
        _ = rt.frame(at: 0)
        for (i, key) in ["a", "p", "x", "b"].enumerated() {
            _ = rt.keyDown(textKey(key), at: 0.01 + Double(i) * 0.01)
        }
        _ = rt.frame(at: 0.05)
        #expect(rt.state.log == ["capture", "capture", "preview", "capture", "preview", "take",
                                 "capture", "preview", "input"])
        #expect(rt.state.edit.text == "b")
        #expect(rt.keyDown(textKey("g"), at: 0.1))
        #expect(rt.pendingKeySequence() != nil)
        _ = rt.ime(.preedit(ImePreedit(text: "あ", cursorUTF8: 0..<3)), at: 0.2)
        #expect(rt.pendingKeySequence() == nil)
        _ = rt.keyDown(textKey("x"), at: 0.3)
        #expect(rt.state.log.filter { $0 == "take" }.count == 1)
    }

    @Test func layeredActionsBubbleAndDisabledNodesAreSkipped() {
        let handler = ActionHandler { (s: inout State, tx: inout Tx) in
            s.log.append("root")
            return tx.canDispatchAction(Save.self)
        }
        let rt = Runtime<State>(state: State(), viewport: size) { _, _ in
            col().keyContext("Workspace").keyContextKV("mode", "normal")
                .onTypedActionHandler(Save.self, handler)
                .child(col()
                    .child(el().key("focus").size(100, 40).focusable().autofocus()
                        .unsetKeyContext("Workspace").keyContext("Editor").keyContextKV("mode", "insert")
                        .onAction(Save.self) { s, tx in
                            s.log.append(tx.keyContextValue("mode") ?? "")
                            return false
                        }))
        }
        _ = rt.frame(at: 0)
        let context = rt.activeKeyContext()
        #expect(context.hasTag("Editor") && !context.hasTag("Workspace"))
        #expect(rt.dispatchAction(Save.self))
        #expect(rt.state.log == ["insert", "root"])
        #expect(!rt.dispatchAction("missing"))

        // An ancestor with disabled() would make the leaf ineligible for
        // autofocus too. With no focus the action route starts at the root.
        let disabled = Runtime<State>(state: State(), viewport: size) { _, _ in
            el().disabled().onAction(Save.self) { s, _ in s.log.append("disabled"); return true }
        }
        _ = disabled.frame(at: 0)
        #expect(!disabled.canDispatchAction(Save.self))
        #expect(!disabled.dispatchAction(Save.self))
        #expect(disabled.state.log.isEmpty)
    }

    @Test func keyLayerRestrictsContextsAndActionLookup() {
        let rt = Runtime<State>(state: State(), viewport: size) { _, _ in
            col().keyContext("outer").onActionID("outer") { _, _ in true }
                .child(col().keyLayer { _, _, _ in false }.keyContext("layer")
                    .child(el().size(90, 40).focusable().autofocus().key("inside").keyContext("leaf")
                        .onActionID("inner") { _, _ in true }))
        }
        _ = rt.frame(at: 0)
        #expect(rt.activeKeyContext().tags == ["leaf", "layer"])
        #expect(!rt.isActionAvailable("outer") && !rt.dispatchAction("outer"))
        #expect(rt.isActionAvailable("inner") && rt.dispatchAction("inner"))
    }

    @Test func dynamicReplacementTxDispatchAndAppBuilder() {
        let app = App(title: "keymap", size: size, state: State()) { _, _ in
            el().size(200, 100).keyContext("Editor").onAction(Save.self) { s, tx in
                if tx.hasKeyContext("Editor") && tx.canDispatchAction(Save.self) { s.log.append("saved") }
                return true
            }
        }.keymap(map)
        let rt = app.makeRuntime()
        rt.setKeyPlatform(.linux)
        _ = rt.frame(at: 0)
        #expect(rt.keymap() == map)
        rt.update { _, tx in tx.dispatchAction(Save.self) }
        _ = rt.frame(at: 0.1)
        #expect(rt.state.log == ["saved"])
        rt.update { _, tx in tx.setKeymap(Keymap().bind("ctrl+s", when: "Editor", Save.self)) }
        _ = rt.frame(at: 0.2)
        #expect(rt.keyDown(ctrl("s"), at: 0.3))
        rt.update { _, tx in tx.clearKeymap() }
        _ = rt.frame(at: 0.4)
        _ = rt.keyDown(ctrl("s"), at: 0.5)
        #expect(rt.state.log == ["saved", "saved"])
        #expect(rt.keymap() == nil)
    }

    @Test func viewReadsSubscribeToContextAndPendingIndependently() {
        final class Reads {
            var builds = 0
            var available = false
            var label: String?
            var pending: String?
        }
        for readsPending in [false, true] {
            let reads = Reads()
            let rt = Runtime<State>(state: State(), viewport: size) { _, cx in
                reads.builds += 1
                reads.available = cx.canDispatchAction(Save.self)
                reads.label = cx.shortcutLabel(Save.id)
                if readsPending { reads.pending = cx.pendingKeySequence()?.description }
                return col()
                    .child(el().key("editor").size(160, 40).focusable().keyContext("Editor")
                        .onAction(Save.self) { _, _ in true })
                    .child(el().key("side").size(160, 40).focusable())
            }
            rt.setKeyPlatform(.linux)
            rt.setKeymap(Keymap().bind("ctrl+k ctrl+s", when: "Editor", Save.self))
            _ = rt.frame(at: 0)
            #expect(!reads.available && reads.label == nil)
            rt.update { _, tx in tx.focus("editor") }
            _ = rt.frame(at: 0.1)
            #expect(reads.available && reads.label == "Ctrl+K Ctrl+S")
            let focused = reads.builds
            #expect(rt.keyDown(ctrl("k"), at: 0.2))
            _ = rt.frame(at: 0.21)
            #expect(reads.pending == (readsPending ? "ctrl+k" : nil))
            #expect(reads.builds == focused + (readsPending ? 1 : 0))
            rt.cancelPendingKeySequence()
            _ = rt.frame(at: 0.3)
            #expect(reads.pending == nil)
            rt.update { _, tx in tx.focus("side") }
            _ = rt.frame(at: 0.4)
            #expect(!reads.available && reads.label == nil)
        }
    }
}
