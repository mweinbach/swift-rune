import Testing
@testable import Rune

@Suite("Mixed-direction paragraph projection", .serialized)
struct ParagraphProjectionTests {
    @Test func inPlaceLabelSelectionPreservesExplicitCursorsAndEditorOwnership() {
        let original: El<Void> = text("label").cursor(.pointer)
        var selectable = original
        selectable.setSelectable(true)
        #expect(selectable.isSelectable && !original.isSelectable)
        #expect(selectable.attachedCursor == .pointer)
        selectable.setSelectable(false)
        #expect(!selectable.isSelectable && selectable.attachedCursor == .pointer)
        let field = textInput(key: "editor", \TextEdit.self).selectable()
        #expect(!field.isSelectable)
        var secure: El<Void> = text("hidden").secure()
        secure.setSelectable(true)
        #expect(!secure.isSelectable)
        let blank: El<Void> = el().selectable()
        #expect(!blank.isSelectable)
    }

    @Test func caretAnchorsClipToEachLocalParagraphIncludingItsEnd() throws {
        let body: El<Void> = text("a\nאב")
            .spanBox(0..<6, .new().padX(2).radius(4))
            .textHighlights([
                .caret(1, .white), .caret(2, .white), .caret(99, .white),
                TextHighlight(0..<6, bg: .white)
            ])
            .dirByParagraph()
        try #require(body.children.count == 2)
        let first = try #require(body.children[0].textHighlights)
        let last = try #require(body.children[1].textHighlights)
        #expect(first.map(\.byteRange) == [1..<1, 0..<1])
        #expect(last.map(\.byteRange) == [0..<0, 4..<4, 0..<4])
        #expect((first + last).allSatisfy { $0.byteRange == $0.authoredRange })
        #expect(last.prefix(2).allSatisfy { $0.isCaret })
        let a = try #require(body.children[0]._cold?.spanBoxes?.first?.style)
        let b = try #require(body.children[1]._cold?.spanBoxes?.first?.style)
        #expect(!a.isOpenStart && a.isOpenEnd)
        #expect(b.isOpenStart && !b.isOpenEnd)
    }

    @Test func neutralLinesInheritWithoutUnnecessarySplits() throws {
        let uniform: El<Void> = text("שלום\n123\n...").dirByParagraph()
        #expect(uniform.children.isEmpty)
        let mixed: El<Void> = text("שלום\n123\n\nEnglish\n123").dirByParagraph()
        #expect(mixed.children.map(\.explicitDir) == [.auto, .rtl, .rtl, .auto, .ltr])
        #expect(mixed.children.allSatisfy { $0.textStyle.exactLines })
        let clamped: El<Void> = text("שלום\nEnglish").maxLines(1).dirByParagraph()
        #expect(clamped.children.isEmpty)
    }

    @Test func splitClipsRangesAndPreservesChildrenAndLinkOwnership() throws {
        let label = "א\nword"
        let original: El<Void> = text(label).key("article")
            .selectable().lineFill(.new(0, 7).bg(.white).outset(1, 3))
            .spanBox(0..<7, .new().padX(2).radius(6))
            .textDecoration(.underline(0..<7).wavy())
            .textHelp(3..<7, "English")
            .link(TextLink(3..<7, id: "link"))
            .copyPrefix("* ").copyBreaks(2, 3)
            .child(text("...").key("existing"))
        let mixed = original.dirByParagraph()
        #expect(mixed.children.map(\.keyId) == ["p0", "p1", "existing"])
        #expect(mixed.role == .group)
        #expect(!mixed.focusable && !mixed.isSelectable)
        let first = mixed.children[0], last = mixed.children[1]
        #expect(first.isSelectable && last.isSelectable)
        #expect(first.copyPrefixString == "* " && last.copyPrefixString == nil)
        #expect(first.copyBreaksPair.before == 2 && first.copyBreaksPair.after == 1)
        #expect(last.copyBreaksPair.before == 1 && last.copyBreaksPair.after == 3)
        #expect(first.textLinks.isEmpty && !first.focusable)
        #expect(last.textLinks.first?.byteRange == 0..<4 && last.focusable)
        #expect(first.textHelpRanges.isEmpty && last.textHelpRanges.first?.range == 0..<4)
        #expect(first.textDecorations.first?.range == 0..<2 && last.textDecorations.first?.range == 0..<4)
        #expect(first._cold?.lineFills?.first?.range == 0..<2 && last._cold?.lineFills?.first?.range == 0..<4)
        #expect(last._cold?.lineFills?.first?.outsetY == 3)
        let left = try #require(first._cold?.spanBoxes?.first?.style)
        let right = try #require(last._cold?.spanBoxes?.first?.style)
        #expect(left.corners == [6,0,0,6] && right.corners == [0,6,6,0])
        #expect(left.padLeft == 2 && left.padRight == 0)
        #expect(right.padLeft == 0 && right.padRight == 2)
        // Verify that projection didn't rewrite the cached source element.
        #expect(original.textLinks.first?.byteRange == 3..<7 && original._cold?.lineFills?.first?.range == 0..<7)
        let disabled = original.disabled().dirByParagraph()
        #expect(disabled.children[1].a11yDisabled && !disabled.children[1].focusable)
    }

    @Test func replacementsStayLocalButExclusionsMayCrossBreaks() throws {
        let src: El<Void> = text("ab\nאב")
        let excluded = src.uncopied(1..<5).dirByParagraph()
        try #require(excluded.children.count == 2)
        #expect(excluded.children[0].uncopiedRanges == [1..<2])
        #expect(excluded.children[1].uncopiedRanges == [0..<2])
        #expect(A11ySpokenText.spokenText(for: excluded.children[0]) == "a")
        #expect(A11ySpokenText.spokenText(for: excluded.children[1]) == "ב")
        let secure = src.uncopied(1..<5).secure().dirByParagraph()
        #expect(secure.children.isEmpty && secure.isSecure)
        let spoken = A11ySpokenText.spokenText(for: secure) ?? ""
        #expect(!spoken.contains("ab") && !spoken.contains("אב"))
        let cross = src.replaceRange(1..<5, "intact").dirByParagraph()
        #expect(cross.children.isEmpty)
        let local = src.replaceRange(3..<5, "one").dirByParagraph()
        try #require(local.children.count == 2)
        #expect(local.children[1].replacementsOverride?.list.first?.range == 0..<2)
        #expect(local.children[1].staticTextProjection("אב")?.displayed == "oneב")
        let hidden = src.conceal([3..<5]).dirByParagraph()
        try #require(hidden.children.count == 2)
        #expect(hidden.children[1].concealedOverride == [0..<2])
        let across = src.conceal([1..<5]).dirByParagraph()
        #expect(across.children.isEmpty)
    }

    @Test func splitSourceIsolatesMoveEveryRangeExactlyOnce() throws {
        let mixed: El<Void> = text("x y\nא").isolate(0..<1, .ltr)
            .lineFill(.new(2, 3).bg(.white)).textDecoration(.overline(2..<3)).dirByParagraph()
        try #require(mixed.children.count == 2)
        let first = mixed.children[0]
        #expect(first._cold?.lineFills?.first?.range == 8..<9)
        #expect(first.textDecorations.first?.range == 8..<9)
        #expect(first.plainText == "\u{2066}x\u{2069} y")
        #expect(first.applyingIsolates().plainText == first.plainText)
    }
}
