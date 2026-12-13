#if os(Linux) && canImport(CRuneMedia)
import CRuneMedia
import Foundation
import Testing
@testable import Rune

@Suite("GStreamer raw frame negotiation")
struct LinuxVideoCapsTests {
    @Test func formatAndColorimetry() {
        #expect(LinuxVideoCaps.Format(rawValue: "I420") == nil)
        #expect(LinuxVideoCaps.Format(rawValue: "NV12") == .nv12)
        let bt2020 = SurfaceColorInfo(matrix: .bt2020, transfer: .bt709, gamut: .bt2020)
        let pq = SurfaceColorInfo(matrix: .bt2020, transfer: .pq, gamut: .bt2020)
        let hlg = SurfaceColorInfo(matrix: .bt2020, transfer: .hlg, gamut: .bt2020)
        let p3 = SurfaceColorInfo(matrix: .bt709, transfer: .srgb, gamut: .displayP3)
        let values: [(String?, LinuxVideoCaps.Format, Bool, SurfaceColorInfo)] = [
            ("bt601", .nv12, false, .bt601), ("bt709", .nv12, false, .bt709),
            ("smpte240m", .nv12, false, .bt709), ("bt2020", .nv12, false, bt2020),
            ("sRGB", .bgra, true, .srgb), ("bt2100-pq", .nv12, false, pq),
            ("2:6:14:7", .nv12, false, pq), ("2:6:16:7", .nv12, false, hlg),
            ("1:3:6:12", .bgra, true, p3), (" 01:4:5:1 ", .nv12, true, .bt601),
            (nil, .nv12, false, .bt709), ("unrecognized", .rgba, true, .srgb),
            ("2:6:14:7:", .bgra, true, .srgb)
        ]
        for (raw, format, full, color) in values {
            let value = LinuxVideoCaps.colorimetry(raw, format: format)
            #expect(value.full == full)
            #expect(value.color == color)
        }
    }

    private func frame(
        _ format: String, width: UInt32, height: UInt32, data: [UInt8],
        start: Int = 0, stride: Int32, uvStart: Int = 0, uvStride: Int32 = 0,
        mirrored: Bool = false, color: String = ""
    ) throws -> ByteFrame {
        try data.withUnsafeBufferPointer { bytes in
            try format.withCString { name in
                try color.withCString { metadata in
                    let luma = RuneGstPlane(base: bytes.baseAddress, length: bytes.count, offset: start, stride: stride)
                    let uv = RuneGstPlane(base: bytes.baseAddress, length: bytes.count, offset: uvStart, stride: uvStride)
                    let picture = RuneGstPicture(width: width, height: height, format: name, colorimetry: metadata,
                                                 mirrored: mirrored ? 1 : 0, primary: luma, chroma: uv)
                    return try LinuxVideoCaps.unpack(picture)
                }
            }
        }
    }

    @Test func packedRowsSkipPaddingAndHonorNegativeStrides() throws {
        let data: [UInt8] = [1, 2, 3, 4, 9, 8, 7, 6, 50, 50, 12, 13, 14, 15, 16, 17, 18, 19]
        let bgra = try frame("BGRA", width: 2, height: 2, data: data, stride: 10)
        #expect(bgra.planes == [Data(data.prefix(8) + data.suffix(8))])
        #expect(bgra.color == .srgb)
        let rgba = try frame("RGBA", width: 2, height: 2, data: data, start: 10, stride: -10, mirrored: true)
        #expect(rgba.format == .bgra)
        #expect(rgba.planes == [Data([18, 17, 16, 19, 14, 13, 12, 15, 7, 8, 9, 6, 3, 2, 1, 4])])
    }

    @Test func planesRemainSeparateAndMirroringPreservesChromaOrder() throws {
        let data: [UInt8] = [1, 2, 3, 4, 99, 5, 6, 7, 8, 99, 9, 10, 11, 12]
        let video = try frame("NV12", width: 4, height: 2, data: data, stride: 5, uvStart: 10, uvStride: 4)
        #expect(video.format == .nv12Video)
        #expect(video.color == .bt709)
        #expect(video.planes == [Data(1...8), Data(9...12)])
        let full = try frame("NV12", width: 4, height: 2, data: data, stride: 5, uvStart: 10, uvStride: 4,
                             mirrored: true, color: "1:4:5:1")
        #expect(full.format == .nv12Full)
        #expect(full.color == .bt601)
        #expect(full.planes == [Data([4, 3, 2, 1, 8, 7, 6, 5]), Data([11, 12, 9, 10])])
    }

    @Test func oddNV12PreservesDimensionsTransferAndGamut() throws {
        let odd = try frame("NV12", width: 3, height: 1, data: [16, 235, 16, 0, 128, 128, 128, 128],
                            stride: 4, uvStart: 4, uvStride: 4, color: "2:6:16:7")
        #expect(odd.width == 3 && odd.height == 1)
        #expect(odd.format == .bgra)
        #expect(odd.color == SurfaceColorInfo(matrix: .bt709, transfer: .hlg, gamut: .bt2020))
        #expect(odd.planes == [Data([0, 0, 0, 255, 255, 255, 255, 255, 0, 0, 0, 255])])
    }

    @Test func rejectInvalidGeometryAndTruncatedLastRowBeforeReading() {
        let data: [UInt8] = Array(0...15)
        for (width, height, offset, stride): (UInt32, UInt32, Int, Int32) in [
            (0, 1, 0, 4), (1, 16_385, 0, 4), (1, 2, .max, 4),
            (2, 2, 0, 7), (2, 2, 1, 8), (2, 2, 7, -8), (1, 2, 0, .min)
        ] {
            #expect(throws: NativeSurfaceError.self) {
                try frame("BGRA", width: width, height: height, data: data, start: offset, stride: stride)
            }
        }
        #expect(throws: NativeSurfaceError.self) {
            try frame("NV12", width: 3, height: 1, data: data, stride: 4, uvStart: 13, uvStride: 4)
        }
        #expect(throws: NativeSurfaceError.self) {
            try frame("I420", width: 1, height: 1, data: data, stride: 4)
        }
    }
}
#endif
