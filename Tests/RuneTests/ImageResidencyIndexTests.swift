#if DEBUG && !os(WASI)
import Foundation
import Testing
@testable import Rune

@Suite("Indexed atlas residency")
struct ImageResidencyIndexTests {
    private let headBytes: UInt64 = 193_536

    private func images(_ count: Int) throws -> [CachedImage] {
        let cache = ImageCache()
        let format = BlockFormat.astc(w: 4, h: 4)
        let levels = try (0..<4).map { level in
            [UInt8](repeating: UInt8(level), count: try #require(
                format.levelByteLen(width: 512 >> level, height: 288 >> level)
            ))
        }
        let blocks = Blocks(format: format, size: [512, 288], levels: levels)
        return (0..<count).map {
            var bytes = [UInt8](repeating: 0, count: 32)
            bytes[0] = UInt8(truncatingIfNeeded: $0)
            bytes[1] = UInt8(truncatingIfNeeded: $0 >> 8)
            return cache.blocks(ImageId(bytes: bytes), blocks)
        }
    }

    @Test func incrementalUploadReleaseStillDropsAllShadowPagesOnTheFirstHandover() throws {
        var atlas = ImageAtlas()
        let image = Pixels.fromRGBA(width: 16, height: 16, rgba: [UInt8](repeating: 213, count: 1024))
        let p = atlas.place(image, drawnSize: [16, 16])
        let placed = try #require(p)
        #expect(atlas.backing == .cpu && atlas.cpuBytes() > 0)
        atlas.releaseCpuPages(afterUpload: [])
        #expect(atlas.backing == .gpu && atlas.cpuBytes() == 0)
        let epoch = atlas.dirtyEpoch
        atlas.releaseCpuPages(afterUpload: [-1, .max, placed.page, placed.page])
        #expect(atlas.dirtyEpoch == epoch)
        atlas.setBacking(.cpu)
        let page = atlas.pages[placed.page]
        let index = Int(page.width * placed.rect.y + placed.rect.x) * 4
        #expect(page.data[index] == 213)
    }

    @Test func tailPagesDoNotDisplaceHeadsAndDieWithTheirLastSource() throws {
        try ImageResidency.$testCoordinator.withValue(ImageBudgetCoordinator()) {
            let budget = 4 * headBytes
            ImageCache.setGpuBudget(.init(resident: budget))
            var atlas = ImageAtlas()
            atlas.setBacking(.gpu)
            var images = try images(200)
            for image in images {
                let placed = atlas.place(image.pixels, drawnSize: [454, 255])
                try #require(placed != nil)
                atlas.endFrame()
            }
            #expect(ImageCache.gpuStats().residentBytes == budget)
            #expect(ImageCache.gpuStats().tailBytes >= 2 * 262_144)
            for image in images {
                let next = atlas.place(image.pixels, drawnSize: [454, 255])
                let placed = try #require(next)
                #expect(placed.rect.z > 0 && placed.rect.w > 0)
            }
            atlas.endFrame()
            images.removeAll()
            atlas.endFrame()
            #expect(ImageCache.gpuStats() == GpuStats())
            #expect(atlas.slotCount == 0)
        }
    }

    @Test func inactiveLibraryAddsNoSteadyFrameScans() throws {
        try ImageResidency.$testCoordinator.withValue(ImageBudgetCoordinator()) {
            ImageResidency.setMockPurgeableForTest(true)
            ImageCache.setGpuBudget(.init(resident: 48 << 20, volatile: 192 << 20))
            let library = try images(10_000)
            var atlas = ImageAtlas()
            atlas.setBacking(.gpu)
            let raw = Pixels.fromRGBA(width: 32, height: 32, rgba: [UInt8](repeating: 80, count: 4096))
            _ = atlas.place(raw, drawnSize: [32, 32])
            for (index, image) in library.enumerated() {
                if atlas.place(image.pixels, drawnSize: [454, 255]) == nil {
                    Issue.record("Missing ASTC placement at index \(index)")
                    return
                }
                if index % 100 == 99 {
                    _ = atlas.place(raw, drawnSize: [32, 32])
                    atlas.endFrame()
                }
            }
            #expect(atlas.slotCount > 10_000)
            var dirty = [Int]()
            for _ in 0..<2 {
                for image in library.prefix(24) { _ = atlas.place(image.pixels, drawnSize: [454, 255]) }
                _ = atlas.place(raw, drawnSize: [32, 32])
                atlas.endFrame()
            }
            atlas.takeDirtyPages(&dirty)
            #expect(!dirty.isEmpty && dirty.count == Set(dirty).count)
            let before = atlas.slotVisits
            let epoch = atlas.dirtyEpoch
            for image in library.prefix(24) {
                let result = atlas.place(image.pixels, drawnSize: [454, 255])
                let hit = try #require(result)
                _ = atlas.pageGpuHandle(hit.page, deviceKey: 0)
            }
            _ = atlas.place(raw, drawnSize: [32, 32])
            #expect(atlas.allShownCurrent)
            #expect(atlas.dirtyImages.isNone)
            atlas.endFrame()
            atlas.takeDirtyPages(&dirty)
            #expect(dirty.isEmpty)
            atlas.releaseCpuPages(afterUpload: dirty)
            #expect(atlas.dirtyEpoch == epoch)
            #expect(atlas.slotVisits == before)
            #expect(ImageCache.gpuStats().residentBytes <= 48 << 20)
            #expect(ImageCache.gpuStats().residentBytes >= 24 * headBytes)
            withExtendedLifetime(library) {}
        }
    }

    @Test(arguments: [false, true])
    func allocatingTheSameGenerationInAnotherWindowExpiresOldDraws(restFirst: Bool) throws {
        try ImageResidency.$testCoordinator.withValue(ImageBudgetCoordinator()) {
            ImageCache.setGpuBudget(.init(resident: headBytes))
            let images = try images(2)
            let a = images[0].pixels, b = images[1].pixels
            var first = ImageAtlas(), second = ImageAtlas()
            first.setBacking(.gpu)
            second.setBacking(.gpu)
            first.setGpuDeviceKey(5)
            second.setGpuDeviceKey(5)
            let size: SIMD2<Float> = [454, 255]
            let left = first.place(a, drawnSize: size)
            let right = second.placeAtFilteredHeld(a, drawnSize: size)
            let p = try #require(left)
            let held = try #require(right?.held)
            let identity = try #require(first.pages[p.page].blockMeta?.gpuAllocID)
            #expect(identity != 0)
            #expect(second.pages[held.placed.page].blockMeta?.gpuAllocID == identity)
            first.endFrame()
            second.endFrame()
            ImageResidency.unpinAtlasAfterSubmit(first.atlasID)
            ImageResidency.unpinAtlasAfterSubmit(second.atlasID)
            #expect(second.allShownCurrent)
            #expect(second.canHold(held))
            let generation = a.generation
            _ = first.place(b, drawnSize: size)
            first.endFrame()
            ImageResidency.unpinAtlasAfterSubmit(first.atlasID)
            #expect(ImageResidency.headStateForTest(a.id) == nil)
            _ = first.place(a, drawnSize: size)
            first.endFrame()
            ImageResidency.unpinAtlasAfterSubmit(first.atlasID)
            #expect(a.generation == generation)
            #expect(!second.allShownCurrent)
            #expect(!second.canHold(held))
            if restFirst {
                #expect(second.hasSlot(a))
                second.rest()
                #expect(!second.hasSlot(a))
            }
            let replaced = second.placeAtFilteredHeld(a, drawnSize: size)
            let current = try #require(replaced?.held)
            #expect(second.pages[current.placed.page].blockMeta?.gpuAllocID != identity)
            #expect(second.canHold(current))
            #expect(!second.canHold(held))
        }
    }

    @Test func changesAreQueuedOnceAndInvalidationForcesFullSync() {
        var atlas = ImageAtlas()
        let image = Pixels.fromRGBA(width: 4, height: 4, rgba: [UInt8](repeating: 127, count: 64))
        var pages = [Int]()
        let size: SIMD2<Float> = [4, 4]
        _ = atlas.place(image, drawnSize: size)
        _ = atlas.place(image, drawnSize: size)
        atlas.endFrame()
        let epoch = atlas.dirtyEpoch, full = atlas.fullSyncEpoch
        atlas.takeDirtyPages(&pages)
        #expect(pages == [0])
        atlas.takeDirtyPages(&pages)
        #expect(pages.isEmpty)
        atlas.invalidate()
        #expect(atlas.dirtyEpoch > epoch)
        #expect(atlas.fullSyncEpoch > full)
        let invalidated = atlas.fullSyncEpoch
        atlas.takeDirtyPages(&pages)
        #expect(pages == [0])
        _ = atlas.clear()
        #expect(atlas.fullSyncEpoch > invalidated)
        atlas.takeDirtyPages(&pages)
        #expect(pages.isEmpty)
    }
}
#endif
