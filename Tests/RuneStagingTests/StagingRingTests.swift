import Testing
@testable import RuneStaging

@Suite("Staging ring retention and late GPU returns")
struct StagingRingTests {
    private let chunk = 128 << 10
    private let mib = 1 << 20

    @Test func transitionsResetOnBurstsAndTrim() {
        #expect(Staging.keepBytes == 2 << 20)
        #expect(Staging.oversizedKeepBytes == 20 << 20)
        #expect(Staging.oversizedIdleFlushes == 12)
        #expect(StagingRing.activeSmallFlushes == 12)
        #expect(StagingRing.activeSmallKeepBytes == mib)
        var state = StagingRing.State.burst
        for count in 1...11 {
            let result = StagingRing.step(&state, event: .flush(uploadedBytes: chunk))
            #expect(result == nil)
            #expect(state == .quietCounting(smallFlushes: count))
            #expect(!state.preferSmallest)
            #expect(state.keepBytes == 2 * mib)
        }
        let trim = StagingRing.step(&state, event: .flush(uploadedBytes: 0))
        #expect(trim == .trimToSmallActive)
        #expect(state == .smallActive)
        #expect(state.preferSmallest && state.keepBytes == mib)
        let next = StagingRing.step(&state, event: .flush(uploadedBytes: 4096))
        #expect(next == nil)
        for event in [StagingRing.Event.largeWrite, .flush(uploadedBytes: chunk + 1), .trim] {
            for initial in [StagingRing.State.burst, .quietCounting(smallFlushes: 10), .smallActive] {
                state = initial
                let result = StagingRing.step(&state, event: event)
                #expect(result == nil)
                #expect(state == .burst)
            }
        }
    }

    private func staged(_ size: Int, on staging: Staging) -> InMemoryStagingEncoder {
        let sink = InMemoryStagingBuffer(size: size)
        staging.writeBuffer(sink, offset: 0, data: [UInt8](repeating: 37, count: size))
        let encoder = InMemoryStagingEncoder()
        staging.flush(into: encoder)
        return encoder
    }

    @Test func smallFramesTrimOnlyAfterTwelveConsecutiveLightUploads() {
        let staging = Staging(backend: InMemoryStagingBackend())
        let initial = [4096, 512 << 10, mib].map { staged($0, on: staging) }
        initial.forEach { $0.finishAndRun() }
        // The second large return retires the 128 KiB stepping stone.
        let burst = [512 << 10, mib]
        for _ in 0..<11 { staged(4096, on: staging).finishAndRun() }
        #expect(staging.debugNormalRing().sizes == burst)
        staged(256 << 10, on: staging).finishAndRun()
        for _ in 0..<11 { staged(4096, on: staging).finishAndRun() }
        #expect(staging.debugNormalRing().sizes == burst)
        staged(4096, on: staging).finishAndRun()
        #expect(staging.debugNormalRing().sizes == [512 << 10])
        staging.trimOversized()
        #expect(staging.debugNormalRing().sizes == [512 << 10])
        let allocations = staging.stats.chunks
        staged(4096, on: staging).finishAndRun()
        #expect(staging.stats.chunks == allocations)
    }

    @Test func consolidateSteppingStonesAndKeepOnlyOneCompanion() {
        let staging = Staging(backend: InMemoryStagingBackend())
        let initial = [256 << 10, chunk, chunk].map { staged($0, on: staging) }
        initial.forEach { $0.finishAndRun() }
        #expect(staging.debugNormalRing().sizes == [chunk, chunk, 256 << 10])
        let firstLarge = staged(512 << 10, on: staging)
        #expect(staging.debugNormalRing().sizes == [chunk])
        firstLarge.finishAndRun()
        #expect(staging.debugNormalRing().sizes == [chunk, 512 << 10])
        let secondLarge = staged(mib, on: staging)
        #expect(staging.debugNormalRing().sizes == [512 << 10])
        secondLarge.finishAndRun()
        #expect(staging.debugNormalRing().sizes == [512 << 10, mib])
    }

