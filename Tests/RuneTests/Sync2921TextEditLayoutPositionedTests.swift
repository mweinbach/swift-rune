import Foundation
import Testing
@testable import Rune

@Suite("Sync2921TextEdit: PositionedText, SpanMap, BoxDecos, TabularCache, InlineBox & Paragraph Keying")
struct Sync2921TextEditLayoutPositionedTests {

    @Test("PositionedText immutable geometry: 4-stage hit-test, ligature split, 2-col, rangeBoxes, caret, a11yLines")
    func positionedTextGeometryParity() throws {
        // One [x, y, w, h] rect per Unicode scalar in "Hello\nWorld\nfi" (14 scalars).
        // Left column "Hello" at x=10..60, y=10..26; right column "World" at x=120..170, y=10..26;
        // "fi" ligature shares one [10, 30, 20, 16] rect across both 'f' and 'i'!
        let text = "Hello\nWorld\nfi"
        let rects: [[Float]] = [
            [10, 10, 10, 16], // H (0)
            [20, 10, 10, 16], // e (1)
            [30, 10, 10, 16], // l (2)
            [40, 10, 10, 16], // l (3)
            [50, 10, 10, 16], // o (4)
            [0, 0, 0, 0],     // \n (5)
            [120, 10, 10, 16], // W (6)
            [130, 10, 10, 16], // o (7)
            [140, 10, 10, 16], // r (8)
            [150, 10, 10, 16], // l (9)
            [160, 10, 10, 16], // d (10)
            [0, 0, 0, 0],      // \n (11)
            [10, 30, 20, 16],  // f (12) - shared ligature rect
            [10, 30, 20, 16],  // i (13) - shared ligature rect
        ]
        let pt = PositionedText.new(text, rects: rects)
        #expect(!pt.isEmpty)
        let geom = pt.geometry
        #expect(geom.text == text)
        #expect(!geom.a11yLines().isEmpty)

        // Direct hit inside 'e' (x=21..29 -> near left gives 1, near right gives 2).
        let hitLeftE = pt.hit(x: 21, y: 18)
        #expect(hitLeftE.caretByte == 1)
        let hitRightE = pt.hit(x: 29, y: 18)
        #expect(hitRightE.caretByte == 2)

        // Ligature subdivision on "fi" (x=10..30, split at x=20).
        let hitF = pt.hit(x: 12, y: 38)
        #expect(hitF.caretByte == 12)
        let hitMidFi = pt.hit(x: 20, y: 38)
        #expect(hitMidFi.caretByte == 13)
        let hitAfterFi = pt.hit(x: 29, y: 38)
        #expect(hitAfterFi.caretByte == 14)

        // Range boxes over "ello" merge into a single horizontal box.
        let boxes = pt.rangeBoxes(1..<5)
        #expect(boxes.count == 1)
        #expect(abs(boxes[0][0] - 20) < 0.01)
        #expect(abs(boxes[0][2] - 40) < 0.01)

        // Caret & lineEdge.
        let caretAtH = try #require(pt.caret(at: 0))
        #expect(abs(caretAtH[0] - 10) < 0.01)
        #expect(pt.lineEdge(at: 2, end: false) == 0)
        #expect(pt.lineEdge(at: 2, end: true) == 5)
    }

    @Test("SpanMap O(N) fast path, O(N log N) overlap flattening (later wins), and >65,536 colored spans")
    func spanMapAndLargeSpanCounts() {
        // Overlapping intervals: later wins.
        let map = SpanMap<Int>([
            (0..<10, 1),
            (3..<7, 2),
            (5..<12, 3),
        ])
        #expect(map.value(at: 0) == 1)
        #expect(map.value(at: 2) == 1)
        #expect(map.value(at: 3) == 2)
        #expect(map.value(at: 4) == 2)
        #expect(map.value(at: 5) == 3)
        #expect(map.value(at: 11) == 3)
        #expect(map.value(at: 12) == nil)

        // Monotonic cursor and backwards jump (bidi order).
        var cursor = 0
        #expect(map.value(at: 1, cursor: &cursor) == 1)
        #expect(map.value(at: 6, cursor: &cursor) == 3)
        #expect(map.value(at: 4, cursor: &cursor) == 2)

        // Widen check (#1540 / 458bf3026): >65,536 disjoint colored spans without UInt16 overflow.
        let count = 70_000
        let bigRanges: [(Range<Int>, Int)] = (0..<count).map { i in (i..<(i + 1), i) }
        let bigMap = SpanMap<Int>(bigRanges)
        #expect(bigMap.count == count)
        #expect(bigMap.value(at: 0) == 0)
        #expect(bigMap.value(at: 65_536) == 65_536)
        #expect(bigMap.value(at: 69_999) == 69_999)
    }

