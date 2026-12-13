import Foundation

// MARK: - sRGB brightness filter (`rune_core::color::Color::brightness`, upstream 84d1f5837)

extension Color {
    /// Scales the sRGB-encoded channels by `factor` (clamped to `0...1`), preserving alpha, matching
    /// CSS `filter: brightness(factor)` (`Color::brightness`). `1` (or a non-finite factor) returns
    /// `self` unchanged; `<= 0` produces black with the original alpha.
    public func brightness(_ factor: Float) -> Color {
        if !factor.isFinite || factor == 1 { return self }
        if factor <= 0 { return Color(r: 0, g: 0, b: 0, a: a) }
        // Scale before clamping. A P3 highlight can exceed the sRGB display
        // range and still become representable when dimmed.
        func scale(_ lin: Float) -> Float {
            Color.extendedSrgbDecode(min(max(Color.extendedSrgbEncode(lin) * factor, 0), 1))
        }
        return Color(r: scale(r), g: scale(g), b: scale(b), a: a)
    }
}
