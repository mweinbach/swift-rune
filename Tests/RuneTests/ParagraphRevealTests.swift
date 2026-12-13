// runtime/paint/content/text/reveal_tests.rs
import RuneMotion
import RuneRef
import Testing
@testable import Rune

@Suite("Settled paragraphs during streaming text reveal")
struct ParagraphRevealTests {
    private enum Decoration: CaseIterable {
        case plain, link, foreground, background, isolate, pill, elided, columns
        case selected, selectedInk
    }

    private struct Document {
        var body: String
        var width: Float = 320
        var recolor = false
        var rtl = false
        var scroll = false
        var richInk = false
        var decoration = Decoration.plain
    }

    private final class Pair {
        let cached: Runtime<Document>
        let uncached: Runtime<Document>
        var copied: UInt64 { cached.paragraphDraws?.copied ?? 0 }

        init(_ doc: Document, scale: Float = 2) {
            func make() -> Runtime<Document> {
                Runtime(state: doc, viewport: Vec2(360, 340), pixelScale: scale) { state, _ in
                    let code: El<Document>
                    if state.richInk {
                        let ink = state.recolor ? Color(r: 0.1, g: 0.75, b: 0.25) : Color(r: 0.85, g: 0.45, b: 0.25)
                        code = rich(state.body, [RichSpan(0..<2).color(ink),
                                                 RichSpan(3..<8).color(Color(r: 0.35, g: 0.75, b: 0.95))])
                    } else {
                        code = text(state.body)
                    }
                    var label = code.key("code").w(state.width).font(TextStyle(size: 13, weight: 400))
                        .wrap(.wrap).byLine().reveal(0.24)
                    let highlight = Color(r: 0.15, g: 0.25, b: 0.4, a: 1)
                    switch state.decoration {
                    case .plain: break
                    case .link:
                        label = label.link(TextLink(0..<5, id: "first", hover: LinkPaint(color: .white, underline: true)))
                    case .foreground:
                        label = label.textHighlight(TextHighlight(0..<5, bg: highlight, fg: .white))
                    case .background:
                        label = label.textHighlight(TextHighlight(0..<5, bg: highlight)).strike(0..<5, .white)
                    case .isolate: label = label.isolate(0..<5, .ltr)
                    case .pill: label = label.pill(0..<5)
                    case .elided: label = label.w(90).maxLines(2)
                    case .columns: label = label.textColumns(2, 12)
                    case .selected, .selectedInk:
                        let style = state.decoration == .selectedInk ? SelectionStyle.chromium : SelectionStyle(highlight: highlight)
                        label = label.selectable().selectionStyle(style)
                    }
                    var box: El<Document> = col().key("box").size(state.width, state.scroll ? 96 : 320)
                        .dir(state.rtl ? .rtl : .ltr)
                    if state.scroll { box = box.scrollY().scrollFade(.strength(18)) }
                    return box.child(label)
                }
            }
            cached = make()
            uncached = make()
            cached.setPaintKeepCopies(true)
            let disabled = ParagraphDraws()
            disabled.setLimits(count: 0, bytes: 0)
            uncached.paragraphDraws = disabled
        }

        var both: [Runtime<Document>] { [cached, uncached] }

        func update(_ action: (inout Document) -> Void) {
            for rt in both { rt.update { state, _ in action(&state) } }
        }

        func id(in rt: Runtime<Document>) throws -> NodeId {
            try #require(rt.flatNodes.first(where: { $0.key == "code" })?.nodeId)
        }

        @discardableResult
        func frame(_ t: Double) -> RenderFrame {
            for rt in both { rt.clearRetainedPaint() }
            let actual = cached.renderFrame(at: t)
            let expected = uncached.renderFrame(at: t)
            let identical = actual.instances.withUnsafeBytes { a in
                expected.instances.withUnsafeBytes { b in a.elementsEqual(b) }
            }
            #expect(identical)
            #expect(actual.glyphPages.count == expected.glyphPages.count)
            for (a, b) in zip(actual.glyphPages, expected.glyphPages) {
                #expect(a.texels.elementsEqual(b.texels))
            }
            #expect(uncached.paragraphDraws?.enabled == false)
            #expect(cached.paintKeepMismatches == 0)
            return actual
        }
    }

