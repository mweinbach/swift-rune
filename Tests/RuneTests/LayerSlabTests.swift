import Testing
@testable import Rune

@Suite("Shared layer projection and quad slabs")
struct LayerSlabTests {
    typealias Slabs = LayerSlabs<SIMD4<Float>>
    private let context = LayerDescriptorContext()

    @Test func alignmentOffsetsAndSaturatingGrowth() {
        let sizes: [(UInt32, UInt64)] = [(0, 16), (4, 16), (16, 16), (17, 32), (64, 64),
                                        (255, 256), (256, 256), (1025, 2048), (.max, 1 << 32)]
        for (alignment, expected) in sizes {
            let stride = LayerSlabLayout.alignedProjectionStride(alignment)
            #expect(stride == expected)
            #expect(LayerSlabLayout.projectionOffset(slot: 31, stride: stride) == 31 * expected)
        }
        #expect(LayerSlabLayout.quadOffset(slot: 16) == 16 * 128)
        #expect(LayerSlabLayout.nextCapacity(0) == 16)
        #expect(LayerSlabLayout.nextCapacity(16) == 16)
        #expect(LayerSlabLayout.nextCapacity(17) == 32)
        #expect(LayerSlabLayout.nextCapacity(.max) == 1 << 24)
    }

    @Test func slotsRecycleLowestFirstAndOnlyClearWhenUnowned() throws {
        let slabs = Slabs(emptyProjection: .zero, alignment: 256)
        var slots = try (0..<16).map { _ in try #require(slabs.allocate()) }
        #expect(slabs.generation == 1 && slabs.capacity == 16)
        #expect(slabs.liveSlots == 16)
        #expect(!slabs.clear())
        slots.remove(at: 12)
        slots.remove(at: 2)
        slots.remove(at: 8)
        for expected in [2, 9, 12, 16] {
            let replacement = try #require(slabs.allocate())
            #expect(replacement.index == expected)
            slots.append(replacement)
        }
        #expect(slabs.generation == 2 && slabs.capacity == 32)
        #expect(slabs.bufferBytes.projection == 32 * 256)
        #expect(slabs.bufferBytes.quad == 32 * 128)
        slots.removeAll()
        #expect(slabs.liveSlots == 0)
        #expect(slabs.clear())
        #expect(slabs.capacity == 0 && slabs.generation == 3)
        #expect(slabs.allocate()?.index == 0)
    }

    @Test func compactionUsesFourfoldHysteresisAndPreservesSurvivingBytes() throws {
        let slabs = Slabs(emptyProjection: .zero, alignment: 256)
        let commit = LayerDescriptorCommit()
        var slots = try (0..<70).map { _ in try #require(slabs.allocate()) }
        #expect(slabs.capacity == 128)
        slots.removeSubrange(32..<69)
        #expect(!slabs.shrinkScratch())
        slots.remove(at: 30)
        #expect(!slabs.shrinkScratch())
        let high = try #require(slots.last)
        #expect(slabs.lower(high))
        #expect(high.index == 30)
        #expect(!slabs.lower(high))
        slabs.writeProjection(SIMD4(4, 3, 2, 1), at: 30, context: context, commit: commit)
        slabs.flush(context: context, commit: commit) { _, _, _ in }
        try #require(commit.takePending()).complete()
        #expect(slabs.confirmed(.projection, at: 30, context: context))
        #expect(slabs.shrinkScratch())
        #expect(slabs.capacity == 64)
        #expect(!slabs.confirmed(.projection, at: 30, context: context))
        var writes = 0
        slabs.flush(context: context, commit: commit) { plane, offset, bytes in
            writes += 1
            #expect(plane == .projection)
            #expect(offset == 30 * 256 && bytes.count == 256)
            #expect(bytes.loadUnaligned(as: SIMD4<Float>.self) == SIMD4(4, 3, 2, 1))
        }
        #expect(writes == 1)
        try #require(commit.takePending()).complete()
        #expect(slabs.confirmed(.projection, at: 30, context: context))
        #expect(slabs.allocate()?.index == 32)
        withExtendedLifetime(slots) {}
    }

    @Test func contiguousFlushCoalescesGapsAndDroppedBatchesResend() throws {
        let slabs = Slabs(emptyProjection: .zero, alignment: 256)
        let slots = try (0..<6).map { _ in try #require(slabs.allocate()) }
        let commit = LayerDescriptorCommit()
        var instance = RenderInstance.zero
        instance.fill.x = 0.75
        func stage() {
            for i in [1, 5] {
                slabs.writeProjection(SIMD4(Float(i), 1, 0, 0), at: i, context: context, commit: commit)
                slabs.writeQuad(instance, at: i, context: context, commit: commit)
            }
        }
        func flush() -> Int {
            var uploads = 0
            slabs.flush(context: context, commit: commit) { plane, offset, bytes in
                uploads += 1
                switch plane {
                case .projection:
                    #expect(offset == 256 && bytes.count == 5 * 256)
                    #expect(bytes.loadUnaligned(fromByteOffset: 4 * 256, as: Float.self) == 5)
                    #expect(bytes[16..<256].allSatisfy { $0 == 0 })
                case .quad:
                    #expect(offset == 128 && bytes.count == 5 * 128)
                    #expect(bytes.loadUnaligned(as: RenderInstance.self).fill.x == 0.75)
                }
            }
            return uploads
        }
        stage()
        #expect(flush() == 2)
        _ = commit.takePending()
        stage()
        #expect(flush() == 2)
        try #require(commit.takePending()).complete()
        #expect(!slabs.confirmed(.projection, at: 3, context: context))
        stage()
        #expect(flush() == 0)
        #expect(commit.writes == 8 && commit.skips == 4)
        slabs.invalidate()
        for i in [1, 5] {
            slabs.reupload(.projection, at: i, context: context, commit: commit)
            slabs.reupload(.quad, at: i, context: context, commit: commit)
        }
        #expect(flush() == 2)
        withExtendedLifetime(slots) {}
    }

    @Test func growthDoesNotAcceptCompletionsAgainstAnOldBuffer() throws {
        let slabs = Slabs(emptyProjection: .zero, alignment: 16)
        let commit = LayerDescriptorCommit()
        var slots = try (0..<16).map { _ in try #require(slabs.allocate()) }
        slabs.writeQuad(.zero, at: 0, context: context, commit: commit)
        slabs.flush(context: context, commit: commit) { _, _, _ in }
        let old = try #require(commit.takePending())
        slots.append(try #require(slabs.allocate()))
        slabs.flush(context: context, commit: commit) { _, _, _ in }
        let replacement = try #require(commit.takePending())
        old.complete()
        #expect(!slabs.confirmed(.quad, at: 0, context: context))
        replacement.complete()
        #expect(slabs.confirmed(.quad, at: 0, context: context))
        slots.removeFirst()
        let fresh = try #require(slabs.allocate())
        #expect(fresh.index == 0)
        #expect(!slabs.confirmed(.quad, at: fresh.index, context: context))
        withExtendedLifetime(slots) {}
    }
}