    @Test func intermittentMegabyteFramesKeepBothWarmBuffers() {
        let staging = Staging(backend: InMemoryStagingBackend())
        let first = staged(4096, on: staging)
        let second = staged(mib, on: staging)
        first.finishAndRun()
        second.finishAndRun()
        for frame in 1...35 { staged(frame % 5 == 0 ? mib : 4096, on: staging).finishAndRun() }
        #expect(staging.stats.chunks == 2)
        #expect(staging.debugNormalRing().sizes == [chunk, mib])
    }

    @Test func ringPrefersWarmBuffersAndActiveChunksWinTies() {
        func allocation(_ bytes: Int) -> ChunkState {
            ChunkState(buffer: InMemoryStagingChunk(size: bytes))
        }
        var retired: [ChunkState] = []
        let large = allocation(mib)
        var free = [allocation(chunk)]
        StagingRing.trimActiveFree(&free, active: [large], keepBytes: mib, retired: &retired)
        #expect(free.count == 1 && retired.isEmpty)
        #expect(!large.recyclable)
        free = (0..<8).map { _ in allocation(chunk) }
        StagingRing.insertFree(allocation(mib / 2), in: &free, state: .smallActive, retired: &retired)
        #expect(retired.map { $0.buffer.length } == [mib / 2])
        #expect(free.map { $0.buffer.length } == Array(repeating: chunk, count: 8))
        let active = allocation(chunk)
        StagingRing.trimActiveFree(&free, active: [active], keepBytes: mib, retired: &retired)
        #expect(active.recyclable)
        #expect(free.count == 7 && retired.count == 2)
    }

    @Test func reusedTwoMegabyteBufferDropsOnTwelfthSmallFrameEvenIfEncoderIsLost() {
        for submit in [true, false] {
            let staging = Staging(backend: InMemoryStagingBackend())
            staged(2 * mib, on: staging).finishAndRun()
            for _ in 0..<11 {
                staged(4096, on: staging).finishAndRun()
                #expect(staging.debugKeptNormalBytes() == 2 * mib)
            }
            do {
                let last = staged(4096, on: staging)
                #expect(staging.residency().inFlightBytes == UInt64(2 * mib))
                if submit { last.finishAndRun() }
            }
            #expect(staging.lost == (submit ? 0 : 1))
            #expect(staging.residency() == StagingResidency())
            staged(4096, on: staging).finishAndRun()
            #expect(staging.debugKeptNormalBytes() == chunk)
        }
    }

    @Test func lateReturnsCannotRepopulateTheBurstRing() {
        let staging = Staging(backend: InMemoryStagingBackend())
        let lateA = staged(2 * mib, on: staging)
        let lateB = staged(mib, on: staging)
        for _ in 0..<12 { staged(4096, on: staging).finishAndRun() }
        #expect(staging.debugNormalRing().sizes == [chunk])
        let inFlight = staging.residency()
        #expect(inFlight.inFlightBytes == UInt64(3 * mib))
        #expect(inFlight.allocations == 3)
        lateA.finishAndRun()
        lateB.finishAndRun()
        // Check before draining the returned queue.
        let settled = staging.residency()
        #expect(settled.inFlightBytes == 0)
        #expect(settled.allocations == 1)
        #expect(settled.evictableBytes == UInt64(chunk))
        #expect(staging.lost == 0)
    }

    @Test func fullTrimInvalidatesLateNormalAndOversizedReturns() {
        let staging = Staging(backend: InMemoryStagingBackend())
        staged(3 * mib, on: staging).finishAndRun()
        let lateA = staged(3 * mib, on: staging)
        let lateB = staged(mib, on: staging)
        #expect(staging.hasOversizedInFlight)
        staging.trim()
        #expect(staging.residency().inFlightBytes == UInt64(4 * mib))
        lateA.finishAndRun()
        lateB.finishAndRun()
        #expect(!staging.hasOversizedInFlight)
        #expect(staging.residency() == StagingResidency())
        #expect(staging.lost == 0)
    }

