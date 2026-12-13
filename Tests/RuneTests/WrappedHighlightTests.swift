import Testing
@testable import Rune

@Suite("Background padding follows the visual ends of a wrapped span")
struct WrappedHighlightTests {
    private let ink = Color(r: 0.2, g: 0.4, b: 0.8, a: 0.5)

    @Test func noInteriorPaddingOrExtraRunScan() {
        func pads(_ bytes: Range<Int>, _ line: Range<Int>, _ rtl: Bool = false) -> SIMD2<Float> {
            WrappedTextEdges.pads(6, for: bytes, line: line, rtl: rtl) { [] }
        }
        #expect(pads(1..<6, 0..<8) == SIMD2(6, 6))
        #expect(pads(1..<12, 0..<8) == SIMD2(6, 0))
        #expect(pads(1..<12, 8..<19) == SIMD2(0, 6))
        #expect(pads(1..<12, 0..<8, true) == SIMD2(0, 6))
        #expect(pads(1..<12, 8..<19, true) == SIMD2(6, 0))
        let interior = WrappedTextEdges.pads(6, for: 1..<20, line: 8..<15, rtl: false) {
            Issue.record("Interior continuation attempted a visual line scan")
            return []
        }
        #expect(interior == .zero)
    }

    @Test func nearestPaddingRunWinsOverPunctuationAndParagraphDirection() {
        let code = TextEdgeRun(range: 28..<32, left: 4, right: 36, rtl: true)
        let stop = TextEdgeRun(range: 41..<42, left: 0, right: 4, rtl: true)
        let spaces = TextEdgeRun(range: 32..<41, left: 36, right: 42, rtl: false)
        for visualOrder in [[stop, code, spaces], [spaces, code, stop]] {
            let pad = WrappedTextEdges.pads(6, for: 12..<32, line: 28..<42, rtl: true) { visualOrder }
            #expect(pad == SIMD2(0, 6))
        }
    }

    @Test func mergedRunsCompareUnpaddedEdgesAndRespectBaselines() {
        var row = InlineCodeBox.BackgroundLine()
        row.append(.init(rect: SIMD4(-6, 1, 16, 16), color: ink), start: 0, end: 10, baseline: 14)
        row.append(.init(rect: SIMD4(10, -2, 26, 22), color: ink), start: 10, end: 30, baseline: 14)
        #expect(row.boxes.map(\.rect) == [SIMD4(-6, -2, 42, 22)])
        row.append(.init(rect: SIMD4(30, 0, 10, 18), color: ink), start: 30, end: 40, baseline: 17)
        #expect(row.boxes.count == 2)
        row.append(.init(rect: SIMD4(36, 0, 20, 18), color: ink), start: 46, end: 56, baseline: 17)
        #expect(row.boxes.count == 3)
    }

    @Test func inlineCodeAndHighlightsGrowOnlyOnUnbrokenEdges() throws {
        let system = TextSystem()
        let style = TextStyle(size: 14, lineHeight: 20).wrapped()
        let source = "alpha beta gamma delta epsilon zeta eta theta"
        func shaped(_ pad: Float, width: Float?) -> ShapedText {
            system.shape(text: source, spans: [TextSpan(source, background: ink, monospace: true, pad: pad)],
                         style: style, maxWidth: width, pixelScale: 1)
        }
        for width: Float? in [nil, 90] {
            let bare = shaped(0, width: width)
            let padded = shaped(6, width: width)
            let all = 0..<source.utf8.count
            let marks = TextHighlightPainter.quads(highlights: [TextHighlight(all, bg: ink).pad(6)],
                in: source, shaped: padded, textSystem: system, pixelScale: 1)
            let boxes = system.rangeBoxes(in: padded, utf8Range: all, pixelScale: 1)
            try #require(width == nil ? padded.lineCount == 1 : padded.lineCount > 2)
            try #require(bare.backgrounds.count == padded.lineCount)
            try #require(padded.backgrounds.count == bare.backgrounds.count)
            try #require(marks.count == boxes.count && marks.count == padded.lineCount)
            for i in boxes.indices {
                let left: Float = i == 0 ? 6 : 0
                let right: Float = i == boxes.count - 1 ? 6 : 0
                #expect(abs(padded.backgrounds[i].0.x - bare.backgrounds[i].0.x + left) < 0.01)
                #expect(abs(padded.backgrounds[i].0.z - bare.backgrounds[i].0.z - left - right) < 0.01)
                #expect(abs(marks[i].rect.x - boxes[i].rect.x + left) < 0.01)
                #expect(abs(marks[i].rect.z - boxes[i].rect.z - left - right) < 0.01)
            }
        }
    }

    @Test func leftToRightCodeInsideArabicLeavesTheSentenceStopUnpainted() throws {
        let prefix = "مرحبا بالعالم و \u{2066}"
        let open = "\u{202f}\u{202f}\u{2066}", code = "dir_rtl = true"
        let close = "\u{2069}\u{202f}\u{202f}", dot = "\u{2069}."
        let source = prefix + open + code + close + dot
        let start = prefix.utf8.count + open.utf8.count
        let range = start..<(start + code.utf8.count)
        let spans = [TextSpan(prefix), TextSpan(open, size: 12),
            TextSpan(code, background: ink, monospace: true, pad: 6), TextSpan(close, size: 12), TextSpan(dot)]
        let system = TextSystem()
        var style = TextStyle(size: 14, lineHeight: 20).wrapped()
        style.direction = .rtl
        func layout(_ w: Float?) -> ShapedText {
            system.shape(text: source, spans: spans, style: style, maxWidth: w, pixelScale: 1)
        }
        let full = layout(nil)
        var split: ShapedText?
        for width in stride(from: full.size.x - 2, through: 40, by: -2) {
            let trial = layout(width)
            guard trial.lineCount == 2 else { continue }
            let boundary = trial.lineUTF8Range(at: 1).lowerBound
            if start < boundary && boundary < range.upperBound {
                split = trial
                break
            }
        }
        let shape = try #require(split)
        let lines = system.rangeBoxes(in: shape, utf8Range: range, pixelScale: 1)
        let marks = TextHighlightPainter.quads(highlights: [TextHighlight(range, bg: ink).pad(6)],
            in: source, shaped: shape, textSystem: system, pixelScale: 1)
        let backgrounds = shape.backgrounds.map(\.0)
        try #require(lines.count == 2 && marks.count == 2 && backgrounds.count == 2)
        let stop = try #require(system.rangeBoxes(in: shape,
            utf8Range: (source.utf8.count - 1)..<source.utf8.count, pixelScale: 1).first)
        #expect(stop.rect.x + stop.rect.z <= lines[1].rect.x + 0.5)
        for pair in [backgrounds, marks.map(\.rect)] {
            #expect(abs(pair[0].x - lines[0].rect.x + 6) < 1)
            #expect(abs(pair[0].x + pair[0].z - lines[0].rect.x - lines[0].rect.z) < 1)
            #expect(pair[1].x >= stop.rect.x + stop.rect.z - 0.5)
            #expect(abs(pair[1].x - lines[1].rect.x) < 1)
            #expect(abs(pair[1].x + pair[1].z - lines[1].rect.x - lines[1].rect.z - 6) < 1)
        }
    }
}
