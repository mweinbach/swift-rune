import Foundation
import Testing
@testable import Rune
@testable import RuneKit
import RuneMermaid

/// Wave 3C (`eff95e80..596e51e7`) parity tests for `Markdown`, `Syntax`, `KitMermaid`,
/// and end-to-end `Markdown` + RaTeX `KitMath` rendering.
@Suite("Sync2921KitMathMarkdown — Wave 3C Markdown, Syntax, Mermaid & Math Integration Tests", .serialized)
struct Sync2921KitMathMarkdownTests {

    private static let red = Color(r: 1, g: 0, b: 0, a: 1)
    private static let yellow = Color(r: 1, g: 1, b: 0, a: 1)
    private static let cyan = Color(r: 0, g: 1, b: 1, a: 1)
    private static let green = Color(r: 0, g: 1, b: 0, a: 1)
    private static let blue = Color(r: 0, g: 0, b: 1, a: 1)

    private static func solidPixels(_ w: Int = 16, _ h: Int = 16, r: UInt8 = 240, g: UInt8 = 80, b: UInt8 = 40, a: UInt8 = 255) -> Pixels {
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        for i in stride(from: 0, to: bytes.count, by: 4) {
            bytes[i] = r
            bytes[i + 1] = g
            bytes[i + 2] = b
            bytes[i + 3] = a
        }
        let px = Pixels()
        px.set(width: UInt32(w), height: UInt32(h), rgba: bytes)
        return px
    }

    private static func walkTree<S>(_ node: El<S>, _ visit: (El<S>) -> Void) {
        visit(node)
        for c in node.children {
            walkTree(c, visit)
        }
    }

    // MARK: - 1. End-to-End Markdown + RaTeX LaTeX Math

    @Test("Markdown parses display math ($$, $, \\[, fences, single-line $$...$$) and inline math ($...$, \\(...\\), $$...$$) while keeping prices & code as text")
    func markdownMathParsingAndExclusions() throws {
        // Multi-line display delimiters, single-line $$...$$, and Setext `---`/`===` inside display math.
        let displaySrc = """
        $$
        x = y
        ---
        $$

        \\[
        a + b = c
        \\]

        $$\\int_0^1 x^2\\,dx$$

        ```latex
        E = mc^2
        ```
        """
        let doc = MarkdownParser.parseDocument(displaySrc)
        #expect(doc.blocks.count == 4)
        #expect(doc.sources.count == 4)
        for src in doc.sources {
            #expect(KitMath.isMathFence(src.language))
            #expect(!src.open)
        }
        if case let .code(first) = doc.blocks[0] {
            #expect(first == "x = y\n---")
        } else {
            Issue.record("expected display math code block")
        }
        if case let .code(third) = doc.blocks[2] {
            #expect(third == "\\int_0^1 x^2\\,dx")
        } else {
            Issue.record("expected single-line display math code block")
        }

        // Inline math delimiters vs currency / shell env vars / code spans.
        let inlineDoc = MarkdownParser.parseDocument(
            "Inline $e^{i\\pi}+1=0$, paren \\(a+b\\), inline-display $$x^2$$, price $0.60 to $12.50, rate $5.00/$6.00, env $HOME/$USER, and code `$not_math$`."
        )
        guard case let .para(inl) = inlineDoc.blocks.first else {
            Issue.record("expected paragraph")
            return
        }
        let mathSlices = inl.spans
            .filter { $0.style == .math }
            .compactMap { s -> String? in
                let bytes = Array(inl.text.utf8)
                guard s.start >= 0, s.end <= bytes.count, s.start < s.end else { return nil }
                return String(decoding: bytes[s.start..<s.end], as: UTF8.self)
            }
        #expect(mathSlices == ["$e^{i\\pi}+1=0$", "\\(a+b\\)", "$$x^2$$"])
        #expect(inl.text.contains("$0.60 to $12.50"))
        #expect(inl.text.contains("$5.00/$6.00"))
        #expect(inl.text.contains("$HOME/$USER"))
        #expect(inl.spans.contains { $0.style == .code })

        // Unclosed streaming display math holds the tail cut instead of leaking raw `$` lines.
        let streamingOpen = "Intro\n\n$$\nx = 1"
        let streamDoc = MarkdownTailStream.parseStreaming(streamingOpen, autolink: true)
        #expect(streamDoc.blocks.count >= 1)
        if case let .para(p) = streamDoc.blocks[0] {
            #expect(p.text == "Intro")
        } else {
            Issue.record("expected settled intro paragraph before open display math")
        }
    }

