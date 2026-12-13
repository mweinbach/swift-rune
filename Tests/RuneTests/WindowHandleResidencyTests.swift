#if canImport(Dispatch)
import Dispatch
#endif
import Testing
@testable import Rune

struct WindowHandleResidencyTests {
    private func usage(_ bytes: UInt64, id: UInt64 = 1) -> GpuResourceUsage {
        var usage = GpuResourceUsage(deviceEpoch: 7, windowID: id)
        usage[.layerTargetsLive].add(bytes: bytes)
        usage[.layerTargetsSpare].add(bytes: bytes / 2)
        usage[.glyphAtlas].add(bytes: 4096)
        return usage
    }

    @Test func residencyAndUsageAreAbsentUntilPublishedAndAfterRelease() {
        let handle = WindowHandle(key: "empty")
        #expect(handle.residencyDetail() == .owners)
        #expect(handle.residencySample() == nil)
        #expect(handle.residency() == nil && handle.gpuResourceUsage() == nil)
        let usage = usage(8192), sample = usage.residencySample(detail: .layerPools)
        handle.syncGpuSnapshots(sample, usage: usage)
        #expect(handle.residencySample() == sample)
        #expect(handle.residency() == sample.residency && handle.gpuResourceUsage() == usage)
        handle.syncGpuSnapshots(nil, usage: nil)
        #expect(handle.residencySample() == nil)
        #expect(handle.residency() == nil && handle.gpuResourceUsage() == nil)
    }

    @Test func usageOnlyPublicationLeavesMatchingOwnerPoolPairIntact() throws {
        let handle = WindowHandle(key: "pair")
        let a = usage(8192).residencySample(detail: .layerPools)
        let b = usage(65536).residencySample(detail: .layerPools)
        let owners = usage(1024).residencySample(detail: .owners)
        handle.syncGpuSnapshots(a, usage: usage(8192))
        #expect(handle.residencySample() == a)
        handle.syncGpuSnapshots(b, usage: usage(65536))
        let sample = try #require(handle.residencySample())
        #expect(sample.reconciles() && sample == b)
        handle.setGpuResourceUsage(nil)
        #expect(handle.gpuResourceUsage() == nil && handle.residencySample() == b)
        handle.syncGpuSnapshots(owners, usage: nil)
        #expect(handle.residencySample()?.layerPools == nil)
        #expect(handle.residency() == owners.residency)
        handle.syncGpuSnapshots(a, usage: nil)
        #expect(handle.residencySample() == a)
    }

    @Test func detailIsPerWindowAndOwnersOnlyDropsStoredBreakdownImmediately() throws {
        let handle = WindowHandle(key: "detail")
        let runtime = Runtime<Int>(state: 0, viewport: Vec2(64, 32)) { _, _ in el() }
        runtime.attachGpuWindowHandle(handle)
        runtime.setGpuResourcesHosted(true)
        handle.setResidencyDetail(.layerPools)
        let usage = usage(8192, id: runtime.runtimeId)
        runtime.publishGpuSnapshots(usage)
        let sample = try #require(handle.residencySample())
        #expect(sample.residency == runtime.residencySnapshot())
        #expect(sample.layerPools == usage.residencySample(detail: .layerPools).layerPools)
        #expect(sample.reconciles())
        #expect(handle.gpuResourceUsage() == usage)
        #expect(WindowHandle(key: "other").residencyDetail() == .owners)
        handle.setResidencyDetail(.owners)
        #expect(handle.residencySample()?.layerPools == nil)
        #expect(handle.residency() == sample.residency)
        runtime.setGpuResourcesHosted(false)
        #expect(handle.residencySample() == nil && handle.gpuResourceUsage() == nil)
    }

    #if canImport(Dispatch)
    @Test func concurrentReadersNeverObserveOwnersFromAnotherPublication() {
        let handle = WindowHandle(key: "concurrent")
        let a = usage(8192, id: 9).residencySample(detail: .layerPools)
        let b = usage(1 << 20, id: 9).residencySample(detail: .layerPools)
        handle.syncGpuSnapshots(a, usage: nil)
        DispatchQueue.concurrentPerform(iterations: 2) { role in
            for index in 0..<20_000 {
                if role == 0 {
                    handle.syncGpuSnapshots(index.isMultiple(of: 2) ? b : a, usage: nil)
                } else if let read = handle.residencySample(), read == a || read == b, read.reconciles() {
                    continue
                } else {
                    Issue.record("A reader saw an incomplete or mismatched publication")
                    return
                }
            }
        }
    }
    #endif
}
