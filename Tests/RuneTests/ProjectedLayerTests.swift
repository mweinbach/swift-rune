import Testing
import RuneMotion
import RuneRef
@testable import Rune

@Suite("Projected subtrees and parent blend modes", .serialized)
struct ProjectedLayerTests {
    @Test func emptyProjectedScopesFoldButTransformedContentsKeepTheirLayer() {
        let bounds = SIMD4<Float>(0, 0, 10, 10)
        let group = RenderInstance.beginLayer(bounds: bounds, clip: NO_CLIP)
        var surfaces: [SurfaceDraw] = []
        for scope in [group.affine([1, 0.5, 0, 1, 3, 2]), group.perspective([1, 0.3, 3, 0, 1, 2, 0.02, 0, 1])] {
            var items = [scope]
            var marks: [UInt32] = [42]
            foldEndLayer(instances: &items, surfaces: &surfaces, marks: &marks, start: 0, surfaceStart: 0)
            #expect(items.isEmpty && marks.isEmpty)
            items = [scope, RenderInstance(rect: bounds)]
            marks = [42, 69]
            foldEndLayer(instances: &items, surfaces: &surfaces, marks: &marks, start: 0, surfaceStart: 0)
            #expect(items.count == 3 && items.last?.params.y == KIND_LAYER_END)
            #expect(marks == [42, 69, 42])
        }
    }

    @Test("Affine coefficients, opacity and parent blend state occupy independent lanes")
    func marker() throws {
        let base = RenderInstance.beginLayer(
            bounds: SIMD4(1, 3, 4, 5), clip: NO_CLIP,
            spec: LayerSpec(opacity: 0.7, blend: .plusLighter)
        )
        let m: [Float] = [1, 0.5, 0, -2, 30, 40]
        var marker = base.affine(m).withBlendMode(.screen)
        #expect(marker.isAffineLayer)
        #expect(marker.layerBlend == .plusLighter)
        #expect(marker.layerBlendMode == .screen)
        #expect(marker.layerTransform == .affine(m))
        let matrix = try #require(marker.layerTransform)
        #expect(matrix.project(SIMD2(2, 4)) == SIMD2(34, 32))
        #expect(matrix.bounds(SIMD4(0, 0, 10, 20)) == SIMD4(30, 0, 50, 40))
        marker.translate(dx: -1, dy: 2)
        #expect(marker.layerTransform?.project(SIMD2(1, 6)) == SIMD2(33, 34))
        #expect(!marker.isPerspectiveLayer)
        #expect(MemoryLayout<RenderInstance>.stride == 128)
        #expect(MemoryLayout<ProjectedLayerUniforms>.stride == 11 * 16)
    }

    @Test("Perspective projection preserves the local pivot on translation and does not scale W with opacity")
    func perspectiveMarker() throws {
        let h: [Float] = [1, 0, 20, 0, 1, 1, 0.01, 0, 1]
        var marker = RenderInstance.beginLayer(bounds: SIMD4(0, 0, 10, 10), clip: NO_CLIP).perspective(h)
        marker.scaleOpacity(0.5)
        #expect(marker.fill == SIMD4(0.01, 0, 1, 0.5))
        #expect(marker.layerTransform == .perspective(h))
        let first = try #require(marker.layerTransform?.project(SIMD2(5, 3)))
        marker.translate(dx: 8, dy: -9)
        let second = try #require(marker.layerTransform?.project(SIMD2(13, -6)))
        #expect(abs(first.x + 8 - second.x) < 1e-4)
        #expect(abs(first.y - 9 - second.y) < 1e-4)
        let point = try #require(marker.layerTransform?.unproject(second))
        #expect(abs(point.x - 13) < 1e-4)
        #expect(abs(point.y + 6) < 1e-4)
        #expect(RenderLayerTransform.affine([1,2,2,4,0,0]).isSingular)
        #expect(RenderLayerTransform.perspective(Array(repeating: 0, count: 9)).isSingular)
        #expect(homographyJacobian2x2(h, at: .zero) == SIMD4(1 - Double(h[6]) * 20, 0, -Double(h[6]), 1))
    }

