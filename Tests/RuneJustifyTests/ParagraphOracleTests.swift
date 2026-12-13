import Testing
@testable import RuneJustify

/// Exhaust every partition of each short sample. This implementation
/// measures the actual row string, independently of the solver's prefix
/// sums, candidate pruning and dynamic-programming tables.
@Suite("Paragraph break optimum")
struct ParagraphOracleTests {
    private struct Generator {
        var seed: UInt32

        mutating func next() -> Double {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            return Double(seed) / 4_294_967_296
        }
        mutating func below(_ n: Int) -> Int { Int(next() * Double(n)) }

        mutating func paragraph(minimum: Int, longest: Int, quotes: Bool, ends: [String]) -> [String] {
            let count = minimum + below(8)
            return (0..<count).map { _ in
                let quote = quotes && next() < 0.2 ? "“" : ""
                let word = String(repeating: "w", count: 1 + below(longest))
                return quote + word + ends[below(ends.count)]
            }
        }
    }

    private func measure(_ text: String) -> Double {
        text.unicodeScalars.reduce(0) { $0 + ($1 == " " ? 4 : 8) }
    }

    private func exhaustive(
        _ words: [String], _ p: Paragraph, _ widths: [Double], _ policy: Options, count: Int?
    ) -> Double {
        let o = policy
        func cube(_ n: Double) -> Double { n * n * n }
        var best = Double.infinity
        func visit(_ start: Int, _ total: Double, _ previous: Int, _ line: Int, emergency: Bool) {
            if start == words.count {
                if count == nil || count == line { best = min(best, total) }
                return
            }
            let width = widths[min(line, widths.count - 1)]
            for end in (start + 1)...words.count {
                let text = words[start..<end].joined(separator: " ")
                let natural = measure(text)
                let suffix = text.reversed().prefix { ".,;:!?…’”'\"".contains($0) }
                let quote = text.prefix(1).filter { "“‘\"'«‹".contains($0) }
                let opening = p.startProtrusions.map { $0[start] * o.protrusion } ?? measure(quote) * o.opening
                let closing = max(measure(String(suffix)) * o.hanging, (p.endProtrusions?[end - 1] ?? 0) * o.protrusion)
                let target = width + closing + opening
                let delta = end == words.count && natural <= target ? 0 : target - natural
                let gaps = Double(end - start - 1)
                let characters = Double(text.unicodeScalars.count)
                let spacing = p.space * (delta < 0 ? o.shrink : o.stretch)
                let capacity = gaps * spacing + characters * o.tracking
                let ratio = capacity == 0 ? 0 : min(1, abs(delta) / capacity)
                let sign: Double = delta > 0 ? 1 : (delta < 0 ? -1 : 0)
                let signed = capacity != 0 ? delta / capacity : (delta == 0 ? 0 : sign * .infinity)
                let fitness = signed < -0.5 ? 0 : (signed <= 0.5 ? 1 : (signed <= 1 ? 2 : 3))
                var residual = delta - sign * ratio * capacity
                var cost = 1 + 100 * cube(ratio)
                if o.mode == .balanced {
                    cost = 1 + 100 * cube(ratio + abs(residual) / max(capacity, gaps * p.space, p.space))
                    if gaps > 0 {
                        let before = sign * ratio * spacing
                        let after = max(-p.space * o.shrink, before + residual / gaps)
                        residual -= (after - before) * gaps
                    }
                }
                if emergency && delta > 0 {
                    let extra = min(width * o.emergencyStretch, gaps * p.space)
                    cost = 1 + 100 * cube(delta / max(p.space, capacity + extra))
                }
                if o.mode == .balanced && o.emergencyStretch > 0 && !emergency
                    && (delta > capacity * 1.2599210498948732 + 0.01 || abs(residual) > 0.01) {
                    continue
                }
                if delta < 0 { cost = 1 + (cost - 1) * o.compressionPenalty }
                if abs(residual) > 0.01 {
                    cost += o.mode == .balanced && residual < 0
                        ? 1e6 + 1e4 * residual * residual : 10_000 + 100 * residual * residual
                }
                if end == words.count && start > 0 {
                    let deficit = max(0, width * o.lastLine - natural)
                    let flex = gaps * p.space * o.stretch + characters * o.tracking
                    switch o.ending {
                    case .soft: cost += o.widowPenalty * (deficit / width) * (deficit / width)
                    case .fit:
                        cost += o.widowPenalty / 300 * min(100 * cube(deficit / max(p.space, flex)), 10_000)
                    }
                }
                if start > 0 && abs(fitness - previous) > 1 { cost += o.adjacentPenalty }
                visit(end, total + cost, fitness, line + 1, emergency: emergency)
            }
        }
        visit(0, 0, 1, 0, emergency: false)
        if best == .infinity { visit(0, 0, 1, 0, emergency: true) }
        return best
    }

