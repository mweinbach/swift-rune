import Foundation

// MARK: - 2D Subpixel Channel & Geometry Descriptors

/// Physical 2D centroid and reconstruction aperture for a single RGB subpixel channel.
///
/// Coordinates are expressed in screen-space device pixels relative to the logical pixel center:
/// - `offsetX`: screen `+X` right, clamped to `[-0.5, 0.5]`
/// - `offsetY`: screen `+Y` down, clamped to `[-0.5, 0.5]`
/// - `filterRadiusX`: reconstruction half-width in pixel units (`0.5` = standard 1-px box)
/// - `filterRadiusY`: reconstruction half-height in pixel units
public struct SubpixelChannelGeometry: Sendable, Equatable, Hashable, Codable {
    public var offsetX: Float
    public var offsetY: Float
    public var filterRadiusX: Float
    public var filterRadiusY: Float

    public static let centered = SubpixelChannelGeometry()

    public init(
        offsetX: Float = 0.0,
        offsetY: Float = 0.0,
        filterRadiusX: Float = 0.5,
        filterRadiusY: Float = 0.5
    ) {
        let clampedX = offsetX.isFinite ? min(0.5, max(-0.5, offsetX)) : 0.0
        let clampedY = offsetY.isFinite ? min(0.5, max(-0.5, offsetY)) : 0.0
        let clampedRX = filterRadiusX.isFinite ? max(0.05, filterRadiusX) : 0.5
        let clampedRY = filterRadiusY.isFinite ? max(0.05, filterRadiusY) : 0.5
        self.offsetX = clampedX == 0 ? 0 : clampedX
        self.offsetY = clampedY == 0 ? 0 : clampedY
        self.filterRadiusX = clampedRX
        self.filterRadiusY = clampedRY
    }

    /// Packed `(offsetX, offsetY, filterRadiusX, filterRadiusY)` vector matching GPU/CPU shader uniforms.
    public var packed: SIMD4<Float> {
        SIMD4<Float>(offsetX, offsetY, filterRadiusX, filterRadiusY)
    }

    /// Rotates this channel's 2D subpixel centroid and anisotropic filter radii clockwise by `degrees`.
    ///
    /// - `0°`: `(ox, oy), (rx, ry)`
    /// - `90° CW`: `(-oy, ox), (ry, rx)`
    /// - `180°`: `(-ox, -oy), (rx, ry)`
    /// - `270° CW`: `(oy, -ox), (ry, rx)`
    public func rotated(by degrees: UInt16) -> SubpixelChannelGeometry {
        switch degrees % 360 {
        case 0:
            return self
        case 90:
            return SubpixelChannelGeometry(
                offsetX: -offsetY,
                offsetY: offsetX,
                filterRadiusX: filterRadiusY,
                filterRadiusY: filterRadiusX
            )
        case 180:
            return SubpixelChannelGeometry(
                offsetX: -offsetX,
                offsetY: -offsetY,
                filterRadiusX: filterRadiusX,
                filterRadiusY: filterRadiusY
            )
        case 270:
            return SubpixelChannelGeometry(
                offsetX: offsetY,
                offsetY: -offsetX,
                filterRadiusX: filterRadiusY,
                filterRadiusY: filterRadiusX
            )
        default:
            return self
        }
    }
}

/// Unified 2D physical subpixel geometry descriptor for arbitrary RGB, triangular, PenTile,
/// S-Stripe, WOLED, asymmetric, and custom subpixel lattices.
public struct SubpixelGeometryDescriptor: Sendable, Equatable, Hashable, Codable {
    public var red: SubpixelChannelGeometry
    public var green: SubpixelChannelGeometry
    public var blue: SubpixelChannelGeometry
    /// True for PenTile RGGB diamond lattices where R/B alternate across `(px + py) & 1`.
    public var checkerboardParityFlip: Bool
    /// When `checkerboardParityFlip == true`, flips `offsetY` instead of `offsetX` on odd
    /// `(px + py) & 1` pixels (e.g. after 90°/270° clockwise rotation of a horizontal PenTile lattice).
    public var parityFlipVertical: Bool
    /// Subpixel offset strength in `[0, 1]` (`0` collapses all channels to pixel center).
    public var subpixelStrength: Float

    private enum CodingKeys: String, CodingKey {
        case red, green, blue, checkerboardParityFlip, parityFlipVertical, subpixelStrength
    }

    public init(
        red: SubpixelChannelGeometry,
        green: SubpixelChannelGeometry,
        blue: SubpixelChannelGeometry,
        checkerboardParityFlip: Bool = false,
        parityFlipVertical: Bool = false,
        subpixelStrength: Float = 1.0
    ) {
        self.red = red
        self.green = green
        self.blue = blue
        self.checkerboardParityFlip = checkerboardParityFlip
        self.parityFlipVertical = checkerboardParityFlip ? parityFlipVertical : false
        let clamped = subpixelStrength.isFinite ? min(1.0, max(0.0, subpixelStrength)) : 1.0
        self.subpixelStrength = clamped == 0 ? 0 : clamped
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let red = try c.decode(SubpixelChannelGeometry.self, forKey: .red)
        let green = try c.decode(SubpixelChannelGeometry.self, forKey: .green)
        let blue = try c.decode(SubpixelChannelGeometry.self, forKey: .blue)
        let parity = try c.decodeIfPresent(Bool.self, forKey: .checkerboardParityFlip) ?? false
        let parityVert = try c.decodeIfPresent(Bool.self, forKey: .parityFlipVertical) ?? false
        let strength = try c.decodeIfPresent(Float.self, forKey: .subpixelStrength) ?? 1.0
        self.init(
            red: red,
            green: green,
            blue: blue,
            checkerboardParityFlip: parity,
            parityFlipVertical: parityVert,
            subpixelStrength: strength
        )
    }

    /// Rotates all three channel geometries clockwise by `degrees` (`0°`, `90°`, `180°`, `270°`),
    /// toggling `parityFlipVertical` on `90°`/`270°` rotations when `checkerboardParityFlip == true`.
    public func rotated(by degrees: UInt16) -> SubpixelGeometryDescriptor {
        let norm = degrees % 360
        let swapsAxis = norm == 90 || norm == 270
        return SubpixelGeometryDescriptor(
            red: red.rotated(by: degrees),
            green: green.rotated(by: degrees),
            blue: blue.rotated(by: degrees),
            checkerboardParityFlip: checkerboardParityFlip,
            parityFlipVertical: checkerboardParityFlip ? (swapsAxis ? !parityFlipVertical : parityFlipVertical) : false,
            subpixelStrength: subpixelStrength
        )
    }

