import Testing
@testable import Rune

@Suite("Virtual row height sources")
struct VirtualHeightSourceTests {
    private func values(_ inputs: [Float?]) -> VirtualRowHeights {
        var result = VirtualRowHeights(count: inputs.count)
        for row in inputs.indices { result[row] = inputs[row] }
        return result
    }

    @Test func sanitizationDistinguishesCollapsedRowsFromUnusableEstimates() {
        let known = VirtualHeightInput.known
        let estimate = VirtualHeightInput.estimate
        for value: Float? in [nil, .nan, .infinity, -.infinity] {
            #expect(known.normalized(value, wholeRows: false) == nil)
            #expect(estimate.normalized(value, wholeRows: true) == nil)
        }
        #expect(known.normalized(-1, wholeRows: false) == 0)
        #expect(known.normalized(0, wholeRows: true) == 0)
        #expect(known.normalized(2.5, wholeRows: true) == 3)
        #expect(known.normalized(2.2, wholeRows: false) == 2.2)
        #expect(estimate.normalized(-1, wholeRows: false) == nil)
        #expect(estimate.normalized(0, wholeRows: true) == nil)
        #expect(estimate.normalized(0.01, wholeRows: true) == 1)
        #expect(estimate.normalized(1_000_000, wholeRows: false) == 1_000_000)
        #expect(estimate.normalized(1_000_001, wholeRows: true) == nil)
    }

    @Test func measuredNonFiniteValuesClearAndRevealTheCorrectLowerLayer() {
        #expect(MemoryLayout<PackedRowExtent>.stride == 4)
        var list = VirtualRowMeasurements()
        list.replacePlaces(VirtualRowPlaces(["a", "b", "c"]))
        list.applySource(.known, values: values([nil, 48, nil]), start: 0)
        list.applySource(.estimate, values: values([nil, nil, 36]), start: 0)
        list["a"] = 50
        list["b"] = 70
        list["c"] = 90
        #expect(list.offsets(estimated: 20, gap: 0).last == 210)
        list["a"] = .nan
        list["b"] = .infinity
        list["c"] = -.infinity
        #expect(list.heights.allSatisfy { $0 == nil })
        #expect(list.offsets(estimated: 20, gap: 0) == [0, 20, 68, 104])
    }

    @Test func suppliedHeightsOverrideMeasurementsOnlyWhenANewValueArrives() {
        var list = VirtualRowMeasurements()
        list.replacePlaces(VirtualRowPlaces(["a", "b", "c", "d"]))
        list.applySource(.known, values: values([10, 20, nil, nil]), start: 0)
        list.applySource(.estimate, values: values([5, 6, 7, nil]), start: 0)
        #expect(list.offsets(estimated: 40, gap: 1) == [0, 11, 32, 40, 80])
        list["a"] = 33
        list["b"] = 44
        let copy = list
        list.applySource(.known, values: values([10, nil, nil, nil]), start: 0)
        list.applySource(.estimate, values: values([nil, nil, 8, nil]), start: 0)
        #expect(list["a"] == 33)
        #expect(list["b"] == 44)
        #expect(list.offsets(estimated: 40, gap: 1) == [0, 34, 79, 88, 128])
        list.applySource(.known, values: values([25, nil, nil, nil]), start: 0)
        #expect(list["a"] == nil)
        #expect(list.resolved(at: 0) == 25)
        list.clearSource(.known)
        #expect(list["b"] == 44)
        #expect(list.offsets(estimated: 40, gap: 0) == [0, 40, 84, 92, 132])
        #expect(copy.offsets(estimated: 40, gap: 0) == [0, 33, 77, 84, 124])
        list.clearSource(.estimate)
        #expect(list.offsets(estimated: 40, gap: 0) == [0, 40, 84, 124, 164])
    }

    @Test func measurementsAndBothSourcesFollowKeysAcrossPageBoundaries() {
        var list = VirtualRowMeasurements()
        let keys = (0..<255).map(String.init)
        list.replacePlaces(VirtualRowPlaces(keys))
        list["254"] = 33
        list.applySource(.estimate, values: values(keys.indices.map { $0 == 253 ? 20 : nil }), start: 0)
        list.applySource(.known, values: values(keys.indices.map { $0 == 252 ? 22 : nil }), start: 0)
        let copy = list
        list.replacePlaces(VirtualRowPlaces(keys + ["next", "after"]))
        list.applySource(.known, values: values(Array(repeating: nil, count: 255) + [11, 12]), start: 255)
        #expect(list.offsets(estimated: 10, gap: 0).last == 2_618)
        #expect(copy.offsets(estimated: 10, gap: 0).last == 2_595)
        list.replacePlaces(VirtualRowPlaces(["new", "254", "253", "252", "after"]))
        #expect(list.offsets(estimated: 10, gap: 0) == [0, 10, 43, 63, 85, 97])
        list.replacePlaces(VirtualRowPlaces(["254", "deleted", "252"]))
        #expect(list.offsets(estimated: 10, gap: 1) == [0, 34, 45, 67])
    }

