import Testing
@testable import Rune

@MainActor
@Suite struct CertifiedParagraphTests {
    let style = TextStyle(size: 15, lineHeight: 22, wrap: .wrap)
    let red = Color.srgb(1, 0, 0)
    let green = Color.srgb(0, 1, 0)
    let blue = Color.srgb(0, 0, 1)

    @Test func colorProofPreservesLayoutAndRebindsGlyphsAtDocumentOffsets() throws {
        let system = TextSystem()
        let content = "ab\ncd\nef"
        func make(_ ink: Color, previous: TextLayoutBox?) -> TextLayoutBox {
            let spans = CertifiedSpans([RichSpan(0..<2).color(red), RichSpan(3..<6).color(ink)])
            return system.layoutTextCertified(text: content, spans: spans, style: style,
                                              maxWidth: 200, pixelScale: 1.5, emitGlyphs: true,
                                              byParagraph: .ltr, previous: previous)
        }
        resetSpanProofStats()
        let first = make(green, previous: nil)
        let paragraphs = try #require(first.paragraphs)
        let count = system.paragraphState.shapedParagraphs
        let second = make(blue, previous: first)
        #expect(spanProofStats().scanned == 0)
        #expect(paragraphs === second.paragraphs)
        #expect(system.paragraphState.shapedParagraphs == count)
        #expect(first.shaped.size == second.shaped.size)
        #expect(first.shaped.glyphs.map(\.rect) == second.shaped.glyphs.map(\.rect))
        for (box, changed) in [(first, green), (second, blue)] {
            let glyphs = box.shaped.glyphs
            #expect(!glyphs.isEmpty)
            #expect(glyphs.first { $0.utf8Offset == 0 }?.color == red)
            #expect(glyphs.first { $0.utf8Offset == 3 }?.color == changed)
            #expect(glyphs.contains { $0.utf8Offset >= 6 && $0.color == nil })
        }
    }

    @Test func changingMetricsOnlyRekeysTheAffectedParagraph() throws {
        let system = TextSystem()
        let value = "alpha\nmiddle\nlast"
        var spans = CertifiedSpans([RichSpan(6..<12).color(red)])
        let plain = system.layoutTextCertified(text: value, spans: spans, style: style,
                                               maxWidth: 100, pixelScale: 1, byLine: true)
        let before = try #require(plain.paragraphs).paragraphs
        let count = system.paragraphState.shapedParagraphs
        spans[0] = RichSpan(6..<12).size(26).bold().italic().color(blue)
        resetSpanProofStats()
        let rich = system.layoutTextCertified(text: value, spans: spans, style: style, maxWidth: 100,
                                              pixelScale: 1, byLine: true, previous: plain)
        let after = try #require(rich.paragraphs).paragraphs
        #expect(spanProofStats().scanned > 0)
        #expect(before.count == 3 && after.count == 3)
        #expect(before[0].layout === after[0].layout)
        #expect(before[2].layout === after[2].layout)
        #expect(before[1].layout !== after[1].layout)
        #expect(system.paragraphState.shapedParagraphs - count == 1)
        #expect(after[1].widths.x > before[1].widths.x)
        #expect(after[1].layout.shapeKey.layoutSpans?.first?.size == 26)
        let reference = system.layoutText(text: value,
            spans: RichSpanFlattener.flatten(spans, in: value, base: style), style: style,
            maxWidth: 100, pixelScale: 1, byLine: true)
        #expect(reference.shaped.size == rich.shaped.size)
        #expect(reference.shaped.lineCount == rich.shaped.lineCount)
    }

