import Testing
@testable import RunePerf
#if canImport(CRuneProcwatch)
import CRuneProcwatch

private final class TestHeap {
    var entries: [RuneHeapEntry] = []
    var cursor = 0
    var locks = 0
    var unlocks = 0
    var active = false
    var attemptedOutsideLock = false
    var failLock: Int?
    var observed: RuneHeapStatistics?
    var visitedUnderLock = false

    var source: RuneHeapSource {
        RuneHeapSource(context: Unmanaged.passUnretained(self).toOpaque(), lock: { raw in
            guard let raw else { return false }
            let heap = Unmanaged<TestHeap>.fromOpaque(raw).takeUnretainedValue()
            heap.locks += 1
            if heap.locks == heap.failLock { return false }
            heap.cursor = 0
            heap.active = true
            return true
        }, unlock: { raw in
            guard let raw else { return }
            let heap = Unmanaged<TestHeap>.fromOpaque(raw).takeUnretainedValue()
            heap.unlocks += 1
            heap.active = false
        }, next: { raw, output in
            guard let raw, let output else { return false }
            let heap = Unmanaged<TestHeap>.fromOpaque(raw).takeUnretainedValue()
            if !heap.active { heap.attemptedOutsideLock = true }
            guard heap.cursor < heap.entries.count else { return false }
            output.pointee = heap.entries[heap.cursor]
            heap.cursor += 1
            return true
        })
    }

    func collect() -> Bool {
        var callbacks = source
        return rune_heap_collect(&callbacks, 0x12, { raw, _, info, _, _ in
            guard let raw else { return }
            let heap = Unmanaged<TestHeap>.fromOpaque(raw).takeUnretainedValue()
            heap.visitedUnderLock = heap.active
            heap.observed = info?.pointee
        }, Unmanaged.passUnretained(self).toOpaque())
    }

    func add(_ count: Int, size: Int = 0, flags: Int, base: UInt = 1) {
        for i in 0..<count {
            entries.append(.init(address: base + UInt(i), size: size, flags: UInt16(flags),
                                 committed: 100, uncommitted: 50))
        }
    }
}

@Suite("Allocation-free heap walking")
struct HeapReportTests {
    @Test func lockFailureAndSuccessfulUnlock() {
        let heap = TestHeap()
        heap.failLock = 1
        #expect(!heap.collect())
        #expect(heap.locks == 1 && heap.unlocks == 0)
        #expect(heap.collect())
        #expect(heap.locks == 2 && heap.unlocks == 1)
        #expect(!heap.active && !heap.visitedUnderLock && !heap.attemptedOutsideLock)
    }

    @Test func busyBlocksRegionsAndFormatting() {
        let heap = TestHeap()
        heap.add(1, size: 99, flags: RUNE_HEAP_REGION | RUNE_HEAP_ENTRY_BUSY, base: 0x30)
        heap.add(1, size: 8192, flags: 0)
        heap.add(1, size: 12, flags: RUNE_HEAP_ENTRY_BUSY)
        heap.add(1, size: RUNE_HEAP_BIG_BLOCK, flags: RUNE_HEAP_ENTRY_BUSY, base: 0xff)
        let report = NativeHeapReport()
        var source = heap.source
        #expect(rune_heap_collect(&source, 0xab, NativeHeapReport.visit,
                                  Unmanaged.passUnretained(report).toOpaque()))
        #expect(report.text == "ntheap ab busy 262156 blocks 2\nregion 30 100 50\nbig ff 262144\n")
        #expect(heap.locks == 1 && heap.unlocks == 1)
    }

    @Test func fixedCapacityPreservesScalarTotals() {
        let heap = TestHeap()
        heap.add(3, flags: RUNE_HEAP_REGION)
        heap.add(2, size: RUNE_HEAP_BIG_BLOCK, flags: RUNE_HEAP_ENTRY_BUSY)
        heap.add(1, size: RUNE_HEAP_BIG_BLOCK - 1, flags: RUNE_HEAP_ENTRY_BUSY)
        var region = RuneHeapRegion()
        var block = RuneHeapBigBlock()
        var summary = RuneHeapStatistics()
        var source = heap.source
        #expect(rune_heap_walk(&source, &region, 1, &block, 1, &summary))
        #expect(summary.regions == 1 && summary.dropped_regions == 2)
        #expect(summary.big == 1 && summary.dropped_big == 1)
        #expect(summary.busy == 786_431 && summary.blocks == 3)
        #expect(!heap.active)
    }

    @Test func retryAfterUnlockCanFallBackToCompleteFirstPass() throws {
        let heap = TestHeap()
        heap.add(RUNE_HEAP_STACK_REGIONS + 2, flags: RUNE_HEAP_REGION)
        heap.add(RUNE_HEAP_STACK_BIG + 3, size: RUNE_HEAP_BIG_BLOCK, flags: RUNE_HEAP_ENTRY_BUSY)
        heap.failLock = 2
        #expect(heap.collect())
        let first = try #require(heap.observed)
        #expect(first.dropped_regions == 2 && first.dropped_big == 3)
        #expect(heap.locks == 2 && heap.unlocks == 1)
        #expect(heap.collect())
        let second = try #require(heap.observed)
        #expect(second.dropped_regions == 0 && second.dropped_big == 0)
        #expect(second.regions == first.regions + 2 && second.big == first.big + 3)
        #expect(second.blocks == first.blocks && second.busy == first.busy)
        #expect(heap.locks == 4 && heap.unlocks == 3)
        #expect(!heap.visitedUnderLock && !heap.attemptedOutsideLock)
    }

    @Test func retryHasBoundedScratchForRapidlyGrowingHeaps() throws {
        let heap = TestHeap()
        heap.add(RUNE_HEAP_MAX_REGIONS + 7, flags: RUNE_HEAP_REGION)
        heap.add(RUNE_HEAP_MAX_BIG + 22, size: RUNE_HEAP_BIG_BLOCK, flags: RUNE_HEAP_ENTRY_BUSY)
        #expect(heap.collect())
        let stats = try #require(heap.observed)
        #expect(stats.dropped_regions == 7 && stats.dropped_big == 22)
        #expect(stats.blocks == UInt64(RUNE_HEAP_MAX_BIG + 22))
        #expect(heap.locks == 2 && heap.unlocks == 2)
    }
}
#endif
