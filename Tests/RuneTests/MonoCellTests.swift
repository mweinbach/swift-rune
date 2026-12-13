// rune-text/src/layout/{mono_cells_tests,mono_features_tests,symbol_spacing}.rs
import Testing
@testable import Rune
#if canImport(CRuneDesktopText)
import CRuneDesktopText
#endif

@Suite("Monospace script cells and symbol spacing")
struct MonoCellTests {
    @Test func wideNarrowAndComplexClusters() {
        for cluster: Character in ["日", "本", "語", "简", "繁", "𠮷", "𠮟", "한", "뷁", "쀍", "あ", "ア",
                                   "Ａ", "　", "。", "\u{1112}\u{1161}\u{11ab}", "🦀", "👨‍👩‍👧‍👦", "🇯🇵", "❤️", "1️⃣"] {
            #expect(MonoCells.count(cluster) == 2, "Double width \(cluster)")
        }
        for cluster: Character in ["ﾊ", "ﾝ", "ｶ", "ｸ", "ﾅ", "｡", "┌", "─", "┬", "┐", "│", "└", "┴", "┘",
                                   "é", "e\u{301}", "≤", "→", "⣿", "⭐\u{fe0e}", "\u{1f1e6}"] {
            #expect(MonoCells.count(cluster) == 1, "Single width \(cluster)")
        }
        for cluster: Character in ["a", " ", "\u{e0b0}", "\u{200b}", "\u{200e}", "\u{301}", "\u{640}",
                                   "ع", "א", "क", "ก", "\u{f1234}", "\u{100020}"] {
            #expect(MonoCells.count(cluster) == nil, "Untouched \(cluster)")
        }
        #expect(MonoCells.tabColumns("\u{2066}") == 0)
        #expect(MonoCells.tabColumns("e\u{0301}") == 1)
        #expect(MonoCells.tabColumns("👨‍👩‍👧‍👦") == 2)
    }

    @Test func centerShiftKeepsBoldAndSpanBits() {
        let font: Float = 24
        for shift: Float in [3.15, 2.65, -1.25, 0.5] {
            let move = MonoCells.encodeShift(shift, fontPx: font)
            #expect(move != 0)
            #expect(move & MonoCells.spanMask == 0)
            #expect(move & 0x8000_0000 == 0)
            let combined = move | 0x8001_0001
            #expect(combined & MonoCells.spanMask == 65537)
            #expect(abs(MonoCells.shiftPx(combined, fontPx: font) - shift) <= font / 512 + 0.0001)
        }
        for bad: Float in [0, 1e-20, .nan, .infinity, -.infinity] {
            #expect(MonoCells.encodeShift(bad, fontPx: font) == 0)
        }
        #expect(MonoCells.encodeShift(3, fontPx: -.infinity) == 0)
        #expect(MonoCells.encodeShift(-3000, fontPx: 2) == MonoCells.shiftMask)
        let adjusted = MonoCells.fit("日", fontPx: font, cellPx: 14.4, advancePx: 24.75,
                                     spacingPx: 0.75, trackingPx: 0.5)
        #expect(abs((adjusted?.advance ?? -1) - 29.8) < 0.001)
        #expect(abs((adjusted?.shift ?? -1) - 2.9) < font / 512)
    }

