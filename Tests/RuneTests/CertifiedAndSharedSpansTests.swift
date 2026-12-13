import Testing
@testable import Rune

@Suite("Producer-certified rich text")
struct CertifiedAndSharedSpansTests {
    @Test func incrementalProofMutationAndRecertification() {
        resetSpanProofStats()
        var spans = CertifiedSpans(capacity: 100)
        #expect(MemoryLayout<SpanProof>.size == 1)
        #expect(spans.isPaintOnlyAndDisjoint)
        spans.push(RichSpan(0..<2).color(.black))
        spans.push(RichSpan(3..<5).color(.white))
        #expect(spans.isPaintOnlyAndDisjoint)
        #expect(spans.resolveLayoutSpans().spans.isEmpty)
        #expect(spanProofStats().classified == 2)
        #expect(spanProofStats().scanned == 0)
        let original = spans
        spans[1] = spans[1].bold()
        #expect(spans.proof == .uncertified)
        #expect(original.isPaintOnlyAndDisjoint)
        #expect(spans.recertify().isSortedDisjoint)
        #expect(!spans.isPaintOnly)
        let layout = spans.resolveLayoutSpans()
        #expect(layout.disjoint && layout.layoutDisjoint)
        #expect(layout.spans == [spans[1]])
        #expect(spanProofStats().scanned == 2)
        #expect(spanProofStats().allocated == 1)
        spans.push(RichSpan(1..<3).underline())
        #expect(!spans.isSortedDisjoint)
        #expect(!spans.resolveLayoutSpans().layoutDisjoint)
        spans.truncate(1)
        #expect(spans.proof == .uncertified)
        #expect(spans.recertify().isPaintOnlyAndDisjoint)
        spans.shrinkToFit()
        #expect(spans.isPaintOnlyAndDisjoint)
        spans.withMutableSpans { $0.removeAll() }
        #expect(spans.proof == .uncertified)
        spans.clear()
        #expect(spans.isPaintOnlyAndDisjoint)
    }

    @Test func rebasingRetainsOnlySurvivingEdges() {
        var spans = CertifiedSpans([0..<2, 1..<4, 1..<8, 2..<5, 4..<9, 6..<11, 8..<8].map(RichSpan.init))
        spans.replaceByteRange(2..<6, newLen: 1)
        #expect(spans.proof == .uncertified)
        #expect(spans.map(\.byteRange) == [0..<2, 1..<2, 1..<5, 3..<6, 3..<8])
        spans.recertify()
        spans.remapRanges { a, b in (a + 1, b + 1) }
        #expect(spans.proof == .uncertified)
        #expect(spans[0].byteRange == 1..<3)
        spans.replaceByteRange(2..<2, newLen: 2)
        #expect(spans[0].byteRange == 1..<5)
        #expect(spans[1].byteRange == 4..<5)
    }

    @Test func sweepPreservesLaterDeclarationsAndUnicodeScalarBoundaries() {
        var spans = CertifiedSpans([RichSpan(2..<8).bold().color(.white)])
        spans.merge([RichSpan(0..<5).color(.black), RichSpan(1..<1)])
        #expect(spans.proof == .uncertified)
        #expect(spans.map(\.byteRange) == [0..<2, 2..<5, 5..<8])
        #expect(spans[1].color == .black && spans[1].weight == 700)
        #expect(spans[2].color == .white)
        let content = "e\u{301}🦊Z"
        let runs = RichSpanFlattener.flatten([RichSpan(1..<6).bold()], in: content, base: TextStyle())
        #expect(runs.map(\.text) == ["e", "\u{301}", "🦊Z"])
        #expect(runs.map(\.text).joined().utf8.elementsEqual(content.utf8))
    }

    @Test func sharedStaticAndEditableSpansDetachAndPreservePills() {
        struct Model { var edit: TextEdit }
        let original = SharedSpans.fromShared([RichSpan(0..<3).color(.black)])
        var edited = original
        edited[0].color = .white
        #expect(!edited.isShared && original.isShared)
        #expect(original[0].color == .black)
        let element: El<Model> = rich("one two", original)
        #expect(element.sharedSpans.asShared == original.asSlice)
        let pill = element.pill(4..<7).spansShared(original)
        #expect(!pill.sharedSpans.isShared)
        #expect(pill.pillChips.count == 1)
        let overlap = element.spansShared([RichSpan(0..<5).bold(), RichSpan(1..<6).italic()])
        #expect(!overlap.sharedSpans.isShared)
        #expect(overlap.richSpans?.contains { $0.italic && $0.weight == 700 } == true)
        let input = textInput(key: "edit", \Model.edit).spansShared(original)
        #expect(input.inputDecorations == original.asSlice)
        #expect(!input.sharedSpans.isShared)
        #expect(input.spans(edited.asSlice).inputDecorations == edited.asSlice)
    }

    @Test func shapeKeysIgnoreProvenInkAndMatchUncertifiedGeometry() {
        let style = TextStyle(size: 15)
        let spans = CertifiedSpans([RichSpan(0..<3).color(.black), RichSpan(4..<7).color(.white)])
        let key = TextShapeKey(authText: "one two", spans: spans, pills: [], style: style, pixelScale: 1,
                               fontEpoch: 1, languageTag: nil, maxWidth: nil)
        let plain = TextShapeKey(authText: "one two", spans: nil, pills: [], style: style, pixelScale: 1,
                                 fontEpoch: 1, languageTag: nil, maxWidth: nil)
        #expect(key == plain)
        #expect(key.spans?.first?.color == .black)
        let system = TextSystem()
        let runs = RichSpanFlattener.flatten(spans.asSlice, in: "one two", base: style)
        let shaped = system.shape(text: "one two", spans: spans, style: style, maxWidth: nil, pixelScale: 1)
        let baseline = system.shape(text: "one two", spans: runs, style: style, maxWidth: nil, pixelScale: 1)
        #expect(shaped.size == baseline.size)
    }
}
