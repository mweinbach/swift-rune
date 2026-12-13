import Foundation
import Testing
@testable import Rune

@Suite("Image mip readback")
struct ImageMipReadbackTests {
    private func image(width: UInt32, height: UInt32, alpha: UInt8 = 255,
                       gamut: ColorGamut = .srgb) -> CachedImage {
        var bytes = [UInt8](repeating: 255, count: Int(width) * Int(height) * 4)
        for i in stride(from: 0, to: bytes.count, by: 4) {
            bytes[i] = UInt8(truncatingIfNeeded: i)
            bytes[i + 1] = UInt8(truncatingIfNeeded: i / 4)
            bytes[i + 3] = alpha
        }
        let decoded = DecodedImage(id: "pyramid", width: width, height: height, mips: [],
                                   frames: [.init(width: width, height: height, rgba: Data(bytes), durationSeconds: 0)],
                                   gamut: gamut)
        let result = CachedImage(id: .contentHash(Data([alpha])), pixels: Pixels())
        result.state.resolve(with: Result<DecodedImage, ImageLoadError>.success(decoded), into: result.pixels)
        return result
    }

    @Test func lazyMipLevelSelectionDoesNotDecodeUntilRead() throws {
        let image = image(width: 8, height: 4)
        #expect(image.mipCount == 4 && image.decodedBytes == 128)
        #expect(image.mipLevel(for: SIMD2(8, 4)) == 0)
        #expect(image.mipLevel(for: SIMD2(4, 2)) == 1)
        #expect(image.mipLevel(for: SIMD2(4.1, 2)) == 0)
        #expect(image.mipLevel(for: SIMD2(Float.nan, -.infinity)) == 3)
        #expect(image.mipLevel(for: SIMD2(.infinity, 1)) == 0)
        #expect(image.mipToRGBA(4) == nil && image.mipToRGBA(-1) == nil)
        #expect(image.frameRGBA(0)?.rgba.count == 128)
        var atlas = ImageAtlas()
        _ = atlas.place(image.pixels, drawnSize: SIMD2(8, 4))
        #expect(image.decodedBytes == 128)
        let mip = try #require(image.mipToRGBA(2))
        #expect(mip.width == 2 && mip.height == 1 && mip.rgba.count == 8)
        #expect(image.decodedBytes == 128 + 32 + 8 + 4)
        let stored = image.withMip(2) { _, _, bytes in Array(bytes) }
        #expect(stored == mip.rgba)
    }

    @Test func alphaPyramidRetainsStraightFirstReductionAndMatchesEagerPath() throws {
        let image = image(width: 9, height: 7, alpha: 73)
        #expect(image.decodedBytes == (9 * 7 + 4 * 3) * 4)
        let imageData = try #require(image.state.decoded)
        let first = try #require(imageData.frames.first)
        let expected = LinearMipGenerator.generateChain(width: 9, height: 7, straightRGBA: first.rgba)
        #expect(image.withMip(1) { _, _, data in data } == expected[1].rgba)
        #expect(image.decodedBytes == (9 * 7 + 4 * 3) * 4)
        #expect(imageData.mips == expected)
        #expect(image.decodedBytes == expected.reduce(0) { $0 + $1.rgba.count })
    }

    @Test func nativeMipAndSRGBExportKeepDistinctGamuts() throws {
        let image = image(width: 8, height: 4, gamut: .displayP3)
        let native = try #require(image.withMip(0) { _, _, bytes in Array(bytes) })
        let srgb = try #require(image.mipToRGBA(0))
        #expect(native != srgb.rgba)
        #expect(native == image.frameRGBA(0)?.rgba)
        #expect(srgb.rgba == image.toRGBA()?.rgba)
        #expect(image.decodedBytes == 128)
    }

    @Test func transparentPosterAndDegenerateDimensions() {
        let pending = CachedImage(id: .contentHash(Data()), pixels: Pixels())
        #expect(pending.mipCount == 0 && pending.mipLevel(for: SIMD2(1, 1)) == nil)
        #expect(pending.mipToRGBA(0) == nil)
        #expect(LinearMipGenerator.mipCount(width: 0, height: 8) == 0)
        #expect(LinearMipGenerator.mipCount(width: .max, height: 1) == 32)
        let one = image(width: 1, height: 1, alpha: 0)
        #expect(one.mipCount == 1 && one.mipToRGBA(0)?.rgba == [0, 0, 0, 0])
    }

    #if !os(WASI)
    @Test func overlappingReadersShareOneMaterializedPyramid() async {
        let image = image(width: 127, height: 91)
        let result = await withTaskGroup(of: [UInt8]?.self, returning: [[UInt8]].self) { group in
            for _ in 0..<32 {
                group.addTask { image.mipToRGBA(4)?.rgba }
            }
            var results: [[UInt8]] = []
            for await item in group {
                if let item { results.append(item) }
            }
            return results
        }
        #expect(result.count == 32 && Set(result).count == 1)
        #expect(result.first?.count == 7 * 5 * 4)
    }
    #endif
}
