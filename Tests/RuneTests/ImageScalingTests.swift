import Foundation
import RuneRef
import Testing
@testable import Rune

@Suite("Scaled raster decoding and color profiles")
struct ImageScalingTests {
    private func metadata(_ bytes: Data, type: String, payload: [UInt8]) -> Data {
        var out = Data(bytes.prefix(33))
        PortablePNG.appendChunk(type: type, payload: payload, to: &out)
        out.append(contentsOf: bytes.dropFirst(33))
        return out
    }

    private func bands(_ width: Int, _ height: Int) throws -> Data {
        let rowSize = width * 4
        let top = Array(repeating: [240, 20, 20, 255] as [UInt8], count: width).flatMap { $0 }
        let bottom = Array(repeating: [20, 40, 240, 255] as [UInt8], count: width).flatMap { $0 }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(rowSize * height)
        for y in 0..<height { bytes.append(contentsOf: y < height / 2 ? top : bottom) }
        return try PortablePNG.encode(width: width, height: height, rgba: bytes)
    }

    @Test func areaFilterLinearColorAndPremultipliedCoverage() throws {
        let opaque: [UInt8] = [0, 0, 0, 255, 255, 255]
        let alpha: [UInt8] = [255, 0, 0, 255, 0, 255, 0, 0]
        for (row, output) in [(opaque, [188, 188, 188, 255] as [UInt8]), (alpha, [255, 0, 0, 128])] {
            let filter = try ImageRowDownsampler(width: 2, height: 1, targetWidth: 1, targetHeight: 1, opaque: row.count == 6)
            #expect(throws: ImageLoadError.self) { try filter.finish() }
            try row.withUnsafeBufferPointer { try filter.push($0) }
            #expect(try filter.finish() == output)
            #expect(throws: ImageLoadError.self) {
                try row.withUnsafeBufferPointer { try filter.push($0) }
            }
        }
        #expect(throws: ImageLoadError.self) {
            try ImageRowDownsampler(width: 0, height: 1, targetWidth: 1, targetHeight: 1, opaque: true)
        }
    }

    @Test func sourceOverridesNeverRelaxTheOutputOrUnscaledDecode() throws {
        let bytes = try bands(64, 32)
        let limits = ImageLimits.new().withMaxSide(8).withMaxSourceSide(128)
        #expect(throws: ImageError.self) { try DecodedImage.decode(data: bytes, limits: limits) }
        #expect(throws: ImageError.self) { try DecodedImage.decode(data: bytes, maxDimension: 9, limits: limits) }
        let image = try DecodedImage.decode(data: bytes, maxDimension: 8, limits: limits)
        #expect(image.width == 8 && image.height == 4)
    }

    @Test func orientationCoversAllMirrors() throws {
        let rgba = [UInt8(1), 2, 3, 4, 5, 6].flatMap { [$0, 0, 0, 255] as [UInt8] }
        let cases: [[UInt8]] = [
            [1, 2, 3, 4, 5, 6], [3, 2, 1, 6, 5, 4], [6, 5, 4, 3, 2, 1], [4, 5, 6, 1, 2, 3],
            [1, 4, 2, 5, 3, 6], [4, 1, 5, 2, 6, 3], [6, 3, 5, 2, 4, 1], [3, 6, 2, 5, 1, 4]
        ]
        for (i, expected) in cases.enumerated() {
            let upright = try RasterDecodePlan.applyOrientation(width: 3, height: 2, rgba: rgba, orientation: UInt8(i + 1))
            #expect(upright.width == (i >= 4 ? 2 : 3))
            #expect(upright.height == (i >= 4 ? 3 : 2))
            #expect(stride(from: 0, to: 24, by: 4).map { upright.rgba[$0] } == expected)
        }
    }

    @Test func pngCICPTaggingAndConversion() throws {
        let original: [UInt8] = [200, 120, 60, 255]
        let base = try PortablePNG.encode(width: 2, height: 1, rgba: original + original)
        let tagged = metadata(base, type: "cICP", payload: [12, 13, 0, 1])
        #expect(ImageICCTransform.pngCICPGamut(Array(tagged)) == .displayP3)
        #expect(try rasterRGBACover(tagged, px: 1) == [213, 115, 42, 255])
        #expect(ImageICCTransform.cicpGamut(primaries: 1, transfer: 13, matrix: 0, fullRange: true) == .srgb)
        #expect(ImageICCTransform.cicpGamut(primaries: 12, transfer: 16, matrix: 0, fullRange: true) == nil)
        #expect(ImageICCTransform.cicpGamut(primaries: 12, transfer: 13, matrix: 0, fullRange: false) == nil)
        #expect(ImageICCTransform.cicpGamut(primaries: 12, transfer: 13, matrix: 1, fullRange: true) == nil)
        for limit in [1, 2] {
            let decoded = try DecodedImage.decode(data: tagged, maxDimension: limit)
            #expect(decoded.gamut == .displayP3)
            #expect(decoded.frames.first?.rgba.prefix(4) == Data(original))
            let pixels = Pixels()
            pixels.setDecoded(decoded)
            #expect(pixels.gamut == .displayP3)
            #expect(pixels.toRGBA()?.rgba.prefix(4) == [213, 115, 42, 255])
        }
    }

    #if os(Linux) && canImport(CRuneDesktopImages)
    @Test func streamedPanoramaAndRowBudget() throws {
        let png = try bands(9_000, 20)
        let cache = ImageCache()
        let raised = ImageLimits.new().withMaxSourceSide(16_384).withMaxSourceAlloc(36_000)
        #expect(throws: ImageLoadError.self) { try cache.loadScaled(png, sizePt: 900, scale: 1).wait().get() }
        #expect(throws: ImageLoadError.self) { try cache.loadWithLimits(png, limits: raised).wait().get() }
        let raster = cache.loadScaledWithLimits(png, sizePt: 900, scale: 1, limits: raised)
        let (w, h) = try raster.wait().get()
        #expect(w == 900 && h == 2)
        let pixels = try #require(raster.toRGBA()?.rgba)
        #expect(pixels.prefix(4) == [240, 20, 20, 255])
        #expect(pixels.suffix(4) == [20, 40, 240, 255])
        #expect(throws: ImageError.self) {
            try DecodedImage.decode(data: png, maxDimension: 900, limits: raised.withMaxSourceAlloc(35_999))
        }
    }

    @Test func decoderCancelsBetweenRowsAndRotatesAfterFiltering() throws {
        let base = try bands(128, 64)
        let exif: [UInt8] = [73, 73, 42, 0, 8, 0, 0, 0, 1, 0, 18, 1, 3, 0, 1, 0, 0, 0, 6, 0, 0, 0, 0, 0, 0, 0]
        let rotated = metadata(base, type: "eXIf", payload: exif)
        let image = try DecodedImage.decode(data: rotated, maxDimension: 32)
        #expect(image.width == 16 && image.height == 32)
        #expect(image.frames.first?.rgba.prefix(4) == Data([20, 40, 240, 255]))
        var calls = 0
        let result = ImageCache.decodeEncoded(base, maxPx: 32) {
            calls += 1
            return calls < 3
        }
        #expect(result == nil)
        #expect(calls >= 3)
    }
    #endif

    #if !os(WASI)
    @Test func scaledFileIsolationReloadAndSVGIntrinsicSize() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("sample.png")
        try bands(64, 32).write(to: url)
        let cache = ImageCache()
        let full = cache.file(url, sizePt: 8, scale: 1)
        let scaled = cache.fileScaled(url, sizePt: 8, scale: 1)
        let strict = cache.fileScaledWithLimits(url, sizePt: 8, scale: 1, limits: .new().withMaxSourceSide(40))
        #expect(cache.fileScaledWithLimits(url, sizePt: 8, scale: 1, limits: .new()) === scaled)
        #expect(full !== scaled && scaled !== strict)
        #expect(try full.wait().get().0 == 64)
        #expect(try scaled.wait().get().0 == 8)
        #expect(throws: ImageLoadError.self) { try strict.wait().get() }
        try bands(32, 64).write(to: url)
        #expect(try cache.reloadFile(url).get() == 2)
        #expect(full.size?.width == 32)
        #expect(scaled.size?.width == 4)
        #expect(strict.error != nil)
        let svg = dir.appendingPathComponent("sample.svg")
        try Data(#"<svg width="100" height="20"><rect width="100" height="20"/></svg>"#.utf8).write(to: svg)
        let icon = cache.fileScaled(svg, sizePt: 15, scale: 2)
        let (w, h) = try icon.wait().get()
        #expect(w == 30 && h == 6)
        #expect(icon.intrinsicSize?.width == 100 && icon.intrinsicSize?.height == 20)
    }
    #endif
}

