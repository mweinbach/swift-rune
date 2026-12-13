import Foundation
import Testing
@testable import Rune

@Suite("OpenEXR image bounds, float conversion and optional decoder")
struct OpenEXRTests {
    typealias Box = (Int32, Int32, Int32, Int32)

    private func le<T: FixedWidthInteger>(_ value: T) -> [UInt8] {
        withUnsafeBytes(of: value.littleEndian) { Array($0) }
    }

    private func attr(_ name: String, _ type: String, _ value: [UInt8]) -> [UInt8] {
        var bytes = Array(name.utf8) + [0]
        bytes += type.utf8
        bytes += [0]
        bytes += le(Int32(value.count))
        bytes += value
        return bytes
    }

    private func box(_ bounds: Box) -> [UInt8] {
        le(bounds.0) + le(bounds.1) + le(bounds.2) + le(bounds.3)
    }

    private func part(
        _ display: Box, data: Box? = nil, channels: String = "ABGR", pixelType: Int32 = 1,
        sampling: Int32 = 1, method: UInt8 = 0
    ) -> [UInt8] {
        var list = [UInt8]()
        for code in channels.utf8 {
            list += [code, 0]
            list += le(pixelType)
            list += le(UInt32(0))
            list += le(sampling)
            list += le(Int32(1))
        }
        var result = attr("channels", "chlist", list + [0])
        result += attr("compression", "compression", [method])
        result += attr("displayWindow", "box2i", box(display))
        result += attr("dataWindow", "box2i", box(data ?? display))
        result += attr("lineOrder", "lineOrder", [0])
        result += attr("pixelAspectRatio", "float", le(Float(1).bitPattern))
        result += attr("screenWindowCenter", "v2f", [UInt8](repeating: 0, count: 8))
        result += attr("screenWindowWidth", "float", le(Float(1).bitPattern))
        return result + [0]
    }

    private func magic(_ flags: UInt32 = 2) -> [UInt8] { OpenEXR.signature + le(flags) }

    @Test func budgetChecksBothWindowsAndIgnoredMultipartLayers() throws {
        let main: Box = (-20, -10, 299, 169)
        let rgba = magic() + part(main)
        #expect(try probeRaster(rgba) == RasterInfo(encodedSize: [320, 180], uprightSize: [320, 180]))
        #expect(try probeRasterWithFormat(rgba).format == .exr)
        let rgb = magic() + part(main, channels: "BGR")
        let rgbOnly = ImageLimits(maxAlloc: 320 * 180 * 12)
        #expect(try probeRaster(rgb, limits: rgbOnly).encodedSize == SIMD2(320, 180))
        #expect(throws: ImageLoadError.self) { try probeRaster(rgba, limits: rgbOnly) }
        #expect(throws: ImageLoadError.self) { try probeRaster(rgba, limits: .init(maxSide: 319)) }
        let huge: Box = (0, 0, 8192, 1)
        for pair in [(main, huge), (huge, main)] {
            let bytes = magic() + part(pair.0, data: pair.1)
            #expect(throws: ImageLoadError.self) { try probeRaster(bytes) }
        }
        let multi = magic(0x1002) + part((0, 0, 31, 31), channels: "Z") + part(main)
        #expect(try probeRaster(multi + [0]).encodedSize == SIMD2(320, 180))
        #expect(throws: ImageLoadError.self) { try probeRaster(multi + part(huge, channels: "Z") + [0]) }
        do {
            try ImageHeaderValidator.check(rgba)
            Issue.record("EXR must not reach Chrome's decoder")
        } catch let error as ImageLoadError {
            #expect(error.message.contains("Chrome"))
        }
    }

    @Test func truncatedHostileAndConflictingHeaders() throws {
        let box: Box = (0, 0, 31, 31)
        let header = part(box)
        let valid = magic() + header
        for i in [4, 8, 20, valid.count / 2, valid.count - 1] {
            let prefix = Array(valid.prefix(i))
            #expect(throws: ImageLoadError.self) { try probeRaster(prefix) }
        }
        let invalidParts = [
            part((0, 0, -1, 31)), part((.min, 0, .max, 31)), part(box, pixelType: 3),
            part(box, channels: ""), part(box, sampling: 0), part(box, sampling: -1),
            part(box, channels: String(repeating: "R", count: 257)),
            attr("dataWindow", "box2i", [1, 2]) + header,
            attr("displayWindow", "box2i", [UInt8](repeating: 0, count: 17)) + header,
            attr("channels", "chlist", [65, 0, 1, 2, 0]) + header,
            attr(String(repeating: "X", count: 32), "string", [0]) + header,
            Array("large\0string\0".utf8) + le(Int32.max) + header,
            Array("invalid\0string\0".utf8) + le(Int32(-1)) + header
        ]
        for malformed in invalidParts {
            #expect(throws: ImageLoadError.self) { try probeRaster(magic() + malformed) }
        }
        for flags: UInt32 in [1, 3, 0x0102, 0x2002, 0x1202, 0x0a02, 0x8000_0002] {
            #expect(throws: ImageLoadError.self) { try probeRaster(magic(flags) + header) }
        }
        let long = magic(0x402) + attr(String(repeating: "X", count: 255), "string", [0]) + header
        #expect(try probeRaster(long).encodedSize == SIMD2(32, 32))
        let many = (0..<1024).flatMap { _ in attr("x", "string", [0]) }
        #expect(throws: ImageLoadError.self) { try probeRaster(magic() + many + header) }
        let layers = (0..<64).flatMap { _ in header }
        #expect(throws: ImageLoadError.self) { try probeRaster(magic(0x1002) + layers + [0]) }
    }