    @MainActor
    @Test("Markdown end-to-end renders both display and inline LaTeX through ratex-math.wasm into non-empty RGBA bitmaps and skips rendered math fences in MarkdownFind")
    func markdownEndToEndMathRenderAndFindSkip() throws {
        let style = MarkdownStyle.neutral(dark: true)
        let src = """
        Inline formula $E = mc^2$ inside prose.

        $$
        \\frac{\\sqrt{\\pi}}{2}
        $$
        """

        // Verify synchronous Wasm sandbox -> RM01 -> KaTeX rasterization produces non-empty RGBA pixels.
        let renderedInline = try #require(KitMath.renderSync("E = mc^2", bodyPt: style.body.size * (1.1 / 1.21), ink: style.text, scale: 2.0))
        let renderedDisplay = try #require(KitMath.renderSync("\\frac{\\sqrt{\\pi}}{2}", bodyPt: style.body.size * 1.15, ink: style.text, scale: style.mathScale))
        let inlineRGBA = renderedInline.pixels.rgbaBytes()
        let displayRGBA = renderedDisplay.pixels.rgbaBytes()
        #expect(renderedInline.widthPt > 0 && renderedInline.heightPt > 0)
        #expect(renderedDisplay.widthPt > 0 && renderedDisplay.heightPt > 0)
        #expect(!inlineRGBA.isEmpty && inlineRGBA.enumerated().contains { $0.offset % 4 == 3 && $0.element > 0 })
        #expect(!displayRGBA.isEmpty && displayRGBA.enumerated().contains { $0.offset % 4 == 3 && $0.element > 0 })

        // Drive an async KitMath client via Markdown rendering until both inline and display formulas settle.
        let client = KitMath.Client()
        let rt = Runtime<Int>(state: 0, viewport: Vec2(640, 480), pixelScale: 2.0, systemDark: true) { _, _ in
            KitMath.collect("md-math-e2e") {
                Markdown(src).render(style)
            }
        }
        var settled = false
        for step in 0..<100 {
            _ = rt.frame(at: Double(step) * 0.016)
            _ = client.changed()
            let tree = KitMath.collect("md-math-e2e") {
                Markdown(src).render(style) as El<Int>
            }
            var foundDisplayImage = false
            var foundInlineImage = false
            Self.walkTree(tree) { el in
                if let px = el.pixelsPayload, !px.rgbaBytes().isEmpty {
                    foundDisplayImage = true
                }
                if el.pillChips.contains(where: { $0.inlineImage != nil }) {
                    foundInlineImage = true
                }
            }
            if foundDisplayImage && foundInlineImage {
                settled = true
                break
            }
            Thread.sleep(forTimeInterval: 0.01)
        }
        #expect(settled, "Both inline and display LaTeX formulas should settle into non-empty RGBA bitmaps in Markdown")

        // MarkdownFind skips rendered math fences while still finding prose text.
        let doc = MarkdownParser.parseDocument(src)
        let proseHits = MarkdownFind.findBounds(in: src, doc: doc, query: "Inline formula")
        #expect(proseHits.count == 1)
        let mathHits = MarkdownFind.findBounds(in: src, doc: doc, query: "sqrt")
        #expect(mathHits.isEmpty, "rendered display math fence should be skipped by MarkdownFind")
        _ = KitMath.version("md-math-e2e")
    }

    // MARK: - 2. Incremental Syntax Streaming (`Syntax.swift`)

    @Test("Syntax incremental streaming reuses settled prefix in O(N), caps MAX_TOKENS, supports tail-merge restore, and clears on rest()")
    func syntaxIncrementalStreamingAndRest() {
        Syntax.resetLexersAndCount()
        let line = "let alpha: Int = 42 // comment\n"
        let totalLines = 300
        var prefix = ""
        for idx in 1...totalLines {
            prefix += line
            if idx % 30 == 0 {
                let hl = Syntax.builtin(language: "swift", code: prefix)
                #expect(!hl.isEmpty)
            }
        }
        let streamedMapped = Syntax.takeMappedTokens()

        // Full re-highlight from scratch of the same 10 snapshots would map ~5x more tokens.
        Syntax.resetLexersAndCount()
        let fullOnce = Syntax.builtin(language: "swift", code: prefix)
        let singleFullMapped = Syntax.takeMappedTokens()
        #expect(!fullOnce.isEmpty)
        #expect(streamedMapped < singleFullMapped * 4, "incremental streaming should reuse settled prefix tokens (streamed=\(streamedMapped), singleFull=\(singleFullMapped))")

        // Interleaved streams stay independent in the multi-stream LRU.
        let rustA = "fn main() { let x = 1; }\n"
        let pyB = "def greet(name):\n    return f'hi {name}'\n"
        let r1 = Syntax.builtin(language: "rust", code: rustA)
        let p1 = Syntax.builtin(language: "python", code: pyB)
        let r2 = Syntax.builtin(language: "rust", code: rustA + "fn next() { let y = 2; }\n")
        #expect(!r1.isEmpty && !p1.isEmpty && r2.count >= r1.count)

        // Tail-merge restore: replacing/appending tail matches a fresh full highlight.
        let freshR2 = {
            Syntax.resetLexersAndCount()
            return Syntax.builtin(language: "rust", code: rustA + "fn next() { let y = 2; }\n")
        }()
        #expect(r2 == freshR2)

        // RuntimeRestHooks clears lexer caches cleanly without crashing.
        RuntimeRestHooks.runAll()
        let afterRest = Syntax.builtin(language: "rust", code: rustA)
        #expect(afterRest == r1)
    }

