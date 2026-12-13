#if DEBUG && !os(WASI)
import Foundation
import Testing
@testable import Rune

@Suite("Shared GPU image budget")
struct ImageResidencyTests {
    private let headBytes: UInt64 = 192 * 192 * 4

    private func photo(_ seed: UInt8, in cache: ImageCache, side: Int = 192, mips: Bool = false) throws -> CachedImage {
        var rgba = [UInt8](repeating: 255, count: side * side * 4)
        for i in stride(from: 0, to: rgba.count, by: 4) { rgba[i] = seed }
        let png = try PortablePNG.encode(width: side, height: side, rgba: rgba)
        let image = cache.loadWithLimits(png, limits: .new().withGpuOnly(true).withMips(mips))
        _ = try image.wait(timeout: 10).get()
        return image
    }

    private func finishUploads(_ atlas: inout ImageAtlas) {
        for page in atlas.pages.indices where atlas.pages[page].isActive {
            if let upload = atlas.takeStandaloneUpload(page) {
                atlas.finishStandaloneUpload(page, upload: upload)
            } else if let upload = atlas.takeBlockUpload(page) {
                atlas.finishBlockUpload(page, upload: upload)
            } else if case .block = atlas.pages[page].tailMeta {
                atlas.drainBlockTailUploads(at: page, forceFull: false, nativeOK: true) { _, _, _, _, _ in }
            } else if atlas.pages[page].imageTextureSource == nil {
                atlas.drainPageUploads(at: page) { _, _, _, _, _ in }
            }
        }
    }

    @Test func offscreenGPUOnlyImageSurvives600FramesWithoutReloading() throws {
        try ImageResidency.$testCoordinator.withValue(ImageBudgetCoordinator()) {
            let budget = headBytes * 20
            ImageCache.setGpuBudget(GpuBudget(resident: budget))
            let cache = ImageCache()
            var atlas = ImageAtlas()
            atlas.setBacking(.gpu)
            let images = try (0..<20).map { try photo(UInt8($0), in: cache) }
            for image in images {
                let hitResult = atlas.place(image.pixels, drawnSize: [192, 192])
                let hit = try #require(hitResult)
                #expect(atlas.pages[hit.page].standaloneMeta?.mipCount == 1)
                finishUploads(&atlas)
                #expect(image.decodedBytes == 0)
                atlas.endFrame()
                #expect(ImageCache.gpuStats().residentBytes <= budget)
            }
            for _ in 0..<600 { atlas.endFrame() }
            #expect(atlas.residentBytes() == budget)
            #expect(ImageCache.gpuStats().residentBytes == budget)
            #expect(atlas.place(images[0].pixels, drawnSize: [192, 192]) != nil)
            #expect(images[0].decodedBytes == 0)
            #expect(images[0].state.gpuOnly?.isReloading == false)
        }
    }

    @Test func crossCacheLRUAndInFrameProtection() throws {
        try ImageResidency.$testCoordinator.withValue(ImageBudgetCoordinator()) {
            ImageCache.setGpuBudget(.init(resident: 3 * headBytes))
            let cache = ImageCache(), secondCache = ImageCache()
            let images = try (0..<6).map { try photo(UInt8($0), in: $0 < 3 ? cache : secondCache) }
            var first = ImageAtlas(), second = ImageAtlas()
            first.setBacking(.gpu)
            second.setBacking(.gpu)
            for image in images.prefix(3) {
                #expect(first.place(image.pixels, drawnSize: [192, 192]) != nil)
                finishUploads(&first)
                first.endFrame()
            }
            #expect(first.place(images[0].pixels, drawnSize: [192, 192]) != nil)
            for image in images.suffix(3) {
                #expect(second.place(image.pixels, drawnSize: [192, 192]) != nil)
                finishUploads(&second)
            }
            #expect(ImageCache.gpuStats().residentBytes == 4 * headBytes)
            #expect(ImageResidency.headStateForTest(images[0].pixels.id) == .resident)
            #expect(ImageResidency.headStateForTest(images[1].pixels.id) == nil)
            #expect(ImageResidency.headStateForTest(images[2].pixels.id) == nil)
            first.endFrame()
            second.endFrame()
            #expect(ImageCache.gpuStats().residentBytes == 3 * headBytes)
            #expect(ImageResidency.headStateForTest(images[0].pixels.id) == nil)
            for image in images.suffix(3) {
                #expect(ImageResidency.headStateForTest(image.pixels.id) == .resident)
            }
        }
    }

