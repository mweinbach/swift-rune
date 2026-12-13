import Foundation
import Testing
@testable import Rune

@Suite("Video grading reference evaluator")
struct GradeCPUTests {
    private func near(_ actual: SIMD3<Float>, _ expected: SIMD3<Float>, _ tolerance: Float = 1e-5) -> Bool {
        (0..<3).allSatisfy { abs(expected[$0] - actual[$0]) < tolerance }
    }

    @Test func primaryControlsAndSignedGamma() {
        let src: SIMD3<Float> = [0.25, 0.5, 0.75]
        #expect(evalPrimary(src, params: .identity) == src)
        #expect(evalPrimary(src, params: .identity.withExposure(1)) == [0.5, 1, 1.5])
        #expect(near(evalPrimary(src, params: .identity.withSaturation(0)), SIMD3(repeating: 0.4649)))
        let warm = evalPrimary(SIMD3(repeating: 0.5), params: .identity.withTemperature(0.5))
        #expect(warm.x > 0.5 && warm.y == 0.5 && warm.z < 0.5)
        let grey = SIMD3<Float>(repeating: DEFAULT_CONTRAST_PIVOT)
        #expect(near(evalPrimary(grey, params: .identity.withContrast(1.8)), grey))
        #expect(near(evalPrimary([-0.25, 0.25, 4], params: .identity.withGamma([2, 2, 2])), [-0.5, 0.5, 2]))
        #expect(!PrimaryGrade(exposure: .nan).isIdentity)
        #expect(evalPrimary(src, params: .init(exposure: .nan, contrast: .infinity, saturation: -.infinity)) == src)
        #expect(PrimaryGrade(pivot: 42).isIdentity)
        #expect(PrimaryGrade(tint: 9e-7).isIdentity)
    }

    @Test func cdlClampsBeforePower() {
        let cdl = ASCCDL.identity.withSlope([1.2, 1, 0.8]).withOffset([0.05, -0.5, 0.1]).withPower([1.5, 2, 0.5])
        let rgb = evalCDL([0.5, 0.2, 0.4], params: cdl)
        #expect(near(rgb, [powf(0.65, 1.5), 0, sqrtf(0.42)]))
        #expect(evalCDL([-1, 0, 2], params: .identity) == [-1, 0, 2])
    }

    @Test func invalidChannelsAndCoordinatesFollowPixelMath() {
        let grain = evalGrainPixel([0.75, .nan, 0.25], px: 16, py: 2, params: FilmGrain(amount: 0.5))
        #expect(grain.x.isNaN && grain.y.isNaN && grain.z.isNaN)
        let feathered = evalWipePixel(primary: .zero, secondary: .one, uv: [.nan, 0.25],
                                      params: WipeComposite(mode: .vertical, feather: 0.1))
        #expect(feathered.x.isNaN && feathered.w.isNaN)
        let a: SIMD4<Float> = [1, 0.3, 0.5, .nan]
        let b: SIMD4<Float> = [1, 0.3, 0.5, 0.4]
        let difference = WipeComposite(mode: .difference)
        #expect(evalWipePixel(primary: a, secondary: b, uv: .zero, params: difference).w == 0.4)
        #expect(evalWipePixel(primary: b, secondary: a, uv: .zero, params: difference).w == 0.4)
    }

    @Test func grainSeedColorAndEnvelope() {
        let mid = SIMD3<Float>(repeating: 0.5)
        let mono = FilmGrain(amount: 0.8, seed: 42)
        let value = evalGrainPixel(mid, px: 10, py: 20, params: mono)
        #expect(value == evalGrainPixel(mid, px: 10, py: 20, params: mono))
        #expect(value.x == value.y && value.y == value.z)
        #expect(value != evalGrainPixel(mid, px: 10, py: 20, params: mono.withSeed(43)))
        #expect(evalGrainPixel(.zero, px: 7, py: 9, params: mono.withRoughness(0)) == .zero)
        let color = evalGrainPixel(mid, px: 10, py: 20, params: mono.withMonochrome(false))
        #expect(near(color, [0.5004574, 0.4765185, 0.5208944], 1e-6))
        #expect(value == evalGrainPixel(mid, px: 20, py: 41, params: mono.withSize(2)))
        let edge = evalGrainPixel(mid, px: .max, py: .max, params: mono.withSize(0))
        #expect(edge.x.isFinite && edge.y.isFinite && edge.z.isFinite)
    }