    @Test func appendedTailReusesBothSettledLinesAndOnlyInvalidatesChangedInk() throws {
        let stream = Pair(Document(body: "fn alpha() -> u32 {\n    let x = 42;", richInk: true))
        stream.frame(0)
        let id = try stream.id(in: stream.cached)
        let cache = try #require(stream.cached.paragraphDraws)
        #expect(cache.count == 2)
        #expect(cache.cachedPages(node: id, start: 0)?.isEmpty == false)
        stream.update { $0.body += "\n    x + 1\n}" }
        for step in 1...8 {
            let before = stream.copied
            stream.frame(Double(step) / 120)
            #expect(stream.cached.wordRevealStore.phases[id]?.fade != nil)
            #expect(stream.copied == before + 2)
        }
        stream.update { $0.recolor = true }
        let before = stream.copied
        stream.frame(9.0 / 120)
        #expect(stream.copied == before + 1)
        stream.frame(10.0 / 120)
        #expect(stream.copied == before + 3)
        stream.update { $0.width = 72 }
        stream.frame(11.0 / 120)
        #expect(stream.copied == before + 3)
    }

    @Test(arguments: [false, true])
    func paintOnlySpanProofKeepsAuthoredParagraphBytes(_ native: Bool) throws {
        let body = "alpha\nbeta"
        let first = Color(r: 0.2, g: 0.4, b: 0.8, a: 1)
        let second = Color(r: 0.8, g: 0.2, b: 0.4, a: 1)
        let rt = Runtime(state: false, viewport: Vec2(200, 120), pixelScale: 1) { changed, _ in
            let spans = CertifiedSpans([RichSpan(0..<5).color(changed ? second : first)])
            return text(body).key("proof").w(176).font(TextStyle(size: 14)).wrap(.wrap).byLine().spans(spans)
        }
        rt.srgbBlend = false
        rt.textSystem.smoothing = .off
        func check(_ time: Double, expects color: Color) throws {
            let ink: SIMD4<Float>?
            if native {
                let frame = rt.renderFrame(at: time)
                ink = frame.instances.first { $0.primitiveKind == .glyph }?.fill
            } else {
                let frame = rt.frame(at: time)
                ink = frame.primitives.first { $0.kind == .glyph }?.fill
            }
            #expect(ink == color.simd4(srgb: false))
            let node = try #require(rt.flatNodes.first { $0.key == "proof" })
            let layout = try #require(rt.nodeTextLayouts[node.nodeId]?.box)
            #expect(layout.authText.utf8.elementsEqual(body.utf8))
            let lines = try #require(layout.paragraphs)
            #expect(lines.content.elementsEqual(body.utf8))
        }
        try check(0, expects: first)
        rt.update { state, tx in state = true; tx.instant() }
        try check(0.016, expects: second)
        try check(0.032, expects: second)
    }

    @Test func exactBoundaryThenReshapedComposedTail() throws {
        let stream = Pair(Document(body: "alpha\nbeta"))
        stream.cached.setPaintKeepCopies(false)
        stream.frame(0)
        for start: UInt32 in [5, 4] {
            for rt in stream.both {
                let id = try stream.id(in: rt)
                rt.wordRevealStore.phases[id] = .fading(shown: 10, words: [.init(start, 0.05, 0.18), .init(6, 0.08, 0.18)])
                rt.wordRevealStore.fading = true
            }
            let before = stream.copied
            stream.frame(start == 5 ? 0.01 : 0.02)
            #expect(stream.copied - before == (start == 5 ? 1 : 0))
        }
        stream.frame(0.4)
        stream.update { $0.body += "\u{0301}!" }
        let before = stream.copied
        stream.frame(0.41)
        #expect(stream.copied == before + 1)
        stream.frame(1)
        stream.update { $0.body += "\u{0303}\ndelta" }
        let reshaped = stream.copied
        stream.frame(1.01)
        #expect(stream.copied == reshaped + 1)
        stream.frame(1.02)
        #expect(stream.copied == reshaped + 3)
    }

    @Test func bidiLigaturesAndRewrittenLinesKeepExactGlyphPages() throws {
        let stream = Pair(Document(body: "שלום office ffi abc\nالعربية affinity 123", rtl: true), scale: 1.5)
        stream.frame(0)
        stream.update { $0.body += "\nأهلا مرحبا" }
        stream.frame(1.0 / 120)
        let before = stream.copied
        stream.frame(2.0 / 120)
        #expect(stream.copied == before + 2)
        stream.frame(0.7)
        stream.update { $0.body += "ة\nשורה נוספת" }
        stream.frame(0.71)
        stream.frame(0.72)
    }

