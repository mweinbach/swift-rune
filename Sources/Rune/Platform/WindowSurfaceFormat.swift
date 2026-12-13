/// Blending transfer function for a wide-color window. The default is
/// linear light. sRGB keeps CSS-like blending and preserves negative and
/// above-one components on extended-range sRGB surfaces.
public enum WideColorBlend: Sendable, Hashable, Codable {
    case linear
    case srgb
}

extension SurfaceCompositeAlphaMode {
    /// A requested translucent window can use a native straight-alpha
    /// surface. A client-side frame cuts arcs into premultiplied output
    /// and must stay square if that mode is unavailable.
    static func window(transparent: Bool, clientFrame: Bool,
                       supported: SurfaceCompositeAlphaMode?) -> Self {
        if transparent { return supported ?? .opaque }
        return clientFrame && supported == .preMultiplied ? .preMultiplied : .opaque
    }

    var presentation: PresentedSurface.AlphaMode {
        switch self {
        case .auto, .opaque: .opaque
        case .postMultiplied: .straight
        case .preMultiplied, .inherit: .premultiplied
        }
    }
}

typealias WindowSurfaceColorSpace = SurfaceColorSpace

/// A surface can expose extended color spaces for one particular format.
/// A float format alone does not prove that the display accepts wide color.
struct WindowSurfaceCapabilities: Equatable, Sendable {
    var formats: [GpuTextureFormat]
    var colorSpaces: [GpuTextureFormat: Set<WindowSurfaceColorSpace>] = [:]

    func supports(_ colorSpace: WindowSurfaceColorSpace) -> Bool {
        formats.contains(.rgba16Float) && colorSpaces[.rgba16Float]?.contains(colorSpace) == true
    }

    static let metal = Self(
        formats: SurfaceHDRSupport.formats,
        colorSpaces: Dictionary(uniqueKeysWithValues: SurfaceHDRSupport.formats.map {
            ($0, SurfaceHDRSupport.native.colorSpaces(for: $0))
        })
    )
}

struct WindowSurfaceFormat: Equatable, Sendable {
    var format: GpuTextureFormat
    var viewFormats: [GpuTextureFormat] = []
    var colorSpace: WindowSurfaceColorSpace = .auto

    var isWideColor: Bool { format == .rgba16Float && colorSpace != .auto }

    func effectiveSrgbBlend(_ requested: Bool) -> Bool {
        isWideColor ? colorSpace == .extendedSrgb : requested
    }

    func blendTarget(srgbBlend: Bool) -> GpuTextureFormat {
        srgbBlend ? format.removingSrgbSuffix() : format
    }

    /// A live transfer change keeps the current surface on backends that
    /// cannot satisfy the requested color space (e.g. linear-only scRGB).
    mutating func reblend(_ srgb: Bool, capabilities: WindowSurfaceCapabilities) -> Bool {
        guard isWideColor else { return srgb }
        let next: WindowSurfaceColorSpace = srgb ? .extendedSrgb : .extendedSrgbLinear
        if capabilities.supports(next) { colorSpace = next }
        return colorSpace == .extendedSrgb
    }

    static func select(_ capabilities: WindowSurfaceCapabilities, srgbBlend: Bool,
                       wideColor: Bool, blend: WideColorBlend = .linear) -> Self? {
        let formats = capabilities.formats
        guard let first = formats.first else { return nil }
        if wideColor {
            if blend == .srgb && srgbBlend && capabilities.supports(.extendedSrgb) {
                return Self(format: .rgba16Float, colorSpace: .extendedSrgb)
            }
            if capabilities.supports(.extendedSrgbLinear) {
                return Self(format: .rgba16Float, colorSpace: .extendedSrgbLinear)
            }
        }
        let srgb = formats.first { $0.removingSrgbSuffix() != $0 } ?? first
        guard srgbBlend else { return Self(format: srgb) }
        let raw = srgb.removingSrgbSuffix()
        return formats.contains(raw) ? Self(format: raw) : Self(format: srgb, viewFormats: [raw])
    }

    static func metal(wideColor: Bool, blend: WideColorBlend, srgbBlend: Bool) -> Self {
        select(.metal, srgbBlend: srgbBlend, wideColor: wideColor, blend: blend)
            ?? Self(format: srgbBlend ? .bgra8Unorm : .bgra8UnormSrgb)
    }
}
