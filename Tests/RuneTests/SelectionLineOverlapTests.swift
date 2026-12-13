import Testing
@testable import Rune

@MainActor
@Suite("Selection rows meet without crossing into adjacent lines or columns")
struct SelectionLineOverlapTests {
    private let prose = String(repeating: "A long passage of text that wraps at every screen size. ", count: 7)

    @Test func positionedLinesInEitherReadingOrder() {
        func boxes(_ lines: [(String, Float, Float)]) -> [[Float]] {
            var rects: [[Float]] = []
            var content = ""
            for (words, origin, top) in lines {
                if !content.isEmpty {
                    content += "\n"
                    rects.append([0, 0, 0, 0])
                }
                for (offset, char) in words.enumerated() {
                    content.append(char)
                    rects.append([origin + Float(offset) * 8, top, 8, 16])
                }
            }
            let page = PositionedText.new(content, rects: rects)
            return page.rangeBoxes(0..<content.utf8.count)
        }
        let forward = boxes([("alpha", 10, 10), ("beta!", 10, 24), ("col2!", 200, 10)])
        #expect(forward == [[10, 10, 40, 15], [10, 25, 40, 15], [200, 10, 40, 16]])
        let reverse = boxes([("lower", 10, 38), ("middl", 10, 24), ("upper", 10, 10), ("col2!", 200, 24)])
        #expect(reverse == [[10, 39, 40, 15], [10, 25, 40, 14], [10, 10, 40, 15], [200, 24, 40, 16]])
    }

    @Test func fractionalLineHeightsTileThroughWrappedAndHardLines() throws {
        let system = TextSystem()
        let scale: Float = 1.5
        for height: Float in [23, 22.4, 12] {
            for string in [prose, prose + "\n" + prose] {
                let shape = system.shape(text: string, style: TextStyle(size: 14.5, lineHeight: height).wrapped(),
                    maxWidth: 220, pixelScale: scale, emitGlyphs: false)
                let query = TextRangeGeometry(shape, system: system, scale: scale)
                let boxes = query.boxes(0..<string.utf8.count, pillBoxes: false)
                try #require(boxes.count >= 5)
                #expect(boxes.count == shape.lineCount)
                for (before, after) in zip(boxes, boxes.dropFirst()) {
                    #expect(before.line + 1 == after.line)
                    #expect(abs(before.rect.y + before.rect.w - after.rect.y) < 0.0001)
                }
                let last = boxes.count - 1
                let single = try #require(query.boxes(shape.lineUTF8Range(at: 0), pillBoxes: false).first)
                let end = try #require(query.boxes(shape.lineUTF8Range(at: last), pillBoxes: false).last)
                #expect(single.rect.y == boxes[0].rect.y)
                #expect(abs(end.rect.y + end.rect.w - boxes[last].rect.y - boxes[last].rect.w) < 0.0001)
            }
        }
    }

    @Test func negativeLeadingClipsOnlyInteriorEdges() throws {
        let system = TextSystem()
        let shape = system.shape(text: "alpha\nbeta\ngamma", style: TextStyle(size: 16, lineHeight: 12),
                                 maxWidth: 140, pixelScale: 1, emitGlyphs: false)
        try #require(shape.lineCount == 3)
        let outerTop = shape.lineTopPt(0) - 2
        let next = shape.lineTopPt(1), end = shape.lineTopPt(2)
        var rects: [SIMD4<Float>] = [SIMD4(0, outerTop, 12, next - outerTop + 3),
            SIMD4(24, outerTop, 8, next - outerTop + 3), SIMD4(0, next - 2, 20, end - next + 6),
            SIMD4(0, end - 2, 40, 16)]
        var clamp = SelectionLineClamp()
        clamp.append(&rects, from: 0, to: 2, line: 0, shaped: shape)
        clamp.append(&rects, from: 2, to: 3, line: 1, shaped: shape)
        clamp.append(&rects, from: 3, to: 4, line: 2, shaped: shape)
        #expect(rects[0] == SIMD4(0, outerTop, 12, next - outerTop))
        #expect(rects[1] == SIMD4(24, outerTop, 8, next - outerTop))
        #expect(rects[2] == SIMD4(0, next, 20, end - next))
        #expect(rects[3] == SIMD4(0, end, 40, 14))
    }

    @Test func projectedColumnsNeverClipThePreviousTrack() throws {
        let system = TextSystem()
        let columns = system.layoutColumns(prose, style: TextStyle(size: 16, lineHeight: 14),
                                            maxWidth: 360, columns: TextColumns(2, 20))
        try #require(columns.columnCount == 2)
        let shape = columns.projected()
        let split = columns.columns[1].lines.lowerBound
        let query = TextRangeGeometry(shape, system: system, scale: 1)
        let all = query.boxes(0..<prose.utf8.count, pillBoxes: false)
        let last = try #require(all.first { $0.line == split - 1 })
        let next = try #require(all.first { $0.line == split })
        let single = try #require(query.boxes(shape.lineUTF8Range(at: split - 1), pillBoxes: false).first)
        #expect(last.rect.x < next.rect.x)
        #expect(last.rect.y > next.rect.y)
        #expect(abs(last.rect.y + last.rect.w - single.rect.y - single.rect.w) < 0.0001)
        #expect(next.rect.w > 0)
    }
}