    /// Packed 64-byte uniform block `(g0, g1, g2, g3)` matching Metal / OpenGL / CPU Boot shaders:
    /// - `g0`: `(red.offsetX, red.offsetY, red.filterRadiusX, red.filterRadiusY)`
    /// - `g1`: `(green.offsetX, green.offsetY, green.filterRadiusX, green.filterRadiusY)`
    /// - `g2`: `(blue.offsetX, blue.offsetY, blue.filterRadiusX, blue.filterRadiusY)`
    /// - `g3`: `(subpixelStrength, checkerboardParityFlip ? 1.0 : 0.0, (checkerboardParityFlip && parityFlipVertical) ? 1.0 : 0.0, 0.0)`
    public var packedUniforms: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>) {
        let g0 = red.packed
        let g1 = green.packed
        let g2 = blue.packed
        let g3 = SIMD4<Float>(
            subpixelStrength,
            checkerboardParityFlip ? 1.0 : 0.0,
            (checkerboardParityFlip && parityFlipVertical) ? 1.0 : 0.0,
            0.0
        )
        return (g0, g1, g2, g3)
    }

    /// Deterministic non-zero 32-bit FNV-1a hash over quantized descriptor fields for cache isolation.
    public var stableHash32: UInt32 {
        var hash: UInt32 = 0x811C9DC5
        let prime: UInt32 = 0x01000193

        @inline(__always)
        func mixByte(_ byte: UInt8) {
            hash ^= UInt32(byte)
            hash = hash &* prime
        }

        @inline(__always)
        func mixQuantized(_ value: Float) {
            let q = Int32((Double(value) * 10_000.0).rounded())
            let u = UInt32(bitPattern: q)
            mixByte(UInt8(truncatingIfNeeded: u))
            mixByte(UInt8(truncatingIfNeeded: u >> 8))
            mixByte(UInt8(truncatingIfNeeded: u >> 16))
            mixByte(UInt8(truncatingIfNeeded: u >> 24))
        }

        @inline(__always)
        func mixChannel(_ ch: SubpixelChannelGeometry) {
            mixQuantized(ch.offsetX)
            mixQuantized(ch.offsetY)
            mixQuantized(ch.filterRadiusX)
            mixQuantized(ch.filterRadiusY)
        }

        mixChannel(red)
        mixChannel(green)
        mixChannel(blue)
        mixQuantized(subpixelStrength)
        mixByte(checkerboardParityFlip ? 1 : 0)
        mixByte((checkerboardParityFlip && parityFlipVertical) ? 1 : 0)
        return hash == 0 ? 1 : hash
    }

    // MARK: Standard Stripe Presets

    /// Standard horizontal RGB stripe (`R` left, `G` center, `B` right).
    public static let rgb = SubpixelGeometryDescriptor(
        red: SubpixelChannelGeometry(offsetX: -1.0 / 3.0, offsetY: 0.0, filterRadiusX: 0.5, filterRadiusY: 0.5),
        green: SubpixelChannelGeometry(offsetX: 0.0, offsetY: 0.0, filterRadiusX: 0.5, filterRadiusY: 0.5),
        blue: SubpixelChannelGeometry(offsetX: 1.0 / 3.0, offsetY: 0.0, filterRadiusX: 0.5, filterRadiusY: 0.5),
        checkerboardParityFlip: false,
        subpixelStrength: 1.0
    )

    /// Standard horizontal BGR stripe (`B` left, `G` center, `R` right).
    public static let bgr = SubpixelGeometryDescriptor(
        red: SubpixelChannelGeometry(offsetX: 1.0 / 3.0, offsetY: 0.0, filterRadiusX: 0.5, filterRadiusY: 0.5),
        green: SubpixelChannelGeometry(offsetX: 0.0, offsetY: 0.0, filterRadiusX: 0.5, filterRadiusY: 0.5),
        blue: SubpixelChannelGeometry(offsetX: -1.0 / 3.0, offsetY: 0.0, filterRadiusX: 0.5, filterRadiusY: 0.5),
        checkerboardParityFlip: false,
        subpixelStrength: 1.0
    )

    /// Standard vertical RGB stripe (`R` top, `G` center, `B` bottom).
    public static let vrgb = SubpixelGeometryDescriptor(
        red: SubpixelChannelGeometry(offsetX: 0.0, offsetY: -1.0 / 3.0, filterRadiusX: 0.5, filterRadiusY: 0.5),
        green: SubpixelChannelGeometry(offsetX: 0.0, offsetY: 0.0, filterRadiusX: 0.5, filterRadiusY: 0.5),
        blue: SubpixelChannelGeometry(offsetX: 0.0, offsetY: 1.0 / 3.0, filterRadiusX: 0.5, filterRadiusY: 0.5),
        checkerboardParityFlip: false,
        subpixelStrength: 1.0
    )

    /// Standard vertical BGR stripe (`B` top, `G` center, `R` bottom).
    public static let vbgr = SubpixelGeometryDescriptor(
        red: SubpixelChannelGeometry(offsetX: 0.0, offsetY: 1.0 / 3.0, filterRadiusX: 0.5, filterRadiusY: 0.5),
        green: SubpixelChannelGeometry(offsetX: 0.0, offsetY: 0.0, filterRadiusX: 0.5, filterRadiusY: 0.5),
        blue: SubpixelChannelGeometry(offsetX: 0.0, offsetY: -1.0 / 3.0, filterRadiusX: 0.5, filterRadiusY: 0.5),
        checkerboardParityFlip: false,
        subpixelStrength: 1.0
    )

    // MARK: 2D Non-Stripe Panel Presets

    /// PenTile RGGB diamond lattice: sharp full-res Green with Metamer low-pass wider R/B aperture
    /// and checkerboard parity alternation suppressing half-Nyquist chroma sparkle.
    public static let pentileDiamond = SubpixelGeometryDescriptor(
        red: SubpixelChannelGeometry(offsetX: -0.25, offsetY: 0.0, filterRadiusX: 0.70, filterRadiusY: 0.65),
        green: SubpixelChannelGeometry(offsetX: 0.0, offsetY: 0.0, filterRadiusX: 0.50, filterRadiusY: 0.50),
        blue: SubpixelChannelGeometry(offsetX: 0.25, offsetY: 0.0, filterRadiusX: 0.70, filterRadiusY: 0.65),
        checkerboardParityFlip: true,
        subpixelStrength: 0.75
    )

    /// QD-OLED triangular lattice: Green centered top, Red bottom-left, Blue bottom-right,
    /// pre-compensating green-top / magenta-bottom vertical color fringing.
    public static let qdOledTriangular = SubpixelGeometryDescriptor(
        red: SubpixelChannelGeometry(offsetX: -0.25, offsetY: 0.25, filterRadiusX: 0.55, filterRadiusY: 0.58),
        green: SubpixelChannelGeometry(offsetX: 0.0, offsetY: -0.25, filterRadiusX: 0.52, filterRadiusY: 0.58),
        blue: SubpixelChannelGeometry(offsetX: 0.25, offsetY: 0.25, filterRadiusX: 0.55, filterRadiusY: 0.58),
        checkerboardParityFlip: false,
        subpixelStrength: 0.85
    )

    /// S-Stripe RGB lattice: large full-height Blue right, stacked smaller Red top-left & Green bottom-left.
    public static let sStripeRgb = SubpixelGeometryDescriptor(
        red: SubpixelChannelGeometry(offsetX: -0.25, offsetY: -0.25, filterRadiusX: 0.55, filterRadiusY: 0.58),
        green: SubpixelChannelGeometry(offsetX: -0.25, offsetY: 0.25, filterRadiusX: 0.55, filterRadiusY: 0.58),
        blue: SubpixelChannelGeometry(offsetX: 0.25, offsetY: 0.0, filterRadiusX: 0.55, filterRadiusY: 0.52),
        checkerboardParityFlip: false,
        subpixelStrength: 0.85
    )

    /// S-Stripe GRB lattice: large full-height Blue right, stacked smaller Green top-left & Red bottom-left.
    public static let sStripeGrb = SubpixelGeometryDescriptor(
        red: SubpixelChannelGeometry(offsetX: -0.25, offsetY: 0.25, filterRadiusX: 0.55, filterRadiusY: 0.58),
        green: SubpixelChannelGeometry(offsetX: -0.25, offsetY: -0.25, filterRadiusX: 0.55, filterRadiusY: 0.58),
        blue: SubpixelChannelGeometry(offsetX: 0.25, offsetY: 0.0, filterRadiusX: 0.55, filterRadiusY: 0.52),
        checkerboardParityFlip: false,
        subpixelStrength: 0.85
    )

    /// Asymmetric horizontal stripe with narrow Red + narrow Green + wide Blue subpixel.
    public static let largeBlueRgb = SubpixelGeometryDescriptor(
        red: SubpixelChannelGeometry(offsetX: -0.375, offsetY: 0.0, filterRadiusX: 0.54, filterRadiusY: 0.50),
        green: SubpixelChannelGeometry(offsetX: -0.125, offsetY: 0.0, filterRadiusX: 0.52, filterRadiusY: 0.50),
        blue: SubpixelChannelGeometry(offsetX: 0.25, offsetY: 0.0, filterRadiusX: 0.62, filterRadiusY: 0.50),
        checkerboardParityFlip: false,
        subpixelStrength: 0.90
    )

    /// Classic LG WOLED R-W-B-G stripe where Green sits to the right of Blue.
    public static let woledRwbg = SubpixelGeometryDescriptor(
        red: SubpixelChannelGeometry(offsetX: -0.375, offsetY: 0.0, filterRadiusX: 0.58, filterRadiusY: 0.50),
        green: SubpixelChannelGeometry(offsetX: 0.375, offsetY: 0.0, filterRadiusX: 0.58, filterRadiusY: 0.50),
        blue: SubpixelChannelGeometry(offsetX: 0.125, offsetY: 0.0, filterRadiusX: 0.58, filterRadiusY: 0.50),
        checkerboardParityFlip: false,
        subpixelStrength: 0.65
    )

    /// Newer LG MLA+ WOLED R-G-W-B stripe (`32GS95UE`, `PG32UCDP`, etc.).
    public static let woledRgwb = SubpixelGeometryDescriptor(
        red: SubpixelChannelGeometry(offsetX: -0.375, offsetY: 0.0, filterRadiusX: 0.56, filterRadiusY: 0.50),
        green: SubpixelChannelGeometry(offsetX: -0.125, offsetY: 0.0, filterRadiusX: 0.56, filterRadiusY: 0.50),
        blue: SubpixelChannelGeometry(offsetX: 0.375, offsetY: 0.0, filterRadiusX: 0.58, filterRadiusY: 0.50),
        checkerboardParityFlip: false,
        subpixelStrength: 0.70
    )

    /// Returns the built-in unrotated geometry preset for `layout`, or `nil` for `.unknown`, `.none`, and `.custom`.
    public static func preset(for layout: DisplaySubpixelLayout) -> SubpixelGeometryDescriptor? {
        switch layout {
        case .unknown, .none, .custom:
            return nil
        case .rgb:
            return .rgb
        case .bgr:
            return .bgr
        case .vrgb:
            return .vrgb
        case .vbgr:
            return .vbgr
        case .pentileDiamond:
            return .pentileDiamond
        case .qdOledTriangular:
            return .qdOledTriangular
        case .sStripeRgb:
            return .sStripeRgb
        case .sStripeGrb:
            return .sStripeGrb
        case .largeBlueRgb:
            return .largeBlueRgb
        case .woledRwbg:
            return .woledRwbg
        case .woledRgwb:
            return .woledRgwb
        }
    }
}

