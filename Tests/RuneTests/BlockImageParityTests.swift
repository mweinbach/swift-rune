import Foundation
import RuneRef
import Testing
@testable import Rune

@Suite("ASTC and BC7 texture levels")
struct BlockImageParityTests {
    static func solid(_ color: SIMD4<UInt8>) -> [UInt8] {
        // 2D void extent, unorm16, all coordinates set to one.
        var block: [UInt8] = [0xfc, 0xfd, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff]
        for i in 0..<4 { block += [color[i], color[i]] }
        return block
    }

    @Test func allBlockFootprintsMatchTheRustReference() {
        // Per-format FNV-1a of 128 deterministic 16-byte inputs. The ASTC samples
        // alternate linear and sRGB endpoints, including invalid-mode error texels.
        // Generated independently with rune-image/ktx2 at e2efa0e02.
        let expected: [UInt64] = [
            0x6eeae0b0486a4f62, 0x85bba9a943d6ac1e, 0x6620991668381e0c, 0x80652198a7c72b66,
            0x13244109223f4668, 0x44d016dc5ee5a75e, 0x5389a8ba65e683d5, 0xd22d313ea9a2729e,
            0xb9df353b2cf2a37d, 0xcc8a26832581d6f4, 0x865eaf1eab68c500, 0xc044580714a6171c,
            0x8bc5d87bae1fcc42, 0x5fa1729e5cf31a51, 0xa2f75299ff4d7c2f,
        ]
        func next(_ state: inout UInt64) -> UInt64 {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            return state
        }
        let formats = BlockFormat.astcFootprints.map { BlockFormat.astc(w: $0.0, h: $0.1) } + [.bc7]
        #expect(formats.count == expected.count)
        for (format, reference) in zip(formats, expected) {
            let w = Int(format.blockDimensions.width), h = Int(format.blockDimensions.height)
            var state: UInt64 = 0x6a09e667f3bcc909
            var hash: UInt64 = 14695981039346656037
            var out = [SIMD4<UInt8>](repeating: .zero, count: w * h)
            var astc = ASTCDecoder(), bc7 = BC7Decoder()
            for i in 0..<128 {
                let data = TextureBlock(low: next(&state), high: next(&state))
                if format.isBC7 { bc7.decode(data, into: &out) }
                else { astc.decode(data, width: w, height: h, srgb: i.isMultiple(of: 2), into: &out) }
                out.withUnsafeBytes { bytes in
                    for byte in bytes { hash = (hash ^ UInt64(byte)) &* 1099511628211 }
                }
            }
            #expect(hash == reference, "Mismatch for \(format)")
        }
    }

