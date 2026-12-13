import RuneMotion
import RuneRef
import Testing
@testable import Rune

@Suite("CPU layer compositing and effect fallbacks", .serialized)
struct PaintFilterFallbackTests {
    let rect = SIMD4<Float>(4,4,12,12)
    let clip = SIMD4<Float>(0,0,20,20)

    private func sample(_ scene: CpuBootScene, x: Int = 10, y: Int = 10) throws -> SIMD4<UInt8> {
        var target = CpuBootTarget(width: scene.size.0, height: scene.size.1)
        _ = try CpuBoot.paint(scene, into: &target, threads: 1)
        let pixels = target.toRGBA8Tight()
        let i = 4 * (y * scene.size.0 + x)
        return SIMD4(pixels[i], pixels[i + 1], pixels[i + 2], pixels[i + 3])
    }

    @Test func allParentModes() throws {
        let red = RenderInstance(rect: clip, fill: [1,0,0,1], params: [0,KIND_RECT,0,1])
        let green = RenderInstance(rect: rect, fill: [0,1,0,1], params: [0,KIND_RECT,0,1])
        for mode in BlendMode.allCases {
            let marker = RenderInstance.beginLayer(bounds: rect, clip: clip).withBlendMode(mode)
            let expected = mode.blendPremulUnorm(src: green.fill, dst: red.fill) * 255
            for srgb in [true, false] {
                let scene = CpuBootScene(instances: [red, marker, green, .endLayer()], size: (20,20), srgbBlend: srgb)
                #expect(scene.needsGpu() == nil)
                #expect(try sample(scene) == SIMD4<UInt8>(expected))
            }
        }
    }

    @Test func gpuReasons() throws {
        let begin = RenderInstance.beginLayer(bounds: rect, clip: clip)
        let cases: [(Float, NeedsGpu)] = [
            (layerShaderParam, .elementShader), (layerMaskParam, .layerMask),
            (layerMotionBlurParam, .layerMotionBlur), (layerScrollFadeBlurParam, .scrollFadeBlur),
            (layerAffineParam, .rotatedLayer), (layerPerspectiveParam, .rotatedLayer)
        ]
        var mask = WebNeedsGpuLogMask()
        for (tag, expected) in cases {
            var marker = begin
            marker.params.w = tag
            marker.border.y = .pi / 2
            let s = CpuBootScene(instances: [.init(), marker, .endLayer()], size: (20,20))
            let why = try #require(s.needsGpuCause())
            #expect(why.reason == expected)
            #expect(why.instance == 1)
            #expect(expected.isDegradable)
            let first = mask.note(expected)
            let repeated = mask.note(expected)
            #expect(first == (tag != layerPerspectiveParam))
            #expect(!repeated)
        }
    }

    @Test func packedFallbackAndBorder() throws {
        let packed = RenderInstance.packEffectFallback(fill: Color.srgb(1,0,0), borderWidthPx: 2,
                                                        borderColor: Color.srgb(0,1,0))
        #expect(packed.packed == SIMD3(255, 65280, Float(0x00a5_ffff)))
        var slot = RenderInstance(rect: rect, fill: SIMD4(packed.packed, 0.5),
                                  border: [3,4,0,packed.width], params: [0,KIND_EFFECT,0,1],
                                  uv: [10,20,30,40], clip: clip)
        let box = try #require(slot.effectFallbackRect())
        #expect(box.fill == SIMD4(0.5,0,0,0.5))
        #expect(box.border == SIMD4(0,0.5,0,0.5))
        #expect(box.params == SIMD4(2,KIND_RECT,0,0.5))
        #expect(slot.effectMarkValue() == 0x0004_0003)
        #expect(slot.uv == SIMD4(10,20,30,40))
        let scene = CpuBootScene(instances: [slot], size: (20,20))
        let center = try sample(scene)
        let edge = try sample(scene, x: 4)
        #expect(center == SIMD4(128,0,0,255))
        #expect(edge == SIMD4(0,128,0,255))
        slot.border.z = 3
        #expect(slot.effectFallbackRect()?.boxSlant == 1)
        slot.fill.z = .nan
        #expect(slot.effectFallbackRect() == nil)
        slot.fill.z = 1
        #expect(slot.effectFallbackRect() == nil)
    }

