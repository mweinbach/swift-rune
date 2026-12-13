import Foundation
import Testing
@testable import Rune

@Suite("Perceptual gamut mapping and alpha-aware interpolation")
struct ColorGamutParityTests {
    private func inGamut(_ c: Color) -> Bool {
        let unit: ClosedRange<Float> = 0...1
        return unit.contains(c.r) && unit.contains(c.g) && unit.contains(c.b)
    }

    @Test("Linear transformations invert wide primaries and preserve neutrals")
    func matrices() {
        for rgb: SIMD3<Float> in [.zero, .one, SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, 0, 1), SIMD3(-0.3, 0.6, 1.4)] {
            let p = linearSrgbToP3(linearP3ToSrgb(rgb))
            let bt = linearSrgbToBt2020(linearBt2020ToSrgb(rgb))
            for i in 0..<3 {
                #expect(abs(rgb[i] - p[i]) < 1e-6)
                #expect(abs(rgb[i] - bt[i]) < 1e-6)
            }
        }
        #expect(linearP3ToSrgb([1, 0, 0]).y < 0)
        #expect(linearBt2020ToSrgb([0, 0, 1]).z > 1)
    }

    @Test("RGB, P3 and achromatic fast paths have no channel drift")
    func identity() {
        for l: Float in [0.1, 0.35, 0.5, 0.9] {
            for hue: Float in [0, 33, 120, 162, 240, 320] {
                let grey = oklchMapped(l, 0, hue)
                #expect(grey.r == grey.g && grey.g == grey.b)
                #expect(grey == oklch(l, 0, hue))
                let source = oklchaWide(l, 0.025, hue, 0.85)
                if inGamut(source) {
                    #expect(source == source.mapGamutSrgb())
                    #expect(source == source.mapGamutP3())
                    #expect(source == oklchaMapped(l, 0.025, hue, 0.85))
                }
            }
        }
        for c: Color in [.p3(1, 0, 0), .p3(0, 1, 0), .p3(0, 0, 1), .p3a(1, 0.5, 0, 0.2)] {
            #expect(c.mapGamutP3() == c)
            #expect(inGamut(c.mapGamutSrgb()))
            #expect(c.mapGamutSrgb().a == c.a)
        }
    }

    @Test("CSS chroma reduction keeps hue on very saturated colors")
    func mappedHue() {
        for (l, c, h): (Float, Float, Float) in [
            (0.60, 0.35, 240), (0.65, 0.40, 45), (0.50, 0.35, 250), (0.80, 0.30, 160), (0.88, 0.28, 100)
        ] {
            let raw = oklch(l, c, h)
            let wide = oklchWide(l, c, h)
            let mapped = oklchMapped(l, c, h)
            let viaWide = wide.mapGamutSrgb()
            func error(_ color: Color) -> Float {
                let lab = color.toOKLab()
                let distance = abs(atan2f(lab[2], lab[1]) * 180 / .pi - h)
                return min(distance, abs(360 - distance))
            }
            #expect(inGamut(mapped) && inGamut(viaWide))
            #expect(error(mapped) < error(raw))
            let target = mapped.toOKLab(), via = viaWide.toOKLab()
            for i in 0..<3 { #expect(abs(target[i] - via[i]) < 1e-3) }
            let p3 = wide.mapGamutP3().toP3()
            for i in 0..<3 { #expect((-0.00001...1.00001).contains(p3[i])) }
        }
    }

    @Test("Mapping sanitizes invalid components and handles lightness extremes")
    func nonFinite() {
        #expect(oklchMapped(.nan, 0.2, 30) == .black)
        #expect(oklchMapped(.infinity, 0.2, 30) == .white)
        #expect(oklchMapped(0.6, -0.25, 29) == oklchMapped(0.6, 0, 29))
        #expect(oklchMapped(0.6, 0.2, .nan) == oklchMapped(0.6, 0, 29))
        let red = oklchMapped(0.65, .infinity, 29)
        #expect(red.r > 0.9 && red.b < 0.2 && red.g < 0.2)
        #expect(oklchaMapped(0.6, 0.1, 29, .nan).a == 0)
        let huge = Color.fromOKLabMapped([0.5, .greatestFiniteMagnitude, .greatestFiniteMagnitude, 2])
        #expect(inGamut(huge) && huge.a == 1)
        let invalid = Color(r: .nan, g: -.infinity, b: .infinity, a: 0.25)
        #expect(invalid.mapGamutSrgb() == Color(r: 0, g: 0, b: 1, a: 0.25))
        #expect(invalid.mapGamutP3() == invalid.mapGamutSrgb())
    }

    @Test("Color interpolation weights channels by alpha, preserving endpoints")
    func premultiplied() {
        #expect(Color.white.mixPremul(with: .transparent, t: 0.5) == Color.white.alpha(0.5))
        let red = Color(r: 1, g: 0, b: 0, a: 0.5)
        let blue = Color(r: 0, g: 0, b: 1)
        #expect(red.mixPremul(with: blue, t: 0.5) == Color(r: 1 / 3, g: 0, b: 2 / 3, a: 0.75))
        #expect(red.mixPremul(with: blue, t: -1) == red)
        #expect(red.mixPremul(with: blue, t: 2) == blue)
    }
}
