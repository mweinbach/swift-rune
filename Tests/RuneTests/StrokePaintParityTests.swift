import Testing
@testable import Rune

@Suite("Stroke paint and reuse")
@MainActor
struct StrokePaintParityTests {
    @Test("The analytic segment path stays available for opaque solid round strokes")
    func analyticAndExpanded() {
        let points = [Vec2(4, 10), Vec2(40, 35), Vec2(60, 12)]
        let shape = Shape().strokeStyled(points, width: 3, style: StrokeStyle(), color: .white)
        let runtime = Runtime(state: shape, viewport: Vec2(80, 60), pixelScale: 1) { shape, _ in
            el().size(80, 60).shape(shape)
        }
        let frame = runtime.renderFrame(at: 0)
        #expect(frame.instances.filter { $0.params.y == KIND_SEGMENT }.count == 2)
        #expect(runtime.strokeMeshCache.count == 0)
        runtime.update { current, tx in
            current = Shape().strokeStyled(points, width: 3,
                style: StrokeStyle(cap: .square, join: .miter), color: .white.alpha(0.5))
            tx.instant()
        }
        let expanded = runtime.renderFrame(at: 1)
        let triangles = expanded.instances.filter { $0.params.y == KIND_TRIANGLE }
        #expect(!triangles.isEmpty)
        #expect(runtime.strokeMeshCache.count == 1)
        let scene = runtime.frame(at: 2)
        let reference = scene.primitives.filter { $0.kind == .triangle }
        #expect(reference.count == triangles.count)
        #expect(runtime.strokeMeshCache.hits >= 1)
        runtime.rest()
        #expect(runtime.strokeMeshCache.count == 0)
    }

    @Test("Dashed strokes share local vertices through translation and recoloring")
    func localMesh() throws {
        let style = StrokeStyle(cap: .square, join: .bevel, dashArray: [5, 4])
        let points = [Vec2(2, 5), Vec2(102, 5)]
        let op = try #require(Shape().strokeStyled(points, width: 0.25, style: style, color: .white).ops.first)
        let cache = StrokeMeshCache()
        let ink = SIMD4<Float>(0.8, 0.4, 0, 1)
        let a = try #require(op.strokeMesh(scale: 1, color: ink, k: SIMD2(1, 1), quantize: true, cache: cache))
        let b = try #require(op.strokeMesh(scale: 1, color: ink * 0.5, k: SIMD2(1, 1), quantize: true, cache: cache))
        #expect(a.mesh.vertices == b.mesh.vertices && !a.mesh.triangles.isEmpty)
        #expect(a.color == ink * 0.25 && b.color == ink * 0.125)
        #expect(cache.hits == 1 && cache.count == 1)
        let changed = try #require(op.strokeMesh(scale: 1, color: ink, k: SIMD2(2, 1), quantize: true, cache: cache))
        #expect(changed.mesh.vertices != a.mesh.vertices && cache.count == 2)
    }

    @Test("Paint mesh retention is bounded and keyed by the complete style")
    func retention() {
        let cache = StrokeMeshCache()
        let points = [Vec2(0, 0), Vec2(50, 0), Vec2(50, 50)]
        for i in 0...40 {
            let style = StrokeStyle(cap: .square, join: .miter, dashArray: [9, 4], dashOffset: Float(i))
            _ = cache.expand(points, closed: false, width: 2, style: style)
            #expect(cache.count <= 16 && cache.vertexCount <= 16_384)
        }
        #expect(cache.count == 16)
        #expect(cache.hits == 0)
        cache.clear()
        #expect(cache.count == 0 && cache.vertexCount == 0)
    }
}