// MARK: - Subpixel Geometry, Panel Technology & LCD Filter Types

/// Physical subpixel arrangement of a display (in current screen orientation for 1D stripes;
/// 2D non-stripe layouts carry their rotated physical centroids via `SubpixelGeometryDescriptor`).
public enum DisplaySubpixelLayout: UInt8, Sendable, Equatable, Hashable, Codable, CaseIterable {
    case unknown = 0
    case none = 1
    case rgb = 2
    case bgr = 3
    case vrgb = 4
    case vbgr = 5
    case pentileDiamond = 6
    case qdOledTriangular = 7
    case sStripeRgb = 8
    case sStripeGrb = 9
    case largeBlueRgb = 10
    case woledRwbg = 11
    case woledRgwb = 12
    case custom = 13

    /// Shader / RenderABI code encoded in `KIND_GLYPH` `radii.x` / `uv.x`:
    /// `0` = grayscale/none, `1` = RGB, `2` = BGR, `3` = VRGB, `4` = VBGR,
    /// `5` = 2D non-stripe subpixel geometry (`pentileDiamond`..`custom`).
    public var abiCode: Float {
        switch self {
        case .unknown, .none: return 0
        case .rgb: return 1
        case .bgr: return 2
        case .vrgb: return 3
        case .vbgr: return 4
        case .pentileDiamond, .qdOledTriangular, .sStripeRgb, .sStripeGrb,
             .largeBlueRgb, .woledRwbg, .woledRgwb, .custom:
            return 5
        }
    }

    public var isHorizontal: Bool {
        self == .rgb || self == .bgr
    }

    public var isVertical: Bool {
        self == .vrgb || self == .vbgr
    }

    public var isStripe: Bool {
        isHorizontal || isVertical
    }

    /// True for all 2D / non-uniform subpixel arrangements (`rawValue` in `6...13`).
    public var is2DNonStripe: Bool {
        rawValue >= 6
    }

    /// True for any active subpixel rendering layout (1D stripe `2...5` or 2D non-stripe `6...13`).
    public var isSubpixel: Bool {
        isStripe || is2DNonStripe
    }

    /// Transforms this panel's native subpixel stripe by a clockwise screen rotation in degrees.
    ///
    /// - `0°`: unchanged
    /// - `90°` CW: `.rgb -> .vrgb`, `.bgr -> .vbgr`, `.vrgb -> .bgr`, `.vbgr -> .rgb`
    /// - `180°`: `.rgb <-> .bgr`, `.vrgb <-> .vbgr`
    /// - `270°` CW: `.rgb -> .vbgr`, `.bgr -> .vrgb`, `.vrgb -> .rgb`, `.vbgr -> .bgr`
    ///
    /// Non-stripe enum cases (`6...13`, `.unknown`, `.none`) are preserved; use
    /// `effectiveGeometry(rotationDegrees:custom:)` to rotate the 2D `SubpixelGeometryDescriptor`.
    public func rotated(by degrees: UInt16) -> DisplaySubpixelLayout {
        guard isStripe else { return self }
        switch degrees % 360 {
        case 0:
            return self
        case 90:
            switch self {
            case .rgb: return .vrgb
            case .bgr: return .vbgr
            case .vrgb: return .bgr
            case .vbgr: return .rgb
            default: return self
            }
        case 180:
            switch self {
            case .rgb: return .bgr
            case .bgr: return .rgb
            case .vrgb: return .vbgr
            case .vbgr: return .vrgb
            default: return self
            }
        case 270:
            switch self {
            case .rgb: return .vbgr
            case .bgr: return .vrgb
            case .vrgb: return .rgb
            case .vbgr: return .bgr
            default: return self
            }
        default:
            return .unknown
        }
    }