    @Test func fractionalScrollChangesVisibilityAndFadeWithoutLosingInk() throws {
        let content = (0..<10).map { "Line \($0): settled streaming output inside clipped scrollport" }.joined(separator: "\n")
        let stream = Pair(Document(body: content, width: 240, scroll: true), scale: 1.5)
        stream.frame(0)
        stream.update { $0.body += "\nLine 10: fading tail word alpha beta\nLine 11: gamma delta" }
        let before = stream.copied
        for (index, delta) in [Float(-1), -2, -2, -1, -4, 2, 4].enumerated() {
            let t = Double(index + 1) / 120
            for rt in stream.both {
                rt.wheel(WheelEvent(dx: 0, dy: delta, precise: true), at: Vec2(80, 60), now: t)
            }
            stream.frame(t)
        }
        #expect(stream.copied > before)
        let cache = try #require(stream.cached.paragraphDraws)
        #expect(cache.retainedBytes >= cache.bytes && cache.bytes > 0)
        let id = try stream.id(in: stream.cached)
        cache.trim(idle: true) { $0 == id }
        #expect(cache.bytes <= ParagraphDraws.idleBytes && cache.count <= ParagraphDraws.idleEntries)
        cache.trim(idle: false) { _ in false }
        #expect(cache.count == 0 && cache.bytes == 0)
        stream.frame(0.08)
        cache.setLimits(count: 1, bytes: 16)
        #expect(cache.bytes <= 16)
        stream.frame(0.09)
        #expect(cache.count == 0)
    }

    @Test func decorationControlsWhichSettledGlyphsCanReplay() {
        for variant in Decoration.allCases {
            let stream = Pair(Document(body: "first settled line\nsecond settled line", width: 240, decoration: variant))
            stream.frame(0)
            if variant == .link {
                for rt in stream.both { rt.pointerMove(to: Vec2(8, 8), at: 0.003) }
                stream.frame(0.005)
            }
            if variant == .selected || variant == .selectedInk {
                for rt in stream.both {
                    rt.update { _, tx in tx.selectText("code", range: 0..<5) }
                }
            }
            stream.update { $0.body += "\nfading tail words extra overflow text for clamp and columns" }
            let before = stream.copied
            stream.frame(0.01)
            let after = stream.copied - before
            let allowsCopy = variant == .plain || variant == .selected || variant == .background
            #expect(after == (allowsCopy ? 2 : 0), "\(variant)")
        }
    }

    @Test func colorGlyphDisqualifiesOnlyItsOwnParagraph() throws {
        let stream = Pair(Document(body: "plain sibling\n🍎"))
        let first = stream.frame(0)
        let id = try stream.id(in: stream.cached)
        let cache = try #require(stream.cached.paragraphDraws)
        #expect(cache.cachedPages(node: id, start: 0) != nil)
        // Minimal headless systems often have no color emoji font. In that
        // case the replacement glyph is an ordinary alpha-mask candidate.
        let hasColor = first.instances.contains { $0.primitiveKind == .image }
        #expect((cache.cachedPages(node: id, start: 14) == nil) == hasColor)
        stream.update { $0.body += "\nfading tail" }
        let before = stream.copied
        stream.frame(0.01)
        #expect(stream.copied - before == (hasColor ? 1 : 2))
    }

    @Test func hotSwapClearsDrawsEvenForTheSameIdentity() throws {
        let stream = Pair(Document(body: "stable\nprefix"))
        stream.frame(0)
        stream.frame(0.01)
        let cache = try #require(stream.cached.paragraphDraws)
        #expect(cache.count == 2 && stream.copied > 0)
        let before = stream.copied
        for rt in stream.both { rt.hotSwap(at: 0.02) }
        #expect(cache.count == 0 && cache.bytes == 0)
        stream.frame(0.03)
        #expect(stream.copied == before)
        #expect(cache.count == 2)
    }

    @Test func transformedLabelsAndFieldsDoNotSeedParagraphReplay() {
        let rt = Runtime(state: TextEdit("Marked\nfield", multiline: true), viewport: Vec2(320, 180), pixelScale: 1) { _, _ in
            col().sizeFull()
                .child(text("Case\nmapped").key("case").wFull().byLine().textCase(.uppercase).reveal(0.2))
                .child(text("Inline\nglyph").key("pill").wFull().byLine()
                    .inlineIcon(at: 0, .glyph(SVGIcon(viewBox: 12, body: #"<circle cx="6" cy="6" r="5"/>"#))).reveal(0.2))
                .child(textInput(key: "marked", \TextEdit.self).size(280, 80).byLine().reveal(0.2))
        }
        _ = rt.renderFrame(at: 0)
        rt.update(at: 0.01) { _, tx in tx.focus("marked") }
        _ = rt.renderFrame(at: 0.02)
        _ = rt.ime(.preedit(ImePreedit(text: "かな", cursorUTF8: 0..<6)), at: 0.03)
        _ = rt.renderFrame(at: 0.1)
        #expect(rt.state.preedit != nil)
        #expect((rt.paragraphDraws?.count ?? 0) == 0)
    }
}
