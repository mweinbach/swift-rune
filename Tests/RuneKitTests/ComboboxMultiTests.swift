// rune-headless/src/combobox_tests.rs, rune-kit-core/src/overlays/combobox_tests.rs,
// rune-kit/tests/integration/combobox_multi.rs
import Foundation
import Testing
@testable import Rune
import RuneKit

@MainActor
@Suite("Combobox controlled multi-selection")
struct ComboboxMultiTests {
    private struct App {
        var combo = ComboboxState()
        var selected: [String] = []
        var selectedLabels: [String]?
        var removed: [String] = []
        var disabled = false
        var multiple = true
        var close: Bool?
        var handlesRemoval = false
        var external = false

        mutating func choose(_ id: String) {
            if !multiple { selected = [id] }
            else if let i = selected.firstIndex(of: id) { selected.remove(at: i) }
            else { selected.append(id) }
        }

        mutating func remove(_ id: String) {
            selected.removeAll { $0 == id }
            removed.append(id)
        }
    }

    private struct Node: Decodable {
        let key: String?
        let role: String?
        let value: String?
        let name: String?
        let states: [String]?
        let children: [Node]?

        func find(_ key: String) -> Node? {
            if self.key == key { return self }
            for child in children ?? [] {
                if let match = child.find(key) { return match }
            }
            return nil
        }

        func has(_ state: String) -> Bool { states?.contains(state) == true }
    }

    private final class Driver {
        let runtime: Runtime<App>
        var time = 0.0
        var state: App { runtime.state }

        init(_ options: [ComboboxItem], headless: Bool = false, width: Float = 200,
             initial: App = App(), split: Bool = false) {
            runtime = Runtime(state: initial, viewport: Vec2(480, 420)) { state, cx in
                let options = state.external ? [] : options
                var layer: [El<App>] = []
                let trigger: El<App>
                if headless {
                    var box = Headless.Combobox<App>("tags", state: state.combo, options: options, access: \App.combo)
                        .label("Tags").placeholder("Pick tags").multiple(state.multiple).selected(state.selected)
                        .current(state.selected.first).disabled(state.disabled).externalFilter(state.external)
                        .renderOption { row().size(160, 24).child(text($0.option.label).a11yHidden()) }
                        .onChoose { state, id, _ in state.choose(id) }
                    if let labels = state.selectedLabels { box = box.selectedLabels(labels) }
                    if let close = state.close { box = box.closeOnChoose(close) }
                    if state.handlesRemoval { box = box.onRemove { state, id, _ in state.remove(id) } }
                    let erased = box.intoErased()
                    if split {
                        trigger = erased.buildTrigger()
                        erased.buildOverlay(&layer)
                    } else { trigger = erased.build(&layer) }
                } else {
                    let kit = Kit.neutral(dark: true)
                    var box = Combobox<App>("tags", state: \App.combo, options: options)
                        .label("Tags").placeholder("Pick tags").width(width)
                        .multiple(state.multiple).selected(state.selected)
                        .current(state.selected.first).disabled(state.disabled).externalFilter(state.external)
                        .onChoose { state, id, _ in state.choose(id) }
                    if let labels = state.selectedLabels { box = box.selectedLabels(labels) }
                    if let close = state.close { box = box.closeOnChoose(close) }
                    if state.handlesRemoval { box = box.onRemove { state, id, _ in state.remove(id) } }
                    if split {
                        trigger = box.buildTrigger(state, kit: kit, cx: cx)
                        box.buildOverlay(state, kit: kit, layer: &layer, cx: cx)
                    } else { trigger = box.build(state, kit: kit, layer: &layer, cx: cx) }
                }
                return root(col().sizeFull().p(16).child(trigger), layer)
            }
            frame()
        }

        func frame() {
            for _ in 0..<2 {
                runtime.frame(at: time)
                runtime.settleAll()
                time += 1.0 / 60
            }
            runtime.frame(at: time)
        }

        func edit(_ update: (inout App) -> Void) {
            runtime.update { state, _ in update(&state) }
            frame()
        }

