// crates/rune/src/runtime/paint/blend_mode_tests.rs
import Testing
@testable import Rune

@Suite("Derive the window clear from the first fully opaque rectangle")
struct GroundClearTests {
    let black: SIMD4<Float> = [0, 0, 0, 1]
    let color = Color(r: 0.08, g: 0.12, b: 0.18, a: 1)
    let red = Color(r: 1, g: 0, b: 0, a: 1)

    private func fixture(_ color: Color, scale: Float = 1, zoom: Float = 1,
                         size: Vec2 = Vec2(64, 48)) -> Runtime<Color> {
        Runtime(state: color, viewport: size, pixelScale: scale) { fill, cx in
            cx.zoom(zoom)
            return el().sizeFull().child(el().sizeFull().bg(fill)
                .child(el().absolute(x: 8, y: 8).size(32, 20).bg(Color.white.alpha(0.5))))
        }
    }

    @Test func wholeGroundUsesExactBlendLanesAtFractionalScalesAndZoom() throws {
        let entries: [(Bool, GpuTextureFormat, Float, Float)] = [
            (true, .bgra8Unorm, 1, 1), (true, .rgba8Unorm, 1.25, 1.1),
            (false, .bgra8UnormSrgb, 1, 1), (false, .rgba16Float, 1.25, 1.1)
        ]
        for (gamma, format, scale, zoom) in entries {
            let rt = fixture(color, scale: scale, zoom: zoom, size: Vec2(200, 120))
            rt.setSrgbBlend(gamma)
            let extent = SIMD2<Float>(200 * scale, 120 * scale)
            #expect(rt.clearColorFor(extent) == black)
            let frame = rt.renderFrame(at: 0)
            let first = try #require(frame.instances.first)
            let vp = SIMD2<UInt32>(UInt32(extent.x), UInt32(extent.y))
            let ground = try #require(groundOf(first, viewport: vp, srgbBlend: gamma))
            #expect(frame.clearColor == first.fill)
            #expect(rt.clearColorFor(extent) == first.fill)
            #expect(first.fill == color.simd4(srgb: gamma))
            let target = PassTarget(rendererFormat: format, passFormat: format, texFormat: format,
                                    viewport: vp, texSize: vp, plainTex: true)
            let n = frame.instances.count
            #expect(n >= 2)
            let range = clearedGroundRange(ground, srgbBlend: gamma, target: target,
                                            hasActiveSurfaces: false, vertexEntryIsVS: true,
                                            clear: SIMD4<Double>(frame.clearColor), range: 0..<n)
            #expect(range == 1..<n)
            rt.setSrgbBlend(!gamma)
            #expect(rt.clearColorFor(extent) == black)
            let next = rt.renderFrame(at: 1.0 / 60)
            #expect(next.clearColor == next.instances[0].fill)
            #expect(next.clearColor == color.simd4(srgb: !gamma))
        }
    }

    @Test func wideColorPreservesExtendedChannelsAndBothPaintersAgree() {
        let p3 = Color.p3(1, 0, 0)
        for gamma in [true, false] {
            let rt = fixture(p3)
            rt.setSrgbBlend(gamma)
            let frame = rt.renderFrame(at: 0)
            let expected = p3.simd4(srgb: gamma)
            #expect(expected.y < 0)
            #expect(frame.clearColor == expected)
            #expect(rt.clearColorFor([64, 48]) == expected)
            let reference = fixture(p3)
            reference.setSrgbBlend(gamma)
            let scene = reference.frame(at: 0)
            #expect(scene.clearColor == expected)
            #expect(reference.clearColorFor([64, 48]) == expected)
        }
    }

    @Test func onlySquareOpaqueGroundCanSupplyAnImplicitClear() {
        for index in 0..<4 {
            let rt = Runtime(state: index, viewport: Vec2(64, 48), pixelScale: 1) { i, _ in
                var child: El<Int> = el().sizeFull().bg(self.color)
                switch i {
                case 0: child = child.size(32, 24)
                case 1: child = child.radius(10)
                case 2: child = child.border(1, .white)
                default: child = child.bg(self.color.alpha(0.5))
                }
                return el().sizeFull().child(child)
            }
            #expect(rt.renderFrame(at: 0).clearColor == black, "case \(index)")
            #expect(rt.clearColorFor([64, 48]) == black)
        }
        let transparent = fixture(color)
        transparent.setTransparent(true)
        #expect(transparent.renderFrame(at: 0).clearColor == .zero)
        #expect(transparent.clearColorFor([64, 48]) == .zero)
        let explicit = fixture(color)
        explicit.clearColor = .black
        #expect(explicit.renderFrame(at: 0).clearColor == black)
        explicit.clearColor = Color.white.alpha(0.5)
        let authored = explicit.renderFrame(at: 0.01)
        #expect(authored.clearColor == Color.white.alpha(0.5).premulSRGB())
        #expect(explicit.clearColorFor([64, 48]) == authored.clearColor)
    }

    private func cpu(_ frame: RenderFrame) throws -> [UInt8] {
        var target = CpuBootTarget(width: frame.width, height: frame.height)
        _ = try CpuBoot.paint(CpuBootScene(frame: frame), into: &target, threads: 1)
        return target.toRGBA8Tight()
    }

    @Test func largerDrawableKeepsUncoveredPixelsAtRootClear() throws {
        for gamma in [true, false] {
            let rt = fixture(red)
            rt.setSrgbBlend(gamma)
            let frame = rt.renderFrame(at: 0)
            #expect(rt.clearColorFor([64, 48]) == red.simd4(srgb: gamma))
            #expect(rt.clearColorFor([64.49, 48]) == frame.clearColor)
            for target: SIMD2<Float> in [[80, 48], [64, 64], [0, 48], [.nan, 48], [64, .infinity], [1e7, 2]] {
                #expect(rt.clearColorFor(target) == black)
            }
            var large = rt.frameForTarget(frame, width: 80, height: 48)
            #expect(large.clearColor == black)
            #expect(frame.clearColor != black)
            guard gamma else { continue }
            large.width = 80
            let bytes = try cpu(large)
            let inside = (24 * 80 + 48) * 4, outside = (24 * 80 + 70) * 4
            #expect(Array(bytes[inside..<(inside + 4)]) == [255, 0, 0, 255])
            #expect(Array(bytes[outside..<(outside + 4)]) == [0, 0, 0, 255])
            var plain = frame
            plain.clearColor = black
            #expect(try cpu(plain) == cpu(frame))
            plain.clearColor = .zero
            #expect(rt.frameForTarget(plain, width: 80, height: 48).clearColor == .zero)
        }
    }
}
