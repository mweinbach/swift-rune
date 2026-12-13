#if DEBUG && !os(WASI)
import Foundation
import Testing
@testable import Rune

private final class SharedTailUploader: GpuImageUploader, @unchecked Sendable {
    final class Texture: Sendable {}
    private final class Region: Sendable {
        let owner: SharedTailUploader
        let rect: SIMD4<UInt32>
        init(_ owner: SharedTailUploader, _ rect: SIMD4<UInt32>) {
            self.owner = owner
            self.rect = rect
        }
        deinit { owner.release(rect) }
    }

    let texture = Texture()
    let deviceKey: UInt64 = 0x7000_6505
    let pageID: UInt64 = 99
    let maxTextureDim: UInt32 = 4096
    let token = GpuImageLifetime()
    var isLive: Bool { token.isLive }
    private let lock = NSLock()
    private var shelf = TailShelfAllocator()
    private var allocated = 0
    private var wakeCounter = 0
    private var queued: [GpuUploadPayload] = []
    let delaySmallLevels: Bool

    init(delaySmallLevels: Bool = false) {
        self.delaySmallLevels = delaySmallLevels
    }

    var leases: Int { lock.withLock { allocated } }
    var wakes: Int { lock.withLock { wakeCounter } }
    var pending: Int { lock.withLock { queued.count } }
    func noteWake() { lock.withLock { wakeCounter += 1 } }

    func enqueue(_ payload: GpuUploadPayload) -> Bool {
        guard payload.targetTailLevel != nil else { return false }
        if delaySmallLevels {
            lock.withLock { queued.append(payload) }
            return true
        }
        return publishTailSync(payload)
    }

    func publishNext() -> Bool {
        let payload = lock.withLock { queued.isEmpty ? nil : queued.removeFirst() }
        return payload.map(publishTailSync) ?? false
    }

    func publishTailSync(_ payload: GpuUploadPayload) -> Bool {
        let first = ImageResidency.firstTailLevel(baseSize: payload.size, mipCount: payload.mipCount)
        guard let level = payload.targetTailLevel ?? first?.level,
              let mip = payload.rgbaMip(level), mip.width <= 64, mip.height <= 64 else { return false }
        if payload.hasLiveTailLevel(deviceKey, level) { return true }
        let meta = TailPageMeta.rgba8
        let rect: SIMD4<UInt32>? = lock.withLock {
            guard let (x, y) = shelf.allocate(meta, mip.width, mip.height, meta.size.x, meta.size.y) else { return nil }
            if allocated == 0 {
                ImageResidency.registerDeviceTailPage(deviceKey: deviceKey, pageID: pageID, bytes: meta.bytes)
            }
            allocated += 1
            return SIMD4(x, y, mip.width, mip.height)
        }
        guard let rect else { return false }
        let written = payload.publishTail(PublishedTail(
            deviceKey: deviceKey, generation: payload.generation, level: level, pageID: pageID,
            pageSize: meta.size, rect: rect, meta: meta, gamut: payload.gamut,
            pageTexture: texture, lease: Region(self, rect), lifetime: token
        ))
        if written && payload.targetTailLevel != nil { payload.notifyTailPublished() }
        return written
    }

    private func release(_ rect: SIMD4<UInt32>) {
        lock.withLock {
            shelf.free(.rgba8, rect.x, rect.y, rect.z, TailPageMeta.rgba8.size.x)
            allocated -= 1
            if allocated == 0 { ImageResidency.unregisterDeviceTailPage(deviceKey: deviceKey, pageID: pageID) }
        }
    }
}

@Suite("Device-shared image tails")
struct ImageDeviceTailTests {
    private func image(_ uploader: SharedTailUploader) throws -> CachedImage {
        let cache = ImageCache(wake: { uploader.noteWake() })
        let data = [UInt8](repeating: 127, count: 256 * 256 * 4)
        let png = try PortablePNG.encode(width: 256, height: 256, rgba: data)
        let image = cache.loadWithLimits(png, limits: .new().withMips(true))
        _ = try image.wait(timeout: 10).get()
        return image
    }

