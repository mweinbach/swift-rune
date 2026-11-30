import Foundation
import Testing
@testable import Rune
@testable import RuneKit

/// Regression and scaling tests for Markdown linear parsing, link-span merging, block-key
/// resolution, tabbed code highlight shifting, and Mermaid `MarkdownFind` memoisation
/// (`crates/rune-kit/src/markdown/perf_tests.rs`, `find_tests.rs`, `markdown_find.rs`, r522 & r547).
@Suite("Markdown Linear Perf & Mermaid Find Cache (r522 / r547)", .serialized)
@MainActor
struct MarkdownPerfAndFindTests {
    private static func sliceUTF8(_ text: String, _ range: Range<Int>) -> String {
        let bytes = Array(text.utf8)
        let lo = max(0, min(bytes.count, range.lowerBound))
        let hi = max(lo, min(bytes.count, range.upperBound))
        return String(decoding: bytes[lo..<hi], as: UTF8.self)
    }

    private static func utf8Offset(of needle: String, in haystack: String) -> Int? {
        guard let range = haystack.range(of: needle) else { return nil }
        return haystack.utf8.distance(from: haystack.startIndex, to: range.lowerBound)
    }

    private static func mermaidDoc(_ i: Int) -> String {
        var diagram = ""
        diagram.reserveCapacity(240 * 16)
        for k in 0..<240 {
            diagram.append("  N\(k) --> M\(k + i)\n")
        }
        return "```mermaid\nflowchart TD\n\(diagram)```\n\nx\(i)"
    }

    // MARK: - `crates/rune-kit/src/markdown/perf_tests.rs`

    @Test("backward code-pad scan is linear at 100k and preserves nested CJK breaks")
    func backwardCodePadScanIsLinearAt100kAndPreservesNestedCjkBreaks() {
        let n = 100_000
        let src = String(repeating: "**a** ", count: n)
        MarkdownParser.resetBackwardScanSteps()
        let doc = MarkdownParser.parseDocument(src, autolink: true)
        let steps = MarkdownParser.backwardScanSteps()
        #expect(doc.blocks.count == 1)
        #expect(
            steps <= 4 * n,
            "backward span scan must stay O(n): got \(steps) steps for n=\(n) (cap \(4 * n))"
        )

        // Neighbouring cases: plain and outer-formatted inline code before CJK / em-dash extend the
        // closing `.codePad` with `\u{200B}` (`breakClosePad`), while inline code inside a link
        // keeps `linkClosePad`, and a link opened right after `closePad` shifts its start past `\u{200B}`.
        for md in ["`code`漢字", "**`code`**（漢字）", "**`code`**—tail", "*`code`*—tail"] {
            let parsed = MarkdownParser.parseDocument(md, autolink: true)
            guard case let .para(inl) = parsed.blocks.first else {
                Issue.record("expected para for \(md)")
                continue
            }
            let closePads = inl.spans
                .filter { $0.style == .codePad }
                .map { Self.sliceUTF8(inl.text, $0.start..<$0.end) }
            #expect(closePads.count == 2, "\(md): \(closePads)")
            if closePads.count >= 2 {
                #expect(closePads[1] == MarkdownInline.breakClosePad, "\(md) must extend closing CodePad to breakClosePad")
            }
        }

        let plainAscii = MarkdownParser.parseDocument("**`code`** plain", autolink: true)
        if case let .para(inlAscii) = plainAscii.blocks.first {
            let asciiPads = inlAscii.spans
                .filter { $0.style == .codePad }
                .map { Self.sliceUTF8(inlAscii.text, $0.start..<$0.end) }
            #expect(asciiPads.count == 2)
            #expect(asciiPads[1] == MarkdownInline.closePad, "space after code needs no zero-width break")
        } else {
            Issue.record("expected para for plainAscii")
        }

        let inLink = MarkdownParser.parseDocument("[`code`](https://example.com)漢字", autolink: true)
        if case let .para(inlLink) = inLink.blocks.first {
            let linkPads = inlLink.spans
                .filter { $0.style == .codePad }
                .map { Self.sliceUTF8(inlLink.text, $0.start..<$0.end) }
            #expect(linkPads.count == 2)
            #expect(linkPads[1] == MarkdownInline.linkClosePad, "code inside a link keeps linkClosePad")
        } else {
            Issue.record("expected para for inLink")
        }

