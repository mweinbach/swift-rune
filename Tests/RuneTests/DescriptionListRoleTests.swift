import Testing
@testable import Rune

@Suite("Description-list semantics")
struct DescriptionListRoleTests {
    @Test func canonicalRolesAndNativeDocumentTags() throws {
        let view: El<Int> = col().role("description-list")
            .child(text("Country").role("term"))
            .child(text("Canada").role("definition"))
        #expect(view.role == .descriptionList)
        #expect(view.children.map(\.role) == [.term, .definition])
        let spec = AppSpec<Int>(title: "Details", size: Vec2(320, 200), state: 0) { _, _ in
            col().role(.descriptionList).child(text("Country").role(.term)).child(text("Canada").role(.definition))
        }
        let html = try ToolingHTML.renderHTML(spec: spec, widths: [320], height: 200, document: true).html
        for tag in ["dl", "dt", "dd"] {
            #expect(html.contains("<\(tag)"))
            #expect(html.contains("</\(tag)>"))
        }
        #expect(html.contains("Country"))
        #expect(html.contains("Canada"))
    }
}
