import Foundation

/// Absolute video light levels use cd/m². A linear extended-range value of one
/// corresponds to the reference white level in ITU-R BT.2408.
public enum SurfaceHDR {
    public static let sdrReferenceWhiteNits: Float = 203
    public static let pqPeakNits: Float = 10_000
    public static let defaultHDRPeakNits: Float = 1_000
    private static let hlgScale: Float = 4.922_419  // 75% HLG is reference white.

    // SMPTE ST 2084.
    private static let m1: Float = 2610 / 16384
    private static let m2: Float = 2523 / 32
    private static let c1: Float = 3424 / 4096
    private static let c2: Float = 2413 / 128
    private static let c3: Float = 2392 / 128

    /// Convert a normalized PQ signal to absolute luminance divided by 10,000.
    public static func pqEOTF(_ encoded: Float) -> Float {
        guard encoded > 0 else { return 0 }
        guard encoded < 1 else { return 1 }
        let p = powf(encoded, 1 / m2)
        let numerator = max(0, p - c1)
        let denominator = max(1e-30, c2 - c3 * p)
        return powf(numerator / denominator, 1 / m1)
    }

    /// Encode a fraction of 10,000 cd/m² as a normalized PQ signal.
    public static func pqInvEOTF(_ luminance: Float) -> Float {
        guard luminance > 0 else { return 0 }
        guard luminance < 1 else { return 1 }
        let y = powf(luminance, m1)
        return powf((c1 + c2 * y) / (1 + c3 * y), m2)
    }

    static func pqToLinearEDR(_ encoded: Float) -> Float {
        pqEOTF(encoded) * (pqPeakNits / sdrReferenceWhiteNits)
    }

    static func hlgInvOETF(_ encoded: Float) -> Float {
        guard encoded > 0 else { return 0 }
        let x = min(encoded, 1)
        if x <= 0.5 { return x * x / 3 }
        return (expf((x - 0.559_910_7) / 0.178_832_77) + 0.284_668_92) / 12
    }

    static func hlgToLinearEDR(_ encoded: Float) -> Float {
        powf(hlgInvOETF(encoded), 1.2) * hlgScale
    }

    /// Apply the BT.2100 HLG opto-optical transfer at 1,000 cd/m² using a
    /// common gain for all channels. Per-channel gamma would shift hue.
    public static func hlgToLinearEDR(_ rgb: SIMD3<Float>, gamut: ColorGamut) -> SIMD3<Float> {
        let scene = SIMD3(hlgInvOETF(rgb.x), hlgInvOETF(rgb.y), hlgInvOETF(rgb.z))
        let weights: SIMD3<Float> = switch gamut {
        case .bt2020: SIMD3(0.2627, 0.6780, 0.0593)
        case .displayP3: SIMD3(0.228_974_56, 0.691_738_52, 0.079_286_91)
        case .srgb: SIMD3(0.2126, 0.7152, 0.0722)
        }
        let weighted = scene * weights
        let luminance = weighted.x + weighted.y + weighted.z
        guard luminance > 0 else { return .zero }
        return scene * (powf(luminance, 0.2) * hlgScale)
    }

    static func sanitizeHeadroom(_ value: Float) -> Float {
        value.isFinite && value >= 1 ? value : 1
    }

    static func sanitizePeakNits(_ value: Float) -> Float {
        guard value.isFinite, value > 0 else { return defaultHDRPeakNits }
        return min(max(value, sdrReferenceWhiteNits), pqPeakNits)
    }

    /// Content and target peaks in linear EDR, followed by their PQ encodings.
    static func uniform(transfer: SurfaceTransfer, peakNits: Float?, headroom: Float) -> SIMD4<Float> {
        guard transfer.isHDR else { return SIMD4(1, 1, 0, 0) }
        let content = sanitizePeakNits(peakNits ?? defaultHDRPeakNits)
        let target = sanitizeHeadroom(headroom)
        return SIMD4(content / sdrReferenceWhiteNits, target, pqInvEOTF(content / pqPeakNits),
                     pqInvEOTF(target * (sdrReferenceWhiteNits / pqPeakNits)))
    }

    /// BT.2390 section 5.4.1. Fit a Hermite spline in PQ coordinates to
    /// compress highlights while maintaining unit slope below the knee.
    static func bt2390EETF(_ peak: Float, uniform u: SIMD4<Float>) -> Float {
        guard peak > 0 else { return 0 }
        guard u.x > u.y else { return min(peak, u.y) }
        guard u.z > 0 else { return 0 }
        let normalized = min(1, pqInvEOTF(peak * (sdrReferenceWhiteNits / pqPeakNits)) / u.z)
        let maxLuminance = u.w / u.z
        let knee = max(0, 1.5 * maxLuminance - 0.5)
        guard normalized > knee, knee < 1 else {
            return min(pqToLinearEDR(normalized * u.z), u.y)
        }
        let t = (normalized - knee) / (1 - knee)
        let squared = t * t
        let cubed = squared * t
        let a = (2 * cubed - 3 * squared + 1) * knee
        let b = (cubed - 2 * squared + t) * (1 - knee)
        let c = (3 * squared - 2 * cubed) * maxLuminance
        return min(pqToLinearEDR((a + b + c) * u.z), u.y)
    }

    public static func toneMapBT2390(_ rgb: SIMD3<Float>, contentPeakNits: Float,
                                      edrHeadroom: Float) -> SIMD3<Float> {
        // The scalar BT.2390 reference derives both PQ peaks from the
        // normalized EDR values. GPU uniforms encode MaxCLL directly.
        let content = sanitizePeakNits(contentPeakNits) / sdrReferenceWhiteNits
        let target = sanitizeHeadroom(edrHeadroom)
        let pqScale = sdrReferenceWhiteNits / pqPeakNits
        let peaks = SIMD4(content, target, pqInvEOTF(content * pqScale), pqInvEOTF(target * pqScale))
        return toneMap(rgb, uniform: peaks)
    }

    static func toneMap(_ rgb: SIMD3<Float>, uniform: SIMD4<Float>) -> SIMD3<Float> {
        let clamped = SIMD3(max(0, rgb.x), max(0, rgb.y), max(0, rgb.z))
        let peak = max(clamped.x, max(clamped.y, clamped.z))
        guard peak > 0 else { return .zero }
        return clamped * (bt2390EETF(peak, uniform: uniform) / peak)
    }

    /// The four-byte CTA-861.3 content-light-level payload starts with MaxCLL.
    static func parseContentLightLevelInfo(_ bytes: [UInt8]) -> Float? {
        guard bytes.count == 4 else { return nil }
        let level = UInt16(bytes[0]) << 8 | UInt16(bytes[1])
        return level == 0 ? nil : min(Float(level), pqPeakNits)
    }

    /// Maximum mastering luminance is an unsigned big-endian integer in units
    /// of 0.0001 cd/m², after the ST 2086 primaries and white point.
    static func parseMasteringDisplayMaxNits(_ bytes: [UInt8]) -> Float? {
        guard bytes.count == 24 else { return nil }
        let raw = bytes[16..<20].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        return raw == 0 ? nil : min(max(1, Float(raw) * 0.0001), pqPeakNits)
    }

    public static func resolveContentPeakNits(maxCLL: Float?, masteringMax: Float?) -> Float {
        if let maxCLL, maxCLL.isFinite && maxCLL > 0 { return sanitizePeakNits(maxCLL) }
        return sanitizePeakNits(masteringMax ?? defaultHDRPeakNits)
    }
}
