import Foundation
import Testing
@testable import Rune
@testable import RuneKit

@Suite("Markdown justification and reveal")
struct MarkdownProseTests {
    private let kit = Kit.neutral(dark: true)
    private let paragraph = "Justification needs the whole paragraph. New words must leave completed lines alone as the reply streams in. Once a blank line closes this paragraph, every line may be fitted together."

    private enum Mode { case ragged, greedy, totalFit }

    private func modes(_ md: Markdown) -> [Mode] {
        let root: El<Void> = md.build(kit)
        var out: [Mode] = []
        func visit(_ node: El<Void>) {
            if node.richSpans != nil {
                if node.textStyle.isTotalFit { out.append(.totalFit) }
                else if node.textStyle.align == .justified && node.isWrapGreedy { out.append(.greedy) }
                else { out.append(.ragged) }
            }
            for child in node.children { visit(child) }
        }
        visit(root)
        return out
    }

    @Test func closedTailsRecognizeMappedBlankLinesQuoteMarkersAndCrLf() {
        func map(_ value: MarkdownBlockMap) -> MarkdownSpanMap? {
            switch value {
            case let .inline(m): return m
            case let .list(l): return l.last?.last.flatMap(map)
            case let .quote(q): return q.last.flatMap(map)
            default: return nil
            }
        }
        let cache = MarkdownDocCache()
        let open = ["Hello world", "Hello world\n", "Hello **", "Hello `code`", "Hello world\n| a",
                    "Hello world\n| a |\n", "- Hello world\n", "> Hello world\n", "> Hello world\n>"]
        let closed = ["Hello world\n\n", "Hello world\r\n\r\n", "Hello world\n  \t \n", "Hello world\n\n   ",
                      "Hello *world*\n\n", "Hello `code`\n\n", "Hello [docs](https://example.com)\n\n",
                      "Hello world\\\n\n", "Hello world\n\n| a", "Hello world\n\n| a |\n", "Hello world\n\n**",
                      "- Hello world\n\n", "- Hello world\n\n  ", "> Hello world\n>\n",
                      "> Hello world\n>   \r\n", "> Hello world\n\n"]
        for source in open + closed {
            let last = cache.streamCached(source).maps.last.flatMap(map)
            let done = Markdown.tailParagraphClosed(source, map: last, quoted: source.first == ">")
            #expect(done == closed.contains(source), "tail \(source.debugDescription)")
        }
        #expect(!Markdown.tailParagraphClosed("é\n\n", map: nil, quoted: false))
        let split = MarkdownSpanMap([.init(src: 0..<1, out: 0..<1)])
        #expect(!Markdown.tailParagraphClosed("é\n\n", map: split, quoted: false))
    }

    @Test func onlyOpenStreamingProseUsesGreedyJustification() {
        let md = Markdown("Settled one two.\n\nLive three four").streaming()
        #expect(modes(md) == [.ragged, .ragged])
        #expect(modes(md.justify()) == [.totalFit, .greedy])
        #expect(modes(md.justify().revealLines(1)) == [.totalFit, .totalFit])
        #expect(modes(md.justify().revealLines(.infinity)) == [.totalFit, .greedy])
        #expect(modes(Markdown("Closed words\n\n").streaming().justify()) == [.totalFit])
        let special = Markdown("# Heading words\n\nBody words\n\nSolo\n\n> Plain quote words\n\n> Quote with `x` code")
        #expect(modes(special.justify()) == [.ragged, .totalFit, .ragged, .totalFit, .ragged])
        #expect(modes(Markdown("- first words\n- last words").streaming().justify()) == [.totalFit, .greedy])
        #expect(modes(Markdown("> stream more").streaming().justify()) == [.greedy])
        #expect(modes(Markdown("> stream more\n>\n").streaming().justify()) == [.totalFit])
    }

    @Test func justifiedAtomsKeepCodePaddingAndLinkLabelsWhole() throws {
        let source = "Some `an example` and a [link with words](https://example.org) together."
        guard case .para(let inline)? = MarkdownParser.parseAST(source).first else {
            Issue.record("Expected a paragraph")
            return
        }
        let atoms = Markdown.justifiedAtoms(inline)
        #expect(atoms.count == 2)
        let bytes = Array(inline.text.utf8)
        #expect(String(decoding: bytes[atoms[0]], as: UTF8.self).contains("an example"))
        #expect(String(decoding: bytes[atoms[1]], as: UTF8.self) == "link with words")
        for run in inline.spans where run.style == .code || run.style == .codePad || run.style == .link {
            #expect(atoms.contains { $0.lowerBound <= run.start && $0.upperBound >= run.end })
        }
        for streaming in [false, true] {
            let rt = Runtime(state: source, viewport: Vec2(185, 600)) { source, _ in
                Markdown(source).streaming(streaming).justify().build(kit).key("md")
            }
            _ = rt.frame(at: 0)
            let el = try #require(rt.flatNodes.first { $0.el.richSpans != nil }?.el)
            #expect(el.textStyle.noWrapRanges.count >= 2)
            for atom in el.textStyle.noWrapRanges where !atom.isEmpty {
                let a = try #require(rt.textLine("b0", byteOffset: atom.lowerBound))
                let b = try #require(rt.textLine("b0", byteOffset: atom.upperBound - 1))
                #expect(a.start == b.start)
            }
        }
    }

