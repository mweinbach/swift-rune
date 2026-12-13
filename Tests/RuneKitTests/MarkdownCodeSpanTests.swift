import Testing
@testable import Rune
@testable import RuneKit

@Suite("Markdown code projection, syntax reuse and diff contrast")
struct MarkdownCodeSpanTests {
    private func source(_ code: String, language: String, prefix: String? = nil) -> MarkdownCodeSource {
        MarkdownCodeSource(language: language, open: prefix != nil,
                           colouredBytes: (prefix ?? code).utf8.count, length: code.utf8.count)
    }

    private func node(_ root: El<Int>, where matches: (El<Int>) -> Bool) -> El<Int>? {
        if matches(root) { return root }
        for child in root.children {
            if let match = node(child, where: matches) { return match }
        }
        return nil
    }

    @Test func highlightedMatchesKeepFiniteRingGeometryAndForegroundAliases() {
        let active = MarkdownHighlight.active().color(.white).ring(.black, 1.25)
        #expect(active == .current().fg(.white).ring(.black, 1.25))
        #expect(active.currentMatch(false).ring(.black, .infinity) == .match().fg(.white))
        #expect(active.ring(.white, 0) == .current().color(.white))
    }

    @Test func proportionalTabsRemapPaintFindAndCopyByteRanges() {
        var first = RichSpan(0..<1)
        var second = RichSpan(2..<4)
        first.color = .white
        second.color = .black
        let spans = CertifiedSpans([first, second])
        let highlights = [TextHighlight(2..<4, bg: .white, key: "hit")]
        let code = "a\té"
        let mono = MarkdownPreparedCode(code, spans: spans, highlights: highlights, style: TextStyle().mono())
        #expect(mono.text == code)
        #expect(mono.spans.proof.isPaintOnlyAndDisjoint)
        #expect(mono.highlights.first?.byteRange == 2..<4)
        #expect(mono.uncopied.isEmpty)

        let padded = MarkdownPreparedCode(code, spans: spans, highlights: highlights, style: TextStyle())
        #expect(padded.text == "a\t  é")
        #expect(padded.spans.proof == .uncertified)
        #expect(padded.spans.map(\.byteRange) == [0..<1, 4..<6])
        #expect(padded.highlights.first?.byteRange == 4..<6)
        #expect(padded.uncopied == [2..<4])

        let scalar = MarkdownPreparedCode("a\u{301}\tX\n\tY", spans: .init(), highlights: [], style: TextStyle())
        #expect(scalar.text == "a\u{301}\t X\n\t   Y")
        #expect(scalar.uncopied == [4..<5, 8..<11])
    }

    @Test func weightedThemesAndOpenLinesRetainOnlyValidProofs() {
        let theme = SyntaxTheme.neutral(dark: true).withWeight(.heading, 700)
        let syntax = MarkdownCodeSyntax(
            highlighter: .builtin, style: .neutral(dark: true).syntaxTheme(theme), streaming: true
        )
        let rust = "fn add(a: i32, b: i32) -> i32 { a + b }"
        let rustSpans = syntax.certified(rust, source: source(rust, language: "rust"))
        #expect(!rustSpans.isEmpty)
        #expect(rustSpans.proof.isPaintOnlyAndDisjoint)

        let markdown = "# Heading Title\nbody text"
        let heading = syntax.certified(markdown, source: source(markdown, language: "markdown"))
        #expect(heading.contains(where: { $0.weight == 700 }))
        #expect(!heading.proof.isPaintOnly)
        #expect(heading.proof.isSortedDisjoint)

        let prefix = "let first = 1;\n"
        let a = prefix + "let sec"
        let b = prefix + "let second = 2"
        let first = syntax.certified(a, source: source(a, language: "rust", prefix: prefix))
        #expect(!first.isEmpty)
        #expect(first.proof.isPaintOnlyAndDisjoint)
        #expect(syntax.shared(a, source: source(a, language: "rust", prefix: prefix)) == nil)
        resetSpanProofStats()
        let second = syntax.certified(b, source: source(b, language: "rust", prefix: prefix))
        let stats = resetSpanProofStats()
        #expect(stats.converted == 0)
        #expect(first == second)
        #expect(second.allSatisfy { $0.byteRange.upperBound <= prefix.utf8.count })
    }

