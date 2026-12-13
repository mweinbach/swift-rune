import RuneHeadless
import Testing

@Suite("Standalone search picker import")
struct HeadlessComboboxImportTests {
    private struct Model {
        var picker = ComboboxState()
        var chosen: String?
    }
    @Test func standaloneTypesAndHandlers() {
        let model = Model()
        let options = [ComboboxOption("a", "Apple"), ComboboxOption("b", "Berry").disabled()]
        let picker: ErasedCombobox<Model> = Combobox<Model>(
            "fruit", state: model.picker, options: options, access: \Model.picker
        ).onChoose { state, id, _ in state.chosen = id }.intoErased()
        _ = picker.buildTrigger()
        #expect(comboboxOptionKey("fruit", "b") == "fruit-option-b")
        #expect(filterComboboxOptions(options, query: "ry") == [1])
        #expect(ComboboxFilter.external.apply(options, query: "ry") == [0, 1])
    }
}
