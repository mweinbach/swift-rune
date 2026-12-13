import Testing
import RunePerf
@testable import Rune

@Suite("GPU memory in allocation site dumps")
struct GpuAllocationReportTests {
    @Test func contributesLiveWindowsWithoutRetainingThem() {
        let tracker = AllocTracker()
        let sites = GpuAllocationSites(tracker: tracker)
        let first = GpuRuntimeRequests(allocations: sites)
        var second: GpuRuntimeRequests? = GpuRuntimeRequests(allocations: sites)
        weak let lifetime = second
        var sample = GpuResourceUsage(deviceEpoch: 4, windowID: 7)
        sample[.glyphAtlas].add(bytes: 4096)
        sample[.instanceBuffers].add(bytes: 800, count: 2)
        first.snapshot = sample
        sample[.layerTargetsLive].add(bytes: 32)
        sample[.glyphAtlas].add(bytes: 16)
        second?.snapshot = sample
        let sections = tracker.snapshot().sections
        #expect(sections == [AllocSiteSection(
            name: "gpu",
            report: "textures 4 8240\nbuffers 4 1600\nallocations 8\nalloc 32 layer_targets_live\nalloc 8208 glyph_atlas\nalloc 1600 instance_buffers\n"
        )])
        second = nil
        #expect(lifetime == nil)
        #expect(tracker.snapshot().sections.first?.report ==
                "textures 1 4096\nbuffers 2 800\nallocations 3\nalloc 4096 glyph_atlas\nalloc 800 instance_buffers\n")
        first.snapshot = nil
        #expect(sites.report().isEmpty)
        #expect(!tracker.snapshot().formattedReport().contains("section gpu"))
    }

    @Test func saturatedTotalsAndDeviceReplacement() {
        let tracker = AllocTracker()
        let sites = GpuAllocationSites(tracker: tracker)
        let first = GpuRuntimeRequests(allocations: sites)
        let second = GpuRuntimeRequests(allocations: sites)
        var full = GpuResourceUsage()
        full[.uniformBuffers].add(bytes: .max, count: .max)
        first.snapshot = full
        second.snapshot = full
        #expect(sites.report().contains("buffers \(UInt32.max) \(UInt64.max)"))
        first.snapshot = GpuResourceUsage(deviceEpoch: 8)
        second.snapshot = nil
        #expect(sites.report() == "textures 0 0\nbuffers 0 0\nallocations 0\n")
    }
}