    @Test func symbolGuardExcludesConnectedBoxDrawing() {
        for ch: Unicode.Scalar in ["─", "│", "┌", "⣿", "a"] { #expect(!SymbolSpacing.guarded(ch)) }
        for ch: Unicode.Scalar in ["≤", "✂", "⌫", "→", "⇈", "\u{20e3}"] { #expect(SymbolSpacing.guarded(ch)) }
        #expect(SymbolSpacing.extra(leftEnd: 3, rightStart: 3.75, smallerFont: 12) == 0)
        #expect(SymbolSpacing.extra(leftEnd: 2, rightStart: 1, smallerFont: 25) == 3)
        #expect(SymbolSpacing.extra(leftEnd: -.infinity, rightStart: 0, smallerFont: 25) == 0)
    }

    @Test func marksExpandEachEdgeIndependentlyAndAvoidOverlays() {
        var m = SymbolSpacing.Marks()
        #expect(m.offset(top: -16, bottom: 3, fontPx: 20, advance: 12) == 0)
        let above = m.offset(top: -20, bottom: -15, fontPx: 20, advance: 0)
        let below = m.offset(top: 2, bottom: 4, fontPx: 20, advance: 0)
        #expect(abs(above + 2.2) < 0.001)
        #expect(abs(below - 2.2) < 0.001)
        #expect(m.offset(top: -8, bottom: -5, fontPx: 20, advance: 0) == 0)
        #expect(m.offset(top: -21, bottom: -19, fontPx: 20, advance: 0) < -4)
        #expect(m.offset(top: 0, bottom: 0, fontPx: 20, advance: 8) == 0)
        #expect(m.offset(top: 2, bottom: 4, fontPx: 20, advance: 0) == 0)
    }

    @Test func retainedOutlinesLandOnceWhenMotionStops() {
        let system = TextSystem()
        system.setFontSmoothing(.windfoil)
        #expect(system.drawsOutlines)
        system.keepOutlineMoving(17)
        #expect(system.outlinePaths.step(node: 17, frame: .resting).0 == .moving)
        system.outlinePaths.beginFrame()
        system.keepOutlineMoving(17)
        system.outlinePaths.beginFrame()
        let landing = system.outlinePaths.step(node: 17, frame: .resting)
        #expect(landing.0 == .landing && landing.1 == [.placeMasks])
        #expect(system.outlinePaths.step(node: 17, frame: .resting).1.isEmpty)
        system.outlinePaths.beginFrame()
        #expect(system.outlinePaths.step(node: 17, frame: .resting).0 == .still)
        system.glyphAtlas.withOutlineStore { $0.setSupport(.masksOnly) }
        #expect(!system.drawsOutlines)
        system.keepOutlineMoving(18)
        #expect(system.outlinePaths.step(node: 18, frame: .resting).0 == .still)
    }

    #if canImport(CRuneDesktopText) && (os(Linux) || os(Windows))
    private func line(_ text: String, scale: Float, style: TextStyle, spans: [TextSpan] = []) throws -> DesktopTextLine {
        var limits: [(Int, TextSpan)] = []
        var end = 0
        for span in spans {
            end += span.text.utf8.count
            limits.append((end, span))
        }
        let styleRuns = RunTypography(text: text, spans: spans, style: style)
        return try #require(DesktopTextLine(text: text, start: 0, style: style, families: ("Inter", "IBM Plex Mono"),
            language: nil, scale: scale, typography: styleRuns, span: { byte in limits.first { $0.0 > byte }?.1 }))
    }

    @Test(arguments: [Float(1), 1.5, 2]) func cjkFallbackUsesTwoCellsAndSingleWidthSymbolsUseOne(_ scale: Float) throws {
        let mono = TextStyle(size: 14).mono()
        let cell = try line("0", scale: scale, style: mono).width
        #expect(abs(cell - 8.4) < 0.01)
        let row = try line("│本語뷁𠮷│ﾊｸ⣿│", scale: scale, style: mono)
        var pen: Float = 0
        for item in row.cells.values.sorted(by: { $0.byte < $1.byte }) {
            let expected: Float = "本語뷁𠮷".contains(item.character) ? 2 * cell : cell
            #expect(abs(item.caret - pen) < 0.01)
            #expect(abs(item.right - item.left - expected) < 0.002)
            pen += expected
        }
        #expect(abs(row.width - cell * 14) < 0.005)
        let center = try line("日", scale: scale, style: mono)
        let glyph = try #require(center.cells[0])
        let raw = rune_desktop_line_metrics(glyph.qualityGlyphSource.handle)
        #expect(abs(glyph.inkShiftPx - (2 * cell * scale - raw.advance) / 2) < 14 * scale / 512 + 0.001)
        let tracked = try line("日│", scale: scale, style: mono.tracking(0.5))
        #expect(abs(tracked.width - 3 * (cell + 0.5)) < 0.005)
    }

    @Test func inlineCodeAndTabsCountGraphemes() throws {
        let style = TextStyle(size: 14)
        let mono = style.mono().monoTabColumns(4)
        let cell = try line("0", scale: 1.5, style: mono).width
        for token in ["日", "日A", "e\u{301}", "👨‍👩‍👧‍👦", "\u{2066}日\u{2069}"] {
            let measured = try line(token + "\tZ", scale: 1.5, style: mono)
            let last = try #require(measured.cells[token.utf8.count + 1])
            #expect(abs(last.left - 4 * cell) < 0.01, "tab in \(token)")
        }
        let tracked = try line("日\tZ", scale: 1.5, style: mono.tracking(0.5))
        let end = try #require(tracked.cells[4])
        #expect(abs(end.left - 4 * (cell + 0.5)) < 0.01)
        let inline = try line("x日y", scale: 1.5, style: style,
                              spans: [TextSpan("x"), TextSpan("日", monospace: true), TextSpan("y")])
        let single = try #require(inline.cells[1])
        #expect(abs(single.advance - 2 * cell) < 0.005)
        let override = try line("x日y", scale: 1.5, style: style.spanStyle(SpanStyle(1, 4).family(.mono)))
        #expect(abs((override.cells[1]?.advance ?? -1) - 2 * cell) < 0.005)
        let proportional = try line("日", scale: 1.5, style: style)
        let natural = try #require(proportional.cells[0])
        let native = rune_desktop_line_metrics(natural.qualityGlyphSource.handle)
        #expect(abs(natural.advance - native.advance / 1.5) < 0.005)
    }

