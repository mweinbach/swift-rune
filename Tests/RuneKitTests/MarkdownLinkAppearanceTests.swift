import Testing
@testable import Rune
@testable import RuneKit

@MainActor
@Suite("Markdown link geometry and hover paint")
struct MarkdownLinkAppearanceTests {
    private let bg = Color(r: 0.2, g: 0.3, b: 0.45)
    private let hot = Color(r: 0.5, g: 0.7, b: 0.9)
    private let border = Color(r: 0.8, g: 0.3, b: 0.1)
    private let text = "See [Session **bold** `code`](session:abc) and [Docs](https://a.dev)."

    @Test func linkSpanOwnsMetricsButNestedFormattingKeepsPriority() throws {
        let bg = self.bg, hot = self.hot
        let style = MarkdownStyle.neutral(dark: false).inlineCodeFont(scale: 0.75, weight: 640)
        let source = text
        let rt = Runtime(state: 0, viewport: Vec2(600, 180)) { _, _ in
            Markdown(source).linkStyle { url -> (TextSpan, LinkPaint)? in
                guard url.hasPrefix("session:") else { return nil }
                let span = TextSpan("ignored", color: .white, background: bg, weight: 510,
                                    italic: true, underline: false, size: 20, pad: 3)
                return (span, LinkPaint().bg(hot))
            }.render(style)
        }
        _ = rt.frame(at: 0)
        let leaf = try #require(rt.flatNodes.first { $0.el.richSpans != nil })
        let spans = try #require(leaf.el.richSpans)
        let session = try #require(spans.first { $0.text.contains("Session") })
        let code = try #require(spans.first { $0.text == "code" })
        let bold = try #require(spans.first { $0.text == "bold" })
        #expect(session.size == 20 && session.italic && session.pad == 3 && session.weight == 510)
        #expect(bold.size == 20 && bold.italic && bold.weight == style.strongWeight)
        #expect(code.size == 15 && code.monospace && code.weight == 640)
        #expect(code.background == bg && code.pad == 3 && code.color == .white)
        #expect(!leaf.el.focusable && leaf.el.textLinks.isEmpty)
        #expect(rt.elements().allSatisfy { $0.role != .link })
    }

    @Test func tableRemeasuresLinkMetricsButNotAlternativeHoverPaint() throws {
        let rt = Runtime(state: 0, viewport: Vec2(660, 180)) { state, _ in
            Markdown("|  h  |\n| --- |\n| [link width](action) |\n").streaming()
                .view().linkStyle { _ in
                    let font = TextSpan("", italic: state != 0, monospace: state != 0, size: state == 0 ? 12 : 26)
                    return (font, LinkPaint().color(state == 2 ? .white : .black))
                }.render(.neutral(dark: true))
        }
        rt.setSystemReducedMotion(true)
        func width(_ value: Int) throws -> Float {
            let t = Double(value) * 0.1
            rt.update(at: t) { state, _ in state = value }
            _ = rt.frame(at: t)
            let cell = try #require(rt.flatNodes.first { $0.path.hasSuffix("/@r0/@c0") })
            return cell.targetRect.width
        }
        let small = try width(0), large = try width(1), recolored = try width(2)
        #expect(large - small > 45)
        #expect(abs(large - recolored) < 0.01)
    }

    @Test func oneRestingRingSurvivesHoverAcrossCodeAndBoldRuns() throws {
        let bg = self.bg, hot = self.hot, border = self.border, text = self.text
        let rt = Runtime(state: 0, viewport: Vec2(420, 130), pixelScale: 1) { _, _ in
            Markdown(text).linkStyle { url -> (TextSpan, LinkPaint)? in
                guard url.hasPrefix("session:") else { return nil }
                return (TextSpan("", color: .white, background: bg, weight: 500, pad: 3), LinkPaint().bg(hot))
            }.linkRing { $0.hasPrefix("session:") ? (border, 1) : nil }
                .onLink { (_: inout Int, _) in }.build(.neutral(dark: true))
        }
        rt.setSrgbBlend(false)
        func painted(_ t: Double, fill: Color) throws -> SIMD4<Float> {
            let frame = rt.frame(at: t)
            let rects = frame.primitives.filter { $0.kind == .roundedRect }
            let ringed = rects.filter { $0.params.x > 0 && $0.border == border.simd4(srgb: frame.srgbBlend) }
            let fills = rects.filter { $0.fill == fill.simd4(srgb: frame.srgbBlend) }
            try #require(ringed.count == 1)
            #expect(ringed[0].params.x == 1)
            #expect(ringed[0].radii == SIMD4<Float>(repeating: 4))
            #expect(ringed[0].fill == fill.simd4(srgb: frame.srgbBlend))
            #expect(fills.map(\.rect) == [ringed[0].rect])
            return ringed[0].rect
        }
        let resting = try painted(0, fill: bg)
        for (index, url) in ["https://a.dev", "session:abc"].enumerated() {
            let link = try #require(rt.element(byKey: url)).rect
            let t = Double(index + 1) * 0.1
            rt.pointerMove(to: Vec2(link[0] + link[2] * 0.5, link[1] + link[3] * 0.5), at: t)
            let rect = try painted(t + 0.01, fill: index == 0 ? bg : hot)
            #expect(rect == resting)
        }
    }
}
