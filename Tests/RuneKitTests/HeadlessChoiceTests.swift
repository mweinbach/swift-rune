import Testing
import Foundation
@testable import Rune
@testable import RuneKit

@MainActor
@Suite("Radio and segmented controls")
struct HeadlessChoiceTests {
    private struct Model {
        var selection: Int? = 0
        var calls: [String] = []
        var flags = [true, false, true]
    }

    private typealias Radio = Headless.RadioItem<Model>
    private typealias Group = Headless.RadioGroup<Model>
    private typealias Segment = Headless.SegmentedItem<Model>
    private typealias Segments = Headless.Segmented<Model>
    private final class Driver<S> {
        let rt: Runtime<S>
        var now = 0.0
        init(_ rt: Runtime<S>) {
            self.rt = rt
            frame()
        }

        func step() -> Double { now += 0.016; return now }
        func frame() { _ = rt.frame(at: step()) }

        func focus(_ key: String) {
            rt.update(at: step()) { _, tx in tx.focus(key, ring: true) }
            frame()
        }
        func press(_ key: Key, _ mods: Mods = .none) {
            _ = rt.keyDown(KeyEvent(key: key, mods: mods), at: step())
            _ = rt.keyUp(KeyEvent(key: key, mods: mods), at: step())
            frame()
        }
        func click(_ key: String) throws {
            let p = try rt.findClickPoint(key)
            rt.pointerDown(at: p, at: step())
            rt.pointerUp(at: p, at: step())
            frame()
        }
        func node(_ key: String) throws -> [String: Any] {
            func find(_ node: [String: Any]) -> [String: Any]? {
                if node["key"] as? String == key { return node }
                for child in node["children"] as? [[String: Any]] ?? [] {
                    if let hit = find(child) { return hit }
                }
                return nil
            }
            let tree = try JSONSerialization.jsonObject(with: Data(rt.accessibilityJSON(pretty: false).utf8))
            return try #require(find((tree as? [String: Any]) ?? [:]), "Missing \(key)")
        }
    }

    private func view(_ builder: @escaping (Model) -> El<Model>) -> Driver<Model> {
        Driver(Runtime(state: Model(), viewport: Vec2(660, 540), reducedMotion: true) { state, _ in
            col().sizeFull().child(builder(state)).child(el().key("preview").role(.group).label("Preview").size(50, 20))
        })
    }

    @Test func choiceMetaAndFlagResolution() throws {
        let item = Radio("key", "Label").checked(true).disabled().onSelect { $0.calls.append("wrong") }
        #expect(item.id == "key" && item.label == "Label")
        #expect(item.isChecked && item.isDisabled)
        let disabled = item.build()
        #expect(!disabled.focusable && disabled.handlers.onPress == nil && disabled.role == .radio)
        let group = Group("group").items([
            Radio("é", "é").checked(true), Radio("e\u{301}", "e").checked(true),
            Radio("c", "c").visual(el().key("preserved"))
        ])
        func checks(_ group: Group) -> [Bool] { group.build().children.map { $0.a11yChecked == .trueState } }
        #expect(checks(group) == [true, true, false])
        #expect(checks(group.selectedOpt(nil)) == [false, false, false])
        #expect(checks(group.selectedID("e\u{301}")) == [false, true, false])
        #expect(checks(group.selected(3)) == [false, false, false])
        #expect(checks(group.selected(0).selectedId(nil)) == [false, false, false])
        let container = group.container(col().key("host"))
            .itemsContainer(row().key("options")).build()
        #expect(container.keyId == "host" && container.children.first?.keyId == "options")
        let choices = try #require(container.children.first?.children)
        #expect(choices.map(\.keyId) == ["group-item-0", "group-item-1", "preserved"])
        #expect(choices[1].a11yPosInSet?.position == 2 && choices[1].a11yPosInSet?.size == 3)
        let unkeyed = Group("").item(Radio("a", "")).build()
        #expect(unkeyed.keyId == nil && unkeyed.children.first?.keyId == nil)
        let keyed = Group("").item(Radio("a", "")).onSelect { _, _, _ in }.build()
        #expect(keyed.children.first?.keyId == "item-0")
        #expect(Group("empty").build().children.isEmpty)
        #expect(group.disabled().build().children.allSatisfy { !$0.focusable && $0.handlers.onPress == nil })
    }

