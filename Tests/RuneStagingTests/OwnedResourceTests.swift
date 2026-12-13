import Testing
@testable import RuneStaging

@Suite("Sole GPU resource ownership")
struct OwnedResourceTests {
    @Test func trackedSubmissionAndAbandonmentHaveDistinctLifetimes() {
        let backend = InMemoryStagingBackend()
        weak var submitted: InMemoryStagingEncoder?
        do {
            let guardToken = backend.createTrackedEncoder()
            submitted = guardToken.encoder as? InMemoryStagingEncoder
            #expect(submitted != nil)
            trackEncoder(guardToken.encoder)
            backend.submitTracked(guardToken)
        }
        #expect(submitted == nil)
        #expect(backend.submittedEncoders == 1)

        weak var abandoned: InMemoryStagingEncoder?
        do {
            let guardToken = TrackedEncoder(on: backend)
            abandoned = guardToken.encoder as? InMemoryStagingEncoder
            #expect(abandoned != nil)
            trackEncoder(guardToken.encoder)
        }
        #expect(abandoned == nil)
        #expect(backend.submittedEncoders == 1)
    }

    @Test func ownersHaveRawHandleStrideAndTransfer() {
        #expect(MemoryLayout<OwnedBuffer<InMemoryStagingBuffer>>.stride == MemoryLayout<InMemoryStagingBuffer>.stride)
        #expect(MemoryLayout<OwnedTexture<InMemoryStagingTexture>>.stride == MemoryLayout<InMemoryStagingTexture>.stride)
        let raw = InMemoryStagingBuffer(size: 16)
        let owner = OwnedBuffer(raw)
        let b = owner.cloneHandle()
        #expect(b === raw)
        let moved = owner.intoInner()
        #expect(moved === b)
        let texture = InMemoryStagingTexture(width: 4, height: 2)
        let wrapped = OwnedTexture(texture)
        let equal = wrapped == texture
        #expect(equal)
        let borrowed = wrapped.asRef()
        let transferred = wrapped.intoInner()
        #expect(transferred === borrowed)
    }

    @Test func ownedEncoderRequiresNoExternalCompletion() {
        var registry = DeferRegistry<Int>()
        let owned = registry.beginGuardedEncoder(11)
        let repeated = registry.beginGuardedEncoder(11)
        #expect(owned && !repeated)
        #expect(registry.beginExternalEncoder(11) == nil)
        #expect(registry.retire(5) == nil)
        #expect(registry.finishEncoder(11) == [5])
        #expect(registry.finishEncoder(11).isEmpty)
    }

    @Test func mixedGuardedAndExternalOwnershipSurvivesKeyReuse() throws {
        var registry = DeferRegistry<Int>()
        let token = registry.beginExternalEncoder(1)
        let external = try #require(token)
        let duplicate = registry.beginGuardedEncoder(1)
        let own = registry.beginGuardedEncoder(2)
        #expect(!duplicate && own)
        #expect(registry.retire(7) == nil)
        #expect(registry.endEncoder(1, token: external).isEmpty)
        let replacement = registry.beginGuardedEncoder(1)
        #expect(replacement)
        #expect(registry.retire(8) == nil)
        #expect(registry.endEncoder(1, token: external).isEmpty)
        #expect(registry.finishEncoder(2) == [7])
        #expect(registry.activeEncoders == 1 && registry.retiredCount == 1)
        #expect(registry.finishEncoder(1) == [8])
    }

    @Test func noEncodersRetireImmediately() {
        var r = DeferRegistry<Int>()
        #expect(r.retire(7) == 7)
        #expect(r.retiredCount == 0 && r.activeEncoders == 0)
    }

    @Test func deduplicatedTrackingAndStaleGuard() throws {
        var r = DeferRegistry<Int>()
        let oldToken = r.beginExternalEncoder(11)
        let old = try #require(oldToken)
        #expect(r.beginExternalEncoder(11) == nil)
        #expect(r.retire(1) == nil && r.activeEncoders == 1)
        #expect(r.finishEncoder(11) == [1])
        let nextToken = r.beginExternalEncoder(11)
        let next = try #require(nextToken)
        #expect(r.retire(2) == nil)
        #expect((r.endEncoder(11, token: old).isEmpty))
        #expect(r.endEncoder(11, token: next) == [2])
    }

