import Testing
@testable import RuneKit

@Suite("Markdown table cell source positions")
struct MarkdownTableCellTests {
    @Test func escapedPipesAndPartialHeadersKeepAuthoredBytePositions() {
        for source in ["| plain \\| label | other |",
                       "  | a | b |\n  |---|---|\n  | `a\\|b` and `fn_50()` | plain \\| label |\n"] {
            let raw = Array(source.utf8)
            let md = Markdown(source)
            for token in ["label", "fn_50()"] where source.contains(token) {
                let start = (0..<raw.count).first { raw[$0...].starts(with: token.utf8) }!
                #expect(md.find(token) == [start..<(start + token.utf8.count)])
            }
            guard case let .table(table) = md.blocks().first else { Issue.record("Missing table"); continue }
            #expect(table.head.count == 2)
            if let row = table.rows.first {
                #expect(row[0].unpaddedText == "a|b and fn_50()")
                #expect(row[1].text == "plain | label")
                let first = raw.firstIndex(of: 92)!
                #expect(md.find("|").contains(first..<(first + 2)))
            }
        }
    }

    @Test func gfmPadsShortRowsAndTruncatesExtraCells() {
        let source = "A | B\n---|---\nrow\n| A | B | extra |\n\n# After\n"
        let blocks = MarkdownParser.parseAST(source)
        guard case let .table(table) = blocks.first else { Issue.record("Missing table"); return }
        #expect(table.rows.map { $0.map(\.text) } == [["row", ""], ["A", "B"]])
        #expect(blocks.count == 2)
        #expect(Markdown(source).find("extra").isEmpty)
    }
}
