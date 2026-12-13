import Testing
@testable import RuneStaging
#if canImport(Metal)
import Metal
#endif

@Suite("Ordered texture transfers and upload residency")
struct StagingTransferTests {
    @Test func fifoOrderingAndExtentClamping() {
        for passthrough in [false, true] {
            let backend = InMemoryStagingBackend(isQueuePassthrough: passthrough)
            let staging = Staging(backend: backend)
            let source = InMemoryStagingTexture(width: 4, height: 2, bytesPerPixel: 1)
            let grown = InMemoryStagingTexture(width: 6, height: 4, bytesPerPixel: 1)
            staging.copyTextureRows(from: source, to: grown, rows: 0)
            #expect(!staging.busy)
            staging.writeTextureRows(source, y: 0, rows: [1, 2, 3, 4, 5, 6, 7, 8])
            staging.copyTextureRows(from: source, to: grown, rows: 20)
            staging.writeTextureRows(source, y: 0, rows: [8, 7, 6, 5])
            staging.writeTextureRect(grown, x: 0, y: 2, width: 4, height: 1, data: [9, 10, 11, 12])
            if !passthrough {
                #expect(grown.readBytes().allSatisfy { $0 == 0 })
                #expect(staging.isPending)
                #expect(staging.stats.writes == 3)
            }
            staging.submit()
            #expect(grown.readBytes() == [
                1, 2, 3, 4, 0, 0,
                5, 6, 7, 8, 0, 0,
                9, 10, 11, 12, 0, 0,
                0, 0, 0, 0, 0, 0
            ])
            #expect(source.readBytes() == [8, 7, 6, 5, 5, 6, 7, 8])
            #expect(backend.submittedEncoders == 1)
            #expect(!staging.busy)
            #expect(staging.lost == 0)
            let narrow = InMemoryStagingTexture(width: 2, height: 1, bytesPerPixel: 1)
            staging.copyTextureRows(from: grown, to: narrow, rows: Int.max)
            staging.submit()
            #expect(narrow.readBytes() == [1, 2])
        }
    }

    @Test func pendingCopyPreventsDirectWritesToEitherEndpoint() {
        let staging = Staging(backend: InMemoryStagingBackend(), directTextureRect: { _, _, _, _, _, _ in true })
        let src = InMemoryStagingTexture(width: 1, height: 1)
        let dst = InMemoryStagingTexture(width: 1, height: 1)
        let unrelated = InMemoryStagingTexture(width: 1, height: 1)
        staging.copyTextureRows(from: src, to: dst, rows: 1)
        staging.writeTextureRows(src, y: 0, rows: [1, 2, 3, 4])
        staging.writeTextureRows(dst, y: 0, rows: [5, 6, 7, 8])
        staging.writeTextureRows(unrelated, y: 0, rows: [9, 9, 9, 9])
        #expect(staging.stats.direct == 1)
        staging.submit()
        #expect(src.readBytes() == [1, 2, 3, 4])
        #expect(dst.readBytes() == [5, 6, 7, 8])
    }

    @Test func copyOnlyRecordAndFlushReleaseBusyAndCountDroppedEncoders() {
        let staging = Staging(backend: InMemoryStagingBackend())
        let src = InMemoryStagingTexture(width: 4, height: 2)
        let dst = InMemoryStagingTexture(width: 4, height: 2)
        for record in [true, false] {
            staging.copyTextureRows(from: src, to: dst, rows: 2)
            #expect(staging.busy && staging.isPending)
            do {
                let encoder = InMemoryStagingEncoder()
                if record { staging.record(into: encoder) } else { staging.flush(into: encoder) }
                #expect(!staging.busy && !staging.isPending)
                #expect(staging.residency() == StagingResidency())
            }
            #expect(staging.lost == (record ? 1 : 2))
        }
        staging.copyTextureRows(from: src, to: dst, rows: 2)
        staging.submit()
        #expect(!staging.busy)
        #expect(staging.lost == 2)
        #expect(staging.stats == StagingStats(flushes: 2, submits: 1))
    }

    @Test func residencyAcrossMappedRecordedSubmittedReturnedAndTrimmed() {
        let staging = Staging(backend: InMemoryStagingBackend())
        let dst = InMemoryStagingBuffer(size: 128)
        let encoder = InMemoryStagingEncoder()
        let chunk = UInt64(Staging.chunkSize)
        staging.writeBuffer(dst, offset: 0, data: [1, 2, 3, 4])
        let active = staging.residency()
        #expect(active.allocatedBytes == chunk)
        #expect(active.pinnedBytes == chunk)
        #expect(active.usedBytes == 4)
        #expect(active.evictableBytes == 0)
        #expect(active.inFlightBytes == 0)
        #expect(active.allocations == 1)
        staging.record(into: encoder)
        #expect(staging.residency() == active)
        staging.writeBuffer(dst, offset: 4, data: [5, 6, 7, 8])
        #expect(staging.residency().usedBytes == 12)
        staging.flush(into: encoder)
        let pending = staging.residency()
        #expect(pending.allocatedBytes == chunk)
        #expect(pending.inFlightBytes == chunk)
        #expect(pending.usedBytes == chunk)
        #expect(pending.pinnedBytes == 0)
        #expect(pending.evictableBytes == 0)
        encoder.finishAndRun()
        let returned = staging.residency()
        #expect(returned.allocatedBytes == chunk)
        #expect(returned.inFlightBytes == 0)
        #expect(returned.usedBytes == 0)
        #expect(returned.evictableBytes == chunk)
        #expect(returned.allocations == 1)
        #expect(Array(dst.readBytes().prefix(8)) == [1, 2, 3, 4, 5, 6, 7, 8])
        staging.trim()
        #expect(staging.residency() == StagingResidency())
    }

    @Test func completionDoesNotRetainUploaderOrDependOnItsLifetime() {
        #expect(MemoryLayout<Staging>.size == MemoryLayout<Int>.size)
        weak var old: Staging?
        let dst = InMemoryStagingBuffer(size: 256)
        let encoder = InMemoryStagingEncoder()
        do {
            let staging = Staging(backend: InMemoryStagingBackend())
            old = staging
            staging.writeBuffer(dst, offset: 0, data: [1, 2, 3, 4])
            staging.flush(into: encoder)
            staging.trim()
            #expect(staging.residency().inFlightBytes > 0)
        }
        #expect(old == nil)
        encoder.finishAndRun()
        #expect(Array(dst.readBytes().prefix(4)) == [1, 2, 3, 4])
    }

    #if canImport(Metal)
    @Test func metalAtlasGrowthPreservesTheUploadedPrefix() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
              let command = queue.makeCommandBuffer() else { return }
        let st = Staging(backend: MetalStagingBackend(device: device, queue: queue))
        let old = try #require(MetalStagingBackend.makeSampledTexture(device: device, width: 64, height: 2))
        let grown = try #require(MetalStagingBackend.makeSampledTexture(device: device, width: 64, height: 3))
        let prefix = [UInt8](repeating: 71, count: 2 * 256)
        let third = [UInt8](repeating: 219, count: 256)
        st.writeTextureRows(old, y: 0, rows: prefix)
        st.copyTextureRows(from: old, to: grown, rows: 2)
        st.writeTextureRows(grown, y: 2, rows: third)
        st.flush(into: MetalStagingCommandEncoder(commandBuffer: command))
        let readback = Readback(device: device, width: 64, height: 3, bytesPerPixel: 4)
        readback.copyFrom(commandBuffer: command, texture: grown.texture)
        command.commit()
        #expect(readback.tryRead(commandBuffer: command) == prefix + third)
        #expect(st.lost == 0)
    }
    #endif
}
