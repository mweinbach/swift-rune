import Testing
import Rune

@Suite("Color.brightness")
struct ColorBrightnessTests {
    @Test func scalesEncodedChannelsAndPreservesAlpha() {
        let mid = Color.srgb(0.5, 0.4, 0.9, 0.7)
        let wide = Color.p3a(1, 0, 0, 0.8)
        for factor in [Float.nan, .infinity, -.infinity, 1] {
            #expect(wide.brightness(factor) == wide)
        }
        #expect(mid.brightness(0) == .black.alpha(0.7))
        #expect(mid.brightness(-2) == .black.alpha(0.7))
        let bright = mid.brightness(1.25)
        #expect(abs(Color.extendedSrgbEncode(bright.r) - 0.625) < 1e-5)
        #expect(abs(Color.extendedSrgbEncode(bright.g) - 0.5) < 1e-5)
        #expect(abs(Color.extendedSrgbEncode(bright.b) - 1) < 1e-5)
        #expect(bright.a == 0.7)
        // Wide values are clipped after applying the factor.
        let dimmed = wide.brightness(0.5)
        #expect(dimmed.r > Color.srgb(0.5, 0, 0).r)
        #expect(dimmed.g == 0 && dimmed.b == 0)
        #expect(dimmed.a == wide.a)
    }
}
