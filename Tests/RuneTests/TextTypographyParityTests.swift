import Foundation
import Testing
import RuneMotion
@testable import Rune

@Suite("Rich line height, tracking, tabs and baseline shifts", .serialized)
struct TextTypographyParityTests {
    private let style = TextStyle(size: 12, lineHeight: 20)
    private let text = "small BIG"
    private let spans = [RichSpan(6..<9).size(24)]

    @Test func flatteningAndDefaultShapeKeys() throws {
        let empty = SpanStyle(0, 6)
        #expect(!empty.baselineOffset(.nan).letterSpacing(.infinity).hasEffect)
        #expect(empty.baselineOffset(2).baselineOffset(.infinity).spanBaselineOffset == 2)
        #expect(empty.letterSpacing(3).letterSpacing(.nan).spanLetterSpacing == 3)
        #expect(empty.baselineOffset(-0.0).spanBaselineOffset?.bitPattern == 0)
        #expect(empty.letterSpacing(-0.0).spanLetterSpacing?.bitPattern == 0)
        #expect(!SpanStyle(1, 1).lineHeightMode(.absolute).hasEffect)
        let styled = empty.family(.mono).lineHeightMode(.relative).baselineOffset(2).expandLineHeight().letterSpacing(1)
        let ranges = SpanStyle.flatten([styled, SpanStyle(1, 4).lineHeightMode(.topAligned)
            .baselineOffset(0).expandLineHeight(false).letterSpacing(0)])
        try #require(ranges.count == 3)
        #expect(ranges[0].range == 0..<1)
        #expect(ranges[1].range == 1..<4)
        #expect(ranges[2].range == 4..<6)
        #expect(ranges[1].spanFamily == .mono)
        #expect(ranges[1].spanLineHeightMode == .topAligned)
        #expect(!ranges[1].expandsLineHeight)
        #expect(ranges[1].spanBaselineOffset == 0)
        #expect(ranges[1].spanLetterSpacing == 0)
        #expect(ranges[0].withRange(4, 6) == ranges[2])
        let k: UInt64 = 0x1234_5678
        #expect(SpanStyle.mixLineHeightMode(k, .relative) == k)
        #expect(SpanStyle.mixMonoTabColumns(k, defaultMonoTabColumns) == k)
        #expect(SpanStyle.mixSpanStyles(k, [empty.letterSpacing(.nan)]) == k)
        let keys = [SpanStyle.mixSpanStyles(k, [empty.letterSpacing(1)]),
                    SpanStyle.mixSpanStyles(k, [empty.baselineOffset(1)]),
                    SpanStyle.mixSpanStyles(k, [empty.baselineOffset(1).expandLineHeight()]),
                    SpanStyle.mixSpanStyles(k, [empty.lineHeightMode(.absolute)]),
                    SpanStyle.mixMonoTabColumns(k, 8),
                    SpanStyle.mixLineHeightMode(k, .absolute),
                    SpanStyle.mixLineHeightMode(k, .fontMetrics),
                    SpanStyle.mixLineHeightMode(k, .topAligned), k]
        #expect(Set(keys).count == keys.count)
    }

    @Test func lineModesOnMixedSizeRuns() throws {
        let system = TextSystem()
        func layout(_ mode: LineHeightMode) -> TextLayoutBox {
            system.layoutRichWith(text, spans: spans, style: style, options: .init().lineHeightMode(mode))
        }
        let plain = system.layoutRich(text, spans: spans, style: style)
        let relative = layout(.relative), absolute = layout(.absolute)
        let metrics = layout(.fontMetrics), top = layout(.topAligned)
        #expect(relative.shapeKey == plain.shapeKey)
        #expect(Set([relative.shapeKey, absolute.shapeKey, metrics.shapeKey, top.shapeKey]).count == 4)
        let r = relative.shaped.size.y, a = absolute.shaped.size.y
        let m = metrics.shaped.size.y, t = top.shaped.size.y
        #expect(abs(r - 40) <= 1.5)
        #expect(a < r - 8 && a > 20)
        #expect(abs(t - 20) <= 1)
        #expect(m > t && m < r)
        for box in [relative, absolute, metrics] {
            #expect(box.shaped.runBaselineDeltaPx(at: 0) == box.shaped.runBaselineDeltaPx(at: 7))
        }
        #expect(top.shaped.runBaselineDeltaPx(at: 7) > top.shaped.runBaselineDeltaPx(at: 0) + 1)
        for box in [relative, absolute, metrics, top] {
            let rects = system.selectionRects(in: box.shaped, utf8Range: 6..<9, pixelScale: 1)
            try #require(rects.count == 1)
            let rect = rects[0]
            let hit = system.hitTestUTF8Offset(in: box.shaped, localX: rect.x + rect.z * 0.5,
                                              localY: rect.y + rect.w * 0.5, pixelScale: 1)
            #expect((6...9).contains(hit))
        }
    }

