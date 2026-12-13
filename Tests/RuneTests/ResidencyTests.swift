import Testing
@testable import Rune

@Suite("Window GPU and CPU residency")
struct ResidencyTests {
    @Test func mipChainIncludesEveryLayerAndSaturates() {
        #expect(mipChainBytes(width: 9, height: 3, mips: 4, layers: 2, bytesPerPixel: 4) == (27 + 4 + 2 + 1) * 8)
        #expect(mipChainBytes(width: 0, height: 3, mips: 4, layers: 2, bytesPerPixel: 4) == 0)
        #expect(mipChainBytes(width: 1, height: 1, mips: .max, layers: 1, bytesPerPixel: 1) == UInt64(UInt32.max))
        #expect(mipChainBytes(width: .max, height: .max, mips: 3, layers: 3, bytesPerPixel: 4) == .max)
    }

    @Test func ownerClassesAndIndependentSaturation() {
        var owner = OwnerResidency()
        owner.addClassified(allocated: 12, used: 50, pinned: 8, evictable: 8, inFlight: 8)
        #expect(owner.checkInvariants())
        #expect(owner.usedBytes == 12 && owner.pinnedBytes == 8 && owner.evictableBytes == 4 && owner.inFlightBytes == 0)
        owner.addInFlight(.max, .max, .max)
        #expect(owner.allocatedBytes == .max && owner.allocations == .max && owner.checkInvariants())
    }

    @Test func sharedImportsAreChargedOnceUntilTheirLastWindowLeaves() {
        var ledger = ResidencyLedger()
        let key = SharedHandleKey(deviceEpoch: 4, owner: .nativeSurfaceImports, handleID: 100)
        var value = OwnerResidency()
        value.addPinned(4096, 1024)
        for id: UInt64 in [1, 2] {
            var window = WindowResidency(deviceEpoch: 4, windowID: id)
            window[.cpuGlyphAtlas].addPinned(100, 90)
            window[.imageAtlas].addEvictable(200, 180)
            ledger.recordWindow(window)
            ledger.recordShared(windowID: id, allocation: SharedAllocation(key: key, residency: value))
        }
        ledger.recordShared(windowID: 1, allocation: SharedAllocation(key: key, residency: value))
        let summary = ledger.aggregate()
        #expect(summary.sharedHandleCount == 1 && summary.windowCount == 2)
        #expect(summary.cpuHeap.allocatedBytes == 200 && summary.gpuLogical.allocatedBytes == 4496)
        #expect(summary.checkInvariants())
        ledger.releaseShared(windowID: 1, key: key)
        #expect(ledger.aggregate().sharedHandleCount == 1)
        ledger.removeWindow(2)
        #expect(ledger.aggregate().sharedHandleCount == 0)
        #expect(ledger.window(1)?.totalEvictableGPUBytes == 200)
        #expect(ledger.formatPoolReport().contains("owner=cpu_glyph_atlas domain=cpu_heap alloc=100"))
    }

    @Test func reusedHandleInNewEpochRemainsIndependent() {
        var ledger = ResidencyLedger()
        for epoch: UInt64 in [4, 5, 6] {
            ledger.recordWindow(WindowResidency(deviceEpoch: epoch, windowID: epoch))
            var value = OwnerResidency()
            value.addPinned(100 * epoch, 100 * epoch)
            let key = SharedHandleKey(deviceEpoch: epoch, owner: .imageAtlas, handleID: 1)
            ledger.recordShared(windowID: epoch, allocation: SharedAllocation(key: key, residency: value))
        }
        #expect(ledger.aggregate().gpuLogical.allocatedBytes == 1500)
        #expect(ledger.aggregate(forEpoch: 5).gpuLogical.allocatedBytes == 500)
        #expect(ledger.advanceDeviceEpoch(5) == 2)
        #expect(ledger.purgeDeviceEpoch(5) == 2)
        #expect(ledger.aggregate().gpuLogical.allocatedBytes == 600)
        #expect(ledger.aggregate().deviceEpoch == 6)
    }

    @Test func layerPoolDetailsReconcileWithoutDoubleCounting() {
        var usage = GpuResourceUsage(deviceEpoch: 44, windowID: 7)
        for kind in GpuResourceKind.allCases {
            usage[kind].add(bytes: 37, count: 2)
        }
        let sample = usage.residencySample(detail: .layerPools)
        #expect(sample.reconciles())
        #expect(sample.residency.gpuLogicalTotals.allocatedBytes == usage.total.bytes)
        #expect(sample.residency[.instanceBuffers].allocations == 4)
        #expect(sample.layerPools?[.retainedDamage].evictableBytes == 37)
        #expect(sample.layerPools?[.spare].usedBytes == 0)
        #expect(sample.layerPools?.total == sample.residency[.layerSurfaces])
        #expect(sample.residency == usage.windowResidency())
        #expect(usage.residencySample(detail: .owners).layerPools == nil)
    }
}
