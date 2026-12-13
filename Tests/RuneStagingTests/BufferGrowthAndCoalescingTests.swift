import Testing
@testable import RuneStaging

@Suite("Geometric upload growth and contiguous staging")
struct BufferGrowthAndCoalescingTests {
    @Test func powerBucketsThenAlignedGrowth() {
        let cases = [
            (64, 65, 128), (256, 257, 512), (512, 1000, 1024),
            (2048, 2049, 4096), (256, 6000, 8192), (256, 8192, 8192),
            (4096, 4097, 6144), (6144, 6145, 8192), (6144, 8200, 9216),
            (9216, 9217, 13824), (8192, 8193, 12288), (8192, 8200, 12288),
            (12288, 12289, 16384), (12288, 16000, 16384), (16384, 16385, 24576),
            (1536000, 1600000, 2097152), (256, 8200, 12288), (256, 16000, 16384)
        ]
        for (current, count, expected) in cases {
            #expect(grownBufferCapacity(current: current, count: count, stride: 128) == expected)
        }
        #expect(grownBufferCapacity(current: 10923, count: 10924, stride: 48) == 16384)
        #expect(grownBufferCapacity(current: 4, count: 100, stride: 0) == 100)
        #expect(grownBufferCapacity(current: 4, count: 0, stride: 128) == 0)
        #expect(grownBufferCapacity(current: 4, count: Int.max, stride: 16) == Int.max)
    }

    @Test func adjacentStagedWritesKeepAccountingAndEncodeOneCopy() {
        let staging = Staging(backend: InMemoryStagingBackend())
        let buffer = InMemoryStagingBuffer(size: 128)
        for i in 0..<8 {
            staging.writeBuffer(buffer, offset: 8 * i, data: [UInt8](repeating: UInt8(i), count: 8))
        }
        #expect(staging.debugPendingCount() == 1)
        #expect(staging.stats.writes == 8)
        #expect(staging.stats.bytes == 64)
        staging.submit()
        #expect(staging.debugPendingCount() == 0)
        #expect(Array(buffer.readBytes().prefix(64)) == (0..<64).map { UInt8($0 / 8) })
    }

    @Test func distinctDestinationsSourcePaddingAndDestinationGapsStaySeparate() {
        let staging = Staging(backend: InMemoryStagingBackend())
        let a = InMemoryStagingBuffer(size: 128)
        let b = InMemoryStagingBuffer(size: 128)
        let bytes = [UInt8](repeating: 7, count: 8)
        staging.writeBuffer(a, offset: 0, data: [1, 2, 3, 4])
        staging.writeBuffer(a, offset: 4, data: bytes)
        staging.writeBuffer(b, offset: 12, data: bytes)
        staging.writeBuffer(a, offset: 12, data: bytes)
        staging.writeBuffer(a, offset: 24, data: bytes)
        staging.writeBuffer(a, offset: 24, data: bytes)
        #expect(staging.debugPendingCount() == 6)
        staging.submit()
        #expect(a.readBytes()[20] == 0)
        #expect(b.readBytes()[12] == 7)
    }
}