extension ImageScalingTests {
    private func profile(_ coordinates: [[Double]]) -> Data {
        func be(_ value: UInt32) -> [UInt8] { withUnsafeBytes(of: value.bigEndian, Array.init) }
        var profile = [UInt8](repeating: 0, count: 132 + 12 * 6)
        profile.replaceSubrange(16..<20, with: "RGB ".utf8)
        profile.replaceSubrange(20..<24, with: "XYZ ".utf8)
        profile.replaceSubrange(36..<40, with: "acsp".utf8)
        profile.replaceSubrange(128..<132, with: be(6))
        var curve = Array("curv".utf8) + be(0) + be(256)
        for value in UInt8.min...UInt8.max {
            let linear = UInt16((LinearMipGenerator.srgbToLinear(value) * 65_535).rounded())
            curve.append(UInt8(linear >> 8))
            curve.append(UInt8(truncatingIfNeeded: linear))
        }
        for (i, tag) in ["rXYZ", "gXYZ", "bXYZ", "rTRC", "gTRC", "bTRC"].enumerated() {
            let start = 132 + 12 * i
            var payload = curve
            if i < 3 {
                payload = Array("XYZ ".utf8) + be(0)
                for v in coordinates[i] {
                    payload += be(UInt32(bitPattern: Int32((v * 65_536).rounded())))
                }
            }
            let entry = Array(tag.utf8) + be(UInt32(profile.count)) + be(UInt32(payload.count))
            profile.replaceSubrange(start..<(start + 12), with: entry)
            profile.append(contentsOf: payload)
        }
        profile.replaceSubrange(0..<4, with: be(UInt32(profile.count)))
        return Data(profile)
    }