    @Test("BoxDecorations SpanBox, PaintedDeco.withCorners, overlineDecorations, strikeDecorations")
    func boxDecosAndOverlineParity() {
        let box = SpanBox()
            .bg(Color(r: 0.1, g: 0.2, b: 0.3, a: 1.0))
            .border(Color(r: 0.5, g: 0.5, b: 0.5, a: 1.0), width: 1.0)
            .padX(4.0)
            .radius(6.0)
        #expect(box.isPainted)
        let baseDeco = Deco(rect: SIMD4(10, 20, 40, 16), color: .white, radius: 4.0)
        let painted = PaintedDeco.withCorners(deco: baseDeco, ring: nil, corners: [4, 0, 0, 4], byte: 0)
        #expect(painted.corners == [4, 0, 0, 4])

        // SpanBox decorations across a shaped line.
        let ts = TextSystem()
        let shaped = ts.shape(text: "hello world", style: TextStyle(size: 14), maxWidth: nil, pixelScale: 2.0, emitGlyphs: false)
        let run = SpanBoxRun(0..<5, style: box)
        let decos = BoxDecorations.spanBoxDecorations(
            in: shaped,
            textSystem: ts,
            spanBoxes: [run],
            fontSize: 14,
            scale: 2.0
        )
        #expect(!decos.isEmpty)

        // Overline & strike decorations.
        let over = TextDecorations.overlineDecorations(
            in: shaped,
            textSystem: ts,
            ranges: [(start: 0, end: 5, color: .white)],
            defaultColor: .white,
            fontSize: 14,
            scale: 1.0
        )
        #expect(over.count == 1)

        let strike = TextDecorations.strikeDecorations(
            in: shaped,
            textSystem: ts,
            ranges: [(start: 0, end: 5, color: .white)],
            defaultColor: .white,
            fontSize: 14,
            scale: 1.0
        )
        #expect(strike.count == 1)
    }

    @Test("TabularCache lazy 2-step activation, De Bruijn length 102, and TabularTableVerifier fail-closed")
    func tabularCacheAndTableVerifier() {
        #expect(TabularCache.deBruijnDigits.utf8.count == 102)

        // Fail-closed on truncated/invalid SFNT bytes.
        #expect(!TabularTableVerifier.verifyRunTables(fontData: Data([0, 1, 2]), digitGlyphIDs: [1, 2]))
        #expect(!TabularTableVerifier.verifyRunTables(fontData: Data(), digitGlyphIDs: [1], hasFracOrDligFeature: true))

        // Non-zero-based Data slice with SFNT `kern` table: must not trap and detects digit kern pair.
        var sfnt = Data()
        sfnt.append(contentsOf: [0, 1, 0, 0, 0, 1, 0, 16, 0, 0, 0, 0]) // sfnt header: 1 table
        // Table record: tag "kern", checksum 0, offset 28, length 24
        sfnt.append(contentsOf: Array("kern".utf8))
        sfnt.append(contentsOf: [0, 0, 0, 0, 0, 0, 0, 28, 0, 0, 0, 24])
        // Format-0 kern table: version=0, nTables=1, subtable version=0, length=20, coverage=0x0001, nPairs=1, searchRange/entrySel/rangeShift=0, pair (left=5, right=6, value=-10)
        sfnt.append(contentsOf: [
            0, 0, 0, 1,
            0, 0, 0, 20, 0, 1,
            0, 1, 0, 0, 0, 0, 0, 0,
            0, 5, 0, 6, 0xFF, 0xF6,
        ])
        let prefixed = Data([0xAA, 0xBB, 0xCC, 0xDD]) + sfnt
        let sliced = prefixed[4...] // non-zero startIndex!
        #expect(sliced.startIndex == 4)
        #expect(!TabularTableVerifier.verifyRunTables(fontData: sliced, digitGlyphIDs: [5, 7]))
        #expect(TabularTableVerifier.verifyRunTables(fontData: sliced, digitGlyphIDs: [10, 11]))

        // PositionedTextGeometry.rangeBoxes selecting leading non-visual chars before firstVisual must not trap.
        let leadingZeroWidth = PositionedTextGeometry(
            text: "\u{200B}\u{200B}AB",
            rects: [
                [0, 0, 0, 0],     // leading non-visual ZWSP
                [0, 0, 0, 0],     // leading non-visual ZWSP
                [10, 0, 10, 14],  // 'A' (firstVisual = 2)
                [20, 0, 10, 14],  // 'B'
            ]
        )
        #expect(leadingZeroWidth.rangeBoxes(0..<3).isEmpty)
        #expect(leadingZeroWidth.rangeBoxes(0..<6).isEmpty)
        #expect(leadingZeroWidth.rangeBoxes(6..<8).count == 1)

        // TabularCache key + 2-step activation with monospace style.
        let ts = TextSystem()
        let style = TextStyle(size: 14).mono().tabularNums()
        #expect(style.isTabularNums)
        let cache = TabularCache()
        #expect(TabularKey.from(text: "abc", style: style, scale: 1.0) == nil) // no digits
        #expect(TabularKey.from(text: "FPS: 60", style: style, scale: 1.0) != nil)

        // Step 1: observes first value (returns nil).
        let first = cache.lookupOrVerify(text: "FPS: 60", style: style, scale: 1.0, textSystem: ts)
        #expect(first == nil)
        #expect(cache.count == 1)

        // Step 2: second distinct value with same digit mask verifies and returns TabularGlyphs.
        let second = cache.lookupOrVerify(text: "FPS: 59", style: style, scale: 1.0, textSystem: ts)
        if var glyphs = second {
            let id1 = glyphs.valueID
            let updated = glyphs.updateIfSameTemplate(glyphs.template, text: "FPS: 42")
            #expect(updated)
            #expect(glyphs.valueID != id1)
            #expect(glyphs.digits == [4, 2])
        }
    }

