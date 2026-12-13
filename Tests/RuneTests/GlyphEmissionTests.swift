import Testing
@testable import Rune

@Suite("Direct text placement and raster cache invalidation")
struct GlyphEmissionTests {
    @Test func placementFingerprintTracksOnlyPlacementInputs() {
        let text = TextSystem()
        text.setRespectUserFontSmoothing(false)
        text.setFontSmoothing(.off)
        let initial = text.emitKey()
        #expect(initial == text.emitKey())
        #expect(initial != text.emitKey(glidePx: Vec2(0, 0.25)))
        text.setGlyphInks(.white, spans: [TextSpan("a", color: .black)])
        #expect(initial == text.emitKey())
        text.setGlyphEffect(.stroke(widthPx: 2))
        let stroke = text.emitKey()
        #expect(stroke != initial)
        text.setGlyphEffect(.shadow(strokePx: 2, blurPx: 0))
        #expect(text.emitKey() != stroke)
        text.setGlyphEffect(nil)
        #expect(text.emitKey() == initial)
        text.setApplePipeline(.smoothed)
        #expect(text.applePipeline == .smoothed)
        #expect(text.emitKey() != initial)
        text.setFontSmoothing(.off)
        #expect(text.applePipeline == .unsmoothed)
        #expect(text.emitKey() == initial)
        text.touchColorGlyph(0)
        text.touchColorGlyph(.max)
        text.touchQuad(0, texels: 1)
        #expect(text.emitKey() == initial)
        text.glyphAtlas.releaseMasks()
        #expect(text.emitKey() != initial)
        #if !os(Windows)
        #expect(!text.directWrite())
        #endif
    }

    @Test func rendererChangesRetireLCDPlacementsAtTheNextFrame() {
        let rt = Runtime<Int>(state: 0, pixelScale: 1) { _, _ in el() }
        let text = rt.textSystem
        text.setSubpixelOrder(.rgb)
        text.setFontSmoothing(.windfoilRgb)
        let rgb = text.emitKey()
        #expect(text.smoothing == .windfoilRgb)
        #expect(!text.hasPendingSmoothingChange())
        text.outlineRendererSupport = { _ in (true, false) }
        #expect(text.hasPendingSmoothingChange())
        rt.beginPaintGlyphFrame(pinnedMask: 0)
        #expect(text.smoothing == .windfoilChromium)
        #expect(text.fontSmoothing() == .windfoilRgb)
        #expect(!text.hasPendingSmoothingChange())
        #expect(text.emitKey() != rgb)
        text.outlineRendererSupport = { _ in (true, true) }
        #expect(text.hasPendingSmoothingChange())
        rt.beginPaintGlyphFrame(pinnedMask: 0)
        #expect(text.smoothing == .windfoilRgb)
        #expect(!text.hasPendingSmoothingChange())
        let before = text.emitKey()
        text.setSubpixelOrder(.bgr)
        #expect(text.emitKey() != before)
    }

    @Test func glyphOverridesNeverContaminateTheCachedShape() throws {
        let text = TextSystem()
        func shape() -> ShapedText {
            text.shape(text: "W", style: TextStyle(size: 24), maxWidth: nil, pixelScale: 1)
        }
        let base = shape()
        let original = try #require(base.glyphs.first)
        text.setGlyphInks(.black, [TextSpan("W", color: .white)])
        #expect(shape().glyphs.allSatisfy { $0.color == .white })
        text.setGlyphEffect(.stroke(widthPx: 2))
        let widened = try #require(shape().glyphs.first)
        #expect(widened.rect.z > original.rect.z)
        #expect(widened.rect.w > original.rect.w)
        #expect(widened.color == .white)
        #expect(widened.utf8Offset == original.utf8Offset)
        let placed = text.glyphAtlas.rasterized
        #expect(shape().glyphs.first == widened)
        #expect(text.glyphAtlas.rasterized == placed)
        text.setGlyphEffect(nil)
        text.setGlyphInks(.black)
        #expect(shape().glyphs.first?.color == .black)
        text.setGlyphInks(nil)
        #expect(shape().glyphs == base.glyphs)
    }

    #if os(Linux) || os(Windows)
    @Test func glyphShiftsRetireWithDesktopMaskPages() throws {
        let text = TextSystem()
        let shaped = text.shape(text: "Wing", style: TextStyle(size: 24), maxWidth: nil,
                                pixelScale: 1, glidePx: Vec2(0, 0.5))
        let glyph = try #require(shaped.glyphs.first { $0.maskShiftY > 0 })
        #expect(text.glyphShifts().values.contains(glyph.maskShiftY))
        text.glyphAtlas.releaseMasks()
        #expect(text.glyphShifts().isEmpty)
    }
    #endif
}
