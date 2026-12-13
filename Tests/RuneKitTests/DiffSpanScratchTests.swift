import Rune
import Testing
@testable import RuneKit

@Suite("Bounded diff span merging")
struct DiffSpanScratchTests {
    @Test func largeSortedLinesUseNoScratchAndFallbackReleasesAfterTrim() {
        let scratch = DiffSpanCuts.current
        RuntimeTrimHooks.runAll()
        #expect(scratch.capacity == 0)
        let theme = SyntaxTheme.neutral(dark: true)
        let code = String(repeating: "ab", count: 1024)
        let runs = (0..<1024).map { i in
            SyntaxHighlight(range: (i * 2)..<(i * 2 + 1), paint: .color(.white))
        }
        func merge(_ code: String, _ runs: [SyntaxHighlight], _ words: [Range<Int>]) -> [TextSpan] {
            DiffViewHelpers.mergeCodeSpans(code: code, offsetMap: nil, highlights: runs, changedRanges: words,
                                           defaultColor: .black, syntaxTheme: theme, wordBg: .white)
        }
        let sorted = merge(code, runs, [])
        #expect(sorted.filter { $0.color == .white }.count == 1024)
        #expect(sorted.map(\.text).joined() == code)
        #expect(scratch.capacity == 0)
        let unordered = merge(code, runs.reversed(), [])
        #expect(unordered == sorted)
        #expect(scratch.count == 0)
        let capacity = scratch.capacity
        #expect(capacity > 0 && capacity <= 512)
        let custom: [SyntaxHighlight] = [
            SyntaxHighlight(range: 0..<3, paint: .color(.white)),
            SyntaxHighlight(range: 1..<3, paint: .color(.black))
        ]
        let small = merge("0123456789", custom, [2..<6])
        #expect(small.map(\.text) == ["01", "2", "345", "6789"])
        #expect(small.map(\.background) == [nil, .white, .white, nil])
        #expect(scratch.count == 0)
        #expect(scratch.capacity == capacity)
        RuntimeTrimHooks.runAll()
        #expect(scratch.capacity == 0)
    }

    @Test func cachedHighlightIdentityIncludesCaretGeometry() {
        let base = TextHighlight.caret(5, .white)
        let row = DiffRowHighlights(new: [base])
        #expect(row != DiffRowHighlights(new: [base.caretWidth(5)]))
        #expect(row != DiffRowHighlights(new: [base.caretInset(4)]))
        #expect(row != DiffRowHighlights(new: [base.upstream()]))
    }
}