    /// Returns the rotated 2D `SubpixelGeometryDescriptor` for this layout, or `nil` for `.unknown`/`.none`
    /// (and `.custom` when no `custom` descriptor is provided).
    public func effectiveGeometry(
        rotationDegrees: UInt16 = 0,
        custom: SubpixelGeometryDescriptor? = nil
    ) -> SubpixelGeometryDescriptor? {
        switch self {
        case .unknown, .none:
            return nil
        case .custom:
            return custom?.rotated(by: rotationDegrees)
        default:
            return SubpixelGeometryDescriptor.preset(for: self)?.rotated(by: rotationDegrees)
        }
    }
}

/// Display panel technology class used to govern subpixel AA, stem darkening, and OLED halation tuning.
public enum DisplayPanelTechnology: UInt8, Sendable, Equatable, Hashable, Codable, CaseIterable {
    case unknown = 0
    case lcd = 1
    case oled = 2
    case qdOled = 3
    case woled = 4
    case woledRgwb = 5
    case pentileOled = 6
    case sStripeOled = 7
    case rgbStripeOled = 8

    public var isOLED: Bool {
        switch self {
        case .oled, .qdOled, .woled, .woledRgwb, .pentileOled, .sStripeOled, .rgbStripeOled:
            return true
        case .unknown, .lcd:
            return false
        }
    }

    /// Native unrotated subpixel layout corresponding to this panel technology when subpixel rendering is opted in.
    public var defaultSubpixelLayout: DisplaySubpixelLayout {
        switch self {
        case .qdOled: return .qdOledTriangular
        case .woled: return .woledRwbg
        case .woledRgwb: return .woledRgwb
        case .pentileOled: return .pentileDiamond
        case .sStripeOled: return .sStripeRgb
        case .rgbStripeOled: return .rgb
        case .oled: return .none
        case .unknown, .lcd: return .unknown
        }
    }

    /// Conservative panel inference from display friendly name, minimum luminance, built-in status, and EDR headroom.
    ///
    /// Explicit LCD / Mini-LED / XDR / IPS / Retina names always resolve to `.lcd` even when minimum luminance
    /// is very low or EDR headroom is high (e.g. Apple Mini-LED XDR panels). Standard SDR fallback luminance
    /// (such as Windows' default `0.5` nits when HDR is disabled) remains `.unknown`.
    public static func infer(
        friendlyName: String? = nil,
        minLuminanceNits: Float? = nil,
        isBuiltIn: Bool? = nil,
        edrHeadroom: Float? = nil
    ) -> DisplayPanelTechnology {
        if let rawName = friendlyName?.trimmingCharacters(in: .whitespacesAndNewlines), !rawName.isEmpty {
            let lower = rawName.lowercased()
            if lower.contains("rgwb") || lower.contains("32gs95ue") || lower.contains("pg32ucdp") {
                return .woledRgwb
            }
            if lower.contains("qd-oled") || lower.contains("qdoled") || lower.contains("qd oled")
                || lower.contains("aw3423") || lower.contains("aw3225") || lower.contains("fo32u2")
                || lower.contains("pg32ucdm") || lower.contains("321urx") || lower.contains("g80sd")
            {
                return .qdOled
            }
            if lower.contains("s-stripe") || lower.contains("sstripe") || lower.contains("s stripe") {
                return .sStripeOled
            }
            if lower.contains("rgb-oled") || lower.contains("rgboled") || lower.contains("rgb oled")
                || lower.contains("rgb-stripe oled") || lower.contains("rgb stripe oled")
                || lower.contains("joled") || lower.contains("tandem")
            {
                return .rgbStripeOled
            }
            if lower.contains("pentile") || lower.contains("pen-tile") || lower.contains("rggb")
                || lower.contains("amoled")
            {
                return .pentileOled
            }
            if lower.contains("woled") || lower.contains("w-oled") || lower.contains("w oled")
                || lower.contains("rwbg")
            {
                return .woled
            }
            if lower.contains("oled") {
                return .oled
            }
            if lower.contains("mini-led") || lower.contains("miniled") || lower.contains("mini led")
                || lower.contains("xdr") || lower.contains("ips") || lower.contains("lcd")
                || lower.contains("liquid retina") || lower.contains("studio display")
                || lower.contains("thunderbolt display") || lower.contains("built-in retina")
            {
                return .lcd
            }
        }

        if let minLum = minLuminanceNits, minLum.isFinite, minLum > 0, minLum <= 0.005 {
            // Avoid misclassifying built-in Apple Mini-LED/XDR panels that also advertise EDR headroom.
            if isBuiltIn == true, let headroom = edrHeadroom, headroom.isFinite, headroom > 1.0 {
                return .unknown
            }
            return .oled
        }

        return .unknown
    }
}

/// 1D LCD subpixel defringing filter kernel.
public enum LcdFilterMode: UInt8, Sendable, Equatable, Hashable, Codable, CaseIterable {
    /// Exact 3-tap box filter `[0, 1/3, 1/3, 1/3, 0]`.
    case box3 = 0
    /// FreeType / Gibson-style 5-tap intra-pixel FIR filter `[8, 77, 86, 77, 8] / 256`.
    case fir5 = 1
    /// FreeType light 5-tap FIR filter `[1, 2, 3, 2, 1] / 9`.
    case light5 = 2

    /// Five-tap normalized filter weights `(w[-2], w[-1], w[0], w[+1], w[+2])`.
    public var weights: (Float, Float, Float, Float, Float) {
        switch self {
        case .box3:
            return (0, 1.0 / 3.0, 1.0 / 3.0, 1.0 / 3.0, 0)
        case .fir5:
            return (8.0 / 256.0, 77.0 / 256.0, 86.0 / 256.0, 77.0 / 256.0, 8.0 / 256.0)
        case .light5:
            return (1.0 / 9.0, 2.0 / 9.0, 3.0 / 9.0, 2.0 / 9.0, 1.0 / 9.0)
        }
    }

    /// Extra padding in whole device pixels required along the subpixel axis to avoid clipping filter skirts.
    public var extraPadPx: Int {
        switch self {
        case .box3: return 0
        case .fir5, .light5: return 1
        }
    }

    /// Shader / RenderABI code encoded in `KIND_GLYPH` `uv.y` for direct outline LCD mode (`0=box3`, `1=fir5`, `2=light5`).
    public var abiCode: Float {
        Float(rawValue)
    }

    /// Parses a case-insensitive filter token (`box3`, `fir5`, `light5`, plus common aliases).
    public static func parse(_ raw: String) -> LcdFilterMode? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "box3", "box", "box-3":
            return .box3
        case "fir5", "fir", "fir-5", "default":
            return .fir5
        case "light5", "light", "light-5":
            return .light5
        default:
            return nil
        }
    }
}

/// User/app preference for subpixel layout (`auto` defers to OS display detection and safe gating).
public enum SubpixelLayoutPreference: String, Sendable, Equatable, Hashable, Codable, CaseIterable {
    case auto
    case none
    case rgb
    case bgr
    case vrgb
    case vbgr
    case pentileDiamond
    case qdOledTriangular
    case sStripeRgb
    case sStripeGrb
    case largeBlueRgb
    case woledRwbg
    case woledRgwb
    case custom

