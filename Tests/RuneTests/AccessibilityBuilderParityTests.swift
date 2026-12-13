import Testing
@testable import Rune

@Suite
@MainActor
struct AccessibilityBuilderParityTests {
    private func find(_ key: String, in node: AccessibilityNode) -> AccessibilityNode? {
        if node.id == key { return node }
        for child in node.children {
            if let value = find(key, in: child) { return value }
        }
        return nil
    }

    @Test(arguments: [false, true])
    func actionReplacementUsesOpaqueUTF8InNativeAndWebDispatch(_ native: Bool) throws {
        let composed = "\u{e9}"
        let decomposed = "e\u{301}"
        let rt = Runtime(state: [String](), viewport: Vec2(160, 64)) { _, _ in
            let cell: El<[String]> = el().key("row").role(.article).size(160, 64)
                .label("Invoice").shortcutHint("Ctrl+Enter")
                .a11yAction("", label: "Missing") { values, _ in values.append("missing") }
                .a11yAction("blank", label: "\n\u{2003}\t") { values, _ in values.append("blank") }
                .a11yAction(composed, label: "Old") { values, _ in values.append("old") }
                .onA11yAction(decomposed, label: "Second") { values, _ in values.append("second") }
            return cell
                .a11yActionHandler(composed, label: "New", TxHandler { (values: inout [String]) in values.append("new") })
                .a11yAction(" ", label: "Third") { values, _ in values.append("third") }
                .a11yAction(composed, label: "   ") { values, _ in values.append("invalid") }
        }
        func frame(_ t: Double) {
            if native { _ = rt.renderFrame(at: t) } else { _ = rt.frame(at: t) }
        }
        frame(0)
        let row = try #require(find("row", in: rt.accessibilitySnapshot()))
        let names = [composed, decomposed, " "]
        #expect(row.keyboardShortcut == "Ctrl+Enter")
        #expect(row.customActions.map(\.description) == ["New", "Second", "Third"])
        #expect(row.customActions.map(\.id) == AccessibilityCustomAction.resolveIDs(names))
        #expect(!row.actions.contains(.press))
        let item = try #require(rt.flatNodes.first { $0.key == "row" })
        #expect(item.el.handlers.onA11yActions.count == 3)
        #expect(!rt.accessibilityCustomAction("row", name: "blank"))
        #expect(!WebAccessibilityProjection.performCustomAction(path: item.path, actionID: "", in: rt, at: 0))
        for (i, name) in names.enumerated() {
            let t = Double(i + 1)
            #expect(rt.accessibilityCustomAction("row", name: name, at: t))
            frame(t)
            #expect(WebAccessibilityProjection.performCustomAction(path: item.path, actionID: name, in: rt, at: t + 0.1))
            frame(t + 0.1)
            #expect(rt.accessibilityCustomAction("row", actionID: AccessibilityCustomAction.hashID(name), at: t + 0.2))
            frame(t + 0.2)
        }
        #expect(rt.state == ["new", "new", "new", "second", "second", "second", "third", "third", "third"])
    }

    @Test(arguments: [Int.min, -1, 0, 1, 2, 234, Int.max])
    func tableFieldsClampBeforeProjection(_ value: Int) throws {
        let rt = Runtime(state: value, viewport: Vec2(240, 120)) { amount, _ in
            col().key("table").role(.table).rowCount(amount).columnCount(amount).sizeFull()
                .child(row().key("row").role(.row).rowIndex(amount).size(220, 40)
                    .child(el().key("cell").role(.cell).label("Amount").size(120, 40)
                        .rowIndex(amount).columnIndex(amount).rowSpan(amount).columnSpan(amount)))
        }
        _ = rt.frame(at: 0)
        let root = rt.accessibilitySnapshot()
        let table = try #require(find("table", in: root))
        let cell = try #require(find("cell", in: root))
        let bounded = min(Int(clamping: UInt32.max), max(value, 0))
        #expect(table.rowCount == bounded)
        #expect(table.columnCount == bounded)
        #expect(cell.rowIndex == max(0, bounded - 1))
        #expect(cell.columnIndex == max(0, bounded - 1))
        #expect(cell.rowSpan == max(1, bounded))
        #expect(cell.columnSpan == max(1, bounded))
    }
}
