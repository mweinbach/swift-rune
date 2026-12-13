import Testing
@testable import RuneKit

@Suite("CommonMark and GFM parsing through the Rune Markdown document model")
struct MarkdownParserParityTests {
    private func paragraph(_ source: String, dialect: MarkdownDialect = .init()) throws -> MarkdownInline {
        let blocks = MarkdownParser.parseAST(source, dialect: dialect)
        try #require(blocks.count == 1)
        guard case let .para(content) = blocks[0] else { throw ExpectedParagraph() }
        return content
    }

    private struct ExpectedParagraph: Error {}

    @Test func entityNamesScalarsAndAuthoredRanges() throws {
        let source = "&CounterClockwiseContourIntegral; &acE; &fjlig; &#0; &#xD800; &#1114112; &#X1f600; &#00000000; &copy &copy;"
        let content = try paragraph(source)
        #expect(content.text == "∳ ∾\u{333} fj � � � 😀 &#00000000; &copy ©")
        #expect(Markdown(source).find("fj") == [40..<47])
        let destination = try paragraph("[a](/a&ouml; 'title')")
        #expect(destination.links == [.init(start: 0, end: 1, url: "/aö")])
        #expect(MarkdownParser.parseAST("![a](<a b> (cat &amp; dog))") == [
            .image(src: "a b", alt: "a", title: "cat & dog")
        ])
    }

    @Test func inlineCodeSpaceTrimmingKeepsCombiningScalarsAndSourceBytes() throws {
        let source = "` \u{301}abc `"
        let content = try paragraph(source)
        let code = try #require(content.spans.first { $0.style == .code })
        let bytes = content.text.utf8.dropFirst(code.start).prefix(code.end - code.start)
        #expect(Array(bytes) == Array("\u{301}abc".utf8))
        #expect(Markdown(source).find("abc") == [4..<7])

        let spaces = try paragraph("`   `")
        let allSpace = try #require(spaces.spans.first { $0.style == .code })
        #expect(allSpace.end - allSpace.start == 3)
    }

    @Test func everyTerminatedNamedCharacterReferenceRoundTrips() throws {
        let rows = MarkdownEntityNames.rows.withUTF8Buffer { String(decoding: $0, as: UTF8.self) }
        let entries = rows.split(separator: "\n")
        #expect(entries.count == 2125)
        for entry in entries {
            let fields = entry.split(separator: " ")
            let reference = Array("&\(fields[0]);".utf8)
            let result = MarkdownEntities.decode(reference, at: 0, limit: reference.count)
            let value = try #require(result)
            #expect(value.1 == reference.count)
            let expected = fields.dropFirst().compactMap { UInt32($0, radix: 16) }
            #expect(value.0.unicodeScalars.map(\.value) == expected)
        }
    }

    @Test func runsCloseInsideOutAndRespectUnicodeFlanking() throws {
        let nested = try paragraph("A ***B*** C *x **y** z*")
        #expect(nested.text == "A B C x y z")
        #expect(nested.spans == [
            .init(start: 2, end: 3, style: .strong), .init(start: 2, end: 3, style: .em),
            .init(start: 8, end: 9, style: .strong), .init(start: 6, end: 11, style: .em)
        ])
        let unicode = try paragraph("aa*bb*cc _aa_ __a__ 🌕_space_🌕")
        #expect(unicode.text == "aabbcc aa a 🌕space🌕")
        #expect(unicode.spans.last == .init(start: 16, end: 21, style: .em))
        let strike = try paragraph("~old~ and ~~older~~ but a_b_c and ~~~raw~~~")
        #expect(strike.text == "old and older but a_b_c and ~~~raw~~~")
        #expect(strike.spans == [.init(start: 0, end: 3, style: .strike), .init(start: 8, end: 13, style: .strike)])
    }

    @Test func veryLongDelimiterRunsUseAnIterativeStack() throws {
        let delimiter = String(repeating: "*", count: 4096)
        let content = try paragraph(delimiter + "x" + delimiter)
        #expect(content.text == "x")
        #expect(content.spans.count == 2048)
        #expect(content.spans.allSatisfy { $0 == .init(start: 0, end: 1, style: .strong) })
    }

    @Test func linksOwnTheirLabelDelimitersAndRejectNestedLinks() throws {
        let crossing = try paragraph("*before [inside*](url)")
        #expect(crossing.text == "*before inside*")
        #expect(crossing.spans == [.init(start: 8, end: 15, style: .link)])
        let nested = try paragraph("[outer [inner](u)](v)")
        #expect(nested.text == "[outer inner](v)")
        #expect(nested.links == [.init(start: 7, end: 12, url: "u")])
        let styled = try paragraph("*[one **two**](url)*")
        #expect(styled.spans == [
            .init(start: 4, end: 7, style: .strong), .init(start: 0, end: 7, style: .link),
            .init(start: 0, end: 7, style: .em)
        ])
        let fallback = try paragraph("[a](bad link)\n\n[a]: /fallback")
        #expect(fallback.text == "a(bad link)")
        #expect(fallback.links == [.init(start: 0, end: 1, url: "/fallback")])
        #expect(try paragraph("[link](<a\nb>)").links.isEmpty)
        let deep = String(repeating: "(", count: 40) + String(repeating: ")", count: 40)
        #expect(try paragraph("[link](url" + deep + ")").links.isEmpty)
    }

    @Test func imageLiftingDistinguishesLeadingSpaceSoftBreakAndHardBreak() {
        for (separator, expected) in [(" ", " hi"), ("\n", "hi"), ("  \n", "\nhi")] {
            #expect(MarkdownParser.parseAST("![a](url)" + separator + "hi") == [
                .image(src: "url", alt: "a", title: ""), .para(.init(text: expected))
            ])
        }
        #expect(MarkdownParser.parseAST("![outer ![inner](x)](u)") == [
            .para(.init(text: "outer")), .image(src: "x", alt: "inner", title: "")
        ])
    }

    @Test func rawInlineContextsOwnTheirBreakSpelling() throws {
        #expect(try paragraph("foo\\\\\nbar").text == "foo\\ bar")
        #expect(try paragraph("foo \n  bar").text == "foo bar")
        #expect(try paragraph("foo  \n  bar").text == "foo\nbar")
        let tick = String(UnicodeScalar(96))
        #expect(try paragraph(tick + "A  \n   B" + tick).unpaddedText == "A      B")
        #expect(try paragraph(tick + "A\\\n   B" + tick).unpaddedText == "A\\    B")
        let html = MarkdownDialect().htmlAsText().hardBreaks()
        #expect(try paragraph("x <i\n  title=\"hi\">", dialect: html).text == "x <i\n  title=\"hi\">")
    }

    @Test func columnAwareCodeHandlesTabsFencesAndBlankLines() {
        #expect(MarkdownParser.parseAST("  \talpha\tbeta\n") == [.code("alpha\tbeta")])
        #expect(MarkdownParser.parseAST("    alpha\n      \n      beta") == [.code("alpha\n  \n  beta")])
        #expect(MarkdownParser.parseAST("  ~~~swift\n x\n  y\n   z\n  ~~~") == [.code("x\ny\n z")])
        #expect(MarkdownParser.parseAST("-\t\talpha\n") == [.list(start: nil, items: [[.code("  alpha")]])])
        #expect(MarkdownParser.parseAST(">\t\talpha\n") == [.quote([.code("  alpha")])])
        #expect(MarkdownParser.parseAST("    ***\n") == [.code("***")])
        #expect(MarkdownParser.parseAST("    multi\n\n\n    line\n") == [.code("multi\n\n\nline")])
    }

    @Test func eachListSiblingDeterminesItsOwnContinuationIndent() {
        let flat = MarkdownParser.parseAST("- a\n - b\n  - c\n   - d\n    - e\n")
        let items: [[MarkdownDocBlock]] = ["a", "b", "c", "d - e"].map { [.para(.init(text: $0))] }
        #expect(flat == [.list(start: nil, items: items)])
        #expect(MarkdownParser.parseAST("1.  alpha\n\n        body\n") == [
            .list(start: 1, items: [[.para(.init(text: "alpha")), .code("body")]])
        ])
        #expect(MarkdownParser.parseAST("-\n\n  after\n") == [
            .list(start: nil, items: [[]]), .para(.init(text: "after"))
        ])
        #expect(MarkdownParser.parseAST("* a\n* * *\n* b\n") == [
            .list(start: nil, items: [[.para(.init(text: "a"))]]), .rule,
            .list(start: nil, items: [[.para(.init(text: "b"))]])
        ])
        #expect(MarkdownParser.parseAST("1. one\n2) two\n") == [
            .list(start: 1, items: [[.para(.init(text: "one"))]]),
            .list(start: 2, items: [[.para(.init(text: "two"))]])
        ])
    }

    @Test func quoteContinuationsOnlyExtendParagraphs() {
        #expect(MarkdownParser.parseAST("> a\nb\n===\n") == [
            .quote([.para(.init(text: "a b ==="))])
        ])
        #expect(MarkdownParser.parseAST(">     alpha\n    beta\n") == [
            .quote([.code("alpha")]), .code("beta")
        ])
        #expect(MarkdownParser.parseAST("> a\n    - b\n") == [.quote([.para(.init(text: "a - b"))])])
        #expect(MarkdownParser.parseAST("> a\n    > b\n") == [.quote([.para(.init(text: "a > b"))])])
    }

    @Test func interruptedNumberingBelongsToTheWholeParagraph() throws {
        let source = "Notes\n4. one\n5. **two**\n8. three\n\nAfter"
        let cache = MarkdownDocCache(capacity: 4)
        for end in source.indices {
            let prefix = String(source[...end])
            let cached = cache.docCached(prefix)
            let fresh = MarkdownParser.parseDocument(prefix)
            #expect(cached.blocks == fresh.blocks)
            #expect(cached.tasks == fresh.tasks)
            #expect(cached.maps == fresh.maps)
            #expect(cached.blockStarts == fresh.blockStarts)
        }
        #expect(MarkdownParser.parseAST("a\n4. b\n===") == [
            .heading(level: 1, .init(text: "a 4. b"))
        ])
        let marked = try paragraph("*a\n4. b*")
        #expect(marked.text == "a 4. b")
        #expect(marked.spans == [.init(start: 0, end: 6, style: .em)])
        #expect(MarkdownParser.parseAST("a\n4. b\n5.") == [
            .para(.init(text: "a")), .list(start: 4, items: [[.para(.init(text: "b 5."))]])
        ])
        let linked = try paragraph("[a\n4. b](url)")
        #expect(linked.links == [.init(start: 0, end: 6, url: "url")])
    }

    @Test func leadingPipesCanInterruptParagraphsAndTableBoundariesStayLocal() throws {
        let blocks = MarkdownParser.parseAST("> intro\n> | a | b |\n> |---|---|\n> | 1 | 2 |\nafter | text\n")
        try #require(blocks.count == 2)
        guard case let .quote(quote) = blocks[0] else { throw ExpectedParagraph() }
        try #require(quote.count == 2)
        guard case let .table(table) = quote[1] else { throw ExpectedParagraph() }
        #expect(quote[0] == .para(.init(text: "intro")))
        #expect(table.head.map(\.text) == ["a", "b"])
        #expect(table.rows.map { $0.map(\.text) } == [["1", "2"]])
        #expect(blocks[1] == .para(.init(text: "after | text")))
        let end = MarkdownParser.parseAST("x|y\n-|- \n|\n")
        #expect(end.last == .para(.init(text: "|")))
    }

    @Test func escapedPipesAreDecodedBeforeDestinationsAndReferenceLabels() throws {
        let source = "| [a](first\\\\|second) | [first\\\\|second] |\n|---|---|\n\n[first\\|second]: /target\n"
        guard case let .table(table)? = MarkdownParser.parseAST(source).first else { throw ExpectedParagraph() }
        try #require(table.head.count == 2)
        #expect(table.head[0].links.first?.url == "first|second")
        #expect(table.head[1].links.first?.url == "/target")
        #expect(table.head[1].text == "first|second")
        let pipe = Markdown(source).find("|")
        #expect(pipe.contains { String(decoding: Array(source.utf8)[$0], as: UTF8.self) == "\\\\|" })
    }

    @Test func nestedItemsAndMixedStrikeDelimitersRespectTheirBoundaries() throws {
        #expect(MarkdownParser.parseAST("- a\n  - next\nend") == [
            .list(start: nil, items: [[
                .para(.init(text: "a")), .list(start: nil, items: [[.para(.init(text: "next end"))]])
            ]])
        ])
        let mixed = try paragraph("_k_~x~~x~[next](url)")
        #expect(mixed.text == "k~x~~x~next")
        #expect(mixed.spans.map(\.style) == [.em, .link])
    }

    @Test func urlBoundariesAreRecomputedAfterLiftingImages() throws {
        let raw = "]![a](img)https://example.com![b](img)"
        let blocks = MarkdownParser.parseAST(raw)
        try #require(blocks.count == 4)
        guard case let .para(body) = blocks[2] else { throw ExpectedParagraph() }
        #expect(body.links == [.init(start: 0, end: 19, url: "https://example.com")])
        let disabled = MarkdownParser.parseAST(raw, dialect: .init(autolink: false))
        guard case let .para(plain) = disabled[2] else { throw ExpectedParagraph() }
        #expect(plain.links.isEmpty)
    }
}