    /// Explicit `DisplaySubpixelLayout` if this preference is not `.auto`.
    public var explicitLayout: DisplaySubpixelLayout? {
        switch self {
        case .auto: return nil
        case .none: return DisplaySubpixelLayout.none
        case .rgb: return .rgb
        case .bgr: return .bgr
        case .vrgb: return .vrgb
        case .vbgr: return .vbgr
        case .pentileDiamond: return .pentileDiamond
        case .qdOledTriangular: return .qdOledTriangular
        case .sStripeRgb: return .sStripeRgb
        case .sStripeGrb: return .sStripeGrb
        case .largeBlueRgb: return .largeBlueRgb
        case .woledRwbg: return .woledRwbg
        case .woledRgwb: return .woledRgwb
        case .custom: return .custom
        }
    }

    /// Parses a case-insensitive subpixel layout preference token or common alias.
    public static func parse(_ raw: String) -> SubpixelLayoutPreference? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "auto":
            return .auto
        case "none", "off", "grayscale", "gray", "greyscale", "grey", "flat":
            return SubpixelLayoutPreference.none
        case "rgb", "hrgb", "rgb-stripe", "rgb_stripe", "rgbstripe":
            return .rgb
        case "bgr", "hbgr", "bgr-stripe", "bgr_stripe", "bgrstripe":
            return .bgr
        case "vrgb":
            return .vrgb
        case "vbgr":
            return .vbgr
        case "pentile", "pen-tile", "pentile-diamond", "pentile_diamond", "pentilediamond", "rggb", "diamond":
            return .pentileDiamond
        case "qd-oled", "qdoled", "qd_oled", "qd-oled-triangular", "qd_oled_triangular", "qdoledtriangular", "triangular", "triangle":
            return .qdOledTriangular
        case "s-stripe", "sstripe", "s_stripe", "s-stripe-rgb", "s_stripe_rgb", "sstripergb":
            return .sStripeRgb
        case "s-stripe-grb", "s_stripe_grb", "sstripegrb":
            return .sStripeGrb
        case "large-blue", "large_blue", "largeblue", "large-blue-rgb", "large_blue_rgb", "largebluergb",
             "asymmetric-rgb", "asymmetric_rgb", "asymmetricrgb":
            return .largeBlueRgb
        case "woled-rwbg", "woled_rwbg", "woledrwbg", "rwbg", "woled":
            return .woledRwbg
        case "woled-rgwb", "woled_rgwb", "woledrgwb", "rgwb":
            return .woledRgwb
        case "custom":
            return .custom
        default:
            return nil
        }
    }
}

/// User/app preference for display panel technology (`auto` defers to display heuristics).
public enum DisplayPanelPreference: String, Sendable, Equatable, Hashable, Codable, CaseIterable {
    case auto
    case lcd
    case oled
    case qdOled
    case woled
    case woledRgwb
    case pentileOled
    case sStripeOled
    case rgbStripeOled

    /// Explicit `DisplayPanelTechnology` if this preference is not `.auto`.
    public var explicitPanel: DisplayPanelTechnology? {
        switch self {
        case .auto: return nil
        case .lcd: return .lcd
        case .oled: return .oled
        case .qdOled: return .qdOled
        case .woled: return .woled
        case .woledRgwb: return .woledRgwb
        case .pentileOled: return .pentileOled
        case .sStripeOled: return .sStripeOled
        case .rgbStripeOled: return .rgbStripeOled
        }
    }

    /// Parses a case-insensitive display panel preference token or common alias.
    public static func parse(_ raw: String) -> DisplayPanelPreference? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "auto":
            return .auto
        case "lcd":
            return .lcd
        case "oled":
            return .oled
        case "qd-oled", "qdoled", "qd_oled":
            return .qdOled
        case "woled", "w-oled", "w_oled", "woled-rwbg", "woled_rwbg", "rwbg":
            return .woled
        case "woled-rgwb", "woled_rgwb", "woledrgwb", "w-oled-rgwb", "rgwb":
            return .woledRgwb
        case "pentile-oled", "pentile_oled", "pentileoled", "pentile", "amoled", "rggb-oled":
            return .pentileOled
        case "s-stripe-oled", "s_stripe_oled", "sstripeoled", "s-stripe", "sstripe":
            return .sStripeOled
        case "rgb-stripe-oled", "rgb_stripe_oled", "rgbstripeoled", "rgb-oled", "rgboled", "rgb_oled",
             "joled", "tandem-oled", "tandem":
            return .rgbStripeOled
        default:
            return nil
        }
    }
}

// MARK: - Display Rendering Info

/// Per-display hardware and OS text rendering metadata gathered from macOS / Windows display APIs.
public struct DisplayRenderingInfo: Sendable, Equatable, Hashable, Codable {
    public var scale: Double
    public var subpixelLayout: DisplaySubpixelLayout
    public var panelTechnology: DisplayPanelTechnology
    public var rotationDegrees: UInt16
    public var refreshHz: Double?
    public var ppi: Double?
    public var isBuiltIn: Bool?
    public var supportsWideColor: Bool
    public var edrHeadroom: Float?
    public var hdrEnabled: Bool?
    public var osClearTypeEnabled: Bool?
    public var osTextGamma: Float?
    public var osEnhancedContrast: Float?
    public var appleFontSmoothingLevel: Int?
    public var friendlyName: String?

    public static let unknown = DisplayRenderingInfo()

    public init(
        scale: Double = 1.0,
        subpixelLayout: DisplaySubpixelLayout = .unknown,
        panelTechnology: DisplayPanelTechnology = .unknown,
        rotationDegrees: UInt16 = 0,
        refreshHz: Double? = nil,
        ppi: Double? = nil,
        isBuiltIn: Bool? = nil,
        supportsWideColor: Bool = false,
        edrHeadroom: Float? = nil,
        hdrEnabled: Bool? = nil,
        osClearTypeEnabled: Bool? = nil,
        osTextGamma: Float? = nil,
        osEnhancedContrast: Float? = nil,
        appleFontSmoothingLevel: Int? = nil,
        friendlyName: String? = nil
    ) {
        self.scale = (scale.isFinite && scale > 0) ? scale : 1.0
        self.subpixelLayout = subpixelLayout
        self.panelTechnology = panelTechnology
        self.rotationDegrees = rotationDegrees % 360
        self.refreshHz = refreshHz.flatMap { ($0.isFinite && $0 > 0) ? $0 : nil }
        self.ppi = ppi.flatMap { ($0.isFinite && $0 > 0) ? $0 : nil }
        self.isBuiltIn = isBuiltIn
        self.supportsWideColor = supportsWideColor
        self.edrHeadroom = edrHeadroom.flatMap { ($0.isFinite && $0 > 0) ? $0 : nil }
        self.hdrEnabled = hdrEnabled
        self.osClearTypeEnabled = osClearTypeEnabled
        self.osTextGamma = osTextGamma.flatMap { ($0.isFinite && $0 > 0) ? $0 : nil }
        self.osEnhancedContrast = osEnhancedContrast.flatMap { ($0.isFinite && $0 >= 0) ? $0 : nil }
        self.appleFontSmoothingLevel = appleFontSmoothingLevel.map { min(3, max(0, $0)) }
        self.friendlyName = friendlyName
    }