    @Test func readyImageHasOneWakeAndSharesAllTailRegionsAcrossWindows() throws {
        try ImageResidency.$testCoordinator.withValue(ImageBudgetCoordinator()) {
            let uploader = SharedTailUploader()
            ImageCache.setGpuBudget(.init(resident: 0))
            registerGpuUploader(uploader)
            defer { unregisterGpuUploader(uploader.deviceKey) }
            var first = ImageAtlas(), second = ImageAtlas()
            first.setBacking(.gpu)
            second.setBacking(.gpu)
            first.setGpuDeviceKey(uploader.deviceKey)
            second.setGpuDeviceKey(uploader.deviceKey)
            do {
                let image = try image(uploader)
                // Readiness is the acquire point for a synchronous decode-worker write.
                #expect(uploader.leases == 1)
                let deadline = ContinuousClock.now.advanced(by: .seconds(2))
                while uploader.wakes == 0 && ContinuousClock.now < deadline {
                    Thread.sleep(forTimeInterval: 0.001)
                }
                for length in [64, 32, 16] {
                    let size = SIMD2<Float>(repeating: Float(length))
                    let p = first.place(image.pixels, drawnSize: size)
                    let q = second.place(image.pixels, drawnSize: size)
                    let a = try #require(p)
                    let b = try #require(q)
                    #expect(a.rect.z == length && a.rect.w == length)
                    #expect(a.rect == b.rect)
                    let sa = try #require(first.sharedTailRef(at: a.page))
                    let sb = try #require(second.sharedTailRef(at: b.page))
                    #expect(sa.tailPageID == sb.tailPageID)
                    #expect(sa.texture as? SharedTailUploader.Texture === uploader.texture)
                    #expect(first.pages[a.page].dirty == nil && second.pages[b.page].dirty == nil)
                }
                #expect(uploader.leases == 3)
                #expect(uploader.wakes == 1)
                #expect(ImageCache.gpuStats().residentBytes == 0)
                #expect(ImageCache.gpuStats().tailBytes == 262_144)
                #expect(ImageCache.gpuStats().textures == 1)
                first.endFrame()
                second.endFrame()
                withExtendedLifetime(image) {}
            }
            #expect(uploader.leases == 0)
            #expect(ImageCache.gpuStats() == GpuStats())
            first.endFrame()
            second.endFrame()
            #expect(first.pages.isEmpty && second.pages.isEmpty)
        }
    }

    @Test func smallerLevelCoalescesAndFallsBackUntilWorkerPublishes() throws {
        try ImageResidency.$testCoordinator.withValue(ImageBudgetCoordinator()) {
            let uploader = SharedTailUploader(delaySmallLevels: true)
            ImageCache.setGpuBudget(.init(resident: 0))
            registerGpuUploader(uploader)
            defer { unregisterGpuUploader(uploader.deviceKey) }
            let image = try image(uploader)
            var atlas = ImageAtlas()
            atlas.setBacking(.gpu)
            atlas.setGpuDeviceKey(uploader.deviceKey)
            for _ in 0..<3 {
                let result = atlas.placeAtFilteredHeld(image.pixels, drawnSize: [16, 16])
                let fallback = try #require(result)
                #expect(fallback.placed.rect.z == 64 && fallback.held == nil)
                atlas.endFrame()
            }
            #expect(uploader.pending == 1)
            #expect(uploader.publishNext())
            let written = atlas.placeAtFilteredHeld(image.pixels, drawnSize: [16, 16])
            let final = try #require(written)
            let held = try #require(final.held)
            #expect(final.placed.rect.z == 16)
            #expect(atlas.canHold(held))
            var packer = WindowImageAtlas.Packer(backing: .gpu, gpuDeviceKey: uploader.deviceKey)
            var playback = ImagePlayback()
            let value = playback.sample(image.pixels, at: 0)
            let sample = try #require(value)
            packer.beginPaint()
            let hit = packer.placeIfReady(sample, for: image.pixels.id, drawnSize: [16, 16],
                                          filter: .linear, source: image.pixels, retain: true)
            let frameHeld = try #require(hit?.held)
            packer.finishPixelPaint()
            #expect(packer.atlas.sharedTailRef?.tailPageID == uploader.pageID)
            #expect(packer.canHold(frameHeld))
            uploader.token.invalidate()
            #expect(!atlas.canHold(held))
            #expect(!packer.canHold(frameHeld))
            withExtendedLifetime(image) {}
        }
    }
}
#endif