    @Test func gaussianPreservesConstantsAndConservesEnergy() throws {
        let solid = try RGBAImageF32.solid(width: 16, height: 16, rgba: [0.3, 0.6, 0.9, 1])
        let blur = evalBlurSeparable(solid, params: .init(radius: 2.5))
        for pixel in blur.pixels {
            #expect(near(SIMD3(pixel.x, pixel.y, pixel.z), [0.3, 0.6, 0.9]))
            #expect(abs(pixel.w - 1) < 1e-5)
        }
        var impulse = try RGBAImageF32.solid(width: 21, height: 21, rgba: [0, 0, 0, 1])
        impulse.pixels[10 * 21 + 10] = [1, 0, 0, 1]
        let field = evalBlurSeparable(impulse, params: .init(radius: 1.5))
        #expect(abs(field.pixels.reduce(0) { $0 + $1.x } - 1) < 1e-3)
        let left = field.pixel(x: 8, y: 10).x
        #expect(left < field.pixel(x: 10, y: 10).x)
        for p: SIMD2<UInt32> in [[12, 10], [10, 8], [10, 12]] {
            #expect(abs(left - field.pixel(x: p.x, y: p.y).x) < 1e-6)
        }
    }

    @Test func separableMatchesIndependentClampedTapReference() throws {
        for (w, h) in [(1, 1), (1, 9), (8, 3), (10, 16)] {
            let values = (0..<(w * h)).map { i in SIMD4<Float>(Float(i % 11) / 7, Float(i % 5), -0.75, Float(i % 3) / 2) }
            let src = try RGBAImageF32(width: UInt32(w), height: UInt32(h), pixels: values)
            for radius: Float in [0.25, 1.75, 9, 45] {
                let sigma = min(radius, 32)
                let k = min(Int(ceilf(2.5 * sigma)), 32)
                var reference = values
                for axis in 0...1 {
                    let input = reference
                    for y in 0..<h {
                        for x in 0..<w {
                            var sum = SIMD4<Float>.zero, weight: Float = 0
                            for i in -k...k {
                                let px = min(w - 1, max(0, x + (axis == 0 ? i : 0)))
                                let py = min(h - 1, max(0, y + (axis == 1 ? i : 0)))
                                let f = expf(-Float(i * i) / (2 * sigma * sigma))
                                sum += input[py * w + px] * f
                                weight += f
                            }
                            reference[y * w + x] = sum / weight
                        }
                    }
                }
                let actual = evalBlurSeparable(src, params: .init(radius: radius))
                let largest = zip(actual.pixels, reference).reduce(Float(0)) { previous, pair in
                    let delta = pair.0 - pair.1
                    return max(previous, abs(delta.x), abs(delta.y), abs(delta.z), abs(delta.w))
                }
                #expect(largest < 2e-6)
            }
        }
    }