    @Test func fractionalLineClippingOnlyWrapsTheLastParagraph() throws {
        func height(_ lines: Float?) throws -> Float {
            let rt = Runtime(state: "Intro.\n\n" + paragraph, viewport: Vec2(215, 800), pixelScale: 3) { source, _ in
                col().w(215).child(Markdown(source).justify().revealLines(lines).build(kit).key("md"))
            }
            _ = rt.frame(at: 0)
            #expect(rt.elements().first { $0.key == "b0" }?.text == "Intro.")
            return try #require(rt.elements().first { $0.key == "md" }?.rect[3])
        }
        let full = try height(nil), one = try height(1), half = try height(1.5), two = try height(2)
        let line = MarkdownStyle.fromKit(kit).body.linePx()
        #expect(abs(two - one - line) < 0.5)
        #expect(one < half && half < two && two < full)
        #expect(try height(100) == full)
        #expect(try height(.nan) == full)
        #expect(try height(-2) == height(0))
    }

    @Test func reflowAfterCloseAndSourceChangesUsesFreshMemoInputs() throws {
        let rt = Runtime(state: (paragraph, true), viewport: Vec2(200, 500)) { state, _ in
            Markdown(state.0).streaming().justify(state.1).build(kit)
        }
        func starts() -> [Int] {
            var result: [Int] = []
            var at = 0
            while let line = rt.textLine("b0", byteOffset: at) {
                result.append(line.start)
                guard let next = line.next, next > at else { break }
                at = next
            }
            return result
        }
        _ = rt.frame(at: 0)
        let before = starts()
        #expect(before.count > 3)
        rt.update(at: 0.1) { s, tx in s.0 += " Another word"; tx.instant() }
        _ = rt.frame(at: 0.1)
        #expect(Array(starts().prefix(before.count)) == before)
        rt.update(at: 0.2) { s, tx in s.0 += "\n\n"; tx.instant() }
        _ = rt.frame(at: 0.2)
        let done = try #require(rt.flatNodes.first { $0.el.richSpans != nil }?.el)
        #expect(done.textStyle.isTotalFit)
        rt.update(at: 0.3) { s, tx in s.1 = false; tx.instant() }
        _ = rt.frame(at: 0.3)
        let ragged = try #require(rt.flatNodes.first { $0.el.richSpans != nil }?.el)
        #expect(!ragged.textStyle.isTotalFit && ragged.textStyle.align != .justified)
    }

    @Test func graphemeAndWordCaretPublicationsAdvanceAcrossWrappedParagraphs() throws {
        for graphemes in [false, true] {
            let cursor = Live(SIMD4<Float>.zero)
            let width: Float = graphemes ? 160 : 200
            let rt = Runtime(state: "", viewport: Vec2(width, 500)) { source, _ in
                let md = Markdown(source).streaming().revealCaretInto(cursor)
                let shown = graphemes ? md.revealGraphemes(0.16) : md.reveal(0.16)
                return col().w(width).h(500).child(shown.build(kit).key("md"))
            }
            _ = rt.frame(at: 0)
            _ = rt.frame(at: 1.0 / 60)
            rt.update(at: 2.0 / 60) { source, _ in
                source = graphemes ? String(repeating: "山河日月", count: 24)
                    : "we can still reach the **station** before the `last` train leaves\n\nuntil we see the lights on the platform"
            }
            _ = rt.frame(at: 2.0 / 60)
            let early = try #require(rt.revealCaret("md"))
            var ys: Set<Int> = []
            for frame in 3...52 {
                _ = rt.frame(at: Double(frame) / 60)
                let caret = try #require(rt.revealCaret("md"))
                #expect(SIMD4<Float>(caret) == cursor.get())
                ys.insert(Int((caret[1] * 10).rounded()))
            }
            let end = try #require(rt.revealCaret("md"))
            #expect(end[1] > early[1])
            #expect(ys.count >= 3)
        }
    }

    @Test func changingCaretObserverDoesNotRepublishToTheOldOutput() {
        let first = Live(SIMD4<Float>.zero), second = Live(SIMD4<Float>.zero)
        let rt = Runtime(state: false, viewport: Vec2(310, 190)) { toggle, _ in
            Markdown("Long enough text").reveal(0).revealCaretInto(toggle ? second : first).build(kit)
        }
        _ = rt.frame(at: 0)
        #expect(first.get() != .zero && second.get() == .zero)
        first.set(.zero)
        rt.update(at: 0.2) { state, tx in state = true; tx.instant() }
        _ = rt.frame(at: 0.2)
        #expect(first.get() == .zero && second.get() != .zero)
        let quiet: El<Void> = Markdown("live").streaming().streamingMotion(false).build(kit)
        #expect(quiet.hasInstantChanges)
    }
}
