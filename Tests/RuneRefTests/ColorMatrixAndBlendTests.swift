import Foundation
import Testing
@testable import RuneRef

@Suite("Premultiplied blending and CSS color matrices")
struct ColorMatrixAndBlendTests {
    @Test func compositionAndSerialization() {
        let a = ColorMatrix.brightness(1.4).then(.contrast(0.8))
        let b = ColorMatrix.saturate(1.3).then(.hueRotateDeg(30))
        let combined = a.then(b)
        #expect(ColorMatrix(rows: combined.toRows()) == combined)
        #expect(ColorMatrix(combined.toArray()) == combined)
        let input = SIMD4<Float>(0.1, 0.25, 0.7, 0.5)
        let expected = b.applySRGBUnclamped(a.applySRGBUnclamped(input))
        let actual = combined.applySRGBUnclamped(input)
        for i in 0..<4 { #expect(abs(actual[i] - expected[i]) < 0.00001) }
        #expect(ColorMatrix.identity.then(combined) == combined)
        #expect(combined.mix(.identity, t: 1).isIdentity)
    }

    @Test func filterAlphaAndStorage() {
        let c = SIMD4<Float>(0.12, 0.18, 0.24, 0.3)
        let inverse = ColorMatrix.invert(1)
        let premul = inverse.applyPremul(c, srgb: true)
        #expect(abs(premul.x - 0.18) < 0.00001)
        #expect(abs(premul.y - 0.12) < 0.00001)
        #expect(abs(premul.z - 0.06) < 0.00001)
        #expect(premul.w == c.w)
        #expect(inverse.applyPremul(.zero, srgb: true) == .zero)
        var bgra: [UInt8] = [25, 50, 75, 100]
        inverse.applyBGRAPremul8(&bgra)
        #expect(bgra == [75, 50, 25, 100])
        var rgba: [UInt8] = [25, 50, 75, 100]
        inverse.applyRGBA8(&rgba)
        #expect(rgba == [230, 205, 180, 100])
        let mono = ColorMatrix.grayscale(1).applySRGB(c)
        #expect(abs(mono.x - mono.y) < 1e-6 && abs(mono.x - mono.z) < 1e-6)
        #expect(ColorMatrix.opacity(0.5).applySRGB(c).w == 0.15)
        #expect(ColorMatrix.sepia(0).isIdentity && ColorMatrix.invert(0).isIdentity)
    }

    @Test func hardwareBlendEquations() {
        let s = SIMD4<Float>(0.25, 0.125, 0, 0.5)
        let d = SIMD4<Float>(0, 0.25, 0.5, 0.75)
        let expected: [(BlendMode, SIMD4<Float>)] = [
            (.normal, SIMD4(0.25, 0.25, 0.25, 0.875)),
            (.plusLighter, SIMD4(0.25, 0.375, 0.5, 1.25)),
            (.multiply, SIMD4(0, 0.15625, 0.25, 0.875)),
            (.screen, SIMD4(0.25, 0.34375, 0.5, 0.875)),
            (.darken, SIMD4(0, 0.125, 0, 0.875)),
            (.lighten, SIMD4(0.25, 0.25, 0.5, 0.875)),
            (.dstOver, SIMD4(0.0625, 0.28125, 0.5, 0.875)),
            (.srcAtop, SIMD4(0.1875, 0.21875, 0.25, 0.75)),
            (.dstOut, SIMD4(0, 0.125, 0.25, 0.375)),
            (.xor, SIMD4(0.0625, 0.15625, 0.25, 0.5)),
            (.srcIn, SIMD4(0.1875, 0.09375, 0, 0.375)),
            (.dstIn, SIMD4(0, 0.125, 0.25, 0.375))
        ]
        #expect(expected.count == BlendMode.allCases.count)
        for (mode, value) in expected {
            #expect(mode.blendPremulF32(src: s, dst: d) == value)
            #expect((mode.blendPremulF32(src: .zero, dst: d) == d) == mode.preservesTransparentSource)
            var bytes = SIMD4<UInt8>(128, 64, 0, 191)
            mode.blendBGRA8(dst: &bytes, srcRGBA: s)
            let unorm = mode.blendPremulUnorm(src: s, dst: d)
            for (i, k) in [2, 1, 0, 3].enumerated() {
                let delta = abs(Float(bytes[i]) - unorm[k] * 255)
                #expect(delta <= 1.5)
            }
        }
    }
}
