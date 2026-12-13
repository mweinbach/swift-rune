import Testing
@testable import Rune

@Suite("Measured widths and reusable line breaks")
struct TextRebreakTests {
    private let cell = "These words wrap at several different widths, including a long_unbroken_label and punctuation."
    private let font = TextStyle(size: 14, weight: 400)

    private func compare(_ a: TextLayoutBox, _ b: TextLayoutBox, using ts: TextSystem) throws {
        let l = a.shaped, r = b.shaped
        try #require(l.lineCount == r.lineCount)
        #expect(l.size == r.size)
        #expect(l.lineBaselinesPx == r.lineBaselinesPx)
        #expect(l.lineAdvancesPx.map(\.widthPx) == r.lineAdvancesPx.map(\.widthPx))
        for i in 0..<r.lineCount {
            #expect(l.lineUTF8Range(at: i) == r.lineUTF8Range(at: i))
            #expect(l.lineOriginXPt(at: i) == r.lineOriginXPt(at: i))
        }
        for start in [0, 6, 12] {
            let range = start..<(cell.utf8.count - 1)
            let expected = ts.selectionRects(in: r, utf8Range: range, pixelScale: b.pixelScale)
            #expect(!expected.isEmpty)
            #expect(ts.selectionRects(in: l, utf8Range: range, pixelScale: a.pixelScale) == expected)
        }
    }

    @Test(arguments: [false, true])
    func intrinsicPairLendsOnlyToAMatchingDisplayScale(_ anywhere: Bool) throws {
        let options = RichLayoutOptions(align: anywhere ? .center : .leading, wrapAnywhere: anywhere)
        let spans = [RichSpan(0..<5).bold()]
        let styles = [SpanStyle(6, 11).letterSpacing(1.25)]
        let ts = TextSystem()
        func widths() -> (min: Float, max: Float) {
            ts.contentWidthsStyled(cell, spans: spans, spanStyles: styles, style: font, options: options)
        }
        func layout(_ system: TextSystem, _ scale: Float, _ width: Float?) -> TextLayoutBox {
            system.layoutRichStyled(cell, spans: spans, spanStyles: styles, style: font,
                                    scale: scale, maxWidth: width, options: options)
        }
        let pair = widths()
        #expect(pair.min == layout(TextSystem(), 1, 0).shaped.size.x)
        #expect(pair.max == layout(TextSystem(), 1, nil).shaped.size.x)
        #expect(widths() == pair)
        #expect(ts.shapedCount == 1 && ts.cachedLayoutCount == 0)
        let scaled = layout(ts, 1.25, 119.25)
        #expect(ts.shapedCount == 2)
        try compare(scaled, layout(TextSystem(), 1.25, 119.25), using: ts)
        let displayed = layout(ts, 1, 117.25)
        #expect(ts.shapedCount == 2)
        try compare(displayed, layout(TextSystem(), 1, 117.25), using: ts)
        #expect(widths() == pair)
        #expect(ts.shapedCount == 2)
    }

    @Test func intrinsicKeyIncludesStyleSpansWrappingAndFontEpoch() {
        let ts = TextSystem()
        let plain = ts.contentWidths(cell, style: font)
        #expect(ts.contentWidths(cell, style: font) == plain)
        #expect(ts.shapedCount == 1)
        _ = ts.contentWidths(cell, style: font.tracking(1))
        _ = ts.contentWidths(cell, spans: [RichSpan(0..<5).bold()], style: font)
        _ = ts.contentWidthsWith(cell, style: font, options: .init(wrapAnywhere: true))
        let styled = ts.contentWidthsStyled(cell, spanStyles: [SpanStyle(0, 5).letterSpacing(2)], style: font)
        #expect(styled.max > plain.max)
        #expect(ts.shapedCount == 5)
        ts.dropShapedLayouts()
        #expect(ts.contentWidths(cell, style: font) == plain)
        #expect(ts.shapedCount == 6)
    }

