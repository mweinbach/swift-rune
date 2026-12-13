#if !os(WASI)
import Foundation
import RuneRef
import Testing
@testable import Rune

@Suite("Reloadable stills, CPU handover and image limits")
struct GpuOnlyImageTests {
    private let limits = ImageLimits.new().withMips(false).withGpuOnly(true)
    private let color: [UInt8] = [40, 130, 210, 255]

    private func png(_ width: Int, _ height: Int, tint: [UInt8]? = nil) throws -> Data {
        let pixels = Array(repeating: tint ?? color, count: width * height).flatMap { $0 }
        return try PortablePNG.encode(width: width, height: height, rgba: pixels)
    }

    private func shelf(_ image: CachedImage, in atlas: inout ImageAtlas) throws -> PlacedImage {
        let size = try #require(image.size)
        let placement = atlas.place(image.pixels, drawnSize: [Float(size.width), Float(size.height)])
        return try #require(placement)
    }

    private func drain(_ atlas: inout ImageAtlas, _ page: Int, full: Bool = false) -> [[UInt8]] {
        var writes: [[UInt8]] = []
        atlas.drainPageUploads(at: page, forceFull: full) { _, _, _, _, bytes in
            writes.append(Array(bytes.prefix(4)))
        }
        return writes
    }

    @Test func mipOptOutKeepsOnlyLevelZeroAcrossDecoders() throws {
        let cache = ImageCache()
        let single = ImageLimits.new().withMips(false)
        let opaque = try png(513, 257)
        let image = cache.loadWithLimits(opaque, limits: single)
        let regular = cache.load(opaque)
        _ = try image.wait(timeout: 10).get()
        _ = try regular.wait(timeout: 10).get()
        #expect(regular.id != image.id && regular.mipCount > 1)
        #expect(regular.decodedBytes > image.decodedBytes)
        #expect(image.mipCount == 1 && image.decodedBytes == 513 * 257 * 4)
        #expect(image.mipToRGBA(1) == nil && image.mipLevel(for: [1, 1]) == 0)
        var atlas = ImageAtlas()
        let placement = atlas.place(image.pixels, drawnSize: [16, 8])
        #expect(placement?.rect == SIMD4<UInt32>(0, 0, 513, 257))
        let translucent = cache.loadWithLimits(try png(64, 64, tint: [255, 255, 255, 128]), limits: single)
        _ = try translucent.wait().get()
        #expect(translucent.mipCount == 1 && translucent.decodedBytes == 64 * 64 * 4)
        let markup = #"<svg xmlns="http://www.w3.org/2000/svg" width="32" height="16"><rect width="32" height="16" fill="red"/></svg>"#
        let svg = cache.loadWithLimits(Data(markup.utf8), limits: single)
        _ = try svg.wait().get()
        #expect(svg.mipCount == 1 && svg.decodedBytes == 64 * 32 * 4)
        #expect(svg.intrinsicSize?.width == 32 && svg.intrinsicSize?.height == 16)
        let roundTrip = try JSONDecoder().decode(ImageLimits.self, from: JSONEncoder().encode(limits))
        #expect(roundTrip == limits && roundTrip.gpuOnly && !roundTrip.mips)
    }

    @Test func customFileLimitsIsolateKeysAndDefaultLimitsShare() throws {
        let cache = ImageCache()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        try png(32, 16).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        func request(_ policy: ImageLimits) -> CachedImage {
            cache.fileWithLimits(url, sizePt: 32, scale: 1, limits: policy)
        }
        let regular = cache.file(url, sizePt: 32, scale: 1)
        #expect(request(.new()) === regular)
        let single = request(.new().withMips(false))
        let gpu = request(.new().withGpuOnly(true))
        let rejected = request(.new().withMaxSide(16))
        #expect(Set([regular.id, single.id, gpu.id, rejected.id]).count == 4)
        for image in [regular, single, gpu] { _ = try image.wait().get() }
        #expect(single.mipCount == 1 && gpu.mipCount > 1)
        #expect(throws: ImageLoadError.self) { try rejected.wait().get() }
    }

