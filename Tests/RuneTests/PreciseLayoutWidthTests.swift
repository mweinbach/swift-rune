import Testing
@testable import Rune

@Suite("Text widths across a line break")
struct PreciseLayoutWidthTests {
    @Test func differentWidthBitsKeepReplayAndElisionSeparate() {
        func shape(_ maxWidth: Float, eliding: Bool) -> TextShapeKey {
            var style = TextStyle(size: 13).mono()
            style.wrap = eliding ? .ellipsis : .wrap
            return TextShapeKey(authText: "Alpha beta", spans: nil, pills: [], style: style,
                                pixelScale: 1, fontEpoch: 1, languageTag: nil, maxWidth: maxWidth)
        }
        let width: Float = 87.5
        let key = shape(width, eliding: false)
        #expect(key == shape(width.nextUp, eliding: false))
        let a = shape(width, eliding: true)
        var b = shape(width.nextUp, eliding: true)
        #expect(a.ellipsisMaxWKey == b.ellipsisMaxWKey)
        #expect(a != b)
        b.ellipsisMaxWKey = 175
        #expect(a == b)

        let first = GlyphReplayKey(shapeKey: key, maxWidth: width, glidePx: .zero)
        var second = GlyphReplayKey(shapeKey: key, maxWidth: width.nextUp, glidePx: .zero)
        #expect(first.maxWidthHalfPt == second.maxWidthHalfPt)
        #expect(first != second)
        second.maxWidthHalfPt = 175
        #expect(first == second)
        second.maxWidthHalfPt = -1
        #expect(second == GlyphReplayKey(shapeKey: key, maxWidth: nil, glidePx: .zero))
    }

    @Test func alternatingCloseConstraintsReproduceUncachedLayout() {
        let system = TextSystem()
        let style = TextStyle(size: 14).mono()
        let text = "alpha beta gamma delta epsilon"
        func height(_ width: Float, bypass: Bool) -> Float {
            system.measure(text, style: style, maxWidth: width, pixelScale: 1, bypassCache: bypass).y
        }
        var lower: Float = 1, upper: Float = 600
        let oneLine = height(upper, bypass: true)
        for _ in 0..<32 {
            let probe = (lower + upper) / 2
            if height(probe, bypass: true) > oneLine { lower = probe } else { upper = probe }
        }
        #expect(upper > lower && upper - lower < 0.5)
        #expect(height(lower, bypass: true) > oneLine)
        for width in [lower, upper, lower, upper] {
            #expect(height(width, bypass: false) == height(width, bypass: true))
        }
    }
}