    @Test func resizeAlternatesReleasedBuffersWithoutMutatingMountedLines() throws {
        let ts = TextSystem()
        func breakAt(_ system: TextSystem, _ width: Float) -> TextLayoutBox {
            system.layoutRichWith(cell, style: font, scale: 1.25, maxWidth: width, options: .init(wrapAnywhere: true))
        }
        var mounted = breakAt(ts, 172)
        var previous: (ObjectIdentifier, UInt64)?
        var oldWidth: Float = 172
        for width: Float in [171, 170, 169, 168, 167, 173, 174] {
            ts.endCommit()
            let revision = mounted.shapeRevision
            let next = breakAt(ts, width)
            #expect(next !== mounted)
            #expect(mounted.shapeRevision == revision)
            if let (id, previousRevision) = previous {
                #expect(id == ObjectIdentifier(next))
                #expect(previousRevision != next.shapeRevision)
            }
            try compare(next, breakAt(TextSystem(), width), using: ts)
            try compare(mounted, breakAt(TextSystem(), oldWidth), using: ts)
            #expect(ts.shapedCount == 1 && ts.cachedLayoutCount == 2)
            previous = (ObjectIdentifier(mounted), revision)
            mounted = next
            oldWidth = width
        }
        ts.supersede(mounted.shapeKey)
        #expect(ts.cachedLayoutCount == 0)
    }

    @Test func layoutsHeldByThreeReadersStayDistinct() throws {
        let ts = TextSystem()
        func get(_ width: Float) -> TextLayoutBox { ts.layoutRich(cell, style: font, maxWidth: width) }
        let a = get(130)
        let revision = a.shapeRevision
        ts.endCommit()
        let b = get(140)
        ts.endCommit()
        let c = get(150)
        #expect(a !== c && b !== c)
        #expect(a.shapeRevision == revision)
        #expect(get(130) === a && get(140) === b)
        try compare(a, TextSystem().layoutRich(cell, style: font, maxWidth: 130), using: ts)
        #expect(ts.cachedLayoutCount == 3)
    }

    @Test func unheldMinimumProbeMovesToDisplayWidthWithinOneCommit() throws {
        let ts = TextSystem()
        func measure() -> (ObjectIdentifier, UInt64) {
            let min = ts.layoutRich(cell, style: font, maxWidth: 0)
            return (ObjectIdentifier(min), min.shapeRevision)
        }
        let (id, revision) = measure()
        let visible = ts.layoutRich(cell, style: font, maxWidth: 160)
        #expect(ObjectIdentifier(visible) == id)
        #expect(visible.shapeRevision != revision)
        #expect(ts.shapedCount == 1 && ts.cachedLayoutCount == 1)
        try compare(visible, TextSystem().layoutRich(cell, style: font, maxWidth: 160), using: ts)
    }

    @Test func restDropsHintsEvenIfDisplayedMapSurvives() {
        let ts = TextSystem()
        let mounted = ts.layoutRich("Still visible", style: font)
        let pair = ts.contentWidths(cell, style: font)
        let capacity = ts.cachedLayoutCapacity
        ts.endCommit()
        ts.rest()
        #expect(ts.cachedLayoutCapacity == capacity)
        #expect(ts.cachedLayoutCount == 1)
        #expect(ts.layoutRich("Still visible", style: font) === mounted)
        let before = ts.shapedCount
        _ = ts.layoutRich(cell, style: font, maxWidth: 160)
        #expect(ts.shapedCount == before + 1)
        #expect(ts.contentWidths(cell, style: font) == pair)
        #expect(ts.shapedCount == before + 2)
    }
    @Test(arguments: [Float(1), 1.25, 2])
    func closeWidthBitsOnEitherSideOfALineBreak(_ scale: Float) throws {
        let rich = [RichSpan(0..<5).bold()]
        for (alignment, spans) in [(TextAlign.leading, [RichSpan]()), (.center, rich), (.justified, rich)] {
            let options = RichLayoutOptions(align: alignment)
            let cold = TextSystem(), warm = TextSystem()
            func shape(_ system: TextSystem, _ width: Float) -> TextLayoutBox {
                system.layoutRichWith(cell, spans: spans, style: font, scale: scale, maxWidth: width, options: options)
            }
            func fresh(_ width: Float) -> TextLayoutBox {
                cold.dropShapedLayouts()
                return shape(cold, width)
            }
            var lo: Float = 1, hi: Float = 2000
            let one = fresh(hi).shaped.lineCount
            for _ in 0..<32 {
                let width = (lo + hi) * 0.5
                if fresh(width).shaped.lineCount > one { lo = width } else { hi = width }
            }
            try #require(hi > lo && hi - lo < 0.1)
            try #require(fresh(lo).shaped.lineCount > fresh(hi).shaped.lineCount)
            let held = shape(warm, lo)
            let displayed = shape(warm, hi)
            try compare(held, fresh(lo), using: warm)
            try compare(displayed, fresh(hi), using: warm)
            #expect(shape(warm, lo) === held && shape(warm, hi) === displayed)
        }
    }
}
