import RuneMotion
import Testing
@testable import Rune

@Suite("Resting glyph masks and native replay bytes")
struct GlyphReplayInstanceTests {
    private func prose() -> Runtime<Void> {
        let textBody = "Amber lantern orchard quiet harbor, copper meadow signal drift. Pebble willow ember tide under a juniper kestrel; nimbus opal prism and a quiet harbor beneath the lantern. "
        return Runtime(state: (), viewport: Vec2(320, 240), pixelScale: 2) { _, _ in
            var list: El<Void> = col().key("scroll").size(320, 240).scrollY()
            for i in 0..<40 {
                let body = String(repeating: textBody, count: 1 + i % 3)
                list = list.child(text("\(i). \(body)").key("p\(i)").font(TextStyle(size: 13, weight: 400))
                    .color(.white).wFull().wrap(.wrap))
            }
            return list
        }
    }

    private func scroll(_ rt: Runtime<Void>, by delta: Float, count: Int) -> RenderFrame {
        var frame = rt.renderFrame(at: rt.currentTime)
        for _ in 0..<count {
            let next = rt.currentTime + 1 / 120
            if delta != 0 {
                rt.wheel(WheelEvent(dx: 0, dy: delta, precise: true), at: Vec2(160, 120), now: next)
            }
            frame = rt.renderFrame(at: next)
        }
        return frame
    }

    @Test func revisitingLinesMatchesColdScrollInAllInstanceBytes() throws {
        let rt = prose()
        _ = scroll(rt, by: -7, count: 12)
        let flattened = rt.textSystem.glyphCache.flattened
        let shaped = rt.textSystem.shapedCount
        #expect(flattened > 0)
        _ = scroll(rt, by: 7, count: 12)
        #expect(rt.textSystem.glyphCache.flattened == flattened)
        _ = scroll(rt, by: -7, count: 12)
        #expect(rt.textSystem.glyphCache.flattened == flattened)
        #expect(rt.textSystem.shapedCount == shaped)
        let frame = scroll(rt, by: 0, count: 30)

        let fresh = prose()
        _ = scroll(fresh, by: -84, count: 1)
        let target = scroll(fresh, by: 0, count: 30)
        let path = try #require(rt.flatNodes.first { $0.key == "scroll" }?.path)
        #expect(rt.scrollOffsets[path] == fresh.scrollOffsets[path])
        #expect(frame.instances.count > 200)
        let sameBytes = frame.instances.withUnsafeBytes { actual in
            target.instances.withUnsafeBytes { actual.elementsEqual($0) }
        }
        #expect(sameBytes)
    }

    @Test func secureFieldDoesNotRetainGlyphRunsOnSubsequentPaint() {
        struct State { var edit = TextEdit("masked sample") }
        let rt = Runtime(state: State(), viewport: Vec2(200, 40), pixelScale: 2) { _, _ in
            textInput(key: "secret", \State.edit).font(TextStyle(size: 16, weight: 400))
                .singleLine().secure().sizeFull()
        }
        for time in [0, 1.0 / 60] {
            let frame = rt.renderFrame(at: time)
            #expect(frame.instances.contains { $0.params.y == KIND_GLYPH })
            #expect(rt.textSystem.glyphCache.len == 0)
            #expect(rt.textSystem.glyphCache.flattened == 0)
        }
    }

