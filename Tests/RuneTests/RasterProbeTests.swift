import Foundation
import Testing
@testable import Rune

@Suite("Raster metadata and scaled image limits")
struct RasterProbeTests {
    private func be32(_ value: UInt32) -> [UInt8] { withUnsafeBytes(of: value.bigEndian, Array.init) }
    private func le32(_ value: UInt32) -> [UInt8] { withUnsafeBytes(of: value.littleEndian, Array.init) }
    private func exif(_ value: UInt8, little: Bool = true) -> [UInt8] {
        if little {
            return [73, 73, 42, 0, 8, 0, 0, 0, 1, 0, 18, 1, 3, 0, 1, 0, 0, 0, value, 0, 0, 0]
        }
        return [77, 77, 0, 42, 0, 0, 0, 8, 0, 1, 1, 18, 0, 3, 0, 0, 0, 1, 0, value, 0, 0]
    }
    private func png(_ w: UInt32, _ h: UInt32) -> [UInt8] {
        [137, 80, 78, 71, 13, 10, 26, 10] + chunk("IHDR", be32(w) + be32(h) + [8, 6, 0, 0, 0])
    }
    private func chunk(_ tag: String, _ data: [UInt8] = []) -> [UInt8] {
        be32(UInt32(data.count)) + tag.utf8 + data + [0, 0, 0, 0]
    }
    private func webPChunk(_ name: String, _ payload: [UInt8]) -> [UInt8] {
        Array(name.utf8) + le32(UInt32(payload.count)) + payload + (payload.count.isMultiple(of: 2) ? [] : [0])
    }
    private func webP(_ flags: UInt8, _ rest: [UInt8]) -> [UInt8] {
        let body = webPChunk("VP8X", [flags, 0, 0, 0, 79, 0, 0, 39, 0, 0]) + rest
        return Array("RIFF".utf8) + le32(UInt32(body.count + 4)) + Array("WEBP".utf8) + body
    }
    private func jpeg(_ orientations: [[UInt8]]) -> [UInt8] {
        var bytes: [UInt8] = [255, 216]
        for tiff in orientations {
            let length = UInt16(tiff.count + 8)
            bytes += [255, 225, UInt8(length >> 8), UInt8(truncatingIfNeeded: length)]
            bytes += "Exif\0\0".utf8
            bytes += tiff
        }
        return bytes + [255, 192, 0, 11, 8, 0, 40, 0, 80, 1, 1, 17, 0, 255, 217]
    }

    @Test func pngJpegAndWebPOrientations() throws {
        for little in [true, false] {
            for orientation in UInt8(1)...8 {
                let tiff = exif(orientation, little: little)
                let expected = RasterInfo(encodedSize: [80, 40], uprightSize: orientation > 4 ? [40, 80] : [80, 40])
                let postIDAT = png(80, 40) + chunk("IDAT") + chunk("eXIf", tiff) + chunk("IEND")
                let data = [png(80, 40) + chunk("eXIf", tiff), postIDAT, jpeg([tiff]),
                            webP(8, webPChunk("EXIF", tiff)), webP(8, webPChunk("EXIF", Array("Exif\0\0".utf8) + tiff))]
                for bytes in data {
                    #expect(try probeRaster(bytes) == expected)
                    #expect(try probeRaster(Data(bytes)) == expected)
                }
            }
        }
        #expect(try probeRaster(jpeg([exif(1), exif(6), exif(0)])).uprightSize == [40, 80])
        #expect(try probeRaster(jpeg([exif(6), exif(1)])).uprightSize == [80, 40])
        #expect(try probeRaster(webP(8, [])).uprightSize == nil)
        #expect(try probeRaster(webP(10, webPChunk("EXIF", exif(6)))).uprightSize == nil)
        #expect(try probeRaster(webP(0, [])).uprightSize == [80, 40])
        #expect(try probeRaster(webP(8, Array("EXIF".utf8) + le32(200) + exif(6))).uprightSize == nil)
    }

