#if DEBUG && canImport(Dispatch) && !os(WASI)
import Dispatch
import Foundation
import RuneRef
import Testing
@testable import Rune

@Suite("Background image publication", .serialized)
struct ImageUploadWorkerTests {
    private func solid(_ cache: ImageCache, value: UInt8) throws -> CachedImage {
        var bytes = Array(repeating: value, count: 300 * 128 * 4)
        for i in stride(from: 3, to: bytes.count, by: 4) { bytes[i] = 255 }
        let image = cache.rgba(width: 300, height: 128, data: bytes)
        _ = try image.wait(timeout: 10).get()
        return image
    }

    private func waitUntil(_ ready: () -> Bool) -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while !ready() && ContinuousClock.now < deadline { Thread.sleep(forTimeInterval: 0.001) }
        return ready()
    }

    @Test @MainActor func inFlightIsInvisibleAndAdoptionNeverReuploads() throws {
        let renderer: OffscreenGPURenderer
        do { renderer = try OffscreenGPURenderer() }
        catch OffscreenRenderError.unavailable { return }
        let key = renderer.deviceKey.rawValue
        let cache = ImageCache()
        let image = try solid(cache, value: 183)
        let halfway = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        installHalfWriteHook(deviceKey: key, imageId: image.id) {
            halfway.signal()
            _ = release.wait(timeout: .now() + 15)
        }
        defer {
            release.signal()
            clearHalfWriteHook(deviceKey: key, imageId: image.id)
        }
        try #require(image.state.dispatchGpuUpload(pixels: image.pixels, targetDevice: key))
        try #require(halfway.wait(timeout: .now() + 10) == .success)
        #expect(!image.isResidentOn(key))
        var atlas = ImageAtlas()
        atlas.setBacking(.gpu)
        atlas.setGpuDeviceKey(key)
        for _ in 0..<3 {
            let pending = atlas.place(image.pixels, drawnSize: [300, 128])
            #expect(pending == nil)
        }
        #expect(halfway.wait(timeout: .now()) == .timedOut)
        release.signal()
        try #require(waitUntil { image.isResidentOn(key) })
        let basePlacement = atlas.place(image.pixels, drawnSize: [300, 128])
        let base = try #require(basePlacement)
        let mipPlacement = atlas.place(image.pixels, drawnSize: [150, 64])
        let mip = try #require(mipPlacement)
        #expect(base.page != mip.page)
        _ = takeImageUploadThreadCounters()
        let published = try renderer.uploadImages(&atlas)
        let counters = takeImageUploadThreadCounters()
        #expect(counters.texturesAdopted == 2)
        #expect(counters.texturesCreated == 0 && counters.textureWrites == 0)
        #expect(published.textureCount == 1 && published.regions == 0)
        #expect(published.textureBytes > 300 * 128 * 4 && published.uploadedBytes == 0)
        // Eviction removes the cache entry. A published frame still owns its
        // texture views and must remain valid until the next publication.
        evictAllResident(deviceKey: key)
        #expect(!image.isResidentOn(key))
        var frame = RenderFrame(width: 16, height: 8)
        for (i, page) in [base, mip].enumerated() {
            frame.instances.append(RenderInstance(rect: [Float(i * 8), 0, 8, 8],
                fill: SIMD4(repeating: 1), params: [Float(page.page), KIND_IMAGE, 0, 0],
                uv: SIMD4<Float>(page.rect)))
        }
        let output = try renderer.renderOffscreen(frame, images: published)
        for x in [1, 6, 9, 14] {
            let pixel = output.pixel(x: x, y: 4)
            #expect(abs(Int(pixel.x) - 183) <= 1)
            #expect(pixel.x == pixel.y && pixel.y == pixel.z && pixel.w == 255)
        }
    }

    @Test @MainActor func entryAndByteBudgetsEvictDistinctImages() throws {
        let renderer: OffscreenGPURenderer
        do { renderer = try OffscreenGPURenderer() }
        catch OffscreenRenderError.unavailable { return }
        defer { withExtendedLifetime(renderer) {} }
        let key = renderer.deviceKey.rawValue
        let cache = ImageCache()
        let a = try solid(cache, value: 220)
        let b = try solid(cache, value: 107)
        setResidentBudgetForTest(deviceKey: key, maxEntries: 1, maxBytes: .max)
        try #require(a.state.dispatchGpuUpload(pixels: a.pixels, targetDevice: key))
        try #require(waitUntil { a.isResidentOn(key) })
        try #require(b.state.dispatchGpuUpload(pixels: b.pixels, targetDevice: key))
        try #require(waitUntil { b.isResidentOn(key) && !a.isResidentOn(key) })
        setResidentBudgetForTest(deviceKey: key, maxEntries: 4, maxBytes: 1)
        #expect(!b.isResidentOn(key))
        setResidentBudgetForTest(deviceKey: key, maxEntries: 4, maxBytes: .max)
        try #require(b.state.dispatchGpuUpload(pixels: b.pixels, targetDevice: key))
        try #require(waitUntil { b.isResidentOn(key) })
        evictImageUploaderByKey(key)
        #expect(!b.isResidentOn(key))
        #expect(!a.state.dispatchGpuUpload(pixels: a.pixels, targetDevice: key))
    }
}
#endif
