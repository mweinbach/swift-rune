// crates/rune-kit/tests/a11y/{web_mirror,auto_complete}.rs
import Foundation
import Testing
import Rune
import RuneKit

@MainActor
@Suite("Kit controls in the browser accessibility tree")
struct KitWebAccessibilityTests {
    private typealias Item = [String: Any]

    private func items<S>(_ rt: Runtime<S>) throws -> [Item] {
        try #require(try JSONSerialization.jsonObject(with: Data(rt.a11yJSON().utf8)) as? [Item])
    }

    private func node<S>(_ rt: Runtime<S>, _ key: String) throws -> Item {
        let raw = try JSONSerialization.jsonObject(with: Data(rt.accessibilityJSON().utf8))
        func find(_ item: Item) -> Item? {
            if item["key"] as? String == key { return item }
            for child in item["children"] as? [Item] ?? [] {
                if let result = find(child) { return result }
            }
            return nil
        }
        let root = try #require(raw as? Item)
        return try #require(find(root), "Missing \(key)")
    }

    @Test func menuPreservesTheTriggerAndHidesUnrelatedControls() throws {
        let kit = Kit.neutral(dark: false)
        let rt = Runtime(state: false, viewport: Vec2(480, 360), pixelScale: 1) { open, cx in
            var layers: [El<Bool>] = []
            let trigger = Button<Bool>("Actions").onPress { $0 = true }.build(kit)
            let menu = Menu<Bool>("actions").trigger(trigger).open(open)
                .item(MenuItem("Open").onSelect { $0 = false })
                .item(MenuItem("Disabled item").disabled(true))
                .onClose { $0 = false }
                .build(kit: kit, layer: &layers, cx: cx)
            let body = col().sizeFull().child(menu).child(Button<Bool>("Disabled button").disabled().build(kit))
            return RuneKit.root(body, layers)
        }
        rt.frame(at: 0)
        let closed = try items(rt)
        let button = try #require(closed.first { $0["k"] as? String == "button" && $0["t"] as? String == "Disabled button" })
        #expect(button["dis"] as? Bool == true)
        rt.update(at: 0) { open, _ in open = true }
        for frame in 0...30 { rt.frame(at: Double(frame) / 60) }
        let open = try items(rt)
        let menu = try #require(open.firstIndex { $0["k"] as? String == "group" && $0["o"] as? String == "menu" })
        for title in ["Open", "Disabled item"] {
            var index = try #require(open.firstIndex { $0["o"] as? String == "menuitem" && $0["t"] as? String == title })
            #expect(open[index]["dis"] as? Bool == (title == "Open" ? nil : true))
            while let parent = open[index]["a"] as? Int, parent >= 0, parent < index, index != menu {
                index = parent
            }
            #expect(index == menu)
        }
        let trigger = try #require(open.first { $0["k"] as? String == "button" && $0["t"] as? String == "Actions" })
        #expect(trigger["x"] as? Bool == true)
        #expect(trigger["hp"] as? String == "menu")
        #expect(trigger["ct"] as? String == "actions-menu")
        #expect(trigger["dis"] == nil)
        #expect(!open.contains { $0["t"] as? String == "Disabled button" })
    }

    @Test func sliderTableAndTreeExposeRangesHeadersAndHierarchy() throws {
        struct State {
            var files = TreeModel<String>(key: "files")
            var table = TableState()
        }
        var state = State()
        state.files.insert(parent: nil, id: "src", data: "src")
        state.files.insert(parent: "src", id: "main", data: "main.rs")
        state.files.expandTo("main")
        let kit = Kit.neutral(dark: false)
        let rt = Runtime(state: state, viewport: Vec2(480, 480), pixelScale: 1) { state, cx in
            let volume = Slider<State>("volume", value: 40).range(0...100).step(10)
                .label("Volume").valueText("40%").build(kit)
            let locked = Slider<State>("locked", value: 20).range(0...100).label("Locked").disabled().build(kit)
            let table = TableView<State>(\.table, len: { _ in 1 }, rowID: { _, i in "f\(i)" }).name("Files")
                .column(TableCol("name", "Name").flex(1))
                .column(TableCol("size", "Size").width(90).align(.end).resizable(false))
                .cell { _, _, key in .text(key == "name" ? "main.rs" : "4 KB") }
                .build(state, cx: cx, kit: kit).h(120)
            let tree = Tree<State, String>(\.files, label: { $0 }).name("Workspace").build(state, cx: cx, kit: kit).h(120)
            return col().sizeFull().gap(8).children([volume, locked, table, tree])
        }
        rt.frame(at: 0)
        rt.frame(at: 0)
        let snapshot = try items(rt)
        func match(_ role: String, _ name: String) throws -> Item {
            try #require(snapshot.first { $0["o"] as? String == role && $0["t"] as? String == name }, "Missing \(role) \(name)")
        }
        let volume = try match("slider", "Volume")
        #expect(volume["rg"] as? [Double] == [0, 100, 40])
        #expect(volume["vt"] as? String == "40%")
        #expect(volume["dis"] == nil)
        let locked = try match("slider", "Locked")
        #expect(locked["rg"] as? [Double] == [0, 100, 20])
        #expect(locked["dis"] as? Bool == true)
        #expect(try match("grid", "Files")["k"] as? String == "group")
        #expect(snapshot.contains { $0["o"] as? String == "columnheader" })
        #expect(snapshot.contains { $0["o"] as? String == "gridcell" })
        #expect(try match("tree", "Workspace")["k"] as? String == "group")
        let src = try match("treeitem", "src")
        #expect(src["x"] as? Bool == true)
        #expect(src["l"] as? Int == 1)
        #expect(try match("treeitem", "main.rs")["l"] as? Int == 2)
    }