    @Test func precomputedBlurMatchesScalarTapsBitForBit() throws {
        // Compute the Gaussian independently at each tap in the same order as
        // rune-media's f32 oracle, including its reciprocal normalization.
        let cases: [(Int, Int, Float)] = [(1, 1, 2), (2, 5, 4), (7, 2, 3.5), (17, 11, 6.25)]
        for (width, height, radius) in cases {
            let pixels = (0..<(width * height)).map { index -> SIMD4<Float> in
                let f = Float(index)
                return SIMD4(sinf(f * 0.37) * 1.5, cosf(f * 0.71) * 0.8 + 0.4,
                             Float(index % 7) * 0.25 - 0.2, Float(index % 5) * 0.2)
            }
            let source = try RGBAImageF32(width: UInt32(width), height: UInt32(height), pixels: pixels)
            let blur = PreviewBlur(radius: radius)
            let (sigma, extent) = blur.kernelParams
            let inverse = 0.5 / (sigma * sigma)
            var reference = pixels
            for horizontal in [true, false] {
                let input = reference
                for y in 0..<height {
                    for x in 0..<width {
                        var total: Float = 0
                        var sum = SIMD4<Float>.zero
                        for offset in -extent...extent {
                            let f = Float(offset)
                            let weight = expf(-(f * f) * inverse)
                            let sx = horizontal ? min(width - 1, max(0, x + offset)) : x
                            let sy = horizontal ? y : min(height - 1, max(0, y + offset))
                            let tap = input[sy * width + sx]
                            for c in 0..<4 { sum[c] += tap[c] * weight }
                            total += weight
                        }
                        let norm = 1 / max(total, 1e-6)
                        for c in 0..<4 { reference[y * width + x][c] = sum[c] * norm }
                    }
                }
            }
            let output = evalBlurSeparable(source, params: blur)
            #expect(output.pixels.count == reference.count)
            for (pixel, expected) in zip(output.pixels, reference) {
                for c in 0..<4 { #expect(pixel[c].bitPattern == expected[c].bitPattern) }
            }
        }
    }

    @Test func wipeModesDividerAndSwapping() {
        let a: SIMD4<Float> = [1, 0, 0, 1], b: SIMD4<Float> = [0, 0, 1, 1]
        func pixel(_ uv: SIMD2<Float>, _ params: WipeComposite) -> SIMD4<Float> {
            evalWipePixel(primary: a, secondary: b, uv: uv, params: params)
        }
        let boundary = WipeComposite.vertical(0.5)
        #expect(pixel([0.25, 0.5], boundary) == a)
        #expect(pixel([0.75, 0.5], boundary) == b)
        #expect(pixel([0.25, 0.5], boundary.withSwapAB(true)) == b)
        #expect(pixel([0.75, 0.5], boundary.withSwapAB(true)) == a)
        #expect(pixel([0.5, 0.2], .horizontal(0.4)) == a)
        #expect(pixel([0.5, 0.8], .horizontal(0.4)) == b)
        #expect(pixel([0.5, 0.8], .diagonal(0.5, angleRad: .pi / 4)) == b)
        #expect(pixel([0.5, 0.5], boundary.withFeather(0.2)) == [0.5, 0, 0.5, 1])
        #expect(pixel([0.5, 0.5], boundary.withDivider(width: 0.04, color: [0, 1, 0, 1])) == [0, 1, 0, 1])
        #expect(pixel([0.1, 0.9], .blend(0.25)) == [0.75, 0, 0.25, 1])
        #expect(pixel([0.5, 0.5], .difference(2)) == [2, 0, 2, 1])
    }

    @Test func orderedChainIdentityAndInputValidation() throws {
        let src = try RGBAImageF32.solid(width: 4, height: 4, rgba: [0.25, 0.4, 0.6, 0.375])
        let lut = try LUT3D.identity(size: 5)
        let empty = GradeChain().withPrimary(.identity).withCDL(.identity).withLUT(.init(lut, intensity: 0))
            .withGrain(.identity).withBlur(.identity).withWipe(.blend(0)).withCustom(CustomPass("").withEnabled(false))
        #expect(empty.isIdentity && empty.totalGPUPasses == 0 && !empty.usesSecondary)
        #expect(try evaluateChain(primary: src, chain: empty) == src)
        let p = PrimaryGrade(exposure: 1), c = ASCCDL(offset: SIMD3(repeating: 0.2))
        let ab = try evaluateChain(primary: src, chain: .init().withPrimary(p).withCDL(c))
        let ba = try evaluateChain(primary: src, chain: .init().withCDL(c).withPrimary(p))
        #expect(abs(ab.pixels[0].x - 0.7) < 1e-5 && abs(ba.pixels[0].x - 0.9) < 1e-5)
        #expect(ab.pixels[0].w == src.pixels[0].w && ba.pixels[0].w == src.pixels[0].w)
        let half = LUTStage(lut).withIntensity(0.5).withInterpolation(.trilinear)
        #expect(near(evalLUT([0.3, 0.6, 0.9], stage: half), [0.3, 0.6, 0.9]))
        let chain = GradeChain().withWipe(.vertical(0.5)).withBlur(.init(radius: 1)).withLUT(half)
        #expect(chain.usesSecondary && chain.totalGPUPasses == 4)
        #expect(throws: GradeError.missingSecondaryInput) { try evaluateChain(primary: src, chain: chain) }
        let other = try RGBAImageF32.solid(width: 4, height: 5, rgba: .one)
        #expect(throws: GradeError.dimensionMismatch(expected: [4, 4], actual: [4, 5])) {
            try evaluateChain(primary: src, secondary: other, chain: chain)
        }
        #expect(throws: GradeError.unsupportedOnCPU("custom WGSL stage")) {
            try evaluateChain(primary: src, chain: .init().withCustom(.init("fn grade_custom() {}")))
        }
        #expect(throws: GradeError.zeroDimensions) { try RGBAImageF32(width: 1, height: 0, pixels: []) }
        #expect(throws: GradeError.self) { try RGBAImageF32.solid(width: .max, height: .max, rgba: .zero) }
        #expect(throws: GradeError.self) { try RGBAImageF32(width: 4, height: 2, pixels: [.zero]) }
    }

    @Test func fixedUniformLayoutAndVariantKeys() {
        #expect(MemoryLayout<GradeUniforms>.stride == 80)
        #expect(MemoryLayout<GradeUniforms>.offset(of: \.u0) == 64)
        let a = CustomPass("fn test").withDefine("BETA", "0.5").withDefine("ALPHA", "2.0")
        let b = CustomPass("fn test").withDefine("ALPHA", "2.0").withDefine("BETA", "0.5").withParams([.one])
        #expect(a.shaderHash == 0x1161_fc78_f742_4b1b && b.shaderHash == a.shaderHash)
        #expect(a.variantHash == 0x8f63_c6f8_94bb_792a && b.variantHash == a.variantHash)
        #expect(GradeUniforms.custom(b).v0 == .one && GradeUniforms.custom(b).v1 == .zero)
        #expect(a.params.count == 4 && b.params.count == 4)
    }
}
