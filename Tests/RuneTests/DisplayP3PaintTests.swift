import Foundation
import RuneRef
import Testing
@testable import Rune

@Suite("Display P3 image painting", .serialized)
struct DisplayP3PaintTests {
    typealias Bytes = [UInt8]
    private let red: Bytes = [255, 0, 0, 255]
    private let green: Bytes = [0, 255, 0, 255]
    private let warm: Bytes = [200, 120, 60, 255]

    /// Use the actual decoder, including the premultiplied static image path.
    private func png(_ bytes: Bytes) throws -> Pixels {
        let source = try PortablePNG.encode(width: bytes.count / 4, height: 1, rgba: bytes)
        var tagged = Data(source.prefix(33))
        PortablePNG.appendChunk(type: "cICP", payload: [12, 13, 0, 1], to: &tagged)
        tagged.append(source.dropFirst(33))
        let decoded = try DecodedImage.decode(data: tagged)
        let image = Pixels()
        image.setDecoded(decoded)
        #expect(image.gamut == .displayP3)
        return image
    }

    private func picture(_ data: Pixels, width: Float) -> El<Void> {
        el().size(width, 16).pixels(data).imageFilter(.nearest)
    }

    private func paint(_ width: Float, srgb: Bool, _ content: El<Void>) -> RenderFrame {
        let runtime = Runtime(state: (), viewport: Vec2(width, 16), pixelScale: 1) { _, _ in content }
        runtime.setSrgbBlend(srgb)
        return runtime.renderFrame(at: 0)
    }

    private func compare(_ got: SIMD4<Float>, _ want: SIMD4<Float>,
                         tolerance: Float = 0.005) {
        for i in 0..<4 {
            #expect(abs(got[i] - want[i]) < tolerance, "channel \(i) got \(got), expected \(want)")
        }
    }

