import Foundation
import Testing
@testable import Rune

/// rune-text/paragraphs/{nowrap_tests,piece_tests}.rs
@Suite("No-wrap fields and visual paragraph offsets")
@MainActor
struct ParagraphNoWrapParityTests {
    private func layout(
        _ system: TextSystem, _ text: String, style: TextStyle, scale: Float = 2,
        width: Float? = nil, flow: TextFlow = .ltr
    ) throws -> ParagraphLayout {
        var style = style
        style.wrap = width == nil ? .noWrap : .wrap
        style.direction = flow
        let box = system.layoutInput(
            text: text, spans: nil, pills: [], style: style, maxWidth: width, pixelScale: scale,
            emitGlyphs: false, request: ParagraphRequest(field: 42, forced: flow, startFlow: flow)
        )
        return try #require(box.paragraphs)
    }

    @Test func widestWaitingLineIsMeasuredAndUnchangedLinesKeepTheirLayouts() throws {
        let style = TextStyle(size: 13, weight: 400).lh(20).mono()
        let system = TextSystem()
        var lines = (0..<600).map { "let line_\($0) = value_\($0);" }
        lines[300] = "let widest_unwrapped_line = \"" + String(repeating: "abcdefghij", count: 14) + "\";"
        let solo = system.layoutKeyed(text: lines[300], style: style, maxWidth: nil, pixelScale: 2, emitGlyphs: false)
        let (_, widths) = TextSystem.measures(solo, blank: false, scale: 2, linePx: 40)
        let text = lines.joined(separator: "\n")
        let initial = try layout(system, text, style: style)
        #expect(initial.waiting)
        #expect(abs(initial.fullWidth - widths.y) <= 0.5)
        #expect(abs(initial.height - 600 * 40) <= 0.5)
        #expect(initial.id != 0)
        let repeatLayout = try layout(system, text, style: style)
        #expect(initial.id == repeatLayout.id)

        let (filled, moved) = try #require(system.fillParagraphs(
            initial, budget: .infinity, rows: (0, initial.height), reach: 0, field: 42
        ))
        #expect(filled.id > initial.id)
        #expect(!moved && !filled.waiting)
        #expect(filled.paragraphs.count == 600)
        #expect(filled.paragraphs.allSatisfy { $0.layout.shaped.lineCount <= 1 })
        #expect(abs(filled.fullWidth - widths.y) <= 0.5)

        lines[112] += " print()"
        let edited = try layout(system, lines.joined(separator: "\n"), style: style)
        #expect(edited.id > filled.id)
        #expect(edited.paragraphs[0].layout === filled.paragraphs[0].layout)
        #expect(edited.paragraphs[112].layout !== filled.paragraphs[112].layout)
        #expect(edited.paragraphs[599].layout === filled.paragraphs[599].layout)
        lines.insert("split", at: 113)
        let split = try layout(system, lines.joined(separator: "\n"), style: style)
        #expect(split.paragraphs[600].layout === edited.paragraphs[599].layout)
        lines.remove(at: 113)
        let joined = try layout(system, lines.joined(separator: "\n"), style: style)
        #expect(joined.paragraphs[599].layout === edited.paragraphs[599].layout)
    }

    @Test func eightThousandLinesStayAlignedAtFractionalScales() throws {
        let style = TextStyle(size: 13, weight: 400).lh(19.3).mono()
        let row = "row 0000"
        let text = Array(repeating: row, count: 8_000).joined(separator: "\n")
        #expect(MemoryLayout<Paragraph>.stride <= 64)
        for scale: Float in [1, 1.25, 1.5, 2] {
            let system = TextSystem()
            let laid = try layout(system, text, style: style, scale: scale)
            let line = Double(style.resolvedLineHeight * scale)
            #expect(abs(laid.height - Float(8_000 * line)) <= 0.5)
            let last = try #require(laid.paragraphs.last)
            #expect(abs(last.y - Float((7_999 * line).rounded())) <= 1)
            #expect(laid.totalVisualLines == 8_000)
            #expect(laid.paragraphs.contains { $0.run })
            for index in [0, 1, 513, 4_000, 7_999] {
                let byte = index * (row.utf8.count + 1)
                let pos = laid.visualLine(at: byte)
                #expect(pos.index == index)
                #expect(pos.count == 8_000)
            }
            #expect(laid.visualLine(at: .max).index == 7_999)
            #expect(laid.paragraphLineOffset(.max) == 8_000)
        }
    }

    @Test func visualLineOffsetsIncludeSoftBreaksAndAffinities() throws {
        let system = TextSystem()
        let style = TextStyle(size: 13, weight: 400).lh(20).mono()
        let text = "short\nthis line is long enough to wrap at least two or three times\n\nlast line"
        let layout = try layout(system, text, style: style, width: 96)
        var expected = 0
        for (i, paragraph) in layout.paragraphs.enumerated() {
            #expect(layout.paragraphLineOffset(i) == expected)
            #expect(layout.visualLine(at: paragraph.start).index == expected)
            #expect(layout.visualLine(at: paragraph.start, side: .upstream).index == expected)
            let shaped = paragraph.layout.shaped
            if shaped.lineCount > 1 {
                let second = paragraph.start + shaped.lineUTF8Range(at: 1).lowerBound
                #expect(layout.visualLine(at: second, side: .upstream).index == expected)
                #expect(layout.visualLine(at: second, side: .downstream).index == expected + 1)
            }
            expected += max(1, shaped.lineCount)
        }
        #expect(expected > 4)
        #expect(layout.totalVisualLines == expected)
        #expect(layout.visualLine(at: text.utf8.count).index + 1 == expected)
    }

    @Test func rightToLeftLinesShareOneRightEdgeForGeometryAndGlyphs() throws {
        let text = "שלום עולם שורה ארוכה מאוד שלא אמורה להישבר\nקצר\n\nשורה"
        let system = TextSystem()
        let style = TextStyle(size: 14, weight: 400).lh(20)
        let laid = try layout(system, text, style: style, flow: .rtl)
        let pieces = laid.pieces(top: 0, bottom: laid.height)
        try #require(pieces.count == 4)
        #expect(pieces[0].x == 0)
        #expect(pieces[1].x > 0)
        #expect(pieces[2].isBlank && pieces[2].x == 0)
        let geometry = laid.composed
        for piece in pieces where !piece.isBlank {
            let line = laid.paragraphs[piece.index]
            #expect(abs(piece.x + line.widths.x - laid.width) <= 0.5)
            let whole = system.caretRect(in: geometry, utf8Offset: piece.start, pixelScale: 2)
            let local = system.caretRect(in: piece.layout.shaped, utf8Offset: 0, pixelScale: 2)
            #expect(abs(whole.x - (local.x + piece.x / 2)) < 0.01)
        }
        let painted = laid.paintedPieces(top: 0, bottom: laid.height, using: system)
        let second = painted[1]
        let placed = laid.glyphs(of: second, inks: TextSpanInkMap(nil))
        let local = second.layout.shaped.glyphs
        try #require(placed.count == local.count && !local.isEmpty)
        #expect(abs(placed[0].rect.x - (local[0].rect.x + second.x / 2)) < 0.01)
    }

    @Test func packedParagraphFlagsAreIndependent() throws {
        let layout = try layout(TextSystem(), "a\nb", style: TextStyle(size: 14, weight: 400))
        let first = try #require(layout.paragraphs.first)
        for direction in [TextFlow.ltr, .rtl] {
            for shaped in [false, true] {
                for run in [false, true] {
                    var p = Paragraph(
                        start: 12, end: 34, y: 0, height: 20, widths: .zero, flow: direction,
                        key: 0, layout: first.layout, shaped: shaped, lines: 1, run: run
                    )
                    #expect(p.flow == direction && p.shaped == shaped && p.run == run)
                    p.shaped.toggle()
                    #expect(p.flow == direction && p.shaped != shaped && p.run == run)
                    #expect(p.start == 12 && p.end == 34)
                }
            }
        }
    }

    @Test func staticByLineUsesExactAdvancesAndKeepsBothEndsEager() throws {
        let text = (0..<500).map { "row \($0)" }.joined(separator: "\n")
        let system = TextSystem()
        func read(_ style: TextStyle, flow: TextFlow, byLine: Bool) throws -> ParagraphLayout {
            var style = style
            style.wrap = .noWrap
            let request = ParagraphRequest(field: 49, forced: flow, startFlow: flow, byLine: byLine)
            let result = system.layoutInput(
                text: text, spans: nil, pills: [], style: style, maxWidth: nil, pixelScale: 1,
                emitGlyphs: false, request: request
            )
            return try #require(result.paragraphs)
        }
        let proportional = TextStyle(size: 14, weight: 400)
        let draft = try read(proportional, flow: .ltr, byLine: false)
        #expect(draft.waiting)
        let label = try read(proportional, flow: .ltr, byLine: true)
        #expect(label.id != draft.id)
        #expect(!label.waiting)
        let mono = try read(proportional.mono(), flow: .ltr, byLine: true)
        if mono.waiting {
            #expect(mono.paragraphs.prefix(48).allSatisfy { $0.shaped })
            #expect(mono.paragraphs.suffix(48).allSatisfy { $0.shaped })
        }
        let rtl = try read(proportional.mono(), flow: .rtl, byLine: true)
        #expect(!rtl.waiting)
        let synthetic = AsciiLine(advance: [7, 7, 8], widest: 8, height: 20, empty: mono.paragraphs[0].layout)
        #expect(!synthetic.fixedPitch)
    }

    @Test func fillingRetainsElementFontFeatures() throws {
        let system = TextSystem()
        let style = TextStyle(size: 14, weight: 400).features("'liga' 0, 'zero' on")
        let text = Array(repeating: "office 00", count: 600).joined(separator: "\n")
        let laid = try layout(system, text, style: style)
        #expect(laid.waiting)
        let y = laid.height / 2
        let (filled, _) = try #require(system.fillParagraphs(
            laid, budget: .infinity, rows: (y, y + 20), reach: 0
        ))
        let piece = filled.piece(atY: y + 1)
        #expect(filled.paragraphs[piece.index].shaped)
        #expect(piece.layout.style.features == style.features)
        #expect(piece.layout.shaped.lineCount == 1)
    }
}