    /// Pure conversion from raw Windows monitor query values (`DWRITE_PIXEL_GEOMETRY`,
    /// `DEVMODE.dmDisplayOrientation`, `DXGI_OUTPUT_DESC1`, `DisplayConfig`) into `DisplayRenderingInfo`.
    ///
    /// `pixelGeometryCode`: `0` = unknown, `1` = `DWRITE_PIXEL_GEOMETRY_FLAT`,
    /// `2` = `DWRITE_PIXEL_GEOMETRY_RGB`, `3` = `DWRITE_PIXEL_GEOMETRY_BGR`.
    public static func fromWindowsRaw(
        scale: Double,
        pixelGeometryCode: Int32,
        rotationDegrees: UInt16,
        refreshHz: Double? = nil,
        ppi: Double? = nil,
        isBuiltIn: Bool? = nil,
        supportsWideColor: Bool = false,
        hdrEnabled: Bool? = nil,
        clearTypeEnabled: Bool? = nil,
        textGamma: Float? = nil,
        enhancedContrast: Float? = nil,
        minLuminanceNits: Float? = nil,
        friendlyName: String? = nil
    ) -> DisplayRenderingInfo {
        let baseLayout: DisplaySubpixelLayout = switch pixelGeometryCode {
        case 1: .none
        case 2: .rgb
        case 3: .bgr
        default: .unknown
        }
        let rotatedLayout = baseLayout.rotated(by: rotationDegrees)
        let panel = DisplayPanelTechnology.infer(
            friendlyName: friendlyName,
            minLuminanceNits: minLuminanceNits,
            isBuiltIn: isBuiltIn,
            edrHeadroom: nil
        )
        return DisplayRenderingInfo(
            scale: scale,
            subpixelLayout: rotatedLayout,
            panelTechnology: panel,
            rotationDegrees: rotationDegrees,
            refreshHz: refreshHz,
            ppi: ppi,
            isBuiltIn: isBuiltIn,
            supportsWideColor: supportsWideColor,
            edrHeadroom: nil,
            hdrEnabled: hdrEnabled,
            osClearTypeEnabled: clearTypeEnabled,
            osTextGamma: textGamma,
            osEnhancedContrast: enhancedContrast,
            appleFontSmoothingLevel: nil,
            friendlyName: friendlyName
        )
    }
}

// MARK: - Text Display Policy & Resolved Profile

/// App- and runtime-level text display configuration governing LCD/2D subpixel AA, OLED handling,
/// FIR filtering, custom subpixel geometry, and gamma/contrast overrides.
public struct TextDisplayPolicy: Sendable, Equatable, Hashable, Codable {
    public var subpixelLayout: SubpixelLayoutPreference
    public var panel: DisplayPanelPreference
    public var lcdFilter: LcdFilterMode?
    public var oledHalationCompensation: Bool
    public var stemDarkening: Bool
    public var gammaOverride: Float?
    public var contrastOverride: Float?
    public var customSubpixelGeometry: SubpixelGeometryDescriptor?
    /// When `true`, `.auto` mode enables panel-matched subpixel rendering on recognized `< 2×` OLED panels
    /// (QD-OLED triangular, WOLED RWBG/RGWB, PenTile RGGB diamond, S-Stripe, RGB-stripe OLED).
    /// Defaults to `false` so OLED panels conservatively remain grayscale unless opted in or explicitly overridden.
    public var oledSubpixelRendering: Bool

    public static let `default` = TextDisplayPolicy()
    public static let oled = TextDisplayPolicy(subpixelLayout: .none, panel: .oled)
    public static let qdOled = TextDisplayPolicy(subpixelLayout: .none, panel: .qdOled)
    public static let woled = TextDisplayPolicy(subpixelLayout: .none, panel: .woled)
    public static let lcdRGB = TextDisplayPolicy(subpixelLayout: .rgb, panel: .lcd)
    public static let lcdBGR = TextDisplayPolicy(subpixelLayout: .bgr, panel: .lcd)

    /// PenTile RGGB diamond OLED preset with Metamer wider R/B aperture and checkerboard parity.
    public static let pentile = TextDisplayPolicy(
        subpixelLayout: .pentileDiamond,
        panel: .pentileOled,
        oledSubpixelRendering: true
    )
    /// QD-OLED triangular subpixel preset cancelling green-top / magenta-bottom vertical fringing.
    public static let qdOledSubpixel = TextDisplayPolicy(
        subpixelLayout: .qdOledTriangular,
        panel: .qdOled,
        oledSubpixelRendering: true
    )
    /// S-Stripe RGB OLED preset (large tall Blue right, stacked smaller Red top-left & Green bottom-left).
    public static let sStripe = TextDisplayPolicy(
        subpixelLayout: .sStripeRgb,
        panel: .sStripeOled,
        oledSubpixelRendering: true
    )
    /// S-Stripe GRB OLED preset (large tall Blue right, stacked smaller Green top-left & Red bottom-left).
    public static let sStripeGrb = TextDisplayPolicy(
        subpixelLayout: .sStripeGrb,
        panel: .sStripeOled,
        oledSubpixelRendering: true
    )
    /// Asymmetric Large-Blue RGB preset (narrow Red + narrow Green + wide Blue).
    public static let largeBlue = TextDisplayPolicy(
        subpixelLayout: .largeBlueRgb,
        panel: .auto,
        oledSubpixelRendering: true
    )
    /// Classic LG WOLED R-W-B-G subpixel preset.
    public static let woledRwbg = TextDisplayPolicy(
        subpixelLayout: .woledRwbg,
        panel: .woled,
        oledSubpixelRendering: true
    )
    /// Newer LG MLA+ WOLED R-G-W-B subpixel preset.
    public static let woledRgwb = TextDisplayPolicy(
        subpixelLayout: .woledRgwb,
        panel: .woledRgwb,
        oledSubpixelRendering: true
    )
    /// Real RGB-stripe OLED preset (JOLED, Tandem RGB-OLED, etc.).
    public static let rgbStripeOled = TextDisplayPolicy(
        subpixelLayout: .rgb,
        panel: .rgbStripeOled,
        oledSubpixelRendering: true
    )

    /// Custom 2D subpixel geometry preset.
    public static func customSubpixel(
        _ geometry: SubpixelGeometryDescriptor,
        panel: DisplayPanelPreference = .auto
    ) -> TextDisplayPolicy {
        TextDisplayPolicy(
            subpixelLayout: .custom,
            panel: panel,
            customSubpixelGeometry: geometry,
            oledSubpixelRendering: true
        )
    }

    public init(
        subpixelLayout: SubpixelLayoutPreference = .auto,
        panel: DisplayPanelPreference = .auto,
        lcdFilter: LcdFilterMode? = nil,
        oledHalationCompensation: Bool = true,
        stemDarkening: Bool = true,
        gammaOverride: Float? = nil,
        contrastOverride: Float? = nil,
        customSubpixelGeometry: SubpixelGeometryDescriptor? = nil,
        oledSubpixelRendering: Bool = false
    ) {
        self.subpixelLayout = subpixelLayout
        self.panel = panel
        self.lcdFilter = lcdFilter
        self.oledHalationCompensation = oledHalationCompensation
        self.stemDarkening = stemDarkening
        self.gammaOverride = gammaOverride.flatMap { ($0.isFinite && $0 > 0) ? $0 : nil }
        self.contrastOverride = contrastOverride.flatMap { ($0.isFinite && $0 >= 0) ? $0 : nil }
        self.customSubpixelGeometry = customSubpixelGeometry
        self.oledSubpixelRendering = oledSubpixelRendering
    }

