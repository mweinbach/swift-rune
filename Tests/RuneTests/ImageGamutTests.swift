import Foundation
import Testing
@testable import Rune

@Suite("Wide-gamut image storage and clipboard conversion")
struct ImageGamutTests {
    @Test func straightColorsAndSharedSnapshots() throws {
        let native: [UInt8] = [255, 0, 0, 255, 200, 120, 60, 255, 0, 200, 0, 255, 30, 200, 220, 255,
                               200, 120, 60, 128, 128, 128, 128, 128, 0, 0, 0, 0]
        let converted: [UInt8] = [255, 0, 0, 255, 213, 115, 42, 255, 0, 204, 0, 255, 0, 204, 223, 255,
                                  213, 115, 42, 128, 128, 128, 128, 128, 0, 0, 0, 0]
        let px = Pixels()
        for shared in [false, true] {
            if shared {
                px.setSharedGamut(width: 7, height: 1, SharedPixelBytes(native), gamut: .displayP3)
            } else {
                px.setGamut(width: 7, height: 1, rgba: native, gamut: .displayP3)
            }
            #expect(px.gamut == .displayP3)
            #expect(px.rgbaBytes() == native)
            #expect(px.toRGBA()?.rgba == converted)
            #expect(px.withCopyPixels { $0 } == .straight(width: 7, height: 1, bytes: converted))
            let generation = px.generation
            px.set(width: 7, height: 1, rgba: [0])
            #expect(px.generation == generation)
            #expect(px.gamut == .displayP3)
            px.withRGBA { _, _, bytes in
                px.updateRects(width: 7, height: 1, src: Array(repeating: 255, count: 28), rects: [SIMD4(0, 0, 1, 1)])
                #expect(bytes == native)
            }
            #expect(px.gamut == .displayP3)
            #expect(px.toRGBA()?.rgba.prefix(4) == [255, 255, 255, 255])
        }
        px.setGamut(width: 0, height: 0, rgba: [], gamut: .displayP3)
        #expect(px.gamut == .srgb)
    }

    @Test func reuseAndPlacement() throws {
        let rgba: [UInt8] = [200, 120, 60, 255]
        let px = Pixels.fromRGBA(width: 1, height: 1, rgba: rgba)
        let identity = px.rgbaStorageObjectIdentifierForTest
        let recycled = px.replaceGamut(width: 1, height: 1, rgba: rgba, gamut: .bt2020)
        #expect(recycled == rgba)
        #expect(px.rgbaStorageObjectIdentifierForTest == identity)
        let rgb = try #require(px.toRGBA()?.rgba)
        #expect(rgb[0] > 200 && rgb[1] < 120 && rgb[2] < 60 && rgb[3] == 255)
        var atlas = ImageAtlas()
        #expect(atlas.place(px, drawnSize: SIMD2(1, 1))?.gamut == .bt2020)
        px.set(width: 1, height: 1, rgba: rgba)
        #expect(atlas.place(px, drawnSize: SIMD2(1, 1))?.gamut == .srgb)
        let mip = ImageMipLevel(width: 1, height: 1, rgba: Data(rgba))
        let decoded = DecodedImage(id: "wide", width: 1, height: 1, mips: [mip], gamut: .displayP3)
        px.setDecoded(decoded)
        #expect(px.gamut == .displayP3)
        #expect(px.toRGBA()?.rgba == [213, 115, 42, 255])
        #expect(atlas.place(px, drawnSize: SIMD2(1, 1))?.gamut == .displayP3)
    }

    @Test func changingGamutInvalidatesHeldWithoutRecyclingBorrowedPixels() throws {
        var atlas = ImageAtlas()
        let base: [UInt8] = [255, 0, 0, 255, 0, 0, 0, 255]
        let wide: [UInt8] = [255, 0, 0, 255, 200, 120, 60, 255]
        let px = Pixels.fromRGBA(width: 2, height: 1, rgba: base)
        let storage = px.rgbaStorageObjectIdentifierForTest
        let firstPlacement = atlas.placeAtFilteredHeld(px, drawnSize: SIMD2(2, 1), filter: .nearest)
        let first = try #require(firstPlacement)
        let held = try #require(first.held)
        #expect(first.placed.gamut == .srgb && atlas.canHold(held))
        #expect(px.replaceGamut(width: 2, height: 1, rgba: wide, gamut: .displayP3) == base)
        #expect(px.rgbaStorageObjectIdentifierForTest == storage)
        #expect(!atlas.canHold(held))
        let secondPlacement = atlas.placeAtFilteredHeld(px, drawnSize: SIMD2(2, 1), filter: .nearest)
        let second = try #require(secondPlacement)
        let wideHeld = try #require(second.held)
        #expect(second.placed.gamut == .displayP3 && atlas.canHold(wideHeld))
        #expect(px.replace(width: 2, height: 1, rgba: base) == wide)
        #expect(px.gamut == .srgb && !atlas.canHold(wideHeld))
        let recycled = px.withRGBA { _, _, snapshot in
            let bytes = px.replaceGamut(width: 2, height: 1, rgba: wide, gamut: .displayP3)
            #expect(snapshot == base)
            return bytes
        }
        #expect(recycled == [] && px.rgbaStorageObjectIdentifierForTest != storage)
        let generation = px.generation
        #expect(px.replaceGamut(width: 2, height: 1, rgba: [1, 2, 3], gamut: .srgb).isEmpty)
        px.setSharedGamut(width: 2, height: 1, SharedPixelBytes([1, 2, 3, 4]), gamut: .srgb)
        #expect(px.generation == generation && px.gamut == .displayP3)
        #expect(px.replaceGamut(width: 0, height: 0, rgba: [], gamut: .displayP3) == wide)
        #expect(px.gamut == .srgb && atlas.place(px, drawnSize: SIMD2(2, 1)) == nil)
    }

    @Test func platformFormats() {
        let input: [UInt8] = [20, 60, 100, 128, 12]
        #expect(PixelConversion.toBGRAPremul(input) == [50, 30, 10, 128])
        #if _endian(little)
        #expect(PixelConversion.toARGB8888Premul(input) == [50, 30, 10, 128])
        #endif
        #expect(PixelConversion.toBGRXOnWhite(input) == [177, 157, 137, 255])
        var short: [UInt8] = [8, 9, 1]
        PixelConversion.premultiply(input, into: &short)
        #expect(short == [8, 9, 1])
    }
}