    @Test func textFieldsAnnounceOnlyAuthoredCompletionModes() throws {
        struct Fields {
            var inline = TextEdit("")
            var list = TextEdit("")
            var both = TextEdit("")
            var plain = TextEdit("")
        }
        let kit = Kit.neutral(dark: false)
        let rt = Runtime(state: Fields(), viewport: Vec2(480, 360)) { _, _ in
            col().sizeFull().children([
                TextInput<Fields>(key: "one", \.inline).label("Inline").autoComplete(.inline).build(kit),
                TextInput<Fields>(key: "two", \.list).label("List").autoComplete(.list).build(kit),
                TextInput<Fields>(key: "three", \.both).label("Both").autoComplete(.both).build(kit),
                TextInput<Fields>(key: "four", \.plain).label("Default").build(kit),
            ])
        }
        rt.frame(at: 0)
        for (key, mode) in [("one", "inline"), ("two", "list"), ("three", "both")] {
            #expect(try node(rt, "\(key)-input")["autoComplete"] as? String == mode)
        }
        #expect(try node(rt, "four-input")["autoComplete"] == nil)
    }

    @Test func onlyTheComboboxSearchFieldAnnouncesListCompletion() throws {
        struct Model {
            var combo = ComboboxState()
            var showFruit = false
        }
        let kit = Kit.neutral(dark: false)
        let rt = Runtime(state: Model(), viewport: Vec2(480, 360)) { state, cx in
            var layer: [El<Model>] = []
            let options = [ComboboxItem(id: "fast", label: "Fast"), ComboboxItem(id: "smart", label: "Smart")]
            let combo = Combobox<Model>("model", state: \.combo, options: options)
                .label("Model").current("fast").build(state, kit: kit, layer: &layer, cx: cx)
            let select = Select<Model>("fruit", options: ["Apple", "Pear"]).label("Fruit").open(state.showFruit)
                .onToggle { $0.showFruit.toggle() }.onClose { $0.showFruit = false }
                .build(kit: kit, layer: &layer, cx: cx)
            return RuneKit.root(col().gap(8).child(combo).child(select), layer)
        }
        rt.frame(at: 0)
        for key in ["model-value-trigger", "fruit-trigger"] {
            #expect(try node(rt, key)["autoComplete"] == nil)
        }
        try #require(rt.accessibilityAction("model-value-trigger", .expand, at: 0.01))
        rt.frame(at: 0.02)
        #expect(try node(rt, "model-value-trigger")["autoComplete"] == nil)
        let search = try node(rt, "model-search")
        #expect(search["autoComplete"] as? String == "list")
        #expect((search["states"] as? [String])?.contains("focused") == true)
        let web = try items(rt)
        let trigger = try #require(web.first { $0["o"] as? String == "combobox" && $0["t"] as? String == "Model" })
        #expect(trigger["ac"] == nil)
        _ = rt.keyDown(KeyEvent(key: .escape), at: 0.03)
        rt.frame(at: 0.04)
        try #require(rt.accessibilityAction("fruit-trigger", .expand, at: 0.05))
        rt.frame(at: 0.06)
        #expect(try node(rt, "fruit-trigger")["autoComplete"] == nil)
        #expect(try node(rt, "fruit-content")["autoComplete"] == nil)
    }
}
