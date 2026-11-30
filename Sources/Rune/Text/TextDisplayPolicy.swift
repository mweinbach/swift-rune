import Foundation

// MARK: - Subpixel Geometry, Panel Technology & LCD Filter Types

/// Physical subpixel arrangement of a display (in current screen orientation).
public enum DisplaySubpixelLayout: UInt8, Sendable, Equatable, Hashable, Codable, CaseIterable {
    case unknown = 0
    case none = 1
    case rgb = 2
    case bgr = 3
    case vrgb = 4
    case vbgr = 5

    /// Shader / RenderABI code encoded in `KIND_GLYPH` `radii.x`:
    /// `0` = grayscale/none, `1` = RGB, `2` = BGR, `3` = VRGB, `4` = VBGR.
    public var abiCode: Float {
        switch self {
        case .unknown, .none: return 0
        case .rgb: return 1
        case .bgr: return 2
        case .vrgb: return 3
        case .vbgr: return 4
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

    /// Transforms this panel's native subpixel stripe by a clockwise screen rotation in degrees.
    ///
    /// - `0°`: unchanged
    /// - `90°` CW: `.rgb -> .vrgb`, `.bgr -> .vbgr`, `.vrgb -> .bgr`, `.vbgr -> .rgb`
    /// - `180°`: `.rgb <-> .bgr`, `.vrgb <-> .vbgr`
    /// - `270°` CW: `.rgb -> .vbgr`, `.bgr -> .vrgb`, `.vrgb -> .rgb`, `.vbgr -> .bgr`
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
            case .unknown, .none: return self
            }
        case 180:
            switch self {
            case .rgb: return .bgr
            case .bgr: return .rgb
            case .vrgb: return .vbgr
            case .vbgr: return .vrgb
            case .unknown, .none: return self
            }
        case 270:
            switch self {
            case .rgb: return .vbgr
            case .bgr: return .vrgb
            case .vrgb: return .rgb
            case .vbgr: return .bgr
            case .unknown, .none: return self
            }
        default:
            return .unknown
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

    public var isOLED: Bool {
        switch self {
        case .oled, .qdOled, .woled:
            return true
        case .unknown, .lcd:
            return false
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
            if lower.contains("qd-oled") || lower.contains("qdoled") || lower.contains("qd oled") {
                return .qdOled
            }
            if lower.contains("woled") || lower.contains("w-oled") || lower.contains("w oled") {
                return .woled
            }
            if lower.contains("oled") || lower.contains("amoled") {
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

    /// Explicit `DisplaySubpixelLayout` if this preference is not `.auto`.
    public var explicitLayout: DisplaySubpixelLayout? {
        switch self {
        case .auto: return nil
        case .none: return DisplaySubpixelLayout.none
        case .rgb: return .rgb
        case .bgr: return .bgr
        case .vrgb: return .vrgb
        case .vbgr: return .vbgr
        }
    }

    /// Parses a case-insensitive subpixel layout preference token.
    public static func parse(_ raw: String) -> SubpixelLayoutPreference? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "auto":
            return .auto
        case "none", "off", "grayscale", "gray", "greyscale", "grey", "flat":
            return SubpixelLayoutPreference.none
        case "rgb", "hrgb":
            return .rgb
        case "bgr", "hbgr":
            return .bgr
        case "vrgb":
            return .vrgb
        case "vbgr":
            return .vbgr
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

    /// Explicit `DisplayPanelTechnology` if this preference is not `.auto`.
    public var explicitPanel: DisplayPanelTechnology? {
        switch self {
        case .auto: return nil
        case .lcd: return .lcd
        case .oled: return .oled
        case .qdOled: return .qdOled
        case .woled: return .woled
        }
    }

    /// Parses a case-insensitive display panel preference token.
    public static func parse(_ raw: String) -> DisplayPanelPreference? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "auto":
            return .auto
        case "lcd":
            return .lcd
        case "oled", "amoled":
            return .oled
        case "qd-oled", "qdoled", "qd_oled":
            return .qdOled
        case "woled", "w-oled", "w_oled":
            return .woled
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

/// App- and runtime-level text display configuration governing LCD subpixel AA, OLED handling,
/// FIR filtering, and gamma/contrast overrides.
public struct TextDisplayPolicy: Sendable, Equatable, Hashable, Codable {
    public var subpixelLayout: SubpixelLayoutPreference
    public var panel: DisplayPanelPreference
    public var lcdFilter: LcdFilterMode?
    public var oledHalationCompensation: Bool
    public var stemDarkening: Bool
    public var gammaOverride: Float?
    public var contrastOverride: Float?

    public static let `default` = TextDisplayPolicy()
    public static let oled = TextDisplayPolicy(subpixelLayout: .none, panel: .oled)
    public static let qdOled = TextDisplayPolicy(subpixelLayout: .none, panel: .qdOled)
    public static let woled = TextDisplayPolicy(subpixelLayout: .none, panel: .woled)
    public static let lcdRGB = TextDisplayPolicy(subpixelLayout: .rgb, panel: .lcd)
    public static let lcdBGR = TextDisplayPolicy(subpixelLayout: .bgr, panel: .lcd)

    public init(
        subpixelLayout: SubpixelLayoutPreference = .auto,
        panel: DisplayPanelPreference = .auto,
        lcdFilter: LcdFilterMode? = nil,
        oledHalationCompensation: Bool = true,
        stemDarkening: Bool = true,
        gammaOverride: Float? = nil,
        contrastOverride: Float? = nil
    ) {
        self.subpixelLayout = subpixelLayout
        self.panel = panel
        self.lcdFilter = lcdFilter
        self.oledHalationCompensation = oledHalationCompensation
        self.stemDarkening = stemDarkening
        self.gammaOverride = gammaOverride.flatMap { ($0.isFinite && $0 > 0) ? $0 : nil }
        self.contrastOverride = contrastOverride.flatMap { ($0.isFinite && $0 >= 0) ? $0 : nil }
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

    /// Resolves effective per-surface text display parameters from:
    /// `explicit policy (non-.auto)` > `environment (RUNE_TEXT_SUBPIXEL / RUNE_TEXT_PANEL / RUNE_TEXT_LCD_FILTER)` > `display` > safe fallback.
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

        // 2. Resolve subpixel layout: explicit policy > env > display (gated) > .none
        let envSubpixel = environment["RUNE_TEXT_SUBPIXEL"].flatMap(SubpixelLayoutPreference.parse)
        let explicitSubpixel: DisplaySubpixelLayout? = policy.subpixelLayout.explicitLayout ?? envSubpixel?.explicitLayout
        let canDrawLCD = opaqueTarget && dualSourceSupported

        let effectiveSubpixel: DisplaySubpixelLayout = {
            if let requested = explicitSubpixel {
                if requested.isStripe {
                    return canDrawLCD ? requested : .none
                }
                return .none
            }
            // Auto mode gating: force grayscale on OLED, Retina >= 2.0, translucent targets,
            // GPUs without dual-source blending, or when ClearType is disabled by the OS.
            if oledMode || resolvedScale >= 2.0 || !canDrawLCD || display?.osClearTypeEnabled == false {
                return .none
            }
            if let layout = display?.subpixelLayout, layout.isStripe {
                return layout
            }
            return .none
        }()

        // 3. Resolve LCD filter: explicit policy > env > .fir5 for live display LCD > .box3 deterministic default
        let envFilter = environment["RUNE_TEXT_LCD_FILTER"].flatMap(LcdFilterMode.parse)
        let lcdFilter: LcdFilterMode = {
            if let explicit = policy.lcdFilter {
                return explicit
            }
            if let fromEnv = envFilter {
                return fromEnv
            }
            if display != nil && effectiveSubpixel.isStripe {
                return .fir5
            }
            return .box3
        }()

        // 4. OLED tuning flags
        let disableHardYSnapping = (effectivePanel == .qdOled) && (resolvedScale < 2.0)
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
            appleFontSmoothingLevel: appleFontSmoothingLevel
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
    /// Compact deterministic bitmask packing the rasterization-relevant display flags:
    /// - bits `0...2`: `effectiveSubpixel.rawValue` (3 bits)
    /// - bits `3...5`: `effectivePanel.rawValue` (3 bits)
    /// - bits `6...7`: `lcdFilter.rawValue` (2 bits)
    /// - bit `8`: `oledMode`
    /// - bit `9`: `disableHardYSnapping`
    /// - bit `10`: `stemDarkeningEnabled`
    /// - bit `11`: `halationCompensationEnabled`
    public var cacheKeyBits: UInt16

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
        appleFontSmoothingLevel: Int? = nil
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
        bits |= UInt16(effectiveSubpixel.rawValue & 0x7)
        bits |= UInt16(effectivePanel.rawValue & 0x7) << 3
        bits |= UInt16(lcdFilter.rawValue & 0x3) << 6
        if oledMode { bits |= 1 << 8 }
        if disableHardYSnapping { bits |= 1 << 9 }
        if stemDarkeningEnabled { bits |= 1 << 10 }
        if halationCompensationEnabled { bits |= 1 << 11 }
        return bits
    }
}