    private func file(header: [UInt8], rows: [[UInt8]], firstY: Int32 = 0) -> Data {
        var result = header
        var offset = header.count + 8 * rows.count
        for row in rows {
            result += le(UInt64(offset))
            offset += row.count + 8
        }
        for (i, row) in rows.enumerated() {
            result += le(firstY + Int32(i))
            result += le(Int32(row.count))
            result += row
        }
        return Data(result)
    }

    private var halfImage: Data {
        var row = [UInt8]()
        for sample: UInt16 in [0x3c00, 0, 0x3c00, 0x3800] {
            for _ in 0..<16 { row += le(sample) }
        }
        return file(header: magic() + part((0, 0, 15, 7)), rows: [[UInt8]](repeating: row, count: 8))
    }

    #if !ExrImages || os(WASI)
    @Test func missingTraitStillAllowsInspection() throws {
        #expect(try probeRaster(halfImage).encodedSize == SIMD2(16, 8))
        #expect(throws: ImageError("OpenEXR images need Rune's ExrImages trait")) {
            try DecodedImage.decode(data: halfImage)
        }
    }
    #else
    @Test func finiteNonfiniteAndAlphaConversionAndCrop() throws {
        let raw: [[Float]] = [[1, 0.5, 1.5, .nan], [0, 0.5, 1, -.infinity],
                              [0, 0.5, -0.5, .infinity], [0, 0.5, 2.5, .nan]]
        let expected: [UInt8] = [0, 0, 0, 255, 188, 188, 188, 128, 255, 0, 255, 255, 0, 0, 0, 0]
        let region: Box = (-2, -1, 1, -1)
        for alpha in [true, false] {
            let header = magic() + part(region, channels: alpha ? "ABGR" : "BGR", pixelType: 2)
            let row = raw.dropFirst(alpha ? 0 : 1).flatMap { $0 }.flatMap { le($0.bitPattern) }
            let data = file(header: header, rows: [row], firstY: -1)
            let cached = ImageCache().load(data)
            _ = try cached.wait().get()
            let value = try #require(cached.toRGBA())
            var want = expected
            if !alpha { for i in stride(from: 3, to: 16, by: 4) { want[i] = 255 } }
            let original = try DecodedImage.decode(data: data).frames[0].rgba
            #expect(Array(original) == want)
            // Cached readback round-trips through the linear-premultiplied
            // 8-bit top mip. Alpha 128 quantizes this half-gray sample by one.
            if alpha { want.replaceSubrange(4...6, with: [189, 189, 189]) }
            #expect(value.rgba == want)
        }
        let cropped = magic() + part((-1, -1, 2, -1), data: region, pixelType: 2)
        let data = file(header: cropped, rows: [raw.flatMap { $0 }.flatMap { le($0.bitPattern) }], firstY: -1)
        let image = try DecodedImage.decode(data: data)
        #expect(Array(image.frames[0].rgba) == Array(expected.dropFirst(4)) + [0, 0, 0, 0])
    }

    @Test func scaledFileHonorsFloatingPointSourceBudget() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".exr")
        try halfImage.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let cache = ImageCache()
        let full = cache.file(file, sizePt: 16, scale: 1)
        _ = try full.wait().get()
        let expected: [UInt8] = [188, 255, 0, 255]
        #expect(Array(try #require(full.toRGBA()).rgba.prefix(4)) == expected)
        func thumb(_ limits: ImageLimits) -> CachedImage {
            cache.fileScaledWithLimits(file, sizePt: 8, scale: 1, limits: limits)
        }
        let scaled = thumb(.init(maxAlloc: 16 * 8 * 16))
        let dimensions = try scaled.wait().get()
        #expect(dimensions.0 == 8 && dimensions.1 == 4)
        #expect(Array(try #require(scaled.toRGBA()).rgba.prefix(4)) == expected)
        #expect(throws: ImageLoadError.self) { try thumb(.init(maxAlloc: 1024)).wait().get() }
        var raised = ImageLimits(maxAlloc: 8 * 4 * 4)
        raised.maxSourceAlloc = 16 * 8 * 16
        #expect(try thumb(raised).wait().get().0 == 8)
    }

    @Test func corruptChunksAndCancellationReportErrors() throws {
        let data = halfImage
        for end in [4, 8, 24, data.count / 2, data.count - 4] {
            #expect(throws: ImageError.self) { try DecodedImage.decode(data: data.prefix(end)) }
        }
        var damaged = data
        let info = try OpenEXR.header(Array(data), limits: .new())
        damaged.replaceSubrange(info.tableOffset..<(info.tableOffset + 8), with: le(UInt64.max))
        #expect(throws: ImageError.self) { try DecodedImage.decode(data: damaged) }
        #expect(throws: ImageError("image decode cancelled")) {
            try OpenEXR.decode(data, id: "cancel", maxPx: nil, limits: .new(), alive: { false })
        }
    }

    @Test func independentScanlineCompressionVectors() throws {
        // Packed sections generated by OpenEXR 3.2.12 for 16×8 RGBA half pixels.
        // Methods 1 and 2 store one row per section. Method 6 repeats each
        // channel's first 4×4 block eight times.
        let samples: [(UInt8, String)] = [
            (1, """
            /wA+gP+6DoD/eg6A/4gOgP98DoA=
            """),
            (2, """
            eF5jaKAM7ELjV6HxO9D4NWh8AO+BP7k=
            """),
            (3, """
            eF5jaBgFIxnsQuNXofE70Pg1aPwmNP6oflQw2PUDALDx/8g=
            """),
            (4, """
            gAaABwEAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
            AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
            AQAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAEA
            AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAABJwAA
            AAAAAAAFAAAABQAAAGoAAAAAAAAABEDDDEBf1F2D+EXZ/3F2P8xdgA==
            """),
            (5, """
            eF6zYsAPTLCIIQMbLGLIwAKLGDKwwiKGDEbtxw9G7ccPRu3HDwCU0gcR
            """),
            (6, """
            ugACCCCCCCCCCCCCCCC0AAIIIIIIIIIIIIIIILwAAggggggggggggggguAACCCCCCCCCCCCCCCA=
            """),
            (7, """
            ugD8ugD8ugD8ugD8ugD8ugD8ugD8ugD8tAD8tAD8tAD8tAD8tAD8tAD8tAD8tAD8vAD8vAD8vAD8vAD8vAD8vAD8
            vAD8vAD8uAD8uAD8uAD8uAD8uAD8uAD8uAD8uAD8
            """),
            (8, """
            AgAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAFwAAAAAAAAAXAAAAAAAAAA8AAAAAAAAABAAAAAAAAAAAAQAAAAAAAAYA
            AAAAAAAABgAAAAAAAAAAAAAAAAAAABIAUgAUAUcAJAFCADQBQQAIAQD/AAAB/wAAAgAAAAYAAAAAAAAABBAAeF4B
            DADz/0WAuIBIgIKA94B9gCaaBjx42gEEAPv/fwB/OgM4ATk=
            """),
            (9, """
            AgAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAFwAAAAAAAAAXAAAAAAAAAA8AAAAAAAAABAAAAAAAAAAAAQAAAAAAAAYA
            AAAAAAAABgAAAAAAAAAAAAAAAAAAABIAUgAUAUcAJAFCADQBQQAIAQD/AAAB/wAAAgAAAAYAAAAAAAAABBAAeF4B
            DADz/0WAuIBIgIKA94B9gCaaBjx42gEEAPv/fwB/OgM4ATk=
            """),
        ]
        for (method, base64) in samples {
            let encoded = try #require(Data(base64Encoded: base64, options: .ignoreUnknownCharacters))
            var section = Array(encoded)
            if method == 6 {
                section = stride(from: 0, to: encoded.count, by: 14).flatMap { start in
                    (0..<8).flatMap { _ in Array(encoded[start..<(start + 14)]) }
                }
            }
            let height = method <= 2 ? 1 : 8
            let header = magic() + part((0, 0, 15, Int32(height - 1)), method: method)
            let frame = try DecodedImage.decode(data: file(header: header, rows: [section])).frames[0]
            let expected: [UInt8] = (0..<(16 * height)).flatMap { _ in [188, 255, 137, 191] }
            #expect(Array(frame.rgba) == expected, "compression \(method)")
            let short = Array(section.prefix(section.count / 2))
            #expect(throws: ImageError.self) { try DecodedImage.decode(data: file(header: header, rows: [short])) }
        }
    }
    #endif
}
