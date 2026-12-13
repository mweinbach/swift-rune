import Testing
@testable import Rune

@Suite("Analytic shadow spans and clipped CPU edges")
struct CpuShadowSpanTests {
    private typealias Quad = SIMD4<Float>
    private let color: Quad = [0.19, 0.05, 0.41, 0.8]

    private func compare(_ i: RenderInstance, size: (Int, Int) = (137, 99),
                         srgb: Bool = true, sourceLocation: SourceLocation = #_sourceLocation) throws -> CpuBootReport {
        let scene = CpuBootScene(instances: [i], size: size, clear: .zero, srgbBlend: srgb)
        var target = CpuBootTarget(width: size.0, height: size.1)
        let report = try CpuBoot.paint(scene, into: &target, threads: 2)
        var expected = [UInt8](repeating: 0, count: target.pixels.count)
        let clip = CpuBootShade.Clip.of(i)
        let b = CpuBootBin.pixelBounds(i, width: Int32(size.0), height: Int32(size.1))
        expected.withUnsafeMutableBufferPointer { dst in
            for y in Int(b.y)..<Int(b.w) {
                for x in Int(b.x)..<Int(b.z) {
                    let p = SIMD2<Float>(Float(x) + 0.5, Float(y) + 0.5)
                    let c = CpuBootShade.boxes(i, kind: UInt32(i.params.y), p: p) * clip.alpha(p)
                    if c == .zero { continue }
                    let at = y * target.stride + x * 4
                    if srgb { CpuBootBlend.overRGBA(dst.baseAddress!, at: at, c: c) }
                    else { CpuBootBlend.overRGBALinear(dst.baseAddress!, at: at, c: c) }
                }
            }
        }
        if let byte = expected.indices.first(where: { expected[$0] != target.pixels[$0] }) {
            let x = (byte % target.stride) / 4, y = byte / target.stride
            Issue.record("Pixel (\(x), \(y)) byte \(byte % 4) was \(target.pixels[byte]), expected \(expected[byte]), \(i.params), \(i.radii)", sourceLocation: sourceLocation)
        }
        return report
    }

    @Test func negativeSpreadAndTranslatedBlurMatchFourSampleOracle() throws {
        let bounds: Quad = [8.25, 6.125, 119, 87]
        let cases: [(radii: Quad, spread: Float, sigma: Float, offset: SIMD2<Float>)] = [
            ([10, 10, 10, 10], 6, 4, [4, 6]),
            ([-9, -9, -9, -9], 0, 2, [1, 1]),
            ([-16, 12, 0, -4], -8, 0.3, [-4.125, 3.5]),
            ([3, -17, 0, 14], 67, 3, [2.125, 3]),
            ([0, 0, 0, 0], 4, 2, [0, 48]),
            ([4, 12, 0, 8], 3, 0.29, [1.5, -1.5]),
            ([12, 5, 16, 3], -4, 0, [1.125, -4.625])
        ]
        for c in cases {
            let inst = RenderInstance(rect: bounds, radii: c.radii, fill: color,
                params: [c.spread, KIND_INSET, c.sigma, 1], uv: [c.offset.x, c.offset.y, 0, 0])
            let report = try compare(inst)
            if c.spread > 60 || c.offset.y > 40 { #expect(report.spanPx > 0) }
        }
        let large = RenderInstance(rect: [0, 0, 192, 128], fill: color, params: [0, KIND_INSET, 2, 1])
        let report = try compare(large, size: (192, 128))
        #expect(report.shadedPx < 192 * 128 / 2)
        _ = try compare(large, size: (192, 128), srgb: false)
    }

    @Test func insetHoleAndRoundedContinuousCutoutsKeepFractionalEdges() throws {
        for hole: Float in [0, 13.25, -18] {
            for offset: Float in [0, -13.75, 27.5] {
                let i = RenderInstance(rect: [3.375, 2.5, 130.25, 87], radii: [5, 3, 8, hole], fill: color,
                    params: [0, KIND_SHADOW, 1.5, 1], uv: [offset, 13.125, 69, 49.25],
                    clip: [4.25, 1.125, 136.75, 91.25])
                let report = try compare(i)
                #expect(report.spanPx > 0)
            }
        }
    }

    @Test func zeroCoverageDashesAndDecorationsKeepIndependentSampling() throws {
        for style: Float in [0, 1, 2] {
            let i = RenderInstance(rect: [3.25, 5.125, 121, 37.5], radii: [-6, -8, -10, -12],
                fill: color, border: [0.45, 0.35, 0.11, 0.75], params: [1.25, KIND_DASHED, 0.5, 1],
                uv: [6, 3, 2, style], clip: [4.5, 7.25, 116.125, 44.5])
            _ = try compare(i)
        }
    }

    @Test func continuousCornersUseTheLongerReachOnAnAsymmetricMidpoint() {
        let corners = CpuBootBin.Solid(edges: [0, 0, 257, 33], radii: [-16, 0, -14, 0], inset: 0.5)
        let atMiddle = corners.span(at: 16.5)
        #expect(atMiddle.0 >= 24)
        #expect(atMiddle.1 < 237)
        #expect(corners.bands().0 > 24 && corners.bands().1 > 21)
    }
}
