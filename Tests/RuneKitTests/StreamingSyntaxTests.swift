import Testing
import Rune
import RunePerf
import RuneHighlights
@testable import RuneKit

@Suite("Streaming syntax and certified spans", .serialized)
struct StreamingSyntaxTests {
    private func sharesStorage<T>(_ a: [T], _ b: [T]) -> Bool {
        a.withUnsafeBufferPointer { lhs in
            b.withUnsafeBufferPointer { rhs in lhs.baseAddress == rhs.baseAddress }
        }
    }

    private func reference(_ language: String, _ code: String) throws -> [SyntaxHighlight] {
        let lang = try #require(Language.fromName(language))
        var out: [SyntaxHighlight] = []
        var capped = false
        let runs = Highlighter().highlight(Syntax.limitedSource(code), language: lang)
        Syntax.pushHighlights(&out, capped: &capped, runs: runs)
        return out
    }

    @Test func rawUTF8AndPartialCRLFEditsMatchFreshLexing() throws {
        let builtin = SyntaxHighlighter.builtin
        Syntax.resetLexersAndCount()
        let before = SyntaxHighlighter.cacheStats
        let source = "let x = \"é\""
        let first = builtin.highlightStreaming(language: "swift", code: source)
        _ = Syntax.takeMappedTokens()
        let repeated = builtin.highlightStreaming(language: "swift", code: source)
        #expect(sharesStorage(first, repeated))
        #expect(Syntax.takeMappedTokens() == 0)
        let other = "let x = \"e\u{301}\""
        let changed = builtin.highlightStreaming(language: "swift", code: other)
        #expect(try changed == reference("swift", other))
        #expect(first != changed)
        for code in [
            source + "\r", source + "\r\n", source + "\r\n/*", source + "\r\n/* world\r",
            source + "\r\n/* world\rmore\r*/", source + "\r\n/* world\r\nmore\n*/\n", source + "\r\nlet y = 2\n", source,
            other + "\r\nlet y = 3\n", "/*\nlet a = 1\n*/\n", "/*\nlet a = 1\n*/\nlet b = 2",
        ] {
            let current = builtin.highlightStreaming(language: "swift", code: code)
            let fresh = try reference("swift", code)
            #expect(current == fresh, "streaming source \(code.debugDescription)")
        }
        #expect(SyntaxHighlighter.cacheStats == before)
        #expect(Syntax.lexerState.streams.count <= Syntax.maxStreams)
        let warm = Syntax.lexerState.streams.count
        Syntax.trimUnused()
        #expect(Syntax.lexerState.streams.count == warm)
        #expect(Syntax.lexerState.gaugeBytes > 0)
        Syntax.resetLexersAndCount()
        #expect(Syntax.lexerState.gaugeBytes == 0)
    }

    @Test func proofFollowsActualTokensAndRejectsOverflow() {
        let theme = SyntaxTheme.neutral(dark: true).withWeight(.heading, 700)
        var highlights = [
            SyntaxHighlight(range: 0..<2, paint: .kind(.keyword)),
            SyntaxHighlight(range: 3..<9, paint: .kind(.function)),
        ]
        resetSpanProofStats()
        let spans = theme.certifiedSpans(highlights, offset: 4)
        let stats = resetSpanProofStats()
        #expect(spans[0].byteRange == 4..<6)
        #expect(stats.converted == 2 && stats.classified == 2)
        #expect(spans.isPaintOnlyAndDisjoint)
        highlights.append(.init(range: 8..<12, paint: .kind(.heading)))
        let overlap = theme.certifiedSpans(highlights)
        #expect(!overlap.isSortedDisjoint && !overlap.isPaintOnly)
        #expect(overlap[2].weight == 700)
        let overflow = theme.certifiedSpans(highlights, offset: Int.max - 3)
        #expect(overflow.proof == .uncertified)
        let negative = theme.certifiedSpans(highlights, offset: -1)
        #expect(negative.isEmpty && negative.proof == .uncertified)
    }

    @Test func incrementalProofExtendsAndRecomputesOnlyOnInvalidation() throws {
        Syntax.resetLexersAndCount()
        let plain = SyntaxTheme.neutral(dark: true)
        let weighted = plain.withWeight(.heading, 700)
        let builtin = SyntaxHighlighter.builtin
        let firstLine = "fn first(a: usize) -> usize { a + 1 }\n"
        resetSpanProofStats()
        let first = builtin.certifiedSpansStreaming(language: "rust", code: firstLine, theme: weighted)
        let initial = resetSpanProofStats()
        #expect(!first.isEmpty && first.isPaintOnlyAndDisjoint)
        #expect(initial.converted == UInt64(first.count))
        let repeatFirst = builtin.certifiedSpansStreaming(language: "rust", code: firstLine, theme: weighted)
        let repeatStats = resetSpanProofStats()
        #expect(repeatStats.converted == 0 && repeatStats.classified == 0)
        #expect(sharesStorage(first.asSlice, repeatFirst.asSlice))
        let two = firstLine + "let value = first(41);\n"
        let next = builtin.certifiedSpansStreaming(language: "rust", code: two, theme: weighted)
        let delta = resetSpanProofStats()
        #expect(next.count > first.count)
        #expect(delta.converted == UInt64(next.count - first.count))
        #expect(try next == weighted.certifiedSpans(reference("rust", two)))
        let comment = "/* open\n" + two + "*/"
        let replaced = builtin.certifiedSpansStreaming(language: "rust", code: comment, theme: weighted)
        #expect(try replaced == weighted.certifiedSpans(reference("rust", comment)))

        let md = "plain paragraph text\n"
        let prose = builtin.certifiedSpansStreaming(language: "markdown", code: md, theme: weighted)
        #expect(prose.isPaintOnlyAndDisjoint)
        let full = md + "# Weighted Heading\n"
        let heading = builtin.certifiedSpansStreaming(language: "markdown", code: full, theme: weighted)
        #expect(!heading.isPaintOnly && heading.isSortedDisjoint)
        #expect(heading.contains { $0.weight == 700 })
        let unweighted = builtin.certifiedSpansStreaming(language: "markdown", code: full, theme: plain, offset: 9)
        #expect(unweighted.isPaintOnlyAndDisjoint)
        #expect(try unweighted == plain.certifiedSpans(reference("markdown", full), offset: 9))
    }