    private func compare(_ image: Bytes, x: Int, _ want: Bytes, tolerance: Int = 1) {
        let at = (128 * 8 + x) * 4
        for i in 0..<4 {
            #expect(abs(Int(image[at + i]) - Int(want[i])) <= tolerance,
                    "pixel \(x), channel \(i) got \(image[at + i]), expected \(want[i])")
        }
    }

    private func blendedFrame() throws -> RenderFrame {
        let strip = try png(red + warm + [0, 200, 0, 255, 30, 200, 220, 255, 200, 120, 60, 128])
        let pair = try png(warm + [0, 200, 0, 255])
        let scene: El<Void> = row().sizeFull().bg(.black).children([
            picture(strip, width: 80),
            el().size(16, 16).pixels(pair).imageFilter(.linear),
            el().size(16, 16).pixelsWrap(pair, rect: [0, 0, 8, 16], .repeat),
            picture(strip, width: 16).pixelsTint(.white)
        ])
        return paint(128, srgb: true, scene)
    }

    private func checkColors(_ source: Bytes) {
        compare(source, x: 8, [255, 0, 0, 255])
        compare(source, x: 24, [213, 115, 42, 255])
        compare(source, x: 40, [0, 204, 0, 255])
        compare(source, x: 56, [0, 204, 223, 255])
        compare(source, x: 72, [107, 58, 21, 255], tolerance: 3)
        compare(source, x: 114, [255, 255, 255, 255], tolerance: 0)
    }

    @MainActor @Test func encodedBlendConvertsBeforeFilteringAndHonorsTint() throws {
        let frame = try blendedFrame()
        let marks = frame.instances.filter { $0.params.y == KIND_IMAGE }.map { UInt32($0.params.z) }
        let p3 = IMAGE_FLAG_DISPLAY_P3 | IMAGE_FLAG_PREMULTIPLIED
        let pairFlags = p3 | IMAGE_FLAG_OPAQUE
        #expect(marks == [p3 | IMAGE_FLAG_NEAREST, pairFlags, pairFlags, p3 | IMAGE_FLAG_NEAREST | IMAGE_FLAG_TINT])
        let input = CpuBootScene(frame: frame)
        var target = CpuBootTarget(width: 128, height: 16)
        _ = try CpuBoot.paint(input, into: &target, threads: 1)
        let cpu = target.toRGBA8Tight()
        checkColors(cpu)
        #if (os(macOS) || os(Linux) || os(Windows)) && canImport(CRuneOffscreenGL)
        try withTestGLTarget { renderer, capture in
            let gpu = try capture(128, 16) { try renderer.draw(frame) }
            checkColors(gpu.rgba)
            var greatest = 0, position = 0
            for i in cpu.indices {
                let delta = abs(Int(cpu[i]) - Int(gpu.rgba[i]))
                if delta > greatest { greatest = delta; position = i }
            }
            #expect(greatest <= 1, "pixel (\(position / 4 % 128), \(position / 512)) channel \(position % 4) CPU \(cpu[position]), GPU \(gpu.rgba[position])")
        }
        #endif
    }

    @MainActor @Test func linearImagePreservesTheWideRedAndGreenPrimaries() throws {
        let strip = try png(red + green + [255, 0, 0, 128] + warm)
        let pair = try png(red + green)
        let shared = Pixels(), owned = Pixels()
        shared.setSharedGamut(width: 2, height: 1, SharedPixelBytes(red + green), gamut: .displayP3)
        owned.setGamut(width: 2, height: 1, rgba: red + green, gamut: .displayP3)
        let srgb = Pixels.fromRGBA(width: 2, height: 1, rgba: red + green)
        let scene: El<Void> = row().sizeFull().bg(.black).children([
            picture(strip, width: 64),
            el().size(8, 16).bg(.p3(1, 0, 0)),
            el().size(8, 16).bg(.p3(0, 1, 0)),
            el().size(16, 16).pixels(pair).imageFilter(.linear),
            picture(shared, width: 16), picture(owned, width: 16), picture(srgb, width: 16)
        ])
        let source = paint(144, srgb: false, scene)
        let marks = source.instances.filter { $0.params.y == KIND_IMAGE }.map { UInt32($0.params.z) }
        let p3 = IMAGE_FLAG_DISPLAY_P3 | IMAGE_FLAG_PREMULTIPLIED
        let nearest = IMAGE_FLAG_DISPLAY_P3 | IMAGE_FLAG_NEAREST
        #expect(marks == [p3 | IMAGE_FLAG_NEAREST, p3 | IMAGE_FLAG_OPAQUE, nearest, nearest, IMAGE_FLAG_NEAREST])
        guard let renderer = try? OffscreenGPURenderer() else { return }
        let app = App<Void>(size: Vec2(144, 16), state: ()) { _, _ in scene }
        let stepper = try app.headlessStepperWithGPU(renderer, config: .init(pixelFormat: .linearRGBA16F))
        let (sdr, _) = try stepper.stepAndReadRGBA()
        #expect(sdr.pixel(x: 8, y: 8) == SIMD4(255, 0, 0, 255))
        #expect(sdr.pixel(x: 24, y: 8) == SIMD4(0, 255, 0, 255))
        let linear = try stepper.readLinearRGBABuffer()
        func pixel(_ x: Int) throws -> SIMD4<Float> { try #require(linear.pixel(x: x, y: 8)) }
        let r = try pixel(8), g = try pixel(24)
        #expect(r.x > 1.2 && r.y < -0.04 && r.z < -0.015)
        #expect(g.x < -0.22 && g.y > 1.04 && g.z < -0.07)
        for x in [68, 100, 116] { compare(try pixel(x), r) }
        for x in [76, 108, 124] { compare(try pixel(x), g) }
        compare(try pixel(132), [1, 0, 0, 1])
        compare(try pixel(140), [0, 1, 0, 1])
        let half = r * (128 / Float(255))
        compare(try pixel(40), [half.x, half.y, half.z, 1], tolerance: 0.01)
        let orange = Color.p3(200 / 255, 120 / 255, 60 / 255)
        compare(try pixel(56), [orange.r, orange.g, orange.b, 1])
        let f: Float = 7.5 / 8 - 0.5
        compare(try pixel(87), r * (1 - f) + g * f, tolerance: 0.01)
    }
}