    @Test("The runtime emits world-space matrices and hit testing uses the same inverse")
    @MainActor
    func runtime() throws {
        let runtime = Runtime(state: (), viewport: Vec2(200, 100), pixelScale: 2) { _, _ in
            el().size(200, 100)
                .child(el().key("scale").absolute(x: 40, y: 20).size(20, 20)
                    .scaleXY(2, 0.5).bg(Color.srgb(1, 0, 0)).hit())
                .child(el().key("turn").absolute(x: 90, y: 30).size(30, 30)
                    .rotateY(0.5).perspective(100).bg(Color.srgb(0, 1, 0)).hit())
                .child(el().key("flat").absolute(x: 150, y: 30).size(20, 20)
                    .scaleXY(1, 0).bg(Color.srgb(0, 0, 1)).hit())
        }
        let frame = runtime.renderFrame(at: 0)
        let affine = try #require(frame.instances.first { $0.isAffineLayer })
        let projected = try #require(frame.instances.first { $0.isPerspectiveLayer })
        #expect(frame.instances.filter(\.isAffineLayer).count == 1)
        #expect(affine.layerTransform?.project(SIMD2(80, 40)) == SIMD2(60, 50))
        let center = try #require(projected.layerTransform?.project(SIMD2(210, 90)))
        #expect(abs(center.x - 210) < 1e-3 && abs(center.y - 90) < 1e-3)
        #expect(runtime.contains("scale", x: 34, y: 29))
        #expect(!runtime.contains("scale", x: 43, y: 22))
        #expect(runtime.contains("turn", x: 105, y: 45))
        #expect(!runtime.contains("flat", x: 160, y: 40))
    }

    @Test("GPU clips and projects sources outside the viewport and applies each blend mode independently")
    func gpu() throws {
        let renderer: OffscreenGPURenderer
        do { renderer = try OffscreenGPURenderer() }
        catch OffscreenRenderError.unavailable { return }
        let red = SIMD4<Float>(1, 0, 0, 1), green = SIMD4<Float>(0, 1, 0, 1)
        var stream: [RenderInstance] = []
        func group(_ rect: SIMD4<Float>, _ color: SIMD4<Float>, _ marker: RenderInstance) {
            stream.append(marker)
            stream.append(RenderInstance(rect: rect, fill: color))
            stream.append(.endLayer())
        }
        let a = SIMD4<Float>(-10, 2, 4, 6), b = SIMD4<Float>(0, 0, 10, 10)
        group(a, red, .beginLayer(bounds: a, clip: NO_CLIP).affine([2,0,0,1,24,0]))
        group(b, green, .beginLayer(bounds: b, clip: NO_CLIP).perspective([1,0,20,0,1,1,0.01,0,1]))
        let frame = try renderer.renderOffscreen(RenderFrame(width: 64, height: 32, srgbBlend: true, instances: stream))
        #expect(frame.pixel(x: 5, y: 5) == SIMD4(255, 0, 0, 255))
        #expect(frame.pixel(x: 22, y: 5) == SIMD4(0, 255, 0, 255))
        #expect(frame.pixel(x: 29, y: 5) == SIMD4(0, 0, 0, 255))
        stream = [RenderInstance(rect: SIMD4(0,0,72,32), fill: red)]
        for mode in BlendMode.allCases {
            let rect = SIMD4<Float>(Float(mode.rawValue) * 6 + 1, 2, 4, 8)
            group(rect, green, .beginLayer(bounds: rect, clip: NO_CLIP).withBlendMode(mode))
        }
        let mixed = try renderer.renderOffscreen(RenderFrame(width: 72, height: 32, srgbBlend: true, instances: stream))
        let expected: [SIMD4<UInt8>] = [
            .init(0,255,0,255), .init(255,255,0,255), .init(0,0,0,255), .init(255,255,0,255), .init(0,0,0,255),
            .init(255,255,0,255), .init(255,0,0,255), .init(0,255,0,255), .zero, .zero,
            .init(0,255,0,255), .init(255,0,0,255),
        ]
        for (i, value) in expected.enumerated() {
            #expect(mixed.pixel(x: 6*i+3, y: 5) == value)
        }
    }
}
