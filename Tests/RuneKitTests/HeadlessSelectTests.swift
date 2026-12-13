import Foundation
import Rune
import RuneKit
import Testing

@MainActor
@Suite("Headless selects and stable list identities")
struct HeadlessSelectTests {
    private struct App {
        var disclosure = SelectState()
        var selected = "apple"
        var log: [String] = []
        var split = false
        var disabled = false
        var controlled = false
        var indexed = false
        var step = false
        var showActive = true
        var value: String?
    }

    private final class Driver {
        let rt: Runtime<App>
        var time = 0.0

        init(_ configure: (inout App) -> Void = { _ in }) {
            var model = App()
            configure(&model)
            rt = Runtime(state: model, viewport: Vec2(480, 360)) { app, _ in
                let options: [SelectOption] = [
                    SelectOption("apple", "Apple").group("Core").detail("Crisp"),
                    SelectOption("banana", "Banana").group("Core").disabled(),
                    SelectOption("cherry", "Cherry").group("Stone").detail("Sweet"),
                    SelectOption("plum", "Plum").detail("Tart")
                ]
                let lens = Headless.Lens<SelectState>.fromErased(
                    get: { $0.downcast(App.self) { $0.disclosure } },
                    set: { owner, value in owner.downcast(App.self) { $0.disclosure = value } }
                )
                var select = Headless.Select<App>("fruit").options(options)
                    .label("Fruit").placeholder("Pick fruit").current(app.selected).currentLabel(app.value)
                    .highlighted("cherry").details(["Override crisp", nil]).disabled(app.disabled)
                    .stepClosed(app.step).keyOptionsByIndex(app.indexed).emitActiveDescendant(app.showActive)
                    .trigger(row().size(140, 28))
                    .surface(col().w(160))
                    .renderGroup { index, name in text(name).key("group\(index)").size(150, 20) }
                    .renderOption { item in
                        row().size(140, 24).child(text(item.label).a11yHidden())
                            .onClick { $0.log.append("visual-\(item.id)") }
                    }
                    .wrapRows { col().key("internal").child($0) }
                    .openStateLens(app.disclosure, lens)
                    .onToggle { $0.log.append("toggle-\($0.disclosure.isOpen)") }
                    .onClose { $0.log.append("close-\($0.disclosure.isOpen)") }
                    .onChoose { state, id, _ in
                        state.selected = id
                        state.log.append("\(id)-\(state.disclosure.isOpen)")
                    }
                if app.controlled { select = select.open(app.disclosure.isOpen) }
                var layer: [El<App>] = []
                let trigger: El<App>
                if app.split {
                    trigger = select.buildTrigger()
                    select.buildOverlayWith(&layer) { col().key("external").child($0) }
                } else {
                    trigger = select.buildWith(&layer) { col().key("external").child($0) }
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
    }

    @Test func optionMetadataAndDisabledAwareStepping() {
        let empty = SelectOption("pool", "Fast").group(" \n").detail("  ")
        #expect(empty.groupLabel == nil && empty.detailText == nil)
        let grouped = empty.group("Fast").detail("Tier 0").disabled()
        #expect(grouped.groupLabel == "Fast" && grouped.detailText == "Tier 0" && grouped.isDisabled)
        let options = [("a", true), ("b", false), ("c", true), ("d", false)]
        #expect(stepSelectOption(options, current: nil, down: true) == "b")
        #expect(stepSelectOption(options, current: nil, down: false) == "d")
        #expect(stepSelectOption(options, current: "missing", down: true) == "b")
        #expect(stepSelectOption(options, current: "b", down: false) == nil)
        #expect(stepSelectOption(options, current: "b", down: true) == "d")
        #expect(stepSelectOption(options, current: "d", down: true) == nil)
        #expect(stepSelectOption(options, current: "d", down: false) == "b")
        #expect(stepSelectOption([], current: nil, down: false) == nil)
        #expect(stepSelectOption([("a", true)], current: "b", down: true) == nil)
    }

    @Test func stateAndLastOpenSetterDetermineOwnership() throws {
        var state = SelectState()
        state.close()
        #expect(state.phase == .closed)
        state.step(.open)
        state.open()
        #expect(state.isOpen)
        state.step(.toggle)
        #expect(!state.isOpen)
        state.toggle()
        #expect(state.phase == .open)
        let controlled = Driver { $0.controlled = true }
        try controlled.click("fruit-trigger")
        #expect(!controlled.rt.state.disclosure.isOpen && controlled.rt.state.log == ["toggle-false"])
        let disabled = Driver { $0.disclosure.open(); $0.disabled = true }
        #expect(try disabled.element("fruit-trigger").disabled)
        #expect(!disabled.rt.elements().contains { $0.key == "fruit-content" })
        try disabled.click("fruit-trigger")
        #expect(disabled.rt.state.log.isEmpty)
    }

    @Test func splitAndCombinedShareAccessibilityAndObserverOrder() throws {
        let combined = Driver()
        let split = Driver { $0.split = true }
        #expect(combined.dump == split.dump)
        #expect(try combined.element("fruit-trigger").a11yValue == "Apple")
        for d in [combined, split] {
            try d.click("fruit-trigger")
            #expect(d.rt.state.log == ["toggle-true"])
            #expect(try d.element("fruit-content").role == .listbox)
            #expect(d.dump.contains("\"activeDescendant\":\"fruit-option-cherry\""))
            #expect(try d.element("fruit-option-apple").a11yDescription == "Override crisp")
            #expect(try d.element("fruit-option-banana").disabled)
            #expect(try d.element("fruit-option-cherry").a11yDescription == "Sweet")
            #expect(try d.element("fruit-option-plum").a11yDescription == "Tart")
            let groups = d.rt.elements().filter { $0.key?.hasPrefix("group") == true }
            #expect(groups.compactMap(\.key) == ["group0", "group2"])
            try d.click("fruit-option-banana")
            // Disabled options have no choice handler. As with El.disabled,
            // a caller-owned visual's own callback remains independent.
            #expect(d.rt.state.log == ["toggle-true", "visual-banana"])
            #expect(d.rt.state.selected == "apple" && d.rt.state.disclosure.isOpen)
        }
        #expect(combined.dump == split.dump)
        for d in [combined, split] {
            try d.click("fruit-option-cherry")
            #expect(!d.rt.state.disclosure.isOpen && d.rt.state.selected == "cherry")
            #expect(d.rt.state.log == ["toggle-true", "visual-banana", "visual-cherry", "cherry-false"])
            #expect(d.focus == "fruit-trigger")
        }
    }

    @Test func keyboardSteppingSkipsDisabledAndKeepsClosed() throws {
        let d = Driver { $0.step = true; $0.value = "Current value" }
        #expect(try d.element("fruit-trigger").a11yValue == "Current value")
        d.rt.update(at: d.time) { _, tx in tx.focus("fruit-trigger") }
        d.settle()
        d.press(.arrowDown)
        d.press(.arrowDown)
        d.press(.arrowDown)
        d.press(.arrowUp)
        #expect(d.rt.state.selected == "cherry" && !d.rt.state.disclosure.isOpen)
        #expect(d.rt.state.log == ["cherry-false", "plum-false", "cherry-false"])
    }

    @Test func arrowNavigationEscapeAndOutsideDismissal() throws {
        let d = Driver()
        d.press(.tab)
        #expect(d.focus == "fruit-trigger")
        d.press(.arrowDown)
        #expect(d.rt.state.disclosure.isOpen)
        #expect(d.focus == "fruit-option-apple")
        d.press(.arrowDown)
        #expect(d.focus == "fruit-option-cherry")
        d.press(.tab)
        #expect(d.focus == "fruit-option-cherry")
        d.press(.escape)
        #expect(d.focus == "fruit-trigger" && !d.rt.state.disclosure.isOpen)
        #expect(d.rt.state.log == ["toggle-true", "close-false"])
        try d.click("fruit-trigger")
        d.click(Vec2(460, 340))
        #expect(!d.rt.state.disclosure.isOpen && d.rt.state.log.last == "close-false")
    }

    @Test func compatibilityPathsAndLabelMatching() throws {
        let d = Driver { $0.showActive = false; $0.indexed = true; $0.disclosure.open() }
        #expect(try d.element("option0").label == "Apple")
        #expect(!d.dump.contains("activeDescendant"))
        let raw = Headless.Select<Void>("x").current("new").placeholder("Pick")
        #expect(raw.resolveCurrentLabel() == nil && raw.accessibleName == "Pick")
        #expect(raw.matchCurrentByID(false).resolveCurrentLabel() == "new")
        #expect(raw.currentLabel("New label").resolveCurrentLabel() == "New label")
    }

    @Test func groupsRenderOncePerConsecutiveRunAndReportTheHeaderBoundary() {
        var seen: [SelectOptionState] = []
        let select = Headless.Select<Void>("x").open()
            .option(SelectOption("a", "A").group("G"))
            .option(SelectOption("b", "B").group("G").disabled())
            .option(SelectOption("c", "C"))
            .option(SelectOption("d", "D").group("G"))
            .highlighted("b").renderOption { item in seen.append(item); return el() }
        var layer: [El<Void>] = []
        select.buildOverlay(&layer)
        #expect(seen.map(\.afterGroupHeader) == [true, false, false, true])
        #expect(!seen[1].highlighted && seen[1].disabled)
    }

    @Test func listboxRovesByIDThroughReorderAndKeepsLegacyKeysOnRequest() throws {
        struct ListApp {
            var order = ["one", "two", "three"]
            var active: String?
            var chosen = ""
            var numeric = false
        }
        let rt = Runtime(state: ListApp(), viewport: Vec2(500, 320)) { state, _ in
            Headless.Listbox<ListApp>("items").asMenubar().activeID(state.active).label("Commands")
                .keyItemsByIndex(state.numeric)
                .items(state.order.map { name in
                    Headless.ListboxItem(name, name).disabled(name == "two").radio(name == "one")
                        .shortcut("Ctrl+A").help("Command").visual(row().size(80, 32))
                })
                .onActiveID { $0.active = $1 }
                .onChoose { $0.chosen = "\($1)-\($2)" }
                .build()
        }
        var time = 0.0
        func settle() {
            rt.frame(at: time)
            rt.settleAll()
            time += 1.0 / 60
            rt.frame(at: time)
        }
        settle()
        rt.update(at: time) { _, tx in tx.focus("items-item-one") }
        settle()
        _ = rt.keyDown(.init(key: .arrowRight), at: time)
        settle()
        #expect(rt.state.active == "three")
        rt.update(at: time) { app, _ in app.order = ["three", "one", "two"] }
        settle()
        let focused = try #require(rt.elements().first { $0.focused })
        #expect(focused.key == "items-item-three" && focused.role == .menuItemRadio)
        _ = rt.keyDown(.init(key: .enter), at: time)
        settle()
        #expect(rt.state.chosen == "0-three")
        rt.update(at: time) { app, _ in app.numeric = true }
        settle()
        #expect(rt.elements().contains { $0.key == "items-item-0" && $0.label == "three" })
        #expect(Headless.Listbox<ListApp>.clampActive(-1, count: 2, isDisabled: { _ in false }) == nil)
        #expect(Headless.Listbox<ListApp>.clampActive(0, count: 2, isDisabled: { $0 == 0 }) == nil)
    }
}