    @Test func radioKeysAccessibilityAndChainedActivation() throws {
        let d = view { model in
            let item = Radio("dark", "Dark").description("Easier at night")
                .onSelectHandler(TxHandler { (s: inout Model) in s.calls.append("item") })
            return Group("theme").label("Theme").description("How windows look")
                .selectedOpt(model.selection)
                .item(Radio("light", "Light").shortcut("F2").controls("preview"))
                .item(Radio("system", "System").disabled())
                .item(item)
                .renderItem { status in row().size(120, 30).child(text(status.label).a11yHidden()) }
                .onSelectHandler(Headless.ItemHandler { (s: inout Model, index, id, _) in
                    s.selection = index
                    s.calls.append(id)
                }).build()
        }
        let group = try d.node("theme")
        #expect(group["name"] as? String == "Theme" && group["description"] as? String == "How windows look")
        let first = try d.node("theme-item-0")
        #expect(first["controls"] as? [String] == ["preview"])
        #expect(first["shortcut"] as? String == "F2")
        #expect(first["position"] as? Int == 1 && first["setSize"] as? Int == 3)
        let disabled = try d.node("theme-item-1")
        #expect((disabled["states"] as? [String])?.contains("disabled") == true)
        let dark = try d.node("theme-item-2")
        #expect(dark["description"] as? String == "Easier at night")
        d.focus("theme-item-0")
        for key in [Key.arrowDown, .arrowRight, .arrowUp, .arrowLeft, .end, .home] {
            let next = d.rt.state.selection == 0 ? 2 : 0
            d.press(key)
            #expect(d.rt.focusedKey == "theme-item-\(next)")
            #expect(d.rt.state.selection == next)
        }
        #expect(d.rt.state.calls == ["dark", "light", "dark", "light", "dark", "light"])
        d.press(.pageDown)
        #expect(d.rt.state.calls.count == 6)
        try d.click("theme-item-2")
        #expect(d.rt.state.calls.suffix(2) == ["item", "dark"])
        #expect(d.rt.state.selection == 2)
    }

    @Test func independentAxisRTLAndSpaceOnly() {
        let d = view { model in
            row().dir(.rtl).child(Group("rtl").orientation(.horizontal).axis(.horizontal).wrap(false)
                .selectedOpt(model.selection).items([
                    Radio("a", "الأول"), Radio("b", "معطل").disabled(), Radio("c", "الثالث")
                ]).pressOnReturn(false).renderItem { _ in el().size(60, 24) }
                .onSelect { s, i, id in s.selection = i; s.calls.append(id) }.build())
        }
        d.focus("rtl-item-0")
        d.press(.arrowDown)
        #expect(d.rt.state.selection == 0 && d.rt.state.calls.isEmpty)
        d.press(.arrowLeft)
        #expect(d.rt.state.selection == 2 && d.rt.state.calls == ["c"])
        d.press(.arrowRight)
        #expect(d.rt.state.selection == 0 && d.rt.state.calls == ["c", "a"])
        d.press(.enter)
        #expect(d.rt.state.calls.count == 2)
        d.press(.text(" "))
        #expect(d.rt.state.calls == ["c", "a", "a"])
    }

    @Test func segmentedSelectsOnMotionOnlyInAutomaticModes() throws {
        func control(_ mode: Headless.SegmentedMode, _ activation: Headless.TabActivation) -> Driver<Model> {
            view { model in
                Segments("group").mode(mode).activation(activation).selectedOpt(model.selection)
                    .label("Range")
                    .item(Segment("week", "Week").shortcut("F2").controls("preview"))
                    .item(Segment("three", "Three weeks").disabled())
                    .item(Segment("month", "Month").description("Last 30 days"))
                    .renderItem { _ in el().size(80, 32) }
                    .onSelect { state, index, id in
                        state.calls.append(id)
                        state.selection = Segments.nextSelected(current: state.selection, index: index, allowEmpty: mode == .toggle)
                    }.build()
            }
        }
        for (mode, activation) in [(Headless.SegmentedMode.radio, Headless.TabActivation.automatic),
                                   (.toggle, .automatic), (.tabs, .automatic), (.tabs, .manual)] {
            let d = control(mode, activation)
            let first = try d.node("group-item-0")
            #expect(first["controls"] as? [String] == ["preview"])
            #expect(first["shortcut"] as? String == "F2")
            let last = try d.node("group-item-2")
            #expect(last["description"] as? String == "Last 30 days")
            d.focus("group-item-0")
            d.press(.arrowDown)
            #expect(d.rt.state.selection == 0 && d.rt.state.calls.isEmpty)
            d.press(.arrowRight)
            #expect(d.rt.focusedKey == "group-item-2")
            let manual = activation == .manual || mode == .toggle
            #expect(d.rt.state.selection == (manual ? 0 : 2))
            if manual { d.press(.enter) }
            #expect(d.rt.state.selection == 2 && d.rt.state.calls == ["month"])
            d.press(.text(" "))
            #expect(d.rt.state.selection == (mode == .toggle ? nil : 2))
        }
    }

