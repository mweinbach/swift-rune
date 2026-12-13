// rune-gpu/src/{compact_wide_color,surface_hdr}.rs

/// Physical Metal color target used for opaque extended-sRGB windows.
/// Both variants store the same gamma-encoded 10-bit channels in memory.
public enum CompactWideColorFormat: UInt, Hashable, Sendable, Codable, CaseIterable {
    /// Metal performs the extended-sRGB transfer, blending in linear light.
    case bgr10XrSrgb = 555
    /// The shader supplies extended-sRGB values and blends in gamma space.
    case bgr10Xr = 554

    public var bytesPerPixel: UInt32 { 4 }
    public var metalRawValue: UInt { rawValue }
    public var layerColorSpace: SurfaceColorSpace { .extendedSrgb }
    public var srgbBlend: Bool { self == .bgr10Xr }

    /// A compact surface keeps its logical RGBA16Float format so shaders,
    /// working layers and captures can still request the full precision.
    public static func resolve(
        compact: Bool, supportsBgr10Xr: Bool, format: GpuTextureFormat,
        alphaMode: SurfaceCompositeAlphaMode, colorSpace: SurfaceColorSpace
    ) -> Self? {
        guard compact, supportsBgr10Xr, format == .rgba16Float,
              alphaMode == .opaque || alphaMode == .auto else { return nil }
        switch colorSpace {
        case .extendedSrgbLinear: return .bgr10XrSrgb
        case .extendedSrgb: return .bgr10Xr
        default: return nil
        }
    }
}

/// Two bits for each of the eight Metal color attachment slots. Ordinary
/// pipelines take the zero key and never allocate a specialization.
struct CompactColorTargets: Sendable, Hashable {
    private(set) var bits: UInt16 = 0
    var isEmpty: Bool { bits == 0 }

    subscript(_ slot: Int) -> CompactWideColorFormat? {
        get {
            guard (0..<8).contains(slot) else { return nil }
            switch (bits >> (2 * slot)) & 3 {
            case 1: return .bgr10Xr
            case 2: return .bgr10XrSrgb
            default: return nil
            }
        }
        set {
            precondition((0..<8).contains(slot))
            let shift = slot * 2
            let code: UInt16
            switch newValue {
            case .none: code = 0
            case .bgr10Xr: code = 1
            case .bgr10XrSrgb: code = 2
            }
            bits = (bits & ~(3 << shift)) | (code << shift)
        }
    }

    func validate(colors: [GpuTextureFormat?], samples: UInt32) throws {
        if isEmpty { return }
        guard samples == 1 else {
            throw GpuValidationError("BGR10_XR attachments require a single-sample pipeline")
        }
        for i in 0..<8 where self[i] != nil {
            guard colors.indices.contains(i), colors[i] == .rgba16Float else {
                throw GpuValidationError("BGR10_XR attachment \(i) needs a logical RGBA16Float target")
            }
        }
    }
}