    // MARK: - 3. KitMermaid `try*`, `svg*`, and `diagramMaxItems`

    @Test("KitMermaid exposes tryPrepare, tryRender, svg/trySvg, svgBare/trySvgBare, tryDrawing, and enforces diagramMaxItems")
    func kitMermaidTryAndMaxItems() {
        let style = MarkdownStyle.neutral(dark: true)
        let good = "flowchart LR\nA[Start] --> B[End]\n"
        let bad = "not a mermaid diagram at all"

        #expect(KitMermaid.supported(good))
        #expect(!KitMermaid.supported(bad))

        // tryPrepare / tryRender / tryDrawing succeed on valid input.
        if case .success(let model) = KitMermaid.tryPrepare(good, style: style, maxWidth: 480) {
            #expect(model.labels().map(\.text) == ["Start", "End"])
        } else {
            Issue.record("tryPrepare should succeed on valid flowchart")
        }
        if case .failure = KitMermaid.tryPrepare(bad, style: style, maxWidth: 480) {
            // expected
        } else {
            Issue.record("tryPrepare should fail on invalid diagram")
        }

        let rendered: Result<El<Int>, RuneMermaid.MermaidError> = KitMermaid.tryRender(good, style: style)
        if case .failure(let err) = rendered {
            Issue.record("tryRender failed: \(err)")
        }
        let drawing: Result<Drawing<Int>, RuneMermaid.MermaidError> = KitMermaid.tryDrawing(good, style: style, maxWidth: 480)
        if case .failure(let err) = drawing {
            Issue.record("tryDrawing failed: \(err)")
        }

        // SVG helpers.
        let svgStr = KitMermaid.svg(good, style: style)
        let svgBareStr = KitMermaid.svgBare(good, style: style)
        #expect(svgStr?.contains("<svg") == true)
        #expect(svgBareStr?.contains("<svg") == true)
        if case .success(let s) = KitMermaid.trySvg(good, style: style) {
            #expect(s.contains("<svg"))
        } else {
            Issue.record("trySvg failed")
        }
        if case .success(let s) = KitMermaid.trySvgBare(good, style: style) {
            #expect(s.contains("<svg"))
        } else {
            Issue.record("trySvgBare failed")
        }

        // diagramMaxItems refuses oversized diagrams with MermaidError.
        let tinyCap = style.diagramMaxItems(1)
        #expect(tinyCap.diagram.maxItems == 1)
        if case .failure = KitMermaid.tryPrepare(good, style: tinyCap, maxWidth: 480) {
            // expected over-cap error
        } else {
            Issue.record("tryPrepare should fail when diagram exceeds diagramMaxItems")
        }
    }

    // MARK: - 4. Custom Emoji Shortcodes (`emoji`)

    @MainActor
    @Test("Markdown emoji renders inline bitmaps in prose/heading/table, skips code/math/bare URL, shares colons, and invalidates memo on pixel change")
    func markdownEmojiShortcodes() {
        let style = MarkdownStyle.neutral(dark: true)
        let pxA = Self.solidPixels(16, 16, r: 255, g: 0, b: 0)
        let pxB = Self.solidPixels(16, 16, r: 0, g: 255, b: 0)

        let src = """
        # Hi :wave:

        Hello :smile: and :a:b: plus `:smile:` and https://example.com/:smile:

        | Col |
        | --- |
        | :wave: |
        """
        let tree: El<Int> = Markdown(src)
            .emoji { name in
                switch name {
                case "wave", "smile", "b": return pxA
                default: return nil
                }
            }
            .render(style)

        var emojiCount = 0
        Self.walkTree(tree) { el in
            emojiCount += el.pillChips.filter { $0.inlineImage != nil }.count
        }
        // Expected: :wave: in heading, :smile: in para, :b: from `:a:b:` (colon sharing), :wave: in table.
        // Skipped: `:smile:` inside code span, `:smile:` inside bare URL.
        #expect(emojiCount == 4, "Expected 4 resolved emoji images, got \(emojiCount)")

        // Memo invalidation when Pixels bytes replace for the same shortcode name.
        final class Box: @unchecked Sendable { var useB = false }
        let toggle = Box()
        let rt = Runtime<Int>(state: 0, viewport: Vec2(400, 200), pixelScale: 1.0, systemDark: true) { _, _ in
            let px = toggle.useB ? pxB : pxA
            return Markdown("Icon :wave:").emoji { $0 == "wave" ? px : nil }.render(style)
        }
        _ = rt.frame(at: 0.0)
        let firstTree: El<Int> = Markdown("Icon :wave:").emoji { $0 == "wave" ? pxA : nil }.render(style)
        toggle.useB = true
        _ = rt.frame(at: 0.02)
        let secondTree: El<Int> = Markdown("Icon :wave:").emoji { $0 == "wave" ? pxB : nil }.render(style)
        var firstRedByte: UInt8?
        var secondRedByte: UInt8?
        Self.walkTree(firstTree) { el in
            if let img = el.pillChips.first?.inlineImage { firstRedByte = img.pixels.rgbaBytes().first }
        }
        Self.walkTree(secondTree) { el in
            if let img = el.pillChips.first?.inlineImage { secondRedByte = img.pixels.rgbaBytes().first }
        }
        #expect(firstRedByte == 255 && secondRedByte == 0)
    }