    @Test func footprintsValidateBeforeAllocating() throws {
        let astc = BlockFormat.astc(w: 8, h: 6)
        #expect(astc.isASTC && astc.isValid)
        #expect(astc.levelByteLen(width: 9, height: 7) == 64)
        #expect(BlockFormat.bc7.levelByteLen(width: UInt32.max, height: UInt32.max) == nil)
        #expect(BlockFormat.bc7.levelByteLen(width: 0, height: 8) == nil)
        #expect(!BlockFormat.astc(w: 6, h: 8).isValid)
        #expect(BlockFormat.astc(w: 0, h: 1).levelByteLen(width: 1, height: 1) == nil)
        let red = Self.solid([255, 0, 0, 255])
        let green = Self.solid([0, 255, 0, 255])
        let blue = Self.solid([0, 0, 255, 255])
        let violet = Self.solid([164, 46, 190, 137])
        let bytes = red + green + blue + violet
        let pixels = try astc.decode(width: 9, height: 7, bytes: bytes)
        #expect(pixels.count == 9 * 7 * 4)
        #expect(pixels.prefix(4) == [255, 0, 0, 255])
        #expect(Array(pixels[32..<36]) == [0, 255, 0, 255])
        #expect(Array(pixels[(6 * 9 * 4)..<(6 * 9 * 4 + 4)]) == [0, 0, 255, 255])
        #expect(pixels.suffix(4) == [164, 46, 190, 137])
        #expect(throws: ImageError("image exceeds pixel budget")) {
            try astc.decode(width: 9, height: 7, bytes: bytes, maxAlloc: UInt64(9 * 7 * 4 - 1))
        }
        #expect(throws: ImageError.self) {
            try BlockFormat.bc7.decode(width: UInt32.max, height: UInt32.max, bytes: [])
        }
        for levels in [[], [red], [bytes, green, red, violet, green]] as [[[UInt8]]] {
            #expect(throws: ImageError.self) {
                try DecodedImage(id: "bad", blocks: Blocks(format: astc, size: [9, 7], levels: levels))
            }
        }
        let good = Blocks(format: astc, size: [9, 7], levels: [bytes])
        #expect(throws: ImageError.self) {
            try DecodedImage(id: "bad", blocks: good, limits: .new().withMaxAlloc(63))
        }
        let tinyBudget = try DecodedImage(id: "bounded", blocks: good, limits: .new().withMaxAlloc(64))
        #expect(tinyBudget.decodedBytes == 64 && tinyBudget.toRGBA() == nil)
        #expect(tinyBudget.frameRGBA(0) == nil)
    }

    @Test func keyedBlockReadbackPackedFlagsAndPartialPyramid() throws {
        let cache = ImageCache()
        let key = ImageId.contentHash(Data("compressed".utf8))
        let block = Self.solid([64, 32, 0, 128])
        let blocks = Blocks(format: .astc(w: 4, h: 4), size: [8, 4], levels: [block + block, block],
                            gamut: .displayP3, srgb: false, premultiplied: true)
        let image = cache.blocks(key, blocks: blocks)
        #expect(image.isReady && image.isBlocks && image.error == nil)
        #expect(image === cache.blocks(key, blocks: Blocks(format: .bc7, size: [1, 1], levels: [])))
        #expect(image !== cache.loadKeyed(key, bytes: Data()))
        #expect(image.decodedBytes == 48 && image.frameCount == 1 && image.mipCount == 2)
        #expect(image.intrinsicSize?.width == 8 && image.size?.height == 4)
        #expect(image.mipLevel(for: [1, 1]) == 1)
        #expect(image.gamut == .displayP3 && image.pixels.gamut == .displayP3)
        #expect(image.withMip(0) { _, _, _ in true } == nil)
        let frame = try #require(image.frameRGBA(0))
        #expect(frame.gamut == .displayP3 && frame.rgba.prefix(4) == [188, 137, 0, 128])
        #expect(image.frameRGBA(1) == nil)
        let copy = try #require(image.withCopyPixels { $0 })
        #expect(copy.toStraightRGBA() == image.toRGBA()?.rgba)
        #expect(image.toRGBA()?.rgba == image.pixels.toRGBA()?.rgba)
        #expect(image.mipToRGBA(1)?.rgba.count == 4 * 2 * 4)
        var atlas = ImageAtlas()
        atlas.setBacking(.gpu)
        let placedResult = atlas.placeAtFilteredHeld(image.pixels, drawnSize: [1, 1])
        let placed = try #require(placedResult)
        let index = placed.placed.page
        #expect(placed.placed.linear && placed.placed.premultiplied && placed.placed.gamut == .displayP3)
        #expect(placed.placed.rect == SIMD4<UInt32>(0, 0, 4, 2))
        #expect(atlas.pages[index].width == 4 && atlas.pages[index].height == 2)
        let metadata = try #require(atlas.pages[index].blockMeta)
        #expect(metadata.mipLevel == 1 && metadata.levelBytes == 16 && metadata.totalBlockBytes == 48)
        let upload = try #require(atlas.takeBlockUpload(index))
        #expect(upload.level(1)?.bytes == block)
        #expect(upload.level(-1) == nil && upload.level(2) == nil)
        #expect(upload.decodeLevelRGBA(1)?.bytes.prefix(4) == [64, 32, 0, 128])
        #expect(atlas.readPageRGBA(at: index).prefix(4) == [137, 99, 0, 128])
        #expect(atlas.pages[index].imageTextureSource?.atlas.texels.prefix(4) == [64, 32, 0, 128])
        atlas.finishBlockUpload(index, upload: upload)
        atlas.endFrame()
        let held = try #require(placed.held)
        #expect(atlas.canHold(held))
        #expect(image.decodedBytes == 48)
        let nearestResult = atlas.placeAtFiltered(image.pixels, drawnSize: [1, 1], filter: .nearest)
        let nearest = try #require(nearestResult)
        #expect(nearest.placed.rect == SIMD4<UInt32>(0, 0, 8, 4))
    }
}
