import Foundation
import Testing
@testable import Rune

/// Ports `rune-core/src/color_tests.rs::brightness_scales_srgb_clamps_and_preserves_alpha` (84d1f5837).
@Suite("Sync3355 Graphics brightness (84d1f5837)")
struct Sync3355GraphicsBrightnessTests {
    static func encode(_ c: Float) -> Float {
        let x = min(max(c, 0), 1)
        return x <= 0.0031308 ? x * 12.92 : 1.055 * powf(x, 1 / 2.4) - 0.055
    }

    static func decode(_ c: Float) -> Float {
        let x = min(max(c, 0), 1)
        return x <= 0.04045 ? x / 12.92 : powf((x + 0.055) / 1.055, 2.4)
    }

    @Test("brightness_scales_srgb_clamps_and_preserves_alpha")
    func brightnessScalesSrgbClampsAndPreservesAlpha() {
        let mid = Color(r: Self.decode(0.5), g: Self.decode(0.4), b: Self.decode(0.9), a: 0.7)
        let wide = Color(r: 1.2, g: -0.05, b: 0, a: 0.8)
        #expect(wide.brightness(1.0) == wide)
        #expect(wide.brightness(.nan) == wide)
        #expect(wide.brightness(.infinity) == wide)
        #expect(mid.brightness(0.0) == Color(r: 0, g: 0, b: 0, a: 0.7))
        #expect(mid.brightness(-2.0) == Color(r: 0, g: 0, b: 0, a: 0.7))
        let bright = mid.brightness(1.25)
        #expect(abs(Self.encode(bright.r) - 0.625) < 1e-5)
        #expect(abs(Self.encode(bright.g) - 0.5) < 1e-5)
        #expect(abs(Self.encode(bright.b) - 1.0) < 1e-5)
        #expect(bright.a == 0.7)
    }
}
