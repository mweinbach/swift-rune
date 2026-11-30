import Foundation
import Testing
#if os(macOS)
import AppKit
#endif
@testable import Rune

/// Ports of upstream `crates/rune/src/a11y/roles.rs` and `a11y/tests.rs` cases covering
/// `Action::SetValue` and `Role::MultilineTextInput`.
@Suite("A11y SetValue & multiline text input parity", .serialized)
@MainActor
struct A11ySetValueParityTests {
    private func parse(_ json: String) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] ?? [:]
    }

    private func find(_ v: [String: Any], _ key: String) -> [String: Any]? {
        if v["key"] as? String == key { return v }
        for c in (v["children"] as? [[String: Any]]) ?? [] {
            if let hit = find(c, key) { return hit }
        }
        return nil
    }

    private func states(_ v: [String: Any]?) -> [String] { (v?["states"] as? [String]) ?? [] }
    private func actions(_ v: [String: Any]?) -> [String] { (v?["actions"] as? [String]) ?? [] }

    // MARK: - `a11y/roles.rs:181` text_fields_take_their_kind_from_the_editor

    @Test("text fields take their kind from the editor (`a11y/roles.rs:181`)")
    func textFieldsTakeTheirKindFromTheEditor() {
        #expect(AccessibilityTreeBuilder.textFieldRole(secure: false, multiline: false) == .textInput)
        #expect(AccessibilityTreeBuilder.textFieldRole(secure: false, multiline: true) == .multilineTextInput)
        #expect(AccessibilityTreeBuilder.textFieldRole(secure: true, multiline: false) == .passwordInput)
        #expect(AccessibilityTreeBuilder.textFieldRole(secure: true, multiline: true) == .passwordInput)
        #expect(ElementRole.multilineTextInput.rawValue == "multiline-text-input")
        #expect(AccessibilityAction.setValue.rawValue == "set-value")
    }

    // MARK: - `a11y/tests.rs` form fixture

    struct Form {
        var presses = 0
        var level = 0
        var name = TextEdit()
        var changes = 0
    }

    private func formRuntime() -> Runtime<Form> {
        let rt = Runtime(state: Form(), viewport: Vec2(400, 500), systemDark: true) { s, _ in
            col().wFull().gap(8).children([
                row().key("save").role(.button).focusable(true)
                    .onClick { st, _ in st.presses += 1 }
                    .child(text("Save")),
                el().key("volume").role(.slider)
                    .rangeValue(Double(s.level), min: 0.0, max: 10.0).rangeStep(1.0)
                    .label("Volume").size(100, 12)
                    .onStep { st, d, _ in st.level = min(max(st.level + d, 0), 10) },
                textInput(key: "name", \Form.name).singleLine().w(200)
                    .onChange { st, _, _ in st.changes += 1 },
                row().key("off").role(.button).disabled(true).child(text("Unavailable")),
            ])
        }
        rt.frame(at: 0.0)
        return rt
    }

    @Test("controls report set-value on editable fields and stepped ranges (`a11y/tests.rs:91-96`)")
    func controlsReportSetValue() {
        let rt = formRuntime()
        let tree = parse(rt.accessibilityJSON())
        let volume = find(tree, "volume")
        #expect(volume?["role"] as? String == "slider")
        #expect(actions(volume).contains("increment"))
        #expect(actions(volume).contains("set-value"), "a slider with a stated step takes a number")
        let name = find(tree, "name")
        #expect(name?["role"] as? String == "textbox", "a single-line field is a text input")
        #expect(actions(name).contains("set-value"))
        let off = find(tree, "off")
        #expect(states(off).contains("disabled") && actions(off).isEmpty)
    }

    @Test("actions run the same handlers as pointer and keys: SetValue (`a11y/tests.rs:103-145`)")
    func actionsRunTheSameHandlersAsPointerAndKeys() {
        let rt = formRuntime()
        for i in 0..<3 {
            rt.accessibilityAction("volume", .increment, at: 0.01 * Double(i + 1))
            rt.frame(at: 0.01 * Double(i + 1))
        }
        #expect(rt.state.level == 3)
        #expect(rt.accessibilityAction("volume", .setValue, value: .number(7.2), at: 0.1), "a slider with a step takes a number")
        rt.frame(at: 0.1)
        #expect(rt.state.level == 7, "set as steps through onStep, rounded to a step")
        #expect(!rt.accessibilityAction("volume", .setValue, value: .number(7.2), at: 0.11), "no movement runs nothing")
        #expect(!rt.accessibilityAction("volume", .setValue, value: .text("7"), at: 0.11), "a range takes a number")

        #expect(rt.accessibilityAction("name", .setValue, value: .text("Ada"), at: 0.2))
        rt.frame(at: 0.2)
        #expect(rt.state.name.text == "Ada")
        #expect(rt.state.changes == 1)
        let tree = parse(rt.accessibilityJSON())
        let name = find(tree, "name")
        #expect(name?["value"] as? String == "Ada")
        #expect(states(name).contains("focused"), "editing focuses the field")
        #expect(!rt.accessibilityAction("name", .setValue, at: 0.3), "SetValue without a value does nothing")
        #expect(!rt.accessibilityAction("off", .press, at: 0.3), "a disabled control takes no action")
    }

    @Test("SetValue steps clamp into the range and round to whole steps (`a11y/actions.rs:73-82`)")
    func setValueStepsClampAndRound() {
        let r = A11yRange(value: 3, min: 0, max: 10, step: 1)
        #expect(AccessibilityTreeBuilder.setValueSteps(target: 7.2, range: r) == 4)
        #expect(AccessibilityTreeBuilder.setValueSteps(target: 99, range: r) == 7)
        #expect(AccessibilityTreeBuilder.setValueSteps(target: -5, range: r) == -3)
        #expect(AccessibilityTreeBuilder.setValueSteps(target: 3.4, range: r) == nil)
        #expect(AccessibilityTreeBuilder.setValueSteps(target: 5, range: A11yRange(value: 3, min: 0, max: 10)) == nil)
        #expect(AccessibilityTreeBuilder.setValueSteps(target: 5, range: A11yRange(value: 3, min: 0, max: 10, step: 0)) == nil)
        #expect(AccessibilityTreeBuilder.setValueSteps(target: 0.5, range: A11yRange(value: 0, min: 0, max: 1, step: 0.25)) == 2)
    }

    @Test("SetValue ignores non-finite targets and unusable ranges without panicking (`a11y/actions.rs`, commit 7be8b01be)")
    func setValueNaNIsNoMovement() {
        let r = A11yRange(value: 3, min: 0, max: 10, step: 1)
        #expect(AccessibilityTreeBuilder.setValueSteps(target: .nan, range: r) == nil)
        #expect(AccessibilityTreeBuilder.setValueSteps(target: 5, range: A11yRange(value: .nan, min: 0, max: 10, step: 1)) == nil)
        #expect(AccessibilityTreeBuilder.setValueSteps(target: 5, range: A11yRange(value: 3, min: .nan, max: .nan, step: 1)) == nil)
        #expect(AccessibilityTreeBuilder.setValueSteps(target: 5, range: A11yRange(value: 3, min: .nan, max: 10, step: 1)) == nil,
                "unusable range with NaN bound is rejected (commit 7be8b01be)")
        #expect(AccessibilityTreeBuilder.setValueSteps(target: .infinity, range: r) == nil,
                "non-finite target is ignored on valid range (commit 7be8b01be)")
        #expect(AccessibilityTreeBuilder.setValueSteps(target: -.infinity, range: r) == nil)
        #expect(AccessibilityTreeBuilder.setValueSteps(target: 5, range: A11yRange(value: -.infinity, min: -.infinity, max: 10, step: 1)) == nil,
                "unusable range with infinite bound/value is rejected (commit 7be8b01be)")
        #expect(AccessibilityTreeBuilder.setValueSteps(target: 1e308, range: A11yRange(value: -1e308, min: -1e308, max: 1e308, step: 1)) == Int(Int32.max),
                "finite huge range saturates to Int32.max")
        let rt = formRuntime()
        #expect(!rt.accessibilityAction("volume", .setValue, value: .number(.nan), at: 0.1))
        #expect(!rt.accessibilityAction("volume", .setValue, value: .number(.infinity), at: 0.1))
        rt.frame(at: 0.1)
        #expect(rt.state.level == 0)
    }

    @Test("SetValue to the same text runs no change handler (`runtime/input/keys.rs:198-203`)")
    func setValueSameTextRunsNoChangeHandler() {
        let rt = formRuntime()
        #expect(rt.accessibilityAction("name", .setValue, value: .text("Ada"), at: 0.1))
        rt.frame(at: 0.1)
        #expect(rt.state.changes == 1)
        #expect(rt.accessibilityAction("name", .setValue, value: .text("Ada"), at: 0.2), "the field still takes the request")
        rt.frame(at: 0.2)
        #expect(rt.state.name.text == "Ada")
        #expect(rt.state.changes == 1, "nothing changed, so no change handler ran")
    }

    #if os(macOS)
    final class SetValueLog: @unchecked Sendable {
        var got: [(String, AccessibilityActionValue)] = []
    }

    @Test("VoiceOver setting a value reaches SetValue only where the node offers it (AccessKit macOS adapter)")
    func appKitSetValueBridge() {
        let log = SetValueLog()
        let field = AccessibilityNode(id: "name", role: .textInput, value: "", actions: [.focus, .setValue])
        let el = AppKitAccessibilityMapper.buildElement(from: field, onSetValue: { id, v in log.got.append((id, v)) })
        #expect(el.isAccessibilitySelectorAllowed(#selector(NSAccessibilityElement.setAccessibilityValue(_:))))
        el.setAccessibilityValue("Ada")
        el.setAccessibilityValue(NSNumber(value: 7.2))
        #expect(log.got.count == 2)
        #expect(log.got.first?.0 == "name" && log.got.first?.1 == .text("Ada"))
        #expect(log.got.last?.1 == .number(7.2))

        let label = AccessibilityNode(id: "title", role: .text, value: "Settings", actions: [])
        let plain = AppKitAccessibilityMapper.buildElement(from: label, onSetValue: { id, v in log.got.append((id, v)) })
        #expect(!plain.isAccessibilitySelectorAllowed(#selector(NSAccessibilityElement.setAccessibilityValue(_:))))
        plain.setAccessibilityValue("x")
        #expect(log.got.count == 2, "a node without SetValue takes no request")
    }
    #endif

    @Test("Click on a text field focuses it (`a11y/node.rs:225`, `actions.rs:56`)")
    func clickOnATextFieldFocusesIt() {
        let rt = Runtime(state: Field(edit: TextEdit("hello")), viewport: Vec2(400, 200), systemDark: true) { _, _ in
            col().child(textInput(key: "note", \Field.edit).w(300))
        }
        rt.frame(at: 0.0)
        let note = find(parse(rt.accessibilityJSON()), "note")
        #expect(actions(note).contains("press"), "every field offers Click")
        #expect(rt.accessibilityAction("note", .press, at: 0.01))
        rt.frame(at: 0.02)
        #expect(rt.focusedKey == "note")
        #expect(states(find(parse(rt.accessibilityJSON()), "note")).contains("focused"))
    }

    struct Stepper {
        var level = 2
    }

    @Test("a disabled stepper offers nothing and rejects activation actions (`actions.rs`, commit 23493b069)")
    func disabledStepperStillSteps() {
        let rt = Runtime(state: Stepper(), viewport: Vec2(400, 200), systemDark: true) { s, _ in
            col().child(
                el().key("level").role(.slider).disabled(true)
                    .rangeValue(Double(s.level), min: 0.0, max: 10.0).rangeStep(1.0)
                    .label("Level").size(100, 12)
                    .onStep { st, d, _ in st.level = min(max(st.level + d, 0), 10) }
            )
        }
        rt.frame(at: 0.0)
        #expect(actions(find(parse(rt.accessibilityJSON()), "level")).isEmpty, "a disabled control is not actionable")
        #expect(!rt.accessibilityAction("level", .increment, at: 0.01))
        rt.frame(at: 0.01)
        #expect(rt.state.level == 2)
        #expect(!rt.accessibilityAction("level", .decrement, at: 0.02))
        rt.frame(at: 0.02)
        #expect(rt.state.level == 2)
        #expect(!rt.accessibilityAction("level", .setValue, value: .number(5), at: 0.03))
        rt.frame(at: 0.03)
        #expect(rt.state.level == 2)
        #expect(!rt.accessibilityAction("level", .press, at: 0.04), "no press handler, no press")
    }

    @Test("SetValue edits as the field's El says: one line or many (`runtime/input/keys.rs:186-188`)")
    func setValueFollowsTheElsSingleLine() {
        let rt = Runtime(state: Field(edit: TextEdit()), viewport: Vec2(400, 200), systemDark: true) { _, _ in
            col().child(textInput(key: "note", \Field.edit).w(300))
        }
        rt.frame(at: 0.0)
        #expect(find(parse(rt.accessibilityJSON()), "note")?["role"] as? String == "multiline-text-input")
        #expect(rt.accessibilityAction("note", .setValue, value: .text("a\nb"), at: 0.01))
        rt.frame(at: 0.01)
        #expect(rt.state.edit.text == "a\nb", "a multi-line field keeps the line break")

        let single = Runtime(state: Field(edit: TextEdit("x", multiline: true)), viewport: Vec2(400, 200), systemDark: true) { _, _ in
            col().child(textInput(key: "note", \Field.edit).singleLine().w(300))
        }
        single.frame(at: 0.0)
        #expect(find(parse(single.accessibilityJSON()), "note")?["role"] as? String == "textbox")
        #expect(single.accessibilityAction("note", .setValue, value: .text("a\nb"), at: 0.01))
        single.frame(at: 0.01)
        #expect(!single.state.edit.text.contains("\n"), "a single-line field takes no line break")
    }

    @Test("the element-list tree reads roles and actions as the live tree (`a11y/node.rs:31,222-240`)")
    func elementListProjectorMatchesLiveTree() {
        struct Form2 {
            // Non-empty: the element-list tree reads a text field with no text as secure.
            var name = TextEdit("Ada")
            var note = TextEdit("hi")
            var locked = TextEdit("x")
            var level = 0
        }
        let rt = Runtime(state: Form2(), viewport: Vec2(400, 400), systemDark: true) { s, _ in
            col().children([
                textInput(key: "name", \Form2.name).singleLine().w(200),
                textInput(key: "note", \Form2.note).w(200),
                textInput(key: "locked", \Form2.locked).singleLine().withoutEditAccess().w(200),
                el().key("volume").role(.slider).rangeValue(Double(s.level), min: 0.0, max: 10.0).rangeStep(1.0)
                    .label("Volume").size(100, 12)
                    .onStep { st, d, _ in st.level += d },
            ])
        }
        rt.frame(at: 0.0)
        let listed = AccessibilityTreeBuilder.project(elements: rt.elements(), focusedPath: nil, viewport: Vec2(400, 400))
        let live = rt.accessibilitySnapshot()
        func node(_ n: AccessibilityNode, _ id: String) -> AccessibilityNode? {
            if n.id == id { return n }
            for c in n.children { if let m = node(c, id) { return m } }
            return nil
        }
        for key in ["name", "note", "locked", "volume"] {
            #expect(node(listed, key)?.role == node(live, key)?.role, "role of \(key)")
            #expect(node(listed, key)?.actions == node(live, key)?.actions, "actions of \(key)")
        }
        #expect(node(listed, "note")?.role == .multilineTextInput)
        #expect(node(listed, "name")?.actions.contains(.setValue) == true)
        #expect(node(listed, "locked")?.actions.contains(.setValue) == false, "a field without edit access takes no value")
        #expect(node(listed, "volume")?.actions.contains(.setValue) == true, "a stepped range takes a number")
    }

    // MARK: - `a11y/tests.rs:258` text_fields_expose_lines_caret_and_selection (role)

    struct Field {
        var edit: TextEdit
    }

    @Test("a field that is not single-line is a multi-line text input (`a11y/tests.rs:267`)")
    func multilineFieldRole() {
        let edit = TextEdit("hello world")
        let rt = Runtime(state: Field(edit: edit), viewport: Vec2(400, 200), systemDark: true) { _, _ in
            col().child(textInput(key: "note", \Field.edit).w(300))
        }
        rt.frame(at: 0.0)
        let note = find(parse(rt.accessibilityJSON()), "note")
        #expect(note?["role"] as? String == "multiline-text-input")

        let single = Runtime(state: Field(edit: edit), viewport: Vec2(400, 200), systemDark: true) { _, _ in
            col().child(textInput(key: "note", \Field.edit).singleLine().w(300))
        }
        single.frame(at: 0.0)
        #expect(find(parse(single.accessibilityJSON()), "note")?["role"] as? String == "textbox")
    }
}
