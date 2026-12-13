import Rune
import RuneKit
import Testing

@MainActor
struct ControlLabelOverrideTests {
    private struct Model {
        var query = TextEdit("abc")
        #if !RuneKitCoreOnly || RuneKitSortable
        var primary = SortableState()
        var custom = SortableState()
        #endif
    }

    @Test func globalLabelsYieldToLocalOverridesAndIgnoreBlankActions() throws {
        RuneLabels.shared.setLabels { label in
            switch label {
            case .search: "Suchen"
            case .previousMatch: "Vorheriger Treffer"
            case .nextMatch: "Nächster Treffer"
            case .noMatches: "Keine Treffer"
            case .matchCount(let current, let total): "\(current) von \(total)"
            case .close: "Schließen"
            case .expandFold(5101): "Zeile 5101 aufklappen"
            case .collapseFold(5103): "Zeile 5103 zuklappen"
            case .moveUp: "Nach oben"
            case .moveDown: "Nach unten"
            default: nil
            }
        }
        defer { RuneLabels.shared.setLabels(nil) }

        let kit = Kit.neutral(dark: true)
        #if !RuneKitCoreOnly || RuneKitCodeEditor
        let folds = Runtime(state: (), viewport: Vec2(320, 200)) { _, _ in
            CodeView<Void>("alpha\none\nbeta\ntwo").firstLine(5101)
                .folds([.collapsed(0, 1), .expanded(2, 3)])
                .foldLabels { _ in "  " }.build(kit)
        }
        folds.frame(at: 0)
        #expect(folds.element(byKey: "fold-0")?.label == "Zeile 5101 aufklappen")
        #expect(folds.element(byKey: "fold-2")?.label == "Zeile 5103 zuklappen")
        #endif
        let rt = Runtime(state: Model(), viewport: Vec2(500, 420)) { state, _ in
            let bar = FindBar<Model>(state.query)
            #if !RuneKitCoreOnly || RuneKitSortable
            let primary = SortableList<Model>("primary")
                .items([SortableItem("a", "First", el().h(24)), SortableItem("b", "Second", el().h(24))])
                .state(state.primary, \.primary)
            let custom = SortableList<Model>("custom")
                .items([SortableItem("a", "Local first", el().h(24)), SortableItem("b", "Local second", el().h(24))])
                .state(state.custom, \.custom)
                .labels { label in
                    switch label {
                    case .moveUp: "Hoch"
                    case .moveDown: "   "
                    default: nil
                    }
                }
            #endif
            return col().wFull().gap(8)
                .child(bar.matches(active: 1, total: 5).build(kit).key("matches"))
                .child(bar.matches(active: nil, total: 0).build(kit).key("empty"))
                .child(bar.label("Im Chat suchen").statusText("Eigener Status")
                    .previousLabel("Zurück").nextLabel("Weiter").closeLabel("Zu")
                    .build(kit).key("local"))
                #if !RuneKitCoreOnly || RuneKitSortable
                .child(primary.build(kit))
                .child(custom.build(kit))
                #endif
        }
        _ = rt.frame(at: 0)
        _ = rt.frame(at: 1 / 60)
        let nodes = rt.elements()
        func label(_ bar: String, _ child: String) -> String? {
            nodes.first { $0.key == child && $0.path.contains("/@\(bar)/") }?.label
        }
        #expect(rt.element(byKey: "matches")?.label == "Suchen")
        #expect(label("matches", "status") == "2 von 5")
        #expect(label("matches", "prev") == "Vorheriger Treffer")
        #expect(label("matches", "next") == "Nächster Treffer")
        #expect(label("matches", "close") == "Schließen")
        #expect(label("empty", "status") == "Keine Treffer")
        #expect(rt.element(byKey: "local")?.label == "Im Chat suchen")
        #expect(label("local", "status") == "Eigener Status")
        #expect(label("local", "prev") == "Zurück")
        #expect(label("local", "next") == "Weiter")
        #expect(label("local", "close") == "Zu")

        #if !RuneKitCoreOnly || RuneKitSortable
        var actions: [String: [String]] = [:]
        func collect(_ node: AccessibilityNode) {
            if let label = node.label, !node.customActions.isEmpty {
                actions[label] = node.customActions.map(\.description)
            }
            for child in node.children { collect(child) }
        }
        collect(rt.accessibilitySnapshot())
        #expect(actions["First"] == ["Nach unten"])
        #expect(actions["Second"] == ["Nach oben"])
        #expect(actions["Local first"] == ["Nach unten"])
        #expect(actions["Local second"] == ["Hoch"])
        #endif
    }
}