    @Test func metadataAndStableHoldSurviveRelease() throws {
        let wake = DispatchSemaphore(value: 0)
        let cache = ImageCache(wake: { wake.signal() })
        let image = cache.loadWithLimits(try png(64, 32), limits: limits)
        _ = try image.wait().get()
        try #require(wake.wait(timeout: .now() + 10) == .success)
        #expect(image.decodedBytes == 64 * 32 * 4 && image.mipCount == 1)
        #expect(image.withMip(0) { _, _, bytes in bytes.count } == image.decodedBytes)
        #expect(image.frameRGBA(0) != nil && image.mipToRGBA(0) != nil && image.toRGBA() != nil)
        #expect(image.pixels.toRGBA() != nil)
        var atlas = ImageAtlas()
        atlas.setBacking(.gpu)
        let placement = atlas.placeAtFilteredHeld(image.pixels, drawnSize: [64, 32])
        let first = try #require(placement)
        let held = try #require(first.held)
        #expect(first.nextDeadline == nil)
        let writes = drain(&atlas, first.placed.page)
        #expect(writes == [color] && atlas.cpuBytes() == 0 && image.decodedBytes == 0)
        let result = try image.wait(timeout: 0).get()
        #expect(result.0 == 64 && result.1 == 32)
        #expect(image.size?.width == 64 && image.size?.height == 32)
        #expect(image.intrinsicSize?.width == 64 && image.intrinsicSize?.height == 32)
        #expect(image.gamut == .srgb && image.pixels.gamut == .srgb)
        #expect(image.isReady && !image.isAnimated && image.frameCount == 1)
        #expect(image.pixels.size.width == 64 && image.pixels.size.height == 32)
        #expect(image.mipCount == 0 && image.mipLevel(for: [64, 32]) == nil)
        #expect(image.withMip(0) { _, _, _ in true } == nil)
        #expect(image.toRGBA() == nil && image.mipToRGBA(0) == nil)
        #expect(image.frameRGBA(0) == nil && image.pixels.toRGBA() == nil)
        atlas.endFrame()
        #expect(atlas.allShownCurrent && atlas.canHold(held))
        let reused = atlas.hold(held)
        #expect(reused)
        let second = atlas.placeAtFilteredHeld(image.pixels, drawnSize: [64, 32])
        #expect(second?.held == held && second?.placed == first.placed)
        #expect(image.decodedBytes == 0 && image.state.gpuOnly?.isReloading == false)
        #expect(wake.wait(timeout: .now()) == .timedOut)
    }

    @Test func changingThePixelHandleDoesNotRewriteReleasedImageMetadata() throws {
        let image = ImageCache().loadWithLimits(try png(32, 16), limits: limits)
        _ = try image.wait().get()
        var atlas = ImageAtlas()
        atlas.setBacking(.gpu)
        let page = try shelf(image, in: &atlas).page
        _ = drain(&atlas, page)
        #expect(image.decodedBytes == 0)
        image.pixels.set(width: 1, height: 1, rgba: color)
        #expect(image.pixels.size.width == 1)
        #expect(image.size?.width == 32 && image.size?.height == 16)
        #expect(image.intrinsicSize?.width == 32 && image.intrinsicSize?.height == 16)
        #expect(image.toRGBA() == nil)
        #expect(image.pixels.toRGBA()?.rgba == color)
    }

