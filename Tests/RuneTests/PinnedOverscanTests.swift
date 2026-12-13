import Testing
@testable import Rune

@Suite struct PinnedOverscanTests {
    @Test func freshSettleMountsVisibleRowsThenFillsOverscan() {
        var list = RuntimeVirtualListState()
        list.lastKeys = (0..<100).map(String.init)
        let prefix = (0...100).map { Float($0 * 20) }
        func window(_ list: RuntimeVirtualListState, first: Bool = true, all: Bool = false) -> (Range<Int>, Bool, Int) {
            list.overscanWindow(offset: 0, viewport: 100, prefix: prefix, count: 100,
                                indexed: true, pinnedIndices: [], pinned: true, spreadPinned: first,
                                bypassBudget: true, forceAll: all)
        }
        let fresh = window(list)
        #expect(fresh.0 == 94..<100)
        #expect(fresh.1 && fresh.2 == 26)
        #expect(window(list, first: false).0 == 68..<100)
        #expect(window(list, all: true).0 == 0..<100)
        list.lastMountedSnapshot = .init(mountedKeys: Array(list.lastKeys[fresh.0]), range: fresh.0,
                                         topSpacerH: prefix[94], botSpacerH: 0, padTop: 0, padBottom: 0)
        let next = window(list)
        #expect(next.0 == 68..<100)
        #expect(!next.1 && next.2 == 0)
        list.lastKeys = (100..<200).map(String.init)
        #expect(window(list).0 == fresh.0)
    }

    @Test func fillsWithoutMovingTheTail() throws {
        let rt = Runtime(state: (), viewport: Vec2(240, 100), pixelScale: 1) { _, _ in
            let list: El<Void> = col().wFull().key("rows")
                .virtualRows(count: 100, estimatedRowHeight: 20, key: { _, i in "row-\(i)" }) { _, i in
                    el().wFull().h(20).key("item-\(i)")
                }
            return col().sizeFull().scrollY(stickBottom: true).key("scroll").child(list)
        }
        rt.settleAll()
        _ = rt.frame(at: 0)
        let first = try #require(rt.virtualLists.values.first)
        #expect(first.lastMountedRange == 94..<100)
        #expect(rt.lastVirtualFillWanted)
        let before = rt.scrollOffsets
        // Deferred pinned fills take 150 pt on a small viewport. Each frame
        // adds seven full 20 pt rows until the default 32-row floor is met.
        for (step, lower) in [87, 80, 73, 68].enumerated() {
            _ = rt.frame(at: Double(step + 1) / 60)
            let next = try #require(rt.virtualLists.values.first)
            #expect(next.lastMountedRange == lower..<100)
            #expect(rt.lastVirtualFillWanted == (lower > 68))
            #expect(rt.scrollOffsets == before)
        }
    }
}

extension PinnedOverscanTests {
    @Test func normalOverscanChargesWholeRowsEvenBeforeTheFirstMeasurement() {
        var list = RuntimeVirtualListState()
        list.lastKeys = (0..<55).map(String.init)
        list.isIndexed = true
        let prefix = list.computeOffsets(estimated: 56).prefix
        var mounts: [Int] = []
        for _ in 0..<12 {
            let window = list.overscanWindow(offset: 0, viewport: 420, prefix: prefix, count: 55,
                                              indexed: true, pinnedIndices: [])
            mounts.append(window.mounted.upperBound)
            list.lastMountedRange = window.mounted
            list.lastMountedSnapshot = .init(mountedKeys: Array(list.lastKeys[window.mounted]),
                range: window.mounted, topSpacerH: 0, botSpacerH: 0, padTop: 0, padBottom: 0)
            if !window.wantedMore { break }
        }
        // A half-screen burst admits three 56pt rows. At 17 rows there
        // is a screen in reserve and a 15% fill admits one whole row.
        // Row 21 crosses the refill edge at 420 * (1 + 1.75).
        #expect(mounts == [11, 14, 17, 18, 19, 20, 21])
    }
}
