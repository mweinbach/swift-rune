import Testing
@testable import Rune

@Suite("CPU glyph residency")
struct GlyphAtlasResidencyTests {
    @Test func evictionTrimsSlackWithoutTouchingLivePixelsOrUVs() throws {
        let atlas = GlyphAtlas()
        #expect(atlas.cpuResidency() == .zero)
        #expect(atlas.pageUsedRows(0) == 0)
        #expect(atlas.pageUsedRows(-1) == 0)
        #expect(!atlas.hasMasks)
        _ = try #require(atlas.placeMask(width: 4, height: 1250, bitmap: [UInt8](repeating: 219, count: 5000)))
        let initial = atlas.cpuResidency()
        #expect(initial.allocatedBytes >= 2048 * 2048)
        #expect(initial.pinnedBytes == initial.allocatedBytes)
        #expect(initial.evictableBytes == 0)
        #expect(initial.usedBytes >= 1250 * 2048)
        #expect(initial.checkInvariants())
        atlas.trimUnused()
        #expect(atlas.cpuResidency() == initial)
        atlas.resetAll()
        #expect(atlas.cpuResidency().evictableBytes == initial.allocatedBytes)
        let mask = [UInt8](repeating: 39, count: 16 * 16)
        let placement = try #require(atlas.placeMask(width: 16, height: 16, bitmap: mask))
        #expect(placement.page == 0)
        let before = atlas.cpuResidency()
        #expect(before.evictableBytes > 0)
        let dirty = atlas.dirtyRows(0)
        let region = atlas.atlas.texels.prefix(2048 * 20)
        atlas.trimUnused()
        let after = atlas.cpuResidency()
        #expect(after.allocatedBytes < initial.allocatedBytes)
        #expect(after.usedBytes == before.usedBytes && after.evictableBytes == 0)
        #expect(atlas.atlas.texels.prefix(2048 * 20) == region)
        #expect(atlas.dirtyRows(0)?.1 == dirty?.1)
        #expect(atlas.pageUsedRows(0) >= 16)
        #expect(atlas.pageUsedRows(99) == 0)
        atlas.trimUnused()
        #expect(atlas.cpuResidency() == after)
        atlas.releaseMasksKeepingBacking()
        #expect(!atlas.hasMasks)
        #expect(atlas.cpuResidency().allocatedBytes == 0)
    }

    @Test func runtimeMergesPerWindowCpuAndGpuSamples() throws {
        let runtime = Runtime(state: (), viewport: .init(90, 40)) { _, _ in el() }
        var gpu = WindowResidency(deviceEpoch: 4)
        gpu[.gpuGlyphAtlas].addPinned(8192, 6144)
        runtime.setGpuResidency(gpu)
        _ = try #require(runtime.textSystem.glyphAtlas.placeMask(
            width: 8, height: 8, bitmap: [UInt8](repeating: 180, count: 64)
        ))
        let combined = runtime.residencySnapshot()
        #expect(combined.windowID == runtime.runtimeId)
        #expect(combined.deviceEpoch == 4)
        #expect(combined[.gpuGlyphAtlas] == gpu[.gpuGlyphAtlas])
        #expect(combined[.cpuGlyphAtlas].allocatedBytes > 0)
        #expect(combined.checkInvariants())
        runtime.setGpuResourcesHosted(true)
        runtime.update { _, tx in tx.releaseDamageCopy() }
        let renderer: OffscreenGPURenderer? = nil
        #expect(!runtime.serviceGpuResources(renderer, at: 1))
        #expect(!runtime.takeReleaseDamageCopy())
        runtime.setGpuResourcesHosted(false)
        #expect(runtime.residencySnapshot()[.gpuGlyphAtlas] == .zero)
    }

    @Test func idleOutlineRowsReleaseWithoutLosingConfiguration() {
        let outlines = OutlineStore()
        outlines.setMaxTextureRows(6)
        #expect(outlines.cpuResidencyBytes() == .zero)
        // A fresh store is lazy. Warm and retire a real atlas row, then
        // finish its upload so the CPU can release the entire idle page.
        #expect(outlines.hint(Array(repeating: 1, count: 11)) != 0)
        outlines.reset()
        #expect(outlines.takeDirty() != nil)
        let original = outlines.cpuResidencyBytes()
        #expect(original.allocatedBytes > 0 && original.evictableBytes == original.allocatedBytes)
        outlines.trimUnused()
        #expect(outlines.cpuResidencyBytes() == .zero)
        #expect(outlines.maxTextureRows == 6)
    }
}