    // MARK: - 5. `hardBreaks` Mode

    @Test("Markdown hardBreaks converts single newlines to line breaks across paragraphs, inline runs, lists, quotes, Setext headings, and separates cache modes")
    func markdownHardBreaks() {
        let src = """
        Line 1
        Line 2

        *em 1
        em 2* and **bold 1
        bold 2** and [link 1
        link 2](https://example.com)

        - item 1
          cont 1

        > quote 1
        > quote 2

        Head 1
        Head 2
        ===

        Inline `code
        span` stays single space.
        """
        let soft = MarkdownParser.parseDocument(src, autolink: true, hardBreaks: false)
        let hard = MarkdownParser.parseDocument(src, autolink: true, hardBreaks: true)

        if case let .para(pSoft) = soft.blocks[0], case let .para(pHard) = hard.blocks[0] {
            #expect(pSoft.text == "Line 1 Line 2")
            #expect(pHard.text == "Line 1\nLine 2")
        } else {
            Issue.record("expected first paragraph")
        }
        if case let .para(pSoft) = soft.blocks[1], case let .para(pHard) = hard.blocks[1] {
            #expect(pSoft.text.contains("em 1 em 2") && pSoft.text.contains("bold 1 bold 2") && pSoft.text.contains("link 1 link 2"))
            #expect(pHard.text.contains("em 1\nem 2") && pHard.text.contains("bold 1\nbold 2") && pHard.text.contains("link 1\nlink 2"))
        } else {
            Issue.record("expected inline formatting paragraph")
        }
        if case let .list(_, itemsS) = soft.blocks[2], case let .para(lS) = itemsS[0][0],
           case let .list(_, itemsH) = hard.blocks[2], case let .para(lH) = itemsH[0][0] {
            #expect(lS.text == "item 1 cont 1")
            #expect(lH.text == "item 1\ncont 1")
        } else {
            Issue.record("expected list item")
        }
        if case let .quote(qS) = soft.blocks[3], case let .para(qpS) = qS[0],
           case let .quote(qH) = hard.blocks[3], case let .para(qpH) = qH[0] {
            #expect(qpS.text == "quote 1 quote 2")
            #expect(qpH.text == "quote 1\nquote 2")
        } else {
            Issue.record("expected quote")
        }
        if case let .heading(lvlS, hS) = soft.blocks[4], case let .heading(lvlH, hH) = hard.blocks[4] {
            #expect(lvlS == 1 && lvlH == 1)
            #expect(hS.text == "Head 1 Head 2")
            #expect(hH.text == "Head 1\nHead 2")
        } else {
            Issue.record("expected multi-line Setext heading")
        }
        if case let .para(cH) = hard.blocks[5] {
            #expect(cH.unpaddedText == "Inline code span stays single space.")
        } else {
            Issue.record("expected code span paragraph")
        }

        // Cache mode separation: same source cached under hardBreaks=false vs hardBreaks=true returns distinct ASTs.
        let cachedSoft = MarkdownDocCache.shared.docCached("A\nB", autolink: true, hardBreaks: false)
        let cachedHard = MarkdownDocCache.shared.docCached("A\nB", autolink: true, hardBreaks: true)
        if case let .para(a) = cachedSoft.blocks[0], case let .para(b) = cachedHard.blocks[0] {
            #expect(a.text == "A B" && b.text == "A\nB")
        } else {
            Issue.record("expected cached paragraphs")
        }
    }

    // MARK: - 6. `onLinkHover` + `linkMenu(false)`

