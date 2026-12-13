#if !os(WASI)
import Foundation
import RuneRef
import Testing
@testable import Rune

private final class UploadProbe: GpuImageUploader, @unchecked Sendable {
    let deviceKey: UInt64
    let maxTextureDim: UInt32 = 16_384
    let lifetime = GpuImageLifetime()
    let ready = DispatchSemaphore(value: 0)
    let lock = NSLock()
    private var queue: [GpuUploadPayload] = []

    init(_ key: UInt64) {
        deviceKey = key
        registerGpuUploader(self)
    }

    var isLive: Bool { lifetime.isLive }

    func enqueue(_ payload: GpuUploadPayload) -> Bool {
        lock.withLock { queue.append(payload) }
        ready.signal()
        return true
    }

    func take(_ image: CachedImage) -> [GpuUploadPayload] {
        lock.withLock {
            defer { queue.removeAll { $0.id == image.id } }
            return queue.filter { $0.id == image.id }
        }
    }

    func close() {
        unregisterGpuUploader(deviceKey)
        lifetime.invalidate()
        for queued in lock.withLock({ queue }) { queued.cancel(deviceKey: deviceKey) }
    }
}

@Suite("Decode worker and per-device image residency", .serialized)
struct GpuImageUploadTests {
    private func photo(_ cache: ImageCache) throws -> CachedImage {
        let bytes = [UInt8](repeating: 215, count: 300 * 200 * 4)
        let png = try PortablePNG.encode(width: 300, height: 200, rgba: bytes)
        let image = cache.loadWithLimits(png, limits: .new().withGpuOnly(true))
        _ = try image.wait(timeout: 10).get()
        return image
    }

    @Test func pendingDecodeDeduplicatesAndEvictionIsImmediate() throws {
        let probe = UploadProbe(0x7000_0001)
        defer { probe.close() }
        let wake = DispatchSemaphore(value: 0)
        let cache = ImageCache(wake: { wake.signal() })
        let bytes = Data(repeating: 200, count: 300 * 200 * 4)
        let gate = ImageDecodeGate()
        let image = cache.request(id: .contentHash(bytes), input: .gated(.rgba(300, 200, bytes), gate))
        image.warm()
        #expect(!image.isReady && !image.isResidentOn(probe.deviceKey))
        #expect(probe.take(image).isEmpty)
        gate.release()
        _ = try image.wait(timeout: 10).get()
        try #require(wake.wait(timeout: .now() + 10) == .success)
        try #require(probe.ready.wait(timeout: .now() + 10) == .success)
        image.warm()
        let payloads = probe.take(image)
        try #require(payloads.count == 1)
        let payload = payloads[0]
        #expect(payload.id == image.id && payload.sourceId == image.pixels.id)
        #expect(payload.isAlive && !payload.isBlocks && payload.blockInfo == nil)
        #expect(payload.size == [300, 200] && payload.mipCount == image.mipCount)
        #expect(payload.rgbaMip(1)?.bytes.count == 150 * 100 * 4)
        #expect(payload.withRGBAMip(0) { _, _, data in data.count } == bytes.count)
        #expect(payload.rgbaMip(-1) == nil && payload.rgbaMip(payload.mipCount) == nil)
        #expect(!image.isResidentOn(probe.deviceKey))
        let slot = try #require(payload.publish(deviceKey: probe.deviceKey, alive: probe.lifetime, handle: 42))
        #expect(wake.wait(timeout: .now()) == .success)
        #expect(image.isResidentOn(probe.deviceKey))
        let handle = slot.handle(deviceKey: probe.deviceKey, generation: payload.generation)
        #expect(handle as? Int == 42)
        #expect(slot.handle(deviceKey: probe.deviceKey, generation: payload.generation &+ 1) == nil)
        slot.evictDevice(probe.deviceKey)
        #expect(!image.isResidentOn(probe.deviceKey))
        payload.publish(deviceKey: probe.deviceKey, alive: probe.lifetime, handle: 99)
        #expect(image.isResidentOn(probe.deviceKey))
        probe.lifetime.invalidate()
        #expect(!image.isResidentOn(probe.deviceKey))
    }

    #if DEBUG
    @Test func subMipProbeReportsEachLazyBuildOnce() {
        let bytes = Data(repeating: 255, count: 16 * 16 * 4)
        let chain = ImageMipChain(width: 16, height: 16, straight: bytes)
        takeSubMipBuildsOnCurrentThread()
        _ = chain.level(0)
        #expect(takeSubMipBuildsOnCurrentThread() == 0)
        _ = chain.level(2)
        #expect(takeSubMipBuildsOnCurrentThread() == 1)
        _ = chain.levels
        #expect(takeSubMipBuildsOnCurrentThread() == 0)
    }
    #endif

    @Test func thresholdsAndWorkerMipConstruction() throws {
        let cache = ImageCache()
        let large = cache.rgba(width: 1280, height: 720, data: [UInt8](repeating: 120, count: 1280 * 720 * 4))
        _ = try large.wait(timeout: 10).get()
        let materialized = try #require(large.state.decoded?.primaryMips.materializedBytes)
        #expect(materialized > 1280 * 720 * 4)
        let small = cache.rgba(width: 64, height: 64, data: [UInt8](repeating: 140, count: 64 * 64 * 4))
        _ = try small.wait().get()
        var atlas = ImageAtlas()
        let smallPlacement = atlas.place(small.pixels, drawnSize: [64, 64])
        let shelf = try #require(smallPlacement)
        #if DEBUG
        takeSubMipBuildsOnCurrentThread()
        #endif
        let largePlacement = atlas.place(large.pixels, drawnSize: [454, 256])
        let standalone = try #require(largePlacement)
        #expect(atlas.pages[shelf.page].standaloneMeta == nil)
        #expect(atlas.pages[standalone.page].standaloneMeta?.mipLevel == 1)
        #expect(standalone.page != shelf.page && standalone.rect == [0, 0, 640, 360])
        let source = try #require(atlas.takeStandaloneUpload(standalone.page))
        #expect(source.mipCount == large.mipCount)
        #expect(source.mip(1)?.bytes == atlas.readPageRGBA(at: standalone.page))
        #expect(large.state.decoded?.primaryMips.materializedBytes == materialized)
        #if DEBUG
        #expect(takeSubMipBuildsOnCurrentThread() == 0)
        #endif
        #expect(!isStandaloneSize(256, 256) && isStandaloneSize(257, 1))
        #expect(isStandaloneSize(1, 257))
    }

