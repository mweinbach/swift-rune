import Foundation
import Testing
@testable import Rune

/// Paragraph and cursor checks from rune-text/src/layout/justify_tests.rs.
@MainActor
@Suite struct JustifiedParagraphTests {
    private let prose = "Locking lines while text streams in loses most of total-fit's advantage. Justification needs the whole paragraph, so finished text sets each paragraph with total-fit, and streaming text holds each paragraph until it ends, then reveals it line by line in its final positions. Nothing ever moves. The cost is a second or so of delay per paragraph."
    private let body = TextStyle(size: 14.5, lineHeight: 22).wrapped().justifyTotalFit()

    private struct Line {
        var text: String
        var right: Float
        var spaces: [Float]
    }

    private func lines(_ system: TextSystem, _ layout: ShapedText) -> [Line] {
        func x(_ byte: Int) -> Float {
            system.caretRect(in: layout, utf8Offset: byte, upstream: true, pixelScale: 1).x
        }
        return layout.textTestLines.map { line in
            let text = String(line.text.dropLast(line.text.reversed().prefix { $0 == " " }.count))
            var spaces: [Float] = []
            for (i, byte) in text.utf8.enumerated() where byte == 0x20 {
                let before = line.utf8Start + i
                spaces.append(x(before + 1) - x(before))
            }
            return Line(text: text, right: x(line.utf8Start + text.utf8.count), spaces: spaces)
        }
    }

    private func naturalSpace(_ system: TextSystem) -> Float {
        let layout = system.shape(text: "a b", style: body.justify(), maxWidth: nil, pixelScale: 1)
        return lines(system, layout)[0].spaces[0]
    }

    @Test func softBreaksAreFlushAndLastLineUsesNaturalSpaces() {
        let system = TextSystem(), widths: [Float] = [240, 320, 420, 560]
        let natural = naturalSpace(system)
        for width in widths {
            let layout = system.shape(text: prose, style: body, maxWidth: width, pixelScale: 1)
            let rows = lines(system, layout)
            #expect(rows.count > 2)
            #expect(rows.map(\.text).joined(separator: " ") == prose)
            for line in rows.dropLast() {
                #expect(abs(line.right - width) < 0.6)
                #expect(line.spaces.allSatisfy { $0 >= natural * 0.75 - 0.05 })
            }
            if let last = rows.last {
                #expect(last.right < width)
                #expect(last.spaces.allSatisfy { abs($0 - natural) < 0.05 })
            }
        }
    }

    @Test func fittingAcrossParagraphReducesWorstStretch() {
        let system = TextSystem()
        func worst(_ style: TextStyle) -> Float {
            var maximum: Float = 0
            for width: Float in [260, 300, 340, 380, 420] {
                let layout = system.shape(text: prose, style: style, maxWidth: width, pixelScale: 1)
                for row in lines(system, layout).dropLast() {
                    maximum = max(maximum, row.spaces.max() ?? 0)
                }
            }
            return maximum
        }
        let total = worst(body)
        let greedy = worst(body.justify())
        #expect(total < greedy)
    }

    @Test func hardBreakResetsParagraphAndIndent() {
        let system = TextSystem()
        var style = body
        style.hangingIndent = .points(42)
        let layout = system.shape(text: prose + "\n" + prose, style: style, maxWidth: 320, pixelScale: 1)
        let rows = layout.textTestLines
        let half = rows.count / 2
        #expect(half > 1)
        #expect(rows.prefix(half).map(\.text) == rows.suffix(from: half).map(\.text))
        for (i, row) in rows.enumerated() {
            #expect(abs(row.originX - (i == 0 || i == half ? 0 : 42)) < 0.001)
        }
        for (i, line) in lines(system, layout).enumerated() where i + 1 != half && i + 1 != rows.count {
            #expect(abs(line.right - 320) < 0.6)
        }
    }

    @Test func protectedSpacesAndCursorRoundTrip() throws {
        let system = TextSystem()
        let code = "bun run check"
        let text = prose.replacingOccurrences(of: "whole paragraph", with: code + " whole paragraph")
        let codeStart = text.utf8.distance(from: text.startIndex, to: try #require(text.range(of: code)).lowerBound)
        let target = text.utf8.distance(from: text.startIndex, to: try #require(text.range(of: "paragraph,")).lowerBound)
        var style = body
        style.noWrapRanges = [codeStart..<(codeStart + code.utf8.count)]
        for width: Float in [200, 230, 260, 290, 320] {
            let layout = system.shape(text: text, style: style, maxWidth: width, pixelScale: 1)
            #expect(layout.textTestLines.contains { $0.text.contains(code) })
            let caret = system.caretRect(in: layout, utf8Offset: target, upstream: false, pixelScale: 1)
            let hit = system.hitTestUTF8Offset(in: layout, localX: caret.x + 1, localY: caret.y + 2, pixelScale: 1)
            #expect(hit == target)
        }
    }

    @Test func linkIconAndProtectedCodeKeepFiniteSpaceWidths() throws {
        let system = TextSystem()
        let space = naturalSpace(system)
        let code = "\u{202F}\u{202F}crates/rune-justify/src/solve.rs\u{202F}\u{202F}"
        let link = "the design notes"
        let text = "Finished replies are set with total fit straight away, inline code like \(code) and links such as \(link) kept whole."
        func bytes(_ needle: String) throws -> Range<Int> {
            let match = try #require(text.range(of: needle))
            let start = text.utf8.distance(from: text.startIndex, to: match.lowerBound)
            return start..<(start + needle.utf8.count)
        }
        var style = body
        style.noWrapRanges = try [bytes(code), bytes(link)]
        let icon = BareIcon(SVGIcon(viewBox: 12, paths: ["M1 1H11V11H1Z"]), size: 14)
        let pill = PillChip(try bytes(link), icon: icon, isBare: true, bareGap: 4)
        for pills in [[], [pill]] {
            let layout = system.shape(text: text, pills: pills, style: style, maxWidth: 505, pixelScale: 1)
            let rows = lines(system, layout)
            #expect(rows.contains { $0.text.contains(code) })
            #expect(rows.contains { $0.text.contains(link) })
            for row in rows {
                #expect(row.right <= 505.6)
                #expect((row.spaces.max() ?? 0) < space * 2.5)
            }
            if let last = rows.last {
                #expect(last.spaces.allSatisfy { abs($0 - space) < 0.05 })
            }
        }
    }

    @Test func ineligibleParagraphsRetainGreedyBreaks() {
        let system = TextSystem()
        for sample in ["with\ttabs", "digits ١٢٣", "override \u{202E} words", "isolated \u{2067} words"] {
            #expect(!TotalFit.eligible(sample, style: body))
        }
        var mono = body
        mono.family = .monospace
        #expect(!TotalFit.eligible(prose, style: mono))
        let fitted = system.shape(text: prose, style: mono, maxWidth: 300, pixelScale: 1)
        let greedy = system.shape(text: prose, style: mono.justify(), maxWidth: 300, pixelScale: 1)
        #expect(fitted.textTestLines.map(\.text) == greedy.textTestLines.map(\.text))
    }
}
