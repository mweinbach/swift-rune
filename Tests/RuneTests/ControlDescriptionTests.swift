import Testing
@testable import Rune

@Suite("Appending validation to an authored control")
struct ControlDescriptionTests {
    struct Model { var edit = TextEdit("") }

    @Test func drillsThroughPlainWrappersAndUniqueEditorWithHiddenSiblings() {
        let editor = textInput(key: "edit", \Model.edit).description("See details!")
        let field: El<Model> = row().role(.textInput)
            .child(row().child(editor))
            .child(textInput(key: "hidden", \Model.edit).a11yHidden())
            .child(text("decorative"))
        let original = col().child(el().a11yHidden()).child(field)
        let described = original.appendControlDescription("Required")
        #expect(described.a11yDescription == nil)
        #expect(described.children[1].a11yDescription == nil)
        #expect(described.children[1].children[0].children[0].a11yDescription == "See details! Required")
        #expect(original.children[1].children[0].children[0].a11yDescription == "See details!")
        #expect(described.children[1].children[1].a11yDescription == nil)
    }

    @Test func compositesKeepTheirOwnErrors() {
        let field = textInput(key: "edit", \Model.edit).description("Previous")
        let wrappers: [El<Model>] = [
            col().role(.searchbox).child(field).child(field),
            row().role("group").child(field),
            row().focusable().child(field),
            row().label("A").child(field),
            row().onPress { _ in }.child(field),
            row().describedBy("details").child(field),
            row().child(text("label")),
        ]
        for wrapper in wrappers {
            let described = wrapper.appendControlDescription("Required")
            #expect(described.a11yDescription == "Required")
            #expect(described.children[0].a11yDescription == wrapper.children[0].a11yDescription)
        }
    }

    @Test func punctuationBlankAndDuplicateMessages() {
        let field = textInput(key: "edit", \Model.edit)
        #expect(field.appendControlDescription("   \n").a11yDescription == nil)
        #expect(field.description("Name?").appendControlDescription("Required").a11yDescription == "Name? Required")
        #expect(field.description("Name").appendControlDescription("Required").a11yDescription == "Name. Required")
        #expect(field.description("Name").appendControlDescription("Name").a11yDescription == "Name")
    }
}
