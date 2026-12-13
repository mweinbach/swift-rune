import Testing
@testable import RuneJustify

@Suite struct JustifyTests {
    private func paragraph(_ text: String) -> Paragraph {
        Paragraph.fromText(text) { $0.unicodeScalars.reduce(0.0) { $0 + ($1 == " " ? 4 : 8) } }
    }

    @Test func finishesLooseLinesButLeavesLastLineNatural() throws {
        let p = paragraph("aaa bbb ccccccc")
        var options = Options()
        options.tracking = 0
        let result = try solve(p, measure: [70], options: options)
        #expect(result.lines.map(\.end) == [2, 3])
        #expect(result.lines[0].relaxed)
        #expect(result.lines[0].setWidth(p) == 70)
        #expect(result.lines[1].wordSpacing == 0)
        options.mode = .strict
        let strict = try solve(p, measure: [70], options: options)
        #expect(strict.lines[0].residual > 0)
        let tight = try solve(paragraph("aaa bbb"), measure: [50], options: options)
        #expect(tight.lines[0].residual == -1)
    }

    @Test func fixedLineCountsAndRepeatingMeasures() throws {
        let p = paragraph("one two three four five six seven eight")
        var options = Options()
        for count in 1...p.count {
            options.lines = .exactly(count)
            let layout = try solve(p, measure: [50, 90], options: options)
            #expect(layout.lines.count == count)
            #expect(layout.lines.dropFirst().allSatisfy { $0.width == 90 })
            #expect(layout.lines.flatMap { Array($0.start..<$0.end) } == Array(0..<p.count))
        }
        options.lines = .exactly(1000)
        #expect(try solve(p, measure: [90], options: options) == solve(p, measure: [90]))
    }

    @Test func hangingAndInnerSpaces() throws {
        var options = Options()
        options.tracking = 0
        options.hanging = 0.5
        let line = try solve(paragraph("word."), measure: [32], options: options).lines[0]
        #expect(line.residual == -4)
        var p = Paragraph(space: 4)
        p.pushWord(width: 20, characters: 3, inner: 1)
        p.pushGap(width: 8, opportunities: 2)
        p.pushWord(width: 16, characters: 2)
        #expect(p.opportunities(0, 2) == 3)
        #expect(p.natural(0, 2) == 44)
        p.setProtrusions(start: [2, 0], end: [0, 3])
        let fit = try solve(p, measure: [39], options: options)
        #expect(fit.lines[0].residual == 0)
        #expect(fit.lines[0].opening == 2)
        #expect(fit.lines[0].hanging == 3)
    }

    @Test func raggedCount() throws {
        let p = paragraph("Justice picks every break in a paragraph together, so a justified paragraph can need fewer lines than the same text set ragged, which moves everything below it on the page.")
        var options = Options()
        options.tracking = 0
        let free = try solve(p, measure: [320], options: options)
        options.lines = .ragged
        let ragged = try solve(p, measure: [320], options: options)
        #expect(ragged.lines.count == free.lines.count + 1)
        #expect(ragged.lines.allSatisfy { $0.residual == 0 })
    }

    @Test func validationAndEmptyParagraph() throws {
        let empty = try solve(Paragraph(space: 0), measure: [20])
        #expect(empty.lines.isEmpty)
        #expect(throws: Invalid.measure) { try solve(paragraph("ok"), measure: [.nan]) }
        var options = Options()
        options.shrink = 1.1
        #expect(throws: Invalid.policy) { try solve(paragraph("a"), measure: [10], options: options) }
        options.lines = .exactly(0)
        #expect(throws: Invalid.lineCount) { try solve(paragraph("a"), measure: [10], options: options) }
    }

    @Test func matchesRustOnVariableMeasures() throws {
        // Golden partitions and scores from rune-justify at 34a1d599e. Vary
        // space counts and glyph widths independently of the system fonts.
        let cases: [(Int, Mode, LineCount?, [Int], Double)] = [
            (17, .balanced, nil, [3, 5, 7, 10, 12, 13, 16, 18], 117280.33026506864),
            (18, .strict, nil, [3, 6, 8, 11, 14, 17, 19], 54360.75652440073),
            (45, .strict, .exactly(4), [2, 4, 7, 8], 117876.7791495199),
            (72, .strict, .ragged, [1, 3, 5, 7, 9, 11, 13, 15, 16], 272985.83518379385),
            (124, .balanced, .ragged, [2, 3, 4, 6, 8, 10, 11], 458978.05551431107),
        ]
        for (seed, mode, count, breaks, cost) in cases {
            var p = Paragraph(space: 4)
            for word in 0..<(1 + seed % 19) {
                if word > 0 { p.pushGap(width: 4) }
                let width = 8 + (word * word + 3 * seed) % 49
                p.pushWord(width: Double(width), characters: Double(1 + (word + seed) % 7),
                           inner: word % 5 == 3 ? 1 : 0)
            }
            var options = Options()
            options.mode = mode
            options.lines = count
            let measure = [Double(41 + seed % 72), Double(66 + seed % 50)]
            let layout = try solve(p, measure: measure, options: options)
            #expect(layout.lines.map(\.end) == breaks)
            #expect(abs(layout.cost - cost) < 1e-7)
        }
    }
}
