import Testing
@testable import Rune
import RuneRef

@Suite("Inline circle cutouts on rounded avatars")
struct AvatarCutoutTests {
    private func avatars(isolated: Bool = false) -> RenderFrame {
        let pixels = Pixels()
        let blue: [UInt8] = [40, 120, 230, 255]
        pixels.set(width: 24, height: 24, rgba: Array(repeating: blue, count: 24 * 24).flatMap { $0 })
        let size = isolated ? Vec2(64, 32) : Vec2(256, 128)
        let runtime = Runtime(state: pixels, viewport: size, pixelScale: 1) { photo, _ in
            var root: El<Pixels> = el().size(size.x, size.y)
            for index in 0..<(isolated ? 2 : 32) {
                let x = Float(index % 8 * 32 + 4)
                let y = Float(index / 8 * 32 + 4)
                let box: El<Pixels> = el().absolute(x: x, y: y).size(24, 24).radius(12)
                var avatar = index.isMultiple(of: 2)
                    ? box.bg(Color(r: 0.9, g: 0.3, b: 0.25, a: 1))
                    : box.pixels(photo)
                avatar = avatar.cutoutCircle(Vec2(20, 20), inner: 4, outer: 5)
                if isolated {
                    // Adding a second draw forces a layer but is invisible under the hole.
                    avatar = avatar.child(el().absolute(x: 20, y: 20).size(1, 1).bg(.black))
                }
                root = root.child(avatar)
            }
            return root
        }
        runtime.clearColor = .transparent
        runtime.setSrgbBlend(true)
        return runtime.renderFrame(at: 0)
    }

    private func cpu(_ frame: RenderFrame) throws -> (rgba: [UInt8], report: CpuBootReport) {
        var target = CpuBootTarget(width: frame.width, height: frame.height)
        let painted = try CpuPainter(threads: 1).paint(CpuBootScene(frame: frame), into: &target)
        return (target.toRGBA8Tight(), painted.report)
    }

    private func verify(_ rgba: [UInt8]) throws {
        try #require(rgba.count == 256 * 128 * 4)
        for index in 0..<32 {
            let x = index % 8 * 32 + 4
            let y = index / 8 * 32 + 4
            func pixel(_ dx: Int, _ dy: Int) -> [UInt8] {
                let start = ((y + dy) * 256 + x + dx) * 4
                return Array(rgba[start..<(start + 4)])
            }
            let center = pixel(12, 12)
            let expected: [UInt8] = index.isMultiple(of: 2) ? [243, 149, 137, 255] : [40, 120, 230, 255]
            #expect(center[3] == 255)
            #expect(zip(center, expected).allSatisfy { abs(Int($0) - Int($1)) <= 1 },
                    "avatar \(index) center was \(center), expected \(expected)")
            #expect(pixel(20, 20) == [0, 0, 0, 0])
            #expect(pixel(18, 18) == [0, 0, 0, 0])
            let ring = pixel(15, 20)[3]
            #expect(ring > 20 && ring < 235, "avatar \(index) feather alpha was \(ring)")
            #expect(pixel(0, 0) == [0, 0, 0, 0])
        }
    }

    #if canImport(Metal) || canImport(CRuneOffscreenGL)
    @MainActor @Test func gpuAvatarsUseNoLayerTargetsAndMatchCPU() throws {
        let renderer: OffscreenGPURenderer
        do {
            renderer = try OffscreenGPURenderer()
        } catch OffscreenRenderError.unavailable {
            return
        }
        let frame = avatars()
        let gpu = try renderer.renderOffscreen(frame)
        #expect(renderer.layerEncodePasses() == 0)
        let usage = renderer.gpuResourceUsage()
        #expect(usage.count(.layerTargetsLive) == 0)
        #expect(usage.count(.layerTargetsRetained) == 0)
        #expect(usage.count(.layerTargetsSpare) == 0)
        try verify(gpu.rgba)
        let expected = try cpu(frame)
        try #require(gpu.rgba.count == expected.rgba.count)
        // Offscreen display reads are straight sRGB, whereas the CPU
        // target holds premultiplied pixels in the selected sRGB blend space.
        for i in gpu.rgba.indices {
            let channel = i % 4
            let alpha = Int(gpu.rgba[i - channel + 3])
            let got = channel == 3 ? alpha : (Int(gpu.rgba[i]) * alpha + 127) / 255
            let want = Int(expected.rgba[i])
            if abs(got - want) > 2 {
                Issue.record("GPU vs CPU at (\(i / 4 % 256), \(i / 4 / 256)) channel \(i % 4) was \(got) vs \(want)")
                return
            }
        }
    }
    #endif

    @Test func thirtyTwoInlineAvatarsMatchIsolatedPixels() throws {
        let inline = try cpu(avatars())
        #expect(inline.report.isolatedLayers == 0)
        #expect(inline.report.inlineCutoutLayers == 32)
        try verify(inline.rgba)
        let reference = try cpu(avatars(isolated: true))
        #expect(reference.report.isolatedLayers == 2)
        #expect(reference.report.inlineCutoutLayers == 0)
        for y in 0..<32 {
            for x in 0..<64 {
                for channel in 0..<4 {
                    let actual = Int(inline.rgba[(y * 256 + x) * 4 + channel])
                    let expected = Int(reference.rgba[(y * 64 + x) * 4 + channel])
                    try #require(abs(actual - expected) <= 2,
                                 "inline vs isolated (\(x), \(y)) channel \(channel) was \(actual) vs \(expected)")
                }
            }
        }
    }
}
