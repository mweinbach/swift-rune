import Foundation
import Testing
@testable import Rune

@Suite("Bounded animated raster decoding")
struct BoundedRasterAnimationTests {
    @Test func gifCursorMatchesComposedFramesAndLoopCount() throws {
        let bytes = try #require(Data(base64Encoded: DesktopImageCodecFixtures.gif))
        let cursor = try AnimatedGIF(bytes, maxDimension: nil, limits: .new())
        var frames: [AnimatedImageFrame] = []
        while let frame = try cursor.nextFrame() { frames.append(frame) }
        try #require(frames.count == 3)
        #expect(cursor.loopCount == 4)
        #expect(frames.map { Int(($0.durationSeconds * 1000).rounded()) } == [60, 130, 210])
        #expect(frames.allSatisfy { $0.rgba[20..<24].elementsEqual([255, 0, 0, 255]) })
        #expect(frames[1].rgba[32..<36].elementsEqual([0, 255, 0, 255]))
        #expect(frames[2].rgba[35] == 0)
        #expect(frames[2].rgba[36..<40].elementsEqual([0, 0, 255, 255]))
        #expect(cursor.retainedBytes <= bytes.count + 120)
        #expect(throws: ImageError.self) {
            _ = try AnimatedGIF(bytes, maxDimension: 2, limits: .new().withMaxSourceAlloc(59))
        }
        var corrupt = bytes
        corrupt.replaceSubrange(6..<10, with: [1, 0, 1, 0])
        let invalid = try AnimatedGIF(corrupt, maxDimension: nil, limits: .new())
        #expect(throws: ImageError.self) { try invalid.nextFrame() }
    }

    @Test func scaledGIFAppliesCoverageAfterComposition() throws {
        let data = try #require(Data(base64Encoded: DesktopImageCodecFixtures.gif))
        let limits = ImageLimits.new().withMaxSide(1).withMaxSourceSide(5)
            .withMaxSourcePixels(15).withMaxSourceAlloc(60)
        let cursor = try AnimatedGIF(data, maxDimension: 1, limits: limits)
        let source = try #require(try cursor.nextRawFrame())
        #expect(source.width == 5 && source.height == 3)
        let second = try #require(try cursor.nextFrame())
        #expect(second.width == 1 && second.height == 1)
        #expect(Array(second.rgba) == [188, 188, 0, 34])

        let scaled = try DecodedImage.decode(data: data, maxDimension: 1, limits: limits)
        let expected: [[UInt8]] = [[255, 0, 0, 17], [188, 188, 0, 34], [188, 0, 188, 34]]
        #expect(scaled.frames.map { Array($0.rgba) } == expected)
        #expect(scaled.loopCount == 4)
        let poster = try DecodedImage.decode(data: data, maxDimension: 1, limits: limits.withFirstFrameOnly(true))
        #expect(poster.frames == Array(scaled.frames.prefix(1)))
        #if !os(WASI)
        let streamed = try DecodedImage.decode(
            data: data, maxDimension: 1, limits: limits.withStreamAnimationsOver(1)
        )
        #expect(streamed.streamMotion != nil)
        #expect(streamed.frameRGBA(1)?.rgba == expected[1])
        #expect(streamed.frameRGBA(2)?.rgba == expected[2])
        #endif
    }

    @Test func mipOptOutAppliesToEveryAnimationFrameAndBrowserSlice() throws {
        let data = try #require(Data(base64Encoded: DesktopImageCodecFixtures.gif))
        let full = try DecodedImage.decode(data: data)
        let limits = ImageLimits.new().withMips(false)
        let flat = try DecodedImage.decode(data: data, limits: limits)
        #expect(flat.isAnimated && flat.frames.count == 3)
        let builder = BrowserMipWork(
            name: "animated", frames: full.frames, plays: full.loopCount, generateMips: false
        )
        #expect(try builder.step(budgetPixels: 1) == nil)
        #expect(try builder.step(budgetPixels: 1) == nil)
        let browser = try #require(try builder.step(budgetPixels: 1))
        for i in 0..<3 {
            let levels = try #require(full.chain(forFrame: i)?.levels)
            #expect(levels.count == 3)
            #expect(flat.chain(forFrame: i)?.levels == Array(levels.prefix(1)))
            #expect(browser.chain(forFrame: i)?.levels == Array(levels.prefix(1)))
        }
        #expect(flat.decodedBytes == 3 * 5 * 3 * 4)
        #expect(browser.decodedBytes == flat.decodedBytes)
        #expect(DecodedImage.animationStorage(width: 5, height: 3, generateMips: false) == 120)
        #expect(DecodedImage.animationStorage(width: 5, height: 3) == 132)
    }

    #if !os(WASI)
    @Test func streamedAnimationSkipsSublevelsOnThePosterAndWorker() throws {
        let data = try #require(Data(base64Encoded: DesktopImageCodecFixtures.gif))
        let flat = try DecodedImage.decode(
            data: data, limits: .new().withMips(false).withStreamAnimationsOver(1)
        )
        let stream = try #require(flat.streamMotion)
        defer { stream.trim() }
        #expect(flat.mips.count == 1)
        let ready = DispatchSemaphore(value: 0)
        stream.attachNotifier { ready.signal() }
        _ = stream.select(at: 0.09)
        try #require(ready.wait(timeout: .now() + 10) == .success)
        guard case .exact(let mips) = stream.snapshotOrFallback(frame: 1) else {
            Issue.record("streaming worker did not publish frame 1")
            return
        }
        #expect(mips.count == 1)
        #expect(mips.first?.rgba[32..<36].elementsEqual([0, 255, 0, 255]) == true)
    }
    #endif

    @Test func scaledEagerDecodeChecksCancellationBetweenFrames() throws {
        let data = try #require(Data(base64Encoded: DesktopImageCodecFixtures.gif))
        var checks = 0
        #expect(throws: ImageError("image decode cancelled")) {
            try DecodedImage.decodeCheckingLiveness(
                data: data, id: "thumbnail", maxDimension: 1, limits: .new(), stillOnly: false
            ) {
                checks += 1
                return checks < 4
            }
        }
    }

    #if !os(WASI)
    @Test func firstOnlyOverridesStreamingAndGetsADistinctCacheEntry() throws {
        let gif = try #require(Data(base64Encoded: DesktopImageCodecFixtures.gif))
        let limits = ImageLimits.new().withStreamAnimationsOver(1)
        let cache = ImageCache()
        let motion = cache.loadWithLimits(gif, limits: limits)
        let poster = cache.loadWithLimits(gif, limits: limits.withFirstFrameOnly(true))
        let relaxed = cache.loadWithLimits(gif, limits: limits.withMaxSourceSide(20_000))
        #expect(motion !== poster && motion !== relaxed)
        #expect(cache.loadWithLimits(gif, limits: limits) === motion)
        _ = try motion.wait().get()
        _ = try poster.wait().get()
        let streamed = try #require(motion.state.decoded?.streamMotion)
        let still = try #require(poster.state.decoded)
        #expect(streamed.ends.count == 3 && streamed.plays == 4)
        #expect(!still.isAnimated && still.streamMotion == nil)
        #expect(motion.state.decoded?.frames.count == 1)
        #expect(still.mips == motion.state.decoded?.mips)
    }

    @Test func exportingStreamedFramesDoesNotMutateLivePresentation() throws {
        let data = try #require(Data(base64Encoded: DesktopImageCodecFixtures.gif))
        let cache = ImageCache()
        let streamed = cache.loadWithLimits(data, limits: .new().withStreamAnimationsOver(1))
        _ = try streamed.wait().get()
        let stream = try #require(streamed.state.decoded?.streamMotion)
        let eager = try DecodedImage.decode(data: data)
        let initial = stream.debugState
        #expect(streamed.frameCount == 3 && streamed.frameEnds == eager.effectiveFrameEnds)
        for i in [2, 1, 0, 2] {
            let actual = try #require(streamed.frameRGBA(i))
            #expect(actual == eager.frameRGBA(i))
        }
        #expect(streamed.frameRGBA(3) == nil)
        let final = stream.debugState
        #expect(initial.generation == final.generation && initial.phase == final.phase)
        #expect(initial.shown == final.shown && initial.next == final.next)
        let scaled = try DecodedImage.decode(
            data: data, maxDimension: 2, limits: .new().withStreamAnimationsOver(1)
        )
        let second = try #require(scaled.frameRGBA(1))
        #expect(second.width == 2 && second.height == 1)
    }
    #endif

    #if os(Linux) && canImport(CRuneDesktopImages)
    @Test func webPCursorReadsIndependentPatches() throws {
        let encoded = "UklGRpQAAABXRUJQVlA4WAoAAAASAAAABAAAAgAAQU5JTQYAAAAAAAAAAwBBTk1GNAAAAAAAAAAAAAQAAAIAAFoAAAJWUDhMHAAAAC8EgAAQD0AgQJkq3PCI7KfEPPA/7gXv+IjofwxBTk1GLAAAAAAAAAEAAAEAAAAAAKoAAABWUDhMEwAAAC8BAAAQDzDcwzBR8x/wqEBE/wMA"
        let bytes = try #require(Data(base64Encoded: encoded))
        let eager = try DecodedImage.decode(data: bytes)
        let limits = ImageLimits.new().withStreamAnimationsOver(1)
        let scaled = try DecodedImage.decode(data: bytes, maxDimension: 1, limits: limits)
        #expect(scaled.frameRGBA(1)?.rgba == [221, 90, 89, 136])
        let cursor = try AnimatedWebP(bytes, maxDimension: nil, limits: .new())
        let first = try #require(try cursor.nextFrame())
        let second = try #require(try cursor.nextFrame())
        #expect(try cursor.nextFrame() == nil)
        #expect(cursor.loopCount == 3)
        #expect([first, second] == eager.frames)
        let stream = try DecodedImage.decode(data: bytes, limits: .new().withStreamAnimationsOver(1))
        #expect(stream.frames == [first])
        #expect(stream.streamMotion?.ends.count == 2)
        let poster = try DecodedImage.decode(data: bytes, limits: .new().withFirstFrameOnly(true))
        #expect(poster.frames == [first] && !poster.isAnimated)
    }
    #endif
}
