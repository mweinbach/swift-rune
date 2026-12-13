import Foundation
import RuneMotion
import RuneRef
import Testing
@testable import Rune

@Suite("Slanted boxes and transparent shadow holes", .serialized)
struct SlantedPaintTests {
    private func images(_ frame: RenderFrame) throws -> [[UInt8]] {
        var target = CpuBootTarget(width: frame.width, height: frame.height)
        _ = try CpuBoot.paint(.init(frame: frame), into: &target, threads: 1)
        var result = [target.toRGBA8Tight()]
        #if os(Linux) || canImport(Metal)
        let gpu = try OffscreenGPURenderer()
        result.append(try gpu.renderOffscreen(frame).rgba)
        #endif
        return result
    }

    @MainActor
    private func outlined(_ angle: Float) -> Runtime<Void> {
        let rt = Runtime(state: (), viewport: Vec2(260,100), pixelScale: 1) { _, _ in
            el().size(260,100).child(
                el().key("box").absolute(x: 20, y: 20).size(200,40)
                    .bg(Color.srgb(1,0,0)).border(4, Color.srgb(0,1,0))
                    .outline(width: 2, offset: 4, color: Color.srgb(0,0,1))
                    .slant(angle).hit()
            )
        }
        rt.srgbBlend = true
        return rt
    }

    @Test @MainActor func leaningOutlineAndBorder() throws {
        let rt = outlined(atanf(0.5))
        let frame = rt.renderFrame(at: 0)
        let boxes = frame.instances.filter { $0.params.y == KIND_RECT }
        try #require(boxes.count == 2)
        #expect(boxes.allSatisfy { abs($0.boxSlant - 0.5) < 1e-5 })
        let gx = 6 * (sqrtf(1.25) + 0.5)
        #expect(abs(boxes[1].rect.z - 200 - 2 * gx) < 1e-3)
        #expect(boxes[1].rect.w == 52)
        #expect(rt.contains("box", x: 120, y: 40))
        #expect(!rt.contains("box", x: 22, y: 22))
        #expect(rt.contains("box", x: 24, y: 58))
        for pixels in try images(frame) {
            func rgb(_ x: Int, _ y: Int) -> SIMD3<UInt8> {
                let i = (y * frame.width + x) * 4
                return SIMD3(pixels[i], pixels[i + 1], pixels[i + 2])
            }
            #expect(rgb(120, 40) == SIMD3(255, 0, 0))
            #expect(rgb(32, 40) == SIMD3(0, 255, 0))
            #expect(rgb(207, 40) == SIMD3(0, 255, 0))
            #expect(rgb(22, 22).x == 0)
            #expect(rgb(210, 40).x == 0)
        }
    }

    @Test @MainActor func signedAndInvalidSlants() throws {
        let original = outlined(0).renderFrame(at: 0).instances
        for angle: Float in [-0.0, .nan, .infinity, -.infinity, .pi / 2, -.pi / 2, 2] {
            #expect(outlined(angle).renderFrame(at: 0).instances == original)
        }
        let reversed = outlined(-atanf(0.5))
        _ = reversed.renderFrame(at: 0)
        #expect(reversed.contains("box", x: 24, y: 22))
        #expect(!reversed.contains("box", x: 24, y: 58))
    }

    @Test @MainActor func gradientAndSides() throws {
        let rt = Runtime(state: (), viewport: Vec2(150, 80), pixelScale: 1) { _, _ in
            el().size(150,80)
                .child(el().size(100, 40).linearGradient(angle: .pi / 2, stops: [
                    GradientStop(.black, at: 0), GradientStop(.white, at: 1)
                ]).slant(atanf(0.5)).borderSides(top: 3, color: .white))
                .child(el().size(100,40).radialGradient(inner: .white, outer: .black).slant(0.5))
        }
        let frame = rt.renderFrame(at: 0)
        let linear = try #require(frame.instances.first { $0.params.y == KIND_RADIAL && $0.uv.z == 0 })
        #expect(abs(linear.boxSlant - 0.5) < 0.0001)
        let radial = try #require(frame.instances.first { $0.params.y == KIND_RADIAL && $0.uv.z > 0 })
        #expect(radial.boxSlant == 0)
        #expect(frame.instances.contains { $0.params.y == KIND_RECT && $0.uv.x == 3 && $0.uv.w == 0 })
    }

    @MainActor
    private func shadow(_ outside: Bool, before: Bool = false, scale: Float = 1,
                        blur: Float = 8, slant: Float = 0, continuous: Bool = false) -> RenderFrame {
        let rt = Runtime(state: (), viewport: Vec2(160, 140), pixelScale: scale) { _, _ in
            let drop = Shadow(x: 0, y: 8, blur: blur, color: .black)
            let box: El<Void> = el().absolute(x: 20, y: 20).size(100, 60).rounded(10)
                .continuousCorners(continuous).slant(slant)
            return el().size(160,140).bg(.white)
                .child(before ? box.shadowOutside(outside).shadow(drop) : box.shadow(drop).shadowOutside(outside))
        }
        rt.srgbBlend = true
        return rt.renderFrame(at: 0)
    }

    @Test @MainActor func shadowHole() throws {
        let base = shadow(false)
        let punched = shadow(true)
        #expect(punched.instances == shadow(true, before: true).instances)
        #expect(base.instances.first { $0.params.y == KIND_SHADOW }?.uv == .zero)
        let sample = try #require(punched.instances.first { $0.params.y == KIND_SHADOW })
        #expect(sample.uv == SIMD4(0, -8, 100, 60))
        #expect(sample.radii.w == 10)
        let high = shadow(true, scale: 2, continuous: true)
        let second = try #require(high.instances.first { $0.params.y == KIND_SHADOW })
        #expect(second.radii.w == -20)
        #expect(second.uv == SIMD4(0, -16, 200, 120))
        #expect(shadow(true, slant: 0.2).instances.first { $0.params.y == KIND_SHADOW }?.uv == .zero)
        let original = try images(base)
        let outside = try images(punched)
        let crisp = try images(shadow(true, blur: 0))
        let inside = (60 * 160 + 70) * 4, below = (84 * 160 + 70) * 4
        for i in original.indices {
            #expect(original[i][inside] < 3)
            #expect(outside[i][inside] == 255)
            #expect(outside[i][below] == original[i][below])
            #expect(outside[i][below] < 100)
            #expect(crisp[i][inside] == 255)
            #expect(crisp[i][below] < 3)
        }
    }
}
