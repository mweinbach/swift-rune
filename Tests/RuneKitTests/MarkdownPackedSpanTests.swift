import Testing
@testable import RuneKit

@Suite("Markdown packed style and source ranges")
struct MarkdownPackedSpanTests {
    @Test func storedEntryCostsAndOverflowChecks() {
        #expect(MemoryLayout<MarkdownStyleSpan>.stride == 12)
        #expect(MemoryLayout<MarkdownSpanMap.Segment>.stride == 16)
        var map = MarkdownSpanMap()
        map.push(src: 10..<10, out: 0..<4)
        map.push(src: 10..<13, out: 1..<1)
        map.push(src: -1..<10, out: 1..<11)
        #expect(map.segments.isEmpty)
        map.push(src: 0..<2, out: 0..<2)
        map.push(src: 2..<5, out: 2..<5)
        map.push(src: 11..<15, out: 5..<7)
        #expect(map.segments == [.init(src: 0..<5, out: 0..<5), .init(src: 11..<15, out: 5..<7)])
        let shifted = map.shiftedSrc(1)
        #expect(shifted.segments[1].src == 12..<16)
        var truncated = map
        truncated.truncateOut(6)
        #expect(truncated.segments[1] == .init(src: 11..<15, out: 5..<6))
        truncated.truncateOut(3)
        #expect(truncated.segments == [.init(src: 0..<3, out: 0..<3)])
        #expect(truncated.shiftedSrc(.max).segments.isEmpty)
        let backwards = map.shiftedSrc(-4)
        #expect(backwards.segments == [.init(src: 7..<11, out: 5..<7)])
        #if arch(arm64) || arch(x86_64)
        let cap = Int(UInt32.max)
        map.push(src: cap..<(cap + 1), out: 7..<8)
        map.push(src: 16..<17, out: cap..<(cap + 1))
        #expect(map.segments.count == 2)
        let edge = MarkdownSpanMap([.init(src: 1..<cap, out: 0..<cap)])
        #expect(edge.mapRanges([(cap - 1)..<cap], in: "test").isEmpty)
        #expect(map.shiftedSrc(cap - 5).segments == [.init(src: (cap - 5)..<cap, out: 0..<5)])
        #endif
    }

    @Test func sparseAndRepeatedRangesPreserveWholeUTF8Scalars() {
        let text = "xé中y"
        let src: [Range<Int>] = [0..<1, 1..<3, 3..<6, 6..<7]
        let map = MarkdownSpanMap(src.enumerated().map { i, span in
            .init(src: (i * 4)..<(i * 4 + 3), out: span)
        })
        #expect(map.mapRanges([9..<10, 6..<7], in: text) == [1..<6])
        #expect(map.mapRanges([13..<14], in: text) == [6..<7])
        let repeated = MarkdownSpanMap([.init(src: 1..<5, out: 3..<6), .init(src: 1..<5, out: 1..<3)])
        #expect(repeated.mapRanges([1..<5], in: text) == [1..<6])
    }

    @Test func diagramMetadataDropsOversizedEmptyBuckets() {
        MarkdownFind.resetMermaidSupportedCache()
        defer { MarkdownFind.resetMermaidSupportedCache() }
        for n in 0..<512 {
            _ = MarkdownFind.mermaidSupported("graph TD\nA\(n) --> B")
        }
        let reserved = MarkdownFind.supportedMemoCapacity
        #expect(reserved >= 512)
        let bytes = MarkdownFind.mermaidSupportedBytes - 64
        _ = MarkdownFind.mermaidSupported(String(repeating: "x", count: bytes))
        #expect(MarkdownFind.mermaidSupportedBytesUsed() == MarkdownFind.mermaidSupportedBytes)
        #expect(MarkdownFind.supportedMemoCapacity <= 32)
    }
}
