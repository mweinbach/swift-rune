import Testing
@testable import Rune

@Suite("Compact color-span glyph emission")
struct ColorInkEmissionTests {
    @Test func compactAndOverlappingColorsFollowUTF8BytesWithoutReplacingTheGeometry() throws {
        let text = TextSystem()
        func shape() -> ShapedText {
            text.shape(text: "AéXY", style: TextStyle(size: 24), maxWidth: nil, pixelScale: 1)
        }
        let base = shape()
        let red = Color.rgba8(255, 0, 0)
        let ink = [ColorSpan(0, 1, red), ColorSpan(1, 3, .white)]
        text.setGlyphColorInks(.black, spans: ink)
        guard case let .compact(runs) = text.glyphEmission?.inks else {
            Issue.record("The direct painter expanded the compact ink array")
            return
        }
        #expect(runs == ink)
        let colored = shape()
        #expect(colored.glyphs.count >= 4)
        // Linux can coalesce uncolored clusters into one atlas tile. Compare
        // full quads against the same paint supplied through ordinary spans,
        // and the line geometry against the underlying uncolored layout.
        text.setGlyphInks(.black, [TextSpan("A", color: red), TextSpan("é", color: .white), TextSpan("XY")])
        let ordinary = shape()
        #expect(colored.glyphs == ordinary.glyphs)
        #expect(colored.size == base.size)
        #expect(colored.lineBaselinesPx == base.lineBaselinesPx)
        for glyph in colored.glyphs {
            let expected: Color = glyph.utf8Offset == 0 ? red : (glyph.utf8Offset < 3 ? .white : .black)
            #expect(glyph.color == expected)
        }
        text.setGlyphColorInks(.white, [ColorSpan(3, 5, red), ColorSpan(1, 4, .black), ColorSpan(3, 2, .white)])
        for glyph in shape().glyphs {
            let expected: Color = glyph.utf8Offset == 0 ? .white : (glyph.utf8Offset < 4 ? .black : red)
            #expect(glyph.color == expected)
        }
        text.setGlyphInks(nil)
        #expect(shape().glyphs == base.glyphs)
    }
}
