import Testing
@testable import RuneRef

@Suite("Reference gradient spans")
struct GradientStopParityTests {
    private let rect = SIMD4<Float>(12, 18, 40, 40)
    private let clip = SIMD4<Float>(0, 0, 100, 100)
    private let red = SIMD4<Float>(0.5, 0, 0, 0.5)
    private let blue = SIMD4<Float>(0, 0, 1, 1)
    private func span(_ uv: SIMD4<Float>, _ range: SIMD2<Float> = [0, 1]) -> Primitive {
        .multiGradientStop(rect: rect, radii: .zero, startColor: red, endColor: blue,
                           positions: range, uv: uv, clip: clip)
    }
    private func sample(_ primitive: Primitive, _ x: Float, _ y: Float) -> SIMD4<Float> {
        RefShader.evaluatePrimitive(primitive, fragCoord: SIMD2(x, y), glyphs: R8Atlas(),
                                    images: RGBA8Atlas(), srgbBlend: true)
    }

    @Test("Adjacent stop spans select exactly one premultiplied sample at the seam")
    func seam() {
        let uv: SIMD4<Float> = [0.025, 0, 0, 0]
        let low = span(uv, [0, 2.5]), high = span(uv, [2.5, 1])
        #expect(sample(low, 32, 38) == .zero)
        #expect(sample(high, 32, 38) == red)
        #expect(sample(low, 22, 38) == [0.25, 0, 0.5, 0.75])
        #expect(sample(high, 22, 38) == .zero)
        let hard = span(uv, [0.5, 0.5])
        #expect(sample(hard, 31, 38) == red)
        #expect(sample(hard, 32, 38) == blue)
    }

    @Test("Radial coordinates are rect-local while saved two-stop gradients retain absolute centers")
    func radial() {
        let radial = span([15, 20, 10, 5])
        #expect(sample(radial, 27, 38) == red)
        #expect(sample(radial, 32, 38) == [0.25, 0, 0.5, 0.75])
        #expect(sample(radial, 27, 43) == blue)
        let old = Primitive.radialGradient(rect: rect, innerColor: [1, 0, 0, 0.5], outerColor: blue,
                                           center: [27, 38], clip: clip)
        #expect(sample(old, 27, 38) == red)
        #expect(sample(old, 47, 38) == blue)
    }

    @Test("Conic rays rotate clockwise from the upward ray, including the center")
    func conic() {
        let wheel = span([20, 20, -1, 0])
        #expect(sample(wheel, 32, 38) == red)
        #expect(sample(wheel, 32, 28) == red)
        #expect(abs(sample(wheel, 42, 38).z - 0.25) < 0.0001)
        #expect(abs(sample(wheel, 32, 48).z - 0.5) < 0.0001)
        #expect(abs(sample(wheel, 22, 38).z - 0.75) < 0.0001)
        #expect(abs(sample(span([20, 20, -1, .pi]), 32, 28).z - 0.5) < 0.0001)
        let oracle = OraclePrimitive(
            node: 1, source: "conic", rect: [12, 18, 40, 40], radii: [0, 0, 0, 0],
            fill: [0.5, 0, 0, 0.5], border: [0, 0, 1, 1], params: [0, 11, 0.5, 1],
            uv: [20, 20, -1, 0], clip: oracleNoClip, fade: [0, 0, 0, 0]
        )
        let point = OracleShader.fragment(oracle, atlas: OracleAtlas(width: 1, height: 1, data: [0]), screen: (42, 38))
        #expect(abs(point.2 - 0.25) < 0.0001)
    }
}
