#if DEBUG
import Testing
@testable import Rune

@Suite("Debug warnings for unnamed controls")
struct A11yRoleWarningTests {
    @Test func labelSourcesAndNumberedSites() {
        func button(_ key: String) -> El<Int> {
            el().key(key).role(.button).focusable().size(140, 20)
        }
        let page: El<Int> = col().sizeFull().children([
            button("item-0"), button("item-1"), button("other").label("  "),
            button("by-name").label("Close"),
            button("by-reference").labelledBy("caption"),
            text("Open").key("caption").size(140, 20),
            button("by-content").child(text("Done")),
            button("by-tooltip").help("Tools"),
            button("filtered").a11yHidden(),
            button("disabled").disabled(true),
            button("inactive").inert(),
            el().role(.button).size(140, 20)
        ])
        let rt = Runtime(state: 0, viewport: Vec2(180, 320)) { _, _ in page }
        _ = rt.frame(at: 0)
        let sites = AccessibilityRoleWarnings()
        var output: [String] = []
        for _ in 0..<2 { rt.warnNamelessControls(sites) { output.append($0) } }
        #expect(output.count == 2)
        #expect(output.first?.contains("item-0") == true)
        #expect(output.last?.contains("other") == true)
    }

    @Test func fieldsNeverReadOrDiscloseValuesForWarnings() throws {
        final class Counter { var reads = 0 }
        let count = Counter()
        let access = editAccess(get: { (edit: TextEdit) in count.reads += 1; return edit },
                                set: { $0 = $1 })
        let rt = Runtime(state: TextEdit("private contents"), viewport: Vec2(160, 90)) { _, _ in
            col().sizeFull().child(textInput(key: "editor", access).size(140, 28).placeholder("Enter PIN"))
        }
        _ = rt.frame(at: 0)
        let before = count.reads
        var output: [String] = []
        rt.warnNamelessControls(AccessibilityRoleWarnings()) { output.append($0) }
        #expect(count.reads == before)
        #expect(output.count == 1)
        let line = try #require(output.first)
        #expect(line.contains("text field") && line.contains("editor"))
        #expect(!line.contains("private contents") && !line.contains("Enter PIN"))
    }
}
#endif