    @Test func settledFencesRetainSharedSpanStorageAndExplicitSwiftColours() throws {
        let code = "fn shared_borrow() { return 20; }"
        let style = MarkdownStyle.neutral(dark: true)
        let view = Markdown("```rust\n\(code)\n```")
        let first = try #require(node(view.render(style), where: { $0.plainText == code }))
        let second = try #require(node(view.render(style), where: { $0.plainText == code }))
        let a = try #require(first.sharedSpans.asShared)
        let b = try #require(second.sharedSpans.asShared)
        #expect(!a.isEmpty)
        #expect(a.withUnsafeBufferPointer { x in b.withUnsafeBufferPointer { y in x.baseAddress == y.baseAddress } })
        #expect(first.richSpans?.map(\.text).joined() == code)
        #expect(first.richSpans?.allSatisfy { $0.color != nil } == true)

        let withTabs = Markdown("```rust\nfn\tmain() {}\n```")
        let body = try #require(node(withTabs.render(style.codeBlockFont(TextStyle())),
                                    where: { $0.plainText == "fn\t main() {}" }))
        #expect(body.uncopiedRanges == [3..<4])
        #expect(body.sharedSpans.contains { $0.byteRange.lowerBound == 4 })
    }

    @Test func overflowCacheFollowsTheWindowAndRestClearsOnlyItsOwnEntries() {
        let render: (Int, inout Cx<Int>) -> El<Int> = { _, _ in col() }
        let first = Runtime(state: 0, viewport: Vec2(200, 140), view: render)
        let second = Runtime(state: 0, viewport: Vec2(200, 140), view: render)
        first.frame(at: 0)
        second.frame(at: 0)
        func overflows(_ code: String) -> Bool {
            MarkdownCodeOverflowCache.codeOverflowsAt(
                code: code, digest: nil, font: TextStyle(size: 15).mono(),
                textWidth: 80, inset: 0, padX: 0, scale: 1
            )
        }
        first.update(at: 0.1) { _, _ in
            #expect(!overflows("abcd\r\nabcd\r\nabcd\r\nabcd"))
            #expect(overflows("abcdefghijklmnopqrstuvxyz"))
            #expect(MarkdownCodeOverflowCache.entryCount == 2)
        }
        second.update(at: 0.1) { _, _ in
            #expect(MarkdownCodeOverflowCache.entryCount == 0)
            #expect(!overflows("abc"))
        }
        first.rest()
        first.update(at: 0.2) { _, _ in #expect(MarkdownCodeOverflowCache.entryCount == 0) }
        second.update(at: 0.2) { _, _ in #expect(MarkdownCodeOverflowCache.entryCount == 1) }
    }

    @Test(arguments: [false, true], [false, true])
    func diffRowsHonorContrastAndCompositeTranslucentTints(dark: Bool, increased: Bool) throws {
        let base = Kit.neutral(dark: dark)
        let kit = increased ? base.increasedContrast() : base
        let style = MarkdownStyle.fromKit(kit)
        let green = Color(r: 0.1, g: 0.8, b: 0.3, a: 0.25)
        let red = Color(r: 0.95, g: 0.2, b: 0.2, a: 0.25)
        let muted = Color(r: 0.6, g: 0.6, b: 0.6, a: 1)
        let lines = ["@@ -1,2 +1,2 @@", " context line", "-let old_val = 1;", "+let new_val = 2;"]
        let view = Markdown("```diff\n" + lines.joined(separator: "\n") + "\n```")
        for variant in [
            style, style.diffTextTint(0.5), style.diffTextTint(1),
            style.diffText(added: muted, removed: muted).diffHunk(muted),
            style.diffText(added: Color.hex("#76c893")!, removed: Color.hex("#e5989b")!).diffHunk(Color.hex("#8e8e93")!),
            style.diff(added: Color.hex("#22c55e")!.alpha(0.25), removed: Color.hex("#ef4444")!.alpha(0.25)).diffTextTint(0.75),
            style.diff(added: green, removed: red).diffTextTint(0.75)
        ] {
            let root: El<Int> = view.render(variant)
            let card = try #require(node(root, where: { $0.keyId == "b0" }))
            #expect(card.background.a == 1)
            for (index, text) in lines.enumerated() {
                let row = try #require(node(card, where: { $0.keyId == "l\(index)" }))
                let fill = index < 2 ? card.background : row.background
                #expect(fill.a == 1)
                let leaf = try #require(node(row, where: { $0.plainText == text }))
                let color = try #require(leaf.richSpans?.first?.color)
                #expect(color.a == 1)
                #expect(color.contrastRatio(with: fill) >= variant.textFloor)
            }
        }
    }
}

extension MarkdownCodeSpanTests {
    @Test func inferredFenceVocabularyAndExplicitPlainAliasesReachRenderedRuns() throws {
        let code = "pub fn greet(x: u32) { perform Log.info(1) }"
        let markdown = """
            ```text
            let plain = 1
            ```

            ```plain
            MOVE 1 TO X
            ```

            ```blood
            \(code)
            ```
            """
        let style = MarkdownStyle.neutral(dark: true)
        let root: El<Int> = Markdown(markdown).render(style)
        let sample = try #require(node(root, where: { $0.plainText == code }))
        let runs = try #require(sample.richSpans)
        func words(_ kind: Syntax) -> [String] {
            let color = style.syntax.color(for: kind)
            return runs.filter { $0.color == color }.map(\.text)
        }
        #expect(words(.keyword) == ["pub", "fn", "perform"])
        #expect(words(.function) == ["greet", "info"])
        #expect(words(.type) == ["u32", "Log"])
        for text in ["let plain = 1", "MOVE 1 TO X"] {
            let plain = try #require(node(root, where: { $0.plainText == text }))
            #expect(plain.sharedSpans.isEmpty)
            #expect((plain.richSpans ?? []).count <= 1)
        }
    }
}
