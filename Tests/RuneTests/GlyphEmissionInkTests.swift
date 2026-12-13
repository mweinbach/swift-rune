// crates/rune-text/src/atlas/glyph_emit_tests.rs
import Testing
@testable import Rune

@Suite("Glyph foreground intervals")
struct GlyphEmissionInkTests {
    @Test func nativeTileCancelsFractionalAscentWithoutLosingGlide() {
        for ascent: Float in [12, 13.25, 14.5, 15.75, 22.28125, 23.25, 25.1875] {
            for phase: Float in [0, 0.25, 0.5, 0.75] {
                let tileY: Float = 8
                let top = PixelSnap.roundHalfUp(tileY - ascent)
                let pen = TextBoxGeometry.outlinePenY(anchor: ascent, ascent: ascent, tileY: tileY - phase)
                #expect(top + pen == phase)
                let mark = TextBoxGeometry.outlinePenY(anchor: ascent - 2, ascent: ascent, tileY: tileY - phase)
                #expect(top + mark == phase - 2)
            }
        }
    }

    @Test func quarterPhaseIsChosenAtEachGlyphAfterAddingItsRunOrigin() {
        for origin: Float in [-13.703125, 0.109375, 0.125, 0.890625, 28.203125] {
            for glide: Float in [-1.25, -0.5, 0, 0.25, 0.75, 2] {
                let (pixel, phase) = TextBoxGeometry.glyphPen(at: origin, ppem: 24, glide: glide, smoothing: .windfoilChromium)
                let residual = TextBoxGeometry.outlineResidualX(origin: origin, pixel: pixel, phase: phase, glide: glide)
                for anchor: Float in [0, 1.109375, 16.61, 51.234375, 68.15918] {
                    let tilePen = anchor + Float(phase) / 60 + Float(residual) / 1024
                    let (whole, quarter) = TextBoxGeometry.quarterPen(tilePen)
                    let expected = TextBoxGeometry.glyphPen(at: origin + anchor, ppem: 24, glide: glide, smoothing: .windfoilChromium)
                    #expect(whole + pixel == expected.pixel)
                    #expect(quarter * 15 == expected.phase)
                }
            }
        }
    }

    @Test func honorsLastColoredSpanInVisualAndLogicalOrder() {
        let cases: [[RichSpan]] = [
            [RichSpan(10..<20).color(.black), RichSpan(0..<15).color(.white),
             RichSpan(4..<12).weight(700), RichSpan(5..<12).color(.black),
             RichSpan(8..<8).color(.white), RichSpan(12..<18).color(.white)],
            [RichSpan(0..<30).color(.black), RichSpan(5..<10).color(.white),
             RichSpan(15..<20).color(.white), RichSpan(0..<30).color(.black)],
            [RichSpan(20..<25).color(.black), RichSpan(10..<15).color(.white), RichSpan(0..<5).color(.black)],
        ]
        for spans in cases {
            let map = TextSpanInkMap(ranges: spans.compactMap { span in
                span.color.map { (span.byteRange, $0) }
            })
            let runs = RichSpanFlattener.flatten(spans, in: String(repeating: "a", count: 30), base: TextStyle(size: 14))
            let flattened = TextSpanInkMap(runs)
            var cursor = 0
            for i in Array(0...30) + (0...30).reversed() + [10, 25, 2, 18] {
                let color = spans.last { $0.color != nil && $0.byteRange.contains(i) }?.color
                #expect(map.color(at: i, cursor: &cursor) == color)
                #expect(flattened.color(at: i) == color)
            }
        }
    }

    @Test func denseOverlapsCoverTailAndPreservePrecedence() {
        // Exercise the heap sweep with a large number of simultaneously active inputs.
        let count = 32_768
        let ranges: [(Range<Int>, Color)] = (0..<count).map { i in
            (i..<(count * 2 - i), i.isMultiple(of: 2) ? .black : .white)
        }
        let map = TextSpanInkMap(ranges: ranges)
        var cursor = 0
        var mismatches = 0
        for i in 0..<(2 * count) {
            let expected = ranges[min(i, count * 2 - 1 - i)].1
            if map.color(at: i, cursor: &cursor) != expected { mismatches += 1 }
        }
        #expect(mismatches == 0)
        #expect(map.color(at: count * 2, cursor: &cursor) == nil)
    }

    @Test func foregroundAfter65535SpansSurvivesGlyphEmissionAndReplay() {
        let count = 65_537
        let alternating = (0..<count).map { i in TextSpan("a", color: i.isMultiple(of: 2) ? .black : .white) }
        let map = TextSpanInkMap(alternating)
        var cursor = 0
        #expect(map.color(at: 0, cursor: &cursor) == .black)
        #expect(map.color(at: 65_535, cursor: &cursor) == .white)
        #expect(map.color(at: 65_536, cursor: &cursor) == .black)
        #expect(cursor == 65_536)

        var authored = Array(repeating: RichSpan(0..<0), count: 65_535)
        authored.append(RichSpan(0..<2).color(.black))
        authored.append(RichSpan(1..<3).color(.white))
        let text = TextSystem.standalone()
        let style = TextStyle(size: 14)
        let spans = RichSpanFlattener.flatten(authored, in: "ABC", base: style)
        let shaped = text.shape(text: "ABC", spans: spans, style: style, maxWidth: nil, pixelScale: 1)
        let box = text.layoutRich("ABC", spans: authored, style: style)
        let key = GlyphReplayKey(shapeKey: box.shapeKey, spans: spans, maxWidth: nil, glidePx: .zero)
        let cache = GlyphReplayCache()
        let direct = cache.glyphsInLinesCached(key: key, keep: .cached, lines: 0..<1) {
            (shaped.glyphs, [0..<shaped.glyphs.count], 14)
        }
        let replay = cache.glyphsInBandCached(key: key, keep: .cached, bandTopPt: -.infinity, bandBottomPt: .infinity) {
            Issue.record("replay unexpectedly reshaped the line")
            return ([], [], 14)
        }
        #expect(!direct.isEmpty)
        #expect(replay.elementsEqual(direct))
        for glyph in replay {
            #expect(glyph.color == (glyph.utf8Offset == 0 ? .black : .white))
        }
        #expect(Set(replay.compactMap(\.color)) == [.black, .white])
    }
}