    @Test func scanBudgetsAreFiniteAndUnknownOrientationDoesNotBreakProbe() throws {
        var maliciousPNG = png(80, 40)
        for _ in 0..<4_096 { maliciousPNG += chunk("tEXt") }
        maliciousPNG += chunk("eXIf", exif(6))
        var maliciousJPEG = jpeg([])
        maliciousJPEG.insert(contentsOf: Array(repeating: [UInt8(255), 1], count: 4_096).joined(), at: 2)
        var tiff: [UInt8] = [73, 73, 42, 0, 8, 0, 0, 0, 1, 1]
        tiff += Array(repeating: 0, count: 257 * 12)
        for bytes in [maliciousPNG, maliciousJPEG, jpeg([tiff])] {
            #expect(try probeRaster(bytes) == RasterInfo(encodedSize: [80, 40]))
        }
        for bad in [[UInt8](), Array("not raster data".utf8), [255, 216], png(0, 1)] {
            #expect(throws: ImageLoadError.self) { try probeRaster(bad) }
        }
    }

    @Test func inheritedCapsAndStreamingOverrides() throws {
        let big = png(12_000, 2_000)
        let veryBig = png(9_000, 8_000)
        let custom = ImageLimits.new().withMaxSide(500).withMaxSourceSide(16_384)
        #expect(throws: ImageLoadError.self) { try probeRaster(big) }
        #expect(try probeRaster(big, limits: custom).encodedSize == [12_000, 2_000])
        #expect(throws: ImageLoadError.self) { try probeRaster(veryBig, limits: custom) }
        let streaming = custom.withMaxSourcePixels(80_000_000)
        #expect(try probeRaster(veryBig, limits: streaming).encodedSize == [9_000, 8_000])
        #expect(throws: ImageLoadError.self) { try probeRaster(png(10_000, 9_000), limits: streaming) }
        #expect(!streaming.sourceFitsAlloc(width: 9_000, height: 8_000))
        #expect(streaming.sourceFitsDimensions(width: 9_000, height: 8_000))
        #expect(!streaming.fits(width: 501, height: 20))
        #expect(throws: ImageLoadError.self) { try probeRaster(veryBig, limits: streaming.withMaxAlloc(100)) }
        let exact = streaming.withMaxSourceAlloc(288_000_000)
        #expect(try probeRaster(veryBig, limits: exact).encodedSize == [9_000, 8_000])
        #expect(throws: ImageLoadError.self) { try probeRaster(veryBig, limits: exact.withMaxSourceAlloc(287_999_999)) }
        #expect(!exact.sourceFitsAlloc(width: 9_000, height: 8_000, bytesPerPixel: .max))
        #expect(try JSONDecoder().decode(ImageLimits.self, from: JSONEncoder().encode(exact)) == exact)
        let legacy = Data(#"{"maxSide":8192,"maxPixels":67108864,"maxAlloc":268435456}"#.utf8)
        #expect(try JSONDecoder().decode(ImageLimits.self, from: legacy) == .new())
        #expect(!ImageLimits.new().withFirstFrameOnly(true).isDefault)
        #expect(ImageLimits.new().withFirstFrameOnly(true).withFirstFrameOnly(false) == .new())
    }

    @Test func webTargetsUseOnlyKnownBrowserOrientation() throws {
        let small = ImageLimits.new().withMaxSide(20)
        #expect(try RasterProbe(png(80, 40)).webResizeTarget(maxPx: 20, limits: small) == [20, 10])
        #expect(try RasterProbe(jpeg([exif(6)])).webResizeTarget(maxPx: 20, limits: small) == [10, 20])
        #expect(try RasterProbe(webP(0, [])).webResizeTarget(maxPx: 20, limits: small) == nil)
        #expect(try RasterProbe(png(20, 10)).webResizeTarget(maxPx: 30, limits: small) == nil)
        #expect(throws: ImageLoadError.self) { try RasterProbe(png(80, 40)).webResizeTarget(maxPx: 30, limits: small) }
    }
}
