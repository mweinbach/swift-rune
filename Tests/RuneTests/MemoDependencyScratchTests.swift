import Testing
@testable import Rune

@Suite("Memo validation scratch lifetime")
struct MemoDependencyScratchTests {
    @Test(arguments: [0, 1, 8, 9, 32, 64, 65, 256])
    func smallListsStayInlineAndOverlargeListsAreNotPooled(_ count: Int) {
        let cache = MemoCache()
        cache.rest()
        let cells = (0..<count).map { Tracked($0) }
        let reads = MemoReadSet(immediate: cells.map { .tracked(cellId: $0.id, version: $0.version) })
        let expected = (9...64).contains(count) ? 1 : 0
        for _ in 0..<3 {
            #expect(reads.holds(against: nil))
            #expect(TrackedRecorder.validationBufferCount == expected)
        }
        if let last = cells.last {
            last.touch()
            #expect(!reads.holds(against: nil))
            #expect(TrackedRecorder.validationBufferCount == expected)
        }
        _ = cache.trimUnused(now: .nan)
        #expect(TrackedRecorder.validationBufferCount == 0)
    }

    @Test func recursiveSelectorsLeaveOnlyFourReusableBuffers() {
        let cache = MemoCache()
        cache.rest()
        let raw = Tracked(0)
        let constants = (0..<8).map { Tracked($0) }
        var selectors: [RuneSelector<Int>] = []
        var last: MemoReadSet?
        for _ in 0..<7 {
            let previous = last
            let selector = RuneSelector.computed {
                let value = raw.value
                if value > 0, let previous { _ = previous.holds(against: nil) }
                return value & 1
            }
            selectors.append(selector)
            let (_, edges) = trackedReads {
                for cell in constants { _ = cell.value }
                _ = selector.read()
            }
            last = MemoReadSet().including(edges)
        }
        raw.value = 2
        #expect(last?.holds(against: nil) == true)
        #expect(TrackedRecorder.validationBufferCount == 4)
        #expect(selectors.allSatisfy { $0.evaluations == 2 })
        cache.rest()
        #expect(TrackedRecorder.validationBufferCount == 0)
        withExtendedLifetime(constants) {}
    }
}