    @Test func spanOverridesParagraphMode() {
        let system = TextSystem()
        func height(_ paragraph: LineHeightMode, _ big: LineHeightMode) -> Float {
            system.layoutRichStyled(text, spans: spans, spanStyles: [.init(6, 9).lineHeightMode(big)],
                                    style: style, options: .init().lineHeightMode(paragraph)).shaped.size.y
        }
        #expect(height(.absolute, .relative) > 38)
        #expect(height(.topAligned, .relative) > 38)
        #expect(height(.relative, .absolute) < 32)
        #expect(abs(height(.relative, .topAligned) - 20) <= 1)
    }

    @Test func layoutHeightFloorsOnlyEmptyOrNonMetricLines() {
        let strut = TextStyle(size: 12, lineHeight: 48)
        for mode in [LineHeightMode.relative, .absolute, .topAligned, .fontMetrics] {
            let content = TextLineMetrics.specHeight(
                layoutHeightPx: 13.01, style: strut, scale: 2, exact: true, mode: mode, hasContent: true
            )
            let empty = TextLineMetrics.specHeight(
                layoutHeightPx: 13.01, style: strut, scale: 2, exact: true, mode: mode, hasContent: false
            )
            #expect(content == (mode == .fontMetrics ? 13 + 1.0 / 64 : 96))
            #expect(empty == 96)
            #expect(TextLineMetrics.layoutHeight(
                layoutHeightPx: 13.01, style: strut, scale: 2, mode: mode, hasContent: true
            ) == (mode == .fontMetrics ? 14 : 96))
            #expect(TextLineMetrics.layoutHeight(
                layoutHeightPx: 0, style: strut, scale: 2, mode: mode, hasContent: true
            ) == 96)
        }
    }

    @Test(arguments: [Float(1), 2])
    func trailingChildUsesTheLastVisibleFontMetricLine(scale: Float) throws {
        var style = TextStyle(size: 12, lineHeight: 48, align: .trailing, wrap: .wrap)
        style.lineHeightMode = .fontMetrics
        let text = "first\nsecond"
        let shaped = TextSystem().shape(
            text: text, style: style, maxWidth: 200, pixelScale: scale, emitGlyphs: false
        )
        try #require(shaped.lineCount == 2)
        style.maxLines = 1
        let result = TrailingLastLineLayout.compute(
            shaped: shaped, style: style, content: text, gap: 0, childSize: Vec2(20, 8),
            containerWidth: 200, scale: scale
        )
        let firstLine = (shaped.lineTopPt(0) + shaped.lineBoxHeightPt(0)) * scale
        #expect(!result.onLastLine)
        #expect(result.y == firstLine.rounded(.up) / scale)
        #expect(result.y < 48)
        #expect(result.totalHeight == result.y + 8)
    }

    @Test func fontMetricsSkipsAuthoredFloorExceptOnEmptyLines() {
        let strut = TextStyle(size: 12, lineHeight: 48)
        let options = RichLayoutOptions().lineHeightMode(.fontMetrics)
        let h = TextMeasure.measureWith("hello", style: strut, options: options).y
        #expect(h > 0 && h < 24)
        #expect(TextMeasure.measure("hello", style: strut).y == 48)
        #expect(TextMeasure.measureWith("", style: strut, options: options).y == 48)
        #expect(TextMeasure.measureStyled("hello", spanStyles: [], style: strut, options: options).y == h)
        let inline = TextMeasure.measureInlineWith("hello", inlineBoxes: [
            InlineBoxRun(offset: 2, box: InlineBox(width: 5, height: 8))
        ], style: strut, options: options)
        #expect(inline.size.y == h)
        #expect(inline.boxes.count == 1)
        #expect(TextMeasure.measureLinesWith("hello\nhello", style: strut, options: options).count == 2)
    }

    @Test(arguments: [Float(1), 2])
    func raisesAndLowersWithoutInflatingTheLine(scale: Float) throws {
        let system = TextSystem()
        let plain = system.shape(text: "H2O x2", style: style, maxWidth: nil, pixelScale: scale)
        let raised = style.spanStyles([SpanStyle(1, 2).baselineOffset(-3), SpanStyle(5, 6).baselineOffset(4)])
        let shaped = system.shape(text: "H2O x2", style: raised, maxWidth: nil, pixelScale: scale)
        #expect(shaped.size == plain.size)
        #expect(shaped.runBaselineDeltaPx(at: 1) == 3 * scale)
        #expect(shaped.runBaselineDeltaPx(at: 5) == -4 * scale)
        #expect(shaped.runBaselineDeltaPx(at: 4) == 0)
        for (byte, delta) in [(1, Float(3)), (5, Float(-4))] {
            let before = try #require(plain.glyphs.first { $0.utf8Offset == byte })
            let after = try #require(shaped.glyphs.first { $0.utf8Offset == byte })
            #expect(abs(after.rect.y - before.rect.y - delta) < 0.51)
        }
        let expanded = system.shape(text: "x2", style: style.spanStyle(SpanStyle(1, 2)
            .baselineOffset(6).expandLineHeight()), maxWidth: nil, pixelScale: scale)
        #expect(expanded.size.y >= plain.size.y + 5)
    }

    @Test func shiftedDecorationsKeepSelectionContinuous() throws {
        let system = TextSystem()
        let rich = [TextSpan("ab", underline: true, strikethrough: true)]
        let shaped = system.shape(text: "ab", spans: rich, style: style.spanStyle(SpanStyle(1, 2).baselineOffset(4)),
                                  maxWidth: nil, pixelScale: 2)
        let inline = system.inlineRangeBoxes(in: shaped, utf8Range: 0..<2, pixelScale: 2)
        let selection = system.selectionRects(in: shaped, utf8Range: 0..<2, pixelScale: 2)
        #expect(selection.count == 1)
        try #require(inline.count == 2)
        #expect(abs(inline[0].y - inline[1].y - 4) < 0.5)
        let styled = system.styledDecorations(in: shaped, spans: rich, decorations: [.underline(0..<2)],
                                              defaultColor: .white, fontSize: style.size, scale: 2, origin: .zero)
        let boxes = BoxDecorations.spanBoxDecorations(in: shaped, textSystem: system,
            spanBoxes: [SpanBoxRun(0..<2, style: SpanBox().bg(.white))], fontSize: style.size, scale: 2)
        let highlights = TextHighlightPainter.quads(highlights: [TextHighlight(0..<2, bg: .black)],
                                                   in: "ab", shaped: shaped, textSystem: system, pixelScale: 2)
        for rects in [styled.map { $0.deco.rect }, boxes.map { $0.deco.rect }, highlights.map { $0.rect }] {
            try #require(rects.count == 2)
            #expect(abs(rects[0].y - rects[1].y - 8) <= 1)
        }
        for rects in [shaped.underlines, shaped.strikethroughs] {
            try #require(rects.count == 2)
            #expect(abs(rects[0].y - rects[1].y - 4) <= 0.5)
        }
    }

    @Test func trackingOverridesAndDefaultIgnorables() {
        let system = TextSystem()
        let font = TextStyle(size: 15, lineHeight: 24, letterSpacing: 1, family: .monospace)
        func width(_ text: String, _ styles: [SpanStyle]) -> Float {
            system.shape(text: text, style: font.spanStyles(styles), maxWidth: nil, pixelScale: 2,
                         emitGlyphs: false).size.x
        }
        let plain = width("abcd", [])
        let spaced = width("abcd", [SpanStyle(1, 3).letterSpacing(4)])
        #expect(abs(spaced - plain - 6) <= 0.05)
        let cancelled = width("abcd", [SpanStyle(0, 4).letterSpacing(5), SpanStyle(0, 4).letterSpacing(0)])
        #expect(abs(cancelled - plain + 4) <= 0.05)
        let withControl = "ab\u{200E}cd"
        let controlOnly = width(withControl, [SpanStyle(2, 5).letterSpacing(6)])
        #expect(abs(controlOnly - plain) <= 0.05)
        let all = width(withControl, [SpanStyle(0, 7).letterSpacing(4)])
        #expect(abs(all - plain - 12) <= 0.05)
        #expect(!RunTypography.isFormatControl("\u{200D}"))
    }

    @Test func tabStopsAndOwnedReflow() {
        let system = TextSystem()
        let font = style.family(.monospace)
        func width(_ text: String, _ columns: Int) -> Float {
            system.layoutRichWith(text, style: font, options: .init().monoTabColumns(columns)).shaped.size.x
        }
        #expect(abs(width("x\ty", 4) - width("x   y", 4)) < 0.5)
        #expect(abs(width("xx\ty", 8) - width("xx      y", 8)) < 0.5)
        #expect(width("x\ty", 4) < width("x\ty", 8))
        #expect(style.monoTabColumns(-1).monoTabColumns == 1)
        #expect(style.monoTabColumns(1024).monoTabColumns == 255)
        let wrapped = font.lineHeightMode(.fontMetrics).spanStyle(SpanStyle(3, 4).baselineOffset(2))
        let before = system.cachedLayoutCount
        let content = TextMeasure.withLentSystem(system) {
            TextMeasure.contentWidthsWith("one two three", style: wrapped, options: RichLayoutOptions())
        }
        #expect(content.min > 0 && content.min < content.max)
        #expect(system.cachedLayoutCount == before)
    }

    @Test func paragraphCompositionPreservesAuthoredByteOffsetsAndRekeys() {
        let system = TextSystem()
        let strut = TextStyle(size: 12, lineHeight: 44).spanStyles([
            SpanStyle(1, 2).baselineOffset(4), SpanStyle(4, 5).baselineOffset(-3)])
        func layout(_ mode: LineHeightMode) -> ShapedText {
            system.layoutInput(text: "x2\ny2", spans: nil, pills: [], style: strut.lineHeightMode(mode),
                               maxWidth: 240, pixelScale: 1, emitGlyphs: false,
                               request: .init(field: 42, forced: nil, startFlow: .ltr, byLine: true)).shaped
        }
        let plain = layout(.relative)
        #expect(abs(plain.size.y - 88) <= 1)
        let metrics = layout(.fontMetrics)
        #expect(metrics.size.y > 0 && metrics.size.y < 44)
        #expect(metrics.runBaselineDeltaPx(at: 1) == -4)
        #expect(metrics.runBaselineDeltaPx(at: 4) == 3)
    }
}