    @Test func deadHandleIsReapedAheadOfTheLiveOldest() throws {
        try ImageResidency.$testCoordinator.withValue(ImageBudgetCoordinator()) {
            ImageCache.setGpuBudget(.init(resident: 2 * headBytes))
            let cache = ImageCache()
            let live = try photo(9, in: cache)
            var atlas = ImageAtlas()
            atlas.setBacking(.gpu)
            #expect(atlas.place(live.pixels, drawnSize: [192, 192]) != nil)
            finishUploads(&atlas)
            atlas.endFrame()
            weak var dead: Pixels?
            do {
                let transient = try photo(10, in: ImageCache())
                dead = transient.pixels
                #expect(atlas.place(transient.pixels, drawnSize: [192, 192]) != nil)
                finishUploads(&atlas)
                atlas.endFrame()
            }
            #expect(dead == nil)
            atlas.endFrame()
            #expect(ImageCache.gpuStats().residentBytes == headBytes)
            #expect(ImageResidency.headStateForTest(live.pixels.id) == .resident)
        }
    }

    @Test func pressureDistinguishesShownHiddenVolatileAndPurged() throws {
        try ImageResidency.$testCoordinator.withValue(ImageBudgetCoordinator()) {
            ImageCache.setGpuBudget(.init(resident: 4 * headBytes, volatile: 4 * headBytes))
            ImageResidency.setMockPurgeableForTest(true)
            let cache = ImageCache()
            let images = try (0..<4).map { try photo(UInt8($0), in: cache) }
            var atlas = ImageAtlas()
            atlas.setBacking(.gpu)
            for image in images { #expect(atlas.place(image.pixels, drawnSize: [192, 192]) != nil) }
            finishUploads(&atlas)
            atlas.endFrame()
            let hitResult = atlas.placeAtFilteredHeld(images[0].pixels, drawnSize: [192, 192])
            let hit = try #require(hitResult)
            let hold = try #require(hit.held)
            atlas.endFrame()
            atlas.trimUnused()
            #expect(ImageCache.gpuStats().residentBytes == 4 * headBytes)
            atlas.rest()
            #expect(ImageCache.gpuStats().residentBytes == headBytes)
            #expect(ImageCache.gpuStats().volatileBytes == 3 * headBytes)
            #expect(atlas.canHold(hold))
            atlas.restUnseen()
            #expect(!atlas.canHold(hold))
            #expect(ImageCache.gpuStats().residentBytes == 0)
            #expect(ImageCache.gpuStats().volatileBytes == 4 * headBytes)
            #expect(atlas.place(images[0].pixels, drawnSize: [192, 192]) != nil)
            atlas.endFrame()
            #expect(ImageResidency.purgeAllVolatileForTest() == 3)
            #expect(atlas.place(images[1].pixels, drawnSize: [192, 192]) == nil)
            atlas.onMemoryPressure(critical: true, unseen: false)
            #expect(ImageCache.gpuStats().volatileBytes == 0)
            #expect(ImageCache.gpuStats().residentBytes == headBytes)
            atlas.onMemoryPressure(critical: true, unseen: true)
            #expect(ImageCache.gpuStats().residentBytes == 0)
        }
    }

    @Test func evictedHeadPaintsLargestTailWhileReloading() throws {
        try ImageResidency.$testCoordinator.withValue(ImageBudgetCoordinator()) {
            let head = ImageResidency.rgbaHeadBytes(baseSize: [256, 256], mipCount: 9)
            #expect(head == 327_680)
            ImageCache.setGpuBudget(.init(resident: head + 256 * 256 * 4))
            let cache = ImageCache()
            let first = try photo(80, in: cache, side: 256, mips: true)
            let second = try photo(81, in: cache, side: 256, mips: true)
            var atlas = ImageAtlas()
            atlas.setBacking(.gpu)
            for image in [first, second] {
                let hitResult = atlas.place(image.pixels, drawnSize: [256, 256])
                let hit = try #require(hitResult)
                #expect(atlas.pages[hit.page].standaloneMeta?.mipCount == 2)
                let smallResult = atlas.place(image.pixels, drawnSize: [32, 32])
                let small = try #require(smallResult)
                #expect(atlas.pages[small.page].tailMeta == .rgba8)
                finishUploads(&atlas)
                atlas.endFrame()
                #expect(image.decodedBytes == 0)
            }
            #expect(ImageResidency.headStateForTest(first.pixels.id) == nil)
            #expect(atlas.pages.filter({ $0.isTailPage }).count == 1)
            let fallbackResult = atlas.placeAtFilteredHeld(first.pixels, drawnSize: [256, 256])
            let fallback = try #require(fallbackResult)
            #expect(fallback.held == nil)
            #expect(fallback.placed.rect.z == 64 && fallback.placed.rect.w == 64)
            let page = fallback.placed.page, rect = fallback.placed.rect
            let offset = Int(rect.y * atlas.pages[page].width + rect.x) * 4
            let bytes = atlas.readPageRGBA(at: page)
            #expect(abs(Int(bytes[offset]) - 80) <= 1)
            #expect(bytes[offset + 3] == 255)
        }
    }

    @Test func hundredCompressedTailsShareOneBlockPage() throws {
        try ImageResidency.$testCoordinator.withValue(ImageBudgetCoordinator()) {
            let head: UInt64 = 193_536
            let budget = 20 * head
            ImageCache.setGpuBudget(.init(resident: budget))
            let cache = ImageCache()
            var atlas = ImageAtlas()
            atlas.setBacking(.gpu)
            let format = BlockFormat.astc(w: 4, h: 4)
            #expect(ImageResidency.blockHeadBytes(format: format, baseSize: [512, 288], mipCount: 4) == head)
            var retained: [CachedImage] = []
            for seed in UInt8(0)..<100 {
                var levels: [[UInt8]] = []
                for level in 0..<4 {
                    let count = try #require(format.levelByteLen(width: 512 >> level, height: 288 >> level))
                    levels.append([UInt8](repeating: seed, count: count))
                }
                let image = cache.blocks(ImageId.contentHash(Data([seed])), Blocks(
                    format: format, size: [512, 288], levels: levels
                ))
                _ = try image.wait(timeout: 10).get()
                retained.append(image)
                let hitResult = atlas.place(image.pixels, drawnSize: [454, 255])
                let hit = try #require(hitResult)
                #expect(atlas.pages[hit.page].blockMeta?.mipCount == 3)
                finishUploads(&atlas)
                atlas.endFrame()
                #expect(ImageCache.gpuStats().residentBytes <= budget)
            }
            try withExtendedLifetime(retained) {
                #expect(atlas.pages.filter({ $0.isTailPage }).count == 1)
                let pageResult = atlas.pages.indices.first(where: { atlas.pages[$0].isTailPage })
                let page = try #require(pageResult)
                var offsets: Set<SIMD2<UInt32>> = []
                let wrote = atlas.drainBlockTailUploads(at: page, forceFull: true, nativeOK: true) { x, y, w, h, data in
                    #expect(w == 64 && h == 36)
                    #expect(data.count == 2_304)
                    offsets.insert([x, y])
                }
                #expect(wrote && offsets.count == retained.count)
                #expect(ImageCache.gpuStats().residentBytes == budget)
                #expect(ImageCache.gpuStats().tailBytes == 262_144)
                #expect(ImageCache.gpuStats().textures == 21)
                ImageCache.setGpuBudget(.init(resident: budget - head))
                #expect(ImageCache.gpuStats().residentBytes == budget - head)
                #expect(ImageCache.gpuStats().tailBytes == 262_144)
            }
        }
    }
}

private final class TestHeadControl: GpuHeadControl, @unchecked Sendable {
    private let lock = NSLock()
    private var drops = 0
    private var purged = false
    let allowsVolatility: Bool
    var releases: Int { lock.withLock { drops } }
    init(allowsVolatility: Bool = true) { self.allowsVolatility = allowsVolatility }

