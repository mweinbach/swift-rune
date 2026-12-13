import RuneRef
import Testing
@testable import Rune

@Suite("Linear image transfer and extended image flags")
struct LinearImageTests {
    private func check(_ sample: SIMD4<UInt8>, _ expected: SIMD4<UInt8>, tolerance: Int = 1) {
        for channel in 0..<4 {
            #expect(abs(Int(sample[channel]) - Int(expected[channel])) <= tolerance,
                    "sample \(sample), expected \(expected)")
        }
    }

    @Test @MainActor func independentTransferAndGamutFlagsAcrossRenderers() throws {
        #expect(IMAGE_FLAG_LINEAR == 16 && IMAGE_FLAG_BT2020 == 32)
        #expect(IMAGE_FLAG_INVERT == 64 && IMAGE_FLAG_INVERT == ShaderConstants.IMAGE_FLAG_INVERT)
        #expect(IMAGE_FLAG_LINEAR == ShaderConstants.IMAGE_FLAG_LINEAR)
        #expect(IMAGE_FLAG_BT2020 == ShaderConstants.IMAGE_FLAG_BT2020)
        let atlas = RGBA8Atlas(width: 1, height: 1, texels: [128, 80, 40, 255])
        let inputs: [(UInt32, SIMD4<UInt8>)] = [
            (0, [128, 80, 40, 255]),
            (IMAGE_FLAG_LINEAR | IMAGE_FLAG_NEAREST, [188, 152, 110, 255]),
            (IMAGE_FLAG_LINEAR | IMAGE_FLAG_DISPLAY_P3, [195, 150, 104, 255]),
            (IMAGE_FLAG_LINEAR | IMAGE_FLAG_BT2020 | IMAGE_FLAG_PREMULTIPLIED, [209, 147, 103, 255]),
            (IMAGE_FLAG_LINEAR | IMAGE_FLAG_TINT, [255, 255, 255, 255]),
            (IMAGE_FLAG_INVERT, [127, 175, 215, 255]),
            (IMAGE_FLAG_INVERT | IMAGE_FLAG_LINEAR | IMAGE_FLAG_NEAREST, [67, 103, 145, 255]),
            (IMAGE_FLAG_INVERT | IMAGE_FLAG_LINEAR | IMAGE_FLAG_DISPLAY_P3, [60, 105, 151, 255]),
            (IMAGE_FLAG_INVERT | IMAGE_FLAG_LINEAR | IMAGE_FLAG_BT2020, [46, 108, 152, 255]),
            (IMAGE_FLAG_INVERT | IMAGE_FLAG_TINT, [255, 255, 255, 255])
        ]
        let hardware: OffscreenGPURenderer?
        do { hardware = try OffscreenGPURenderer() }
        catch OffscreenRenderError.unavailable { hardware = nil }
        for srgb in [true, false] {
            let uv = SIMD4<Float>(0, 0, 1, 1)
            let width = inputs.count * 8
            var frame = RenderFrame(width: width, height: 8, srgbBlend: srgb, images: atlas)
            var scene = RefScene(width: width, height: 8, srgbBlend: srgb, images: atlas)
            for (i, item) in inputs.enumerated() {
                let rect = SIMD4<Float>(Float(i * 8), 0, 8, 8)
                frame.instances.append(RenderInstance(rect: rect, fill: SIMD4(repeating: 1),
                    params: SIMD4(0, KIND_IMAGE, Float(item.0), 0), uv: uv))
                // A reference tint is a runtime mask, not an image color transform.
                if item.0 & IMAGE_FLAG_TINT == 0 {
                    // Reference clips use XYWH, production clips use LTRB.
                    scene.primitives.append(.image(rect: rect, uv: uv, clip: rect,
                                                   sourceTexelBounds: uv, flags: item.0))
                }
            }
            let reference = try RuneRef.render(scene)
            var target = CpuBootTarget(width: width, height: 8)
            _ = try CpuBoot.paint(CpuBootScene(frame: frame), into: &target, threads: 1)
            let cpu = target.toRGBA8Tight()
            let gpu = try hardware?.renderOffscreen(frame)
            let classic = try hardware?.renderOffscreen(scene)
            for (i, item) in inputs.enumerated() {
                let x = i * 8 + 4
                let off = 4 * (4 * width + x)
                check([cpu[off], cpu[off + 1], cpu[off + 2], cpu[off + 3]], item.1)
                if let gpu { check(gpu.pixel(x: x, y: 4), item.1) }
                if item.0 & IMAGE_FLAG_TINT == 0 {
                    check(reference.pixel(x: x, y: 4), item.1)
                    if let classic { check(classic.pixel(x: x, y: 4), item.1) }
                }
            }
        }
    }

    @Test func premultipliedLinearBytesUnassociateBeforeDisplayEncoding() {
        let source = CpuBootImage(width: 1, height: 1, data: [64, 40, 20, 128])
        let gamma = CpuBootShade.imageTexel(source, x: 0, y: 0, premultiplied: true, linearInput: true)
        let linear = CpuBootShade.imageTexel(source, x: 0, y: 0, premultiplied: true, srgbBlend: false,
                                              linearInput: true)
        let wantLinear = SIMD4<Float>(64, 40, 20, 128)
        let wantDisplay = SIMD4<Float>(94, 76, 55, 128)
        for channel in 0..<4 {
            #expect(abs(linear[channel] * 255 - wantLinear[channel]) < 0.001)
            #expect(abs(gamma[channel] * 255 - wantDisplay[channel]) <= 1)
        }
    }
}