    private func glyph(_ line: DesktopTextLine, at byte: Int) throws -> UInt32 {
        struct Sample { let id: UInt32; let owner: Int32 }
        let cell = try #require(line.cells[byte])
        let source = cell.qualityGlyphSource
        var samples: [Sample] = []
        let ok = withUnsafeMutablePointer(to: &samples) { ptr in
            rune_desktop_line_quality_glyphs(source.handle, ptr) { context, glyph, owner, _, _, _ in
                context!.assumingMemoryBound(to: [Sample].self).pointee.append(.init(id: glyph, owner: owner))
            }
        }
        #expect(ok != 0)
        return try #require(samples.first { source.bytes.contains($0.owner) }?.id)
    }

    @Test func proseFeaturesCannotChangeInlineMonospaceSubstitutions() throws {
        let base = TextStyle(size: 16)
        let plain = try line("a0", scale: 1, style: base.mono())
        let switched = try line("a0", scale: 1, style: base.mono().features("ss01=1,zero=1"))
        #expect(try glyph(plain, at: 0) != glyph(switched, at: 0))
        #expect(try glyph(plain, at: 1) != glyph(switched, at: 1))
        let segments = [TextSpan("30 "), TextSpan("a0", monospace: true), TextSpan(" 30")]
        let authored = base.features("'ss01' 1").spanStyle(SpanStyle(0, 8).feature("zero"))
        let mixed = try line("30 a0 30", scale: 1, style: authored, spans: segments)
        let prose = try line("30", scale: 1, style: base.features("'ss01' 1,'zero' 1"))
        #expect(try glyph(mixed, at: 0) == glyph(prose, at: 0))
        #expect(try glyph(mixed, at: 1) == glyph(prose, at: 1))
        #expect(try glyph(mixed, at: 3) == glyph(plain, at: 0))
        #expect(try glyph(mixed, at: 4) == glyph(switched, at: 1))
        #expect(try glyph(mixed, at: 6) == glyph(prose, at: 0))
        let byStyle = try line("0 0", scale: 1,
            style: base.features("zero=1").spanStyle(SpanStyle(2, 3).family(.mono)))
        #expect(try glyph(byStyle, at: 2) == glyph(plain, at: 1))
    }
    #endif

    #if canImport(CRuneDesktopText) && os(Linux)
    @Test func stackedMarksAreLiftedInTheNativeRunAndMathOperatorsClearTheirNeighbors() throws {
        let font = TextStyle(size: 14).mono()
        for sample in ["a\u{0308}\u{0304}", "\u{00e4}\u{0304}"] {
            let row = try line(sample, scale: 1.5, style: font)
            let cell = try #require(row.cells[0])
            var y: [Float] = []
            let ok = withUnsafeMutablePointer(to: &y) { ptr in
                rune_desktop_line_quality_glyphs(cell.qualityGlyphSource.handle, ptr) { p, _, _, _, y, _ in
                    p!.assumingMemoryBound(to: [Float].self).pointee.append(y)
                }
            }
            try #require(ok != 0 && y.count >= 2)
            #expect(y[1] < y[0] - 2)
        }
        let row = try line("∑∫√∞≠≤≥→", scale: 1.5, style: font)
        var last: Float?
        for cell in row.cells.values {
            var left: Float = 0, right: Float = 0
            let source = cell.qualityGlyphSource
            let ok = rune_linux_symbol_bounds(source.handle, source.bytes.lowerBound, source.bytes.upperBound, &left, &right)
            try #require(ok != 0)
            let origin = row.runOriginPx(for: cell, originX: 0)
            if let last { #expect(last + 0.50 <= origin + left) }
            last = origin + right
        }
    }
    #endif
}
