import Foundation
import Testing
@testable import Rune

@Suite("Metal buffer update and spare storage")
struct MetalBufferStoreTests {
    @Test func pendingReadsAndMappingsKeepPriorContentsAcrossSwaps() throws {
        let queue = MetalCommandRetirementQueue()
        let store = try MetalBufferStore(size: 64, usage: [.copyDst, .uniform])
        let start = Array(UInt8(0)..<64)
        #expect(try store.writeAhead(offset: 0, bytes: start, retiring: queue))
        let old = store.snapshot()
        let middle = try store.mappedRange(offset: 8, length: 8)
        #expect(try store.writeAhead(offset: 8, bytes: [200, 201, 202, 203], retiring: queue))
        #expect(store.generation == 1 && store.spareCount == 1 && store.bytesCopied == 60)
        #expect(middle.bytes == Array(start[8..<16]))
        var expected = start
        expected.replaceSubrange(8..<12, with: [200, 201, 202, 203])
        #expect(store.snapshot().bytes == expected)
        for i in 1...5 {
            let version = store.snapshot()
            let bytes = [UInt8](repeating: UInt8(100 + i), count: 4)
            #expect(try store.writeAhead(offset: 60, bytes: bytes, retiring: queue))
            #expect(version.bytes == expected)
            expected.replaceSubrange(60..<64, with: bytes)
            #expect(store.snapshot().bytes == expected)
        }
        #expect(old.bytes == start)
        #expect(store.generation == 6 && store.spareCount == 2)
    }

    @Test func pinnedOrRecordingBuffersStageInsteadOfChangingInFlightData() throws {
        let queue = MetalCommandRetirementQueue()
        let store = try MetalBufferStore(size: 8, usage: [.storage, .copyDst])
        func tryBusyUpdate() throws {
            let busy = store.snapshot()
            #expect(try !store.writeAhead(offset: 4, bytes: [1, 2, 3, 4], retiring: queue, maySwap: false))
            store.pinForGPUWrite()
            #expect(store.isPinned)
            #expect(try !store.writeAhead(offset: 4, bytes: [1, 2, 3, 4], retiring: queue))
            #expect(busy.bytes == Array(repeating: 0, count: 8))
        }
        try tryBusyUpdate()
        #expect(try store.writeAhead(offset: 4, bytes: [1, 2, 3, 4], retiring: queue))
        #expect(store.generation == 0)
        #expect(store.snapshot().bytes == [0, 0, 0, 0, 1, 2, 3, 4])
    }

    @Test func rangeEndsAndOverflowAreValidatedBeforeChangingAStore() throws {
        let queue = MetalCommandRetirementQueue()
        let store = try MetalBufferStore(size: 16, usage: .copyDst)
        #expect(throws: MetalWriteCheck.WriteError.outOfBounds) {
            try store.mappedRange(offset: .max, length: 2)
        }
        #expect(throws: MetalWriteCheck.WriteError.outOfBounds) {
            try store.mappedRange(offset: 8, length: .max)
        }
        #expect(throws: MetalWriteCheck.WriteError.outOfBounds) {
            try store.writeAhead(offset: .max - 3, bytes: [1, 2, 3, 4], retiring: queue)
        }
        #expect(throws: MetalWriteCheck.WriteError.unalignedBuffer) {
            try store.writeAhead(offset: 2, bytes: [1, 2, 3, 4], retiring: queue)
        }
        #expect(throws: MetalWriteCheck.WriteError.usage) {
            try MetalBufferStore(size: 4, usage: .copySrc).writeAhead(offset: 0, bytes: [1, 2, 3, 4], retiring: queue)
        }
        #expect(try store.writeAhead(offset: 12, bytes: [1, 2, 3, 4], retiring: queue))
        #expect(try store.mappedRange(offset: 12).bytes == [1, 2, 3, 4])
        #expect(try store.mappedRange(offset: 16).bytes.isEmpty)
        #expect(try store.writeAhead(offset: 16, bytes: [], retiring: queue))
    }

    @Test func aWriteReapsWithoutReenteringApplicationCallbacks() throws {
        let queue = MetalCommandRetirementQueue()
        let store = try MetalBufferStore(size: 8, usage: .copyDst)
        let fired = MetalResourceUseCounter()
        let serial = queue.submit(keep: [store.snapshot().uses])
        queue.onSubmittedWorkDone { fired.increment() }
        queue.markCompleted(serial)
        #expect(try store.writeAhead(offset: 0, bytes: [1, 2, 3, 4], retiring: queue))
        #expect(queue.pendingCount == 0 && queue.queuedCallbackCount == 1)
        #expect(store.generation == 0 && fired.activeCount == 0)
        _ = queue.submit()
        #expect(fired.activeCount == 1)
        _ = queue.poll()
        #expect(fired.activeCount == 1)
    }

    @Test func twoHundredFiftySixDirtySpansFitHistoryBeforeWholeRestore() throws {
        func copied(count: Int, newOffset: UInt64) throws -> UInt64 {
            let queue = MetalCommandRetirementQueue()
            let store = try MetalBufferStore(size: 64, usage: .copyDst)
            func seed() throws {
                let first = store.snapshot()
                for byte in 1...count {
                    let data = [UInt8](repeating: UInt8(truncatingIfNeeded: byte), count: 4)
                    #expect(try store.writeAhead(offset: 4, bytes: data, retiring: queue))
                }
                #expect(first.bytes == Array(repeating: 0, count: 64))
            }
            try seed()
            let before = store.bytesCopied
            let second = store.snapshot()
            #expect(try store.writeAhead(offset: newOffset, bytes: [101, 102, 103, 104], retiring: queue))
            #expect(second.bytes[4] == UInt8(truncatingIfNeeded: count))
            let restored = store.snapshot().bytes
            #expect(restored[4] == (newOffset == 4 ? 101 : UInt8(truncatingIfNeeded: count)))
            return store.bytesCopied - before
        }
        #expect(try copied(count: 64, newOffset: 0) == 4)
        #expect(try copied(count: 64, newOffset: 4) == 0)
        #expect(try copied(count: 65, newOffset: 0) == 4)
        #expect(try copied(count: 256, newOffset: 0) == 4)
        #expect(try copied(count: 256, newOffset: 4) == 0)
        #expect(try copied(count: 257, newOffset: 0) == 60)
    }

    @Test func cooldownReleasesOnlyIdleSparesAndWeakRegistryAllowsDeallocation() throws {
        let queue = MetalCommandRetirementQueue()
        weak var old: MetalBufferStore?
        func create() throws {
            let store = try MetalBufferStore(size: 16, usage: .copyDst)
            old = store
            func swap() throws {
                let held = store.snapshot()
                #expect(try store.writeAhead(offset: 0, bytes: [1, 2, 3, 4], retiring: queue, now: 20))
                #expect(queue.trimIdleSpareStores(now: 25, force: true) == 1)
                #expect(held.bytes[0] == 0)
            }
            try swap()
            #expect(queue.trimIdleSpareStores(now: 21.99) == 1)
            #expect(queue.trimIdleSpareStores(now: 22) == 0)
            #expect(store.spareCount == 0)
            let held = store.snapshot()
            #expect(try store.writeAhead(offset: 0, bytes: [5, 6, 7, 8], retiring: queue, now: 40))
            #expect(held.bytes[0] == 1)
            #expect(store.spareCount == 1)
        }
        try create()
        #expect(old == nil)
        #expect(queue.trimIdleSpareStores(force: true) == 0)
    }
}