    @Test func deferredPlacementPublishesOnceAndResidentWarmDoesNotReload() throws {
        let probe = UploadProbe(0x7000_0002)
        defer { probe.close() }
        let wake = DispatchSemaphore(value: 0)
        let image = try photo(ImageCache(wake: { wake.signal() }))
        try #require(wake.wait(timeout: .now() + 10) == .success)
        #expect(image.decodedBytes > 0)
        var atlas = ImageAtlas()
        atlas.setBacking(.gpu)
        atlas.setGpuDeviceKey(probe.deviceKey)
        for _ in 0..<2 {
            let pending = atlas.place(image.pixels, drawnSize: [300, 200])
            #expect(pending == nil)
        }
        let payloads = probe.take(image)
        try #require(payloads.count == 1)
        payloads[0].publish(deviceKey: probe.deviceKey, alive: probe.lifetime, handle: 7)
        #expect(image.isResidentOn(probe.deviceKey) && image.decodedBytes == 0)
        #expect(wake.wait(timeout: .now()) == .success)
        let placement = atlas.place(image.pixels, drawnSize: [300, 200])
        let placed = try #require(placement)
        #expect(placed.rect == [0, 0, 300, 200])
        #expect(atlas.pageGpuHandle(placed.page, deviceKey: probe.deviceKey) as? Int == 7)
        #expect(atlas.pageGpuHandle(placed.page, deviceKey: 999) == nil)
        image.warm()
        #expect(probe.take(image).isEmpty && image.decodedBytes == 0)
        #expect(image.state.gpuOnly?.isReloading == false)
        #expect(wake.wait(timeout: .now()) == .timedOut)
    }

    @Test func pixelsWithoutCacheStateFallBackToSynchronousUpload() throws {
        let probe = UploadProbe(0x7000_0003)
        defer { probe.close() }
        let wake = DispatchSemaphore(value: 0)
        let cache = ImageCache(wake: { wake.signal() })
        let target = Pixels()
        cache.rgbaInto(target, width: 300, height: 200, data: [UInt8](repeating: 220, count: 300 * 200 * 4))
        try #require(wake.wait(timeout: .now() + 10) == .success)
        var atlas = ImageAtlas()
        atlas.setBacking(.gpu)
        atlas.setGpuDeviceKey(probe.deviceKey)
        let placement = atlas.place(target, drawnSize: [300, 200])
        let placed = try #require(placement)
        #expect(placed.rect == [0, 0, 300, 200])
        #expect(atlas.pages[placed.page].standaloneMeta != nil)
        #expect(atlas.takeStandaloneUpload(placed.page) != nil)
    }

    @Test func cancellationAndPublicationToDeadDeviceRetainPixels() throws {
        let probe = UploadProbe(0x7000_0005)
        defer { probe.close() }
        let wake = DispatchSemaphore(value: 0)
        let image = try photo(ImageCache(wake: { wake.signal() }))
        try #require(wake.wait(timeout: .now() + 10) == .success)
        image.warm()
        let first = try #require(probe.take(image).first)
        first.cancel(deviceKey: probe.deviceKey)
        image.warm()
        let retry = try #require(probe.take(image).first)
        probe.lifetime.invalidate()
        #expect(retry.publish(deviceKey: probe.deviceKey, alive: probe.lifetime, handle: 13) == nil)
        #expect(!image.isResidentOn(probe.deviceKey) && image.decodedBytes > 0)
        #expect(wake.wait(timeout: .now()) == .timedOut)
    }

    @Test func extremeDeviceKeysAndReloadTargets() throws {
        for key in [UInt64.min, UInt64.max] {
            let probe = UploadProbe(key)
            defer { probe.close() }
            let image = try photo(ImageCache())
            // Restrict the request to this queue, even if other suites are warming live renderers.
            #expect(image.state.dispatchGpuUpload(pixels: image.pixels, targetDevice: key))
            let payload = try #require(probe.take(image).first)
            let slot = try #require(payload.publish(deviceKey: key, alive: probe.lifetime, handle: key))
            #expect(image.isResident && image.isResidentOn(key))
            var atlas = ImageAtlas()
            atlas.setGpuDeviceKey(key)
            atlas.setBacking(.gpu)
            let placement = atlas.place(image.pixels, drawnSize: [64, 64])
            let placed = try #require(placement)
            #expect(atlas.pageGpuHandle(placed.page, deviceKey: key) as? UInt64 == key)
            slot.notePendingReload(key)
            slot.notePendingReload(key)
            let target = slot.takePendingReloadDevice()
            #expect(target == .some(.some(key)))
            slot.notePendingReload(key)
            slot.notePendingReload(~key)
            let all = slot.takePendingReloadDevice()
            #expect(all == .some(nil))
            let none = slot.takePendingReloadDevice()
            #expect(none == nil)
        }
    }
}
#endif
