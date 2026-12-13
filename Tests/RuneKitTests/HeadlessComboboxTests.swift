import Foundation
import Rune
import RuneKit
import Testing

@MainActor
@Suite("Search combobox behavior")
struct HeadlessComboboxTests {
    private struct App {
        var combo = ComboboxState()
        var current = "fast"
        var choices: [String] = []
        var queries: [String] = []
        var split = false
        var wire = true
        var disabled = false
    }

    private final class Driver {
        let rt: Runtime<App>
        var time = 0.0
        init(_ configure: (inout App) -> Void = { _ in }) {
            var model = App()
            configure(&model)
            rt = Runtime(state: model, viewport: Vec2(400, 320)) { app, _ in
                let options = [
                    ComboboxItem("fast", "Fast").detail("Quick"),
                    ComboboxItem("retired", "Retired").disabled(),
                    ComboboxItem("smart", "Smart"),
                    ComboboxItem("mini", "Mini")
                ]
                let combo = Headless.Combobox<App>("model", state: app.combo, options: options, access: \App.combo)
                    .current(app.current).label("Model").placeholder("Pick one").disabled(app.disabled)
                    .hasPopup(app.wire ? .listbox : nil).controls(app.wire)
                    .trigger(row().key("model-value-trigger").size(160, 28))
                    .surface(col().w(160))
                    .renderOption { row().size(160, 24).child(text($0.option.label).a11yHidden()) }
                    .emptyContent(row().key("empty-row").size(160, 24))
                    .footer(row().key("combo-footer").size(160, 16))
                    .onSearchChange { state, query, _ in state.queries.append(query) }
                    .onChoose { state, id, _ in
                        state.current = id
                        state.choices.append("\(id)-\(state.combo.isOpen)")
                    }
                    .intoErased()
                var layer: [El<App>] = []
                let trigger: El<App>
                if app.split {
                    trigger = combo.buildTrigger()
                    combo.buildOverlay(&layer)
                } else {
                    trigger = combo.build(&layer)
                }
                return root(col().sizeFull().p(16).child(trigger), layer)
            }
            settle()
        }
        func settle() {
            for _ in 0..<3 {
                rt.frame(at: time)
                rt.settleAll()
                time += 1.0 / 60
            }
            rt.frame(at: time)
        }
        func element(_ key: String) throws -> ElementInfo {
            try #require(rt.elements().first { !$0.exiting && $0.key == key }, "Missing \(key)")
        }
        func click(_ key: String) throws {
            let rect = try element(key).rect
            click(Vec2(rect[0] + rect[2] * 0.5, rect[1] + rect[3] * 0.5))
        }
        func click(_ point: Vec2) {
            rt.pointerDown(at: point, at: time)
            rt.pointerUp(at: point, at: time)
            settle()
        }
        func press(_ key: Key, mods: Mods = .none) {
            _ = rt.keyDown(.init(key: key, mods: mods), at: time)
            settle()
        }
        var focus: String? { rt.elements().first { !$0.exiting && $0.focused }?.key }
        var dump: String { rt.accessibilityJSON(pretty: false) }
        func preedit(_ text: String) {
            _ = rt.ime(.preedit(.init(text: text)), at: time)
            settle()
        }
    }

    @Test func stepRevealAndFallback() {
        let options = [ComboboxItem("dis", "Disabled").disabled(), ComboboxItem("a", "First"), ComboboxItem("b", "Second")]
        var state = ComboboxState()
        #expect(state.step(.highlight(id: "a", reveal: true)) == [])
        let reveal = state.step(.toggle(current: "a"))
        #expect(reveal == [.reveal("a")])
        #expect(state.search.focused && state.isOpen)
        state.step(.highlight(id: "dis", reveal: false))
        #expect(state.activeIndex(in: options, filtered: [0, 1, 2]) == 1)
        #expect(state.activeIndex(in: options, filtered: [0]) == nil)
        #expect(state.step(.highlight(id: "b", reveal: true)) == [.reveal("b")])
        #expect(state.activeIndex(in: options, filtered: [0, 1, 2]) == 2)
        state.step(.edited)
        #expect(state.active == nil)
        state.close()
        #expect(!state.search.focused && !state.isOpen && state.active == nil)
    }

    @Test func filtersAndScores() {
        let options = [
            ComboboxItem("scattered", "F x a x s x t"),
            ComboboxItem("detail", "Alpha").detail("fast path"),
            ComboboxItem("exact", "Fast"),
            ComboboxItem("word", "Ultra Fast")
        ]
        #expect(filterComboboxOptions(options, query: "   ") == [0, 1, 2, 3])
        #expect(filterComboboxOptions(options, query: " FAST ") == [2, 1, 3, 0])
        #expect(ComboboxFilter.external.apply(options, query: "zx") == [0, 1, 2, 3])
        let predicate = ComboboxFilter.predicate { $0.label.contains($1) }
        #expect(predicate.apply(options, query: "Fast") == [2, 3])
        let ranked = ComboboxFilter.custom { _, _ in [-1, 99, 3, 1, 3, 100, 0] }
        #expect(ranked.apply(options, query: "all") == [3, 1, 0])
        #expect(scoreComboboxMatch(query: "i\u{307}", value: "İ") == 40)
        #expect(scoreComboboxMatch(query: "ος", value: "ΟΣ") == 40)
        #expect(scoreComboboxMatch(query: "οσ", value: "ΟΣ") == nil)
        #expect(comboboxSearchLabel("Model", custom: "  ") == "Search Model")
        #expect(comboboxSearchLabel("Model", custom: "Filter") == "Filter")
        #expect(resolveComboboxTriggerLabel(options, current: "exact", explicit: nil) == "Fast")
        #expect(resolveComboboxTriggerLabel(options, current: "none", explicit: "Custom") == "Custom")
    }

