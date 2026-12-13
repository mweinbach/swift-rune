import Foundation
import RuneRef
import Testing
@testable import Rune

@Suite("High-depth readbacks and HDR transfer")
struct HeadlessCaptureDepthTests {
    @Test func nativeAndHDRCapturePlans() throws {
        for format in [GpuTextureFormat.rgba8Unorm, .bgra8Unorm, .rgba8UnormSrgb, .bgra8UnormSrgb, .rgb10a2Unorm, .rgba16Float] {
            for blend in [true, false] {
                let color = captureColorInfo(format, srgbBlend: blend)
                #expect(CaptureEncode.native.colorInfo(format, srgbBlend: blend) == color)
                let srgb = format == .rgba8UnormSrgb || format == .bgra8UnormSrgb || (blend && format != .rgba16Float)
                #expect(color.transfer == (srgb ? .srgb : .linear))
                let plan = try GpuCapturePlan(requested: format, encode: .native, srgbBlend: blend)
                #expect(plan.renderFormat == format && plan.sinkFormat == format)
                #expect(plan.srgbBlend == (format == .rgba8Unorm || format == .bgra8Unorm))
                #expect(!plan.needsHDRPass)
            }
        }
        for (encode, transfer) in [(CaptureEncode.pq(4_000), SurfaceTransfer.pq), (.hlg, .hlg)] {
            let info = SurfaceColorInfo(matrix: .bt2020, transfer: transfer, gamut: .bt2020)
            for requested: GpuTextureFormat? in [nil, .rgb10a2Unorm, .rgba16Float] {
                let plan = try GpuCapturePlan(requested: requested, encode: encode, srgbBlend: true)
                #expect(plan.renderFormat == .rgba16Float)
                #expect(plan.sinkFormat == (requested ?? .rgb10a2Unorm))
                #expect(!plan.srgbBlend && plan.needsHDRPass)
                #expect(encode.colorInfo(plan.sinkFormat, srgbBlend: false) == info)
            }
            for format in [GpuTextureFormat.rgba8Unorm, .bgra8Unorm, .rgba8UnormSrgb, .bgra8UnormSrgb] {
                #expect(throws: ToolingError.self) { try GpuCapturePlan.validate(format, encode: encode) }
            }
        }
        for format in [GpuTextureFormat.rg8Unorm, .depth32Float, .rgba32Float, .bc1RgbaUnorm] {
            #expect(throws: ToolingError.self) { try GpuCapturePlan.validate(format, encode: .native) }
        }
    }

    @Test func tenBitCodesRoundTripExactly() {
        var previous: UInt16?
        for code in UInt16(0)...1023 {
            let expanded = CapturePixels.expand10(code)
            #expect((expanded >> 6) == code)
            if let previous { #expect(expanded > previous) }
            previous = expanded
        }
        #expect(previous == .max)
        #expect([0, 1, 2, 3].map(CapturePixels.expand2) == [0, 21_845, 43_690, 65_535])
        for byte in UInt8(0)...255 { #expect(CapturePixels.narrow(CapturePixels.expand8(byte)) == byte) }
        let word: UInt32 = 1023 | (512 << 10) | (1 << 20) | (2 << 30)
        let raw = withUnsafeBytes(of: word.littleEndian, Array.init)
        let decoded = CapturePixels.decodeRGBA64LE(raw, format: .rgb10a2Unorm, premultiplied: false,
                                                   srgbBlend: true, encode: .native)
        let values = (0..<4).map { CapturePixels.read16(decoded, $0 * 2) }
        #expect(values == [.max, CapturePixels.expand10(512), CapturePixels.expand10(1), 43_690])
    }

    private func gradient(_ values: [Float]) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: values.count * 8)
        for (i, value) in values.enumerated() {
            for c in 0..<4 {
                CapturePixels.put16(f32ToF16Bits(c == 3 ? 1 : value), into: &bytes, at: i * 8 + c * 2)
            }
        }
        return bytes
    }

