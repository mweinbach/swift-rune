import Rune
import Testing
@testable import RuneKit

@Suite("Compact diff highlighting")
struct DiffPackedChunkTests {
    private func state(_ code: String, highlighter: SyntaxHighlighter = .builtin) -> DiffState {
        var diff = DiffState(files: [FileDiff.fromTexts(path: "lib.rs", old: code, new: code)])
        diff.setHighlighter(highlighter)
        return diff
    }

    @Test func packedKindsAndColorsRoundTripAndEvictByByteBudget() throws {
        #expect(MemoryLayout<PackedChunkRun>.stride == 12)
        #expect(ChunkCache.defaultMaxBytes == 3 << 19)
        let first = String(repeating: "a", count: Syntax.count)
        let code = first + "\nalpha beta gamma\n"
        let secondStart = first.utf8.count + 1
        let a = Color(r: 0.91, g: 0.27, b: 0.43)
        let b = Color(r: 0.12, g: 0.68, b: 0.85, a: 0.75)
        let kinds = Syntax.allCases.enumerated().map {
            SyntaxHighlight(range: $0.offset..<($0.offset + 1), paint: .kind($0.element))
        }
        let colors = [
            SyntaxHighlight(range: 0..<5, paint: .color(a)),
            SyntaxHighlight(range: 6..<10, paint: .color(b)),
            SyntaxHighlight(range: 11..<16, paint: .color(a))
        ]
        let highlighter = SyntaxHighlighter { _, _ in
            kinds + colors.map {
                let start = $0.range.lowerBound + secondStart
                let end = $0.range.upperBound + secondStart
                return SyntaxHighlight(range: start..<end, paint: $0.paint)
            }
        }
        let diff = state(code, highlighter: highlighter)
        #expect(diff.highlights(file: 0, side: .new, line: 1) == kinds)
        #expect(diff.highlights(file: 0, side: .new, line: 2) == colors)
        let chunk = try #require(diff.highlightCache.cachedChunk(
            file: 0, side: .new, chunk: 0, highlighterId: highlighter.id
        ))
        #expect(chunk.starts.count == 129)
        #expect(chunk.runs.count == Syntax.count + 3)
        #expect(chunk.customColors == [a, b])
        let expected = DiffHighlightChunk.headerBytes + 129 * 4 + (Syntax.count + 3) * 12 + 2 * 16
        #expect(chunk.bytes == expected)
        #expect(diff.highlightCache.bytes == expected)
        var cache = ChunkCache(maxEntries: 512, maxBytes: expected * 2)
        for c: UInt32 in 0..<5 {
            cache.insert(ChunkKey(file: 0, side: .new, chunk: c), chunk)
        }
        #expect(cache.count == 2)
        #expect(cache.bytes == expected * 2)
        #expect(!cache.contains(ChunkKey(file: 0, side: .new, chunk: 2)))
        #expect(cache.contains(ChunkKey(file: 0, side: .new, chunk: 3)))
        #expect(cache.contains(ChunkKey(file: 0, side: .new, chunk: 4)))
    }

    @Test func largePaletteAndMultilineRunsUsePaletteIndicesAndLocalByteRanges() throws {
        let first = String(repeating: "a", count: 48)
        let second = String(repeating: "b", count: 48)
        let code = first + "\n" + second + "\n/* alpha\n\nbeta */\n"
        let palette = (0..<48).map { Color(r: Float($0) / 48, g: 0.5, b: 0.25) }
        let colors = palette.enumerated().map {
            SyntaxHighlight(range: $0.offset..<($0.offset + 1), paint: .color($0.element))
        }
        let highlighter = SyntaxHighlighter { _, _ in
            var runs = colors
            for (i, color) in palette.enumerated() {
                runs.append(SyntaxHighlight(range: (i + 49)..<(i + 50), paint: .color(color)))
            }
            runs.append(SyntaxHighlight(range: 98..<115, paint: .kind(.comment)))
            return runs
        }
        let diff = state(code, highlighter: highlighter)
        for line: UInt32 in [1, 2] {
            #expect(diff.highlights(file: 0, side: .new, line: line) == colors)
        }
        #expect(diff.highlights(file: 0, side: .new, line: 3) == [
            SyntaxHighlight(range: 0..<8, paint: .kind(.comment))
        ])
        #expect(diff.highlights(file: 0, side: .new, line: 4).isEmpty)
        #expect(diff.highlights(file: 0, side: .new, line: 5) == [
            SyntaxHighlight(range: 0..<7, paint: .kind(.comment))
        ])
        let chunk = try #require(diff.highlightCache.cachedChunk(
            file: 0, side: .new, chunk: 0, highlighterId: highlighter.id
        ))
        #expect(chunk.starts.count == 129)
        #expect(chunk.runs.count == 97)
        #expect(chunk.customColors == palette)
    }

    @Test func exactColorLanesPreserveSignedZeroAndDistinctNaNs() throws {
        let lanes: [UInt32] = [0x0000_0000, 0x8000_0000, 0x7FC0_0001, 0x7FC0_0001, 0x7FC0_0002]
        let highlighter = SyntaxHighlighter { _, _ in
            lanes.enumerated().map { i, bits in
                SyntaxHighlight(range: i..<(i + 1), paint: .color(Color(r: Float(bitPattern: bits), g: 1, b: 1)))
            }
        }
        let chunk = DiffHighlightChunk(starts: [0, 6], language: nil, text: "abcde\n", highlighter: highlighter)
        #expect(chunk.customColors.count == 4)
        let decoded = chunk.highlights(line: 0).compactMap { span -> UInt32? in
            if case .color(let color) = span.paint { return color.r.bitPattern }
            return nil
        }
        #expect(decoded == lanes)
        #expect(chunk.highlights(line: Int.max).isEmpty)
    }

    @Test(arguments: [
        "pub fn add(a: usize, b: usize) -> usize {\n    let sum = a + b; // sum\n    sum\n}\n",
        "/* alpha\n\nbeta */\nfn main() {}\n"
    ])
    func builtinTokensMatchWholeCodeWithoutFillingTheSharedCache(code: String) throws {
        let highlighter = SyntaxHighlighter.builtin.key("packed-diff-bypass")
        let diff = state(code, highlighter: highlighter)
        let lines = code.split(separator: "\n", omittingEmptySubsequences: false).dropLast()
        let source = code + String(repeating: "\n", count: 128 - lines.count)
        let reference = Syntax.builtin(language: "rust", code: source)
        var start = 0
        for (i, line) in lines.enumerated() {
            let end = start + line.utf8.count
            let spans = reference.compactMap { token -> SyntaxHighlight? in
                let a = max(start, token.range.lowerBound)
                let b = min(end, token.range.upperBound)
                guard b > a else { return nil }
                return SyntaxHighlight(range: (a - start)..<(b - start), paint: token.paint)
            }
            let actual = diff.highlights(file: 0, side: .new, line: UInt32(i + 1))
            #expect(actual == spans)
            start = end + 1
        }
        #expect(!highlighter.cacheContains(language: "rust", code: source))
        let chunk = try #require(diff.highlightCache.cachedChunk(
            file: 0, side: .new, chunk: 0, highlighterId: highlighter.id
        ))
        #expect(!chunk.runs.isEmpty)
        #expect(chunk.starts.count == 129)
        #expect(chunk.customColors.isEmpty)
        #expect(chunk.bytes == DiffHighlightChunk.headerBytes + 129 * 4 + chunk.runs.count * 12)
    }
}