    @Test func animationThumbnailConvertsColorBeforeAveraging() throws {
        let p3 = profile([
            [0.515102, 0.241182, -0.001049], [0.291965, 0.692236, 0.041881], [0.157153, 0.066582, 0.784378],
        ])
        let transform = try #require(ImageICCTransform.toSRGB(p3))
        let pixels: [UInt8] = [255, 0, 0, 255, 0, 0, 255, 255]
        let frame = AnimatedImageFrame(width: 2, height: 1, rgba: Data(pixels), durationSeconds: 0.12)
        let result = try ImageThumbnail.finish(frame, maxPx: 1, transform: transform)
        #expect(Array(result.rgba) == [188, 0, 188, 255])
        #expect(result.width == 1 && result.height == 1 && result.durationSeconds == 0.12)
        var wrongOrder: [UInt8] = [188, 0, 188, 255]
        transform.applyRGBA(&wrongOrder)
        #expect(wrongOrder != Array(result.rgba))
        #expect(Array(frame.rgba) == pixels)
    }

    @Test func displayP3ClassificationUsesTheProfileAndCICPTakesPriority() throws {
        let p3 = profile([[0.515102, 0.241182, -0.001049], [0.291965, 0.692236, 0.041881], [0.157153, 0.066582, 0.784378]])
        let srgb = profile([[0.436075, 0.222504, 0.013932], [0.385065, 0.716879, 0.097104], [0.143080, 0.060617, 0.714173]])
        let action = ImageICCTransform.classify(icc: p3)
        #expect(action.gamut == .displayP3 && action.transform == nil)
        #expect(ImageICCTransform.classify(icc: srgb).gamut == .srgb)
        #expect(ImageICCTransform.classify(icc: p3, cicp: .srgb).gamut == .srgb)
        var rgba: [UInt8] = [200, 120, 60, 255]
        #expect(ImageICCTransform.applyRGBA(icc: p3, rgba: &rgba) == .displayP3)
        #expect(rgba == [200, 120, 60, 255])
        ImageICCTransform.convertRGBAToSRGB(icc: p3, rgba: &rgba)
        #expect(rgba != [200, 120, 60, 255])

        // One stored DEFLATE block containing a small matrix-profile fixture.
        var chunk = Array("Display P3\0\0".utf8) + [0x78, 1, 1]
        withUnsafeBytes(of: UInt16(p3.count).littleEndian) { chunk.append(contentsOf: $0) }
        withUnsafeBytes(of: (~UInt16(p3.count)).littleEndian) { chunk.append(contentsOf: $0) }
        chunk += p3
        var a: UInt32 = 1, b: UInt32 = 0
        for byte in p3 {
            a = (a + UInt32(byte)) % 65_521
            b = (b + a) % 65_521
        }
        withUnsafeBytes(of: ((b << 16) | a).bigEndian) { chunk.append(contentsOf: $0) }
        let base = try PortablePNG.encode(width: 1, height: 1, rgba: [200, 120, 60, 255])
        let tagged = metadata(base, type: "iCCP", payload: chunk)
        #expect(ImageICCTransform.extractEmbeddedProfile(from: tagged) == p3)
        let image = try DecodedImage.decode(data: tagged)
        #expect(image.gamut == .displayP3)
        #expect(image.frames.first?.rgba == Data([200, 120, 60, 255]))
    }
}