    func setVolatile() -> Bool {
        _ = ImageCache.gpuStats()
        return allowsVolatility
    }

    func makeNonVolatile() -> Bool {
        _ = ImageCache.gpuStats()
        return lock.withLock { !purged }
    }

    func purgeEmptyForTest() -> Bool {
        _ = ImageCache.gpuStats()
        return lock.withLock { purged = true; return true }
    }

    func release() {
        _ = ImageCache.gpuStats()
        lock.withLock { drops += 1 }
    }
}

extension ImageResidencyTests {
    @Test func controlCallbacksCanReenterAndFailedVolatilityDropsImmediately() {
        ImageResidency.$testCoordinator.withValue(ImageBudgetCoordinator()) {
            ImageCache.setGpuBudget(.init(resident: 10, volatile: 100))
            let scope = ImageResidency.deviceScope(6)
            let failed = TestHeadControl(allowsVolatility: false)
            ImageResidency.registerHead(HeadRegistration(
                scope: scope, sourceID: 4, generation: 8, bytes: 50, control: failed, supportsPurgeable: true
            ))
            #expect(failed.releases == 1)
            #expect(ImageCache.gpuStats() == GpuStats())
            let control = TestHeadControl()
            ImageResidency.registerHead(HeadRegistration(
                scope: scope, sourceID: 7, generation: 2, bytes: 50, control: control, supportsPurgeable: true
            ))
            #expect(ImageCache.gpuStats().volatileBytes == 50)
            #expect(ImageResidency.purgeAllVolatileForTest() == 1)
            #expect(ImageResidency.touchOrPromoteHead(scope: scope, sourceID: 7, generation: 2, atlasID: 3) == .purged)
            #expect(control.releases == 1)
            #expect(ImageCache.gpuStats() == GpuStats())
        }
    }

