import Foundation
import Testing
@testable import Rune

@Suite("AVIF and JPEG XL")
struct ModernImageCodecTests {
    private func box(_ kind: String, payload: Data) -> Data {
        let length = UInt32(8 + payload.count)
        let prefix = [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: length >> $0) }
        return Data(prefix) + Data(kind.utf8) + payload
    }

    private func container(_ boxes: Data...) -> Data {
        let header = Data(ImageHeaderValidator.jxlContainerSig)
        let brands = box("ftyp", payload: Data("jxl \0\0\0\0jxl ".utf8))
        return boxes.reduce(header + brands, +)
    }

    private func split(_ data: Data) -> Data {
        container(
            box("jxlp", payload: Data([0, 0, 0, 0]) + data.prefix(3)),
            box("jxlp", payload: Data([128, 0, 0, 1]) + data.dropFirst(3))
        )
    }

    @Test func headerBudgetsApplyBeforeDecoding() throws {
        let jxl = try #require(Data(base64Encoded: Self.rgb))
        for source in [jxl, container(box("jxlc", payload: jxl)), split(jxl)] {
            let result = try ImageHeaderValidator.probeDimensions(Array(source), limits: .new())
            #expect(result.0 == 3 && result.1 == 2)
            for limits in [ImageLimits.new().withMaxSide(2), .new().withMaxPixels(5), .new().withMaxAlloc(23)] {
                #expect(throws: ImageLoadError.self) { try ImageHeaderValidator.check(source, limits: limits) }
                #expect(throws: ImageError.self) { try DecodedImage.decode(data: source, limits: limits) }
            }
        }
        let missingChunk = container(box("jxlp", payload: Data([128, 0, 0, 1]) + jxl))
        #expect(throws: ImageLoadError.self) { try ImageHeaderValidator.check(missingChunk) }
        #expect(throws: ImageLoadError.self) { try ImageHeaderValidator.check(Data(jxl.prefix(3))) }
        let avif = try #require(Data(base64Encoded: Self.alphaAVIF))
        let dimensions = try AvifLimits.inspectWithDimensions(Array(avif), limits: .new()).dimensions
        #expect(dimensions.0 == 4 && dimensions.1 == 2)
        #expect(throws: ImageLoadError.self) {
            try ImageHeaderValidator.check(avif, limits: .new().withMaxPixels(7))
        }
    }

    @Test func workingMemoryDoesNotConsumeTheOutputBudget() {
        #expect(ModernImageCodec.workingMemoryBudget(width: 1, height: 1) == 16 * 1024 * 1024 + 64)
        #expect(ModernImageCodec.workingMemoryBudget(width: 4000, height: 3000) >= 400 * 1024 * 1024)
        #expect(ModernImageCodec.workingMemoryBudget(width: .max, height: .max) == Int(clamping: UInt64(1) << 32))
    }

    #if canImport(CRuneDesktopImages) && !os(macOS)
    @Test(.enabled(if: ModernImageCodec.jpegXL.hasSystemDecoder))
    func losslessContainersOrientationAndLimits() throws {
        let jxl = try #require(Data(base64Encoded: Self.rgb))
        let limits = ImageLimits.new().withMaxSide(3).withMaxPixels(6).withMaxAlloc(24)
        let expected: [UInt8] = [
            255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255,
            255, 255, 0, 255, 0, 255, 255, 255, 255, 0, 255, 255,
        ]
        for source in [jxl, container(box("jxlc", payload: jxl)), split(jxl)] {
            let decoded = try DecodedImage.decode(data: source, limits: limits)
            #expect(decoded.width == 3 && decoded.height == 2)
            #expect(decoded.frames.first?.rgba == Data(expected))
        }
        // JXL metadata and an EXIF box both request 90 degrees clockwise.
        let oriented = Data([0xff, 0x0a, 8, 0, 4, 0x58, 0x20, 0x26]) + jxl.dropFirst(6)
        let exif = Data([
            0, 0, 0, 0, 73, 73, 42, 0, 8, 0, 0, 0, 1, 0,
            18, 1, 3, 0, 1, 0, 0, 0, 6, 0, 0, 0, 0, 0, 0, 0,
        ])
        let wrapped = container(box("Exif", payload: exif), box("jxlc", payload: oriented))
        for source in [oriented, wrapped] {
            let decoded = try DecodedImage.decode(data: source, limits: limits)
            #expect(decoded.width == 2 && decoded.height == 3)
            #expect(decoded.frames.first?.rgba == Data([
                255, 255, 0, 255, 255, 0, 0, 255,
                0, 255, 255, 255, 0, 255, 0, 255,
                255, 0, 255, 255, 0, 0, 255, 255,
            ]))
        }
        #expect(throws: ImageError.self) { try DecodedImage.decode(data: jxl.prefix(8)) }
    }

    @Test(.enabled(if: ModernImageCodec.jpegXL.hasSystemDecoder))
    func straightAndAssociatedAlphaAndGrayscale() throws {
        let rgba = try #require(Data(base64Encoded: Self.rgba))
        let associated = Data([0xff, 0x0a, 8, 0x10, 0x30, 0, 0x4a]) + rgba.dropFirst(6)
        let gray = try #require(Data(base64Encoded: Self.gray))
        let grayAlpha = try #require(Data(base64Encoded: Self.grayAlpha))
        let fixtures: [(Data, [UInt8])] = [
            (rgba, [200, 100, 50, 128, 0, 0, 0, 0, 255, 0, 0, 255, 0, 0, 255, 64]),
            (associated, [255, 199, 100, 128, 0, 0, 0, 0, 255, 0, 0, 255, 0, 0, 255, 64]),
            (gray, [0, 0, 0, 255, 85, 85, 85, 255, 170, 170, 170, 255, 255, 255, 255, 255]),
            (grayAlpha, [200, 200, 200, 128, 0, 0, 0, 0, 100, 100, 100, 255, 255, 255, 255, 64]),
        ]
        for (input, expected) in fixtures {
            let decoded = try DecodedImage.decode(data: input)
            #expect(decoded.frames.first?.rgba == Data(expected))
        }
    }

    @Test(.enabled(if: ModernImageCodec.jpegXL.hasSystemDecoder))
    func wideGamutAnimationAndLossyResizing() throws {
        let p3 = try #require(Data(base64Encoded: Self.displayP3))
        let warm = try #require(DecodedImage.decode(data: p3).frames.first?.rgba)
        #expect(warm[12] > 180 && warm[13] < 90 && warm[15] == 255)
        let animated = try #require(Data(base64Encoded: Self.animation))
        let first = try DecodedImage.decode(data: animated)
        #expect(first.frames.count == 1)
        #expect(first.frames.first?.rgba.prefix(4) == Data([255, 0, 0, 255]))
        let lossy = try #require(Data(base64Encoded: Self.lossy))
        let limits = ImageLimits.new().withMaxSide(2).withMaxSourceSide(8)
            .withMaxSourceAlloc(256).withMaxSourcePixels(64)
        let resized = try DecodedImage.decode(data: lossy, maxDimension: 2, limits: limits)
        #expect(resized.width == 2 && resized.height == 2)
        let bytes = try #require(resized.frames.first?.rgba)
        #expect(bytes[0] > 225 && bytes[2] < 65 && bytes[6] > 225 && bytes[4] < 65)
        #expect(throws: ImageError.self) {
            try DecodedImage.decode(data: lossy, maxDimension: 2, limits: limits.withMaxSourceAlloc(255))
        }
    }

    @Test(.enabled(if: ModernImageCodec.avif.hasSystemDecoder))
    func avifPrimaryAndAuxiliaryAlpha() throws {
        let opaque = try #require(Data(base64Encoded: Self.opaqueAVIF))
        let alpha = try #require(Data(base64Encoded: Self.alphaAVIF))
        let base = try #require(DecodedImage.decode(data: opaque).frames.first?.rgba)
        let rgba = try #require(DecodedImage.decode(data: alpha).frames.first?.rgba)
        #expect(rgba.count == 32 && base.count == 32)
        for i in 0..<8 {
            let index = i * 4
            #expect(rgba[index] > 245 && rgba[index + 1] < 10 && rgba[index + 2] < 10)
            #expect(rgba[index..<(index + 3)] == base[index..<(index + 3)])
            #expect(base[index + 3] == 255)
            #expect(rgba[index + 3] == UInt8(i % 4 * 85))
        }
        #expect(throws: ImageError.self) {
            try DecodedImage.decode(data: alpha, limits: .new().withMaxAlloc(31))
        }
    }
    #endif

    // Tiny real JPEG XL fixtures shared with rune-image's codec tests and
    // lossless 4x2 AVIF color bars with and without an auxiliary alpha plane.
    private static let rgb =
        "/woIQBAJCAIBAOQCSxibnHGEAziAAzggSsA5BQEAIESACBABIkDk+Zd7+h5aZ+9TVXVvkiQJAXV3d3d39////1v1ZmZmZuD/" +
        "/Xv+e2jMOeda+9ybJElCQFVVVVVV9f///9z7uru7u+H//Xv+e2jMOeda+9ybJElCQFVVVVVV9f///9z7uru7u+H//Xv+e2jM" +
        "Oeda+9ybJElCQFVVVVVV9f///9z7uru7uy8QBwCHv6Pf4c/R7/DH4X/0H/5H/+F/9IeQChk="
    private static let rgba =
        "/woIELASCAgQAMwCSxibnHGEAziAAzggSsA5BQEAIESACBABIkDkeeSevqBz762qqnpJkiQE1N3d3d3dMzPzqv7u7u4u/L9/" +
        "z38PjTnnXGufe5MkSQioqqqqqqr+//+fe193d3c3/L9/z38PjTnnXGufe5MkSQioqqqqqqr+//+fe193d3c3/L9/z38PjTnn" +
        "XGufe5MkSQioqqqqqqr+//+fe193d3f3BYQA4Al5d3kcnzWe/s9Mnn0PzlMsuAE="
    private static let gray =
        "/woIEBAUNwIIAgEAnAJLGJuccYQDOIADOCBKwDkFAQAgRIAIEAEiQOR55J6+oHPvraqqekmSJATU3d3d3d0zM/Oq/u7u7i78" +
        "v3/Pfw+NOedca597kyRJCKiqqqqqqv7//597X3d3dzf8v3/Pfw+NOedca597kyRJCKiqqqqqqv7//597X3d3dzf8v3/Pfw+N" +
        "Oedca597kyRJCKiqqqqqqv7//597X3d3d/cFgADwUD1UDxUWDA=="
    private static let grayAlpha =
        "/woIELAobgQICBAAuAJLGJuccYQDOIADOCBKwDkFAQAgRIAIEAEiQOR55J6+oHPvraqqekmSJATU3d3d3d0zM/Oq/u7u7i78" +
        "v3/Pfw+NOedca597kyRJCKiqqqqqqv7//597X3d3dzf8v3/Pfw+NOedca597kyRJCKiqqqqqqv7//597X3d3dzf8v3/Pfw+N" +
        "Oedca597kyRJCKiqqqqqqv7//597X3d3d/cFDgAQAJ7+9/Zx9Ox7AJ42wQ0="
    private static let animation =
        "/woIEEETAIgJCAABAEQASxKlQoUk1mhg+8YHIMd9rAMIAAUARABLEqVChSTWaGD7xgcgx3usAw=="
    private static let lossy =
        "/wpBBgATCAEATAFnEygBAFChMsq4wcu5ni8/dFhM27jO0FbbFpYkioxjk3QChySxCGxcgAwAIMDMIenAALOSRErCboe94EUB" +
        "ixrwA+ACACcKwBuABQAmWsACMABAAA=="
    private static let displayP3 =
        "/woIEBCQyY0IAgEA1AJLGJuccYQDOIADOCBKwDkFAQAgRIAIEAEiQOT5l3v6Hlpn71NVdW+SJAkBdXd3d3f3////W/VmZmZm" +
        "4P/9e/57aMw551r73JskSUJAVVVVVVX1////3Pu6u7u74f/9e/57aMw551r73JskSUJAVVVVVVX1////3Pu6u7u74f/9e/57" +
        "aMw551r73JskSUJAVVVVVVX1////3Pu6u7u7LxAFAIf/s3KccfQ/aYe/w//of4xHZggC"
    private static let opaqueAVIF =
        "AAAAIGZ0eXBhdmlmAAAAAGF2aWZtaWYxbWlhZk1BMUIAAAD5bWV0YQAAAAAAAAAvaGRscgAAAAAAAAAAcGljdAAAAAAAAAAA" +
        "AAAAAFBpY3R1cmVIYW5kbGVyAAAAAA5waXRtAAAAAAABAAAAHmlsb2MAAAAARAAAAQABAAAAAQAAASEAAAAaAAAAKGlpbmYA" +
        "AAAAAAEAAAAaaW5mZQIAAAAAAQAAYXYwMUNvbG9yAAAAAGppcHJwAAAAS2lwY28AAAAUaXNwZQAAAAAAAAAEAAAAAgAAABBw" +
        "aXhpAAAAAAMICAgAAAAMYXYxQ4EADAAAAAATY29scm5jbHgAAgACAAIAAAAAF2lwbWEAAAAAAAAAAQABBAECgwQAAAAibWRh" +
        "dAoFGAQ7YBAyERAAAAAHyCUdZoM3ilAxbfWc"
    static let alphaAVIF =
        "AAAAIGZ0eXBhdmlmAAAAAGF2aWZtaWYxbWlhZk1BMUIAAAGobWV0YQAAAAAAAAAvaGRscgAAAAAAAAAAcGljdAAAAAAAAAAA" +
        "AAAAAFBpY3R1cmVIYW5kbGVyAAAAAA5waXRtAAAAAAABAAAALGlsb2MAAAAARAAAAgABAAAAAQAAAdAAAAAaAAIAAAABAAAB" +
        "6gAAABUAAABCaWluZgAAAAAAAgAAABppbmZlAgAAAAABAABhdjAxQ29sb3IAAAAAGmluZmUCAAAAAAIAAGF2MDFBbHBoYQAA" +
        "AAAaaXJlZgAAAAAAAAAOYXV4bAACAAEAAQAAANdpcHJwAAAAsWlwY28AAAAUaXNwZQAAAAAAAAAEAAAAAgAAABBwaXhpAAAA" +
        "AAMICAgAAAAMYXYxQ4EADAAAAAATY29scm5jbHgAAgACAAIAAAAAFGlzcGUAAAAAAAAABAAAAAIAAAAOcGl4aQAAAAABCAAA" +
        "AAxhdjFDgQAcAAAAADhhdXhDAAAAAHVybjptcGVnOm1wZWdCOmNpY3A6c3lzdGVtczphdXhpbGlhcnk6YWxwaGEAAAAAHmlw" +
        "bWEAAAAAAAAAAgABBAECgwQAAgQFBocIAAAAN21kYXQKBRgEO2AQMhEQAAAAB8glHWaDN4pQMW31nAoFGAQ7aoAyDBAAhtKE" +
        "KBqyCiIc2A=="
}
