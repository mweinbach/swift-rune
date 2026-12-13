#if os(Linux) || os(Windows)
import RuneRef
import Testing
@testable import Rune

@Suite("Offscreen CPU handover preparation")
struct GPUWarmFrameTests {
    private let bounds = SIMD4<Float>(0, 0, 39, 24)

    private func source(_ srgb: Bool) -> RenderFrame {
        let image = RenderInstance(rect: bounds, fill: SIMD4(0.2, 0.1, 0, 0.2), params: SIMD4(5, KIND_IMAGE, 0, 0))
        let fx = RenderInstance(rect: bounds, fill: SIMD4(0.8, 0, 1, 0.75),
            border: SIMD4(1, 0, 0.2, 2), params: SIMD4(0, KIND_EFFECT, 0, 1),
            uv: SIMD4(Float(bitPattern: 0x7fc0_0001), 0, 0, 0))
        let glyph = RenderInstance(rect: bounds, radii: SIMD4(0, 0, 0, 3), params: SIMD4(0, KIND_GLYPH, 8, 0))
        return RenderFrame(width: 39, height: 24, srgbBlend: srgb,
            instances: [.beginLayer(bounds: bounds, clip: bounds, spec: .init(opacity: 0.6, blur: 1)),
                         image, fx, glyph, .endLayer()])
    }

    @Test func replacesAppDataAndKeepsTheLatestGeometry() throws {
        let latest = LatestGPUWarmFrame()
        latest.offer(RenderFrame(width: 1024, height: 1024))
        let raw = source(true)
        latest.offer(raw)
        let warm = try #require(latest.take()).scrubbed()
        #expect(latest.take() == nil)
        #expect(warm.width == 39 && warm.height == 24 && warm.srgbBlend)
        #expect(warm.clearColor == .zero)
        #expect(warm.instances[0] == raw.instances[0])
        #expect(warm.instances[1].params.y == KIND_RECT)
        #expect(warm.instances[2].params.y == KIND_RECT)
        #expect(warm.instances[2].fill == SIMD4(0, 0, 0, 0.75))
        #expect(warm.instances[2].border == .zero && warm.instances[2].uv == .zero)
        #expect(warm.instances[3].params.z == 0 && warm.instances[3].radii.w == 0)
        #expect(warm.instances.last == .endLayer())
        #expect(raw.instances[1].params.y == KIND_IMAGE && raw.instances[2].uv.x.isNaN)
        #expect(raw.instances[3].params.z == 8)
        #expect(warm.surfaces.isEmpty && warm.marks.isEmpty)
    }

    #if canImport(CRuneOffscreenGL)
    @Test(arguments: [false, true]) @MainActor
    func offscreenPassWaitsAndCannotLeaveStaleSwapContents(srgb: Bool) throws {
        try withTestGLTarget { renderer, capture in
            let frame = try capture(39, 24) {
                try renderer.warmWindowFrame(GPUWarmFrame(source(srgb)))
                #expect(renderer.layerStats().cachedLayers == 0)
                let scene = RenderFrame(width: 39, height: 24, srgbBlend: srgb, clearColor: SIMD4(0, 1, 0, 1))
                try renderer.draw(scene)
            }
            for i in stride(from: 0, to: frame.rgba.count, by: 4) {
                #expect(frame.rgba[i..<i + 4].elementsEqual([0, 255, 0, 255]))
            }
        }
    }
    #endif
}
#endif