        let beforeLink = MarkdownParser.parseDocument("*outer **`code`**[漢字](https://example.com)*", autolink: true)
        if case let .para(inlBl) = beforeLink.blocks.first {
            #expect(inlBl.links.count == 1)
            if let link = inlBl.links.first {
                #expect(
                    Self.sliceUTF8(inlBl.text, link.start..<link.end) == "漢字",
                    "link opened after CLOSE starts after \\u{200B}"
                )
            }
        } else {
            Issue.record("expected para for beforeLink")
        }
    }

    @Test("five thousand links in one paragraph merge spans linearly and keep precedence")
    func fiveThousandLinksInOneParagraphMergeSpansLinearlyAndKeepPrecedence() throws {
        let n = 5_000
        var src = ""
        src.reserveCapacity(n * 36)
        for i in 0..<n {
            switch i % 5 {
            case 0:
                src.append("**[link-\(i)](https://example.com/\(i))** ")
            case 1:
                src.append("[**bold-\(i)** *em*](https://example.com/\(i)) ")
            case 2:
                src.append("https://example.com/auto-\(i) ")
            case 3:
                src.append("`path_\(i).rs` ")
            default:
                src.append("[plain-\(i)](https://example.com/\(i)) ")
            }
        }

        let strongInk = Color(r: 0.9, g: 0.7, b: 0.2, a: 1.0)
        let codeLinkInk = Color(r: 0.2, g: 0.8, b: 0.5, a: 1.0)
        let customLinkInk = Color(r: 0.3, g: 0.6, b: 1.0, a: 1.0)
        let style = MarkdownStyle.neutral(dark: true).strongColor(strongInk)

        let md = Markdown(src)
            .codeLink(match: { code in
                code.hasSuffix(".rs") ? "file:\(code)" : nil
            }, color: codeLinkInk)
            .linkStyle { url in
                url.contains("/1")
                    ? MarkdownLinkStyle(color: customLinkInk, underline: true, weight: 500.0)
                    : nil
            }

        let doc = md.document()
        guard case let .para(inl) = doc.blocks.first else {
            Issue.record("expected single paragraph")
            return
        }

        let spans = md.debugTextSpans(for: inl, style: style)
        #expect(spans.count >= n, "expected at least \(n) spans, got \(spans.count)")

        // Verify inner strong inside `[**bold-1** *em*](https://example.com/1)` keeps strong's
        // weight (default > 500) over the link's custom 500 weight, while keeping custom link ink.
        let boldSpan = try #require(spans.first(where: { $0.text == "bold-1" }))
        #expect(boldSpan.color == customLinkInk)
        #expect(boldSpan.weight == style.strongWeight)

        // Verify inline code link receives codeLink ink and monospace styling.
        let codeLinkSpan = try #require(spans.first(where: { $0.text == "path_3.rs" }))
        #expect(codeLinkSpan.color == codeLinkInk)
        #expect(codeLinkSpan.monospace)

        // Plain disjoint links keep strictly non-overlapping byte order and clean disjoint TextSpans.
        var plainLinks = ""
        plainLinks.reserveCapacity(n * 28)
        for i in 0..<n {
            plainLinks.append("[w\(i)](https://example.com/\(i)) ")
        }
        let plainMd = Markdown(plainLinks)
        let plainDoc = plainMd.document()
        guard case let .para(pinl) = plainDoc.blocks.first else {
            Issue.record("expected single plain-links paragraph")
            return
        }
        #expect(pinl.links.count == n)
        let linksSortedDisjoint = zip(pinl.links, pinl.links.dropFirst()).allSatisfy { a, b in
            a.start < a.end && a.end <= b.start
        }
        #expect(linksSortedDisjoint, "disjoint links must remain in sorted non-overlapping byte order")

        let plainStyle = MarkdownStyle.neutral(dark: true)
        let pspans = plainMd.debugTextSpans(for: pinl, style: plainStyle)
        #expect(pspans.map(\.text).joined() == pinl.text)
        let renderedLinkSpans = pspans.filter { $0.color == plainStyle.accent && $0.underline }
        #expect(renderedLinkSpans.count == n)
        #expect(renderedLinkSpans.first?.text == "w0")
        #expect(renderedLinkSpans.last?.text == "w\(n - 1)")
    }

    @Test("block_keys keeps first offset and 5000 adversarial keys resolve linearly")
    func blockKeysFirstOffsetWinsAndFiveThousandAdversarialKeysResolveLinearly() throws {
        // Duplicate source offsets keep the first caller key; forward-colliding `b{i}` keys never
        // get stolen by earlier fallback blocks.
        let src = "Alpha\n\nBeta\n\nGamma\n\nDelta"
        let betaAt = try #require(Self.utf8Offset(of: "Beta", in: src))
        let gammaAt = try #require(Self.utf8Offset(of: "Gamma", in: src))

        let rt = Runtime<Void>(
            state: (),
            viewport: Vec2(320.0, 300.0),
            pixelScale: 1.0,
            systemDark: true
        ) { _, _ in
            col().w(320.0).child(
                Markdown(src)
                    .blockKeys([
                        (0, ""),
                        (betaAt, "b0"),
                        (betaAt, "second-ignored"),
                        (gammaAt, "b0"),
                    ])
                    .render(MarkdownStyle.neutral(dark: true))
                    .key("md")
            )
        }
        _ = rt.frame(at: 0.0)
        let els = rt.elements()
        let mdIdx = try #require(els.firstIndex(where: { !$0.exiting && $0.key == "md" }))
        let topKeys = els
            .filter { !$0.exiting && $0.parentIndex == mdIdx }
            .compactMap(\.key)
        #expect(topKeys == ["b1", "b0", "b2", "b3"])

        // 5,000 blocks where the first half are empty fallbacks and the second half claim `b0..b2499`.
        let count = 5_000
        let keys = (0..<count).map { i in
            i < count / 2 ? "" : "b\(i - count / 2)"
        }
        let resolved = Markdown.renderedKeys(count: count, keys: keys)
        #expect(resolved.count == count)
        #expect(resolved[0] == "b\(count / 2)")
        #expect(resolved[count / 2 - 1] == "b\(count - 1)")
        #expect(resolved[count / 2] == "b0")
        #expect(resolved[count - 1] == "b\(count / 2 - 1)")
    }

    @Test("tabbed non-monospace code shifts highlights without losing keys or styles")
    func tabbedNonMonoCodeShiftsHighlightsWithoutLosingKeysOrStyles() throws {
        let src = "```text\n\talpha\tbeta\n```"
        let aAt = try #require(Self.utf8Offset(of: "alpha", in: src))
        let bAt = try #require(Self.utf8Offset(of: "beta", in: src))
        let ringC = Color(r: 1.0, g: 0.5, b: 0.0, a: 1.0)
        var style = MarkdownStyle.neutral(dark: true)
        style.codeBlock.family = .systemUI

        let rt = Runtime<Void>(
            state: (),
            viewport: Vec2(400.0, 160.0),
            pixelScale: 1.0,
            systemDark: true
        ) { _, _ in
            col().w(400.0).child(
                Markdown(src)
                    .highlights([
                        (ranges: [aAt..<(aAt + 5)], style: MarkdownHighlight.match().key("hl-alpha").ring(ringC, 1.5)),
                        (ranges: [bAt..<(bAt + 4)], style: MarkdownHighlight.match().key("hl-beta").current(true)),
                    ])
                    .render(style)
            )
        }
        _ = rt.frame(at: 0.0)
        let marks = rt.elements()
            .filter { $0.role == .mark }
            .map { ($0.key ?? "", $0.label ?? "") }
        #expect(marks.count == 2)
        if marks.count == 2 {
            #expect(marks[0] == ("hl-alpha", "alpha"))
            #expect(marks[1] == ("hl-beta", "beta"))
        }
    }

    // MARK: - `crates/rune-kit/src/markdown/find_tests.rs` (r547)

    @Test("class name ending in one tilde is searched as source without panicking")
    func classNameEndingInOneTildeIsSearchedAsSourceNotAPanic() {
        let src = "```mermaid\nclassDiagram\n  class A~\n```\n\ntext after"
        let found = MarkdownFind.find(src, "classDiagram", .sensitive)
        #expect(found.count == 1, "the undrawable diagram's source is searched: \(found)")
        #expect(MarkdownFind.find(src, "text after", .sensitive).count == 1)

        // A diagram that does draw is still skipped: its source is not searchable text.
        let drawn = "```mermaid\nclassDiagram\n  class A~T~\n```\n\ntext after"
        #expect(MarkdownFind.find(drawn, "classDiagram", .sensitive).isEmpty)
    }

    @Test("asking again parses each diagram once and the memo stays bounded")
    func askingAgainParsesEachDiagramOnceAndMemoStaysBounded() {
        MarkdownFind.resetMermaidSupportedCache()
        let src = Self.mermaidDoc(0)
        _ = MarkdownFind.find(src, "x0", .sensitive)
        _ = MarkdownFind.find(src, "x0", .sensitive)
        _ = MarkdownFind.find(src, "x0", .sensitive)
        #expect(MarkdownFind.mermaidSupportedParses() == 1, "the same fence is parsed once across searches")

        // Distinct diagrams (a document redrawn each keystroke) stay inside the memo's byte bound.
        for i in 0..<64 {
            _ = MarkdownFind.find(Self.mermaidDoc(i), "x", .sensitive)
            #expect(
                MarkdownFind.mermaidSupportedBytesUsed() <= MarkdownFind.mermaidSupportedBytes,
                "the memo grew past its bound at \(i)"
            )
        }
        #expect(MarkdownFind.mermaidSupportedBytesUsed() > 0, "the memo kept nothing")

        // The newest diagram is still remembered: asking again parses nothing.
        let newest = Self.mermaidDoc(63)
        let parsed = MarkdownFind.mermaidSupportedParses()
        _ = MarkdownFind.find(newest, "x63", .sensitive)
        #expect(MarkdownFind.mermaidSupportedParses() == parsed, "the diagram asked about last is still held")
    }

    @Test("memo stays bounded after runtime commit and releases on rest")
    func memoStaysBoundedAfterRuntimeCommitAndReleasesOnRest() {
        MarkdownFind.resetMermaidSupportedCache()
        let rt = Runtime<Void>(
            state: (),
            viewport: Vec2(10.0, 10.0),
            pixelScale: 1.0,
            systemDark: true
        ) { _, _ in el() }
        _ = rt.frame(at: 0.0)
        #expect(Rune.commitGeneration() > 0, "Runtime.frame advances commitGeneration")

        for i in 0..<64 {
            _ = MarkdownFind.find(Self.mermaidDoc(i), "x", .sensitive)
            #expect(
                MarkdownFind.mermaidSupportedBytesUsed() <= MarkdownFind.mermaidSupportedBytes,
                "the memo grew past its bound at \(i) (\(MarkdownFind.mermaidSupportedBytesUsed()) > \(MarkdownFind.mermaidSupportedBytes))"
            )
        }
        #expect(MarkdownFind.mermaidSupportedBytesUsed() > 0, "the memo kept nothing")

        let newest = Self.mermaidDoc(63)
        let parsed = MarkdownFind.mermaidSupportedParses()
        _ = MarkdownFind.find(newest, "x63", .sensitive)
        #expect(MarkdownFind.mermaidSupportedParses() == parsed, "newest diagram stays cached after commit")

        rt.rest()
        #expect(MarkdownFind.mermaidSupportedBytesUsed() == 0, "Runtime.rest() drops supportedBytes to 0")
        rt.rest()
        #expect(MarkdownFind.mermaidSupportedBytesUsed() == 0, "repeated Runtime.rest() stays at 0")

        _ = MarkdownFind.find(newest, "x63", .sensitive)
        #expect(MarkdownFind.mermaidSupportedParses() == parsed + 1, "diagram reparses once after rest cleared the memo")
        #expect(MarkdownFind.mermaidSupportedBytesUsed() > 0)
        rt.rest()
        #expect(MarkdownFind.mermaidSupportedBytesUsed() == 0)
    }

    @Test("strict LRU keeps touched entry and oversized diagram skips memo")
    func strictLruKeepsTouchedEntryAndOversizedDiagramSkipsMemo() {
        MarkdownFind.resetMermaidSupportedCache()
        let rt = Runtime<Void>(
            state: (),
            viewport: Vec2(10.0, 10.0),
            pixelScale: 1.0,
            systemDark: true
        ) { _, _ in el() }
        _ = rt.frame(at: 0.0)

        for i in 0..<17 {
            _ = MarkdownFind.find(Self.mermaidDoc(i), "x", .sensitive)
        }
        let parsedAfter17 = MarkdownFind.mermaidSupportedParses()
        #expect(parsedAfter17 == 17)
        #expect(MarkdownFind.mermaidSupportedBytesUsed() <= MarkdownFind.mermaidSupportedBytes)

        // Touch doc(0) so doc(1) becomes the least-recently-used entry.
        _ = MarkdownFind.find(Self.mermaidDoc(0), "x0", .sensitive)
        #expect(MarkdownFind.mermaidSupportedParses() == parsedAfter17, "doc(0) still cached before overflow")

        // Push past 64 KiB so the oldest untouched entry (doc(1)) is evicted while doc(0) stays.
        _ = MarkdownFind.find(Self.mermaidDoc(17), "x", .sensitive)
        _ = MarkdownFind.find(Self.mermaidDoc(18), "x", .sensitive)
        #expect(MarkdownFind.mermaidSupportedBytesUsed() <= MarkdownFind.mermaidSupportedBytes)

        let beforeRecheck = MarkdownFind.mermaidSupportedParses()
        _ = MarkdownFind.find(Self.mermaidDoc(0), "x0", .sensitive)
        #expect(MarkdownFind.mermaidSupportedParses() == beforeRecheck, "recently touched doc(0) survived LRU eviction")
        _ = MarkdownFind.find(Self.mermaidDoc(1), "x1", .sensitive)
        #expect(MarkdownFind.mermaidSupportedParses() == beforeRecheck + 1, "oldest untouched doc(1) was evicted")

        // A single diagram exceeding SUPPORTED_BYTES is never stored and does not flush resident entries.
        let bytesBeforeHuge = MarkdownFind.mermaidSupportedBytesUsed()
        #expect(bytesBeforeHuge > 0 && bytesBeforeHuge <= MarkdownFind.mermaidSupportedBytes)
        var hugeBody = ""
        hugeBody.reserveCapacity(5000 * 16)
        for k in 0..<5000 {
            hugeBody.append("  N\(k) --> M\(k + 1)\n")
        }
        #expect(hugeBody.utf8.count + 64 > MarkdownFind.mermaidSupportedBytes)
        let hugeDoc = "```mermaid\nflowchart TD\n\(hugeBody)```\n\nxhuge"
        #expect(MarkdownFind.find(hugeDoc, "xhuge", .sensitive).count == 1)
        #expect(MarkdownFind.mermaidSupportedBytesUsed() == bytesBeforeHuge, "oversized diagram skipped memo without evicting resident entries")

        let beforeZero = MarkdownFind.mermaidSupportedParses()
        _ = MarkdownFind.find(Self.mermaidDoc(0), "x0", .sensitive)
        #expect(MarkdownFind.mermaidSupportedParses() == beforeZero, "resident doc(0) remained cached after oversized diagram")
        rt.rest()
    }

    // MARK: - `crates/rune-kit/tests/markdown/markdown_find.rs` (r522)

    @Test("highlighting fragmented match scales linearly at 35k and 100k tokens")
    func highlightingFragmentedMatchIsLinear() {
        // 35k and 100k bold tokens -> up to 199,999 source ranges in a single match (past UInt16.max,
        // so range indices can't be 16-bit) and 200,000 SpanMap entries.
        for n in [35_000, 100_000] {
            let src = String(repeating: "**a** ", count: n)
            let q = String(repeating: "a ", count: n).trimmingCharacters(in: .whitespaces)
            let hits = MarkdownFind.find(src, q, .sensitive)
            #expect(hits.count == 1)
            #expect(hits[0].count == 2 * n - 1)
            let _: El<Void> = Markdown(src)
                .highlights(hits.map { (ranges: $0, style: .match()) })
                .render(MarkdownStyle.neutral(dark: true))
        }

        // Also verify end-to-end mark merging in Runtime.
        let smallN = 500
        let smallSrc = String(repeating: "**a** ", count: smallN)
        let expected = String(repeating: "a ", count: smallN).trimmingCharacters(in: .whitespaces)
        let smallHits = MarkdownFind.find(smallSrc, expected, .sensitive)
        let rt = Runtime<Void>(
            state: (),
            viewport: Vec2(600.0, 200.0),
            pixelScale: 1.0,
            systemDark: true
        ) { _, _ in
            col().w(600.0).child(
                Markdown(smallSrc)
                    .highlights(smallHits.map { (ranges: $0, style: .match()) })
                    .build(Kit.neutral(dark: true))
            )
        }
        _ = rt.frame(at: 0.0)
        let marks = rt.elements().filter { $0.role == .mark }
        #expect(marks.count == 1)
        #expect(marks.first?.label == expected)
    }
}