    @Test func localizedDecorationsSurviveMoveAndRebreak() throws {
        let system = TextSystem()
        let content = "plain\nmiddle part\nend"
        func layout(_ text: String, width: Float, previous: TextLayoutBox?) -> TextLayoutBox {
            let n = text.utf8.count - "middle part\nend".utf8.count
            let run = RichSpan(n..<(n + 11)).bg(green).underline(color: red).strikethrough()
            return system.layoutTextCertified(text: text, spans: CertifiedSpans([run]),
                                              style: style, maxWidth: width, pixelScale: 2,
                                              byLine: true, previous: previous)
        }
        let a = layout(content, width: 180, previous: nil)
        let b = layout("prefix\n" + content, width: 180, previous: a)
        let c = layout("prefix\n" + content, width: 60, previous: b)
        for box in [a, b, c] {
            let rows = try #require(box.paragraphs).paragraphs
            let expected = rows[rows.count - 2].y / box.pixelScale
            let line = try #require(box.shaped.underlines.first)
            #expect(line.y >= expected)
            #expect(!box.shaped.strikethroughs.isEmpty)
            let background = try #require(box.shaped.backgrounds.first)
            #expect(background.0.y >= expected - 1 && background.1 == green)
        }
        #expect(c.shaped.lineCount > b.shaped.lineCount)
    }

    @Test func piecesClipAndHashTheSameInkIntervalsWithoutReallocatingScratch() throws {
        let system = TextSystem()
        let content = "@tag alpha beta\nplain line without spans\n\ngamma delta epsilon\nzeta eta theta iota"
        let disjoint = CertifiedSpans([0..<4, 5..<10, 11..<15, 42..<47, 48..<53, 54..<61,
                                       62..<66, 67..<70, 71..<76, 77..<81].enumerated().map { index, range in
            index == 4 ? RichSpan(range) : RichSpan(range).color(index % 2 == 0 ? red : blue)
        })
        let overlapping = CertifiedSpans([RichSpan(0..<60).color(red), RichSpan(5..<25).bold().color(blue),
                                          RichSpan(40..<81).color(green)])
        var scratch: [RichSpan] = []
        let single = system.layoutText(text: content, style: style, maxWidth: 200, pixelScale: 1)
        let whole = try #require(single.documentPieces.first)
        #expect(whole.isWhole)
        #expect(whole.spans(disjoint, into: &scratch) == disjoint.asSlice)
        #expect(scratch.capacity == 0)
        scratch.reserveCapacity(32)
        let address = scratch.withUnsafeBufferPointer { $0.baseAddress }
        let pill = PillChip(0..<4, style: .default)
        let paragraphs = system.layoutTextCertified(text: content, spans: disjoint, pills: [pill],
                                                   style: style, maxWidth: 300, pixelScale: 1, byParagraph: .ltr)
        let pieces = paragraphs.documentPieces
        #expect(pieces.count == 5)
        #expect(pieces.contains { $0.isBlank })
        for piece in pieces {
            for spans in [disjoint, overlapping] {
                let expected: [RichSpan] = spans.compactMap { source in
                    let lo = max(piece.start, source.byteRange.lowerBound)
                    let hi = min(piece.end, source.byteRange.upperBound)
                    guard lo < hi else { return nil }
                    var run = source
                    run.byteRange = (lo - piece.start)..<(hi - piece.start)
                    return run
                }
                #expect(piece.spans(spans) == expected)
                #expect(piece.spans(spans, into: &scratch) == expected)
                var count = 0
                piece.forEachSpanColor(spans) { start, end, color in
                    #expect(start..<end == expected[count].byteRange)
                    #expect(color == expected[count].color)
                    count += 1
                }
                #expect(count == expected.count)
                var actual = Hasher(), reference = Hasher()
                piece.hashSpanColors(spans, into: &actual, mapRange: { ($0 + 1, $1 + 2) }, mapColor: { $0 })
                reference.combine(expected.count)
                for run in expected {
                    reference.combine(run.byteRange.lowerBound + 1)
                    reference.combine(run.byteRange.upperBound + 2)
                    reference.combine(run.color)
                }
                #expect(reference.finalize() == actual.finalize())
            }
        }
        #expect(scratch.withUnsafeBufferPointer { $0.baseAddress } == address)
    }