    @Test @MainActor func effectFallbackBuilder() throws {
        let runtime = Runtime(state: (), viewport: Vec2(20, 20), pixelScale: 2) { _, _ in
            el().size(20,20).effectFallbackBorder(1.4, .white).effect(33)
                .effectData([1,2,3,4]).effectFallback(.black).slant(0.1)
        }
        let frame = runtime.renderFrame(at: 0)
        let marker = try #require(frame.instances.first { $0.params.y == KIND_EFFECT })
        let box = try #require(marker.effectFallbackRect())
        #expect(marker.effectMarkValue() == 33)
        #expect(marker.uv == SIMD4(1,2,3,4))
        #expect(box.params.x == 2)
        #expect(box.fill == SIMD4(0,0,0,1))
        #expect(box.border == SIMD4(1,1,1,1))
        #expect(box.boxSlant == marker.effectSlant)
    }

    @Test func filteredBackdropBothBlendSpaces() throws {
        let fill = RenderInstance(rect: clip, fill: [1,0,0,1], params: [0,KIND_RECT,0,1])
        let draw = BackdropFilterDraw(instance: 1, matrix: ColorMatrix(rows: [
            [0,0,0,0,0], [1,0,0,0,0], [0,0,0,0,0], [0,0,0,1,0]
        ]))
        let backdrop = RenderInstance(rect: rect, fill: [0,0,0,1], params: [3,KIND_BACKDROP_BLUR,1,1],
                                      uv: packU64ToFloat4(draw.stateHash))
        for srgb in [true, false] {
            var frame = RenderFrame(width: 20, height: 20, srgbBlend: srgb, instances: [fill,backdrop])
            frame.backdropFilters = [draw]
            let scene = CpuBootScene(frame: frame)
            #expect(try sample(scene) == SIMD4(0,255,0,255))
            #expect(try sample(scene, x: 2) == SIMD4(255,0,0,255))
        }
    }

    @Test func homographyOperations() throws {
        let a: [Float] = [1,0,100_000,0,1,100_000,0,0,1]
        let b: [Float] = [-1,0,0,0,2,0,0,0,1]
        let h = mulHomography3x3(a,b)
        #expect(h == [-1,0,100_000,0,2,100_000,0,0,1])
        let inv = try #require(invertHomography3x3(h))
        #expect(homographyBoundsF64([99990,100000,100000,100020], inv) == SIMD4(0,0,10,10))
        #expect(unturnPoint3x3(h, [99995,100006]) == SIMD2(5,3))
        let affine = perspectiveApproxAffine(h)
        #expect(unturnPoint2x3(affine, [99995,100006]) == SIMD2(5,3))
        #expect(invertAffine2x3(affine) == [-1,0,0,0.5,100_000,-50_000])
        #expect(invertAffine2x3([1,2,2,4,0,0]) == nil)
        #expect(perspectiveBounds(clip, [1,0,0,0,1,0,0,0,-1]) == .zero)
        let t = RenderLayerTransform.perspective(h)
        #expect(t.isFinite && !t.isSingular)
        #expect(t.toMatrix() == affine && t.toHomography() == h)
        #expect(t.hashBits().count == 10 && t.hashBits()[0] == 3)
        #expect(RenderLayerTransform.affine([1,-0.0,0,1,-0.0,0]).hashBits()
            == RenderLayerTransform.affine([1,0,0,1,0,0]).hashBits())
    }

    @Test func signedClipAndBlur() {
        let layer = RenderInstance.beginLayer(bounds: rect, clip: clip,
                                               spec: LayerSpec(blur: .infinity, clipRadius: 4, clipCurve: .continuous))
        #expect(layer.params.z == 64)
        #expect(unpackClipRadii(layer.fade.w) == SIMD4(repeating: -4))
        #expect(layerBlurSigma(.nan) == 0)
        #expect(layerBlurSigma(-5) == 0)
        #expect(MemoryLayout<LayerSpec>.stride == 16)
    }
}
