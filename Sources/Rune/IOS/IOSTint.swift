import RuneRef

// Pure UIKit `UIColor` tint conversion helpers mapping `UIView.tintColor` into Rune's linear
// sRGB `Color` and `SystemAccent` (`crates/rune/src/platform/ios/tint.rs`, upstream e130c780c).
//
// Compiled on every platform so light/dark tint resolution, sRGB-to-linear decoding, grayscale
// fallbacks, and invalid-component rejection are verified without Xcode or a simulator.

/// UIKit tint colour conversions used by `RuneIOSView.tintColorDidChange`.
public enum IOSTint {
    /// Converts UIKit `UIColor` sRGB components (`getRed:green:blue:alpha:`) into a linear sRGB
    /// Rune `Color`. Rejects non-finite values and clamps each channel to `[0, 1]`.
    public static func color(srgbRed r: Double, green g: Double, blue b: Double, alpha a: Double) -> Color? {
        guard r.isFinite, g.isFinite, b.isFinite, a.isFinite else { return nil }
        func clamp(_ v: Double) -> Float { Float(Swift.min(Swift.max(v, 0), 1)) }
        return Color(
            r: RefShader.srgbToLinear(clamp(r)),
            g: RefShader.srgbToLinear(clamp(g)),
            b: RefShader.srgbToLinear(clamp(b)),
            a: clamp(a)
        )
    }

    /// Converts UIKit grayscale `UIColor` components (`getWhite:alpha:`) into a linear sRGB Rune
    /// `Color`. Used when `getRed:green:blue:alpha:` fails on monochrome colour spaces.
    public static func color(white: Double, alpha: Double) -> Color? {
        color(srgbRed: white, green: white, blue: white, alpha: alpha)
    }

    /// Builds a `SystemAccent` from light- and dark-resolved `UIColor` variants.
    ///
    /// When only one appearance variant resolves, both appearances use it so a static custom
    /// `tintColor` still applies across appearance switches. Returns `nil` when neither resolved
    /// so the host keeps `SystemAccent.default` or its previous accent.
    public static func systemAccent(light: Color?, dark: Color?) -> SystemAccent? {
        switch (light, dark) {
        case let (l?, d?): return SystemAccent(lightAccent: l, darkAccent: d)
        case let (c?, nil), let (nil, c?): return SystemAccent(lightAccent: c, darkAccent: c)
        case (nil, nil): return nil
        }
    }
}
