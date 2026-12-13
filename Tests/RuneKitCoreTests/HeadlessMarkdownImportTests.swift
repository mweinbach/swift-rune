import Testing
import RuneHeadless

@Suite("Headless Markdown standalone imports")
struct HeadlessMarkdownImportTests {
    @Test func documentSlotsAndRangeHelpers() {
        let item = MarkdownListItem(
            task: (.open, 2),
            blocks: [.paragraph(inlines: [.text(text: "Ship", source: 6..<10)], source: 6..<10)],
            source: 0..<10
        )
        let document = MarkdownDocument([.list(items: [item], source: 0..<10)])
        let ranges = findSourceRanges("- [ ] Ship", "ship")
        let highlights = MarkdownHighlightState(matches: [ranges])
        let slots = MarkdownSlots<Int>("doc").highlights(highlights)
        let tree = slots.build(document)
        #expect(tree.keyId == "doc")
        #expect(ariaMarkdownHeading(tree, level: 3).keyId == "doc")
        #expect(ariaMarkdownDocument(tree, label: "Notes").keyId == "doc")
        #expect(ariaMarkdownTask(tree, state: .done, label: "Ship", interactive: true).keyId == "doc")
        #expect(highlights.activeKey("doc") == markdownHighlightKey("doc", 0))
        #expect(ranges == [6..<10])
        #expect(applyTaskToggle("- [ ] Ship", byteOffset: 2, next: .done) == "- [x] Ship")
    }
}