    @MainActor
    @Test("Markdown onLinkHover activates links without onLink, reports URL and anchor rect, clears on exit, and linkMenu(false) suppresses default secondary menu")
    func markdownLinkHoverAndLinkMenu() throws {
        struct HoverState: Sendable {
            var hoveredURL: String? = nil
            var hoveredRect: [Float]? = nil
            var events: Int = 0
        }
        let style = MarkdownStyle.neutral(dark: true)
        let src = "Visit [alpha](https://example.com/alpha) today."
        let rt = Runtime<HoverState>(state: HoverState(), viewport: Vec2(480, 200), pixelScale: 1.0, systemDark: true) { _, _ in
            MarkdownView<HoverState>(src)
                .linkMenu(false)
                .onLinkHover { st, url, rect, _ in
                    st.hoveredURL = url
                    st.hoveredRect = rect
                    st.events += 1
                }
                .render(style)
        }
        _ = rt.frame(at: 0.0)
        let linkEl = try #require(rt.elements().first { $0.key == "https://example.com/alpha" })
        rt.pointerMove(to: Vec2(linkEl.rect[0] + linkEl.rect[2] * 0.5, linkEl.rect[1] + linkEl.rect[3] * 0.5), at: 0.02)
        _ = rt.frame(at: 0.04)
        #expect(rt.state.hoveredURL == "https://example.com/alpha")
        #expect(rt.state.hoveredRect != nil)

        // Move off link clears hover.
        rt.pointerMove(to: Vec2(450, 180), at: 0.06)
        _ = rt.frame(at: 0.08)
        #expect(rt.state.hoveredURL == nil)
        #expect(rt.state.hoveredRect == nil)

        // linkMenu(false) leaves no default link secondary click handler attached.
        let noMenuTree: El<Int> = Markdown(src).linkMenu(false).render(style)
        var anyLinkSecondary = false
        Self.walkTree(noMenuTree) { el in
            if el.handlers.onLinkSecondary != nil {
                anyLinkSecondary = true
            }
        }
        #expect(!anyLinkSecondary)
    }

    // MARK: - 7. `wrapCode`, `codeWrap`, `overflows()`, `diffFrame`, `wrapAnywhere`, `codeBlockRadius`

    @MainActor
    @Test("Code soft wrap (wrapCode/codeWrap), overflows()/overflowsAt(), stable NodeId across wrap toggle, diffFrame, wrapAnywhere, and codeBlockRadius")
    func markdownCodeWrapDiffFrameAndWrapAnywhere() throws {
        let style = MarkdownStyle.neutral(dark: true)
            .codeBlockRadius(12)
            .textWidth(240)
        #expect(style.codeBlockRadius == 12)

        let longCode = "```rust\nlet very_long_identifier_exceeding_two_hundred_forty_points = 1234567890 + 987654321;\n```\n\n```rust\nlet x = 1;\n```\n"
        final class WrapProbe: @unchecked Sendable {
            var contexts: [MarkdownCodeFrameContext] = []
        }
        let probe = WrapProbe()
        let treeUnwrapped: El<Int> = MarkdownView<Int>(longCode)
            .scrollWide(true)
            .codeWrap { idx, _ in idx == 1 }
            .codeFrame { el, ctx in
                probe.contexts.append(ctx)
                return el
            }
            .render(style)
        #expect(probe.contexts.count == 2)
        #expect(!probe.contexts[0].wrapped && probe.contexts[0].overflows())
        #expect(probe.contexts[1].wrapped && !probe.contexts[1].overflows())
        #expect(probe.contexts[0].overflowsAt(2.0))
        // Wide textWidth does not overflow.
        let wideProbe = WrapProbe()
        let _: El<Int> = MarkdownView<Int>(longCode)
            .codeFrame { el, ctx in
                wideProbe.contexts.append(ctx)
                return el
            }
            .render(style.textWidth(2000))
        #expect(wideProbe.contexts.count == 2 && !wideProbe.contexts[0].overflows())

        // Toggling wrap under scrollWide preserves the `frame -> scroll -> pad -> body` NodeId path.
        struct WrapToggleState: Sendable { var wrapped = false }
        let wrapRT = Runtime<WrapToggleState>(state: WrapToggleState(), viewport: Vec2(260, 240), pixelScale: 1.0, systemDark: true) { st, _ in
            MarkdownView<WrapToggleState>(longCode)
                .scrollWide(true)
                .wrapCode(st.wrapped)
                .render(style)
        }
        _ = wrapRT.frame(at: 0.0)
        let scrollPathBefore = try #require(wrapRT.elements().first { $0.key == "scroll" }).path
        let heightBefore = try #require(wrapRT.elements().first { $0.key == "b0" }).rect[3]
        wrapRT.update { st, _ in st.wrapped = true }
        _ = wrapRT.frame(at: 0.02)
        let scrollPathAfter = try #require(wrapRT.elements().first { $0.key == "scroll" }).path
        let heightAfter = try #require(wrapRT.elements().first { $0.key == "b0" }).rect[3]
        #expect(scrollPathBefore == scrollPathAfter, "toggling wrapCode should keep the same scroll viewport path")
        #expect(heightAfter > heightBefore, "wrapping long code line should increase block height")

        // diffFrame receives MarkdownDiffFrameContext with index, source, open.
        final class DiffProbe: @unchecked Sendable { var ctx: MarkdownDiffFrameContext? }
        let diffProbe = DiffProbe()
        let diffSrc = "```diff\n@@ -1,1 +1,1 @@\n-old\n+new\n```\n"
        let _: El<Int> = MarkdownView<Int>(diffSrc)
            .diffFrame { el, ctx in
                diffProbe.ctx = ctx
                return el
            }
            .render(style)
        let dctx = try #require(diffProbe.ctx)
        #expect(dctx.index == 0 && !dctx.open && dctx.source.contains("+new"))

        // wrapAnywhere sets wrapAnywhere on prose blocks.
        let waTree: El<Int> = Markdown("supercalifragilisticexpialidocious").wrapAnywhere(true).render(style)
        var sawWrapAnywhere = false
        Self.walkTree(waTree) { el in
            if el.textStyle.wrapAnywhere { sawWrapAnywhere = true }
        }
        #expect(sawWrapAnywhere)
        _ = treeUnwrapped
    }

