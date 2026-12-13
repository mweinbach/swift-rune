// crates/rune/src/render/cpu_boot/{tests,shade_tests}.rs
#if canImport(Metal) || canImport(CRuneOffscreenGL)
import Foundation
import RuneRef
import Testing
@testable import Rune

@Suite("Startup raster and GPU readbacks", .serialized)
struct CpuBootReadbackTests {
    private typealias V = SIMD4<Float>

    /// Compare premultiplied attachments before the host converts to straight
    /// RGBA for a screenshot. This matters most on translucent window roots.
    @discardableResult
    private func compare(_ scene: CpuBootScene, renderer: OffscreenGPURenderer,
                         images: UploadedImages? = nil) throws -> (cpu: [UInt8], gpu: [UInt8]) {
        let (w, h) = scene.size
        var cpu = CpuBootTarget(width: w, height: h)
        _ = try CpuBoot.paint(scene, into: &cpu, threads: 1)
        let frame = RenderFrame(width: w, height: h, srgbBlend: scene.srgbBlend,
                                clearColor: scene.clear, instances: scene.instances)
        renderer.prepare(frame, images: images)
        let attachment = try Offscreen(device: GpuFrameDevice(renderer), width: w, height: h)
        try renderer.draw(into: attachment)
        let gpu = try attachment.read()
        let drift = CpuBootDriftMeter.drift(.bgra(cpu.pixels, width: w, height: h),
                                            .rgba(gpu, width: w, height: h))
        #expect(drift.pixels == w * h)
        #expect(drift.overTwo == 0 && drift.max <= 2,
                "CPU/GPU drift exceeded 2/255, max \(drift.max), \(drift.overTwo) pixels")
        return (cpu.toRGBA8Tight(), gpu)
    }

    @Test func translucentBackdropBlurMatchesGPUAndWorkerCounts() throws {
        let (w, h) = (160, 80)
        let alpha: Float = 0.82
        var items: [RenderInstance] = []
        for x in stride(from: 0, to: w, by: 4) {
            let color: Float = (x / 4).isMultiple(of: 2) ? 0 : alpha
            items.append(RenderInstance(rect: V(Float(x), 0, 4, Float(h)),
                                        fill: V(color, color, color, alpha), clip: NO_CLIP))
        }
        items.append(RenderInstance(rect: V(24, 16, 112, 48), radii: V(repeating: 12),
                                    fill: V(0, 0, 0, 1), params: V(8, KIND_BACKDROP_BLUR, 0, 1),
                                    clip: NO_CLIP))
        let scene = CpuBootScene(instances: items, size: (w, h), clear: .zero)
        let actual = try compare(scene, renderer: OffscreenGPURenderer())
        var parallel = CpuBootTarget(width: w, height: h, stride: 4 * w + 16)
        _ = try CpuBoot.paint(scene, into: &parallel, threads: 4)
        #expect(parallel.toRGBA8Tight() == actual.cpu)
        let expected = Int((alpha * 255).rounded())
        for pixels in [actual.cpu, actual.gpu] {
            var red: [Int] = []
            for x in 44..<116 {
                let index = 4 * (w * (h / 2) + x)
                #expect(abs(Int(pixels[index + 3]) - expected) <= 2)
                red.append(Int(pixels[index]))
            }
            #expect((red.max() ?? 255) - (red.min() ?? 0) <= 3)
            #expect((90...120).contains(red[red.count / 2]))
        }
    }

    @Test func fractionalPremultipliedAndTintedImagesDoNotBleedAdjacentSlots() throws {
        var raw: [UInt8] = []
        for y: UInt8 in 0..<8 {
            for x: UInt8 in 0..<8 {
                raw.append(contentsOf: [x * 32, y * 32, 220 - x * 20, x < 4 ? 255 : 160])
            }
        }
        let cache = ImageCache()
        let decoded = cache.rgba(width: 8, height: 8, data: raw)
        _ = try decoded.wait().get()
        let mask = Pixels.fromRGBA(width: 8, height: 8, rgba: raw)
        let guardBytes = Array(repeating: [UInt8](arrayLiteral: 255, 0, 255, 255), count: 64).flatMap { $0 }
        let guards = (0..<3).map { _ in Pixels.fromRGBA(width: 8, height: 8, rgba: guardBytes) }
        defer { withExtendedLifetime((decoded, mask, guards)) {} }
        var atlas = ImageAtlas()
        func place(_ pixels: Pixels) throws -> PlacedImage {
            let placed = atlas.place(pixels, drawnSize: SIMD2(repeating: 8))
            return try #require(placed)
        }
        _ = try place(guards[0])
        let pm = try place(decoded.pixels)
        _ = try place(guards[1])
        let alpha = try place(mask)
        _ = try place(guards[2])
        #expect(pm.premultiplied && !alpha.premultiplied)
        let tint = Color(r: 0.2, g: 0.75, b: 0.95, a: 0.9).premulSRGB()
        let pmFlags = Float(ShaderConstants.IMAGE_FLAG_PREMULTIPLIED)
        let items = [
            RenderInstance(rect: V(4.25, 4.75, 23.75, 23.5), radii: V(repeating: 3),
                           fill: V(0, 0, 0, 1), params: V(Float(pm.page), KIND_IMAGE, pmFlags, 1),
                           uv: V(pm.rect), clip: NO_CLIP),
            RenderInstance(rect: V(34.5, 6.25, 24.25, 22.75), fill: tint,
                           params: V(Float(alpha.page), KIND_IMAGE, Float(ShaderConstants.IMAGE_FLAG_TINT), 1),
                           uv: V(alpha.rect), clip: NO_CLIP),
            RenderInstance(rect: V(64, 6, 26, 26), fill: V(0, 0, 0, 1), border: V(68.25, 10.5, 16, 16),
                           params: V(Float(pm.page), KIND_IMAGE, pmFlags, Float(ShaderConstants.IMAGE_WRAP_EXTEND)),
                           uv: V(pm.rect), clip: NO_CLIP)
        ]
        let pages = atlas.pages.indices.map { index in
            CpuBootImage(width: Int(atlas.pages[index].width), height: Int(atlas.pages[index].height),
                         data: atlas.readPageRGBA(at: index))
        }
        let scene = CpuBootScene(instances: items, images: pages, size: (96, 64), clear: V(0.05, 0.07, 0.11, 1))
        let renderer = try OffscreenGPURenderer()
        let publication = try renderer.uploadImages(&atlas)
        let captured = try compare(scene, renderer: renderer, images: publication)
        #expect(captured.gpu[4 * (16 * 96 + 12) + 2] > 140)
    }

    @Test func asymmetricCornerShadowsMirrorForRTLOnBothBackends() throws {
        let (w, h) = (180, 96)
        let renderer = try OffscreenGPURenderer()
        func capture(_ direction: Direction) throws -> (cpu: [UInt8], gpu: [UInt8]) {
            let runtime = Runtime(state: direction, viewport: Vec2(180, 96), pixelScale: 1) { direction, _ in
                let outer = Shadow(y: 3, blur: 10, color: Color(r: 0.06, g: 0.09, b: 0.16, a: 0.55))
                let inner = Shadow(y: 2, blur: 8, color: Color(r: 0.06, g: 0.09, b: 0.16, a: 0.45), inset: true)
                return el().size(180, 96).dir(direction).child(
                    el().absolute(x: 30, y: 24).size(120, 48).corners(12, 4, 12, 12)
                        .bg(.white).shadows([outer, inner]))
            }
            let items = runtime.renderFrame(at: 0).instances
            #expect(items.contains { $0.params.y == KIND_INSET })
            let scene = CpuBootScene(instances: items, size: (w, h), clear: V(repeating: 1))
            return try compare(scene, renderer: renderer)
        }
        let left = try capture(.ltr), right = try capture(.rtl)
        for (a, b) in [(left.cpu, right.cpu), (left.gpu, right.gpu)] {
            var difference = 0
            for y in 0..<h {
                for x in 0..<w {
                    let i = (y * w + x) * 4, j = (y * w + w - 1 - x) * 4
                    for channel in 0..<4 {
                        difference = max(difference, abs(Int(a[i + channel]) - Int(b[j + channel])))
                    }
                }
            }
            #expect(difference <= 1)
        }
    }

    @Test func nestedTranslucentBackdrop() throws {
        let renderer = try OffscreenGPURenderer()
        let (width, height) = (137, 95)
        let clip = V(-1000, -1000, 137, 95)
        func item(_ rect: V, _ fill: V, _ params: V = .zero, pose: V = .zero) -> RenderInstance {
            var result = RenderInstance(rect: rect, fill: fill, params: params, clip: clip)
            result.border = pose
            return result
        }
        let end = item(.zero, .zero, [0, 9, 0, 0])
        let cases: [(Float, [UInt8])] = [
            (0.37, [37, 28, 31, 61, 24, 19, 47, 37, 40, 21, 94, 122]),
            (-0.9, [5, 10, 15, 5, 10, 15, 61, 24, 19, 29, 79, 99]),
        ]
        for (angle, expected) in cases {
            var items = [item([-19, 14, 75, 55], [0, 0, 0, 0.83], [0, 8, 3.2, 0], pose: [0, angle, 29, 25])]
            for x in stride(from: -19, to: 59, by: 8) {
                items.append(item([Float(x), 14, 3, 50], [0.7, 0.2, 0.1, 1]))
            }
            items += [item([18, 26, 25, 35], [0, 0, 0, 0.7], [0, 8, 3.5, 0]),
                      item([9, 22, 42, 28], [0.02, 0.6, 0.8, 1]), end,
                      item([5, 28, 25, 25], [0, 0, 0, 0.9], [9.5, 13, 0, 0]), end]
            let frame = RenderFrame(width: width, height: height, srgbBlend: true, clearColor: [0.02, 0.04, 0.06, 1], instances: items)
            renderer.prepare(frame)
            let attachment = try Offscreen(device: GpuFrameDevice(renderer), width: width, height: height)
            try renderer.draw(into: attachment)
            let gpu = try attachment.read()
            let probes = [(0, 27), (1, 10), (8, 47), (31, 34)]
            var rgb: [UInt8] = []
            for (x, y) in probes {
                let i = 4 * (y * width + x)
                #expect(gpu[i + 3] == 255)
                rgb.append(contentsOf: gpu[i..<(i + 3)])
            }
            #expect(rgb.count == expected.count)
            for (actual, reference) in zip(rgb, expected) {
                #expect(abs(Int(actual) - Int(reference)) <= 2)
            }
        }
    }
}
#endif