    @Test func splitAndCombinedAccessibility() throws {
        let both = Driver { $0.combo.step(.toggle(current: "smart")) }
        let split = Driver { $0.split = true; $0.combo.step(.toggle(current: "smart")) }
        #expect(both.dump == split.dump)
        let trigger = try both.element("model-value-trigger")
        #expect(trigger.role == .combobox && trigger.a11yValue == "Fast")
        #expect(try both.element("model-content").role == .dialog)
        #expect(try both.element("model-listbox").role == .listbox)
        #expect(try both.element("model-option-retired").disabled)
        struct Node: Decodable {
            let key: String?
            let states: [String]?
            let children: [Node]?
            func find(_ sought: String) -> Node? {
                if key == sought { return self }
                for child in children ?? [] {
                    if let node = child.find(sought) { return node }
                }
                return nil
            }
        }
        let tree = try JSONDecoder().decode(Node.self, from: Data(both.dump.utf8))
        #expect(tree.find("model-option-smart")?.states?.contains("selected") == true)
        #expect(tree.find("search")?.states?.contains("focused") == true)
        #expect(both.focus == "search")
        _ = try both.element("combo-footer")
        for field in [
            "\"hasPopup\":\"listbox\"", "\"controls\":[\"model-content\"]",
            "\"controls\":[\"model-listbox\"]", "\"activeDescendant\":\"model-option-smart\"",
            "\"autoComplete\":\"list\"", "\"name\":\"Search Model\"", "\"setSize\":4"
        ] {
            let found = both.dump.contains(field)
            #expect(found, "Missing \(field)")
        }
        both.rt.update(at: both.time) { app, _ in app.wire = false }
        both.settle()
        #expect(!both.dump.contains("\"hasPopup\""))
        #expect(!both.dump.contains("\"controls\":[\"model-content\"]"))
        let disabled = Driver { $0.disabled = true }
        try disabled.click("model-value-trigger")
        #expect(!disabled.rt.state.combo.isOpen)
    }

    @Test func searchNavigationAndComposing() throws {
        let d = Driver()
        try d.click("model-value-trigger")
        #expect(d.rt.state.combo.search.focused && d.rt.state.combo.isOpen)
        d.press(.arrowDown)
        #expect(d.rt.state.combo.active == "smart")
        d.press(.text("n"), mods: Mods(ctrl: true))
        #expect(d.rt.state.combo.active == "mini")
        d.press(.arrowDown)
        #expect(d.rt.state.combo.active == "fast")
        d.press(.arrowUp)
        #expect(d.rt.state.combo.active == "mini")
        d.press(.home)
        #expect(d.rt.state.combo.active == "fast")
        d.press(.end)
        #expect(d.rt.state.combo.active == "mini")
        d.press(.text("smart"))
        #expect(d.rt.state.combo.active == nil && d.rt.state.queries == ["smart"])
        #expect(d.dump.contains("\"activeDescendant\":\"model-option-smart\""))
        d.preedit("x")
        d.press(.enter)
        #expect(d.rt.state.combo.isOpen)
        d.press(.escape)
        #expect(d.rt.state.combo.isOpen)
        d.preedit("")
        d.press(.enter)
        #expect(!d.rt.state.combo.isOpen && d.rt.state.current == "smart")
        #expect(d.rt.state.choices == ["smart-false"])
        try d.click("model-value-trigger")
        #expect(d.rt.state.combo.search.text.isEmpty && d.rt.state.queries == ["smart", ""])
        let mini = try d.element("model-option-mini").rect
        d.rt.pointerMove(to: Vec2(mini[0] + 10, mini[1] + 10), at: d.time)
        d.settle()
        #expect(d.rt.state.combo.active == "mini")
        try d.click("model-option-retired")
        #expect(d.rt.state.combo.isOpen)
        d.press(.text("zzzz"))
        _ = try d.element("empty-row")
        #expect(!d.dump.contains("\"activeDescendant\""))
        d.press(.escape)
        #expect(!d.rt.state.combo.isOpen && d.rt.state.current == "smart")
        try d.click("model-value-trigger")
        d.click(Vec2(390, 310))
        #expect(!d.rt.state.combo.isOpen)
        try d.click("model-value-trigger")
        try d.click("model-option-fast")
        #expect(!d.rt.state.combo.isOpen && d.rt.state.current == "fast")
        #expect(d.rt.state.choices == ["smart-false", "fast-false"])
    }
}