    public func subpixelLayout(_ layout: SubpixelLayoutPreference) -> TextDisplayPolicy {
        var copy = self; copy.subpixelLayout = layout; return copy
    }

    public func panel(_ panel: DisplayPanelPreference) -> TextDisplayPolicy {
        var copy = self; copy.panel = panel; return copy
    }

    public func lcdFilter(_ filter: LcdFilterMode?) -> TextDisplayPolicy {
        var copy = self; copy.lcdFilter = filter; return copy
    }

    public func oledHalationCompensation(_ enabled: Bool) -> TextDisplayPolicy {
        var copy = self; copy.oledHalationCompensation = enabled; return copy
    }

    public func stemDarkening(_ enabled: Bool) -> TextDisplayPolicy {
        var copy = self; copy.stemDarkening = enabled; return copy
    }

    public func gammaOverride(_ gamma: Float?) -> TextDisplayPolicy {
        var copy = self; copy.gammaOverride = gamma.flatMap { ($0.isFinite && $0 > 0) ? $0 : nil }; return copy
    }

    public func contrastOverride(_ contrast: Float?) -> TextDisplayPolicy {
        var copy = self; copy.contrastOverride = contrast.flatMap { ($0.isFinite && $0 >= 0) ? $0 : nil }; return copy
    }

    public func customSubpixelGeometry(_ geometry: SubpixelGeometryDescriptor?) -> TextDisplayPolicy {
        var copy = self; copy.customSubpixelGeometry = geometry; return copy
    }

    public func oledSubpixelRendering(_ enabled: Bool) -> TextDisplayPolicy {
        var copy = self; copy.oledSubpixelRendering = enabled; return copy
    }

    /// Parses boolean environment/CLI tokens (`1`/`true`/`on`/`yes` vs `0`/`false`/`off`/`no`).
    public static func parseBoolEnv(_ raw: String) -> Bool? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "1", "true", "on", "yes":
            return true
        case "0", "false", "off", "no":
            return false
        default:
            return nil
        }
    }

    /// Resolves effective per-surface text display parameters from:
    /// `explicit policy (non-.auto)` > `environment (RUNE_TEXT_SUBPIXEL / RUNE_TEXT_PANEL / RUNE_TEXT_LCD_FILTER / RUNE_TEXT_OLED_SUBPIXEL)` > `display` > safe fallback.
    public static func resolve(
        display: DisplayRenderingInfo? = nil,
        policy: TextDisplayPolicy = .default,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        scale: Float? = nil,
        srgbBlend: Bool = true,
        opaqueTarget: Bool = true,
        dualSourceSupported: Bool = true
    ) -> ResolvedTextDisplayProfile {
        _ = srgbBlend

        let resolvedScale: Double = {
            if let s = scale, s.isFinite, s > 0 {
                return Double(s)
            }
            if let d = display, d.scale.isFinite, d.scale > 0 {
                return d.scale
            }
            return 1.0
        }()
        let rotationDegrees: UInt16 = display?.rotationDegrees ?? 0

        // 1. Resolve panel technology: explicit policy > env > display.panelTechnology > display heuristic > .unknown
        let envPanel = environment["RUNE_TEXT_PANEL"].flatMap(DisplayPanelPreference.parse)
        let effectivePanel: DisplayPanelTechnology = {
            if let explicit = policy.panel.explicitPanel {
                return explicit
            }
            if let fromEnv = envPanel?.explicitPanel {
                return fromEnv
            }
            if let d = display {
                if d.panelTechnology != .unknown {
                    return d.panelTechnology
                }
                return DisplayPanelTechnology.infer(
                    friendlyName: d.friendlyName,
                    minLuminanceNits: nil,
                    isBuiltIn: d.isBuiltIn,
                    edrHeadroom: d.edrHeadroom
                )
            }
            return .unknown
        }()

        let oledMode = effectivePanel.isOLED

        // 2. Resolve subpixel layout & optional rotated 2D geometry:
        //    explicit policy > env > display (gated) > .none
        let envSubpixel = environment["RUNE_TEXT_SUBPIXEL"].flatMap(SubpixelLayoutPreference.parse)
        let envOledSubpixel = environment["RUNE_TEXT_OLED_SUBPIXEL"].flatMap(Self.parseBoolEnv)
        let oledSubpixelEnabled = policy.oledSubpixelRendering || (envOledSubpixel == true)
        let canDrawLCD = opaqueTarget && dualSourceSupported

        let (effectiveSubpixel, subpixelGeometry): (DisplaySubpixelLayout, SubpixelGeometryDescriptor?) = {
            // Explicit policy `.none` always disables subpixel rendering (even if custom geometry or env is set).
            if policy.subpixelLayout == .none {
                return (.none, nil)
            }

            // Explicit policy non-custom layout takes precedence over custom geometry and env.
            if policy.subpixelLayout != .auto && policy.subpixelLayout != .custom,
               let requested = policy.subpixelLayout.explicitLayout
            {
                guard canDrawLCD else { return (.none, nil) }
                if requested.is2DNonStripe {
                    let geom = requested.effectiveGeometry(rotationDegrees: rotationDegrees)
                    return geom != nil ? (requested, geom) : (.none, nil)
                }
                if requested.isStripe {
                    return (requested, nil)
                }
                return (.none, nil)
            }

            // Custom 2D subpixel geometry (when policy.subpixelLayout is `.auto` or `.custom`).
            if let custom = policy.customSubpixelGeometry {
                guard canDrawLCD else { return (.none, nil) }
                return (.custom, custom.rotated(by: rotationDegrees))
            }
            if policy.subpixelLayout == .custom {
                // `.custom` without a geometry descriptor safely falls back to grayscale.
                return (.none, nil)
            }

            // Environment override (`RUNE_TEXT_SUBPIXEL`) when policy is `.auto`.
            if let requested = envSubpixel?.explicitLayout {
                guard canDrawLCD else { return (.none, nil) }
                if requested.is2DNonStripe {
                    let geom = requested.effectiveGeometry(rotationDegrees: rotationDegrees)
                    return geom != nil ? (requested, geom) : (.none, nil)
                }
                if requested.isStripe {
                    return (requested, nil)
                }
                return (.none, nil)
            }

            // Auto mode gating: Retina >= 2.0, translucent targets, or no dual-source support -> grayscale.
            guard canDrawLCD, resolvedScale < 2.0 else {
                return (.none, nil)
            }

            if oledMode {
                guard oledSubpixelEnabled else {
                    return (.none, nil)
                }
                let baseLayout: DisplaySubpixelLayout = {
                    if let dLayout = display?.subpixelLayout, dLayout.is2DNonStripe, dLayout != .custom {
                        return dLayout
                    }
                    return effectivePanel.defaultSubpixelLayout
                }()
                let rotated = baseLayout.rotated(by: rotationDegrees)
                if rotated.is2DNonStripe {
                    let geom = rotated.effectiveGeometry(rotationDegrees: rotationDegrees)
                    return geom != nil ? (rotated, geom) : (.none, nil)
                }
                if rotated.isStripe {
                    return (rotated, nil)
                }
                return (.none, nil)
            }

            // Non-OLED auto mode: respect OS ClearType off.
            if display?.osClearTypeEnabled == false {
                return (.none, nil)
            }
            if let layout = display?.subpixelLayout {
                if layout.isStripe {
                    return (layout, nil)
                }
                if layout.is2DNonStripe && layout != .custom {
                    let geom = layout.effectiveGeometry(rotationDegrees: rotationDegrees)
                    return geom != nil ? (layout, geom) : (.none, nil)
                }
            }
            return (.none, nil)
        }()

        // 3. Resolve LCD filter: explicit policy > env > .fir5 for live display subpixel > .box3 deterministic default
        let envFilter = environment["RUNE_TEXT_LCD_FILTER"].flatMap(LcdFilterMode.parse)
        let lcdFilter: LcdFilterMode = {
            if let explicit = policy.lcdFilter {
                return explicit
            }
            if let fromEnv = envFilter {
                return fromEnv
            }
            if display != nil && effectiveSubpixel.isSubpixel {
                return .fir5
            }
            return .box3
        }()

        // 4. OLED tuning flags
        // Keep soft Y stems on QD-OLED < 2x for both grayscale and triangular 2D subpixel compensation.
        let disableHardYSnapping = ((effectivePanel == .qdOled) || (effectiveSubpixel == .qdOledTriangular))
            && (resolvedScale < 2.0)
        let stemDarkeningEnabled = oledMode && policy.stemDarkening
        let halationCompensationEnabled = oledMode && policy.oledHalationCompensation

        // 5. Gamma / contrast / Apple smoothing passthrough
        let osTextGamma: Float? = policy.gammaOverride ?? display?.osTextGamma
        let osEnhancedContrast: Float? = policy.contrastOverride ?? display?.osEnhancedContrast
        let appleFontSmoothingLevel: Int? = display?.appleFontSmoothingLevel

        return ResolvedTextDisplayProfile(
            effectiveSubpixel: effectiveSubpixel,
            effectivePanel: effectivePanel,
            lcdFilter: lcdFilter,
            oledMode: oledMode,
            disableHardYSnapping: disableHardYSnapping,
            stemDarkeningEnabled: stemDarkeningEnabled,
            halationCompensationEnabled: halationCompensationEnabled,
            osTextGamma: osTextGamma,
            osEnhancedContrast: osEnhancedContrast,
            appleFontSmoothingLevel: appleFontSmoothingLevel,
            subpixelGeometry: subpixelGeometry
        )
    }
}

