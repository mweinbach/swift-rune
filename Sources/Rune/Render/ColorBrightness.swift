import Foundation

// MARK: - sRGB brightness filter (`rune_core::color::Color::brightness`, upstream 84d1f5837)

extension Color {
    /// Scales the sRGB-encoded channels by `factor` (clamped to `0...1`), preserving alpha, matching
    /// CSS `filter: brightness(factor)` (`Color::brightness`). `1` (or a non-finite factor) returns
    /// `self` unchanged; `<= 0` produces black with the original alpha.
    public func brightness(_ factor: Float) -> Color {
        if !factor.isFinite || factor == 1 { return self }
        if factor <= 0 { return Color(r: 0, g: 0, b: 0, a: a) }
        func encode(_ c: Float) -> Float {
            let x = min(max(c, 0), 1)
            return x <= 0.0031308 ? x * 12.92 : 1.055 * powf(x, 1 / 2.4) - 0.055
        }
        func decode(_ c: Float) -> Float {
            let x = min(max(c, 0), 1)
            return x <= 0.04045 ? x / 12.92 : powf((x + 0.055) / 1.055, 2.4)
        }
        func scale(_ lin: Float) -> Float { decode(min(max(encode(lin) * factor, 0), 1)) }
        return Color(r: scale(r), g: scale(g), b: scale(b), a: a)
    }
}
