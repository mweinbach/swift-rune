import Foundation
import Testing
@testable import Rune

/// `rune::text::measure_lines` (used by S5's CodeEditor gutter and Mermaid SVG) and
/// `RichLayoutOptions::byte_order` (17b7cc5ac).
@Suite("Sync3355GraphicsText: measureLines and RichLayoutOptions.byteOrder")
struct Sync3355GraphicsTextMeasureLinesTests {

    @Test("measureLines returns each visual line's byte range without line breaks and its baseline")
    func measureLinesRanges() {
        #expect(TextMeasure.measureLines("", style: TextStyle(size: 13), maxWidth: nil).isEmpty)
        let text = "one\ntwo\r\nthree"
        let lines = TextMeasure.measureLines(text, style: TextStyle(size: 13), maxWidth: nil)
        #expect(lines.count == 3)
        guard lines.count == 3 else { return }
        #expect(lines[0].0 == 0..<3)
        #expect(lines[1].0 == 4..<7)
        #expect(lines[2].0 == 9..<14)
        #expect(lines[0].1 > 0)
        #expect(lines[1].1 > lines[0].1)
        #expect(lines[2].1 > lines[1].1)

        let wrapped = TextMeasure.measureLines("alpha beta gamma delta epsilon", style: TextStyle(size: 13), maxWidth: 60)
        #expect(wrapped.count > 1, "a narrow width wraps into several lines")
        for (a, b) in zip(wrapped, wrapped.dropFirst()) {
            #expect(a.0.upperBound <= b.0.lowerBound)
            #expect(b.1 > a.1)
        }
    }

    @Test("RichLayoutOptions.byteOrder defaults off and measures like a byte-order style")
    func richLayoutByteOrder() {
        #expect(!RichLayoutOptions().byteOrder)
        let on = RichLayoutOptions().byteOrder(true)
        #expect(on.byteOrder)
        #expect(on != RichLayoutOptions())
        let text = "abc\u{202E}def"
        let a = TextMeasure.measureWith(text, style: TextStyle(size: 14), options: on)
        let b = TextMeasure.measure(text, style: TextStyle(size: 14).byteOrder())
        #expect(abs(a.x - b.x) < 0.5)
        #expect(a.x > 0)
    }
}
