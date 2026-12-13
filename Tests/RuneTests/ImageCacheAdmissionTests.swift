import Foundation
import Testing
@testable import Rune

@Suite("Image cache admission and memory accounting")
struct ImageCacheAdmissionTests {
    private func pixel(_ i: Int) -> [UInt8] {
        [UInt8(truncatingIfNeeded: i), UInt8(truncatingIfNeeded: i >> 8), 19, 255]
    }

    @Test func browserFileKeysKeepOriginAndQuery() throws {
        let urls = try [
            "https://first.test/icons/check.svg?v=1",
            "https://second.test/icons/check.svg?v=1",
            "https://first.test/icons/check.svg?v=2",
            "https://first.test/icons%2Fcheck.svg?v=1",
        ].map { value in try #require(URL(string: value)) }
        #expect(Set(urls.map(ImageCache.fileSource)).count == urls.count)
        #if !os(WASI)
        let cache = ImageCache()
        let limits = ImageLimits.new().withMips(false)
        let ordinary = urls.map { cache.file($0, sizePt: 12, scale: 1) }
        let limited = urls.map { cache.fileWithLimits($0, sizePt: 12, scale: 1, limits: limits) }
        let scaled = urls.map { cache.fileScaledWithLimits($0, sizePt: 12, scale: 1, limits: limits) }
        #expect(Set((ordinary + limited + scaled).map(\.id)).count == 3 * urls.count)
        #expect(cache.fileWithLimits(urls[0], sizePt: 12, scale: 1, limits: .new()) === ordinary[0])
        #endif
    }

    @Test func transientAdmissionsAreBounded() {
        for inline in [true, false] {
            let cache = ImageCache()
            for i in 0..<200 {
                let bytes = pixel(i)
                if inline {
                    _ = cache.rgba(width: 1, height: 1, data: bytes)
                } else {
                    _ = cache.load(Data(bytes))
                }
                #expect(cache.cacheStats.count <= 65)
            }
            #expect(cache.cacheStats.sweeps == 3)
        }
    }

    @Test func largeLiveSetScalesSweepIntervalAndReleasesTables() throws {
        let cache = ImageCache()
        func image(_ i: Int) -> CachedImage { cache.rgba(width: 1, height: 1, data: pixel(i)) }
        var live = (0..<640).map(image)
        let peak = cache.cacheStats
        #expect(peak.count == 640)
        #expect(peak.sweeps == 9)
        for (id, handle) in live.enumerated() { #expect(image(id) === handle) }
        #expect(cache.cacheStats.sweeps == peak.sweeps)
        var transient = 1_000
        while cache.cacheStats.sweeps == peak.sweeps && transient < 1_100 {
            _ = image(transient)
            transient += 1
        }
        let boundary = cache.cacheStats
        #expect(boundary.count == 641)
        for i in 0..<64 { _ = image(transient + i) }
        #expect(cache.cacheStats.sweeps == boundary.sweeps)
        #expect(cache.cacheStats.count == 705)
        #expect(cache.liveEntryCount == 640)
        live.removeAll()
        for i in 2_000..<2_100 { _ = image(i) }
        #expect(cache.liveEntryCount == 0)
        #expect(cache.cacheStats.count <= 65)
        #expect(cache.cacheStats.capacity < peak.capacity)
        #expect(cache.cacheStats.gaugeBytes < peak.gaugeBytes)
    }

    @Test func keyedHitsDoNotEvaluateInputWhenOnlyPixelsSurvive() throws {
        let cache = ImageCache()
        let bytes = Data(#"<svg width="2" height="1"><rect width="2" height="1"/></svg>"#.utf8)
        let key = ImageId.contentHash(bytes)
        let key2 = ImageId.contentHash(Data([9]))
        var reads = 0
        func input() -> Data {
            reads += 1
            #expect(cache.isEntriesLockUnlocked)
            return bytes
        }
        var handle: CachedImage? = cache.loadKeyed(key, bytes: input())
        let pixels = try #require(handle?.pixels)
        let id = handle?.id
        handle = nil
        let recovered = cache.loadKeyedWithLimits(key, bytes: input(), limits: .new())
        #expect(recovered.pixels === pixels)
        #expect(recovered.id == id)
        #expect(reads == 1)
        #expect(cache.load(bytes).id != id)
        #expect(cache.loadKeyed(key2, bytes: input()).id != id)
        let limited = cache.loadKeyedWithLimits(key, bytes: input(), limits: .new().withMaxSourceAlloc(16))
        #expect(limited.id != id)
        #expect(reads == 3)
    }

    @Test func keyedEvictionAllowsFreshContent() {
        let cache = ImageCache()
        let key = ImageId.contentHash(Data([0]))
        var reads = 0
        func input() -> Data {
            reads += 1
            return Data([UInt8(reads)])
        }
        let firstId = cache.loadKeyed(key, bytes: input()).pixels.id
        let next = cache.loadKeyed(key, bytes: input())
        #expect(next.pixels.id != firstId)
        #expect(reads == 2)
    }

    @Test func rgbaErrorsDescribeTheInvalidInput() {
        let cases: [(RgbaError, String)] = [
            (.dimensionsTooLarge(width: 9000, height: 1200, maxSide: 8192),
             "RGBA dimensions 9000x1200 exceed maximum side of 8192 px"),
            (.byteLengthMismatch(expected: 64, actual: 12), "RGBA byte length 12 does not match expected 64 bytes"),
            (.workerStopped, "image worker stopped"),
        ]
        for (error, description) in cases {
            #expect(String(describing: error) == description)
            #expect(ImageLoadError(error).description == description)
        }
    }

    @Test func scaledLandingResamplesRasterAndRespectsSVGSize() throws {
        let fetched = FetchedImage.rgba(width: 2, height: 1, data: Data([0, 0, 0, 255, 255, 255, 255, 255]))
        let raster = try ImageCache.landScaled(url: "tile", fetched: fetched, pixelSize: 9, maxRasterPx: 1).get()
        #expect(raster.toRGBA()?.rgba == [188, 188, 188, 255])
        let svg = Data(#"<svg width="3" height="2"><rect width="3" height="2"/></svg>"#.utf8)
        let icon = try ImageCache.landScaled(url: "tile", fetched: .svg(svg), pixelSize: 9, maxRasterPx: 1).get()
        #expect(icon.width == 9 && icon.height == 6)
        #expect(icon.intrinsicSize?.width == 3)
    }

    @Test func manualReplacementWinsAgainstLateFetch() throws {
        let cache = ImageCache()
        let first = FetchedImage.rgba(width: 1, height: 1, data: Data(pixel(1)))
        let replacement = FetchedImage.rgba(width: 2, height: 1, data: Data(pixel(2) + pixel(3)))
        let image = cache.load(url: "mem://tile", fetched: first)
        #expect(cache.load(url: "mem://tile", fetched: replacement) === image)
        let generation = image.pixels.generation
        image.resolve(with: ImageCache.land(url: "mem://tile", fetched: first, pixelSize: 1))
        #expect(image.pixels.generation == generation)
        #expect(image.pixels.size.width == 2 && image.size?.width == 2)
        #expect(try image.wait().get().0 == 2)
    }

    @Test func sourceSetAcceptsFractionalBackingScales() {
        let sources = [ImageURLSet.Source(url: "big", widthPixels: 100), .init(url: "small", widthPixels: 50)]
        let chosen = ImageURLSet.select(sources: sources, sizePt: 100, scale: 0.5)
        #expect(chosen?.selected.url == "small")
        #expect(chosen?.srcset == "small 50w, big 100w")
    }

    @Test func imageLeasesFollowLazyMipsAndIndependentAtlasCopies() throws {
        let cache = ImageCache()
        let image = cache.rgba(width: 8, height: 8, data: Array(repeating: 255, count: 8 * 8 * 4))
        #expect(ImageCache.memoryGauge.name == "rune.image.caches")
        #expect(image.decodedBytes == 256)
        #expect(cache.cacheStats.gaugeBytes > 0)
        _ = image.mipToRGBA(3)
        #expect(image.decodedBytes == 340)
        var atlas = ImageAtlas()
        _ = atlas.place(image.pixels, drawnSize: .init(8, 8))
        #expect(atlas.gaugeBytes == atlas.heapBytes)
        #expect(atlas.gaugeBytes >= atlas.cpuBytes())
        let initial = atlas.gaugeBytes
        var copy = atlas
        copy.releaseCpuPages()
        #expect(copy.gaugeBytes < initial)
        #expect(atlas.gaugeBytes == initial)
        #expect(ImageCache.memoryGauge.bytes >= Int64(atlas.gaugeBytes + image.decodedBytes) + cache.cacheStats.gaugeBytes)
        let hadEntries = atlas.clear()
        #expect(hadEntries)
        #expect(atlas.gaugeBytes == 0)
        #expect(copy.gaugeBytes == copy.heapBytes)
    }

    @Test func streamingSlotReleasesItsMipsOnTrim() {
        var slot = StreamAnimationSlotState(totalFrames: 3)
        let mip = ImageMipLevel(width: 1, height: 1, rgba: Data(pixel(3)))
        _ = slot.step(.request(target: 1, wake: true))
        _ = slot.begin(generation: 0)
        _ = slot.step(.finish(generation: 0, outcome: .frame(index: 1, mips: [mip], reachedTarget: true)))
        #expect(slot.gaugeBytes == 4)
        var copy = slot
        _ = copy.step(.trim)
        #expect(copy.gaugeBytes == 0)
        #expect(slot.gaugeBytes == 4)
    }

    #if !os(WASI)
    @Test func invalidRGBAWhileAnotherUpdateIsInFlightDoesNotStealItsTicket() throws {
        let wakes = ImageWakeChannel<Bool>()
        let cache = ImageCache(wake: { wakes.send(false) })
        let target = Pixels()
        let gate = ImageDecodeGate()
        let bytes = Data(repeating: 255, count: 128 * 128 * 4)
        ImageDecoderPool.shared.submit(.init(
            pixels: target, ticket: target.advanceTicket(), input: .gated(.rgba(128, 128, bytes), gate),
            wake: { wakes.send(true) }
        ))
        #expect(throws: RgbaError.self) {
            try cache.tryRGBAInto(target, width: .max, height: 1, data: [])
        }
        #expect(throws: RgbaError.self) {
            try cache.tryRGBAInto(target, width: 10, height: 1, data: [0])
        }
        gate.release()
        #expect(wakes.recv(timeout: 5) == true)
        #expect(target.size.width == 128 && target.size.height == 128)
        #expect(wakes.tryRecv() == nil)
    }

    @Test func droppedFetchCancelsUnlessDrawnPixelsAreStillMounted() async throws {
        let events = ImageWakeChannel<String>()
        let cache = ImageCache(wake: { events.send("wake") }, remoteLoader: { _, _ in
            events.send("fetch")
            do {
                try await Task.sleep(for: .seconds(20))
                return .rgba(width: 1, height: 1, data: Data(repeating: 255, count: 4))
            } catch {
                events.send("cancel")
                throw error
            }
        })
        var pixels: Pixels? = cache.url("https://example.invalid/image", sizePt: 24, scale: 1).pixels
        try #require(try await imageUpdateArrived { events.tryRecv() == "fetch" })
        #expect(cache.liveEntryCount == 1)
        #expect(pixels?.size.width == 0)
        pixels = nil
        try #require(try await imageUpdateArrived { events.tryRecv() == "cancel" })
        #expect(cache.liveEntryCount == 0)
        #expect(events.tryRecv() == nil)
    }
    #endif
}
