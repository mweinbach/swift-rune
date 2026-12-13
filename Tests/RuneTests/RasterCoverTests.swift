import Foundation
import RuneRef
import Testing
@testable import Rune

@Suite("Straight-alpha raster cover")
struct RasterCoverTests {
    @Test func pngStreamsIndependentDeflateBlocksAndPreservesPaethHistory() throws {
        // zlib with a fixed tree (2 rows) and a dynamic tree (258 rows).
        // The larger stream crosses a 64 KiB flush boundary mid-scanline.
        // Both encode a Sub-encoded first row followed by Paeth residuals.
        let streams = [(2, """
            iVBORw0KGgoAAAANSUhEUgAAAEAAAAACCAYAAADo+dq5AAAAFElEQVR4AWMU5b9swDCCAQvDCAcAVQgBLR+gXNgAAAAASUVO
            RK5CYII=
            """), (258, """
            iVBORw0KGgoAAAANSUhEUgAAAEAAAAECCAYAAABOjtENAAABRElEQVR42u3QMREAMAgEsOeue6f6wL+NGkIIiYTUu7+z2Mly
            AgQIECBAgAABAgQIECBAgAABAgQIECBAgAABAgQIECBAgAABAgQIECBAgAABAgQIECBAgAABAgQIECBAgAABAgQIECBAgAAB
            AgQIECBAgAABAgQIECBAgAABAgQIECBAgAABAgQIECBAgAABAgQIECBAgAABAgQIECBAgAABAgQIECBAgAABAgQIECBAgAAB
            AgQIECBAgAABAgQIECBAgAABAgQIECBAgAABAgQIECBAgAABAgQIECBAgAABAgQIECBAgAABAgQIECBAgAABAgQIECBAgAAB
            AgQIECBAgAABAgQIECBAgAABAgQIECBAgAABAgQIECBAgAABAgQIECBAgAABAgQIECBAgAABAgQIECBAgAABAgQIECBAgIBk
            ALP2BS21fcD4AAAAAElFTkSuQmCC
            """)]
        let expected: [UInt8] = (0..<64).flatMap { _ in [21, 15, 211, 48] }
        for (height, encoded) in streams {
            let png = try #require(Data(base64Encoded: encoded, options: .ignoreUnknownCharacters))
            var count = 0
            try PortablePNG.decodeRows(png, width: 64, height: height, maxRowBytes: 256) { row in
                #expect(row.elementsEqual(expected))
                count += 1
            }
            #expect(count == height)
            #expect(throws: PortablePNG.Error.invalidDimensions(width: 64, height: height)) {
                try PortablePNG.decodeRows(png, width: 64, height: height, maxRowBytes: 255) { _ in
                    Issue.record("An oversized row passed the byte limit")
                }
            }
        }
    }

    @Test func croppedScanlinesRespectTheSourceColorChannelBudget() throws {
        // The png 0.18 encoder produced 256 × 32 gray, gray-alpha and RGB
        // panoramas. A contrasting 32-pixel center stripe fills the output.
        let streams: [(UInt64, [UInt8], String)] = [
            (256, [184, 184, 184, 255], """
                iVBORw0KGgoAAAANSUhEUgAAAQAAAAAgCAAAAADYwvk4AAAATklEQVR4nO3QMREAIACAQM6zivFMY2EjuLnAr2zMxV/n
                0Td/DeQagFwDkGsAcg1ArgHINQC5BiDXAOQagFwDkGsAcg1ArgHINQC5BiB3AcyzAWgc+sFEAAAAAElFTkSuQmCC
                """),
            (512, [184, 184, 184, 122], """
                iVBORw0KGgoAAAANSUhEUgAAAQAAAAAgCAQAAABXoG5vAAAAcElEQVR4nO3SQRGAMBAAsRsGK5WEDNQgA5OI4NdNNORc
                a7b2XPPL/c7WjiFNgDgB4gSIEyBOgDgB4gSIEyBOgDgB4gSIEyBOgDgB4gSIEyBOgDgB4gSIEyBOgDgB4gSIEyBOgDgB
                4gSIEyBOgDgB4j7NSAKNpcU8bAAAAABJRU5ErkJggg==
                """),
            (768, [184, 37, 37, 255], """
                iVBORw0KGgoAAAANSUhEUgAAAQAAAAAgCAIAAAByyzGzAAAAdElEQVR4nO3TQRGAQAwAsQ6DlcpDDYYxcbw28ZB7d4dz
                3vnXM5x0DYQJQJoApAlAmgCkCUCaAKQJQJoApAlAmgCkCUCaAKQJQJoApAlAmgCkCUCaAKQJQJoApAlAmgCkCUCaAKQJ
                QJoApAlAmgCkCUCaAKR94F0BsqzalE8AAAAASUVORK5CYII=
                """),
        ]
        for (cap, pixel, encoded) in streams {
            let data = try #require(Data(base64Encoded: encoded, options: .ignoreUnknownCharacters))
            let limits = ImageLimits.new().withMaxSourceAlloc(cap)
            let cover = try rasterRGBACover(data, px: 8, limits: limits)
            #expect(cover == Array(repeating: pixel, count: 64).flatMap { $0 })
            #expect(throws: ImageError.self) {
                try rasterRGBACover(data, px: 8, limits: limits.withMaxSourceAlloc(cap - 1))
            }
        }
    }

    private let red: [UInt8] = [240, 20, 20, 255]
    private let blue: [UInt8] = [20, 40, 240, 255]

    private func png(_ width: Int, _ height: Int, _ pixels: [UInt8],
                     orientation: UInt8? = nil, postIDAT: Bool = false) throws -> Data {
        var data = try PortablePNG.encode(width: width, height: height, rgba: pixels)
        if let orientation {
            let exif: [UInt8] = [73, 73, 42, 0, 8, 0, 0, 0, 1, 0, 18, 1, 3, 0, 1, 0, 0, 0,
                                 orientation, 0, 0, 0, 0, 0, 0, 0]
            var chunk = Data()
            PortablePNG.appendChunk(type: "eXIf", payload: exif, to: &chunk)
            data.insert(contentsOf: chunk, at: postIDAT ? data.count - 12 : 33)
        }
        return data
    }

    @Test func cropPreservesCenteredRowsAndColumns() throws {
        for (width, height) in [(6, 4), (4, 6), (4, 4), (7, 4), (4, 7)] {
            var input = [UInt8](), expected = [UInt8]()
            for y in 0..<height {
                for x in 0..<width {
                    let p: [UInt8] = [UInt8(x), UInt8(y), 150, 4]
                    input += p
                    if x < 4 && y < 4 {
                        expected += [UInt8(x + (width - 4) / 2), UInt8(y + (height - 4) / 2), 150, 4]
                    }
                }
            }
            let encoded = try png(width, height, input)
            #expect(try ImageCache.rasterRgbaCover(encoded, px: 4) == expected)
        }
    }

    @Test func applyOrientationBeforeOddCrop() throws {
        for (width, height) in [(7, 4), (4, 7)] {
            var input = [UInt8]()
            for i in 0..<(width * height) { input += [UInt8(i), 0, 0, 255] }
            for code: UInt8 in 1...8 {
                let upright = try RasterDecodePlan.applyOrientation(
                    width: UInt32(width), height: UInt32(height), rgba: input, orientation: code
                )
                let expected = try RasterCover.finish(width: upright.width, height: upright.height,
                                                      rgba: upright.rgba, gamut: .srgb, px: 4)
                for late in [false, true] {
                    let encoded = try png(width, height, input, orientation: code, postIDAT: late)
                    #expect(try rasterRGBACover(Array(encoded), px: 4) == expected)
                }
            }
        }
    }

    @Test func upsampleAndReductionPreserveStraightColor() throws {
        let exact: [UInt8] = [200, 100, 50, 1, 255, 128, 64, 128, 10, 20, 30, 0, 255, 0, 0, 255]
        #expect(try rasterRGBACover(png(2, 2, exact), px: 2) == exact)
        let row: [UInt8] = [255, 0, 0, 255, 0, 0, 255, 0]
        let encoded = try png(2, 2, row + row)
        let up = try rasterRGBACover(encoded, px: 4)
        for i in stride(from: 0, to: up.count, by: 4) {
            let alpha = up[i + 3]
            #expect(Array(up[i..<(i + 3)]) == [alpha == 0 ? 0 : 255, 0, 0])
        }
        #expect(try rasterRGBACover(encoded, px: 1) == [255, 0, 0, 128])
        let opaque: [UInt8] = [255, 255, 255, 255, 0, 0, 0, 255]
        #expect(try rasterRGBACover(png(2, 2, opaque + opaque), px: 1) == [188, 188, 188, 255])
    }

    @Test func bilinearAlphaRoundsNormalizedHalfByteTies() throws {
        let clear: [UInt8] = [255, 0, 0, 0]
        let red: [UInt8] = [255, 0, 0, 125]
        let encoded = try png(2, 2, (clear + clear) + (red + red))
        let resized = try rasterRGBACover(encoded, px: 5)
        // At y = 1 the weighted alpha is exactly 12.5 bytes. Multiplying the
        // byte first would leave the value just below the half step.
        let alpha: [UInt8] = stride(from: 3, to: resized.count, by: 20).map { resized[$0] }
        #expect(alpha == [0, 13, 63, 113, 125])
        #expect(Array(resized.prefix(4)) == [0, 0, 0, 0])
        #expect(Array(resized[20..<24]) == [255, 0, 0, 13])
    }

    @Test func animatedPNGUsesOnlyFirstFrameAndHonorsOrientationAfterIDAT() throws {
        let green: [UInt8] = [21, 190, 16, 255]
        let yellow: [UInt8] = [235, 230, 100, 255]
        let dim: [UInt8] = [44, 44, 44, 255]
        // The clockwise transform makes the source's final column the
        // surplus bottom row, which should be discarded after orientation.
        let pixels = (red + blue + dim) + (green + yellow + dim)
        var encoded = try png(3, 2, pixels, orientation: 6, postIDAT: true)
        let second = try png(3, 2, Array(repeating: dim, count: 6).flatMap { $0 })
        let shape: [UInt8] = [0, 0, 0, 3, 0, 0, 0, 2] + Array(repeating: 0, count: 8)
        let frame = shape + [0, 1, 0, 10, 0, 0]
        var prefix = Data()
        PortablePNG.appendChunk(type: "acTL", payload: [0, 0, 0, 2, 0, 0, 0, 0], to: &prefix)
        PortablePNG.appendChunk(type: "fcTL", payload: [0, 0, 0, 0] + frame, to: &prefix)
        encoded.insert(contentsOf: prefix, at: 33)
        var suffix = Data()
        PortablePNG.appendChunk(type: "fcTL", payload: [0, 0, 0, 1] + frame, to: &suffix)
        let idat = Array(second.dropFirst(41).dropLast(16))
        PortablePNG.appendChunk(type: "fdAT", payload: [0, 0, 0, 2] + idat, to: &suffix)
        encoded.insert(contentsOf: suffix, at: encoded.count - 12)
        #expect(AnimatedPNG.isAnimated(encoded))
        let expected = (green + red) + (yellow + blue)
        #expect(try rasterRGBACover(encoded, px: 2) == expected)
    }

    @Test func gifStopsAfterTheFirstFrame() throws {
        var gif = Data("GIF89a".utf8)
        gif.append(contentsOf: [1, 0, 1, 0, 0x80, 0, 0, 0, 0, 0, 255, 0, 0])
        for sample: UInt8 in [0x4c, 0x44] {
            gif.append(contentsOf: [0x21, 0xf9, 4, 4, 2, 0, 0, 0])
            gif.append(contentsOf: [0x2c, 0, 0, 0, 0, 1, 0, 1, 0, 0, 2, 2, sample, 1, 0])
        }
        gif.append(0x3b)
        #expect(try rasterRGBACover(gif, px: 1) == [255, 0, 0, 255])
    }

    @Test func sourceAndOutputBudgetsAreIndependent() throws {
        let source = try png(8, 8, Array(repeating: red, count: 64).flatMap { $0 })
        let limits = ImageLimits.new()
        for input in [Data(), Data("not an image".utf8), Data("<svg/>".utf8), Data([31, 139, 8, 0]),
                      Data(KTX2Codec.signature)] {
            #expect(throws: ImageError.self) { try rasterRGBACover(input, px: 4) }
        }
        #expect(throws: ImageError.self) { try rasterRGBACover(source, px: 0) }
        for limit in [limits.withMaxSide(3), limits.withMaxPixels(15), limits.withMaxAlloc(63),
                      limits.withMaxSourceSide(7), limits.withMaxSourcePixels(63), limits.withMaxSourceAlloc(31)] {
            #expect(throws: ImageError.self) { try rasterRGBACover(source, px: 4, limits: limit) }
        }
        let tight = limits.withMaxSide(4).withMaxAlloc(64)
        #expect(throws: ImageError.self) { try rasterRGBACover(source, px: 4, limits: tight) }
        let thumbnail = try rasterRGBACover(source, px: 4, limits: tight.withMaxSourceSide(8))
        #expect(thumbnail == Array(repeating: red, count: 16).flatMap { $0 })
    }

    @Test func largeRowsApplyPostIDATOrientationAndOmitTheOutsideStrips() throws {
        let border = Array(repeating: [UInt8](arrayLiteral: 0, 255, 0, 255), count: 128).flatMap { $0 }
        var source = [UInt8]()
        for band in [red, blue] {
            let row = border + Array(repeating: band, count: 256).flatMap { $0 } + border
            for _ in 0..<128 { source += row }
        }
        let data = try png(512, 256, source, orientation: 6, postIDAT: true)
        let limits = ImageLimits.new().withMaxSide(64).withMaxSourceSide(512).withMaxSourceAlloc(256 * 1024)
        let output = try rasterRGBACover(data, px: 64, limits: limits)
        #expect(output.count == 64 * 64 * 4)
        #expect(output.prefix(4) == blue[...])
        #expect(output.suffix(4) == red[...])
        // Exercise the bounded portable path even on hosts with a native PNG decoder.
        var seen = 0
        try PortablePNG.decodeRows(data, width: 512, height: 256, maxRowBytes: 2048) { row in
            let start = seen * row.count
            #expect(row.elementsEqual(source[start..<(start + row.count)]))
            seen += 1
        }
        #expect(seen == 256)
    }

    @Test func panoramaBeyondOrdinaryTextureLimit() throws {
        let end = Array(repeating: red, count: 4_468).flatMap { $0 }
        let row = end + Array(repeating: blue, count: 64).flatMap { $0 } + end
        let data = try png(9_000, 64, Array(repeating: row, count: 64).flatMap { $0 })
        #expect(throws: ImageError.self) { try rasterRGBACover(data, px: 32) }
        let out = try rasterRGBACover(data, px: 32, limits: .new().withMaxSourceSide(10_000))
        #expect(out == Array(repeating: blue, count: 32 * 32).flatMap { $0 })
    }

    #if os(Linux) || canImport(ImageIO)
    @Test func jpegDCTScaleCoversTheShortSide() throws {
        // libjpeg 256×128 quality 94. The central square has red above blue
        // with green side strips and orientation 6 (clockwise).
        let encoded = """
        /9j/4AAQSkZJRgABAQAAAQABAAD/4QAiRXhpZgAASUkqAAgAAAABABIBAwABAAAABgAAAAAAAAD/
        2wBDAAIBAQIBAQICAgICAgICAwUDAwMDAwYEBAMFBwYHBwcGBwcICQsJCAgKCAcHCg0KCgsMDAwM
        BwkODw0MDgsMDAz/2wBDAQICAgMDAwYDAwYMCAcIDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwM
        DAwMDAwMDAwMDAwMDAwMDAwMDAwMDAz/wAARCACAAQADASIAAhEBAxEB/8QAFgABAQEAAAAAAAAA
        AAAAAAAAAAkH/8QAFBABAAAAAAAAAAAAAAAAAAAAAP/EABcBAQEBAQAAAAAAAAAAAAAAAAAKCQj/
        xAAUEQEAAAAAAAAAAAAAAAAAAAAA/9oADAMBAAIRAxEAPwDWAGV7FMAAAAABP8B14tkAAAAAAAAA
        AAAAAUAAchomwAAAAAAAAAAAAAE/wHXi2QAAAAAAAAAAAAABQAByGibAAAAAAAAAAAAAAT/AdeLZ
        AAAAAAAAAAAAAAFAAHIaJsAAAAAAAAAAAAABP8B14tkAAAAAAAAAAAAAAUAAchomwAAAAAAAAAAA
        AAEWwFhDWQAAAAAAAAAAAAABaQBHuybAAAAAAAAAAAAAARbAWENZAAAAAAAAAAAAAAFpAEe7JsAA
        AAAAAAAAAAABFsBYQ1kAAAAAAAAAAAAAAWkAR7smwAAAAAAAAAAAAAEWwFhDWQAAAAAAAAAAAAAB
        aQBHuybAAAAAAf/Z
        """
        let data = try #require(Data(base64Encoded: encoded, options: .ignoreUnknownCharacters))
        let limits = ImageLimits.new().withMaxSide(16).withMaxSourceSide(256).withMaxSourceAlloc(2048)
        let result = try rasterRGBACover(data, px: 16, limits: limits)
        #expect(result.count == 16 * 16 * 4)
        #expect(result[4 * 3 + 2] > 200 && result[4 * 3] < 60)
        #expect(result[4 * 12] > 200 && result[4 * 12 + 2] < 60)
        #expect(throws: ImageError.self) {
            try rasterRGBACover(data, px: 16, limits: limits.withMaxSourceAlloc(2047))
        }
    }
    #endif
}