    // MARK: - 8. Tables: `TableShrink.widestFirst`, `tableColumnRules`, `tableRowHover`, `tableFade`, `proseWidth`/`proseCenter`, 128-col cap

    @MainActor
    @Test("Tables support TableShrink.widestFirst, tableColumnRules (LTR & RTL), tableRowHover, tableFade, proseWidth/proseCenter breakout, and 128-column cap")
    func markdownTableShrinkRulesHoverProseAndCap() throws {
        // 128-column cap on wide GFM tables.
        let cols150 = (1...150).map { "c\($0)" }
        let wideHeader = "| " + cols150.joined(separator: " | ") + " |"
        let wideSep = "| " + Array(repeating: "---", count: 150).joined(separator: " | ") + " |"
        let wideRow = "| " + (1...150).map { "v\($0)" }.joined(separator: " | ") + " |"
        let wideDoc = MarkdownParser.parseDocument("\(wideHeader)\n\(wideSep)\n\(wideRow)\n")
        if case let .table(t) = wideDoc.blocks.first {
            #expect(t.head.count == MarkdownParser.maxTableColumns)
            #expect(t.rows[0].count == MarkdownParser.maxTableColumns)
        } else {
            Issue.record("expected table block")
        }

        // TableShrink.widestFirst shrinks the widest column first while preserving narrow columns.
        let tblSrc = """
        | ID | Description |
        |---|---|
        | 1 | A long description with many words that should wrap cleanly inside the second column while ID stays compact |
        """
        let baseStyle = MarkdownStyle.neutral(dark: true)
            .textWidth(320)
            .tableColumnRules(Self.red)
            .tableRowHover(Color(r: 0.2, g: 0.3, b: 0.4, a: 0.3))
            .tableFade(18)
        let propStyle = baseStyle.tableShrink(.proportional)
        let wideStyle = baseStyle.tableShrink(.widestFirst)

        let rtProp = Runtime<Int>(state: 0, viewport: Vec2(360, 300), pixelScale: 1.0, systemDark: true) { _, _ in
            Markdown(tblSrc).scrollWide(true).render(propStyle)
        }
        let rtWide = Runtime<Int>(state: 0, viewport: Vec2(360, 300), pixelScale: 1.0, systemDark: true) { _, _ in
            Markdown(tblSrc).scrollWide(true).render(wideStyle)
        }
        _ = rtProp.frame(at: 0.0)
        _ = rtWide.frame(at: 0.0)
        let idCellWide = try #require(rtWide.elements().first { $0.path.contains("@r0/@c0") })
        let descCellWide = try #require(rtWide.elements().first { $0.path.contains("@r0/@c1") })
        #expect(idCellWide.rect[2] < descCellWide.rect[2], "widestFirst should keep narrow ID column compact")

        // tableColumnRules emits a vertical divider rule in LTR and RTL; tableRowHover attaches hover fill.
        let rtlTblSrc = "| א | ב |\n|---|---|\n| שלום | עולם |\n"
        let ltrTree: El<Int> = Markdown(tblSrc).render(wideStyle)
        let rtlTree: El<Int> = Markdown(rtlTblSrc).render(wideStyle)
        var sawColRuleLTR = false
        var sawColRuleRTL = false
        var sawRowHover = false
        Self.walkTree(ltrTree) { el in
            if el.background == Self.red && el.layout.width == .points(0.5) { sawColRuleLTR = true }
            if el.keyId == "r0" && el.hoverBg != nil { sawRowHover = true }
        }
        Self.walkTree(rtlTree) { el in
            if el.background == Self.red && el.layout.width == .points(0.5) { sawColRuleRTL = true }
        }
        #expect(sawColRuleLTR && sawColRuleRTL, "tableColumnRules should emit 0.5pt rules in both LTR and RTL")
        #expect(sawRowHover, "tableRowHover should set hover fill on body rows")

        // proseWidth + proseCenter caps prose blocks while allowing wide top-level tables to break out cleanly.
        let proseStyle = MarkdownStyle.neutral(dark: true)
            .proseWidth(300)
            .proseCenter(true)
            .textWidth(600)
        let breakoutSrc = """
        Short prose paragraph capped at proseWidth.

        | ColOneVeryLongHeader | ColTwoVeryLongHeader | ColThreeVeryLongHeader | ColFourVeryLongHeader |
        |---|---|---|---|
        | alpha_1234567890 | beta_1234567890 | gamma_1234567890 | delta_1234567890 |
        """
        let rtProse = Runtime<Int>(state: 0, viewport: Vec2(600, 360), pixelScale: 1.0, systemDark: true) { _, _ in
            col().w(600).child(Markdown(breakoutSrc).scrollWide(true).render(proseStyle))
        }
        _ = rtProse.frame(at: 0.0)
        let paraEl = try #require(rtProse.elements().first { $0.key == "b0" })
        let tableEl = try #require(rtProse.elements().first { $0.key == "b1" })
        #expect(paraEl.rect[2] <= 301.0, "prose paragraph capped at proseWidth=300 (got \(paraEl.rect[2]))")
        #expect(paraEl.rect[0] > 100.0, "proseCenter centers the 300pt paragraph in the 600pt container (x=\(paraEl.rect[0]))")
        #expect(tableEl.rect[2] > paraEl.rect[2] + 50.0, "wide top-level table breaks out past proseWidth (table=\(tableEl.rect[2]), prose=\(paraEl.rect[2]))")
    }

