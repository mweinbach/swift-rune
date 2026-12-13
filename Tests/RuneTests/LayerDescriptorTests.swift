import Testing
@testable import Rune

@Suite("Layer descriptor receipts")
struct LayerDescriptorTests {
    private let a = SIMD4<Float>(1, 1, 2, 3)
    private let b = SIMD4<Float>(2, 1, 2, 3)
    private let context = LayerDescriptorContext()

    @Test func descriptorOverheadAndBitEquality() {
        #expect(MemoryLayout<LayerDescriptorMeta>.stride <= 32)
        #expect(MemoryLayout<LayerDescriptorSlot<SIMD4<Float>>>.stride <= 64)
        #expect(MemoryLayout<LayerDescriptorSlot<SIMD16<Float>>>.stride <= 112)
        #expect(MemoryLayout<LayerDescriptorSlot<RenderInstance>>.stride <= 176)
        #expect(!equalDescriptor(Float.zero, -Float.zero))
        #expect(equalDescriptor(Float.nan, Float.nan))
        #expect(!equalDescriptor(Float.nan, Float(bitPattern: Float.nan.bitPattern + 1)))
    }

    @Test func identicalWritersConvergeInEitherOrder() throws {
        for reverse in [true, false] {
            var slot = LayerDescriptorSlot(empty: SIMD4<Float>.zero)
            let commit = LayerDescriptorCommit()
            #expect(slot.needsUpload(a, context: context, commit: commit) == true)
            #expect(slot.needsUpload(a, context: context, commit: commit) == true)
            #expect(!slot.meta.submitted(for: context))
            let first = try #require(commit.takePending())
            #expect(slot.meta.submitted(for: context))
            #expect(!slot.meta.confirmed(for: context))
            #expect(slot.needsUpload(a, context: context, commit: commit) == true)
            let second = try #require(commit.takePending())
            let done = reverse ? second : first
            done.complete()
            done.complete()
            #expect(slot.meta.confirmed(for: context))
            #expect(slot.needsUpload(a, context: context, commit: commit) == false)
            #expect(!commit.hasPending)
            withExtendedLifetime((first, second)) {}
        }
    }

    @Test func unrelatedSlotsAndConflictingSubmissionOrderFailClosed() throws {
        for reverse in [true, false] {
            var first = LayerDescriptorSlot(empty: SIMD4<Float>.zero)
            var other = LayerDescriptorSlot(empty: SIMD4<Float>.zero)
            let commit = LayerDescriptorCommit()
            #expect(first.needsUpload(b, context: context, commit: commit) == true)
            let held = try #require(commit.takePending())
            #expect(other.needsUpload(a, context: context, commit: commit) == true)
            try #require(commit.takePending()).complete()
            #expect(other.meta.confirmed(for: context))
            #expect(!first.meta.confirmed(for: context))
            #expect(first.needsUpload(a, context: context, commit: commit) == true)
            let newer = try #require(commit.takePending())
            (reverse ? newer : held).complete()
            #expect(!first.meta.confirmed(for: context))
            (reverse ? held : newer).complete()
            #expect(!first.meta.confirmed(for: context))
            #expect(first.needsUpload(a, context: context, commit: commit) == true)
            try #require(commit.takePending()).complete()
            #expect(first.needsUpload(a, context: context, commit: commit) == false)
        }
    }

    @Test func canceledOlderWriterAndLateWriterHaveDifferentOutcomes() throws {
        for canceled in [true, false] {
            var slot = LayerDescriptorSlot(empty: SIMD4<Float>.zero)
            let commit = LayerDescriptorCommit()
            #expect(slot.needsUpload(b, context: context, commit: commit) == true)
            slot.invalidate()
            #expect(commit.hasPending)
            var held = commit.takePending()
            #expect(held != nil)
            for _ in 0..<2 {
                #expect(slot.needsUpload(a, context: context, commit: commit) == true)
                try #require(commit.takePending()).complete()
                #expect(!slot.meta.confirmed(for: context))
            }
            if !canceled { held?.complete() }
            held = nil
            #expect(slot.meta.confirmed(for: context) == canceled)
            #expect(slot.needsUpload(a, context: context, commit: commit) == !canceled)
            commit.takePending()?.complete()
            #expect(slot.meta.confirmed(for: context))
        }
    }

    @Test func generationChangesAndDeviceLossForceFreshSubmissions() throws {
        var slot = LayerDescriptorSlot(empty: SIMD4<Float>.zero)
        let commit = LayerDescriptorCommit()
        for epoch in [context, LayerDescriptorContext(lostGeneration: 1),
                      LayerDescriptorContext(lostGeneration: 1, errorGeneration: 1)] {
            #expect(!slot.meta.confirmed(for: epoch))
            #expect(slot.needsUpload(a, context: epoch, commit: commit) == true)
            try #require(commit.takePending()).complete()
            #expect(slot.meta.confirmed(for: epoch))
            #expect(slot.needsUpload(a, context: epoch, commit: commit) == false)
        }
        let lost = LayerDescriptorContext(lostGeneration: 1, errorGeneration: 1, deviceLost: true)
        #expect(slot.needsUpload(a, context: lost, commit: commit) == true)
        #expect(!slot.meta.confirmed(for: lost))
        #expect(!commit.hasPending)
        #expect(slot.needsUpload(a, context: context, commit: commit) == true)
        _ = commit.takePending()
        #expect(!slot.meta.confirmed(for: context))
    }
}