    @Test func tokenAndSourceLimitsFreezeSettledFrontier() throws {
        Syntax.resetLexersAndCount()
        let builtin = SyntaxHighlighter.builtin
        let large = String(repeating: "let x = 0;\n", count: 10_000)
        let capped = builtin.highlightStreaming(language: "rust", code: large)
        #expect(capped.count == Syntax.maxTokens)
        #expect(try capped == reference("rust", large))
        _ = Syntax.takeMappedTokens()
        let longer = builtin.highlightStreaming(language: "rust", code: large + "let y = 1;\n")
        #expect(Syntax.takeMappedTokens() == 0)
        #expect(sharesStorage(capped, longer))
        let tooLong = "let a = 0;\n" + String(repeating: "a", count: Syntax.maxSourceBytes)
        let limited = builtin.highlightStreaming(language: "rust", code: tooLong)
        #expect(try limited == reference("rust", tooLong))
    }

    @Test func customHighlighterUsesTidiedRangesAndThemeAwareSharedStorage() {
        let custom = SyntaxHighlighter(id: "custom-ranges") { _, _ in
            [
                .init(range: 5..<10, paint: .kind(.heading)),
                .init(range: 0..<2, paint: .kind(.function)),
                .init(range: 1..<4, paint: .kind(.keyword)),
                .init(range: 0..<50, paint: .kind(.keyword)),
            ]
        }
        let code = "a test now"
        let theme = SyntaxTheme.neutral(dark: false)
        let weighted = theme.withWeight(.heading, 700)
        let spans = custom.sharedSpans(language: nil, code: code, theme: weighted)
        #expect(spans.count == 2)
        #expect(spans[1].weight == 700)
        let hit = custom.sharedSpans(language: nil, code: code, theme: weighted)
        #expect(sharesStorage(spans, hit))
        let plain = custom.sharedSpans(language: nil, code: code, theme: theme)
        #expect(plain[1].weight == nil)
        let shifted = custom.sharedSpans(language: nil, code: code, theme: weighted, offset: 4)
        #expect(shifted[1].byteRange == 9..<14)
        let certified = custom.certifiedSpansStreaming(language: nil, code: code, theme: weighted)
        #expect(certified.asSlice == spans && certified.isSortedDisjoint && !certified.isPaintOnly)
        #expect(SyntaxHighlighter.sharedSpanCacheStats.1 > 0)
    }

    @Test func staleBudgetAndLiveSiblingReuse() {
        let gauge = MemoryGauge.heap("kit.test.budget", registry: nil)
        let budget = BudgetCache<Int, String>(limitBytes: 4_096, gauge: gauge)
        budget.advanceCommit()
        budget.insert(1, value: "old", bytes: 64)
        for _ in 0..<1024 { budget.advanceCommit() }
        budget.trimUnused()
        #expect(budget.peek(1) == "old")
        budget.advanceCommit()
        budget.insert(2, value: "new", bytes: 27)
        budget.trimUnused()
        #expect(budget.peek(1) == nil && budget.peek(2) == "new")
        #expect(budget.gaugePayloadBytes == 27)
        #expect(budget.tableBytes > 0)
        #expect(gauge.bytes == Int64(27 + budget.tableBytes))
        budget.clear()
        #expect(gauge.bytes == 0)

        let shared = BudgetCache<Int, String>(limitBytes: 4_096)
        let sibling = Runtime<Bool>(state: true, viewport: .init(100, 100)) { _, _ in
            shared.insert(1, value: "sibling", bytes: 1)
            return text("other")
        }
        let active = Runtime<Bool>(state: true, viewport: .init(100, 100)) { draw, _ in
            if draw { _ = shared.get(1) }
            return text("active")
        }
        sibling.frame(at: 0)
        active.frame(at: 0)
        active.update(at: 1) { state, _ in state = false }
        active.frame(at: 1)
        shared.trimUnused(at: commitGeneration() + 2_000)
        #expect(shared.peek(1) == "sibling")
        shared.rest()
        #expect(shared.peek(1) == "sibling")
        withExtendedLifetime(sibling) {}
    }
}
