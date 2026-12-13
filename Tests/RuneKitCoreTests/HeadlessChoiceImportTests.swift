import RuneHeadless
import Testing

@Suite struct HeadlessChoiceImportTests {
    @Test func standaloneChoiceBuilders() throws {
        let option = RadioItem<Int>("a", "Alpha").checked(true).onSelect { $0 += 1 }
        let group = RadioGroup<Int>("choices").item(option)
            .item(RadioItem("b", "Beta").disabled()).selectedId("b").build()
        #expect(option.isChecked && !option.isDisabled)
        #expect(group.children.count == 2 && group.children[0].keyId == "choices-item-0")
        let selected = Segmented<Int>.nextSelected(current: 1, index: 1, allowEmpty: true)
        #expect(selected == nil)
        let style = SegmentedMode.tabs
        let item = SegmentedItem<Int>("c", "Gamma").selected(true)
        let tab = try #require(Segmented<Int>("tabs").mode(style).item(item).build().children.first)
        #expect(item.isSelected && tab.itemSelected && tab.keyId == "tabs-item-0")
    }
}
