/// Color primaries for encoded or scene-linear image bytes. The raw values are flags in
/// the image primitive's params.z, independent of tint and sampling mode.
public enum ImagePrimaries: UInt32, Sendable, Hashable, CaseIterable {
    case srgb = 0, displayP3 = 8, bt2020 = 32

    public init(flags: UInt32) {
        self = flags & ShaderConstants.IMAGE_FLAG_BT2020 != 0 ? .bt2020 : flags & ShaderConstants.IMAGE_FLAG_DISPLAY_P3 != 0 ? .displayP3 : .srgb
    }

    public func linearToSRGB(_ rgb: SIMD3<Float>) -> SIMD3<Float> {
        let r = rgb.x, g = rgb.y, b = rgb.z
        switch self {
        case .srgb: return rgb
        case .displayP3:
            return SIMD3(1.2249402 * r - 0.22494018 * g,
                         -0.042056955 * r + 1.042057 * g,
                         -0.019637555 * r - 0.07863605 * g + 1.0982736 * b)
        case .bt2020:
            return SIMD3(1.660491 * r - 0.5876411 * g - 0.07284986 * b,
                         -0.12455048 * r + 1.1328999 * g - 0.008349422 * b,
                         -0.018150764 * r - 0.1005789 * g + 1.1187297 * b)
        }
    }

    /// Convert before filtering in a gamma-encoded frame. For linear targets
    /// keep negative and overbright components until destination resolution.
    package func convert(_ rgb: SIMD3<Float>, srgbBlend: Bool) -> SIMD3<Float> {
        let linear = linearToSRGB(rgb)
        guard srgbBlend else { return linear }
        return SIMD3(RefShader.linearToSRGB(linear.x), RefShader.linearToSRGB(linear.y), RefShader.linearToSRGB(linear.z))
    }
}

extension RefShader {
    /// Counteract Smart Invert on already filtered, premultiplied media. Only
    /// the display-space transfer is inverted. Alpha and coverage stay intact.
    package static func invertImage(_ c: SIMD4<Float>, srgbBlend: Bool) -> SIMD4<Float> {
        guard c.w > 0 else { return .zero }
        if srgbBlend {
            return SIMD4(max(c.w - c.x, 0), max(c.w - c.y, 0), max(c.w - c.z, 0), c.w)
        }
        func channel(_ value: Float) -> Float {
            let straight = min(1, max(0, value / c.w))
            return c.w * srgbToLinear(1 - linearToSRGB(straight))
        }
        return SIMD4(channel(c.x), channel(c.y), channel(c.z), c.w)
    }
}
