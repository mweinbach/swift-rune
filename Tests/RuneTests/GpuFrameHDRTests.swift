import Foundation
import RuneRef
import Testing
@testable import Rune

@Suite("GPU HDR capture and replay", .serialized)
struct GpuFrameHDRTests {
    private func patches(_ colors: [SIMD3<Float>]) -> App<Void> {
        App<Void>(size: Vec2(48, 8), state: ()) { _, _ in
            row().sizeFull().children(colors.map { c in
                el().size(8, 8).bg(Color(r: c.x, g: c.y, b: c.z, a: 1))
            })
        }
    }

    private func capture(_ colors: [SIMD3<Float>], format: GpuTextureFormat?, encode: CaptureEncode,
                         flags: [String] = [], companion: CompanionFrameSink? = nil) throws -> [SIMD4<Float>] {
        var app = patches(colors)
        let pool = TestGpuFramePool(format, encode: encode)
        pool.read = true
        if let companion { app = app.frameSink(companion) }
        let args = try ToolingArgs.parseChecked(["--frames", "1", "--scale", "1", "--size", "48x8"] + flags)
        _ = try HeadlessRunner.run(app.gpuFrameSink(pool), args: args)
        let request = try #require(pool.completed.first)
        #expect(request.format == (format ?? .rgb10a2Unorm))
        #expect(!request.needsCopySrc)
        let transfer: SurfaceTransfer
        switch encode {
        case .pq: transfer = .pq
        case .hlg: transfer = .hlg
        case .native: transfer = .linear
        }
        #expect(request.color == SurfaceColorInfo(matrix: .bt2020, transfer: transfer, gamut: .bt2020))
        let bytes = try #require(pool.pixels.first)
        let tenBit = request.format == .rgb10a2Unorm
        try #require(bytes.count == 48 * 8 * (tenBit ? 4 : 8))
        return colors.enumerated().map { i, rgb in
            let p = 4 * 48 + 8 * i + 4
            let got = tenBit
                ? CapturePixels.unpack10(CapturePixels.read32(bytes, p * 4))
                : CapturePixels.unpackHalf(bytes, p * 8)
            let want = encode.encodeHDR(rgb)
            #expect(abs(got.w - 1) < 0.001)
            for c in 0..<3 {
                if tenBit {
                    let code = Int((got[c] * 1023).rounded())
                    let expected = Int((want[c] * 1023).rounded())
                    #expect(abs(code - expected) <= 1, "Patch \(i) channel \(c) got \(code), expected \(expected)")
                } else {
                    #expect(abs(got[c] - want[c]) <= 0.002, "Patch \(i) channel \(c) got \(got[c]), expected \(want[c])")
                }
            }
            return got
        }
    }

    @Test func pqTenBitClampsAbovePeakAndLeavesCompanionSDR() throws {
        guard (try? OffscreenGPURenderer()) != nil else { return }
        let gray: [Float] = [0, 0.5, 1, 4.93, 19.7, 30]
        let cpu = CompanionFrameSink()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("rune-hdr-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let patches = try capture(gray.map { SIMD3(repeating: $0) }, format: nil, encode: .pq(4_000),
                                  flags: ["--out", directory.path], companion: cpu)
        let image = try PortablePNG.decodeRGBA16LE(Data(contentsOf: directory.appendingPathComponent("frame_0000.png")))
        #expect(image.width == 48 && image.height == 8)
        for (i, px) in patches.enumerated() {
            let wantNits = min(4_000, gray[i] * SurfaceHDR.sdrReferenceWhiteNits)
            let nits = SurfaceHDR.pqEOTF(px.x) * SurfaceHDR.pqPeakNits
            #expect(abs(nits - wantNits) < max(1, wantNits * 0.02))
            if i > 0 && i < 5 { #expect(px.x > patches[i - 1].x) }
            let png = CapturePixels.read16(image.rgba, (4 * 48 + i * 8 + 4) * 8)
            #expect(abs(Float(png) / 65_535 - px.x) < 0.002)
        }
        #expect(cpu.frames.count == 1 && cpu.finishes == 1)
        let rgba = try #require(cpu.frames.first).rgba
        let white = (4 * 48 + 20) * 4
        #expect(Array(rgba[white..<(white + 4)]) == [255, 255, 255, 255])
        #expect(abs(Int(rgba[(4 * 48 + 12) * 4]) - 188) <= 1)
    }

    @Test func customPQWhiteAndWideGamutRoundTrip() throws {
        guard (try? OffscreenGPURenderer()) != nil else { return }
        let colors: [SIMD3<Float>] = [.zero, SIMD3(repeating: 1), SIMD3(repeating: 5), SIMD3(repeating: 10),
                                      linearP3ToSrgb(SIMD3(1, 0, 0)), SIMD3(2, 0.5, 0.1)]
        let pixels = try capture(colors, format: .rgba16Float, encode: .pqWithSDRWhite(100, peakNits: 1_000))
        for (rgb, pixel) in zip(colors, pixels) {
            let edr = SIMD3(SurfaceHDR.pqEOTF(pixel.x), SurfaceHDR.pqEOTF(pixel.y), SurfaceHDR.pqEOTF(pixel.z)) * 100
            let decoded = linearBt2020ToSrgb(edr)
            for c in 0..<3 {
                #expect(abs(decoded[c] - rgb[c]) < max(0.02, abs(rgb[c]) * 0.03))
            }
        }
    }

    @Test func hlgTenBitAndFloatingRoundTrip() throws {
        guard (try? OffscreenGPURenderer()) != nil else { return }
        let colors: [SIMD3<Float>] = [.zero, SIMD3(repeating: 0.5), SIMD3(repeating: 1), SIMD3(repeating: 2.5),
                                      SIMD3(repeating: 4.922_419), SIMD3(2, 0.75, 0.25)]
        for format: GpuTextureFormat? in [nil, .rgba16Float] {
            let pixels = try capture(colors, format: format, encode: .hlg)
            for (rgb, pixel) in zip(colors, pixels) {
                let edr = SurfaceHDR.hlgToLinearEDR(SIMD3(pixel.x, pixel.y, pixel.z), gamut: .bt2020)
                let decoded = linearBt2020ToSrgb(edr)
                for c in 0..<3 {
                    #expect(abs(decoded[c] - rgb[c]) < max(0.02, abs(rgb[c]) * 0.03))
                }
            }
        }
    }

    @Test func offscreenStepperPreservesExtendedLinearComponents() throws {
        guard let renderer = try? OffscreenGPURenderer() else { return }
        let app = App<Void>(size: Vec2(8, 8), state: ()) { _, _ in
            el().sizeFull().bg(.p3(1, 0, 0))
        }
        let stepper = try app.headlessStepperWithGPU(renderer, config: .init(pixelFormat: .linearRGBA16F))
        let (frame, _) = try stepper.stepAndReadRGBA()
        #expect(frame.pixel(x: 4, y: 4) == SIMD4(255, 0, 0, 255))
        let bytes = try stepper.readLinearRGBABuffer()
        let linear = try #require(bytes.pixel(x: 4, y: 4))
        #expect(linear.x > 1.1 && linear.y < -0.02 && linear.w == 1)
    }
}