    @Test("InlineBox alignment, measureInline, asciiMetrics, TextLink.href, TextHighlight.radius/vpad, InlineIcon.label/help")
    func inlineBoxLinkHighlightAndParagraphKeying() {
        let box = InlineBox(width: 20, height: 12, align: .middle)
        let topY = box.resolvedTopY(baseline: 20, ascent: 14, descent: 4, xHeight: 8, lineTop: 6, lineHeight: 18)
        #expect(topY.isFinite)

        let measured = TextMeasure.measureInline(
            "hello world",
            inlineBoxes: [InlineBoxRun(offset: 5, box: box)],
            style: TextStyle(size: 14),
            maxWidth: 200
        )
        #expect(measured.size.x > 0 && measured.size.y > 0)
        #expect(measured.boxes.count == 1)

        let link = TextLink(0..<4, id: "doc-42").href("https://example.com/42")
        #expect(link.href == "https://example.com/42")
        #expect(link.resolvedHref == "https://example.com/42")
        let directURL = TextLink(0..<4, id: "https://rune.dev")
        #expect(directURL.resolvedHref == "https://rune.dev")

        let hi = TextHighlight(0..<5, bg: .white).radius(6.0).vpad(2.5)
        #expect(hi.radius == 6.0)
        #expect(hi.vpad == 2.5)

        let icon = InlineIcon.glyph(SVGIcon(paths: ["M0 0L10 10"])).label("Warning").help("Check input")
        #expect(icon.label == "Warning")
        #expect(icon.help == "Check input")
        #expect(icon.label("").label == nil)

        // ParagraphKeying.boundBySpans narrows prefix/suffix to changed span range (#2512).
        let oldSpans = [
            ParagraphLayoutSpan(start: 0, end: 5, attrKey: 1),
            ParagraphLayoutSpan(start: 10, end: 15, attrKey: 2),
            ParagraphLayoutSpan(start: 20, end: 25, attrKey: 3),
        ]
        let newSpans = [
            ParagraphLayoutSpan(start: 0, end: 5, attrKey: 1),
            ParagraphLayoutSpan(start: 10, end: 15, attrKey: 99), // changed attrKey
            ParagraphLayoutSpan(start: 20, end: 25, attrKey: 3),
        ]
        let (pref, suf) = ParagraphKeying.boundBySpans(
            oldSpans: oldSpans, oldDisjoint: true, oldLen: 30,
            newSpans: newSpans, newDisjoint: true, newLen: 30,
            prefix: 30, suffix: 30
        )
        #expect(pref == 10)
        #expect(suf == 15) // 30 - 15

        // BidiPrimaryCaret & TextFormatControls.
        #expect(TextFormatControls.shouldSkipLetterSpacing("\u{200D}"))
        #expect(TextFormatControls.shouldSkipLetterSpacing("\u{2066}"))
        #expect(!TextFormatControls.shouldSkipLetterSpacing("A"))
    }
}
