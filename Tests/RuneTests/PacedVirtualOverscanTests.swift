import Testing
@testable import Rune

@Suite("Covered virtual refill and uncovered jumps")
struct PacedVirtualOverscanTests {
    private func commit(_ list: inout RuntimeVirtualListState, _ range: Range<Int>) {
        list.lastMountedRange = range
        list.lastMountedSnapshot = .init(mountedKeys: Array(list.lastKeys[range]), range: range,
                                         topSpacerH: 0, botSpacerH: 0, padTop: 0, padBottom: 0)
    }

    @Test func stationaryLeadingWindowPacesOnceItHasAScreenInReserve() {
        var list = RuntimeVirtualListState()
        list.isIndexed = true
        list.lastKeys = (0..<200).map(String.init)
        list.deferredOverscan = true
        let prefix = list.computeOffsets(estimated: 60).prefix
        func refill() -> Range<Int> {
            list.overscanWindow(offset: 0, viewport: 600, prefix: prefix,
                                count: 200, indexed: true, pinnedIndices: []).mounted
        }
        commit(&list, 0..<15)
        #expect(refill() == 0..<20)
        commit(&list, 0..<20)
        #expect(refill() == 0..<21)
        commit(&list, 0..<21)
        #expect(refill() == 0..<22)
    }

    @Test func pacedRefillAndJumpUseDifferentBudgets() {
        var list = RuntimeVirtualListState()
        list.isIndexed = true
        list.lastKeys = (0..<200).map(String.init)
        let prefix = list.computeOffsets(estimated: 60).prefix
        func select(_ offset: Float, unlimited: Bool = false) -> Range<Int> {
            list.overscanWindow(offset: offset, viewport: 600, prefix: prefix, count: 200,
                                indexed: true, pinnedIndices: [], bypassBudget: unlimited).mounted
        }
        let initial = select(3000, unlimited: true)
        #expect(initial == 30..<80)
        commit(&list, initial)
        var ends: [Int] = []
        while ends.count < 6, list.needsWindow(offset: 3300, viewport: 600, prefix: prefix, count: 200, pinned: false) {
            let range = select(3300)
            ends.append(range.upperBound)
            commit(&list, range)
        }
        #expect(ends == [81, 82, 83])
        #expect(select(7200) == 115..<135)
        commit(&list, 100..<150)
        list.lastMountedSnapshot?.mountedKeys = []
        #expect(select(7200) == 115..<135)
    }

    @Test(arguments: [Float(30), 50, 60, 80])
    func jumpDoesNotNeedAResumeTimer(_ height: Float) {
        var list = RuntimeVirtualListState()
        list.isIndexed = true
        list.lastKeys = (0..<500).map(String.init)
        let prefix = list.computeOffsets(estimated: height).prefix
        let offset = height * 200
        var frames = 0
        repeat {
            let range = list.overscanWindow(offset: offset, viewport: 600, prefix: prefix,
                                            count: 500, indexed: true, pinnedIndices: []).mounted
            let previous = list.lastMountedRange
            #expect(range.lowerBound < previous.lowerBound || range.upperBound > previous.upperBound)
            commit(&list, range)
            #expect(!list.leavesVisibleGap(offset: offset, viewport: 600, prefix: prefix, pinned: false))
            frames += 1
        } while frames < 12 && list.needsWindow(offset: offset, viewport: 600, prefix: prefix, count: 500, pinned: false)
        #expect(frames < 12)
    }
}
