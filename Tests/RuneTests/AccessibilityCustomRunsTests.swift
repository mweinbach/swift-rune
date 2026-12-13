import Testing
@testable import Rune
import RuneMotion

@Suite("Custom layout accessibility run geometry")
struct AccessibilityCustomRunsTests {
    @Test func multiByteWordBoundariesUseCharacterIndices() throws {
        for (text, required) in [("éé x", [2, 3]), ("café 🍵 world", [5, 7])] {
            let layout = CustomTextLayout(MeasuredText(lines: [
                MeasuredLine(bytes: 0..<text.utf8.count, top: 0, height: 10, baseline: 8, advance: 120)
            ]), scale: 1)
            let runs = try #require(AccessibilityShapedRuns.measured(layout, text: text,
                origin: .zero, scale: .init(1, 1), pixelScale: 1,
                window: nil, caret: nil, upstream: false))
            let starts = runs[0].wordStarts.map(Int.init)
            #expect(starts == Set(starts).sorted())
            #expect(required.allSatisfy(starts.contains))
            #expect(starts.allSatisfy { $0 < runs[0].lengths.count })
            #expect(runs[0].lengths == text.unicodeScalars.map { UInt8($0.utf8.count) })
        }
    }

    @Test func aSingleLargeLineRetainsTheLastCluster() throws {
        let n = 65_536
        let clusters = (0..<n).map { index -> VisualCluster in
            let x = Float(index * 6)
            return VisualCluster(bytes: index..<(index + 1), x: x..<(x + 6))
        }
        let layout = CustomTextLayout(MeasuredText(lines: [
            MeasuredLine(bytes: 0..<n, top: 0, height: 20, baseline: 16,
                         advance: Float(n * 6), clusters: clusters)
        ]), scale: 1)
        let runs = try #require(AccessibilityShapedRuns.measured(layout, text: String(repeating: "a", count: n),
            origin: .zero, scale: .init(1, 1), pixelScale: 1,
            window: nil, caret: nil, upstream: false))
        #expect(runs.count == 1)
        #expect(runs[0].range == 0..<n)
        #expect(runs[0].lengths.count == n)
        #expect(runs[0].rect == [0, 0, Float(n * 6), 20])
        #expect(runs[0].positions.last == Float((n - 1) * 6))
        #expect(runs[0].widths.last == 6)
    }

    @Test func aFullViewportStillPublishesTheOffscreenCaretAndHonorsSoftWrapAffinity() throws {
        let count = 6_001
        let text = String(repeating: "0123456789\n", count: count)
        let lines = (0..<count).map { index -> MeasuredLine in
            let start = 11 * index
            return MeasuredLine(bytes: start..<(start + 10), end: .hardBreak,
                                top: Float(index * 2), height: 2, baseline: 1, advance: 10)
        }
        let layout = CustomTextLayout(MeasuredText(lines: lines), scale: 1)
        let clipped = try #require(AccessibilityShapedRuns.measured(layout,
            text: text, origin: .zero, scale: .init(1, 1), pixelScale: 1,
            window: .fromXYWH(0, 0, 100, 1400), caret: 66_003, upstream: false))
        #expect(clipped.count == 512)
        #expect(clipped.first?.range == 0..<11)
        #expect(clipped.last?.range == 66_000..<66_011)
        let wrapped = CustomTextLayout(MeasuredText(lines: [
            MeasuredLine(bytes: 0..<10, end: .softWrap, top: 0, height: 20, baseline: 10, advance: 10),
            MeasuredLine(bytes: 10..<20, top: 20, height: 20, baseline: 10, advance: 10)
        ]), scale: 1)
        func ranges(upstream: Bool) -> [Range<Int>]? {
            AccessibilityShapedRuns.measured(wrapped, text: "01234567890123456789",
                origin: .init(0, -20), scale: .init(1, 1), pixelScale: 1,
                window: .fromXYWH(0, 0, 100, 120), caret: 10, upstream: upstream)?.map(\.range)
        }
        #expect(ranges(upstream: false) == [10..<20])
        #expect(ranges(upstream: true) == [0..<10, 10..<20])
    }

    @Test func lineBreaksStayWithTheirSourceAndScaleWithTheElement() throws {
        for suffix in ["\n", "\r\n"] {
            let layout = CustomTextLayout(MeasuredText(lines: [
                MeasuredLine(bytes: 0..<1, end: .hardBreak, top: 3, height: 10, baseline: 8,
                    advance: 10, clusters: [VisualCluster(bytes: 0..<1, x: 0..<10)])
            ]), scale: 2)
            let runs = try #require(AccessibilityShapedRuns.measured(layout, text: "x" + suffix,
                origin: .init(10, 20), scale: .init(1.5, 2), pixelScale: 2,
                window: nil, caret: nil, upstream: false))
            #expect(runs.count == 1)
            #expect(runs[0].rect == [10, 26, 15, 20])
            #expect(runs[0].lengths == [1, UInt8(suffix.utf8.count)])
            #expect(runs[0].widths == [15, 0])
            #expect(runs[0].positions == [0, 15])
        }
    }

    @Test func logicalCellsPreserveVisualRTLOrderHeadingOffsetsAndHardBreaks() throws {
        let layout = CustomTextLayout(MeasuredText(lines: [
            MeasuredLine(bytes: 0..<6, end: .hardBreak, top: 0, height: 12, baseline: 9, advance: 30, clusters: [
                VisualCluster(bytes: 4..<6, x: 0..<10), VisualCluster(bytes: 2..<4, x: 10..<20),
                VisualCluster(bytes: 0..<2, x: 20..<30)]),
            MeasuredLine(bytes: 8..<9, top: 12, height: 12, baseline: 9, advance: 10, clusters: [
                VisualCluster(bytes: 8..<9, x: 0..<10)])
        ]), scale: 2)
        let runs = try #require(AccessibilityShapedRuns.measured(layout, text: "אבג\r\nA", origin: .init(10, 20),
            scale: .init(1, 1), pixelScale: 2, window: nil, caret: nil, upstream: false))
        #expect(runs.map(\.range) == [0..<8, 8..<9])
        #expect(runs[0].rtl && !runs[1].rtl)
        #expect(runs[0].positions == [0, 10, 20, 30])
        #expect(runs[0].lengths == [2, 2, 2, 2])
        #expect(runs[0].widths == [10, 10, 10, 0])
        #expect(runs[1].rect == [10, 32, 10, 12])
        let clipped = try #require(AccessibilityShapedRuns.measured(layout, text: "אבג\r\nA", origin: .init(10, 20),
            scale: .init(1, 1), pixelScale: 2, window: .fromXYWH(0, 34, 100, 20), caret: 4, upstream: false))
        #expect(clipped.count == 2)
        #expect(clipped[0].positions == [20, 10, 0, 0])
    }

    @Test func overlappingClustersChargeAdvanceOnlyOnceAndFillUnmatchedScalar() throws {
        let layout = CustomTextLayout(MeasuredText(lines: [
            MeasuredLine(bytes: 0..<5, top: 3, height: 12, baseline: 9, advance: 26, clusters: [
                VisualCluster(bytes: 1..<4, x: 8..<22),
                VisualCluster(bytes: 0..<2, x: 2..<15),
                VisualCluster(bytes: 0..<2, x: 1..<12)])
        ]), scale: 1)
        let runs = try #require(AccessibilityShapedRuns.measured(layout, text: "abcd!", origin: .zero,
            scale: .init(1, 1), pixelScale: 1, window: nil, caret: nil, upstream: false))
        #expect(runs[0].rect == [1, 3, 26, 12])
        #expect(runs[0].widths == [21, 0, 0, 0, 0])
        #expect(runs[0].positions == [0, 0, 0, 0, 0])
    }
}
