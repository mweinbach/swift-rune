#if DEBUG && !os(WASI)
import Foundation
import RuneRef
import Testing
@testable import Rune

@Suite("Window image budget")
struct RuntimeImageResidencyTests {
    @Test func appBuilderSetsAndClearsGlobalPolicy() {
        ImageResidency.$testCoordinator.withValue(ImageBudgetCoordinator()) {
            let policy = GpuBudget(resident: 1_048_576, volatile: 8_388_608)
            let app = App(state: ()) { _, _ in el() }.imageGpuBudget(policy)
            #expect(ImageCache.gpuBudget() == policy)
            #expect(ImageAtlas().residencyBudget() == policy)
            #expect(ImageResidency.gpuBudgetActive())
            _ = app.imageGpuBudget(nil)
            #expect(ImageCache.gpuBudget() == nil)
            #expect(!ImageResidency.gpuBudgetActive())
        }
    }

    @Test func visibleFrameCanHoldButUnseenWindowOnlyRetainsTail() throws {
        try ImageResidency.$testCoordinator.withValue(ImageBudgetCoordinator()) {
            ImageCache.setGpuBudget(.init(resident: 2_000_000))
            let image = ImageCache().rgba(width: 256, height: 256, data: [UInt8](repeating: 255, count: 256 * 256 * 4))
            _ = try image.wait(timeout: 10).get()
            var packer = WindowImageAtlas.Packer(backing: .gpu, gpuDeviceKey: 17)
            var playback = ImagePlayback()
            let sampleValue = playback.sample(image.pixels, at: 0)
            let sample = try #require(sampleValue)
            packer.beginPaint()
            let result = packer.placeIfReady(sample, for: image.pixels.id, drawnSize: [256, 256],
                                             filter: .linear, source: image.pixels, retain: true)
            let hit = try #require(result)
            let held = try #require(hit.held)
            packer.finishPixelPaint()
            var frame = RenderFrame(width: 256, height: 256)
            packer.publish(into: &frame)
            #expect(frame.imageAtlasID == packer.atlasID)
            #expect(frame.imageBudgetScope == ImageResidency.deviceScope(17))
            #expect(frame.imagePages[hit.region.page].imageTextureSource?.atlasID == packer.atlasID)
            #expect(frame.imagePages.filter({ $0.tailMeta == .rgba8 }).count == 1)
            ImageResidency.unpinAtlasAfterSubmit(packer.atlasID)
            #expect(packer.canHold(held))
            packer.beginPaint()
            let retained = packer.hold(held)
            #expect(retained)
            packer.finishPixelPaint()
            ImageResidency.unpinAtlasAfterSubmit(packer.atlasID)
            packer.onMemoryPressure(critical: false, unseen: false)
            #expect(packer.canHold(held))
            packer.restUnseen()
            #expect(!packer.canHold(held))
            #expect(ImageCache.gpuStats().residentBytes == 0)
            #expect(ImageCache.gpuStats().tailBytes == 262_144)
            #expect(packer.pageCount == 1)
            #expect(packer.atlas.tailMeta == .rgba8)
        }
    }

    @Test func windowTailAcknowledgesOnlyCompletedUpload() throws {
        try ImageResidency.$testCoordinator.withValue(ImageBudgetCoordinator()) {
            ImageCache.setGpuBudget(.init(resident: 500_000))
            let png = try PortablePNG.encode(width: 48, height: 48, rgba: [UInt8](repeating: 255, count: 48 * 48 * 4))
            let image = ImageCache().loadWithLimits(png, limits: .new().withGpuOnly(true))
            _ = try image.wait(timeout: 10).get()
            var packer = WindowImageAtlas.Packer()
            var playback = ImagePlayback()
            let sampleValue = playback.sample(image.pixels, at: 0)
            let sample = try #require(sampleValue)
            packer.beginPaint()
            let hit = packer.placeIfReady(sample, for: image.pixels.id, drawnSize: [48, 48],
                                           filter: .linear, source: image.pixels, retain: false)
            #expect(hit != nil)
            packer.finishPixelPaint()
            #expect(image.decodedBytes > 0)
            let page = packer.atlas
            #expect(page.tailMeta == .rgba8)
            page.finishTailUpload()
            #expect(image.decodedBytes == 0)
            #expect(page.texels[0] == 255 && page.texels[3] == 255)
        }
    }
}
#endif
