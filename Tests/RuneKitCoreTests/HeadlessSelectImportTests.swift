import RuneHeadless
import Testing

@Suite("RuneHeadless select exports")
struct HeadlessSelectImportTests {
    @Test func bindingsAndOptionHelpersAreAvailableWithoutStyledControls() {
        struct Model { var disclosure = SelectState.withOpen(true) }
        let app = Model()
        let option = SelectOption("gb", "English").group("Languages")
        let select: Headless.Select<Model> = Select<Model>("language").option(option)
            .current("gb").openState(app.disclosure, \Model.disclosure)
        #expect(select.isOpen && select.resolveCurrentLabel() == "English")
        #expect(selectOptionKey("language", option.id) == "language-option-gb")
        #expect(stepSelectOption([("us", true), ("gb", false)], current: nil, down: true) == "gb")
        let menu = Menu<Model>("actions").activeID("select").item(MenuItem("select", "Select"))
        _ = menu.build()
    }
}

extension HeadlessSelectImportTests {
    @Test func navigationHelpersWorkThroughTheHeadlessProduct() {
        var prefix = TypeAhead.idle
        #expect(prefix.step("B", now: 1) == "b")
        #expect(KitListNav.typeSelect(prefix: "b", at: nil, len: 2) { ["Apple", "Banana"][$0] } == 1)
        #expect(NavStep.down.target(at: 1, len: 2, wrap: true) == 0)
        let action: NavAction = .move(step: .up, extend: false)
        #expect(action != .activate)
        _ = NavPolicy.list(multiSelect: false)
    }
}
