// crates/rune/src/runtime/tests/secure_text.rs
import Foundation
import Testing
@testable import Rune
import RuneMotion
import RuneRef

@Suite("Secure input inspection, focus and display isolation")
struct SecureFieldSnapshotTests {
    private func secure(_ text: String, multiline: Bool = false, revealed: Bool = false) -> TextEdit {
        var value = TextEdit(text, multiline: multiline)
        value.isSecure = true
        value.isRevealed = revealed
        return value
    }

    private func encoded(_ json: Any) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: json), as: UTF8.self)
    }

    @Test func treeDebugAndCommandEventsOmitTextLengthsAndCaretGeometry() throws {
        struct State {
            var single: TextEdit
            var multi: TextEdit
            var keys = 0
        }
        let one = "hunter2secret"
        let two = "recovery-key-nineteen"
        var initial = State(single: secure(one), multi: secure(two, multiline: true, revealed: true))
        initial.single.focused = true
        let rt = Runtime(state: initial, viewport: Vec2(300, 200), pixelScale: 1, onKey: { state, _, _ in
            state.keys += 1
            return true
        }) { _, _ in
            col().size(300, 200)
                .child(textInput(key: "pw-one", \State.single).singleLine().label("Password").a11yValue(one).w(200))
                .child(textInput(key: "pw-multi", \State.multi).label("Recovery key").a11yValue(two).w(200))
        }
        _ = rt.frame(at: 0)
        #expect(rt.hasSecureFocus)
        for tree in [rt.treeJSON(), rt.enrichedTreeJSON()] {
            let serialized = try encoded(tree)
            #expect(!serialized.contains(one) && !serialized.contains(two))
            #expect(!serialized.contains("•"))
            let elements = try #require(tree["elements"] as? [[String: Any]])
            for key in ["pw-one", "pw-multi"] {
                let item = try #require(elements.first { $0["key"] as? String == key })
                #expect(item["secure"] as? Bool == true)
                for property in ["text", "selection", "caret", "textSize", "baseline", "textCut", "a11yValue"] {
                    #expect(item[property] == nil, "\(key) exposed \(property)")
                }
            }
            let accessibility = try encoded(try #require(tree["accessibility"]))
            #expect(!accessibility.contains("\"selection\""))
        }
        let single = String(reflecting: rt.state.single)
        let multi = String(reflecting: rt.state.multi)
        #expect(!single.contains(one) && !single.contains("13"))
        #expect(!multi.contains(two) && !multi.contains("21"))
        rt.events.removeAll()
        _ = rt.keyDown(KeyEvent(key: .command("k"), mods: Mods(cmd: true)), at: 0.1)
        _ = rt.frame(at: 0.1)
        #expect(rt.state.keys == 1)
        #expect(rt.events.contains("key [redacted]"))
        #expect(!rt.events.contains { $0.contains("command(") || $0.contains("Command(") })
    }

    @Test func onlyFocusedOrdinaryEditorsReportDirectedSelectionOffsets() throws {
        struct State {
            var active = TextEdit("hé🙂", multiline: false)
            var idle = TextEdit("example", multiline: false)
            var secret = TextEdit("private", multiline: false)
        }
        for native in [false, true] {
            var initial = State()
            initial.active.focused = true
            initial.active.setSelection(anchor: 7, focus: 1)
            initial.idle.setSelection(anchor: 3, focus: 5)
            let rt = Runtime(state: initial, viewport: Vec2(300, 200), pixelScale: 1) { _, _ in
                col().sizeFull()
                    .child(textInput(key: "active", \State.active).size(240, 32))
                    .child(textInput(key: "idle", \State.idle).size(240, 32))
                    .child(textInput(key: "secret", \State.secret).secure().size(240, 32))
            }
            if native { _ = rt.renderFrame(at: 0) } else { _ = rt.frame(at: 0) }
            #expect(rt.element(byKey: "active")?.editRange == [7, 1])
            #expect(rt.element(byKey: "idle")?.editRange == nil)
            let elements = try #require(rt.treeJSON()["elements"] as? [[String: Any]])
            #expect(elements.first { $0["key"] as? String == "active" }?["selection"] as? [Int] == [7, 1])
            #expect(elements.filter { $0["selection"] != nil }.count == 1)

            let node = try #require(rt.flatNodes.first { $0.key == "secret" })
            rt.setFocus(path: node.path, keyboard: true, at: 0.1)
            if native { _ = rt.renderFrame(at: 0.1) } else { _ = rt.frame(at: 0.1) }
            #expect(rt.hasSecureFocus)
            #expect(rt.elements().allSatisfy { $0.editRange == nil })
            // Ordinary, unfocused fields still expose their selection to assistive
            // technology. Inspection offsets are only for focused non-secure fields.
            let tree = rt.treeJSON()
            let redacted = try #require(tree["elements"] as? [[String: Any]])
            #expect(redacted.allSatisfy { $0["selection"] == nil })
            let a11y = rt.accessibilitySnapshot()
            var stack = [a11y]
            var secureFields = 0
            while let current = stack.popLast() {
                if current.isSecure {
                    secureFields += 1
                    #expect(current.textSelection == nil)
                    #expect(!((try encoded(AccessibilityDump.dictionary(from: current))).contains("\"selection\"")))
                }
                stack += current.children
            }
            #expect(secureFields > 0)
        }
    }

    @Test func focusedRevealedFieldPaintsTheSameGeometryAsPlainAndKeepsEditingProtections() throws {
        let phrase = "hé🙂 world"
        func make(_ isSecret: Bool) -> Runtime<TextEdit> {
            var state = TextEdit(phrase, multiline: false)
            state.isSecure = isSecret
            state.isRevealed = isSecret
            state.focused = true
            state.setSelection(anchor: 1, focus: 7)
            return Runtime(state: state, viewport: Vec2(240, 44), pixelScale: 1) { _, _ in
                textInput(key: "field", \TextEdit.self).singleLine().size(240, 44)
            }
        }
        let secret = make(true)
        let plain = make(false)
        let a = secret.frame(at: 0)
        let b = plain.frame(at: 0)
        #expect(secret.hasSecureFocus && secret.imeArea == nil)
        #expect(plain.element(byKey: "field")?.text == phrase)
        #expect(secret.element(byKey: "field")?.text == nil)
        #expect(secret.nodeTextLayouts.isEmpty)
        for kind in [PrimitiveKind.glyph, .roundedRect] {
            let actual = a.primitives.filter { $0.kind == kind }.map(\.rect)
            let expected = b.primitives.filter { $0.kind == kind }.map(\.rect)
            #expect(!expected.isEmpty)
            #expect(actual == expected)
        }
        for command: Character in ["c", "x"] {
            _ = secret.keyDown(KeyEvent(key: .command(command), mods: Mods(cmd: true)), at: 0.1)
            _ = secret.frame(at: 0.1)
            #expect(secret.takeCopyRequest() == nil)
            #expect(secret.state.text == phrase)
        }
        _ = secret.ime(.preedit(ImePreedit(text: "comp", cursorUTF8: 0..<4)), at: 0.2)
        _ = secret.ime(.commit("ignored"), at: 0.2)
        _ = secret.frame(at: 0.2)
        #expect(secret.state.text == phrase)
        _ = secret.keyDown(KeyEvent(key: .text("X")), at: 0.3)
        _ = secret.frame(at: 0.3)
        #expect(secret.state.text == "hX world")
        _ = secret.keyDown(KeyEvent(key: .command("z"), mods: Mods(cmd: true)), at: 0.4)
        let shown = secret.frame(at: 0.4)
        #expect(secret.state.text == "hX world")
        secret.update { state, _ in state.isRevealed = false }
        let hidden = secret.frame(at: 0.5)
        #expect(hidden.primitives.filter { $0.kind == .glyph }.count == secret.state.text.count)
        #expect(hidden.primitives.filter { $0.kind == .glyph }.map(\.rect) !=
                shown.primitives.filter { $0.kind == .glyph }.map(\.rect))
        #expect(secret.nodeTextLayouts.isEmpty)
    }

    @Test func aMaskCaretMapsBackToUnicodeBoundariesBeforePasting() throws {
        var state = TextEdit("hé🙂", multiline: false)
        state.focused = true
        let rt = Runtime(state: state, viewport: Vec2(200, 40), pixelScale: 1) { _, _ in
            textInput(key: "secret", \TextEdit.self).singleLine().secure().size(200, 40)
        }
        let scene = rt.frame(at: 0)
        #expect(rt.hasSecureFocus && rt.state.isSecure)
        #expect(rt.imeArea == nil)
        #expect(rt.elements().allSatisfy { $0.text == nil })
        let bullets = scene.primitives.filter { $0.kind == .glyph }.map(\.rect)
        try #require(bullets.count == 3)
        let point = Vec2((bullets[1].x + bullets[1].z + bullets[2].x) * 0.5, 20)
        rt.pointerDown(at: point, at: 0.1)
        rt.pointerUp(at: point, at: 0.1)
        _ = rt.frame(at: 0.1)
        #expect(rt.state.cursor == 3)
        rt.paste("界")
        _ = rt.frame(at: 0.2)
        #expect(rt.state.text == "hé界🙂")
        _ = rt.keyDown(KeyEvent(key: .command("a"), mods: Mods(cmd: true)), at: 0.3)
        _ = rt.keyDown(KeyEvent(key: .command("c"), mods: Mods(cmd: true)), at: 0.3)
        _ = rt.frame(at: 0.3)
        #expect(rt.takeCopyRequest() == nil)
        _ = rt.ime(.commit("ignored"), at: 0.4)
        _ = rt.frame(at: 0.4)
        #expect(rt.state.text == "hé界🙂")
        #expect(rt.events.allSatisfy { !$0.contains("hé") })
    }

    @Test func keyedFocusSynchronizationDropsOldLayoutsWithoutStoringAFieldCopy() throws {
        struct State {
            var model: TextEdit
            var authored = TextEdit("view marked", multiline: false)
            var converted = TextEdit("previously ordinary", multiline: false)
            var plain = TextEdit("plain fallback", multiline: false)
        }
        let rt = Runtime(state: State(model: secure("model-old-secret")), viewport: Vec2(300, 200), pixelScale: 1) { _, _ in
            col().sizeFull()
                .child(textInput(key: "model", \State.model).size(240, 32))
                .child(textInput(key: "authored", \State.authored).secure().size(240, 32))
                .child(textInput(key: "converted", \State.converted).size(240, 32))
                .child(textInput(key: "plain", \State.plain).size(240, 32))
        }
        _ = rt.frame(at: 0)
        func focusAndInspect(_ key: String, previous: String) throws {
            guard let node = rt.flatNodes.first(where: { $0.key == key }) else {
                Issue.record("Missing mounted editor \(key)")
                return
            }
            rt.setFocus(path: node.path, keyboard: true, at: 0.1)
            #expect(rt.hasSecureFocus)
            #expect(rt.nodeTextLayouts[node.nodeId] == nil)
            #expect(rt.flatNodes[node.index].el.textContent == nil)
            guard let current = rt.element(byKey: key) else {
                Issue.record("Missing editor snapshot for \(key)")
                return
            }
            #expect(current.secure && current.text == nil)
            #expect(current.editRange == nil)
            let snapshot = try encoded(rt.enrichedTreeJSON())
            #expect(!snapshot.contains(previous))
            rt.setFocus(path: nil, keyboard: true, at: 0.2)
        }
        for next in [String(repeating: "private", count: 40), "z2q", ""] {
            let previous = rt.state.model.text
            rt.state.model.replaceText(next)
            try focusAndInspect("model", previous: previous)
        }
        rt.state.authored.clear()
        try focusAndInspect("authored", previous: "view marked")
        rt.state.converted.isSecure = true
        rt.state.converted.clear()
        try focusAndInspect("converted", previous: "previously ordinary")
        rt.state.plain.replaceText("plain")
        let field = try #require(rt.flatNodes.first { $0.key == "plain" })
        rt.setFocus(path: field.path, keyboard: true, at: 0.3)
        #expect(!rt.hasSecureFocus)
        #expect(rt.flatNodes[field.index].el.textContent == nil)
        #expect(rt.state.plain.text == "plain")
    }
}