    private func check(
        _ words: [String], _ widths: [Double], _ options: Options, id: Int,
        protrusions: Bool = false, count: Int? = nil
    ) throws {
        let text = words.joined(separator: " ")
        var paragraph = Paragraph.fromText(text, measure: measure)
        if protrusions {
            paragraph.setProtrusions(
                start: words.indices.map { Double($0 % 3) * 1.7 },
                end: words.indices.map { Double($0 % 2) * 2.1 })
        }
        var policy = options
        if let count { policy.lines = .exactly(count) }
        let layout = try solve(paragraph, measure: widths, options: policy)
        let expected = exhaustive(words, paragraph, widths, options, count: count)
        #expect(abs(layout.cost - expected) < 5e-6 * max(1, abs(layout.cost)), "case \(id)")
        if let count { #expect(layout.lines.count == count) }
        let joined = layout.lines.flatMap { words[$0.start..<$0.end] }.joined(separator: " ")
        #expect(joined == text)
        for (i, line) in layout.lines.enumerated() {
            #expect(line.width == widths[min(i, widths.count - 1)])
            #expect(abs(line.tracking) <= options.tracking + 1e-9)
            #expect(line.wordSpacing >= -paragraph.space * options.shrink - 1e-9)
            if options.mode == .strict {
                #expect(line.wordSpacing <= paragraph.space * options.stretch + 1e-9)
            } else if !line.last && line.end - line.start > 1 {
                #expect(line.residual <= 1e-9)
            }
            let target = line.width + line.hanging + line.opening
            if !line.last || line.natural > target {
                #expect(abs(line.setWidth(paragraph) + line.residual - target) < 5e-6 * max(1, target))
            }
        }
    }

    @Test func constantMeasuresAcrossBothModes() throws {
        var random = Generator(seed: 42)
        for id in 0..<500 {
            let words = random.paragraph(minimum: 2, longest: 14, quotes: true, ends: ["", "", ".", ",", ".”"])
            let widths = [20 + Double(random.below(300))]
            var o = Options()
            o.ending = id.isMultiple(of: 2) ? .fit : .soft
            o.emergencyStretch = id.isMultiple(of: 3) ? 0 : random.next() * 0.2
            o.opening = random.next()
            o.stretch = random.next() * 2
            o.shrink = random.next()
            o.tracking = id.isMultiple(of: 10) ? 10 : random.next()
            o.compressionPenalty = random.next() * 4
            o.hanging = random.next()
            o.lastLine = random.next()
            o.widowPenalty = random.next() * 3000
            for mode in [Mode.strict, .balanced] {
                o.mode = mode
                try check(words, widths, o, id: id, protrusions: id.isMultiple(of: 3))
            }
        }
    }

    @Test func varyingMeasures() throws {
        var random = Generator(seed: 7)
        for id in 0..<200 {
            let words = random.paragraph(minimum: 3, longest: 12, quotes: true, ends: ["", "", ".", ","])
            let widths = (0...random.below(4)).map { _ in 30 + Double(random.below(200)) }
            var o = Options()
            o.mode = id.isMultiple(of: 2) ? .balanced : .strict
            o.emergencyStretch = id.isMultiple(of: 3) ? 0 : random.next() * 0.2
            o.stretch = random.next() * 2
            o.shrink = random.next()
            o.tracking = random.next()
            o.opening = random.next()
            o.hanging = random.next()
            o.lastLine = random.next()
            o.widowPenalty = random.next() * 2000
            o.adjacentPenalty = id.isMultiple(of: 4) ? 0 : 100
            try check(words, widths, o, id: id)
        }
    }

    @Test func exactLineCounts() throws {
        var random = Generator(seed: 11)
        for id in 0..<300 {
            let words = random.paragraph(minimum: 2, longest: 12, quotes: false, ends: ["", "", ".", ","])
            let widths = id.isMultiple(of: 3)
                ? (0...random.below(3)).map { _ in 30 + Double(random.below(200)) }
                : [30 + Double(random.below(250))]
            let count = 1 + random.below(words.count)
            var o = Options()
            o.mode = id.isMultiple(of: 2) ? .balanced : .strict
            o.emergencyStretch = id.isMultiple(of: 4) ? 0 : random.next() * 0.2
            o.stretch = random.next() * 2
            o.shrink = random.next()
            o.tracking = random.next()
            o.lastLine = random.next()
            o.adjacentPenalty = id.isMultiple(of: 5) ? 0 : 100
            try check(words, widths, o, id: id, count: count)
        }
    }

    @Test func splitASCIIWhitespaceByScalar() {
        let p = Paragraph.fromText("one\r\ntwo \u{301}three\u{B}four", measure: measure)
        #expect(p.count == 3)
        #expect(p.natural(0, 1) == 24 && p.natural(1, 2) == 24)
        #expect(p.natural(2, 3) == 88)
        #expect(p.characters(2, 3) == 11)
    }
}
