import Testing
import Rune

@Suite("Rich document replacement and selection export")
struct DocumentFormattingTests {
    @Test func directDisplayRequiresUntransformedPublicTextWithoutComposition() {
        var edit = TextEdit("ab")
        #expect(edit.isDirectDisplay)
        edit.setConcealed([0..<1])
        #expect(!edit.isDirectDisplay && edit.display().text == "b")
        edit.clearConcealed()
        edit.setReplacements([(0..<1, "a")])
        #expect(!edit.isDirectDisplay && edit.display().text == edit.text)
        edit.clearReplacements()
        #expect(edit.isDirectDisplay)
        edit.setSelection(anchor: 1, focus: 1)
        edit.setPreedit("日本")
        #expect(!edit.isDirectDisplay && edit.display().text == "a日本b")
        edit.commitPreedit("日本")
        #expect(edit.isDirectDisplay && edit.text == "a日本b")
        edit.isSecure = true
        #expect(!edit.isDirectDisplay && edit.display().text != edit.text)
        edit.isRevealed = true
        #expect(!edit.isDirectDisplay && edit.display().text == edit.text)
    }

    @Test func inputConnectionDefaultsToThePublishedByteBudget() throws {
        var edit = TextEdit(String(repeating: "x", count: 12_000), multiline: true)
        #expect(TextEdit.imeWindowBytes == 4096)
        // At EOF the centered window only contains its leading half.
        let tail = try #require(edit.imeTextWindow())
        #expect(tail.text.utf8.count == TextEdit.imeWindowBytes / 2)
        edit.setCaret(6_000)
        let window = try #require(edit.imeTextWindow())
        #expect(window.text.utf8.count == TextEdit.imeWindowBytes)
        #expect(edit.imeTextWindow(maxBytes: TextEdit.imeWindowBytes) == window)
    }

    @Test func metadataReplacementHonorsMasksAndCanonicalizesWithoutUndo() {
        let source = TextEdit("ábc\ndef", multiline: true).rich()
            .allowRichMarks(.bold).allowBlocks([.bullet, .paragraph])
        var edited = source
        edited.setMarks([RichMarkRange(2..<4, .bold), RichMarkRange(0..<2, .bold),
                         RichMarkRange(5..<8, .italic), RichMarkRange(70..<90, .bold)])
        #expect(edited.richMarks == [RichMarkRange(0..<4, .bold)])
        edited.setBlocks([.bullet(0), .code, .bullet(0)])
        #expect(edited.blocks == [.bullet(0), .paragraph])
        edited.setSelection(anchor: 4, focus: 0)
        #expect(edited.currentBlock == .bullet(0))
        #expect(!edited.hasHistory)
        #expect(source.blocks == [.paragraph, .paragraph])
        #expect(source.richMarks.isEmpty)
        edited.setMarks([])
        edited.setBlocks([])
        #expect(edited.richMarks.isEmpty && edited.blocks == [.paragraph, .paragraph])
        #expect(!edited.hasHistory)
    }

    @Test func selectedHTMLHonorsReverseUTF8SelectionsAndSecureEditors() {
        var edit = TextEdit("before\nα<&β after", multiline: true).rich()
        edit.setBlocks([.paragraph, .quote])
        edit.setMarks([RichMarkRange(7..<13, .bold)])
        edit.setSelection(anchor: 13, focus: 7)
        let html = edit.selectedHTML()
        #expect(html.contains("<blockquote") && html.contains("&lt;&amp;"))
        let selection = TextEdit.fromHTML(html)
        #expect(selection.text == "α<&β")
        #expect(selection.richMarks == [RichMarkRange(0..<6, .bold)])
        edit.setCaret(9)
        #expect(edit.selectedHTML().isEmpty)
        edit.isSecure = true
        edit.setSelection(anchor: 13, focus: 7)
        edit.setMarks([RichMarkRange(7..<13, .bold)])
        edit.setBlocks([.quote])
        #expect(edit.richMarks.isEmpty && edit.blocks.isEmpty)
        #expect(edit.selectedHTML().isEmpty && edit.toHTML().isEmpty)
    }

    @Test func clearingAnArmedStylePreservesInheritedFormattingAndRedo() {
        var edit = TextEdit("word", multiline: true).rich()
        edit.setMarks([RichMarkRange(0..<4, .bold)])
        edit.toggleMark(.italic)
        #expect(edit.hasRichMark(.italic))
        edit.clearTypingStyle()
        #expect(!edit.hasRichMark(.italic) && edit.hasRichMark(.bold))
        #expect(!edit.hasHistory)
        edit.insert("s")
        #expect(edit.richMarks == [RichMarkRange(0..<5, .bold)])
        #expect(edit.hasHistory)
        let undone = edit.undo()
        #expect(undone && edit.text == "word" && edit.hasHistory)
        edit.clearHistory()
        #expect(!edit.hasHistory)
    }
}
