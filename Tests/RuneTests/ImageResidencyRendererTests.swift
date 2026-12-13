#if DEBUG && canImport(Dispatch) && !os(WASI)
import Dispatch
import Foundation
import RuneRef
import Testing
@testable import Rune
#if canImport(Metal)
@preconcurrency import Metal
#endif

@MainActor
@Suite("GPU image controls and submitted residency", .serialized)
struct ImageResidencyRendererTests {
    private final class BlockWriter: ImageTextureWriter, Sendable {
        let features: GpuRequiredFeatures = [.textureCompressionBC, .textureCompressionASTC]
        let workerCount = 0
        func encode(_ input: ImageTextureInput, plan: ImageTexturePlan, worker: Int?,
                    halfWritten: (@Sendable () -> Void)?, shouldContinue: () -> Bool) -> [any Sendable]? { nil }
        func encodeTail(_ tail: NativeImageTail, plan: ImageTexturePlan) -> (any Sendable)? {
            tail.packedLevel()
        }
    }

    private final class MipWriter: ImageTextureWriter, Sendable {
        let features: GpuRequiredFeatures = []
        let workerCount = 0
        func encode(_ input: ImageTextureInput, plan: ImageTexturePlan, worker: Int?,
                    halfWritten: (@Sendable () -> Void)?, shouldContinue: () -> Bool) -> [any Sendable]? {
            plan.levels.map { $0 as any Sendable }
        }
    }

