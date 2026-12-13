import Testing
@testable import Rune
@testable import RuneKit

@MainActor
@Suite("Structured lists, action rows and notices")
struct ContentControlTests {
    private let kit = Kit.neutral(dark: true)
    private func element<S>(_ runtime: Runtime<S>, _ suffix: String) throws -> ElementInfo {
        let path = suffix.split(separator: "/").map { "@" + $0 }.joined(separator: "/")
        return try #require(runtime.elements().first { !$0.exiting && $0.path.hasSuffix(path) },
                            "No active element at \(path)")
    }
    private func click<S>(_ runtime: Runtime<S>, _ suffix: String, at time: Double) throws {
        let rect = try element(runtime, suffix).rect
        let point = Vec2(rect[0] + rect[2] * 0.5, rect[1] + rect[3] * 0.5)
        runtime.pointerMove(to: point, at: time)
        runtime.pointerDown(at: point, at: time + 0.01)
        _ = runtime.frame(at: time + 0.02)
        runtime.pointerUp(at: point, at: time + 0.03)
        _ = runtime.frame(at: time + 0.04)
    }
    private func find(_ key: String, in root: AccessibilityNode) -> AccessibilityNode? {
        if root.id == key || root.id.hasSuffix("/" + key) || root.id.hasSuffix("@" + key) { return root }
        for child in root.children {
            if let match = find(key, in: child) { return match }
        }
        return nil
    }

    @Test func descriptionListAlignsColumnsAndKeepsAccessibleDefinitions() throws {
        let runtime = Runtime(state: 0, viewport: Vec2(320, 420), pixelScale: 1) { _, _ in
            DescriptionList<Int>().label("Package details").key("details").item("Version", "1.4.2")
                .item("Details", "This is a long description that requires multiple lines inside a narrow column.")
                .itemEl("Location", text("Open folder").key("open").role(.link).onClick { $0 += 1 })
                .build(kit)
        }
        _ = runtime.frame(at: 0)
        let list = try #require(find("details", in: runtime.accessibilitySnapshot()))
        #expect(list.role == .descriptionList && list.label == "Package details")
        #expect(list.children.map(\.role) == [.term, .definition, .term, .definition, .term, .definition])
        #expect(list.children[0].label == nil && list.children[1].label == nil)
        #expect(list.children[0].children.first?.value == "Version")
        #expect(list.children[1].children.first?.value == "1.4.2")
        #expect(list.children[5].children.first?.role == .link)
        let term = try element(runtime, "item-0/term").rect
        let d0 = try element(runtime, "item-0/definition").rect
        let d1 = try element(runtime, "item-1/definition").rect
        #expect(abs(term[2] - 112) < 0.5)
        #expect(abs(d0[0] - term[0] - 124) < 0.5)
        #expect(abs(d1[0] - d0[0]) < 0.5)
        #expect(d1[3] > d0[3] * 1.5)
        #expect(abs(d1[0] + d1[2] - 320) < 1)
        try click(runtime, "item-2/definition/open", at: 0.1)
        #expect(runtime.state == 1)
    }

    @Test func selectionGroupsIncludeOnlyEnabledLabels() {
        for (enabled, labels) in [(true, false), (true, true), (false, true)] {
            let runtime = Runtime<Void>(state: (), viewport: Vec2(320, 220), pixelScale: 1) { _, _ in
                DescriptionList<Void>().key("details").items([("Version", "1.4.2"), ("Size", "3.1 MB")])
                    .itemMono("SHA", "deadbeef").selectable(enabled).selectableLabels(labels).build(kit)
            }
            _ = runtime.frame(at: 0)
            runtime.update { _, tx in tx.selectAllText("details") }
            _ = runtime.frame(at: 0.1)
            let result = runtime.selectedText()
            if !enabled {
                #expect(result == nil)
            } else if !labels {
                #expect(result == "1.4.2\n3.1 MB\ndeadbeef")
            } else {
                for word in ["Version", "1.4.2", "Size", "3.1 MB", "SHA", "deadbeef"] {
                    #expect(result?.contains(word) == true)
                }
            }
        }
    }

    @Test func stackedRowsScaleAndShareDividerThickness() throws {
        var k = kit.withTextScale(1.5)
        k.metrics.dividerThickness = 2
        let runtime = Runtime<Void>(state: (), viewport: Vec2(350, 420), pixelScale: 1) { _, _ in
            col().child(DescriptionList<Void>().key("stack").controlSize(.extraLarge).layout(.stacked)
                .rowGap(10).dividers().item("Term", "First").item("Another", "Second").build(k))
                .child(DescriptionList<Void>().key("flat").controlSize(.mini).item("Term", "Value").build(k))
        }
        _ = runtime.frame(at: 0)
        let term = try element(runtime, "stack/item-0/term").rect
        let definition = try element(runtime, "stack/item-0/definition").rect
        #expect(definition[1] >= term[1] + term[3])
        #expect(abs(term[2] - definition[2]) < 0.5)
        let divider = try element(runtime, "stack/divider-1")
        #expect(divider.role == .separator && divider.a11yHidden && divider.rect[3] == 2)
        #expect(try element(runtime, "flat/item-0/term").rect[2] == 132)
    }

    @Test func activationAndTrailingControlsUseSiblingTargets() throws {
        struct State { var opens = 0; var checked = false }
        let runtime = Runtime(state: State(), viewport: Vec2(400, 320), pixelScale: 1) { state, _ in
            let toggle = Switch<State>(checked: state.checked).label("Share").hideLabel()
                .onToggle { $0.checked.toggle() }.build(kit, key: "sw")
            return col().role(.list)
                .child(ListRow<State>("Telemetry").key("row").description("Share anonymous crash reports.")
                    .leading(el().size(16, 16)).trailingAccessory(text("More")).chevron()
                    .trailing(toggle).selected().onPress { $0.opens += 1 }.build(kit))
                .child(ListRow<State>("Unavailable").key("off").disabled().onPress { $0.opens += 100 }.build(kit))
                .child(ListRow<State>("Display").key("display").build(kit))
        }
        _ = runtime.frame(at: 0)
        let row = try element(runtime, "row")
        let trigger = try element(runtime, "row/trigger")
        let trailing = try element(runtime, "row/trailing")
        #expect(row.role == .listItem && row.itemSelected && !row.focusable)
        #expect(trigger.role == .button && trigger.focusable && trigger.label == "Telemetry")
        #expect(trigger.a11yDescription == "Share anonymous crash reports.")
        #expect(trigger.rect[0] + trigger.rect[2] <= trailing.rect[0] + 0.01)
        #expect(abs(trigger.rect[3] - row.rect[3]) < 0.5)
        let tree = runtime.accessibilitySnapshot()
        let button = try #require(find("trigger", in: tree))
        #expect(button.actions.contains(.press))
        #expect(find("sw", in: button) == nil)
        #expect(find("sw", in: tree)?.role == .switchControl)
        try click(runtime, "trigger/trailing-accessory/chevron", at: 0.1)
        #expect(runtime.state.opens == 1 && !runtime.state.checked)
        try click(runtime, "trailing/sw", at: 0.2)
        #expect(runtime.state.opens == 1 && runtime.state.checked)
        try click(runtime, "off", at: 0.3)
        #expect(runtime.state.opens == 1)
        let disabled = try element(runtime, "off")
        #expect(disabled.disabled && !disabled.focusable && disabled.layerOpacity == 0.5)
        #expect(!runtime.accessibilityAction("off", .press, at: 0.4))
        #expect(try !element(runtime, "display").focusable)
    }

    @Test func titleRenderAndKeyboardActivation() throws {
        let runtime = Runtime(state: 0, viewport: Vec2(320, 140), pixelScale: 1) { _, _ in
            col().child(ListRow<Int>("Settings").key("settings").controlSize(.large)
                .titleWith { font, ink in text("Preferences").font(font).color(ink).key("custom") }
                .onPress { n, _ in n += 1 }.build(kit))
        }
        runtime.setTabVisitsControls(true)
        _ = runtime.frame(at: 0)
        #expect(try element(runtime, "settings/content/custom").text == "Preferences")
        #expect(try element(runtime, "settings").label == "Settings")
        for (index, key) in [Key.tab, .enter, .space].enumerated() {
            let t = Double(index + 1) * 0.1
            _ = runtime.keyDown(KeyEvent(key: key, mods: .none), at: t)
            _ = runtime.frame(at: t + 0.01)
        }
        #expect(runtime.state == 2)
    }

    @Test func calloutVariantsAndCloseHandler() throws {
        let runtime = Runtime(state: 0, viewport: Vec2(340, 380), pixelScale: 1) { _, _ in
            col().child(Callout<Int>.warning().title("Attention").description("Read this before saving.")
                .label("Review changes").role(.alert).child(text("Custom").key("custom"))
                .action(el().key("save").size(68, 22)).trailing(el().key("status").size(8, 8))
                .onClose { $0 += 1 }.closable().build(kit).key("warning"))
                .child(Callout<Int>.neutral().title("No icon").build(kit).key("neutral"))
        }
        _ = runtime.frame(at: 0)
        let warning = try element(runtime, "warning")
        #expect(warning.role == .alert && warning.label == "Review changes")
        #expect(warning.fill == kit.c.warning.bg)
        #expect(try element(runtime, "warning/icon").a11yHidden)
        #expect(try element(runtime, "warning/body/custom").text == "Custom")
        #expect(try element(runtime, "warning/body/actions/save").rect[2] == 68)
        #expect(try element(runtime, "warning/trailing/status").rect[3] == 8)
        #expect(!runtime.elements().contains { $0.path.hasSuffix("@neutral/@icon") })
        try click(runtime, "warning/close", at: 0.1)
        #expect(runtime.state == 1)
        let hidden = Callout<Void>.success().hideIcon().title("Done").build(kit)
        #expect(hidden.children.count == 1)
        let custom = Callout<Void>.neutral().leading(text("!")).build(kit)
        #expect(custom.children.first?.keyId == "leading")
    }
}
