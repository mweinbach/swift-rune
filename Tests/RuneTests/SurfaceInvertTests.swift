import Foundation
import RuneRef
import Testing
@testable import Rune

@Suite("Native surface Smart Invert")
struct SurfaceInvertTests {
    @Test func signAndUniformFlagsPreserveTransferAndAlpha() throws {
        let surface = NativeSurface()
        try surface.pushBytes(.synthetic(width: 4, height: 2, index: 0), frameId: 1)
        let plain = SurfaceDraw(surface: surface, rect: [0, 0, 4, 2], opacity: 0.75)
        let inverted = plain.withInvertColors(true)
        #expect(!plain.invertColors() && inverted.invertColors())
        #expect(plain.stamp() != inverted.stamp())
        #expect(inverted.withInvertColors(false).stamp() == plain.stamp())
        #expect(inverted.withInvertColors(true).stamp() == inverted.stamp())
        let zero = SurfaceDraw(surface: surface, rect: plain.rect, opacity: 0)
        #expect(zero.withInvertColors(true).invertColors())
        #expect(zero.stamp() != zero.withInvertColors(true).stamp())
        let frame = try #require(surface.currentFrame())
        for blend in [false, true] {
            let a = plain.glUniforms(frame: frame, mirrored: false, srgbBlend: blend, width: 4, height: 2)
            let b = inverted.glUniforms(frame: frame, mirrored: false, srgbBlend: blend, width: 4, height: 2)
            #expect(a.count == 13 && b.count == 13)
            #expect(b[7] == a[7] + SIMD4(0, 64, 0, 0))
            #expect(b[7].w == 0.75)
            let hdr = SurfaceColorInfo(matrix: .bt2020, transfer: .pq, gamut: .bt2020)
            let hdrUniform = inverted.colorUniform(formatCode: 4, color: hdr, srgbBlend: blend)
            #expect(hdrUniform == SIMD4(4, 76, blend ? 7 : 6, 0.75))
        }
    }

    @Test func invertStraightSRGBWithPremultipliedAlphaOnBothTargets() {
        let sample = SIMD4<Float>(0.1, 0.3, 0.6, 0.5)
        let gamma = SurfaceColorInfo.inverted(sample, srgbBlend: true)
        #expect(abs(gamma.x - 0.4) < 0.00001)
        #expect(abs(gamma.y - 0.2) < 0.00001)
        #expect(gamma.z == 0 && gamma.w == 0.5)
        let linear = SurfaceColorInfo.inverted(sample, srgbBlend: false)
        #expect(abs(linear.x - 0.11432055) < 0.0001)
        #expect(abs(linear.y - 0.01690701) < 0.0001)
        #expect(linear.z == 0 && linear.w == 0.5)
        for blend in [true, false] {
            #expect(SurfaceColorInfo.inverted(.zero, srgbBlend: blend) == .zero)
        }
    }

    @Test func sameTextureCanAppearInvertedAndOrdinary() throws {
        let surface = NativeSurface()
        let bytes = try ByteFrame(width: 1, height: 1, format: .bgra, color: .srgb,
                                  planes: [Data([192, 128, 32, 255])])
        try surface.pushBytes(bytes, frameId: 8)
        let plain = SurfaceDraw(surface: surface, rect: [0, 0, 1, 1])
        let other = SurfaceDraw(surface: surface, rect: [1, 0, 1, 1]).withInvertColors(true)
        for blend in [true, false] {
            let scene = RefScene(width: 2, height: 1, srgbBlend: blend)
            let capture = try NativeSurfaceReference.capture([plain, other], srgbBlend: blend)
            let result = try RuneRef.render(scene, surfaces: capture)
            #expect(result.pixel(x: 0, y: 0) == SIMD4(32, 128, 192, 255))
            #expect(result.pixel(x: 1, y: 0) == SIMD4(223, 127, 63, 255))
        }
    }
}
