import Foundation
import Testing
@testable import Rune

/// `Span::underline: Option<Color>` (upstream 89c85b2aa, requested by S5 Luau `ui.rich`):
/// `RichSpan.underlineColor` / `TextSpan.underlineColor` draw an underline in their own colour.
@Suite("Sync3355GraphicsText: span underline colour")
struct Sync3355GraphicsTextUnderlineColorTests {

    @Test("RichSpan underline colour flattens onto TextSpans and splits differently coloured runs")
    func flattenPropagatesUnderlineColor() {
        let red = Color(r: 1, g: 0, b: 0, a: 1)
        let text = "hello world"
        let spans = RichSpanFlattener.flatten([
            RichSpan(0..<5).underline(color: red),
            RichSpan(6..<11).underline(),
        ], in: text, base: TextStyle(size: 13))
        let hello = spans.first { $0.text == "hello" }
        let world = spans.first { $0.text == "world" }
        #expect(hello?.underline == true)
        #expect(hello?.underlineColor == red)
        #expect(world?.underline == true)
        #expect(world?.underlineColor == nil)
        // A colour without the underline flag draws nothing.
        var off = RichSpan(0..<5).underline(color: red)
        off.underline = false
        #expect(RichSpanFlattener.flatten([off], in: text, base: TextStyle(size: 13)).allSatisfy { $0.underlineColor == nil })
    }

    #if canImport(CoreText) && canImport(CoreGraphics)
    @Test("Shaped underlines carry their span colour")
    func shapedUnderlineColors() {
        let red = Color(r: 1, g: 0, b: 0, a: 1)
        var colored = TextSpan("abc", underline: true)
        colored.underlineColor = red
        let plain = TextSpan(" def", underline: true)
        let ts = TextSystem()
        let shaped = ts.shape(text: "abc def", spans: [colored, plain], style: TextStyle(size: 14),
                              maxWidth: nil, pixelScale: 1, emitGlyphs: true)
        #expect(shaped.underlines.count >= 2)
        #expect(shaped.underlineColors.count == shaped.underlines.count)
        #expect(shaped.underlineColors.contains(red))
        #expect(shaped.underlineColors.contains(where: { $0 == nil }))

        let uncolored = ts.shape(text: "abc", spans: [TextSpan("abc", underline: true)], style: TextStyle(size: 14),
                                 maxWidth: nil, pixelScale: 1, emitGlyphs: true)
        #expect(uncolored.underlineColors.isEmpty, "text-coloured underlines keep the colour list empty")
    }
    #endif
}