    @Test func independentTogglesPreserveCustomVisualsAndHandlers() throws {
        let d = view { model in
            let items = model.flags.enumerated().map { index, flag in
                Segment(String(index), "Mark \(index)").selected(flag)
                    .visual(el().size(60, 40).key("item\(index)"))
                    .onSelectTx { state, _ in state.flags[index].toggle() }
            }
            return Segments("format").items(items).asToggle().pressOnReturn(false).build()
        }
        d.focus("item0")
        d.press(.arrowRight)
        #expect(d.rt.focusedKey == "item1")
        d.press(.enter)
        #expect(d.rt.state.flags == [true, false, true])
        d.press(.text(" "))
        #expect(d.rt.state.flags == [true, true, true])
        try d.click("item0")
        #expect(d.rt.state.flags == [false, true, true])
        #expect(Segments.nextSelected(current: 1, index: 1, allowEmpty: false) == 1)
    }

    @Test func styledAndBareItemsMatchRovingAndActivation() throws {
        let d = view { model in
            let kit = Kit.neutral(dark: false)
            var root: El<Model> = col().gap(10)
            let labels = ["One", "Two", "Three"]
            let styled = RadioGroup<Model>().label("Mode").items(labels.enumerated().map { i, label in
                RadioItem(label: label, checked: model.selection == i).disabled(i == 1)
                    .onSelect { state in state.selection = i }
            }).build(kit, key: "radio")
            root = root.child(styled)
            let control = SegmentedControl<Model>(labels: labels, selected: model.selection)
                .segmentState(1, .disabled).onPick { s, i, _ in s.selection = i }.build(kit, key: "seg")
            root = root.child(control)
            let items = labels.enumerated().map { i, label in
                Segment(label, label).disabled(i == 1).visual(el().size(60, 30))
                    .onSelect { state in state.selection = i }
            }
            return root.child(Segments("raw").selectedOpt(model.selection).items(items).build())
        }
        for index in 0..<3 {
            let a = try d.node("radio-item\(index)")
            let b = try d.node("seg-segment\(index)")
            let c = try d.node("raw-item-\(index)")
            for field in ["role", "name"] {
                #expect(a[field] as? String == b[field] as? String)
                #expect(a[field] as? String == c[field] as? String)
            }
            for field in ["states", "actions"] {
                #expect(a[field] as? [String] == b[field] as? [String])
                #expect(a[field] as? [String] == c[field] as? [String])
            }
        }
        for prefix in ["radio-item", "seg-segment", "raw-item-"] {
            d.focus(prefix + "0")
            d.press(.arrowRight)
            #expect(d.rt.focusedKey == prefix + "2")
            d.press(.text(" "))
            #expect(d.rt.state.selection == 2)
            d.press(.arrowLeft)
            d.press(.enter)
            #expect(d.rt.state.selection == 0)
        }
    }

