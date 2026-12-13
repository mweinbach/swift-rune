import Foundation
import Testing
@testable import Rune

@Suite("Text range boxes and highlight runs")
struct TextRangeBoxesTests {
    @Test func inlineReplacementIsAnExactBoxAtFractionalScale() throws {
        let text = "before \u{fffc} after"
        let image = InlineImage(pixels: Pixels(), width: 14.37, ascent: 9.25, descent: 2.75, rise: 2.375)
        let pill = PillChip(7..<10, isBare: true, inlineImage: image)
        let system = TextSystem()
        let scale: Float = 1.5
        let shaped = system.shape(text: text, pills: [pill], style: TextStyle(size: 14).lh(20),
                                  maxWidth: nil, pixelScale: scale, emitGlyphs: false)
        let icon = try #require(shaped.inlineIcons.first)
        #expect(abs(icon.rect.z - 14.37) < 0.001)
        #expect(abs(icon.rect.w - 12) < 0.001)
        // Any byte of the replaced range refers to the whole image.
        for bytes in [7..<10, 8..<9] {
            let boxes = system.rangeBoxes(in: shaped, utf8Range: bytes, pixelScale: scale)
            try #require(boxes.count == 1)
            #expect(boxes[0].line == 0)
            #expect(boxes[0].rect == icon.rect)
            let selection = system.rangeBoxes(in: shaped, utf8Range: bytes, pixelScale: scale, pillBoxes: true)
            try #require(selection.count == 1)
            #expect(selection[0].rect.y <= icon.rect.y)
            #expect(selection[0].rect.w >= max(icon.rect.w, shaped.lineBoxHeightPt(0)))
        }
        let marks = TextHighlightPainter.quads(highlights: [TextHighlight(7..<10, bg: .black, vpad: 0)],
                                               in: text, shaped: shaped, textSystem: system, pixelScale: scale)
        try #require(marks.count == 1)
        #expect(abs(marks[0].rect.z - 14.37 * scale) < 0.001)
        #expect(marks[0].rect.w == 18)
    }

    @Test func breaksStayOnThePreviousLineIncludingEmptyRows() throws {
        let system = TextSystem()
        let text = "alpha\r\n\nbeta"
        let shaped = system.shape(text: text, style: TextStyle(size: 14).lh(22), maxWidth: nil,
                                  pixelScale: 2, emitGlyphs: false)
        let first = system.rangeBoxes(in: shaped, utf8Range: 0..<5, pixelScale: 2)
        let boxes = system.rangeBoxes(in: shaped, utf8Range: 0..<text.utf8.count, pixelScale: 2)
        try #require(first.count == 1 && boxes.count == 3)
        #expect(boxes.map(\.line) == [0, 1, 2])
        #expect(boxes[0].rect.z > first[0].rect.z)
        #expect(boxes[1].rect.z > 0 && boxes[1].rect.w > 0)
        #expect(boxes[1].rect.y > boxes[0].rect.y && boxes[1].rect.y < boxes[2].rect.y)
        #expect(system.rangeBoxes(in: shaped, utf8Range: 5..<8, pixelScale: 2).map(\.line) == [0, 1])
        #expect(system.rangeBoxes(in: shaped, utf8Range: 8..<12, pixelScale: 2).map(\.line) == [2])
    }

    @Test func marksRemainDistinctAndOrderedAtSharedEdges() throws {
        let system = TextSystem()
        let text = "abcd"
        let shaped = system.shape(text: text, style: TextStyle(size: 16).lh(35), maxWidth: nil,
                                  pixelScale: 2, emitGlyphs: false)
        let marks = [
            TextHighlight(0..<2, bg: .white, key: "first").ring(.black),
            TextHighlight(2..<4, bg: .white, key: "second").ring(.white, width: 3),
            TextHighlight(2..<2, bg: .white),
            TextHighlight(1..<3, bg: .black.alpha(0)),
            TextHighlight(0..<2, bg: .white, vpad: 4),
        ]
        let boxes = TextHighlightPainter.quads(highlights: marks, in: text, shaped: shaped,
                                               textSystem: system, pixelScale: 2)
        try #require(boxes.count == 3)
        #expect(boxes[0].ring?.color == .black && boxes[1].ring?.color == .white)
        #expect(boxes[0].ring?.width == 2 && boxes[1].ring?.width == 6)
        #expect(boxes[2].rect.x == boxes[0].rect.x)
        #if canImport(CoreText) || os(Linux) || os(Windows)
        #expect(boxes[2].rect.y == boxes[0].rect.y - 6)
        #expect(boxes[2].rect.w == boxes[0].rect.w + 12)
        #expect(boxes[0].rect.w < 70)
        #endif
    }

    @Test func fieldHighlightsCoverExplicitAndBlankParagraphBreaks() throws {
        let system = TextSystem()
        let text = "before\n\nafter"
        let box = system.layoutInput(text: text, spans: nil, pills: [], style: TextStyle(size: 14, wrap: .wrap),
                                     maxWidth: 220, pixelScale: 2, emitGlyphs: false,
                                     request: ParagraphRequest(field: 50, forced: .ltr, startFlow: .ltr))
        let layout = try #require(box.paragraphs)
        let breaks = TextHighlightPainter.fieldQuads(
            marks: [TextHighlight(6..<8, bg: .black)], box: box, system: system,
            origin: Vec2(3, 2), transform: Vec2(1, 1), pixelScale: 2)
        try #require(breaks.count == 2)
        for q in breaks { #expect(abs(q.rect.z - layout.newlineWidthPt * 2) < 0.001) }
        #expect(breaks[0].rect.x > breaks[1].rect.x)
        #expect(abs(breaks[1].rect.x - 6) < 0.001)
        #expect(breaks[1].rect.y > breaks[0].rect.y)
        let full = TextHighlightPainter.fieldQuads(
            marks: [TextHighlight(0..<text.utf8.count, bg: .black)], box: box, system: system,
            origin: .zero, transform: Vec2(1, 1), pixelScale: 2)
        try #require(full.count == 3)
        #expect(abs(full[0].rect.z - (breaks[0].rect.x + breaks[0].rect.z - 6)) < 1.0)
    }

    @Test func arbitraryHighlightOrderMatchesIndividualQueries() {
        let text = String(repeating: "ab שלום · ", count: 13)
        let system = TextSystem()
        let style = TextStyle(size: 15).lh(24).spanStyle(SpanStyle(0, 2).baselineOffset(3.75))
        let shaped = system.shape(text: text, style: style, maxWidth: 135, pixelScale: 1.75, emitGlyphs: false)
        let matches = [4..<12, 20..<29, 0..<text.utf8.count, 7..<9, 2..<16, 0..<2].map {
            TextHighlight($0, bg: .black).vpad(2.25).pad(1)
        }
        func quads(_ marks: [TextHighlight]) -> [HighlightQuad] {
            TextHighlightPainter.quads(highlights: marks, in: text, shaped: shaped, textSystem: system,
                                       pixelScale: 1.75, origin: Vec2(0.37, 11.5))
        }
        #expect(quads(matches) == matches.flatMap { quads([$0]) })
    }
}