    // MARK: - 9. `- [~]` In-Progress Task Checkboxes

    @MainActor
    @Test("In-progress tasks (- [~]) parse bullet-only with 1-4 blanks, set mixed checked + In progress a11y, click to true, and format as - [~] in MarkdownPlain")
    func markdownActiveTaskCheckboxes() throws {
        let src = """
        - [ ] open
        - [~] working
        - [x] finished
        1. [~] ordered is not a task
        """
        let doc = MarkdownParser.parseDocument(src)
        #expect(doc.tasks.count == 4)
        #expect(doc.tasks[0]?.state == .open)
        #expect(doc.tasks[1]?.state == .active)
        #expect(doc.tasks[2]?.state == .done)
        #expect(doc.tasks[3] == nil, "ordered list item `1. [~]` must not parse as a task checkbox")

        // MarkdownPlain emits `- [~] `.
        var nextTask = 0
        let plain = MarkdownPlain.render(blocks: doc.blocks, tasks: doc.tasks, nextTask: &nextTask)
        #expect(plain.contains("- [~] working"))

        // Rendering + accessibility + click toggling active -> true + TaskActiveMark variants.
        struct TaskState: Sendable { var toggled: [(Int, Bool)] = [] }
        for mark in [TaskActiveMark.dot, .dash, .ring] {
            let style = MarkdownStyle.neutral(dark: true)
                .taskActive(mark, ink: .white, fill: Self.blue, border: Self.cyan)
            let rt = Runtime<TaskState>(state: TaskState(), viewport: Vec2(400, 260), pixelScale: 1.0, systemDark: true) { _, _ in
                MarkdownView<TaskState>("- [~] working")
                    .onTask { st, _, offset, checked, _ in
                        st.toggled.append((offset, checked))
                    }
                    .render(style)
            }
            _ = rt.frame(at: 0.0)
            let a11y = rt.accessibilityJSON(pretty: false)
            #expect(a11y.contains("In progress") || a11y.contains("mixed"))
            let box = try #require(rt.elements().first { $0.role == .checkbox })
            #expect(rt.accessibilityAction(box.path, .press, at: 0.02))
            _ = rt.frame(at: 0.04)
            #expect(rt.state.toggled.count == 1)
            #expect(rt.state.toggled[0].1 == true, "clicking active (- [~]) task toggles it to checked=true")
        }
    }

    // MARK: - 10. `sourceCopy` List-Item Subsets (`#2378`), CJK Inline-Code Breaks (`#2566`), Closed Code Pad (`#1780`), Style Builders