extension MetalBufferStoreTests {
    private func copies(
        _ ranges: [Range<Int>], since: UInt64, replacing: Range<Int>, size: Int
    ) -> [Range<Int>] {
        var log = MetalBufferStore.WriteHistory()
        for (i, span) in ranges.enumerated() { log.record(version: UInt64(i + 1), range: span) }
        var result: [Range<Int>] = []
        log.forEachCopy(writes: UInt64(ranges.count), held: since,
                        size: size, replacing: replacing) { result.append($0) }
        return result
    }

    @Test func disjointReplayAndOverlappingWrites() {
        let size = 655_360
        let low = 12_800..<12_928, high = 614_400..<614_528
        let ranges = [0..<size, low, high]
        #expect(copies(ranges, since: 1, replacing: low, size: size) == [high])
        #expect(copies(ranges, since: 1, replacing: 300_000..<300_128, size: size) == [low, high])
        #expect(copies(ranges, since: 3, replacing: low, size: size).isEmpty)
        let overlap = [150..<250, 100..<200, 250..<300, 10..<20, 50..<50]
        #expect(copies(overlap, since: 0, replacing: 50..<50, size: 4096) == [10..<20,100..<300])
        #expect(copies(overlap, since: 0, replacing: 180..<220, size: 4096) == [10..<20,100..<180,220..<300])
        #expect(copies(overlap, since: 0, replacing: 15..<150, size: 4096) == [10..<15,150..<300])
        #expect(copies(overlap, since: 0, replacing: 0..<400, size: 4096).isEmpty)
    }

    @Test func splittingEitherEndOfAFullRingAddsOneSpan() {
        var ranges = (0..<256).map { i in (i * 16)..<(i * 16 + 8) }
        let first = copies(ranges, since: 0, replacing: 2..<4, size: 65_536)
        #expect(first == [0..<2,4..<8] + Array(ranges.dropFirst()))
        let last = 255 * 16
        let split = copies(ranges, since: 0, replacing: (last + 2)..<(last + 4), size: 65_536)
        let expected = Array(ranges.dropLast()) + [last..<(last + 2),(last + 4)..<(last + 8)]
        #expect(split == expected)
        ranges.append(0..<8)
        for held in [UInt64(0), .max] {
            #expect(copies(ranges, since: held, replacing: 100..<200, size: 65_536) == [0..<100,200..<65_536])
            #expect(copies(ranges, since: held, replacing: 0..<65_536, size: 65_536).isEmpty)
        }
        #expect(copies(ranges, since: 1, replacing: 2..<4, size: 65_536) == first)
    }

    @Test func sparseWritesAcrossDoubleAndTripleBuffering() throws {
        let size = 512 * 1024, span = 128
        for depth in 1...2 {
            let queue = MetalCommandRetirementQueue()
            let store = try MetalBufferStore(size: size, usage: [.copySrc, .copyDst])
            var held: [(MetalBufferStore.Snapshot, [UInt8])] = []
            var model = (0..<size).map { UInt8(truncatingIfNeeded: $0) }
            #expect(try store.writeAhead(offset: 0, bytes: model, retiring: queue))
            for frame in 0..<6 {
                held.append((store.snapshot(), model))
                if held.count > depth {
                    let (past, expected) = held.removeFirst()
                    #expect(past.bytes == expected)
                }
                let before = store.bytesCopied
                for offset in [250_000,0,500_000] {
                    let bytes = [UInt8](repeating: UInt8(10 + frame + offset / 100_000), count: span)
                    #expect(try store.writeAhead(offset: UInt64(offset), bytes: bytes, retiring: queue))
                    model.replaceSubrange(offset..<(offset + span), with: bytes)
                }
                let expected = frame < depth ? size - span : 2 * span
                #expect(store.bytesCopied - before == UInt64(expected))
                #expect(store.snapshot().bytes == model)
                for (past, expected) in held { #expect(past.bytes == expected) }
            }
        }
    }
}
