// crates/rune-gpu/src/surface_hdr.rs

/// Presentation tags describe the transfer and primaries of a drawable.
/// Automatic selection preserves the host layer's original color space.
public enum SurfaceColorSpace: String, Hashable, Sendable, Codable, CaseIterable {
    case auto, srgb, displayP3, extendedSrgbLinear, extendedSrgb, extendedDisplayP3, bt2100Pq, bt2100Hlg

    public var wantsEDR: Bool {
        switch self {
        case .auto, .srgb, .displayP3: return false
        case .extendedSrgbLinear, .extendedSrgb, .extendedDisplayP3, .bt2100Pq, .bt2100Hlg: return true
        }
    }

    var symbolName: String? {
        switch self {
        case .auto: return nil
        case .srgb: return "kCGColorSpaceSRGB"
        case .displayP3: return "kCGColorSpaceDisplayP3"
        case .extendedSrgbLinear: return "kCGColorSpaceExtendedLinearSRGB"
        case .extendedSrgb: return "kCGColorSpaceExtendedSRGB"
        case .extendedDisplayP3: return "kCGColorSpaceExtendedDisplayP3"
        case .bt2100Pq: return "kCGColorSpaceITUR_2100_PQ"
        case .bt2100Hlg: return "kCGColorSpaceITUR_2100_HLG"
        }
    }
}

public struct SurfaceHDRSupport: Equatable, Sendable {
    public var bt2100: Bool
    public var extendedDisplayP3: Bool

    public init(bt2100: Bool, extendedDisplayP3: Bool) {
        self.bt2100 = bt2100
        self.extendedDisplayP3 = extendedDisplayP3
    }

    public static let formats: [GpuTextureFormat] = [
        .bgra8Unorm, .bgra8UnormSrgb, .rgba16Float, .rgb10a2Unorm
    ]

    public func colorSpaces(for format: GpuTextureFormat) -> Set<SurfaceColorSpace> {
        guard Self.formats.contains(format) else { return [] }
        var supported: Set<SurfaceColorSpace> = [.srgb, .displayP3]
        if format == .rgba16Float {
            supported.formUnion([.extendedSrgbLinear, .extendedSrgb])
            if extendedDisplayP3 { supported.insert(.extendedDisplayP3) }
        }
        if bt2100 && (format == .rgba16Float || format == .rgb10a2Unorm) {
            supported.formUnion([.bt2100Pq, .bt2100Hlg])
        }
        return supported
    }

    public func validate(_ colorSpace: SurfaceColorSpace, format: GpuTextureFormat) throws {
        switch colorSpace {
        case .auto, .srgb: return
        case .displayP3:
            guard Self.formats.contains(format) else {
                throw GpuValidationError("Display P3 requires a Metal drawable format")
            }
        case .extendedSrgbLinear, .extendedSrgb, .extendedDisplayP3:
            guard format == .rgba16Float else {
                throw GpuValidationError("Extended sRGB or Display P3 requires RGBA16Float")
            }
            if colorSpace == .extendedDisplayP3 && !extendedDisplayP3 {
                throw GpuValidationError("Extended Display P3 is unavailable on this device")
            }
        case .bt2100Pq, .bt2100Hlg:
            guard format == .rgba16Float || format == .rgb10a2Unorm else {
                throw GpuValidationError("BT.2100 requires RGBA16Float or RGB10A2Unorm")
            }
            guard bt2100 else { throw GpuValidationError("BT.2100 is unavailable on this device") }
        }
    }

    #if !canImport(CoreGraphics) || !canImport(Darwin)
    public static let native = Self(bt2100: false, extendedDisplayP3: false)
    #endif
}

/// Core Animation metadata for HDR10 and HLG. The raw byte fields carry
/// ST 2086, CTA-861.3 and ambient viewing environment payloads respectively.
public enum EdrMetadata: Equatable, Sendable {
    case hdr10(minNits: Float, maxNits: Float, opticalOutputScale: Float)
    case hdr10Raw(displayInfo: [UInt8]?, contentInfo: [UInt8]?, opticalOutputScale: Float)
    case hlg
    case hlgWithAmbientViewingEnvironment([UInt8])

    public func validate() throws {
        switch self {
        case let .hdr10(minimum, maximum, scale):
            guard minimum.isFinite && minimum >= 0 else {
                throw GpuValidationError("HDR10 minimum luminance must be finite and nonnegative")
            }
            guard maximum.isFinite && maximum > minimum else {
                throw GpuValidationError("HDR10 maximum luminance must be finite and above the minimum")
            }
            try Self.validateScale(scale)
        case let .hdr10Raw(displayInfo, contentInfo, scale):
            if let displayInfo, displayInfo.count != 24 {
                throw GpuValidationError("HDR10 mastering display metadata must contain 24 bytes")
            }
            if let contentInfo, contentInfo.count != 4 {
                throw GpuValidationError("HDR10 content light levels must contain 4 bytes")
            }
            try Self.validateScale(scale)
        case .hlg: break
        case let .hlgWithAmbientViewingEnvironment(payload):
            guard payload.count == 8 else {
                throw GpuValidationError("HLG ambient viewing environment must contain 8 bytes")
            }
        }
    }

    public var isValid: Bool { (try? validate()) != nil }

    private static func validateScale(_ scale: Float) throws {
        guard scale.isFinite, scale > 0 else {
            throw GpuValidationError("HDR10 optical output scale must be finite and positive")
        }
    }
}

/// The display's measured values before the window API applies SDR defaults.
/// An unattached layer, an unavailable measurement and an idle HDR display
/// are distinct states.
public struct DisplayHeadroom: Sendable, Equatable {
    public var current: Float?
    public var potential: Float?
    public var reference: Float?

    public init(current: Float?, potential: Float?, reference: Float?) {
        self.current = current
        self.potential = potential
        self.reference = reference
    }
}

public struct DisplayHdrInfo: Sendable, Equatable {
    public var headroom: DisplayHeadroom?
    public var highDynamicRange: Bool?

    public init(headroom: DisplayHeadroom? = nil, highDynamicRange: Bool? = nil) {
        self.headroom = headroom
        self.highDynamicRange = highDynamicRange
    }

    public init(current: Double, potential: Double? = nil, reference: Double? = nil) {
        func finite(_ value: Double) -> Float? {
            let narrowed = Float(value)
            return narrowed.isFinite ? narrowed : nil
        }
        self.init(
            headroom: DisplayHeadroom(current: finite(current), potential: potential.flatMap(finite),
                                      reference: reference.flatMap(finite).flatMap { $0 > 0 ? $0 : nil }),
            highDynamicRange: current.isFinite ? current > 1 : nil
        )
    }
}
