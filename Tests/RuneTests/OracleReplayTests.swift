import RuneRef
import Testing
@testable import Rune

@Suite("Production instance replay", .serialized)
struct OracleReplayTests {
    private let square = SIMD4<Float>(0, 0, 24, 24)

    private func capture(_ marker: RenderInstance) -> OracleScene {
        let paint = RenderInstance(rect: square, fill: SIMD4(1, 0, 0, 1))
        let primitives: [OraclePrimitive] = [
            .fromInstance(marker, node: 1, source: "begin"),
            .fromInstance(paint, node: 2, source: "paint"),
            .fromInstance(RenderInstance.endLayer(), node: 3, source: "end")
        ]
        return OracleScene(width: 24, height: 24, clear: [0, 0, 0, 1], primitives: primitives,
                           atlas: .init(width: 1, height: 1, data: [0]))
    }

    @Test func projectedMatricesKeepIndependentRoundedClip() throws {
        let begin = RenderInstance.beginLayer(bounds: square, clip: square,
                                              spec: .init(opacity: 0.75, clipRadius: 4, clipCurve: .continuous))
        for marker in [
            begin.affine([1, 0.25, -0.2, 1, 5, 9]),
            begin.perspective([1, 0.125, -5, -0.25, 1, 4, 0.005, -0.002, 1])
        ] {
            let scene = capture(marker)
            let p = scene.primitives[0]
            #expect(p.border == [marker.border.x, marker.border.y, marker.border.z, marker.border.w])
            #expect(p.clipRadii == [-4, -4, -4, -4])
            #expect(p.turn == nil)
            let frame = try RenderFrame(oracle: scene, glyphGeneration: 42)
            #expect(frame.instances[0] == marker)
            #expect(frame.glyphGeneration == 42)
        }
        let rotated = begin.turned(angle: 0.3, pivot: SIMD2(12, 12))
        let scene = capture(rotated)
        #expect(scene.primitives[0].turn == [0.3, 12, 12])
        #expect(scene.primitives[0].border == [-4, -4, -4, -4])
        #expect(scene.primitives[0].clipRadii == nil)
        #expect(try RenderFrame(oracle: scene).instances[0] == rotated)
    }

    @Test func continuousAndInvalidClipRadii() throws {
        for radius: Float in [8, -8, .nan] {
            let marker = RenderInstance.beginLayer(bounds: square, clip: square,
                                                   spec: .init(clipRadius: radius, clipCurve: .continuous))
            let scene = capture(marker)
            let expected: Float = radius == 8 ? -8 : 0
            #expect(scene.primitives[0].border == [Float](repeating: expected, count: 4))
            let replay = try RenderFrame(oracle: scene)
            #expect(replay.instances[0].fade.w == expected.bitPattern)
        }
    }

    @Test func glyphSelectorsAndFadeOrigins() throws {
        var p = RenderInstance(rect: square, radii: SIMD4(repeating: 3), fill: SIMD4(0.8, 0.8, 0.8, 1),
                               params: SIMD4(0.3, KIND_GLYPH, 4, 0.85), clip: square)
        p.fade = packFade(width: SIMD4(4, -8, 0, 16), origin: SIMD4(-2, -1, 24, 28), clip: square)
        p.roundClip(3)
        let captured = OraclePrimitive.fromInstance(p, node: 42, source: "glyph")
        let scene = OracleScene(width: 24, height: 24, clear: [0, 0, 0, 1], primitives: [captured],
                                atlas: .init(width: 1, height: 1, data: [255]))
        let replay = try RenderFrame(oracle: scene).instances[0]
        #expect(replay.radii == .zero)
        #expect(replay.params == SIMD4(0.3, KIND_GLYPH, 0, 0.85))
        #expect(replay.fade == p.fade)
    }

    @Test func continuousClipDifferential() throws {
        let renderer: OffscreenGPURenderer
        do { renderer = try OffscreenGPURenderer() }
        catch OffscreenRenderError.unavailable { return }
        let marker = RenderInstance.beginLayer(bounds: square, clip: square,
                                               spec: .init(clipRadius: 8, clipCurve: .continuous))
        let scene = capture(marker)
        var cpu = OracleFrame(width: scene.width, height: scene.height)
        cpu.render(scene)
        let gpu = try renderer.renderOffscreen(RenderFrame(oracle: scene))
        let diff = Oracle.compare(scene: scene, cpu: cpu, gpu: gpu.rgba, tolerance: 2)
        #expect(diff.outlierPixels == 0, "First difference \(String(describing: diff.first))")
    }
}