    @Test func cpuHandoverDoesNotDiscardDirtyImages() throws {
        let cache = ImageCache()
        let image = cache.loadWithLimits(try png(32, 32), limits: limits)
        _ = try image.wait().get()
        var atlas = ImageAtlas()
        let placed = try shelf(image, in: &atlas)
        #expect(atlas.backing == .cpu && atlas.cpuBytes() > 0)
        let writes = drain(&atlas, placed.page)
        #expect(writes.count == 1 && image.decodedBytes == 32 * 32 * 4)
        let offset = Int(placed.rect.y * atlas.pages[placed.page].width + placed.rect.x) * 4
        let read = atlas.readPageRGBA(at: placed.page)
        #expect(Array(read[offset..<(offset + 4)]) == color)
        atlas.releaseCpuPages()
        #expect(atlas.backing == .gpu && atlas.cpuBytes() == 0 && image.decodedBytes == 0)

        var early = ImageAtlas()
        let dirty = cache.loadWithLimits(try png(16, 16), limits: limits)
        _ = try dirty.wait().get()
        let page = try shelf(dirty, in: &early).page
        early.releaseCpuPages()
        #expect(dirty.decodedBytes == 16 * 16 * 4)
        let pending = drain(&early, page)
        #expect(pending == [color] && dirty.decodedBytes == 0)
    }

    @Test func clearingAQueuedUploadCannotAcknowledgeIt() throws {
        let cache = ImageCache()
        let image = cache.loadWithLimits(try png(16, 16), limits: limits)
        _ = try image.wait().get()
        var atlas = ImageAtlas()
        let page = try shelf(image, in: &atlas).page
        atlas.clearPageUploads(at: page)
        #expect(drain(&atlas, page).isEmpty)
        atlas.releaseCpuPages()
        #expect(image.decodedBytes == 16 * 16 * 4)
    }

    @Test func secondAtlasAndDeviceLossRequestNewDecodeWithoutChangingOtherHolds() throws {
        let wake = DispatchSemaphore(value: 0)
        let cache = ImageCache(wake: { wake.signal() })
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        try png(48, 24).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let image = cache.fileScaledWithLimits(url, sizePt: 48, scale: 1, limits: limits)
        _ = try image.wait().get()
        try #require(wake.wait(timeout: .now() + 10) == .success)
        let generation = image.pixels.generation
        var first = ImageAtlas()
        first.setBacking(.gpu)
        let placement = first.placeAtFilteredHeld(image.pixels, drawnSize: [48, 24])
        let old = try #require(placement)
        let token = try #require(old.held)
        _ = drain(&first, old.placed.page)
        first.endFrame()
        #expect(image.decodedBytes == 0 && first.allShownCurrent && first.canHold(token))

        var next = ImageAtlas()
        next.setBacking(.gpu)
        let missing = next.place(image.pixels, drawnSize: [48, 24])
        #expect(missing == nil)
        try #require(wake.wait(timeout: .now() + 10) == .success)
        #expect(image.decodedBytes == 48 * 24 * 4 && image.pixels.generation == generation)
        #expect(first.allShownCurrent && first.canHold(token))
        let page = try shelf(image, in: &next).page
        let writes = drain(&next, page)
        #expect(writes == [color] && image.decodedBytes == 0)
        #expect(first.allShownCurrent && first.canHold(token))

        first.invalidate()
        let lost = drain(&first, old.placed.page, full: true)
        #expect(lost.isEmpty && !first.allShownCurrent && !first.canHold(token))
        try #require(wake.wait(timeout: .now() + 10) == .success)
        #expect(image.decodedBytes == 48 * 24 * 4)
        let recovery = first.placeAtFilteredHeld(image.pixels, drawnSize: [48, 24])
        let restored = try #require(recovery)
        let resumed = drain(&first, restored.placed.page)
        #expect(resumed == [color] && image.decodedBytes == 0)
        first.endFrame()
        let newToken = try #require(restored.held)
        #expect(first.allShownCurrent && first.canHold(newToken))
    }

