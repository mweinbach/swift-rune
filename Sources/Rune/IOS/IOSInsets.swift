// Pure UIKit geometry, scale, safe-area inset, and appearance conversion helpers
// (`crates/rune/src/platform/ios/insets.rs`, upstream ca92ffe61).
//
// Compiled on every platform so host unit tests verify iOS coordinate, inset, and
// trait-collection conversions without Xcode or an iOS Simulator.

/// UIKit geometry / inset / appearance conversions used by `RuneIOSView`.
public enum IOSInsets {
    /// Lower bound for a sanitized UIKit backing scale factor.
    public static let minScale: Float = 0.5
    /// Upper bound for a sanitized UIKit backing scale factor.
    public static let maxScale: Float = 8.0

    /// `UIUserInterfaceStyleUnspecified` (0).
    public static let userInterfaceStyleUnspecified = 0
    /// `UIUserInterfaceStyleLight` (1).
    public static let userInterfaceStyleLight = 1
    /// `UIUserInterfaceStyleDark` (2).
    public static let userInterfaceStyleDark = 2

    /// Sanitizes a UIKit `contentScaleFactor` / `UIScreen.scale`, falling back to `1.0` for
    /// non-finite or non-positive values and clamping to `minScale...maxScale`.
    @inlinable
    public static func sanitizeScale(_ scale: Float) -> Float {
        guard scale.isFinite, scale > 0 else { return 1.0 }
        return Swift.min(Swift.max(scale, minScale), maxScale)
    }

    /// Sanitizes a UIKit bounds size in points. Returns `nil` when either axis is non-finite or
    /// non-positive (such as an unlaid-out `CGRectZero` view).
    @inlinable
    public static func sanitizeViewport(_ width: Float, _ height: Float) -> SIMD2<Float>? {
        guard width.isFinite, height.isFinite, width > 0, height > 0 else { return nil }
        return SIMD2(width, height)
    }

    /// Sanitizes one non-negative inset in points; negative, NaN, or infinite values become `0`.
    @inlinable
    public static func sanitizeInset(_ points: Float) -> Float {
        points.isFinite && points > 0 ? points : 0
    }

    /// Sanitizes every lane of a `[top, right, bottom, left]` inset vector.
    @inlinable
    public static func sanitizeInsets(_ insets: SIMD4<Float>) -> SIMD4<Float> {
        SIMD4(sanitizeInset(insets[0]), sanitizeInset(insets[1]), sanitizeInset(insets[2]), sanitizeInset(insets[3]))
    }

    /// Converts UIKit's `UIEdgeInsets` field order (`top, left, bottom, right`) into Rune's
    /// `Cx.safeArea()` CSS order (`[top, right, bottom, left]`).
    @inlinable
    public static func uiEdgeInsetsToSafeArea(top: Float, left: Float, bottom: Float, right: Float) -> SIMD4<Float> {
        SIMD4(sanitizeInset(top), sanitizeInset(right), sanitizeInset(bottom), sanitizeInset(left))
    }

    /// Sanitizes a bottom software-keyboard overlap height in points for `Runtime.setKeyboardInset`.
    @inlinable
    public static func sanitizeKeyboardInset(_ points: Float) -> Float {
        sanitizeInset(points)
    }

    /// Maps UIKit's `UIUserInterfaceStyle` raw integer to Rune's dark-mode flag.
    /// Unspecified (and unknown) styles return `nil` so the host keeps its current appearance
    /// instead of flashing on transient unattached views.
    @inlinable
    public static func userInterfaceStyleToDark(_ style: Int) -> Bool? {
        switch style {
        case userInterfaceStyleLight: return false
        case userInterfaceStyleDark: return true
        default: return nil
        }
    }

    /// Converts a logical viewport in points and backing scale into clamped physical drawable
    /// pixel dimensions (`>= 1`) for `CAMetalLayer.drawableSize`.
    @inlinable
    public static func drawableSizePx(_ viewport: SIMD2<Float>, scale: Float) -> (width: UInt32, height: UInt32) {
        let s = sanitizeScale(scale)
        let w = Swift.max((Swift.max(viewport.x, 0) * s).rounded(), 1)
        let h = Swift.max((Swift.max(viewport.y, 0) * s).rounded(), 1)
        func px(_ v: Float) -> UInt32 { v.isFinite && v < 4_294_967_040 ? UInt32(v) : UInt32.max }
        return (px(w), px(h))
    }
}
