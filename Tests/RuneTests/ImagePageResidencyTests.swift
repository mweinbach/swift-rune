import Testing
@testable import Rune

@Suite("Image atlas residency")
struct ImagePageResidencyTests {
    private let allocation: UInt64 = 1_024 * 64 * 4
    private let liveRows: UInt64 = 1_024 * 20 * 4

    private func usage(pages: [UInt64], standIn: Bool = true) -> GpuResourceUsage {
        var usage = GpuResourceUsage()
        for bytes in pages where bytes > 0 { usage[.imageAtlas].add(bytes: bytes) }
        if standIn { usage[.imageAtlas].add(bytes: 4) }
        usage.imagePageBytes = pages
        return usage
    }

    @Test func shownCachedAndForgottenTexturesRetainOnlyLiveRows() throws {
        let image = Pixels.fromRGBA(width: 20, height: 20, rgba: [UInt8](repeating: 255, count: 1_600))
        var atlas = ImageAtlas()
        let placed = atlas.place(image, drawnSize: SIMD2(20, 20))
        try #require(placed != nil)
        atlas.endFrame()
        let usage = usage(pages: [allocation, 0, allocation])
        func residency(_ atlas: ImageAtlas) -> OwnerResidency {
            usage.residencySample(detail: .owners, images: atlas).residency[.imageAtlas]
        }
        let shown = residency(atlas)
        #expect(shown.allocatedBytes == 2 * allocation + 4 && shown.allocations == 3)
        #expect(shown.usedBytes == liveRows + 4)
        #expect(shown.pinnedBytes == allocation + 4 && shown.evictableBytes == allocation)
        atlas.endFrame()
        let cached = residency(atlas)
        #expect(cached.pinnedBytes == 4 && cached.evictableBytes == 2 * allocation)
        #expect(cached.usedBytes == liveRows + 4)
        atlas.rest()
        let forgotten = residency(atlas)
        #expect(forgotten.pinnedBytes == 4 && forgotten.usedBytes == 4)
        #expect(forgotten.evictableBytes == 2 * allocation && forgotten.checkInvariants())
        withExtendedLifetime(image) {}
    }

    @Test func mismatchedAndManualSnapshotsStayConservative() {
        var snapshot = usage(pages: [allocation])
        snapshot.imagePageBytes = [allocation / 2]
        let mismatch = snapshot.residencySample(detail: .owners, images: ImageAtlas()).residency[.imageAtlas]
        #expect(mismatch.usedBytes == allocation + 4 && mismatch.pinnedBytes == mismatch.allocatedBytes)
        snapshot[.imageAtlas].add(bytes: 44)
        #expect(snapshot.imagePageBytes == nil)
        let manual = snapshot.residencySample(detail: .owners, images: ImageAtlas()).residency[.imageAtlas]
        #expect(manual.pinnedBytes == allocation + 48 && manual.evictableBytes == 0)
    }

    @Test func runtimeRecycledRectanglesStopContributingToUsedRows() {
        let runtime = Runtime(state: 0, viewport: Vec2(32, 32)) { _, _ in el() }
        let pin = RGBA8Atlas(width: 1_024, height: 20)
        let transient = RGBA8Atlas(width: 1_024, height: 34)
        runtime.imagePacker.beginPaint()
        _ = runtime.imagePacker.insert(pin)
        _ = runtime.imagePacker.insert(transient)
        runtime.imagePacker.finishPixelPaint()
        let snapshot = usage(pages: [allocation], standIn: false)
        runtime.publishGpuSnapshots(snapshot)
        #expect(runtime.residencySnapshot()[.imageAtlas].usedBytes == 1_024 * 54 * 4)
        runtime.imagePacker.beginPaint()
        _ = runtime.imagePacker.insert(pin)
        runtime.imagePacker.finishPixelPaint()
        runtime.publishGpuSnapshots(snapshot)
        let kept = runtime.residencySnapshot()[.imageAtlas]
        #expect(kept.usedBytes == liveRows && kept.pinnedBytes == allocation)
        runtime.imagePacker.beginPaint()
        runtime.imagePacker.finishPixelPaint()
        runtime.publishGpuSnapshots(snapshot)
        let empty = runtime.residencySnapshot()[.imageAtlas]
        #expect(empty.usedBytes == 0 && empty.evictableBytes == allocation)
    }

    #if canImport(Metal) || canImport(CRuneOffscreenGL)
    @Test func offscreenRendererPublishesActualTextureAndShelfBytes() throws {
        let renderer: OffscreenGPURenderer
        do { renderer = try OffscreenGPURenderer() }
        catch OffscreenRenderError.unavailable { return }
        let bitmap = RGBA8Atlas(width: 20, height: 20, texels: [UInt8](repeating: 255, count: 1_600))
        let runtime = Runtime(state: 0, viewport: Vec2(32, 32)) { _, _ in image(bitmap).size(20, 20) }
        let frame = runtime.renderFrame(at: 0)
        _ = try renderer.renderOffscreen(frame)
        let snapshot = renderer.gpuResourceUsage(windowID: runtime.runtimeId)
        let allocated = snapshot.bytes(.imageAtlas)
        #expect(snapshot.imagePageBytes?.first == allocation)
        runtime.publishGpuSnapshots(snapshot)
        let measured = runtime.residencySnapshot()[.imageAtlas]
        #expect(measured.allocatedBytes == allocated && measured.pinnedBytes == allocated)
        #expect(measured.usedBytes + allocation == allocated + liveRows)
    }
    #endif
}
