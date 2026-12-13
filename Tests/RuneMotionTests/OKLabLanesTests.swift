import Foundation
import Testing
@testable import RuneMotion

@Suite("OKLab interpolation lanes")
struct OKLabLanesTests {
    @Test("Neutral values are bit-identical including signed zeros and extended range")
    func neutralAxis() {
        for gray: Float in [-1, -0.125, -0.0, 0, 0.25, 0.5, 1, 1.5] {
            let lightness = cbrtf(gray)
            let expected = lightness * lightness * lightness
            let rgb = MotionColor.oklabToLinear(L: lightness, a: -0.0, b: 0)
            #expect(rgb.r.bitPattern == (expected == 0 ? 0 : expected.bitPattern))
            #expect(rgb.r.bitPattern == rgb.g.bitPattern && rgb.g.bitPattern == rgb.b.bitPattern)
            #expect(abs(rgb.r - gray) < 1e-6)
            if gray == 0 { #expect(rgb.r.bitPattern == 0) }
        }
    }

    @Test("Forward neutral matrix preserves Rust f32 palette values")
    func forwardNeutralSamples() {
        // eb55b61a1, rune_motion::linear_to_oklab. These gray levels
        // have exact cube roots, independent of platform math libraries.
        for (gray, expected): (Float, [UInt32]) in [
            (1, [0x3f80_0000, 0, 0x3380_0000]),
            (-1, [0xbf80_0000, 0, 0xb380_0000]),
            (0.125, [0x3f00_0000, 0, 0x3300_0000]),
            (-0.125, [0xbf00_0000, 0, 0xb300_0000]),
            (-0.0, [0, 0, 0])
        ] {
            let lab = MotionColor.linearToOKLab(r: gray, g: gray, b: gray)
            #expect([lab.L.bitPattern, lab.a.bitPattern, lab.b.bitPattern] == expected)
        }
    }

    @Test("Linear components retain out-of-gamut values before final display mapping")
    func extendedColor() {
        let lab = MotionColor.linearToOKLab(r: 1.2, g: -0.3, b: 0.8)
        let rgb = MotionColor.oklabToLinear(L: lab.L, a: lab.a, b: lab.b)
        #expect(abs(rgb.r - 1.2) < 2e-6)
        #expect(abs(rgb.g + 0.3) < 2e-6)
        #expect(abs(rgb.b - 0.8) < 2e-6)
    }

    @Test("Motion overshoot divides by the original alpha and clamps only the output")
    func overshoot() throws {
        let raw = MotionColor.premulOKLabLanes((0.7, -0.2, 0.125), alpha: 2)
        let result = try #require(MotionColor.unpremulOKLabLanes(raw))
        #expect(result.L == 0.7 && result.a == -0.2 && result.b == 0.125 && result.alpha == 1)
        for alpha: Float in [.nan, .infinity, -.infinity, -1, 0, 1e-6] {
            let lanes = MotionLanes(1, 2, 3, alpha)
            #expect(MotionColor.unpremulOKLabLanes(lanes) == nil)
            #expect(MotionColor.fromLanes(lanes) == .zeroValue)
        }
    }
}