/// Deterministic resolved display text profile for a specific surface/frame.
public struct ResolvedTextDisplayProfile: Sendable, Equatable, Hashable, Codable {
    public var effectiveSubpixel: DisplaySubpixelLayout
    public var effectivePanel: DisplayPanelTechnology
    public var lcdFilter: LcdFilterMode
    public var oledMode: Bool
    public var disableHardYSnapping: Bool
    public var stemDarkeningEnabled: Bool
    public var halationCompensationEnabled: Bool
    public var osTextGamma: Float?
    public var osEnhancedContrast: Float?
    public var appleFontSmoothingLevel: Int?
    /// Active rotated 2D subpixel geometry when `effectiveSubpixel.is2DNonStripe`, otherwise `nil`.
    public let subpixelGeometry: SubpixelGeometryDescriptor?
    /// Deterministic FNV-1a 32-bit hash of `subpixelGeometry` (`0` when `subpixelGeometry == nil`).
    public let geometryHash: UInt32
    /// Compact deterministic bitmask packing the rasterization-relevant display flags (14 bits):
    /// - bits `0...3`: `effectiveSubpixel.rawValue` (4 bits, `0...13`)
    /// - bits `4...7`: `effectivePanel.rawValue` (4 bits, `0...8`)
    /// - bits `8...9`: `lcdFilter.rawValue` (2 bits, `0...2`)
    /// - bit `10`: `oledMode`
    /// - bit `11`: `disableHardYSnapping`
    /// - bit `12`: `stemDarkeningEnabled`
    /// - bit `13`: `halationCompensationEnabled`
    public var cacheKeyBits: UInt16

    /// True when 2D non-stripe subpixel rendering is active with a concrete `subpixelGeometry`.
    public var uses2DSubpixelGeometry: Bool {
        subpixelGeometry != nil && effectiveSubpixel.is2DNonStripe
    }

    public init(
        effectiveSubpixel: DisplaySubpixelLayout = .none,
        effectivePanel: DisplayPanelTechnology = .unknown,
        lcdFilter: LcdFilterMode = .box3,
        oledMode: Bool = false,
        disableHardYSnapping: Bool = false,
        stemDarkeningEnabled: Bool = false,
        halationCompensationEnabled: Bool = false,
        osTextGamma: Float? = nil,
        osEnhancedContrast: Float? = nil,
        appleFontSmoothingLevel: Int? = nil,
        subpixelGeometry: SubpixelGeometryDescriptor? = nil
    ) {
        self.effectiveSubpixel = effectiveSubpixel
        self.effectivePanel = effectivePanel
        self.lcdFilter = lcdFilter
        self.oledMode = oledMode
        self.disableHardYSnapping = disableHardYSnapping
        self.stemDarkeningEnabled = stemDarkeningEnabled
        self.halationCompensationEnabled = halationCompensationEnabled
        self.osTextGamma = osTextGamma
        self.osEnhancedContrast = osEnhancedContrast
        self.appleFontSmoothingLevel = appleFontSmoothingLevel
        let resolvedGeometry: SubpixelGeometryDescriptor? = effectiveSubpixel.is2DNonStripe
            ? (subpixelGeometry ?? SubpixelGeometryDescriptor.preset(for: effectiveSubpixel))
            : nil
        self.subpixelGeometry = resolvedGeometry
        self.geometryHash = resolvedGeometry?.stableHash32 ?? 0
        self.cacheKeyBits = Self.packCacheKeyBits(
            effectiveSubpixel: effectiveSubpixel,
            effectivePanel: effectivePanel,
            lcdFilter: lcdFilter,
            oledMode: oledMode,
            disableHardYSnapping: disableHardYSnapping,
            stemDarkeningEnabled: stemDarkeningEnabled,
            halationCompensationEnabled: halationCompensationEnabled
        )
    }

    public static func packCacheKeyBits(
        effectiveSubpixel: DisplaySubpixelLayout,
        effectivePanel: DisplayPanelTechnology,
        lcdFilter: LcdFilterMode,
        oledMode: Bool,
        disableHardYSnapping: Bool,
        stemDarkeningEnabled: Bool,
        halationCompensationEnabled: Bool
    ) -> UInt16 {
        var bits: UInt16 = 0
        bits |= UInt16(effectiveSubpixel.rawValue & 0xF)
        bits |= UInt16(effectivePanel.rawValue & 0xF) << 4
        bits |= UInt16(lcdFilter.rawValue & 0x3) << 8
        if oledMode { bits |= 1 << 10 }
        if disableHardYSnapping { bits |= 1 << 11 }
        if stemDarkeningEnabled { bits |= 1 << 12 }
        if halationCompensationEnabled { bits |= 1 << 13 }
        return bits
    }
}
