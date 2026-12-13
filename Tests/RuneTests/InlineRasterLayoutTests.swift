import Foundation
import Testing
@testable import Rune

@Suite("Inline raster image layout and chip spacing")
struct InlineRasterLayoutTests {
    private func replacement(_ range: Range<Int>, width: Float, ascent: Float, descent: Float) -> PillChip {
        let pixels = Pixels.fromRGBA(width: 1, height: 1, rgba: [1, 2, 3, 255])
        return PillChip(range, inlineImage: .init(pixels: pixels, width: width, ascent: ascent, descent: descent))
    }

    @Test func replacementReservesOneAdvanceAndGrowsBothSidesOfTheBaseline() throws {
        let text = "so $e^x$ grows"
        let style = TextStyle(size: 14, lineHeight: 20)
        let system = TextSystem()
        func shape(_ text: String, _ pill: PillChip? = nil) -> ShapedText {
            system.shape(text: text, pills: pill.map { [$0] } ?? [], style: style,
                         maxWidth: nil, pixelScale: 2, emitGlyphs: false)
        }
        let plain = shape(text)
        let empty = shape("so  grows")
        let short = shape(text, replacement(3..<8, width: 20, ascent: 8, descent: 2))
        #expect(abs(short.lastLineAdvancePx - empty.lastLineAdvancePx - 40) < 1.5)
        #expect(short.lastLineAdvancePx < plain.lastLineAdvancePx + 40)
        #expect(short.size.y == plain.size.y)
        #expect(short.inlineIcons.count == 1)
        let placed = try #require(short.inlineIcons.first)
        let baseline = try #require(short.lineBaselinesPx.first)
        #expect(abs(placed.rect.z - 20) < 0.01)
        #expect(abs(placed.rect.w - 10) < 0.01)
        #expect(abs(placed.rect.y * 2 + 16 - baseline) <= 1)
        let tall = shape(text, replacement(3..<8, width: 20, ascent: 18, descent: 12))
        #expect(tall.size.y >= 30)
        #expect(tall.lineBaselinesPx[0] >= 36)
        #expect(tall.inlineIcons.first?.rect.y == 0)
    }

    @Test func noVisualBreakInsideInlineImage() {
        let body = "some words then $\\frac{a}{b} + c$ after"
        let start = "some words then ".utf8.count
        let end = body.utf8.count - " after".utf8.count
        let style = TextStyle(size: 14, lineHeight: 20, wrap: .wrap)
        let pill = replacement(start..<end, width: 60, ascent: 14, descent: 6)
        let system = TextSystem()
        func shape(_ width: Float?) -> ShapedText {
            system.shape(text: body, pills: [pill], style: style, maxWidth: width,
                         pixelScale: 1, emitGlyphs: false)
        }
        let wide = shape(nil)
        let narrow = shape(wide.lastLineAdvancePx - 50)
        let starts = (0..<narrow.lineCount).map { narrow.lineUTF8Range(at: $0).lowerBound }
        #expect(starts.contains(start))
        #expect(!starts.contains { $0 > start && $0 < end })
        #expect(narrow.inlineIcons.count == 1)
    }

    @Test func paddingAndZeroMarginsAreIndependentOfLabelSize() throws {
        let system = TextSystem()
        func shape(_ style: PillStyle) -> ShapedText {
            system.shape(text: "x Gmail y", pills: [PillChip(2..<7, style: style)],
                         style: TextStyle(size: 16), maxWidth: nil, pixelScale: 2, emitGlyphs: false)
        }
        let tight = shape(.default.marginX(0).padX(0))
        let padded = shape(.default.marginX(0).padX(4).radius(3))
        let margin = shape(.default.marginX(3).padX(4))
        let chip = try #require(padded.pillChips.first)
        let box = try #require(tight.pillChips.first)
        let spaced = try #require(margin.pillChips.first)
        #expect(chip.cornerRadius == 3)
        #expect(abs(chip.rect.z - box.rect.z - 8) < 1)
        #expect(abs(spaced.rect.z - chip.rect.z) < 1)
        #expect(abs(margin.lastLineAdvancePx - padded.lastLineAdvancePx - 12) < 1)
    }
}