        func rect(_ key: String) throws -> SIMD4<Float> {
            let item = try #require(runtime.elements().first { !$0.exiting && $0.key == key }, "Missing \(key)")
            return SIMD4<Float>(item.rect)
        }

        func click(_ key: String, trailing: Bool = false) throws {
            let r = try rect(key)
            let point = Vec2(r.x + (trailing ? r.z - 8 : r.z / 2), r.y + r.w / 2)
            runtime.pointerDown(at: point, at: time)
            runtime.pointerUp(at: point, at: time)
            frame()
        }

        func press(_ key: Key, mods: Mods = .none, repeating: Bool = false) {
            _ = runtime.keyDown(KeyEvent(key: key, mods: mods), isRepeat: repeating, at: time)
            frame()
        }

        func tree(web: Bool = false) throws -> Node {
            if web {
                let bytes = try #require(WebAccessibilityProjection().update(runtime))
                struct Packet: Decodable { let root: Node }
                return try JSONDecoder().decode(Packet.self, from: bytes).root
            }
            return try JSONDecoder().decode(Node.self, from: Data(runtime.accessibilityJSON().utf8))
        }
    }

    @Test func helpersRespectExternalLabelsAndSummary() {
        let options = [ComboboxItem("fast", "Fast"), ComboboxItem("smart", "Smart")]
        let ids = ["fast", "missing", "smart"]
        let labels = ["", "External Label"]
        #expect(comboboxChipKey("tags", "fast") == "tags-chip-fast")
        #expect(comboboxChipRemoveKey("tags", "fast") == "tags-chip-remove-fast")
        let pairs = resolveComboboxSelectedLabels(options, selected: ids)
        #expect(pairs.map(\.id) == ids)
        #expect(pairs.map(\.label) == ["Fast", "missing", "Smart"])
        #expect(resolveComboboxMultiTriggerValue(options, selected: []) == nil)
        #expect(resolveComboboxMultiTriggerValue(options, selected: ids, explicitLabels: labels) ==
                "Fast, External Label, Smart")
        #expect(resolveComboboxMultiTriggerValue(options, selected: ids, explicit: "3 selected") == "3 selected")
    }

    @Test func headlessTogglesAndPreservesQuery() throws {
        let d = Driver([
            ComboboxItem("fast", "Fast"), ComboboxItem("retired", "Retired").disabled(),
            ComboboxItem("smart", "Smart"), ComboboxItem("mini", "Mini Fast")
        ], headless: true)
        try d.click("tags-value-trigger")
        #expect(d.state.combo.isOpen)
        let initial = try d.tree()
        #expect(initial.find("tags-listbox")?.has("multiselectable") == true)
        #expect(initial.find("tags-option-fast")?.has("unselected") == true)
        #expect(initial.find("tags-option-fast")?.has("selected") == false)
        d.press(.text("fa"))
        d.press(.enter)
        #expect(d.state.combo.isOpen)
        #expect(d.state.selected == ["fast"])
        d.press(.arrowDown)
        #expect(d.state.combo.active == "mini")
        d.press(.enter)
        #expect(d.state.combo.active == "mini")
        #expect(d.state.combo.search.text == "fa")
        #expect(d.state.selected == ["fast", "mini"])
        let tree = try d.tree()
        #expect(tree.find("tags-value-trigger")?.value == "Fast, Mini Fast")
        #expect(tree.find("tags-chip-remove-fast")?.name == "Remove Fast")
        #expect(tree.find("tags-chip-remove-fast")?.role == "button")
        #expect(tree.find("tags-option-mini")?.has("selected") == true)
        #expect(tree.find("tags-option-fast")?.has("selected") == true)
        try d.click("tags-option-fast")
        #expect(d.state.selected == ["mini"])
        #expect(d.state.combo.isOpen && d.state.combo.search.focused)
        #expect(d.state.combo.search.text == "fa")
        let clicked = try d.tree()
        #expect(clicked.find("tags-option-fast")?.has("unselected") == true)
        #expect(clicked.find("tags-option-mini")?.has("selected") == true)
        for query in ["f", ""] {
            d.press(.backspace)
            #expect(d.state.combo.search.text == query)
            #expect(d.state.selected == ["mini"])
        }
        d.press(.backspace)
        #expect(d.state.selected.isEmpty && d.state.combo.isOpen)
        d.edit { $0.selected = ["fast", "smart"]; $0.handlesRemoval = true }
        d.press(.escape)
        try d.click("tags-chip-remove-fast")
        #expect(d.state.removed == ["fast"])
        #expect(d.state.selected == ["smart"])
        #expect(!d.state.combo.isOpen)
        d.edit { $0.close = true }
        try d.click("tags-value-trigger")
        #expect(d.state.combo.active == "smart")
        d.press(.enter)
        #expect(!d.state.combo.isOpen)
    }

    @Test func chipsWrapAndHonorBackspaceRemovalAndExplicitLabels() throws {
        let d = Driver([
            ComboboxItem("alpha", "Alpha Kit"), ComboboxItem("gamma", "Gamma Kit"),
            ComboboxItem("delta", "Delta Kit"), ComboboxItem("sigma", "Sigma Kit"),
            ComboboxItem("off", "Omega Kit").disabled()
        ], width: 180)
        let empty = try d.rect("tags-value-trigger").w
        #expect(abs(empty - 28) < 0.5)
        try d.click("tags-value-trigger")
        let initial = try d.tree()
        #expect(initial.find("tags-viewport")?.has("multiselectable") == true)
        #expect(initial.find("tags-option-alpha")?.has("unselected") == true)
        d.press(.text("kit"))
        d.press(.enter)
        #expect(d.state.selected == ["alpha"])
        d.press(.arrowDown)
        d.press(.enter)
        #expect(d.state.selected == ["alpha", "gamma"])
        #expect(d.state.combo.active == "gamma")
        try d.click("tags-option-delta")
        try d.click("tags-option-sigma")
        let ids = ["alpha", "gamma", "delta", "sigma"]
        #expect(d.state.combo.isOpen && d.state.combo.search.text == "kit")
        #expect(d.state.selected == ids)
        let wrapped = try d.rect("tags-value-trigger").w
        #expect(wrapped > empty + 16)
        let first = try d.rect("tags-chip-alpha")
        let last = try d.rect("tags-chip-sigma")
        #expect(last.y > first.y + 10)
        let tree = try d.tree()
        for id in ids {
            #expect(tree.find("tags-option-\(id)")?.has("selected") == true)
        }
        for query in ["ki", "k", ""] {
            d.press(.backspace)
            #expect(d.state.combo.search.text == query)
            #expect(d.state.selected == ids)
        }
        d.press(.backspace, repeating: true)
        #expect(d.state.selected == ids)
        d.press(.backspace)
        #expect(d.state.selected == ["alpha", "gamma", "delta"])
        #expect(d.state.combo.isOpen)
        d.edit { $0.handlesRemoval = true }
        d.press(.escape)
        try d.click("tags-chip-remove-gamma")
        #expect(!d.state.combo.isOpen)
        #expect(d.state.selected == ["alpha", "delta"])
        #expect(d.state.removed == ["gamma"])
        d.edit { $0.external = true; $0.selectedLabels = ["Custom Alpha", "Custom Delta"] }
        let external = try d.tree()
        #expect(external.find("tags-value-trigger")?.value == "Custom Alpha, Custom Delta")
        #expect(external.find("tags-chip-remove-alpha")?.name == "Remove Custom Alpha")
    }

    @Test func fiftyOptionsPreserveFocusAndExposeIndependentWebSelection() throws {
        let d = Driver((0..<50).map { i in
            let n = i < 10 ? "0\(i)" : "\(i)"
            return ComboboxItem("opt-\(n)", "Topic \(n)").disabled(i == 12)
        })
        try d.click("tags-value-trigger")
        d.press(.text("1"))
        d.press(.enter)
        #expect(d.state.combo.isOpen && d.state.combo.search.text == "1")
        #expect(d.state.selected == ["opt-10"])
        d.press(.arrowDown)
        d.press(.enter)
        #expect(d.state.selected == ["opt-10", "opt-11"])
        d.press(.arrowDown)
        #expect(d.state.combo.active == "opt-13")
        try d.click("tags-option-opt-14")
        let ids = ["opt-10", "opt-11", "opt-14"]
        #expect(d.state.selected == ids)
        #expect(d.state.combo.isOpen && d.state.combo.search.focused)
        #expect(d.state.combo.search.text == "1")
        #expect(d.state.combo.active == "opt-13")
        for id in ids {
            _ = try d.rect(comboboxChipKey("tags", id))
            _ = try d.rect(comboboxChipRemoveKey("tags", id))
        }
        for web in [false, true] {
            let tree = try d.tree(web: web)
            #expect(tree.find("tags-viewport")?.has("multiselectable") == true)
            for id in ids {
                #expect(tree.find("tags-option-\(id)")?.has("selected") == true)
            }
            #expect(tree.find("tags-option-opt-13")?.has("unselected") == true)
            #expect(tree.find("tags-option-opt-13")?.has("selected") == false)
        }
        d.press(.backspace)
        #expect(d.state.combo.search.text.isEmpty && d.state.selected == ids)
        d.press(.backspace)
        #expect(d.state.combo.isOpen && d.state.selected == ["opt-10", "opt-11"])
        d.press(.escape)
        try d.click("tags-chip-remove-opt-10")
        #expect(!d.state.combo.isOpen && d.state.selected == ["opt-11"])
        d.edit { $0.disabled = true }
        try d.click("tags-chip-remove-opt-11")
        #expect(d.state.selected == ["opt-11"])
        try d.click("tags-value-trigger")
        #expect(!d.state.combo.isOpen)
    }

    @Test(arguments: [false, true])
    func splitTriggerDeduplicatesAndProtectsIME(headless: Bool) throws {
        let d = Driver([ComboboxItem("x", "One"), ComboboxItem("y", "Two")],
                       headless: headless, initial: App(selected: ["x", "y", "x"]), split: true)
        let tree = try d.tree()
        #expect(tree.find("tags-value-trigger")?.value == "One, Two")
        // Aim at the styled trigger’s chevron, or a label in the bare chip strip.
        // The chip remove buttons deliberately consume presses independently.
        try d.click("tags-value-trigger", trailing: !headless)
        #expect(d.state.combo.isOpen && d.state.combo.active == "x")
        #expect(d.state.selected == ["x", "y", "x"])
        d.press(.backspace, mods: Mods(shift: true))
        #expect(d.state.selected == ["x", "y", "x"])
        _ = d.runtime.ime(.preedit(.init(text: "q")), at: d.time)
        d.frame()
        d.press(.backspace)
        #expect(d.state.selected == ["x", "y", "x"])
        _ = d.runtime.ime(.preedit(.init(text: "")), at: d.time)
        d.frame()
        d.press(.backspace)
        #expect(d.state.selected == ["x", "x"])
    }

    @Test(arguments: [false, true])
    func singleSelectionKeepsOriginalClosePolicy(headless: Bool) throws {
        let d = Driver([ComboboxItem("a", "Alpha"), ComboboxItem("b", "Beta")],
                       headless: headless, initial: App(multiple: false))
        try d.click("tags-value-trigger")
        let tree = try d.tree()
        let list = try #require(tree.find(headless ? "tags-listbox" : "tags-viewport"))
        #expect(!list.has("multiselectable"))
        d.press(.arrowDown)
        d.press(.enter)
        #expect(!d.state.combo.isOpen && d.state.selected == ["b"])
        d.edit { $0.close = false }
        try d.click("tags-value-trigger")
        d.press(.arrowUp)
        d.press(.enter)
        #expect(d.state.combo.isOpen && d.state.selected == ["a"])
    }
}
