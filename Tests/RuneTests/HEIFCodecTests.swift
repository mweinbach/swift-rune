import Foundation
import Testing
@testable import Rune

@Suite("HEIF/HEIC optional still images")
struct HEIFCodecTests {
    private func box(_ major: String, _ compatible: [String], wide: Bool = false) -> Data {
        let body = Array(major.utf8) + [0, 0, 0, 0] + compatible.flatMap { Array($0.utf8) }
        let count = body.count + (wide ? 16 : 8)
        var data = Data()
        withUnsafeBytes(of: UInt32(wide ? 1 : count).bigEndian) { data.append(contentsOf: $0) }
        data.append(contentsOf: "ftyp".utf8)
        if wide { withUnsafeBytes(of: UInt64(count).bigEndian) { data.append(contentsOf: $0) } }
        data.append(contentsOf: body)
        return data
    }

    @Test func brandsAreBoundedAndEveryAV1CompatibleBrandWins() {
        for wide in [false, true] {
            for brand in ["heic", "heix", "hevc", "hevx", "heim", "heis", "hevm", "hevs", "mif1", "msf1"] {
                #expect(HEIFCodec.isHEIF(box(brand, [], wide: wide)))
                #expect(HEIFCodec.isHEIF(box("iso8", ["isom", brand], wide: wide)))
                #expect(!HEIFCodec.isHEIF(box("avis", [brand], wide: wide)))
                #expect(!HEIFCodec.isHEIF(box(brand, ["avif"], wide: wide)))
            }
            #expect(!HEIFCodec.isHEIF(box("mp42", ["isom"], wide: wide)))
            let brands = [String](repeating: "isom", count: 255)
            #expect(HEIFCodec.isHEIF(box("heic", brands + ["iso8"], wide: wide)))
            #expect(!HEIFCodec.isHEIF(box("heic", brands + ["avif"], wide: wide)))
            #expect(!HEIFCodec.isHEIF(box("heic", brands + ["mif1", "iso8"], wide: wide)))
            let full = box("heic", ["mif1"], wide: wide)
            for count in 0..<full.count {
                #expect(!HEIFCodec.isHEIF(full.prefix(count)))
            }
        }
        var malformed = box("heic", ["mif1"])
        malformed[3] = 0
        #expect(HEIFCodec.isHEIF(malformed))
        malformed.append(0)
        #expect(!HEIFCodec.isHEIF(malformed))
        malformed[3] = 15
        #expect(!HEIFCodec.isHEIF(malformed))
        var overflow = box("heic", [], wide: true)
        overflow.replaceSubrange(8..<16, with: [UInt8](repeating: 255, count: 8))
        #expect(!HEIFCodec.isHEIF(overflow))
    }

