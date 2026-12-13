#if DEBUG && canImport(Dispatch) && !os(WASI)
import Foundation
import RuneRef
import Testing
@testable import Rune

@MainActor
@Suite("Shared device image tails and batched worker uploads", .serialized)
struct DeviceTailPoolTests {
    private func wait(until ready: () -> Bool) -> Bool {
        let end = ContinuousClock.now.advanced(by: .seconds(10))
        while !ready(), ContinuousClock.now < end { Thread.sleep(forTimeInterval: 0.002) }
        return ready()
    }

    private func imageBytes(_ color: SIMD4<UInt8>, side: Int) -> [UInt8] {
        let buffer = Array(repeating: color, count: side * side)
        return buffer.withUnsafeBytes { Array($0) }
    }

    private func checkPixels(_ pixels: (UInt32, UInt32) -> SIMD4<UInt8>, colors: [SIMD4<UInt8>]) {
        for index in 0..<4 {
            let actual = pixels(UInt32(index * 64 + 32), 32)
            let expected = colors[index]
            for channel in 0..<4 {
                #expect(abs(Int(actual[channel]) - Int(expected[channel])) <= 2,
                        "tile \(index) was \(actual), expected \(expected)")
            }
        }
    }

    @Test func twoWindowsAndDirectAtlasesAdoptTheSameTailPages() throws {
        try ImageResidency.$testCoordinator.withValue(ImageBudgetCoordinator()) {
            let renderer: OffscreenGPURenderer
            do { renderer = try OffscreenGPURenderer() }
            catch OffscreenRenderError.unavailable { return }
            let key = renderer.deviceKey.rawValue
            let budget = 8 * ImageResidency.rgbaHeadBytes(baseSize: [256, 256], mipCount: 9)
            ImageCache.setGpuBudget(.init(resident: budget, volatile: 0))
            defer { ImageCache.setGpuBudget(nil) }
            #if canImport(Metal)
            let shared = usesSharedTextures(renderer.metal.device)
            let blits = metalDeviceBlitEncodersCreated(renderer.metal.device)
            #endif
            try run {
                let cache = ImageCache()
                var colors = [SIMD4<UInt8>]()
                var images = [CachedImage]()
                for i in 0..<32 {
                    let color: SIMD4<UInt8> = [UInt8(40 + (i * 19) % 200), UInt8(60 + (i * 29) % 180), UInt8(220 - (i * 5) % 180), 255]
                    let png = try PortablePNG.encode(width: 256, height: 256, rgba: imageBytes(color, side: 256))
                    colors.append(color)
                    images.append(cache.loadWithLimits(png, limits: ImageLimits.new().withGpuOnly(true).withMips(true)))
                }
                for image in images {
                    _ = try image.wait(timeout: 10).get()
                    try #require(image.isReady)
                }
                try #require(wait { images.allSatisfy { $0.decodedBytes == 0 } })
                let afterLoad = ImageCache.gpuStats()
                try #require(afterLoad.tailBytes > 0)
                #expect(afterLoad.residentBytes <= budget)

                func direct() throws -> (ImageAtlas, UInt64) {
                    var atlas = ImageAtlas()
                    atlas.setBacking(.gpu)
                    atlas.setGpuDeviceKey(key)
                    var first: UInt64?
                    for image in images.prefix(4) {
                        let candidate = atlas.place(image.pixels, drawnSize: [64, 64])
                        let placed = try #require(candidate)
                        let shared = try #require(atlas.sharedTailRef(at: Int(placed.page)))
                        #expect(shared.deviceKey == key && shared.isLive)
                        if first == nil { first = shared.tailPageID }
                    }
                    let publication = try renderer.uploadImages(&atlas)
                    #expect(publication.uploadedBytes == 0 && publication.regions == 0)
                    return (atlas, try #require(first))
                }
                _ = takeImageUploadThreadCounters()
                let (initial, aID) = try direct()
                var a = initial
                let (b, bID) = try direct()
                #expect(aID == bID)
                let first = takeImageUploadThreadCounters()
                #expect(first.textureWrites == 0 && first.texturesCreated == 0)
                let steady = try renderer.uploadImages(&a)
                #expect(steady.uploadedBytes == 0 && steady.regions == 0)
                _ = takeImageUploadThreadCounters()
                _ = try renderer.uploadImages(&a)
                let repeatStats = takeImageUploadThreadCounters()
                #expect(repeatStats.uploadPagesVisited == 0)
                #expect(repeatStats.textureWrites == 0 && repeatStats.texturesCreated == 0)
                #if canImport(Metal)
                if shared { #expect(metalDeviceBlitEncodersCreated(renderer.metal.device) == blits) }
                #endif
                func window() -> Runtime<[CachedImage]> {
                    let runtime = Runtime(state: Array(images.prefix(4)), viewport: Vec2(256, 64), pixelScale: 1) { list, _ in
                        var root: El<[CachedImage]> = row().size(256, 64).bg(.black)
                        for image in list { root = root.child(el().size(64, 64).pixels(image.pixels)) }
                        return root
                    }
                    runtime.setImageGpuDeviceKey(key)
                    return runtime
                }
                let windowA = window(), windowB = window()
                _ = takeImageUploadThreadCounters()
                for runtime in [windowA, windowB, windowA] {
                    let output = try renderer.renderRuntimeToOffscreen(runtime)
                    checkPixels({ x, y in output.pixel(x: Int(x), y: Int(y)) }, colors: colors)
                }
                let windowStats = takeImageUploadThreadCounters()
                #expect(windowStats.textureWrites == 0 && windowStats.texturesCreated == 0)
                #expect(ImageCache.gpuStats().tailBytes == afterLoad.tailBytes)
                withExtendedLifetime((a, b, images)) {}
            }
            #expect(wait { ImageCache.gpuStats().tailBytes == 0 && ImageCache.gpuStats().residentBytes == 0 })
        }
    }

    // Make the last strong reference's release observable before testing pool retirement.
    @inline(never)
    private func run(_ body: () throws -> Void) rethrows { try body() }

    @Test func uploadWavePublishesEveryHead() throws {
        try ImageResidency.$testCoordinator.withValue(ImageBudgetCoordinator()) {
            let renderer: OffscreenGPURenderer
            do { renderer = try OffscreenGPURenderer() }
            catch OffscreenRenderError.unavailable { return }
            let key = renderer.deviceKey.rawValue
            let cache = ImageCache()
            var images = [CachedImage]()
            for i in 0..<12 {
                let color: SIMD4<UInt8> = [UInt8(30 + i * 15), 100, UInt8(200 - i * 10), 255]
                let image = cache.rgba(width: 128, height: 128, data: imageBytes(color, side: 128))
                _ = try image.wait(timeout: 10).get()
                images.append(image)
            }
            let before = uploadEncodersSubmitted()
            #if canImport(Metal)
            let blits = metalDeviceBlitEncodersCreated(renderer.metal.device)
            #endif
            for image in images { image.warm() }
            try #require(wait { images.allSatisfy { $0.isResidentOn(key) } })
            let delta = uploadEncodersSubmitted() - before
            #if canImport(Metal)
            if usesSharedTextures(renderer.metal.device) {
                #expect(metalDeviceBlitEncodersCreated(renderer.metal.device) == blits)
                return
            }
            #endif
            #expect((1...UInt64(images.count)).contains(delta))
            withExtendedLifetime(renderer) {}
        }
    }
}
#endif