    @Test func mipViewsKeepOneAllocationAliveUntilTheLastBindingIsRemoved() throws {
        try ImageResidency.$testCoordinator.withValue(ImageBudgetCoordinator()) {
            let cache = ImageCache()
            let image = cache.rgba(width: 512, height: 512, data: [UInt8](repeating: 220, count: 512 * 512 * 4))
            _ = try image.wait(timeout: 10).get()
            var playback = ImagePlayback()
            let sampleResult = playback.sample(image.pixels, at: nil)
            let sample = try #require(sampleResult)
            let meta = GpuOnlyMeta(try #require(sample.still))
            try #require(meta.mipCount > 2)
            func mip(_ level: Int) -> ImagePage {
                let side: UInt32 = 512 >> level
                let source = ImageTextureSource(pixels: image.pixels, sample: sample, meta: meta,
                    level: level, size: [side, side], preuploaded: false)
                return ImagePage(texture: source, retainCPU: false)
            }
            var atlas = ImageAtlas()
            let pixels = Pixels.fromRGBA(width: 32, height: 32, rgba: [UInt8](repeating: 180, count: 32 * 32 * 4))
            let shelf = atlas.place(pixels, drawnSize: [32, 32])
            try #require(shelf?.page == 0 && atlas.pages.count == 1)
            atlas.pages.append(mip(0))
            atlas.pages.append(mip(2))
            let bindings = ImageTextureBindings(deviceKey: 75, writer: MipWriter(), limit: 1024)
            bindings.resolve(atlas, retainingCPU: true)
            try #require(bindings.views.count == 3)
            #expect(bindings.views[0] == nil)
            #expect(bindings.views[1]?.texture === bindings.views[2]?.texture)
            #expect(bindings.views[1]?.level == 0 && bindings.views[2]?.level == 2)
            weak let allocation = bindings.views[1]?.texture
            let cost = try #require(allocation?.logicalBytes)
            #expect(bindings.uploadedBytes == cost)
            #expect(bindings.pageBytes == [1: cost, 2: 0])
            atlas.pages[1].active = false
            bindings.resolve(atlas, retainingCPU: true, visiting: [1])
            #expect(allocation != nil && bindings.views[1] == nil)
            #expect(bindings.pageBytes == [2: cost])
            #expect(bindings.changed == Set([1, 2]))
            #expect(bindings.uploadedBytes == 0)
            atlas.pages[2].active = false
            bindings.resolve(atlas, retainingCPU: true, visiting: [2])
            #expect(bindings.pageBytes.isEmpty)
            #expect(allocation == nil)
            #expect(DeviceTailRead(bindings) == nil)
        }
    }

    @Test func compressedTilesStayNativeAndReplayFromTheirOwnRevisions() throws {
        let mode = TailPageMeta.block(format: .astc(w: 6, h: 5), srgb: false, premultiplied: true)
        var page = ImagePage(tail: mode, retainCPU: false)
        let blockA = [UInt8](repeating: 0x35, count: 16)
        let blockB = [UInt8](repeating: 0xD2, count: 16)
        page.writeTail(ImageTailTile(rect: [6, 5, 12, 4], bytes: blockA + blockB, maxAlloc: 0))
        let table = ImageTextureBindings(deviceKey: 75, writer: BlockWriter(), limit: 1024)
        let first = try #require(page.tailAtlas)
        _ = table.resolve(pages: [first], fallback: .init(), pageRevisions: [17])
        let start = (Int(mode.size.x / 6) + 1) * 16
        let view = try #require(table.views.first.flatMap { $0 })
        let packed = try #require(view.texture.view(0, as: [UInt8].self))
        #expect(packed.count == Int(mode.size.x / 6) * Int(mode.size.y / 5) * 16)
        #expect(Array(packed[start..<(start + 32)]) == blockA + blockB)
        #expect(packed[start - 1] == 0)
        #expect(table.regions == 1 && table.uploadedBytes == UInt64(packed.count))
        #expect(view.texture.plan.block == .astc(w: 6, h: 5))
        #expect(!view.texture.plan.srgb)
        _ = table.resolve(pages: [first], fallback: .init(), pageRevisions: [17])
        #expect(table.uploadedBytes == 0 && table.regions == 0 && table.changed.isEmpty)
        page.writeTail(ImageTailTile(rect: [6, 5, 12, 4], bytes: blockB + blockA, maxAlloc: 0))
        let next = try #require(page.tailAtlas)
        _ = table.resolve(pages: [next], fallback: .init(), pageRevisions: [18])
        let revised = try #require(table.views[0]?.texture.view(0, as: [UInt8].self))
        #expect(Array(revised[start..<(start + 32)]) == blockB + blockA)
        #expect(table.changed == [0])
        table.setDisabled(.textureCompressionASTC)
        let fallback = try #require(table.resolve(pages: [next], fallback: .init(), pageRevisions: [18]))
        #expect(table.views[0] == nil)
        #expect(fallback[0].tailMeta == mode)
    }

    @Test func atlasPinsOverlapUntilLastHandoff() {
        ImageResidency.$testCoordinator.withValue(ImageBudgetCoordinator()) {
            let budget = GpuBudget(resident: 100, volatile: 0)
            let app = App<Void>("Image residency", size: Vec2(192, 192), init: { () }) { _, _ in el() }
                .imageGpuBudget(budget)
            #expect(ImageCache.gpuBudget() == budget)
            defer { _ = app.imageGpuBudget(nil) }
            let scope = ImageResidency.atlasScope(52)
            let control = ManagedHeadTexture(views: [UInt32(77)], slot: nil, deviceKey: 5)
            ImageResidency.registerHead(.init(scope: scope, sourceID: 19, generation: 1, bytes: 100,
                                             atlasID: 52, control: control, supportsPurgeable: false))
            ImageResidency.finishAtlasFrame(atlasID: 52, deferUnpinUntilSubmit: true)
            var pin = PlainSubmitPinGuard(atlasID: 52)
            do {
                let second = PlainSubmitPinGuard(atlasID: 52)
                #expect(second != nil)
                withExtendedLifetime(second) {}
            }
            ImageCache.setGpuBudget(.init(resident: 50))
            #expect(control.isLive)
            #expect(pin != nil)
            pin = nil
            ImageCache.setGpuBudget(.init(resident: 50))
            #expect(!control.isLive)
            #expect(ImageCache.gpuStats().residentBytes == 0)
        }
    }

    private func load(_ cache: ImageCache, _ color: SIMD4<UInt8>) throws -> CachedImage {
        let bytes = Array(repeating: [color.x, color.y, color.z, color.w], count: 192 * 192).flatMap { $0 }
        let png = try PortablePNG.encode(width: 192, height: 192, rgba: bytes)
        let image = cache.loadWithLimits(png, limits: ImageLimits.new().withGpuOnly(true).withMips(false))
        _ = try image.wait(timeout: 10).get()
        return image
    }

    private func waitForUpload(_ image: CachedImage, deviceKey: UInt64) -> Bool {
        let end = ContinuousClock.now.advanced(by: .seconds(10))
        while !(image.isResidentOn(deviceKey) && image.decodedBytes == 0) && ContinuousClock.now < end {
            Thread.sleep(forTimeInterval: 0.001)
        }
        return image.isResidentOn(deviceKey) && image.decodedBytes == 0
    }

    @Test func residentHeadSurvivesSixHundredEmptyFramesAndReappearsWithoutUploads() throws {
        try ImageResidency.$testCoordinator.withValue(ImageBudgetCoordinator()) {
            let renderer: OffscreenGPURenderer
            do { renderer = try OffscreenGPURenderer() }
            catch OffscreenRenderError.unavailable { return }
            let key = renderer.deviceKey.rawValue
            let budget: UInt64 = 20 * 192 * 192 * 4
            ImageCache.setGpuBudget(.init(resident: budget))
            defer { ImageCache.setGpuBudget(nil) }
            let cache = ImageCache()
            let rt = Runtime<CachedImage?>(state: nil, viewport: Vec2(192, 192), pixelScale: 1) { image, _ in
                let root: El<CachedImage?> = el().size(192, 192).bg(.black)
                guard let image else { return root }
                return root.child(el().size(192, 192).pixels(image.pixels))
            }
            var images = [CachedImage]()
            for i in UInt8(0)..<20 {
                let image = try load(cache, [20 + 10 * i, 40 + 8 * i, 220 - 8 * i, 255])
                images.append(image)
                try #require(image.state.dispatchGpuUpload(pixels: image.pixels, targetDevice: key))
                try #require(waitForUpload(image, deviceKey: key))
                rt.update(at: 0) { current, tx in current = image; tx.instant() }
                _ = try renderer.renderRuntimeToOffscreen(rt)
                #expect(image.decodedBytes == 0)
                #expect(ImageCache.gpuStats().residentBytes <= budget)
            }
            #expect(ImageCache.gpuStats().residentBytes == budget)
            rt.update(at: 0) { current, tx in current = nil; tx.instant() }
            for _ in 0..<600 { _ = rt.renderFrame(at: 0) }
            _ = try renderer.renderRuntimeToOffscreen(rt)
            #expect(ImageCache.gpuStats().residentBytes == budget)
            _ = takeImageUploadThreadCounters()
            let first = images[0]
            rt.update(at: 0) { current, tx in current = first; tx.instant() }
            let shown = try renderer.renderRuntimeToOffscreen(rt)
            let counters = takeImageUploadThreadCounters()
            #expect(counters.textureWrites == 0 && counters.texturesCreated == 0)
            #expect(first.decodedBytes == 0)
            let pixel = shown.pixel(x: 96, y: 96)
            #expect(abs(Int(pixel.x) - 20) <= 1)
            #expect(abs(Int(pixel.y) - 40) <= 1)
            #expect(abs(Int(pixel.z) - 220) <= 1)
            #expect(pixel.w == 255)
            withExtendedLifetime(images) {}
        }
    }

    @Test func nativePurgeableStateUsesMetalValues() throws {
        #expect(PurgeableState(metalRaw: 0) == .nonVolatile)
        #expect(PurgeableState(metalRaw: 1) == .keepCurrent)
        #expect(PurgeableState(metalRaw: 2) == .nonVolatile)
        #expect(PurgeableState(metalRaw: 3) == .volatile)
        #expect(PurgeableState(metalRaw: 4) == .empty)
        let gl = ManagedHeadTexture(views: [UInt32(15)], slot: nil, deviceKey: 8)
        #expect(!gl.setVolatile() && !gl.purgeEmptyForTest() && gl.makeNonVolatile())
        gl.release()
        gl.release()
        #expect(!gl.makeNonVolatile() && !gl.isLive)
        #if canImport(Metal)
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm, width: 192, height: 192, mipmapped: false)
        let texture = try #require(device.makeTexture(descriptor: descriptor))
        let view = MetalImageTexture(storage: texture, view: texture)
        let control = ManagedHeadTexture(views: [view], slot: nil, deviceKey: 8)
        #expect(control.supportsPurgeable && supportsPurgeableTextures(device))
        #expect(control.setVolatile())
        #expect(control.purgeEmptyForTest())
        #expect(!control.makeNonVolatile())
        #expect(!control.isLive)
        #endif
    }
}
#endif