    @Test func scansOriginalGridTilesAndChoosesMaximumPerRow() {
        let runtime = Runtime<Int>(state: 5, viewport: Vec2(250, 80)) { _, _ in el() }
        var list = RuntimeVirtualListState()
        list.axis.gridCols = 2
        list.axis.gridTiles = VirtualRowPlaces(["0", "1", "2", "3", "4"])
        list.replaceRowPlaces(VirtualRowPlaces(["a", "b", "c"]))
        let element: El<Int> = col().virtualRowHeights { _, tile in
            [12, 19, nil, nil, 51][tile]
        }.virtualRowEstimates { _, tile in
            [8, 13, 14, 20, 99][tile]
        }
        runtime.readVirtualHeightSources(element, list: &list, previousKeys: [], remount: false,
                                         envHash: 0, cross: 200, pass: 0)
        #expect(list.computeOffsets(estimated: 10).prefix == [0, 19, 39, 90])
        list.axis.gridCols = 3
        list.replaceRowPlaces(VirtualRowPlaces(["a", "d"]))
        runtime.readVirtualHeightSources(element, list: &list, previousKeys: ["a", "b", "c"], remount: false,
                                         envHash: 0, cross: 300, pass: 0)
        #expect(list.computeOffsets(estimated: 10).prefix == [0, 19, 70])
    }

    @Test func versionedSourcesReplayTrackedReadsAndOnlyScanAnAppendedSuffix() throws {
        var heights: [Int] = []
        var keys: [Int] = []
        let tag = Tracked<Float>(31)
        let rt = Runtime<Int>(state: 1000, viewport: Vec2(200, 80)) { count, _ in
            let rows: El<Int> = col().key("rows").wFull().virtualOverscan(0)
                .virtualRowsErased(count: count, estimatedRowHeight: 10, key: { _, row in
                    keys.append(row)
                    return "r\(row)"
                }) { _, _ in el().wFull().h(20) }
                .virtualRowsVersion(1).virtualRowsAppendOnly()
                .virtualRowHeightsErased { state, row in
                    heights.append(row)
                    let count: Int = state.downcast()
                    if row == 997 { return tag.value }
                    return row < count ? 20 : nil
                }
                .virtualRowHeightsVersion(1)
            return col().key("vp").size(200, 80).scrollY(stickBottom: false).child(rows)
        }
        _ = rt.frame(at: 0)
        let initial = try #require(rt.virtualLists.values.first)
        #expect(initial.computeOffsets(estimated: 10).total == 20_011)
        #expect(heights == Array(0..<1000))
        #expect(keys == Array(0..<1000))
        heights.removeAll()
        keys.removeAll()
        rt.update(at: 1) { count, _ in count += 3 }
        _ = rt.frame(at: 1)
        #expect(heights == [1000, 1001, 1002])
        // Fast append reads the suffix once, after checking the first,
        // midpoint and last keys and, in debug builds, the mounted prefix.
        var probes = [0, 500, 999]
        #if DEBUG
        probes += initial.lastMountedRange.filter { ![0, 500, 999].contains($0) }
        #endif
        #expect(keys == probes + [1000, 1001, 1002])
        heights.removeAll()
        keys.removeAll()
        tag.value = 42
        // An absolute jump requests an exact prefix through the whole list.
        rt.update(at: 2) { _, tx in tx.scrollToYF64("vp", 0) }
        _ = rt.frame(at: 2)
        let changed = try #require(rt.virtualLists.values.first)
        #expect(changed.computeOffsets(estimated: 10).total == 20_082)
        #expect(heights == Array(0..<1003))
        #expect(keys.isEmpty)
    }

    @Test func erasedSourcesAndReadOnlyStateRequireExactTypes() {
        let state = StateRef(21, extra: "h")
        #expect(state.cast(Int.self) == 21)
        #expect(state.cast(String.self) == "h")
        #expect(state.cast(Double.self) == nil)
        let runtime = Runtime<Int>(state: 3, viewport: Vec2(150, 50)) { _, _ in el() }
        let cols: El<Int> = row().virtualColsErased(count: 3, estimatedColWidth: 10, key: { _, i in "\(i)" }) {
            _, _ in el().w(10)
        }.virtualRowEstimatesErased { state, i in Float(state.downcast(Int.self) * (i + 1)) }
        var list = RuntimeVirtualListState()
        list.axis.horizontal = true
        list.replaceRowPlaces(VirtualRowPlaces(["0", "1", "2"]))
        runtime.readVirtualHeightSources(cols, list: &list, previousKeys: [], remount: false,
                                         envHash: 0, cross: 50, pass: 0)
        #expect(list.computeOffsets(estimated: 10).prefix == [0, 3, 9, 18])
    }
}
