import Foundation

/// Optional transfer function for a GPU capture. Native output preserves the
/// target's transfer function. PQ and HLG encode linear extended sRGB as BT.2020.
public enum CaptureEncode: Equatable, Sendable {
    case native
    case pq(sdrWhiteNits: Float, peakNits: Float)
    case hlg

    public static func pq(_ peakNits: Float) -> Self {
        .pq(sdrWhiteNits: SurfaceHDR.sdrReferenceWhiteNits, peakNits: peakNits)
    }

    public static func pqWithSDRWhite(_ white: Float, peakNits: Float) -> Self {
        .pq(sdrWhiteNits: white, peakNits: peakNits)
    }

    public var isHDR: Bool {
        if case .native = self { return false }
        return true
    }

    public func colorInfo(_ format: GpuTextureFormat, srgbBlend: Bool) -> SurfaceColorInfo {
        switch self {
        case .native: captureColorInfo(format, srgbBlend: srgbBlend)
        case .pq: SurfaceColorInfo(matrix: .bt2020, transfer: .pq, gamut: .bt2020)
        case .hlg: SurfaceColorInfo(matrix: .bt2020, transfer: .hlg, gamut: .bt2020)
        }
    }

    static func sanitizePQ(white: Float, peak: Float) -> (white: Float, peak: Float) {
        let w = white.isFinite && white > 0
            ? min(max(1, white), SurfaceHDR.pqPeakNits) : SurfaceHDR.sdrReferenceWhiteNits
        let p = peak.isFinite && peak > 0
            ? min(max(w, peak), SurfaceHDR.pqPeakNits) : max(w, SurfaceHDR.defaultHDRPeakNits)
        return (w, p)
    }

    /// BT.2100 HLG OETF with a normalized scene linear input.
    static func hlgOETF(_ value: Float) -> Float {
        guard value > 0 else { return 0 }
        let x = min(1, value)
        if x <= 1 / Float(12) { return (3 * x).squareRoot() }
        return min(1, max(0, 0.178_832_77 * logf(12 * x - 0.284_668_92) + 0.559_910_7))
    }

    func encodeHDR(_ rgb: SIMD3<Float>) -> SIMD3<Float> {
        guard isHDR else { return rgb }
        func clean(_ c: Float) -> Float { c.isNaN ? 0 : min(65_504, max(-65_504, c)) }
        let bt2020 = linearSrgbToBt2020(SIMD3(clean(rgb.x), clean(rgb.y), clean(rgb.z)))
        switch self {
        case .native: return rgb
        case let .pq(white, peak):
            let sanitized = Self.sanitizePQ(white: white, peak: peak)
            let gain = sanitized.white / SurfaceHDR.pqPeakNits
            let limit = sanitized.peak / SurfaceHDR.pqPeakNits
            func pq(_ c: Float) -> Float { SurfaceHDR.pqInvEOTF(min(limit, max(0, c * gain))) }
            return SIMD3(pq(bt2020.x), pq(bt2020.y), pq(bt2020.z))
        case .hlg:
            // BT.2100 at 1000 nits maps SDR white to 75% HLG.
            func normalized(_ c: Float) -> Float { min(1, max(0, c / 4.922_419)) }
            let d = SIMD3(normalized(bt2020.x), normalized(bt2020.y), normalized(bt2020.z))
            let y = 0.2627 * d.x + 0.6780 * d.y + 0.0593 * d.z
            guard y > 0 else { return .zero }
            let scene = d * powf(y, -1 / Float(6))
            return SIMD3(Self.hlgOETF(scene.x), Self.hlgOETF(scene.y), Self.hlgOETF(scene.z))
        }
    }
}

/// Describe the RGB primaries and transfer carried by a rendered texture.
public func captureColorInfo(_ format: GpuTextureFormat, srgbBlend: Bool) -> SurfaceColorInfo {
    let srgb = switch format {
    case .rgba8UnormSrgb, .bgra8UnormSrgb: true
    case .rgba8Unorm, .bgra8Unorm, .rgb10a2Unorm: srgbBlend
    default: false
    }
    return SurfaceColorInfo(matrix: .bt709, transfer: srgb ? .srgb : .linear)
}

/// Render to a linear floating target for HDR, independently of the
/// consumer's 10-bit or floating-point encoded texture.
struct GpuCapturePlan: Equatable, Sendable {
    let renderFormat: GpuTextureFormat
    let sinkFormat: GpuTextureFormat
    let srgbBlend: Bool
    let needsHDRPass: Bool

    static func supports(_ format: GpuTextureFormat) -> Bool {
        switch format {
        case .rgba8Unorm, .bgra8Unorm, .rgba8UnormSrgb, .bgra8UnormSrgb, .rgb10a2Unorm, .rgba16Float: true
        default: false
        }
    }

    static func isHighDepth(_ format: GpuTextureFormat) -> Bool {
        format == .rgb10a2Unorm || format == .rgba16Float
    }

    static func validate(_ format: GpuTextureFormat?, encode: CaptureEncode) throws {
        guard let format else { return }
        if encode.isHDR && !isHighDepth(format) {
            throw ToolingError.invalidArgument("unsupported GpuFrameSink texture format \(format) for \(encode). Expected rgb10a2Unorm or rgba16Float")
        }
        if !supports(format) {
            throw ToolingError.invalidArgument("unsupported GpuFrameSink texture format \(format). Expected rgba8Unorm, rgba8UnormSrgb, bgra8Unorm, bgra8UnormSrgb, rgb10a2Unorm or rgba16Float")
        }
    }

    init(requested: GpuTextureFormat?, encode: CaptureEncode, srgbBlend: Bool) throws {
        try Self.validate(requested, encode: encode)
        needsHDRPass = encode.isHDR
        if needsHDRPass {
            renderFormat = .rgba16Float
            sinkFormat = requested ?? .rgb10a2Unorm
            self.srgbBlend = false
        } else {
            renderFormat = requested ?? (srgbBlend ? OFFSCREEN_FORMAT : OFFSCREEN_FORMAT_LINEAR)
            sinkFormat = renderFormat
            self.srgbBlend = renderFormat == .rgba8Unorm || renderFormat == .bgra8Unorm
        }
    }
}