    @Test func returnDisplacesStaleSmallBuffersWithoutSteadyStateAllocations() {
        for size in [mib, 2 * mib] {
            let staging = Staging(backend: InMemoryStagingBackend())
            staged(4096, on: staging).finishAndRun()
            for _ in 0..<5 {
                let frames = (0..<(2 * mib / size)).map { _ in staged(size, on: staging) }
                frames.forEach { $0.finishAndRun() }
                #expect(staging.debugKeptNormalBytes() == 2 * mib)
            }
            #expect(staging.stats.chunks == UInt64(1 + 2 * mib / size))
        }
        let staging = Staging(backend: InMemoryStagingBackend())
        let frames = (0..<10).map { _ in staged(4096, on: staging) }
        frames.forEach { $0.finishAndRun() }
        #expect(staging.debugNormalRing().sizes == Array(repeating: chunk, count: 8))
    }

    @Test func idleTrimKeepsTheSmallestReturnedChunksAfterAnOversizedBurst() {
        let staging = Staging(backend: InMemoryStagingBackend())
        for _ in 0..<2 { staged(3 * mib, on: staging).finishAndRun() }
        #expect(staging.debugKeptOversized() == (1, 3 * mib))
        let frames = [2 * mib, 256 << 10, 256 << 10, 4096].map { staged($0, on: staging) }
        frames[0].finishAndRun()
        #expect(staging.debugKeptNormalBytes() == 2 * mib)
        frames.dropFirst().forEach { $0.finishAndRun() }
        staging.trimOversized()
        #expect(staging.debugKeptOversized() == (0, 0))
        #expect(staging.debugNormalRing().sizes == [chunk, 256 << 10])
        #expect(staging.residency().evictableBytes == UInt64(chunk + (256 << 10)))
    }

    @Test func oversizedSlackLimitAndTwelveFlushTTL() {
        let staging = Staging(backend: InMemoryStagingBackend())
        for _ in 0..<2 { staged(24 * mib, on: staging).finishAndRun() }
        #expect(staging.debugKeptOversized() == (0, 0))
        for _ in 0..<2 { staged(12 * mib, on: staging).finishAndRun() }
        staged(5 * mib, on: staging).finishAndRun()
        #expect(staging.debugKeptOversized() == (2, 17 * mib))
        for _ in 0..<11 { staged(4096, on: staging).finishAndRun() }
        #expect(staging.debugKeptOversized() == (2, 17 * mib))
        // A non-poolable spill cannot reset the life of pooled pages.
        staged(21 * mib, on: staging).finishAndRun()
        #expect(staging.debugKeptOversized() == (0, 0))
    }

    @Test func intermittentOversizedWritesStayPooled() {
        let staging = Staging(backend: InMemoryStagingBackend())
        for _ in 0..<2 { staged(3 * mib, on: staging).finishAndRun() }
        staged(4096, on: staging).finishAndRun()
        let allocations = staging.stats.chunks
        for frame in 1...30 { staged(frame % 5 == 0 ? 3 * mib : 4096, on: staging).finishAndRun() }
        #expect(staging.stats.chunks == allocations)
        #expect(staging.debugKeptOversized() == (1, 3 * mib))
    }

    @Test func stagedBytesExcludeTextureOffsetAlignmentGaps() {
        let staging = Staging(backend: InMemoryStagingBackend())
        staged(2 * mib, on: staging).finishAndRun()
        let tex = InMemoryStagingTexture(width: 64, height: 1)
        let line = [UInt8](repeating: 19, count: 256)
        for frame in 0..<12 {
            for _ in 0..<300 { staging.writeTextureRows(tex, y: 0, rows: line) }
            if frame == 0 {
                let offsets = staging.debugTextureOffsets()
                #expect(Array(offsets.prefix(3)) == [0, 512, 1024])
                #expect(offsets.allSatisfy { $0 % 512 == 0 })
                #expect(staging.residency().usedBytes == 299 * 512 + 256)
            }
            staging.submit()
        }
        #expect(staging.stats.bytes == UInt64(2 * mib + 300 * 12 * 256))
        #expect(staging.debugKeptNormalBytes() == 0)
        #expect(tex.readBytes() == line)
    }
}