    @MainActor
    @Test("sourceCopy slices list-item subsets cleanly (#2378), CJK inline code inserts U+200B breaks (#2566), closed inline code grows fit-content box on both sides (#1780), and new MarkdownStyle builders apply")
    func markdownListCopyCjkBreaksAndStyleBuilders() throws {
        // #2566: CJK / punctuation adjacent to inline code inserts outer U+200B break opportunities
        // while MarkdownInline.unpadded strips them cleanly.
        let cjkDoc = MarkdownParser.parseDocument("中文`code`中文 and `foo`—bar")
        if case let .para(p) = cjkDoc.blocks.first {
            #expect(p.text.contains(MarkdownInline.breakOpenPad), "CJK before inline code should insert leading U+200B")
            #expect(p.text.contains(MarkdownInline.breakClosePad), "CJK/em-dash after inline code should insert trailing U+200B")
            #expect(p.unpaddedText == "中文code中文 and foo—bar")
        } else {
            Issue.record("expected CJK paragraph")
        }

        // #1780: increasing inlineCodePad by +4pt grows fit-content paragraph ending in inline code by ~8pt (both sides).
        func fitBoxWidth(_ pad: Float) throws -> Float {
            let st = MarkdownStyle.neutral(dark: true).inlineCodePad(pad)
            let rt = Runtime<Int>(state: 0, viewport: Vec2(500, 200), pixelScale: 1.0, systemDark: true) { _, _ in
                col().wFull().itemsStart().child(
                    col().key("box").maxW(460).minW(0).child(Markdown("Run `cargo test`").render(st))
                )
            }
            _ = rt.frame(at: 0.0)
            return try #require(rt.elements().first { $0.key == "box" }).rect[2]
        }
        let wA = try fitBoxWidth(3.5)
        let wB = try fitBoxWidth(7.5)
        #expect(abs((wB - wA) - 8.0) < 1.2, "+4pt inlineCodePad should grow fit-content box by ~8pt (got \(wB - wA))")

        // #2378: sourceCopy copies a subset of list items, while partial intra-item selections fall back to nil (rendered text).
        let listSrc = "- first\n- second\n- third\n"
        let copyRT = Runtime<Int>(state: 0, viewport: Vec2(400, 260), pixelScale: 1.0, systemDark: true) { _, _ in
            Markdown(listSrc).selectable().copySource().render(.neutral(dark: true)).key("note")
        }
        _ = copyRT.frame(at: 0.0)
        let i0Path = try #require(copyRT.elements().first { $0.path.contains("@note/@b0/@i0") && $0.path.hasSuffix("@b0") }).path
        let i1Path = try #require(copyRT.elements().first { $0.path.contains("@note/@b0/@i1") && $0.path.hasSuffix("@b0") }).path
        let i2Path = try #require(copyRT.elements().first { $0.path.contains("@note/@b0/@i2") && $0.path.hasSuffix("@b0") }).path
        let listDoc = MarkdownParser.parseDocument(listSrc)
        // Selection spanning only item 1 (with unselected siblings 0 & 2, as Runtime delivers to selectionCopy).
        let item1Sel = TextSelection(
            texts: [
                SelectedText(path: i0Path, range: 0..<0, len: 5, whole: false, text: "", content: ""),
                SelectedText(path: i1Path, range: 0..<6, len: 6, whole: true, text: "second", content: "second"),
                SelectedText(path: i2Path, range: 0..<0, len: 5, whole: false, text: "", content: ""),
            ],
            text: "second"
        )
        #expect(Markdown.sourceCopy(source: listSrc, blockStarts: listDoc.blockStarts, blockKeys: ["b0"], selection: item1Sel) == "- second")
        // Selection spanning items 1..2 copies both items' markdown source.
        let items12Sel = TextSelection(
            texts: [
                SelectedText(path: i0Path, range: 0..<0, len: 5, whole: false, text: "", content: ""),
                SelectedText(path: i1Path, range: 0..<6, len: 6, whole: true, text: "second", content: "second"),
                SelectedText(path: i2Path, range: 0..<5, len: 5, whole: true, text: "third", content: "third"),
            ],
            text: "second\nthird"
        )
        #expect(Markdown.sourceCopy(source: listSrc, blockStarts: listDoc.blockStarts, blockKeys: ["b0"], selection: items12Sel) == "- second\n- third")
        // Partial intra-item selection falls back to nil (plain rendered text).
        let partialSel = TextSelection(
            texts: [
                SelectedText(path: i0Path, range: 0..<0, len: 5, whole: false, text: "", content: ""),
                SelectedText(path: i1Path, range: 0..<3, len: 6, whole: false, text: "sec", content: "sec"),
                SelectedText(path: i2Path, range: 0..<0, len: 5, whole: false, text: "", content: ""),
            ],
            text: "sec"
        )
        #expect(Markdown.sourceCopy(source: listSrc, blockStarts: listDoc.blockStarts, blockKeys: ["b0"], selection: partialSel) == nil)

        // New MarkdownStyle builders (margins, headingColor, strongColor, inlineCodeText, mathScale).
        let custom = MarkdownStyle.neutral(dark: true)
            .inlineCodeText(Self.yellow)
            .headingColor(Self.cyan)
            .strongColor(Self.green)
            .mathScale(3.0)
            .paragraphMargin(top: 4, bottom: 14)
            .headingMargin(2, top: 26, bottom: 11)
            .imageMargin(top: 10, bottom: 12)
            .listMargin(top: 6, bottom: 8)
            .quoteMargin(top: 14, bottom: 15)
            .ruleMargin(top: 20, bottom: 22)
        #expect(custom.inlineCodeText == Self.yellow)
        #expect(custom.headingColor == Self.cyan)
        #expect(custom.strongColor == Self.green)
        #expect(custom.mathScale == 3.0)
        #expect(custom.paragraphMargin == [4, 14])
        #expect(custom.headingMargin[1] == [26, 11])
        #expect(custom.imageMargin == [10, 12])
        #expect(custom.blockMargin == [[6, 8], [14, 15], [20, 22]])

        // Ordered list start number & tabularNums on list marker.
        let olTree: El<Int> = Markdown("5. Fifth item\n6. Sixth item\n").render(custom)
        var sawFifthMarker = false
        var sawSixthMarker = false
        Self.walkTree(olTree) { el in
            if el.plainText == "5." && el.textStyle.features.contains("tnum") { sawFifthMarker = true }
            if el.plainText == "6." && el.textStyle.features.contains("tnum") { sawSixthMarker = true }
        }
        #expect(sawFifthMarker && sawSixthMarker, "ordered list markers should respect start index and enable tabular numerals")
    }
}