    @Test func pinProtectsThroughSubmitAndIdentityEvictionDoesNotReleaseReplacement() {
        ImageResidency.$testCoordinator.withValue(ImageBudgetCoordinator()) {
            ImageCache.setGpuBudget(.init(resident: 20))
            let scope = ImageResidency.deviceScope(9)
            let control = TestHeadControl()
            ImageResidency.registerHead(HeadRegistration(
                scope: scope, sourceID: 29, generation: 9, bytes: 20, atlasID: 72,
                control: control, supportsPurgeable: false
            ))
            ImageResidency.finishAtlasFrame(atlasID: 72, deferUnpinUntilSubmit: true)
            ImageCache.setGpuBudget(.init())
            #expect(control.releases == 0)
            ImageResidency.unpinAtlasAfterSubmit(72)
            ImageCache.setGpuBudget(.init())
            #expect(control.releases == 1)

            let slot = GpuResidentSlot(), lifetime = GpuImageLifetime()
            #expect(slot.publishEntry(deviceKey: 9, generation: 9, alive: lifetime, handle: 70))
            #expect(slot.publishEntry(deviceKey: 9, generation: 10, alive: lifetime, handle: 71))
            slot.evictDevice(9) { ($0 as? Int) == 70 }
            #expect(slot.handle(deviceKey: 9, generation: 10) as? Int == 71)
            slot.evictDevice(9) { ($0 as? Int) == 71 }
            #expect(!slot.isResidentOn(9))
        }
    }

    @Test func zeroAndUnsetRestoreDrawOnlyAndShelfLifetimes() throws {
        try ImageResidency.$testCoordinator.withValue(ImageBudgetCoordinator()) {
            let cache = ImageCache()
            ImageCache.setGpuBudget(.init())
            let image = try photo(42, in: cache)
            var atlas = ImageAtlas()
            atlas.setBacking(.gpu)
            #expect(atlas.place(image.pixels, drawnSize: [192, 192]) != nil)
            finishUploads(&atlas)
            atlas.endFrame()
            #expect(ImageResidency.headStateForTest(image.pixels.id) == .resident)
            atlas.endFrame()
            #expect(ImageResidency.headStateForTest(image.pixels.id) == nil)
            ImageCache.setGpuBudget(nil)
            #expect(ImageCache.gpuBudget() == nil)
            let legacy = cache.rgba(width: 192, height: 192, data: [UInt8](repeating: 200, count: 192 * 192 * 4))
            _ = try legacy.wait(timeout: 10).get()
            var traditional = ImageAtlas()
            let placed = traditional.place(legacy.pixels, drawnSize: [192, 192])
            let hit = try #require(placed)
            #expect(traditional.pages[hit.page].isShelf)
            #expect(!traditional.pages[hit.page].isTailPage)
            #expect(traditional.residentBytes() == UInt64(traditional.totalPixelBytes()))
        }
    }

    @Test func warmUploadPreservesPrimaryTailAfterCPURelease() throws {
        try ImageResidency.$testCoordinator.withValue(ImageBudgetCoordinator()) {
            ImageCache.setGpuBudget(.init(resident: 2_000_000))
            let image = try photo(211, in: ImageCache(), side: 256, mips: true)
            let owner = try #require(image.state.gpuOnly)
            let decoded = try #require(owner.snapshot)
            let lifetime = GpuImageLifetime()
            let payload = GpuUploadPayload(
                state: image.state, pixels: image.pixels, generation: image.pixels.generation,
                decoded: decoded, gpuOnly: owner
            )
            let control = TestHeadControl()
            let bytes = ImageResidency.rgbaHeadBytes(baseSize: payload.size, mipCount: payload.mipCount)
            let published = payload.publishWithBudget(
                deviceKey: 7, alive: lifetime, handle: 52, budgetHead: (bytes, control, false)
            )
            #expect(published === payload.slotWeak())
            #expect(image.decodedBytes == 0)
            var atlas = ImageAtlas()
            atlas.setBacking(.gpu)
            atlas.setGpuDeviceKey(7)
            #expect(atlas.place(image.pixels, drawnSize: [256, 256]) != nil)
            #expect(atlas.hasSlot(image.pixels, level: 2))
            #expect(atlas.pages.filter({ $0.isTailPage }).count == 1)
            #expect(!owner.isReloading)
            ImageResidency.evictDevice(7)
            #expect(control.releases == 1)
            withExtendedLifetime(lifetime) {}
        }
    }
}
#endif
