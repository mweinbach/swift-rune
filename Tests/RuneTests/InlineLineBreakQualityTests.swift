import Testing
@testable import Rune

@MainActor
@Suite("Inline box breaks and attachment")
struct InlineLineBreakQualityTests {
    @Test func staticPillsValidateAndOverlayNewSpans() {
        let s = "ask @reviewer about file é"
        let ink = Color.srgb(1, 0, 0)
        let background = Color.srgb(0.1, 0.3, 0.5)
        let el: El<Void> = text(s)
            .pills([(20..<24, .default.bg(background)), (4..<13, .default.fg(ink)),
                    (5..<14, .default), (0..<0, .default), (26..<27, .default), (0..<32, .default)])
            .spans([RichSpan(14..<19).italic()])
        #expect(el.pillChips.map(\.range) == [4..<13, 20..<24])
        #expect(el.pillChips.last?.style.background == background)
        #expect(el.richSpans?.contains { $0.text == "@reviewer" && $0.color == ink } == true)
        #expect(el.richSpans?.contains { $0.text == "about" && $0.italic == true } == true)
    }

    @Test func inlineBreaksPreserveParagraphIdentityAndTrail() throws {
        let style = TextStyle(size: 14, wrap: .wrap)
        let first = "first\n"
        let word = "moonlight"
        let range = first.utf8.count..<(first.utf8.count + word.utf8.count)
        let labelWidth = TextMeasure.measure(word, style: style, maxWidth: nil).x
        let result = InlineLineBreaker.layout(content: first + word,
            spanBoxes: [SpanBoxRun(range, style: SpanBox().pad(8, 8))],
            style: style, maxWidth: labelWidth + 9)
        #expect(result.lines.count == 2)
        let last = try #require(result.lines.last)
        #expect(last.paraIndex == 1)
        #expect(last.lineInPara == 0)
        #expect(last.textRange == range)
        #expect(last.inlineBoxCount(mask: InlineLineBreaker.spanBoxFlag) == 2)
        let paragraph = InlineLineBreaker.layout(content: "a\n\nb\n", style: style, maxWidth: 90)
        #expect(paragraph.lines.map(\.paraIndex) == [0, 1, 2, 3])
        #expect(paragraph.lines.map(\.textRange) == [0..<1, 2..<2, 3..<4, 5..<5])
    }

    @Test func emergencyWrapOnWholeGraphemesMovesAnUnbrokenPrefixWithTheChip() throws {
        let prefix = "first ("
        let label = "a\u{301}bcdefghijklmnopqrstuvwxyz"
        let chip = PillChip(prefix.utf8.count..<(prefix.utf8.count + label.utf8.count))
        let result = InlineLineBreaker.layout(content: prefix + label + ")", pills: [chip],
            style: TextStyle(size: 14, wrap: .wrap), maxWidth: 70, wrapAnywhere: true)
        let index = try #require(result.lines.firstIndex { $0.inlineBoxCount(mask: InlineLineBreaker.pillBoxFlag) > 0 })
        let lead = result.lines[index].textRange
        #expect(lead.contains(prefix.utf8.count - 1))
        #expect(lead.contains(prefix.utf8.count + "a\u{301}".utf8.count - 1))
        #expect(result.lines.count > 2)
        #expect(!result.lines.contains { $0.textRange.isEmpty })
        #expect(result.lines.last?.textRange.upperBound == prefix.utf8.count + label.utf8.count + 1)
    }

    @Test func isolatedURLKeepsItsParenthesisAndOneIcon() {
        let prefix = "Checks green. See PR #66531 ("
        let isolate = "\u{2066}"
        let url = "https://github.com/anomalyco/opencode/pull/66531"
        let body = prefix + isolate + url + "\u{2069}) is mergeable"
        let at = prefix.utf8.count
        let end = at + isolate.utf8.count + url.utf8.count + "\u{2069}".utf8.count
        let icon = BareIcon(SVGIcon(viewBox: 12, paths: ["M1 1H11V11H1Z"]), size: 12)
        let pill = PillChip(at..<end, icon: icon, isBare: true, bareGap: 4)
        let system = TextSystem()
        for scale: Float in [1, 2] {
            for anywhere in [true, false] {
                var style = TextStyle(size: 14, lineHeight: 22.4, wrap: .wrap)
                style.wrapAnywhere = anywhere
                for width in stride(from: 180, through: 440, by: 11) {
                    let shape = system.shape(text: body, pills: [pill], style: style, maxWidth: Float(width),
                                             pixelScale: scale, emitGlyphs: false)
                    let labelLine = shape.lineIndex(forUTF8Offset: at + isolate.utf8.count)
                    let parenthesis = shape.lineIndex(forUTF8Offset: at - 1)
                    #expect(labelLine == parenthesis, "prefix at \(width) and \(scale)x")
                    #expect(shape.inlineIcons.count == 1)
                    #expect(!(0..<shape.lineCount).contains { shape.lineUTF8Range(at: $0).isEmpty })
                    if let q = shape.inlineIcons.first {
                        // Quads and line heights are both in logical points.
                        let top = Float(labelLine) * shape.lineHeight
                        #expect(q.rect.y + q.rect.w * 0.5 >= top - 1)
                        #expect(q.rect.y + q.rect.w * 0.5 < top + shape.lineHeight + 1)
                    }
                }
            }
        }
    }
}