    @Test func rasterCheckTracksPenAndFootprintButNotAtlasLocationOrInk() {
        var mask = RenderInstance(rect: SIMD4(0, 0, 256, 18), fill: SIMD4(repeating: 1),
                                  params: SIMD4(0, KIND_GLYPH, 1, 1), uv: SIMD4(56, 128, 256, 18))
        let original = RasterCheck.glyphs(in: [mask, RenderInstance()])
        #expect(original.count == 1)
        mask.uv.x = 512
        mask.uv.y = 1024
        mask.fill = .zero
        #expect(RasterCheck.glyphs(in: [mask]) == original)
        mask.radii.y = 0.375
        #expect(RasterCheck.glyphs(in: [mask]) != original)
        mask.rect.z = 257
        #expect(!RasterCheck.magnifies(mask))
        mask.rect.z = 258
        #expect(RasterCheck.magnifies(mask))
        mask.params.x = 0.1
        #expect(!RasterCheck.magnifies(mask))
        mask.params.x = 0
        mask.radii.x = 1
        mask.uv.z = mask.rect.z * 3
        #expect(!RasterCheck.magnifies(mask))
        mask.rect.z -= 3
        #expect(RasterCheck.magnifies(mask))
        mask.uv.z = 0
        #expect(!RasterCheck.magnifies(mask))
        #if DEBUG
        #expect(RasterCheck.isEnabled(environment: ["RUNE_RASTER_CHECK": ""]))
        #else
        #expect(!RasterCheck.isEnabled(environment: ["RUNE_RASTER_CHECK": "1"]))
        #endif
    }
}

extension GlyphReplayInstanceTests {
    @Test func packedBandRetainsItsPenIndicesAndRejectsInPlaceReshapes() {
        let cache = GlyphReplayCache()
        let style = TextStyle(size: 12)
        let key = TextShapeKey(authText: "packed", spans: nil, pills: [], style: style, pixelScale: 1,
                               fontEpoch: 0, languageTag: nil, maxWidth: nil)
        let records = (0..<2048).map { i in
            PositionedGlyph(rect: SIMD4(Float(i), 0, 8, 12), uv: SIMD4(1, 2, 8, 9) / 2048,
                            color: nil, atlasPage: 0, utf8Offset: i)
        }
        var shaped = ShapedText(size: Vec2(1024, 192), lineCount: 16, lineHeight: 12,
                                glyphs: records, underlines: [], backgrounds: [])
        shaped.lineGlyphRanges = (0..<16).map { ($0 * 128)..<(($0 + 1) * 128) }
        let box = TextLayoutBox(shapeKey: key, authText: "packed", spans: nil, pills: [], style: style,
                                pixelScale: 1, maxWidth: nil, shaped: shaped, hasGlyphs: true, prepared: nil)
        for _ in 0..<2 {
            let band = cache.paintedBand(box.shaped, owner: box, keep: .cached, top: 36, bottom: 48, resets: 0)
            #expect(band.first == 384)
            #expect(band.glyphs.elementsEqual(records[384..<512]))
        }
        #expect(cache.flattened == 1)
        #expect(cache.bytes < records.count * 36)
        box.shaped.glyphs[384].rect.x = 999
        let updated = cache.paintedBand(box.shaped, owner: box, keep: .cached, top: 36, bottom: 48, resets: 0)
        #expect(updated.glyphs.first?.rect.x == 999)
        #expect(cache.flattened == 2)
    }
}

extension GlyphReplayInstanceTests {
    @Test func unrepresentableWidthsAndPenPhasesBypassTheCache() {
        let cache = GlyphReplayCache()
        let style = TextStyle(size: 12)
        let shape = TextShapeKey(authText: "a", spans: nil, pills: [], style: style, pixelScale: 1,
                                 fontEpoch: 0, languageTag: nil, maxWidth: nil)
        let large: Float = .greatestFiniteMagnitude
        let invalid: [(Float?, Vec2)] = [
            (.nan, .zero), (.infinity, .zero), (-1, .zero), (large, .zero),
            (nil, Vec2(.nan, 0)), (nil, Vec2(0, large)), (nil, Vec2(-.infinity, 0))
        ]
        for (width, glide) in invalid {
            let key = GlyphReplayKey(shapeKey: shape, maxWidth: width, glidePx: glide)
            var built = false
            _ = cache.glyphsInBandCached(key: key, keep: .cached, bandTopPt: 0, bandBottomPt: 12) {
                built = true
                return ([], [], 12)
            }
            #expect(built)
        }
        #expect(cache.len == 0 && cache.flattened == 0)
        let valid = GlyphReplayKey(shapeKey: shape, maxWidth: nil, glidePx: Vec2(-0.25, 0.5))
        #expect(valid.maxWidthHalfPt == -1 && valid.glideBinX == 3 && valid.glideBinY == 2)
    }
}