    @Test func budgetsAndStridedAlpha() throws {
        let limits = ImageLimits(maxSide: 8, maxPixels: 24, maxAlloc: 64)
        #expect(try HEIFCodec.checkedBytes(width: 8, height: 2, limits: limits) == 64)
        #expect(throws: HeifError.overBudget(width: 6, height: 3)) {
            try HEIFCodec.checkedBytes(width: 6, height: 3, limits: limits)
        }
        #expect(throws: HeifError.self) { try HEIFCodec.checkedBytes(width: 0, height: 1, limits: limits) }
        #expect(throws: HeifError.self) { try HEIFCodec.checkedBytes(width: 9, height: 1, limits: limits) }
        #expect(throws: HeifError.self) { try HEIFCodec.planeLength(width: 1, height: 3, stride: Int.max, bpp: 4) }
        #expect(throws: HeifError.self) { try HEIFCodec.planeLength(width: 2, height: 1, stride: 7, bpp: 4) }
        #expect(try HEIFCodec.planeLength(width: 2, height: 2, stride: 10, bpp: 4) == 18)
        func unpack(_ input: [UInt8], _ alpha: Bool, _ premultiplied: Bool) throws -> [UInt8] {
            try input.withUnsafeBufferPointer { buffer in
                try HEIFCodec.unpack(buffer, width: 2, height: 2, stride: 10, alpha: alpha,
                                     premultiplied: premultiplied, limits: limits)
            }
        }
        let rgb: [UInt8] = [1, 2, 3, 4, 5, 6, 9, 9, 9, 9, 7, 8, 9, 10, 11, 12]
        let rgba: [UInt8] = [64, 32, 0, 128, 100, 2, 4, 0, 9, 9, 12, 13, 14, 255, 6, 0, 1, 3]
        #expect(try unpack(rgb, false, false) == [1, 2, 3, 255, 4, 5, 6, 255, 7, 8, 9, 255, 10, 11, 12, 255])
        #expect(try unpack(rgba, true, true) == [128, 64, 0, 128, 0, 0, 0, 0, 12, 13, 14, 255, 255, 0, 85, 3])
        #expect(try unpack(rgba, true, false) == Array(rgba[0..<8] + rgba[10...]))
        #expect(throws: HeifError.self) { try unpack(Array(rgba.dropLast()), true, false) }
        #expect(throws: HeifError.self) { try unpack(Array(rgb.dropLast()), false, false) }
    }

    @Test func errorsDistinguishTheOptionalBackendFromMalformedImages() throws {
        let input = box("heic", [])
        #if !HeifImages
        #expect(throws: HeifError.featureDisabled) {
            try HEIFCodec.readRGBA(input, limits: .new())
        }
        #if !canImport(ImageIO)
        do {
            _ = try DecodedImage.decode(data: input)
            Issue.record("HEIC was accepted without a decoder")
        } catch let error as ImageError {
            #expect(error.description == HeifError.featureDisabled.description)
        }
        #endif
        #elseif canImport(CRuneDesktopImages)
        #expect(throws: HeifError.overBudget(width: 0, height: 0)) {
            try HEIFCodec.readRGBA(input, limits: .init(maxPixels: 0))
        }
        #expect(throws: HeifError.invalidInput("empty HEIF input")) {
            try HEIFCodec.readRGBA(Data(), limits: .new())
        }
        #expect(throws: HeifError.self) { try HEIFCodec.readRGBA(input, limits: .new()) }
        #else
        #expect(throws: HeifError.codecUnavailable("system libheif is not available on this target")) {
            try HEIFCodec.readRGBA(input, limits: .new())
        }
        #endif
    }

    #if HeifImages && canImport(CRuneDesktopImages)
    @Test func decodesStillWithColorMetadataAndChecksLimitsBeforeResizing() throws {
        // An opaque red 32×16 HEVC intra frame, encoded with x265 and an nclx P3 profile.
        let data = try #require(Data(base64Encoded: """
        AAAAGGZ0eXBoZWljAAAAAG1pZjFoZWljAAABS21ldGEAAAAAAAAAIWhkbHIAAAAAAAAAAHBpY3QAAAAA
        AAAAAAAAAAAAAAAADnBpdG0AAAAAAAEAAAAjaWluZgAAAAAAAQAAABVpbmZlAgAAAAABAABodmMxAAAA
        AM9pcHJwAAAAsGlwY28AAABxaHZjQwEECAAAAJ+oAAAAAB7wAPz9+PgAAA8DoAABABdAAQwB//8ECAAA
        AwCfqAAAAwAAHroCQKEAAQAmQgEBBAgAAAMAn6gAAAMAAB6gQhFluqvK8BaAgAAAAwCAAAADAISiAAEA
        BkQBwXPAiQAAABRpc3BlAAAAAAAAACAAAAAQAAAAEHBpeGkAAAAAAwgICAAAABNjb2xybmNseAAMAA0A
        BgAAAAAXaXBtYQAAAAAAAAABAAEEgQIDBAAAAB5pbG9jAAAAAEQAAAEAAQAAAAEAAAFrAAAAFgAAAB5t
        ZGF0AAAAEigBr3j3BAP/Tz3+ltQ9Jpt/gA==
        """, options: .ignoreUnknownCharacters))
        let pixels: HEIFCodec.Pixels
        do {
            pixels = try HEIFCodec.readRGBA(data, limits: .new())
        } catch HeifError.codecUnavailable {
            return
        } catch HeifError.decodeFailed(let reason) where reason.localizedCaseInsensitiveContains("plugin") ||
            reason.localizedCaseInsensitiveContains("unsupported codec") {
            return  // Some libheif installations have no HEVC plug-in.
        }
        #expect(pixels.width == 32 && pixels.height == 16)
        #expect(pixels.gamut == .displayP3)
        #expect(pixels.rgba.count == 32 * 16 * 4)
        #expect(pixels.rgba[0] > 240 && pixels.rgba[1] < 8 && pixels.rgba[2] < 8 && pixels.rgba[3] == 255)
        #expect(throws: HeifError.overBudget(width: 32, height: 16)) {
            try HEIFCodec.readRGBA(data, limits: .init(maxPixels: 511))
        }
        var limits = ImageLimits(maxSide: 8, maxPixels: 32, maxAlloc: 128)
        limits.maxSourceSide = 32
        limits.maxSourcePixels = 512
        limits.maxSourceAlloc = 2048
        let thumb = try DecodedImage.decode(data: data, maxDimension: 8, limits: limits)
        #expect(thumb.width == 8 && thumb.height == 4)
        #expect(thumb.gamut == .displayP3)
        #expect(throws: ImageError.self) { try DecodedImage.decode(data: data, limits: limits) }
    }
    #endif
}