extension DisplayP3PaintTests {
    /// Only the underlying storage changes. Element identity and the color,
    /// dimensions, filter, image ID and geometry are deliberately constant.
    @MainActor @Test func straightAndPremultipliedSourcesSurviveRepeatedHandover() throws {
        let rgba: Bytes = [210, 72, 124, 96]
        let image = Pixels.fromRGBA(width: 1, height: 1, rgba: rgba)
        let decoded = try DecodedImage.decode(data: PortablePNG.encode(width: 1, height: 1, rgba: rgba))
        let mip = try #require(decoded.withMip(0) { _, _, bytes in Array(bytes) })
        #expect(mip != rgba && mip[3] == rgba[3])
        let rt = Runtime(state: image, viewport: Vec2(24, 24), pixelScale: 1) { source, _ in
            el().sizeFull().bg(.black).child(el().key("placement").sizeFull().pixels(source).imageFilter(.nearest))
        }
        rt.setSrgbBlend(true)
        let hardware: OffscreenGPURenderer?
        do { hardware = try OffscreenGPURenderer() }
        catch OffscreenRenderError.unavailable { hardware = nil }
        var saved: [(RenderFrame, Bytes)] = []
        func verifyStorage(_ frame: RenderFrame, _ data: Bytes) throws {
            let command = try #require(frame.instances.first { $0.params.y == KIND_IMAGE })
            let x = Int(command.uv.x), y = Int(command.uv.y)
            let at = 4 * (x + frame.images.width * y)
            let bytes = frame.images.texels
            try #require(bytes.indices.contains(at + 3))
            #expect(bytes[at..<(at + 4)] == data[...])
        }
        func check(_ value: SIMD4<UInt8>) {
            let want: SIMD4<Int> = [79, 27, 47, 255]
            for c in 0..<4 { #expect(abs(Int(value[c]) - want[c]) <= 1) }
        }
        var clock = 0.0
        for premultiplied in [false, true, false, true] {
            if premultiplied { image.setDecoded(decoded) }
            else { image.set(width: 1, height: 1, rgba: rgba) }
            let expected = premultiplied ? mip : rgba
            let flags = IMAGE_FLAG_NEAREST | (premultiplied ? IMAGE_FLAG_PREMULTIPLIED : 0)
            for renderer in [RendererKind.gpu, .cpu, .gpu] {
                if renderer == .cpu { rt.cpuTakesAtlasesBack() }
                rt.setRendererKind(renderer)
                let frame = rt.renderFrame(at: clock)
                let command = try #require(frame.instances.first { $0.params.y == KIND_IMAGE })
                #expect(UInt32(command.params.z) == flags)
                try verifyStorage(frame, expected)
                let scene = rt.frame(at: clock)
                let reference = try #require(scene.primitives.first { $0.kind == .image })
                #expect(UInt32(reference.params.z) == flags)
                check(try RuneRef.render(scene).pixel(x: 10, y: 10))
                if renderer == .gpu, let hardware {
                    check(try hardware.renderOffscreen(frame).pixel(x: 10, y: 10))
                    check(try hardware.renderOffscreen(scene).pixel(x: 10, y: 10))
                } else {
                    var target = CpuBootTarget(width: 24, height: 24)
                    _ = try CpuBoot.paint(CpuBootScene(frame: frame), into: &target, threads: 1)
                    let cpu = target.toRGBA8Tight(), at = 4 * (24 * 10 + 10)
                    check(SIMD4(cpu[at], cpu[at + 1], cpu[at + 2], cpu[at + 3]))
                }
                saved.append((frame, expected))
                clock += 0.01
            }
        }
        for (frame, bytes) in saved { try verifyStorage(frame, bytes) }
    }
}
