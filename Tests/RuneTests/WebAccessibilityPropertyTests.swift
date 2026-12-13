import Foundation
import Testing
@testable import Rune

@Suite("Web accessibility shortcut, sorting and cell span metadata")
struct WebAccessibilityPropertyTests {
    @Test func explicitOptionSelectionTakesPrecedenceOverKeyboardNavigation() {
        let active: El<Void> = text("Active").role(.option).itemSelected().focusSelected()
        let passive: El<Void> = text("Passive").role(.option)
        #expect(active.currentAccessibilitySelection)
        #expect(!active.checked(false).currentAccessibilitySelection)
        #expect(!active.a11ySelected(false).currentAccessibilitySelection)
        #expect(passive.checked(true).currentAccessibilitySelection)
        #expect(passive.a11ySelected(true).currentAccessibilitySelection)
    }

    @Test func compactAndSpacedKeyboardChordsPreserveLiteralKeys() {
        #expect(WebAccessibilityShortcuts.normalize(" \t\n ") == nil)
        for (source, expected) in [
            ("Ctrl+S", "Control+S"), ("ctrl+shift+p", "Control+Shift+p"),
            ("Ctrl + Shift + K", "Control+Shift+K"), ("⌘ + S", "Meta+S"),
            ("Command+S", "Meta+S"), ("Super+S", "Meta+S"), ("Opt+A", "Alt+A"),
            ("⌃⌥⇧⌘P", "Control+Alt+Shift+Meta+P"), ("⌘F12", "Meta+F12"),
            ("⇧⌘⏎", "Shift+Meta+Enter"), ("⌘⌫", "Meta+Backspace"),
            ("⌥⎋", "Alt+Escape"), ("Ctrl+Del", "Control+Delete"),
            ("⌘K ⌘S", "Meta+K Meta+S"), ("Ctrl + +", "Control++"),
            ("Ctrl++", "Control++"), ("⌘+", "Meta++"), ("+", "+"),
            ("⇞ ⇟ ⌘←", "PageUp PageDown Meta+ArrowLeft"), ("Shift+é", "Shift+é")
        ] {
            #expect(WebAccessibilityShortcuts.normalize(source) == expected)
        }
    }

    @Test func compactPatchesUpdateAndClearAttributesWithoutResendingEquivalentAliases() throws {
        var state = WebA11yPatchState()
        var header = WebA11yMirrorItem(kind: "columnheader", path: "/table/h", rect: [0, 0, 180, 33])
        header.aria.sorted = true
        header.aria.shortcut = "Ctrl+S"
        header.aria.columnSpan = 3
        header.aria.rowSpan = 2
        func upsert(_ item: WebA11yMirrorItem) throws -> [String: Any] {
            let packet = state.diff(items: [item])
            return try #require((packet?["u"] as? [[String: Any]])?.first)
        }
        let first = try upsert(header)
        #expect(first["so"] as? String == "ascending")
        #expect(first["ks"] as? String == "Control+S")
        #expect(first["rs"] as? Int == 2 && first["cs"] as? Int == 3)
        header.aria.shortcut = "Control + S"
        let equivalent = state.diff(items: [header])
        #expect(equivalent == nil)
        header.aria.sorted = false
        header.aria.shortcut = "⇧⌘K"
        let changed = try upsert(header)
        #expect(changed["so"] as? String == "descending")
        #expect(changed["ks"] as? String == "Shift+Meta+K")
        header.aria.shortcut = "  "
        header.aria.rowSpan = 1
        header.aria.columnSpan = nil
        header.aria.sorted = nil
        let cleared = try upsert(header)
        for key in ["ks", "so", "rs", "cs"] { #expect(cleared[key] == nil) }
    }

    @Test func browserProjectionRetainsExplicitFalseAndNormalizesOnlyTheWebShortcut() throws {
        let rt = Runtime(state: false, viewport: Vec2(340, 200)) { picked, _ in
            col().role(.grid).child(row().role(.row).children([
                text("Header").key("header").role(.columnHeader)
                    .sorted(!picked).shortcutHint(picked ? "⌘A" : "Ctrl+S"),
                text("Merged").key("merged").role(.gridCell)
                    .rowSpan(picked ? 1 : 2).columnSpan(picked ? 1 : 3).a11ySelected(picked),
                text("Option").key("option").role(.option).a11ySelected(picked)
            ]))
        }
        let mirror = WebAccessibilityProjection()
        mirror.enablePatches()
        _ = rt.frame(at: 0)
        let tree = rt.accessibilitySnapshot()
        let header = try #require(tree.children.flatMap(\.children).first { $0.id == "header" })
        #expect(header.keyboardShortcut == "Ctrl+S")
        let first = try #require(mirror.update(rt))
        let root = try #require((JSONSerialization.jsonObject(with: first) as? [String: Any])?["root"] as? [String: Any])
        func flatten(_ node: [String: Any]) -> [[String: Any]] {
            [node] + (node["children"] as? [[String: Any]] ?? []).flatMap(flatten)
        }
        let nodes = flatten(root)
        let published = try #require(nodes.first { $0["key"] as? String == "header" })
        #expect(published["shortcut"] as? String == "Control+S")
        #expect(published["sort"] as? String == "ascending")
        for key in ["merged", "option"] {
            let item = try #require(nodes.first { $0["key"] as? String == key })
            #expect((item["states"] as? [String])?.contains("unselected") == true)
        }
        rt.update { selected, _ in selected = true }
        _ = rt.frame(at: 0.02)
        let update = try #require(mirror.update(rt))
        let changed = try #require((JSONSerialization.jsonObject(with: update) as? [String: Any])?["nodes"] as? [[String: Any]])
        let merged = try #require(changed.first { $0["key"] as? String == "merged" })
        #expect(merged["rowSpan"] == nil && merged["columnSpan"] == nil)
        #expect((merged["states"] as? [String])?.contains("selected") == true)
    }
}
