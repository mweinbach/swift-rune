import Foundation
import Testing
@testable import Rune

@Suite("Image updates and placement")
struct ImageUpdateTests {
    @Test func keyedHitsAreLazyAndLimitsAreIsolated() {
        let cache = ImageCache()
        let key = ImageId.contentHash(Data("key".utf8))
        var reads = 0
        func input() -> Data {
            reads += 1
            return Data("not an image".utf8)
        }
        let first = cache.loadKeyed(key, bytes: input())
        let second = cache.loadKeyedWithLimits(key, bytes: input(), limits: .new())
        #expect(first === second)
        #expect(reads == 1)
        let smaller = cache.loadKeyedWithLimits(key, bytes: input(), limits: ImageLimits.new().withMaxSide(10))
        #expect(smaller.id != first.id)
        #expect(reads == 2)
    }

    @Test func invalidRGBALeavesFrameAndTicketIntact() throws {
        let cache = ImageCache()
        let pixels = Pixels.fromRGBA(width: 1, height: 1, rgba: [1, 2, 3, 4])
        let ticket = pixels.advanceTicket()
        #expect(throws: RgbaError.byteLengthMismatch(expected: 4, actual: 3)) {
            try cache.tryRGBAInto(pixels, width: 1, height: 1, data: [5, 6, 7])
        }
        #expect(throws: RgbaError.dimensionsTooLarge(width: .max, height: .max, maxSide: IMAGE_MAX_SIDE)) {
            try cache.tryRGBAInto(pixels, width: .max, height: .max, data: [])
        }
        #expect(pixels.isCurrentTicket(ticket))
        #expect(pixels.rgbaBytes() == [1, 2, 3, 4])
        try cache.tryRGBAInto(pixels, width: 0, height: 0, data: [])
        #expect(pixels.rgbaBytes().isEmpty)
    }

    @Test func clippedPatchKeepsSharedBytesAndUploadsOnlyDirtyPixels() throws {
        let original = SharedPixelBytes(Array(repeating: 0, count: 24))
        let pixels = Pixels.fromShared(width: 3, height: 2, original)
        let source = Array(UInt8(0)..<24)
        var atlas = ImageAtlas()
        atlas.setBacking(.gpu)
        let size = SIMD2<Float>(3, 2)
        let initial = atlas.place(pixels, drawnSize: size)
        let slot = try #require(initial)
        atlas.drainPageUploads(at: slot.page) { _, _, _, _, _ in }
        let generation = pixels.generation
        pixels.updateRects(width: 3, height: 2, src: source, rects: [SIMD4(3, 0, .max, 1), SIMD4(1, 1, 0, 1)])
        #expect(pixels.generation == generation)
        pixels.updateRects(width: 3, height: 2, src: source, rects: [SIMD4(2, 1, .max, .max)])
        #expect(pixels.generation == generation + 1)
        #expect(original.bytes.allSatisfy { $0 == 0 })
        #expect(pixels.rgbaBytes() == Array(repeating: 0, count: 20) + [20, 21, 22, 23])
        _ = atlas.place(pixels, drawnSize: size)
        var writes: [SIMD4<UInt32>] = []
        atlas.drainPageUploads(at: slot.page) { x, y, w, h, bytes in
            writes.append(SIMD4(x, y, w, h))
            #expect(bytes == [20, 21, 22, 23])
        }
        #expect(writes == [SIMD4(slot.rect.x + 2, slot.rect.y + 1, 1, 1)])
        // A slot that missed an intermediate generation must receive both changes.
        pixels.updateRects(width: 3, height: 2, src: source, rects: [SIMD4(0, 0, 1, 1)])
        pixels.updateRects(width: 3, height: 2, src: source, rects: [SIMD4(1, 0, 1, 1)])
        _ = atlas.place(pixels, drawnSize: size)
        var uploaded: [UInt8] = []
        atlas.drainPageUploads(at: slot.page) { _, _, _, _, bytes in uploaded += bytes }
        #expect(uploaded == pixels.rgbaBytes())
    }

    @Test func invertSnappedLetterboxAndCrop() throws {
        let size = SIMD2<Float>(100, 100)
        let fit = SurfaceFit.fit
        let drawn = try #require(fit.placement(elementSize: size, imageSize: (300, 100)))
        #expect(drawn.rect == SIMD4<Float>(0, 34, 100, 33))
        let point = SIMD2<Float>(50, 33.5)
        #expect(fit.sourcePoint(point, elementSize: size, imageSize: (300, 100)) == nil)
        let top = SIMD2<Float>(150, 0)
        #expect(fit.sourcePoint(point, elementSize: size, imageSize: (300, 100), scale: 2) == top)
        #expect(fit.sourcePoint(point, elementSize: size, imageSize: (300, 100), clamped: true) == top)
        #expect(fit.sourcePoint(point, elementSize: size, imageSize: (300, 100), scale: 0) == nil)
        let corner = try #require(SurfaceFit.fill.sourcePoint(.zero, elementSize: size, imageSize: (200, 100)))
        #expect(corner == SIMD2<Float>(50, 0))
    }
}