    @Test func iconOnlySizingFallbackLabelsAndScrolling() throws {
        let kit = Kit.neutral(dark: true)
        let control = SegmentedControl<Model>.iconsOnly([("Record", KitIcons.mic), ("Keys", KitIcons.keyboard)], selected: 1)
        #expect(control.width(20).labelsFit(kit))
        let built = control.segmentSize(width: 50, height: 38).iconSize(17).build(kit, key: "mode")
        let option = try #require(built.children.first { $0.keyId == "mode-segment0" })
        #expect(option.a11yLabel == "Record" && option.a11yHelp == "Record")
        #expect(option.children.map(\.keyId) == ["mode-icon0"])
        let d = view { _ in
            let plain = SegmentedControl<Model>(labels: ["Record", "Fallback text"], selected: 0)
                .iconOnly().icon(0, KitIcons.mic).asTabs().fit().build(kit, key: "tabs")
            let noScroll = control.asTabs().fit().scrolls(false).build(kit, key: "fixed")
            return col().child(built).child(plain).child(noScroll)
        }
        let segment = try #require(d.rt.element(byKey: "mode-segment0"))
        #expect(abs(segment.rect[2] - 50) < 0.01)
        let glyph = try #require(d.rt.element(byKey: "mode-icon1"))
        #expect(abs(glyph.rect[2] - 17) < 0.01)
        #expect(d.rt.element(byKey: "tabs-label0") == nil)
        #expect(d.rt.element(byKey: "tabs-label1") != nil)
        #expect(d.rt.element(byKey: "tabs-scroll") != nil)
        #expect(d.rt.element(byKey: "fixed-scroll") == nil)
        let long = SegmentedControl<Model>(labels: ["A long label"], selected: 0)
        #expect(!long.segmentSize(10, 25).labelsFit(kit))
    }
}

// crates/rune-kit-core/src/headless_parity_tests.rs
extension HeadlessChoiceTests {
    @Test("Styled segmented tabs and bare tab lists expose the same navigation and semantics",
          arguments: [false, true])
    func tabsParity(rtl: Bool) throws {
        struct Form { var styled = 0; var bare = 0 }
        let d = Driver(Runtime(state: Form(), viewport: Vec2(480, 300), reducedMotion: true) { form, _ in
            let title = rtl ? "تبويبات" : "Settings"
            let names = rtl ? ["الأول", "معطل", "الثالث"] : ["General", "Billing", "Security"]
            let styled = SegmentedControl<Form>(labels: names, selected: form.styled)
                .label(title).segmentState(1, .disabled)
                .controls(0, "shared-panel").controls(1, "shared-panel").controls(2, "shared-panel")
                .asTabs().onPick { state, index, _ in state.styled = index }
                .build(.neutral(dark: true), key: "styled")
            let bare = Headless.Tabs<Form>("bare").label(title).selected(form.bare)
                .tab(Headless.TabItem("first", names[0]).controls("shared-panel"))
                .tab(Headless.TabItem("middle", names[1]).disabled(true).controls("shared-panel"))
                .tab(Headless.TabItem("last", names[2]).controls("shared-panel"))
                .renderTab { row().size(70, 24).child(text($0.label)) }
                .onSelect { state, index, _ in state.bare = index }.buildTablist()
            return col().dir(rtl ? .rtl : .ltr).gap(8).child(styled).child(bare)
                .child(col().size(280, 70).key("shared-panel").role(.tabPanel).label("Settings panel"))
        })
        for key in ["styled", "bare-tablist"] {
            let list = try d.node(key)
            #expect(list["role"] as? String == "tablist")
            #expect(list["orientation"] as? String == "horizontal")
            #expect(list["name"] as? String == (rtl ? "تبويبات" : "Settings"))
            #expect(list["setSize"] as? Int == 3)
        }
        let panel = try d.node("shared-panel")
        #expect(panel["role"] as? String == "tabpanel")
        for i in 0..<3 {
            let a = try d.node("styled-segment\(i)")
            let b = try d.node("bare-tab-\(i)")
            #expect(a["name"] as? String == b["name"] as? String)
            for tab in [a, b] {
                #expect(tab["role"] as? String == "tab")
                #expect(tab["position"] as? Int == i + 1)
                #expect(tab["controls"] as? [String] == ["shared-panel"])
                let states = tab["states"] as? [String] ?? []
                #expect(states.contains("selected") == (i == 0))
                #expect(states.contains("disabled") == (i == 1))
                if i == 1 { #expect(tab["actions"] == nil) }
            }
        }
        for styled in [true, false] {
            d.focus(styled ? "styled" : "bare-tab-0")
            let next: Key = rtl ? .arrowLeft : .arrowRight
            for (key, selected) in [(next, 2), (next, 0), (.end, 2), (.home, 0)] {
                d.press(key)
                #expect((styled ? d.rt.state.styled : d.rt.state.bare) == selected)
            }
            if rtl {
                d.press(.arrowLeft)
                #expect((styled ? d.rt.state.styled : d.rt.state.bare) == 2)
                d.press(.arrowRight)
                #expect((styled ? d.rt.state.styled : d.rt.state.bare) == 0)
            }
        }
    }
}
