#if !RuneKitCoreOnly || RuneKitCodeEditor
import Testing
@testable import Rune
@testable import RuneKit

@MainActor
@Suite("Keyboard and accessibility control of source folds")
struct CodeFoldAccessibilityTests {
    private let kit = Kit.neutral(dark: true)
    private struct Editor {
        var edit = TextEdit("fn outer() {\n  if a {\n    body();\n  }\n}\nfn tail() {}")
        var folds: [FoldRange] = [.expanded(0, 4), .collapsed(1, 3)]
        var disabled = false
        var interactive = true
        var toggles = [Int]()
    }

    private func node<S>(_ rt: Runtime<S>, _ key: String) throws -> AccessibilityNode {
        func find(_ n: AccessibilityNode) -> AccessibilityNode? {
            if n.id == key { return n }
            for child in n.children {
                if let match = find(child) { return match }
            }
            return nil
        }
        return try #require(find(rt.accessibilityTree()))
    }

    private func press<S>(_ rt: Runtime<S>, _ key: Key, _ t: Double) {
        _ = rt.keyDown(KeyEvent(key: key), at: t)
        rt.frame(at: t + 0.01)
        _ = rt.keyUp(KeyEvent(key: key), at: t + 0.02)
        rt.frame(at: t + 0.03)
    }

    @Test func editableGutterRebuildsLocalizedButtonsWithMatchingActions() throws {
        let rt = Runtime(state: Editor(), viewport: Vec2(380, 260), pixelScale: 1) { state, cx in
            var editor = CodeEditor<Editor>(state.edit).onEdit(\.edit).width(300).height(140)
                .firstLine(10).folds(state.folds).foldLabels { label in
                    switch label {
                    case let .expand(line): "Déplier la ligne \(line)"
                    case let .collapse(line): "Replier la ligne \(line)"
                    }
                }
            if state.interactive {
                editor = editor.onFoldToggle { s, index, _ in
                    s.toggles.append(index)
                    toggleFold(&s.folds, startLine: index)
                }
            }
            return editor.disabled(state.disabled).build(kit, cx: cx).key("editor")
        }
        rt.frame(at: 0)
        let first = try node(rt, "fold-0")
        let inner = try node(rt, "fold-1")
        #expect(first.role == .button && first.label == "Replier la ligne 10")
        #expect(first.isExpanded == true)
        #expect(Set(first.actions).isSuperset(of: [.focus, .press, .collapse]))
        #expect(inner.label == "Déplier la ligne 11")
        #expect(inner.isExpanded == false)
        #expect(Set(inner.actions).isSuperset(of: [.focus, .press, .expand]))

        press(rt, .tab, 0.1)
        #expect(rt.element(byKey: "fold-0")?.focused == true)
        let clip = rt.frameSnapshot(at: 0.15).snapshot
        let outlines = clip.commands.compactMap { cmd -> PaintOutline? in
            if case let .outline(outline) = cmd, let i = outline.elementIndex,
               rt.elements()[i].key == "fold-0" { return outline }
            return nil
        }
        let outline = try #require(outlines.first)
        #expect(outline.width == 2 && outline.offset == -2)
        #expect(outline.color == kit.c.borderFocus)
        press(rt, .enter, 0.2)
        #expect(rt.state.folds[0].collapsed && rt.state.toggles == [0])
        #expect(rt.element(byKey: "gutter-numbers")?.text == "10\n15")
        let closed = try node(rt, "fold-0")
        #expect(closed.label == "Déplier la ligne 10" && closed.actions.contains(.expand))
        press(rt, .space, 0.3)
        #expect(!rt.state.folds[0].collapsed && rt.state.toggles == [0, 0])
        #expect(rt.element(byKey: "gutter-numbers")?.text == "10\n11\n14\n15")
        #expect(try node(rt, "fold-0").label == "Replier la ligne 10")

        for (step, action) in [AccessibilityAction.press, .expand, .collapse, .expand].enumerated() {
            let time = 0.4 + 0.1 * Double(step)
            #expect(rt.accessibilityAction("fold-0", action, at: time))
            rt.frame(at: time + 0.01)
            #expect(rt.state.folds[0].collapsed == (step.isMultiple(of: 2)))
        }
        rt.update { s, _ in s.disabled = true }
        rt.frame(at: 0.9)
        let disabled = try node(rt, "fold-0")
        #expect(disabled.isDisabled)
        #expect(!disabled.actions.contains(.press) && !disabled.actions.contains(.focus))
        #expect(!rt.accessibilityAction("fold-0", .press, at: 0.91))
        #expect(!rt.state.folds[0].collapsed)
        rt.update { s, _ in s.disabled = false; s.interactive = false }
        rt.frame(at: 1)
        let inert = try node(rt, "fold-0")
        #expect(inert.isExpanded == true)
        #expect(!inert.actions.contains(.collapse))
        #expect(!inert.actions.contains(.press))
        #expect(!inert.actions.contains(.focus))
    }

    @Test(arguments: [false, true])
    func lineNumberAndReadonlyControlsToggleAndIgnoreBlankLabels(_ standalone: Bool) throws {
        let firstLine = standalone ? 50 : 20
        let rt = Runtime(state: [FoldRange.collapsed(0, 2)], viewport: Vec2(300, 200)) { folds, _ in
            let labels: (FoldLabel) -> String? = {
                switch $0 {
                case let .expand(line): standalone ? "Zeile \(line) öffnen" : "Unfold line \(line)"
                case let .collapse(line): standalone ? "Zeile \(line) schließen" : " \n "
                }
            }
            let toggle: (inout [FoldRange], Int, inout Tx) -> Void = { ranges, index, _ in
                toggleFold(&ranges, startLine: index)
            }
            if standalone {
                return row().child(LineNumberGutter<[FoldRange]>("header\none\ntwo\nfooter")
                    .folds(folds).firstLine(firstLine).onFoldToggle(toggle).foldLabels(labels).build(kit))
            }
            return CodeView<[FoldRange]>("header\none\ntwo\nfooter")
                .folds(folds).firstLine(firstLine).onFoldToggle(toggle).foldLabels(labels).build(kit)
        }
        rt.frame(at: 0)
        let initial = try node(rt, "fold-0")
        #expect(initial.label == (standalone ? "Zeile 50 öffnen" : "Unfold line 20"))
        #expect(initial.isExpanded == false)
        press(rt, .tab, 0.1)
        press(rt, .enter, 0.2)
        let open = try node(rt, "fold-0")
        #expect(open.label == (standalone ? "Zeile 50 schließen" : "Collapse fold at line 20"))
        #expect(open.isExpanded == true)
        press(rt, .space, 0.3)
        #expect(rt.state[0].collapsed)
    }
}
#endif