    @Test func encoderOverlapWaitsOnlyForPreviousReaders() throws {
        var r = DeferRegistry<Int>()
        let aToken = r.beginExternalEncoder(1)
        let a = try #require(aToken)
        #expect(r.retire(3) == nil)
        let bToken = r.beginExternalEncoder(2)
        let b = try #require(bToken)
        #expect(r.retire(4) == nil)
        #expect(r.endEncoder(1, token: a) == [3])
        let cToken = r.beginExternalEncoder(3)
        let c = try #require(cToken)
        #expect(r.retire(5) == nil)
        #expect(r.endEncoder(2, token: b) == [4])
        #expect(r.endEncoder(3, token: c) == [5])
        #expect(r.retiredCount == 0 && r.activeEncoders == 0)
    }

    @Test func nativeHandlesReleaseWithoutWaitingForEncoderCallback() {
        let encoder = InMemoryStagingEncoder()
        let key = encoderKey(encoder)
        trackEncoder(encoder)
        weak var weakTexture: InMemoryStagingTexture?
        do {
            let owned = OwnedTexture(InMemoryStagingTexture(width: 3, height: 3))
            weakTexture = owned.handle
            #expect(weakTexture?.height == 3)
        }
        #expect(weakTexture == nil)
        flushRetiredForEncoder(key)
    }

    @Test func bookkeepingIsSeparateFromLogicalChunkBytes() {
        let staging = Staging(backend: InMemoryStagingBackend())
        let before = staging.cpuHeapBytes()
        #expect(before > 0 && before < 1 << 20)
        let destination = InMemoryStagingBuffer(size: 65536)
        for i in 0..<128 {
            staging.writeBuffer(destination, offset: i * 512, data: [UInt8](repeating: 4, count: 512))
        }
        let after = staging.cpuHeapBytes()
        #expect(after > before)
        #expect(UInt64(after) < staging.residency().allocatedBytes)
        staging.submit()
        #expect(staging.cpuHeapBytes() >= before)
    }
}

private final class OwnerProbe: StagingBufferHandle, StagingTextureHandle, StagingDestroyable, @unchecked Sendable {
    let width = 1, height = 1, bytesPerPixel = 4, length = 4
    private(set) var destroys = 0
    func destroy() { destroys += 1 }
}

extension OwnedResourceTests {
    @Test func overlappingEncodersRetireOnlyTheHandlesTheyBorrowed() {
        func dropBuffer(_ handle: OwnerProbe) {
            let owner = OwnedBuffer(handle)
            let raw = owner.cloneHandle()
            #expect(raw === handle)
        }
        func dropTexture(_ handle: OwnerProbe) {
            let owner = OwnedTexture(handle)
            let raw = owner.asRef()
            #expect(raw === handle)
        }
        let buffer = OwnerProbe(), texture = OwnerProbe(), abandoned = OwnerProbe()
        let a = InMemoryStagingEncoder(), b = InMemoryStagingEncoder(), c = InMemoryStagingEncoder()
        trackEncoder(a)
        trackEncoder(b)
        dropBuffer(buffer)
        #expect(buffer.destroys == 0)
        flushRetiredForEncoder(encoderKey(a))
        trackEncoder(c)
        dropTexture(texture)
        #expect(buffer.destroys == 0 && texture.destroys == 0)
        b.finishAndRun()
        #if os(WASI)
        #expect(buffer.destroys == 1 && texture.destroys == 0)
        #else
        #expect(buffer.destroys == 0 && texture.destroys == 0)
        #endif
        // A late callback must not retire a second resource or retire twice.
        a.finishAndRun()
        flushRetiredForEncoder(encoderKey(c))
        c.finishAndRun()
        do {
            let encoder = InMemoryStagingEncoder()
            trackEncoder(encoder)
            trackEncoder(encoder)
            withExtendedLifetime(encoder) {
                dropTexture(abandoned)
                #expect(abandoned.destroys == 0)
            }
        }
        let raw = OwnedTexture(OwnerProbe()).intoInner()
        #expect(raw.destroys == 0)
        retireTexture(raw)
        #if os(WASI)
        let expected = 1
        #else
        let expected = 0
        #endif
        #expect([buffer, texture, abandoned, raw].map(\.destroys) == Array(repeating: expected, count: 4))
    }
}
