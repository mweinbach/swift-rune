import Testing
@testable import Rune

@Suite
struct RowExtentIndexTests {
    @Test func tenMillionSparseRowsKeepSinglePointPrecision() throws {
        var index = RowExtentIndex(count: 10_000_000, defaultExtent: 32.25, gap: 0.25)
        #expect(index.runCount == 1)
        #expect(index.totalExtent == 324_999_999.75)
        let original = index
        let row = 9_999_990
        index.setExtent(1, at: row)
        index.setExtent(1, at: row + 1)
        #expect(index.runCount == 3)
        let origin = index.offset(of: row) + 0.5
        #expect(origin > 320_000_000)
        let a = try #require(index.localBounds(of: row, origin: origin))
        let b = try #require(index.localBounds(of: row + 1, origin: origin))
        #expect(a.start == -0.5 && a.end == 0.5)
        #expect(b.start == 0.75 && b.end == 1.75)
        #expect(index.firstEnding(after: origin + 0.5) == row + 1)
        #expect(index.firstStarting(atOrAfter: origin + 0.75) == row + 1)
        #expect(index.index(at: origin + 0.6).row == row)
        #expect(index.visibleRange(origin: origin, viewport: 1.25) == row..<(row + 2))
        #expect(original.extent(of: row) == 32.25)
        index.spliceDefault(row..<(row + 2), count: 2)
        #expect(index.runCount == 1)
        #expect(index.totalExtent == original.totalExtent)
    }

    @Test func staleRowsPreservePriorGeometryUntilRefreshed() {
        var index = RowExtentIndex(count: 90, defaultExtent: 44)
        index.setExtent(10, at: 5)
        let before = index.totalExtent
        index.invalidateGeneration()
        #expect(index.hasStale)
        #expect(index.totalExtent == before)
        let changed = index.setExtent(10, at: 5)
        #expect(!changed)
        #expect(!index.isStale(5))
        #expect(index.firstStale(in: 2..<7) == 2..<5)
        #expect(index.lastStale(in: 2..<7) == 6..<7)
        index.splice(0..<90, with: [nil, 10, nil])
        #expect(!index.hasStale)
        index.appendDefault(1_000_000, stale: true)
        #expect(index.firstStale(in: 0..<index.count) == 3..<1_000_003)
        index.resetAllToDefault()
        #expect(!index.hasStale)
        #expect(index.runCount == 1)
    }

    @Test func capturedPositionSurvivesSplices() throws {
        var index = RowExtentIndex(extents: [40, 20, 60, 20], defaultExtent: 16, gap: 3)
        let anchor = try #require(ScrollAnchor.capture(in: index, origin: 56, padding: 8,
                                                       keyAt: { "row\($0)" }))
        #expect(anchor == ScrollAnchor("row1", localOffset: 5))
        #expect(anchor.viewportRelativeStart == -5)
        index.prependDefault(2)
        index.setExtent(55, at: 2)
        let found: (String) -> Int? = { $0 == "row1" ? 3 : nil }
        #expect(anchor.resolve(in: index, padding: 8, indexOf: found) == 109)
        #expect(anchor.delta(in: index, origin: 56, padding: 8, indexOf: found) == 53)
        #expect(anchor.delta(in: index, origin: .infinity, indexOf: found) == 0)
        #expect(anchor.resolve(in: index, indexOf: { _ in nil }) == nil)
        #expect(ScrollAnchor.capture(in: index, origin: .nan, keyAt: { _ in "invalid" }) == nil)
    }

    @Test func invalidValuesAndZeroHeightRuns() {
        var index = RowExtentIndex(extents: [.nan, .infinity, -7, 1, nil], defaultExtent: 2, gap: -.infinity)
        #expect(index.totalExtent == 3)
        #expect(index.firstEnding(after: 0) == 3)
        #expect(index.firstStarting(atOrAfter: 0) == 0)
        #expect(index.index(at: .infinity).local == 2)
        #expect(index.index(at: -.infinity).row == 0)
        #expect(index.firstEnding(after: .nan) == 0)
        index.setExtent(nil, at: 3)
        index.setDefaultExtent(0)
        #expect(index.totalExtent == 0)
        #expect(index.firstEnding(after: 0) == 5)
    }

    @Test func randomizedMutationsMatchFlatMeasurements() throws {
        var seed: UInt64 = 571
        func next(_ n: Int) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1
            return Int((seed >> 17) % UInt64(n))
        }
        func height() -> Double? { next(5) == 0 ? nil : Double(next(97)) / 4 }
        var rows: [Double?] = (0..<512).map { _ in height() }
        var index = RowExtentIndex(extents: rows, defaultExtent: 30, gap: 1.25)
        for step in 0..<2000 {
            let i = next(rows.count + 1)
            switch next(6) {
            case 0 where i < rows.count:
                let value = height()
                rows[i] = value
                index.setExtent(value, at: i)
            case 1:
                index.setGap(Double(next(8)) / 4)
            case 2:
                index.setDefaultExtent(Double(next(41)) / 2)
            case 3:
                index.invalidateGeneration()
            default:
                let range = i..<min(rows.count, i + next(15))
                let replacement: [Double?] = (0..<next(15)).map { _ in height() }
                rows.replaceSubrange(range, with: replacement)
                index.splice(range, with: replacement)
            }
            let probe = next(rows.count + 1)
            let y = Double(next(32_000)) / 4
            var pos = 0.0
            var start = rows.count, end = rows.count
            for (row, raw) in rows.enumerated() {
                if probe == row { try #require(index.offset(of: row) == pos) }
                if pos >= y && start == rows.count { start = row }
                pos += raw ?? index.defaultExtent
                if pos > y && end == rows.count { end = row }
                if row + 1 < rows.count { pos += index.gap }
            }
            try #require(index.totalExtent == pos, "step \(step)")
            try #require(index.count == rows.count)
            try #require(index.firstEnding(after: y) == end)
            try #require(index.firstStarting(atOrAfter: y) == start)
            try #require(index.balanced)
        }
    }
}