    @Test func floatingGradientAndReferenceLuminance() throws {
        let width = 3840
        let raw = gradient((0..<width).map { Float($0) / Float(width - 1) })
        let out = CapturePixels.decodeRGBA64LE(raw, format: .rgba16Float, premultiplied: true,
                                               srgbBlend: false, encode: .native)
        #expect(out.count == width * 8)
        var codes: Set<UInt16> = []
        for p in 0..<width {
            #expect(CapturePixels.read16(out, p * 8 + 6) == .max)
            codes.insert(CapturePixels.read16(out, p * 8) >> 6)
        }
        #expect(codes.count > 900)
        let high = gradient([1, 4, 0])
        for (encode, range) in [(CaptureEncode.pq(1_000), 30_000..<45_000), (.hlg, 45_000..<53_000)] {
            let decoded = DecodedCaptureFrame(raw: high, format: .rgba16Float, premultiplied: true,
                                              srgbBlend: false, encode: encode, needRGBA8: true, needRGBA16: true)
            #expect(decoded.byteLen == 24)
            let bytes = try #require(decoded.rgba16LE)
            let white = Int(CapturePixels.read16(bytes, 0))
            #expect(range.contains(white))
            #expect(Int(CapturePixels.read16(bytes, 8)) > white + 5_000)
            #expect(CapturePixels.read16(bytes, 16) == 0)
            #expect(decoded.rgba8 == [255, 255, 255, 255, 255, 255, 255, 255, 0, 0, 0, 255])
        }
    }

    @Test func pqSanitizationAndHLGReferenceWhite() {
        let nominal = CaptureEncode.sanitizePQ(white: .nan, peak: .infinity)
        #expect(nominal.white == 203 && nominal.peak == 1_000)
        let clamped = CaptureEncode.sanitizePQ(white: 500, peak: 250)
        #expect(clamped.white == 500 && clamped.peak == 500)
        #expect(CaptureEncode.hlgOETF(-1) == 0)
        #expect(CaptureEncode.hlgOETF(.nan) == 0)
        #expect(abs(CaptureEncode.hlgOETF(1 / 12) - 0.5) < 1e-6)
        #expect(abs(CaptureEncode.hlg.encodeHDR(SIMD3(repeating: 1)).x - 0.75) < 0.002)
        for encode in [CaptureEncode.hlg, .pq(1_000)] {
            let pixel = encode.encodeHDR(SIMD3(.nan, .infinity, -.infinity))
            for c in 0..<3 { #expect(pixel[c].isFinite && (0...1).contains(pixel[c])) }
        }
    }

    @Test func pngPreservesSixteenBitsAndTagsEachTransferBeforeImageData() throws {
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("capture-depth-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: output) }
        let samples: [UInt16] = [0, 12_345, 54_321, 65_535, 1_024, 32_768, 65_000, 32_767]
        let bytes = samples.flatMap { withUnsafeBytes(of: $0.littleEndian, Array.init) }
        let cases: [(SurfaceColorInfo, SIMD4<UInt8>?)] = [
            (.srgb, nil), (.bt709, nil), (.init(transfer: .linear), nil),
            (.init(matrix: .bt2020, transfer: .pq, gamut: .bt2020), SIMD4(9, 16, 0, 1)),
            (.init(matrix: .bt2020, transfer: .hlg, gamut: .bt2020), SIMD4(9, 18, 0, 1)),
            (.init(transfer: .pq, gamut: .displayP3), SIMD4(12, 16, 0, 1)),
            (.init(transfer: .hlg), SIMD4(1, 18, 0, 1)),
        ]
        for (index, sample) in cases.enumerated() {
            let (color, cicp) = sample
            #expect(CapturePixels.hdrPNGCICP(color) == cicp)
            let path = output.appendingPathComponent("frames/clip-\(index).png")
            try CapturePixels.writePNG16LE(to: path, width: 2, height: 1, bytes: bytes, color: color)
            let data = try Data(contentsOf: path)
            #expect(data[24] == 16 && data[25] == 6)
            var names = [String](), offset = 8
            while offset + 12 <= data.count {
                let count = data[offset..<(offset + 4)].reduce(0) { ($0 << 8) | Int($1) }
                let type = String(decoding: data[(offset + 4)..<(offset + 8)], as: UTF8.self)
                names.append(type)
                try #require(count <= data.count - offset - 12)
                let payload = Array(data[(offset + 8)..<(offset + 8 + count)])
                if type == "cICP" {
                    let expected = try #require(cicp)
                    #expect(payload == [expected.x, expected.y, expected.z, expected.w])
                }
                if type == "sRGB" { #expect(payload == [0]) }
                offset += count + 12
            }
            #expect(names == ["IHDR", cicp == nil ? "sRGB" : "cICP", "IDAT", "IEND"])
            #expect(try PortablePNG.decodeRGBA16LE(data).rgba == bytes)
            #expect(try PortablePNG.decode(data).rgba == samples.map(CapturePixels.narrow))
            #expect(throws: PortablePNG.Error.self) { try PortablePNG.decodeRGBA16LE(data, maxDimension: 1) }
        }
    }
}