    @Test func inlineIndicesReturnToDocumentOrderAcrossParagraphs() throws {
        let system = TextSystem()
        let content = "first\nsecond"
        let icon = BareIcon(SVGIcon(viewBox: 12, paths: ["M1 1H11V11H1Z"]), size: 14)
        let chips = [PillChip(6..<12, icon: icon, isBare: true), PillChip(0..<5, icon: icon, isBare: true)]
        let box = system.layoutText(text: content, pills: chips, style: style,
                                    maxWidth: 160, pixelScale: 2, byLine: true)
        #expect(box.documentPieces.count == 2)
        let placed = box.shaped.inlineIcons
        #expect(placed.map(\.pillIndex) == [1, 0])
        #expect(placed.map(\.pill.range) == [0..<5, 6..<12])
        let first = try #require(placed.first)
        let second = try #require(placed.last)
        #expect(first.rect.y < second.rect.y)
    }

    @Test func fixedAndAutomaticDirectionsNeverShareSingleLineGeometry() throws {
        let certified = CertifiedSpans([RichSpan(1..<4).color(red), RichSpan(7..<10).color(green)])
        let neutral = "(123 + 456)"
        for paragraph in [nil, TextFlow.ltr] {
            let system = TextSystem()
            var keys = Set<TextShapeKey>()
            resetSpanProofStats()
            for direction: TextFlow? in [nil, .ltr, .rtl] {
                var requested = style
                requested.direction = direction
                let box = system.layoutTextCertified(text: neutral, spans: certified, style: requested,
                                                      maxWidth: 240, pixelScale: 2, emitGlyphs: true,
                                                      byParagraph: paragraph)
                #expect(box.shaped.glyphs.contains { $0.color == green })
                #expect(box.shapeKey.style.direction == direction)
                #expect(box.shapeKey.layoutSpans == nil)
                keys.insert(box.shapeKey)
            }
            #expect(keys.count == 3)
            #expect(spanProofStats().scanned == 0)
        }
    }

    @Test func tabProjectionAndFontEpochRevalidateEditedSpans() throws {
        let system = TextSystem()
        let text = "a\tb\nabc\nx"
        var spans = CertifiedSpans([RichSpan(2..<3).color(red), RichSpan(4..<7).color(blue)])
        func make(_ previous: TextLayoutBox?) -> TextLayoutBox {
            system.layoutTextCertified(text: text, spans: spans, style: style,
                                       maxWidth: 240, pixelScale: 2, emitGlyphs: true,
                                       byLine: true, previous: previous)
        }
        let plain = make(nil)
        #expect(plain.shaped.glyphs.contains { $0.color == red && $0.utf8Offset == 2 })
        spans.merge([RichSpan(5..<6).bold().underline(color: green)])
        #expect(!spans.proof.isPaintOnly)
        let edited = make(plain)
        let rows = try #require(edited.paragraphs).paragraphs
        #expect(rows[0].layout === plain.paragraphs?.paragraphs.first?.layout)
        #expect(rows[1].layout !== plain.paragraphs?.paragraphs[1].layout)
        #expect(edited.shaped.glyphs.contains { $0.color == blue && $0.utf8Offset == 5 })
        system.invalidateWindowFontFaces()
        let renewed = make(edited)
        let renewedRows = try #require(renewed.paragraphs).paragraphs
        #expect(renewed.shapeKey.fontEpoch != edited.shapeKey.fontEpoch)
        #expect(renewedRows.count == rows.count)
        #expect(zip(renewedRows, rows).allSatisfy { $0.layout !== $1.layout })
        #expect(renewed.shaped.glyphs.map(\.utf8Offset) == edited.shaped.glyphs.map(\.utf8Offset))
        #expect(renewed.shaped.glyphs.map(\.color) == edited.shaped.glyphs.map(\.color))
    }

    @Test func displayMutationDoesNotReuseAnUnrelatedProof() throws {
        let spans = CertifiedSpans([RichSpan(0..<2).color(blue)])
        let original: El<Int> = text("ab\ncd").byLine().spans(spans)
        let initial = try #require(original.richSpans)
        #expect(original.spanProof(for: initial).isPaintOnly)
        var changed = original
        changed.richSpans?[0].weight = 800
        #expect(!changed.spanProof(for: changed.richSpans).isPaintOnly)
        #expect(!original.spanProof(for: changed.richSpans).isPaintOnly)
        #expect(original.spanProof(for: initial).isPaintOnly)
    }
}