    @Test func staleReceiptCannotReleaseReloadedPixelsOnTheSameShelf() throws {
        let wake = DispatchSemaphore(value: 0)
        let cache = ImageCache(wake: { wake.signal() })
        let image = cache.loadWithLimits(try png(32, 16), limits: limits)
        _ = try image.wait().get()
        try #require(wake.wait(timeout: .now() + 10) == .success)
        var handover = ImageAtlas()
        let old = try shelf(image, in: &handover)
        _ = drain(&handover, old.page)
        var first = ImageAtlas()
        first.setBacking(.gpu)
        let uploaded = try shelf(image, in: &first)
        _ = drain(&first, uploaded.page)
        #expect(image.decodedBytes == 0)
        var next = ImageAtlas()
        next.setBacking(.gpu)
        let missing = next.place(image.pixels, drawnSize: [32, 16])
        #expect(missing == nil)
        try #require(wake.wait(timeout: .now() + 10) == .success)
        let stale = drain(&first, uploaded.page)
        first.releaseCpuPages()
        #expect(stale.isEmpty && image.decodedBytes == 32 * 16 * 4)

        let neighbor = cache.loadWithLimits(try png(32, 16, tint: [15, 220, 110, 255]), limits: limits)
        _ = try neighbor.wait().get()
        let nearby = try shelf(neighbor, in: &handover)
        #expect(nearby.page == old.page && nearby.rect.y == old.rect.y && nearby.rect.x != old.rect.x)
        _ = drain(&handover, nearby.page)
        handover.releaseCpuPages()
        #expect(neighbor.decodedBytes == 0 && image.decodedBytes == 32 * 16 * 4)
        let page = try shelf(image, in: &next).page
        let writes = drain(&next, page)
        #expect(writes == [color] && image.decodedBytes == 0)
    }

    @Test func readPageRehydratesTheReleasedSlot() throws {
        let wake = DispatchSemaphore(value: 0)
        let cache = ImageCache(wake: { wake.signal() })
        let image = cache.loadWithLimits(try png(32, 16), limits: limits)
        _ = try image.wait().get()
        try #require(wake.wait(timeout: .now() + 10) == .success)
        var atlas = ImageAtlas()
        atlas.setBacking(.gpu)
        let page = try shelf(image, in: &atlas).page
        _ = drain(&atlas, page)
        #expect(image.decodedBytes == 0)
        #expect(atlas.readPageRGBA(at: page).prefix(4) == [0, 0, 0, 0])
        try #require(wake.wait(timeout: .now() + 10) == .success)
        #expect(image.decodedBytes == 32 * 16 * 4)
        #expect(Array(atlas.readPageRGBA(at: page).prefix(4)) == color)
    }

    @Test func animationsRetainBuffersUnlessReducedToFirstFrame() throws {
        var gif = Data("GIF89a".utf8)
        gif.append(contentsOf: [1, 0, 1, 0, 0x80, 0, 0, 255, 0, 0, 0, 255, 0])
        for code: UInt8 in [0x44, 0x4c] {
            gif.append(contentsOf: [0x21, 0xf9, 4, 0, 10, 0, 0, 0])
            gif.append(contentsOf: [0x2c, 0, 0, 0, 0, 1, 0, 1, 0, 0, 2, 2, code, 1, 0])
        }
        gif.append(0x3b)
        let cache = ImageCache()
        let animation = cache.loadWithLimits(gif, limits: .new().withGpuOnly(true))
        let still = cache.loadWithLimits(gif, limits: limits.withFirstFrameOnly(true))
        let ordinary = cache.load(try png(16, 16))
        for image in [animation, still, ordinary] { _ = try image.wait().get() }
        #expect(animation.isAnimated && animation.frameCount == 2)
        #expect(!still.isAnimated && still.decodedBytes == 4)
        let retained = animation.decodedBytes
        var atlas = ImageAtlas()
        atlas.setBacking(.gpu)
        for image in [animation, still, ordinary] {
            let page = try shelf(image, in: &atlas).page
            _ = drain(&atlas, page)
        }
        atlas.releaseCpuPages()
        #expect(animation.decodedBytes == retained && animation.frameRGBA(1) != nil)
        #expect(still.decodedBytes == 0 && still.toRGBA() == nil)
        #expect(ordinary.decodedBytes == 16 * 16 * 4 && ordinary.toRGBA() != nil)
        #expect(ordinary.mipToRGBA(0) != nil && ordinary.frameRGBA(0) != nil)
        #expect(ordinary.pixels.toRGBA() != nil)
    }
}
#endif
