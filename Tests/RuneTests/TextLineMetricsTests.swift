import Testing
@testable import Rune

@Suite("Line metrics and captured caret geometry")
struct TextLineMetricsTests {
    private struct Grid: TextMeasurer {
        var width: Float

        func layout(_ request: TextMeasureRequest) -> MeasuredText? {
            guard request.exactLines, request.scale == 1 else { return nil }
            if request.display == "AB\r\nCD" {
                guard request.width == .atMost(31), request.wrap == .anywhere else { return nil }
                return MeasuredText(lines: [
                    MeasuredLine(bytes: 0..<4, end: .hardBreak, top: .nan, height: 21, baseline: 17, advance: 17),
                    MeasuredLine(bytes: 4..<6, top: 22, height: -.infinity, baseline: 33, advance: 18)
                ])
            }
            guard request.width == .maxContent, request.wrap == .noWrap else { return nil }
            let n = request.display.utf8.count
            return MeasuredText(lines: [
                MeasuredLine(bytes: 0..<n, top: 0, height: 20, baseline: 15, advance: Float(n) * width,
                             carets: (0...n).map { CaretStop(byte: $0, x: width * Float($0)) })
            ])
        }
    }

    @Test func nativeLinesExposeExactLayoutBoundsAndLegacyProjection() throws {
        let style = TextStyle(size: 13).mono().lh(19.6)
        #expect(TextMeasure.measureLineMetrics("", style: style).isEmpty)
        let sample = "first line\nsecond line\nthird line"
        let system = TextSystem()
        let options = RichLayoutOptions().flow(.ltr)
        let lines = TextMeasure.withLentSystem(system) {
            TextMeasure.measureLineMetricsWith(sample, style: style, options: options)
        }
        let shaped = system.layoutRichWith(sample, style: style, options: options).shaped
        let legacy = TextMeasure.withLentSystem(system) {
            TextMeasure.measureLinesWith(sample, style: style, options: options)
        }
        try #require(lines.count == 3)
        try #require(shaped.lineBaselinesPx.count == lines.count)
        for (i, line) in lines.enumerated() {
            #expect(line.baseline.bitPattern == shaped.lineBaselinesPx[i].bitPattern)
            #expect(line.blockMin == shaped.lineTopPt(i))
            #expect(line.blockMax == line.blockMin + shaped.lineBoxHeightPt(i))
            #expect(line.blockMax > line.blockMin)
        }
        #expect(lines.map(\.range) == legacy.map(\.0))
        #expect(lines.map(\.baseline) == legacy.map(\.1))
    }

    @Test func customLinesTrimBreaksAndHandleInvalidBlockBounds() {
        let system = TextSystem()
        system.setMeasurer(Grid(width: 10))
        TextMeasure.withLentSystem(system) {
            let lines = TextMeasure.measureLineMetricsWith("AB\r\nCD", style: TextStyle(size: 12),
                                                           maxWidth: 31, options: .init(wrapAnywhere: true))
            #expect(lines == [
                MeasuredLineMetrics(range: 0..<2, baseline: 17, blockMin: 0, blockMax: 21),
                MeasuredLineMetrics(range: 4..<6, baseline: 33, blockMin: 22, blockMax: 22)
            ])
        }
    }

    @Test func caretFloorsUTF8ClampsAndRespectsMonospaceTabs() {
        let style = TextStyle(size: 12).mono().lh(18)
        func x(_ s: String, _ byte: Int) -> Float {
            TextMeasure.measureByteXWith(s, byte: byte, style: style, options: .init().flow(.ltr))
        }
        #expect(x("", 10) == 0)
        let unit = x("abcdef", 1)
        #expect(unit > 0 && x("abcdef", -10) == 0)
        #expect(abs(x("abcdef", 3) - 3 * unit) < 0.5)
        #expect(x("abcdef", 6) == x("abcdef", .max))
        let t1 = x("\t\tx", 1)
        let t2 = x("\t\tx", 2)
        #expect(t1 > 2 * unit && t2 > t1 && x("\t\tx", 3) > t2)
        #expect(abs(t2 - 2 * t1) < 0.5)
        let cjk = "你好世界"
        #expect(x(cjk, 0) == 0 && x(cjk, 1) == 0)
        #expect(x(cjk, 3) > 0 && x(cjk, 6) > x(cjk, 3))
        #expect(x(cjk, cjk.utf8.count) > x(cjk, 6))
    }

    @Test func capturedProviderIsIndependentOfTheCurrentWindow() throws {
        let a = TextSystem(), b = TextSystem()
        a.setMeasurer(Grid(width: 13))
        b.setMeasurer(Grid(width: 23))
        let style = TextStyle(size: 12).mono()
        func x(_ measurer: (any TextMeasurer)?) -> Float {
            TextMeasure.measureByteXWithMeasurer("abcd", byte: 3, style: style, measurer: measurer)
        }
        let native = x(nil)
        let captured = try TextMeasure.withLentSystem(a) {
            TextMeasure.withFonts([], sans: "Inter", mono: "ui-monospace") {
                #expect(TextMeasure.activeMeasurer() == nil)
            }
            return try #require(TextMeasure.activeMeasurer())
        }
        #expect(TextMeasure.activeMeasurer() == nil)
        #expect(x(captured) == 39)
        TextMeasure.withLentSystem(b) {
            #expect(x(captured) == 39)
            #expect(x(nil) == native)
            #expect(TextMeasure.measureByteXWith("abcd", byte: 3, style: style) == 69)
            #expect(TextMeasure.measureByteXWith("abcd", byte: 3, style: style, options: .init().flow(.rtl)) != 69)
            #expect(TextMeasure.measureByteXWith("abcd", byte: 3, style: style, options: .init(align: .justified)) != 69)
        }
    }
}
