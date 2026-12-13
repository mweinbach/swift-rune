import Foundation
import RuneMotion

// MARK: - Windows 11 System Material & Acrylic Parity (`system_material/windows.rs`, `acrylic.rs`, `probe.rs`, `policy.rs`)

/// Minimum Windows 11 build that documents `DWMWA_USE_HOSTBACKDROPBRUSH` (`dwmapi.h`).
public let WINDOWS_MIN_HOST_BACKDROP_BUILD: UInt32 = 22000

/// Tuple-like representation of a Win32 `GUID` (`data1`, `data2`, `data3`, `data4[8]`).
public struct WindowsGuidParts: Sendable, Equatable, Hashable {
    public let data1: UInt32
    public let data2: UInt16
    public let data3: UInt16
    public let data4: [UInt8]

    public init(_ data1: UInt32, _ data2: UInt16, _ data3: UInt16, _ data4: [UInt8]) {
        self.data1 = data1
        self.data2 = data2
        self.data3 = data3
        self.data4 = data4
    }
}

/// `GUID_POWER_SAVING_STATUS` (`{E00958C0-C213-4ACE-AC77-FECCED2EEEA5}`, WinNT.h): legacy Battery Saver state.
public let GUID_POWER_SAVING_STATUS_PARTS = WindowsGuidParts(
    0xE009_58C0, 0xC213, 0x4ACE, [0xAC, 0x77, 0xFE, 0xCC, 0xED, 0x2E, 0xEE, 0xA5]
)

/// `GUID_ENERGY_SAVER_STATUS` (`{550E8400-E29B-41D4-A716-446655440000}`, WinNT.h, Windows 11 24H2+): Energy Saver mode.
public let GUID_ENERGY_SAVER_STATUS_PARTS = WindowsGuidParts(
    0x550E_8400, 0xE29B, 0x41D4, [0xA7, 0x16, 0x44, 0x66, 0x55, 0x44, 0x00, 0x00]
)

/// Decoded power-setting notification payload from `PowerSettingRegisterNotification`.
public enum PowerSettingUpdate: Sendable, Equatable {
    case powerSaving(Bool)
    case energySaver(Bool)
}

/// Pure parser for `POWERBROADCAST_SETTING` payloads (`windows::parse_power_setting`).
public func parseWindowsPowerSetting(guid: WindowsGuidParts, data: [UInt8]) -> PowerSettingUpdate? {
    guard data.count >= 4 else { return nil }
    let value: UInt32 = UInt32(data[0])
        | (UInt32(data[1]) << 8)
        | (UInt32(data[2]) << 16)
        | (UInt32(data[3]) << 24)
    if guid == GUID_POWER_SAVING_STATUS_PARTS {
        return .powerSaving(value != 0)
    } else if guid == GUID_ENERGY_SAVER_STATUS_PARTS {
        return .energySaver(value != 0)
    }
    return nil
}

/// System-level Windows policy facts deciding whether DWM will draw `HostBackdropBrush` (`windows::EffectsPolicy`).
public struct WindowsEffectsPolicy: Sendable, Equatable, Hashable {
    public var advancedEffects: Bool
    public var energySaver: Bool
    public var compositionEffects: Bool
    public var highContrast: Bool
    public var remoteSession: Bool

    public static let enabled = WindowsEffectsPolicy(
        advancedEffects: true,
        energySaver: false,
        compositionEffects: true,
        highContrast: false,
        remoteSession: false
    )

    public init(
        advancedEffects: Bool = true,
        energySaver: Bool = false,
        compositionEffects: Bool = true,
        highContrast: Bool = false,
        remoteSession: Bool = false
    ) {
        self.advancedEffects = advancedEffects
        self.energySaver = energySaver
        self.compositionEffects = compositionEffects
        self.highContrast = highContrast
        self.remoteSession = remoteSession
    }

    /// Whether Windows system policy permits `HostBackdropBrush` to render blur (`EffectsPolicy::allows_blur`).
    public var allowsBlur: Bool {
        advancedEffects && !energySaver && compositionEffects && !highContrast && !remoteSession
    }

    /// Compact bitmask encoding for change deduplication across event sources (`EffectsPolicy::bits`).
    public var bits: UInt8 {
        (advancedEffects ? 1 : 0)
            | ((energySaver ? 1 : 0) << 1)
            | ((compositionEffects ? 1 : 0) << 2)
            | ((highContrast ? 1 : 0) << 3)
            | ((remoteSession ? 1 : 0) << 4)
    }
}

/// Surface composite alpha mode for Windows material eligibility (`wgpu::CompositeAlphaMode`).
public enum WindowsCompositeAlphaMode: String, Sendable, Equatable, Hashable {
    case opaque
    case preMultiplied
    case postMultiplied
    case inherit
}

extension WindowBackdrop {
    /// True when a whole-window backdrop is active (`WindowBackdrop::is_active`).
    public var isActive: Bool { self != .none }
}

/// All runtime facts deciding whether Windows 11 per-element behind-window blur may activate (`windows::MaterialInputs`).
public struct WindowsMaterialInputs: Sendable, Equatable {
    public var transparent: Bool
    public var build: UInt32?
    public var swapchain: Dx12SwapchainKind
    public var alphaMode: WindowsCompositeAlphaMode?
    public var cpuPainter: Bool
    public var rendererKind: RendererKind
    public var deviceType: GpuDeviceType?
    public var windowBackdrop: WindowBackdrop
    public var mode: MaterialMode
    public var hasHandover: Bool
    /// Whether the window opted into `WindowsWindowOptions.compositionTopmost`, reserving
    /// the `topmost = false` target slot for an external compositor and disabling Rune's
    /// built-in Windows system materials on this window (`#2970`).
    public var compositionTopmost: Bool
    /// Raising the UI target would cover a mounted native child HWND.
    public var hasNativeViews: Bool
    public var effects: WindowsEffectsPolicy

    public init(
        transparent: Bool = true,
        build: UInt32? = WINDOWS_MIN_HOST_BACKDROP_BUILD,
        swapchain: Dx12SwapchainKind = .dxgiFromVisual,
        alphaMode: WindowsCompositeAlphaMode? = .preMultiplied,
        cpuPainter: Bool = false,
        rendererKind: RendererKind = .gpu,
        deviceType: GpuDeviceType? = .discreteGpu,
        windowBackdrop: WindowBackdrop = .none,
        mode: MaterialMode = .auto,
        hasHandover: Bool = true,
        compositionTopmost: Bool = false,
        hasNativeViews: Bool = false,
        effects: WindowsEffectsPolicy = .enabled
    ) {
        self.transparent = transparent
        self.build = build
        self.swapchain = swapchain
        self.alphaMode = alphaMode
        self.cpuPainter = cpuPainter
        self.rendererKind = rendererKind
        self.deviceType = deviceType
        self.windowBackdrop = windowBackdrop
        self.mode = mode
        self.hasHandover = hasHandover
        self.compositionTopmost = compositionTopmost
        self.hasNativeViews = hasNativeViews
        self.effects = effects
    }
}

/// Pure 11-precondition eligibility rule for Windows 11 `El.systemMaterial` (`windows::eligible`, `#2970`).
public func isWindowsMaterialEligible(_ inputs: WindowsMaterialInputs) -> Bool {
    guard inputs.transparent && !inputs.compositionTopmost && !inputs.hasNativeViews else { return false }
    guard let build = inputs.build, build >= WINDOWS_MIN_HOST_BACKDROP_BUILD else { return false }
    guard inputs.swapchain == .dxgiFromVisual else { return false }
    guard inputs.alphaMode == .preMultiplied else { return false }
    guard !inputs.cpuPainter && !inputs.rendererKind.isCpu else { return false }
    guard let dev = inputs.deviceType, dev != .cpu else { return false }
    guard !inputs.windowBackdrop.isActive else { return false }
    guard inputs.mode != .fallback else { return false }
    guard inputs.effects.allowsBlur else { return false }
    return inputs.hasHandover
}

/// Rounded clip API backing each Windows material visual (`RUNE_WIN_MATERIAL_CLIP`).
public enum WindowsClipKind: String, Sendable, Equatable, Hashable {
    case rectangle
    case geometric

    public static func parse(_ value: String?) -> WindowsClipKind {
        switch value?.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "geo", "geometric": return .geometric
        default: return .rectangle
        }
    }
}

/// Windows 11 backdrop brush/tint mode (`RUNE_WIN_MATERIAL_TINT`).
public enum WindowsTintMode: String, Sendable, Equatable, Hashable {
    case acrylic
    case flat
    case raw

    public static func parse(_ value: String?) -> WindowsTintMode {
        switch value?.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "flat", "subtle": return .flat
        case "raw", "none": return .raw
        default: return .acrylic
        }
    }
}

/// Parses a boolean diagnostic env var (`"1"`, `"true"`, `"TRUE"`, `"yes"`, `"YES"`).
public func parseWindowsBoolEnv(_ value: String?) -> Bool {
    switch value?.trimmingCharacters(in: .whitespacesAndNewlines) {
    case "1", "true", "TRUE", "yes", "YES": return true
    default: return false
    }
}

enum WindowsOverlayDiagnostics {
    static let omitLayered = omitLayered(in: ProcessInfo.processInfo.environment)

    static func omitLayered(in environment: [String: String]) -> Bool {
        parseWindowsBoolEnv(environment["RUNE_WIN_OVERLAY_NO_LAYERED"])
    }
}

/// Per-visual physical-pixel geometry and appearance for one pooled `SpriteVisual` (`windows::VisualSpec`).
public struct WindowsVisualSpec: Sendable, Equatable {
    public var offset: SIMD2<Float>
    public var size: SIMD2<Float>
    public var radius: Float
    public var opacity: Float
    public var clip: WindowsClipKind
    public var material: SystemMaterial
    public var params: MaterialParams
    public var dark: Bool
    public var tintMode: WindowsTintMode

    public init(
        offset: SIMD2<Float>,
        size: SIMD2<Float>,
        radius: Float,
        opacity: Float,
        clip: WindowsClipKind,
        material: SystemMaterial,
        params: MaterialParams,
        dark: Bool,
        tintMode: WindowsTintMode
    ) {
        self.offset = offset
        self.size = size
        self.radius = radius
        self.opacity = opacity
        self.clip = clip
        self.material = material
        self.params = params
        self.dark = dark
        self.tintMode = tintMode
    }

    public static func fromDraw(
        _ draw: MaterialDraw,
        clip: WindowsClipKind,
        tintMode: WindowsTintMode,
        dark: Bool
    ) -> WindowsVisualSpec {
        let w = max(Float(draw.rect.width), 0.0)
        let h = max(Float(draw.rect.height), 0.0)
        let maxR = min(w, h) * 0.5
        let radius = draw.radius.isFinite ? min(max(draw.radius, 0.0), maxR) : 0.0
        let opacity = draw.opacity.isFinite ? min(max(draw.opacity, 0.0), 1.0) : 0.0
        return WindowsVisualSpec(
            offset: SIMD2<Float>(Float(draw.rect.x), Float(draw.rect.y)),
            size: SIMD2<Float>(w, h),
            radius: radius,
            opacity: opacity,
            clip: clip,
            material: draw.material,
            params: draw.params,
            dark: dark,
            tintMode: tintMode
        )
    }
}

// MARK: - Windows Material Host Lifecycle State Machine (`windows::State` / `step`)

public enum WindowsMaterialState: Sendable, Equatable {
    case idle
    case active(hwnd: Int)
    case failed(hwnd: Int)
    case hostUnavailable
}

public enum WindowsMaterialEvent: Sendable, Equatable {
    case frame(hwnd: Int?, inputs: WindowsMaterialInputs, found: Bool)
    case policyChanged(policy: WindowsEffectsPolicy, hadMaterials: Bool)
    case activationFailed(hwnd: Int, found: Bool)
    case hostProbeUnavailable(found: Bool)
    case deviceLoss
    case teardown
}

public enum WindowsMaterialEffect: Sendable, Equatable {
    case activate(hwnd: Int)
    case teardown(hwnd: Int)
    case rebuildFrame
    case requestRedraw
}

public enum WindowsMaterialMachine {
    public static func step(
        state: inout WindowsMaterialState,
        event: WindowsMaterialEvent
    ) -> [WindowsMaterialEffect] {
        switch (state, event) {
        case (.hostUnavailable, _):
            return []
        case (.idle, .frame(let hwnd?, let inputs, true)) where isWindowsMaterialEligible(inputs):
            state = .active(hwnd: hwnd)
            return [.activate(hwnd: hwnd), .rebuildFrame]
        case (.idle, .frame):
            return []
        case (.active(let active), .frame(let hwnd, let inputs, let found)):
            let canRun = found && isWindowsMaterialEligible(inputs)
            if canRun && hwnd == active {
                return []
            }
            if canRun, let next = hwnd {
                state = .active(hwnd: next)
                return [.teardown(hwnd: active), .activate(hwnd: next)]
            }
            state = .idle
            return found ? [.teardown(hwnd: active), .rebuildFrame] : [.teardown(hwnd: active)]
        case (.failed(let failed), .frame(let hwnd, let inputs, let found)):
            if let h = hwnd, h != failed {
                state = .idle
                return step(state: &state, event: .frame(hwnd: hwnd, inputs: inputs, found: found))
            }
            return []
        case (.active(let hwnd), .policyChanged(let policy, _)) where !policy.allowsBlur:
            state = .idle
            return [.teardown(hwnd: hwnd), .requestRedraw]
        case (.idle, .policyChanged(let policy, true)) where policy.allowsBlur:
            return [.requestRedraw]
        case (_, .policyChanged):
            return []
        case (_, .hostProbeUnavailable(let found)):
            state = .hostUnavailable
            return found ? [.rebuildFrame] : []
        case (_, .activationFailed(let hwnd, let found)):
            state = .failed(hwnd: hwnd)
            return found ? [.rebuildFrame] : []
        case (.active(let hwnd), .teardown), (.active(let hwnd), .deviceLoss):
            state = .idle
            return [.teardown(hwnd: hwnd)]
        case (.failed, .teardown), (.failed, .deviceLoss):
            state = .idle
            return []
        case (.idle, .teardown), (.idle, .deviceLoss):
            return []
        }
    }
}

// MARK: - Windows 11 Acrylic Recipe & D2D1 Effect Graph (`windows/acrylic.rs`)

/// D2D1 `CLSID_D2D1Blend` mode for `D2D1_BLEND_MODE_COLOR` (`22`: WinUI Luminosity blend pass).
public let D2D1_BLEND_MODE_COLOR_VALUE: UInt32 = 22
/// D2D1 `CLSID_D2D1Blend` mode for `D2D1_BLEND_MODE_LUMINOSITY` (`23`: WinUI Color/Tint blend pass).
public let D2D1_BLEND_MODE_LUMINOSITY_VALUE: UInt32 = 23

/// Rec. 709 luma weights matching Direct2D saturation and CSS `filter: saturate()`.
public let ACRYLIC_LUMA_R: Float = 0.2126
public let ACRYLIC_LUMA_G: Float = 0.7152
public let ACRYLIC_LUMA_B: Float = 0.0722

/// WCAG >=4.5:1 flat-tint ARGB fallbacks (`#BF202022` dark, `#B8FCFCFC` light).
public let WINDOWS_FLAT_TINT_DARK: [UInt8] = [0xBF, 0x20, 0x20, 0x22]
public let WINDOWS_FLAT_TINT_LIGHT: [UInt8] = [0xB8, 0xFC, 0xFC, 0xFC]

public func windowsFlatTintColor(dark: Bool) -> [UInt8] {
    dark ? WINDOWS_FLAT_TINT_DARK : WINDOWS_FLAT_TINT_LIGHT
}

/// Quantized, hashable cache key for one compiled Acrylic `CompositionEffectBrush`.
public struct AcrylicBrushKey: Sendable, Equatable, Hashable {
    public var tintR: UInt8
    public var tintG: UInt8
    public var tintB: UInt8
    public var tintMilli: UInt16
    public var luminosityMilli: UInt16
    public var saturationCenti: UInt16

    public var tint: [UInt8] { [tintR, tintG, tintB] }

    public init(
        tint: [UInt8],
        tintMilli: UInt16,
        luminosityMilli: UInt16,
        saturationCenti: UInt16
    ) {
        self.tintR = tint.count > 0 ? tint[0] : 0
        self.tintG = tint.count > 1 ? tint[1] : 0
        self.tintB = tint.count > 2 ? tint[2] : 0
        self.tintMilli = tintMilli
        self.luminosityMilli = luminosityMilli
        self.saturationCenti = saturationCenti
    }
}

/// Resolved brush configuration for one pooled Windows `SpriteVisual`.
public enum AcrylicBrushChoice: Sendable, Equatable {
    case acrylic(key: AcrylicBrushKey)
    case flatTint(argb: [UInt8])
    case rawHostBackdrop
}

/// Pure brush-selection rule (`acrylic::resolve_brush_choice`).
public func resolveAcrylicBrushChoice(
    mode: WindowsTintMode,
    material: SystemMaterial,
    params: MaterialParams,
    dark: Bool,
    acrylicAvailable: Bool
) -> AcrylicBrushChoice {
    switch mode {
    case .acrylic where acrylicAvailable:
        let key = AcrylicRecipe.resolve(material: material, dark: dark, params: params).cacheKey()
        return .acrylic(key: key)
    case .acrylic, .flat:
        return .flatTint(argb: windowsFlatTintColor(dark: dark))
    case .raw:
        return .rawHostBackdrop
    }
}

/// Builds the 20-element 5x4 row-major `D2D_MATRIX_5X4_F` for `CLSID_D2D1ColorMatrix` (`acrylic::saturation_color_matrix`).
public func saturationColorMatrix(_ saturation: Float) -> [Float] {
    let s: Float = saturation.isFinite ? min(max(saturation, 0.0), MaterialParams.maxSaturation) : 1.0
    let inv = 1.0 - s
    let r = ACRYLIC_LUMA_R * inv
    let g = ACRYLIC_LUMA_G * inv
    let b = ACRYLIC_LUMA_B * inv
    return [
        r + s, r,     r,     0.0,
        g,     g + s, g,     0.0,
        b,     b,     b + s, 0.0,
        0.0,   0.0,   0.0,   1.0,
        0.0,   0.0,   0.0,   0.0,
    ]
}

private func srgbEncodeChannel(_ linear: Float) -> Float {
    let cl = linear.isFinite ? min(max(linear, 0.0), 1.0) : 0.0
    if cl <= 0.0031308 {
        return cl * 12.92
    }
    return 1.055 * powf(cl, 1.0 / 2.4) - 0.055
}

private func linearColorToSrgbRGB(_ c: Color) -> [UInt8] {
    func enc(_ v: Float) -> UInt8 {
        UInt8(min(max((srgbEncodeChannel(v) * 255.0).rounded(), 0.0), 255.0))
    }
    return [enc(c.r), enc(c.g), enc(c.b)]
}

/// Pure description of the Direct2D Acrylic effect graph (`acrylic::AcrylicGraphDesc`).
public struct AcrylicGraphDesc: Sendable, Equatable {
    public var saturationMatrix: [Float]?
    public var luminosityColor: SIMD4<Float>
    public var luminosityBlendMode: UInt32
    public var tintColor: SIMD4<Float>
    public var tintBlendMode: UInt32

    public init(
        saturationMatrix: [Float]?,
        luminosityColor: SIMD4<Float>,
        luminosityBlendMode: UInt32,
        tintColor: SIMD4<Float>,
        tintBlendMode: UInt32
    ) {
        self.saturationMatrix = saturationMatrix
        self.luminosityColor = luminosityColor
        self.luminosityBlendMode = luminosityBlendMode
        self.tintColor = tintColor
        self.tintBlendMode = tintBlendMode
    }
}

/// Windows 11 Acrylic Luminosity + Color (+ optional Saturation) parameters (`acrylic::AcrylicRecipe`).
public struct AcrylicRecipe: Sendable, Equatable {
    public var tint: [UInt8]
    public var tintOpacity: Float
    public var luminosityOpacity: Float
    public var saturation: Float

    public init(tint: [UInt8], tintOpacity: Float, luminosityOpacity: Float, saturation: Float = 1.0) {
        self.tint = tint
        self.tintOpacity = tintOpacity
        self.luminosityOpacity = luminosityOpacity
        self.saturation = saturation
    }

    /// Microsoft's published WinUI 3 Windows 11 Acrylic recipe for `(material, dark)`.
    public static func forMaterial(_ material: SystemMaterial, dark: Bool) -> AcrylicRecipe {
        switch (material, dark) {
        case (.sidebar, true):
            return AcrylicRecipe(tint: [0x20, 0x20, 0x20], tintOpacity: 0.50, luminosityOpacity: 0.96, saturation: 1.0)
        case (.sidebar, false):
            return AcrylicRecipe(tint: [0xF3, 0xF3, 0xF3], tintOpacity: 0.00, luminosityOpacity: 0.90, saturation: 1.0)
        case (.glass, true):
            return AcrylicRecipe(tint: [0x2C, 0x2C, 0x2C], tintOpacity: 0.00, luminosityOpacity: 0.85, saturation: 1.0)
        case (.glass, false):
            return AcrylicRecipe(tint: [0xFC, 0xFC, 0xFC], tintOpacity: 0.00, luminosityOpacity: 0.78, saturation: 1.0)
        case (_, true):
            return AcrylicRecipe(tint: [0x2C, 0x2C, 0x2C], tintOpacity: 0.15, luminosityOpacity: 0.96, saturation: 1.0)
        case (_, false):
            return AcrylicRecipe(tint: [0xFC, 0xFC, 0xFC], tintOpacity: 0.00, luminosityOpacity: 0.85, saturation: 1.0)
        }
    }

    /// Resolves `(material, dark)` with any per-element `MaterialParams` overrides applied.
    public static func resolve(material: SystemMaterial, dark: Bool, params: MaterialParams) -> AcrylicRecipe {
        let norm = params.normalized()
        var r = forMaterial(material, dark: dark)
        if let c = norm.tint {
            r.tint = linearColorToSrgbRGB(c)
        }
        if let t = norm.tintOpacity {
            r.tintOpacity = min(max(t, 0.0), 1.0)
        }
        if let l = norm.luminosityOpacity {
            r.luminosityOpacity = min(max(l, 0.0), 1.0)
        }
        if let s = norm.saturation {
            r.saturation = min(max(s, 0.0), MaterialParams.maxSaturation)
        }
        return r
    }

    public func cacheKey() -> AcrylicBrushKey {
        func qMilli(_ v: Float) -> UInt16 {
            UInt16(min(max((min(max(v, 0.0), 1.0) * 1000.0).rounded(), 0.0), 1000.0))
        }
        func qCenti(_ v: Float) -> UInt16 {
            UInt16(min(max((min(max(v, 0.0), MaterialParams.maxSaturation) * 100.0).rounded(), 0.0), 400.0))
        }
        return AcrylicBrushKey(
            tint: tint,
            tintMilli: qMilli(tintOpacity),
            luminosityMilli: qMilli(luminosityOpacity),
            saturationCenti: qCenti(saturation)
        )
    }

    public static func fromKey(_ key: AcrylicBrushKey) -> AcrylicRecipe {
        AcrylicRecipe(
            tint: key.tint,
            tintOpacity: Float(min(key.tintMilli, 1000)) / 1000.0,
            luminosityOpacity: Float(min(key.luminosityMilli, 1000)) / 1000.0,
            saturation: Float(min(key.saturationCenti, 400)) / 100.0
        )
    }

    public func graphDesc() -> AcrylicGraphDesc {
        let r = Float(tint.count > 0 ? tint[0] : 0) / 255.0
        let g = Float(tint.count > 1 ? tint[1] : 0) / 255.0
        let b = Float(tint.count > 2 ? tint[2] : 0) / 255.0
        let sat: Float = saturation.isFinite ? min(max(saturation, 0.0), MaterialParams.maxSaturation) : 1.0
        let satMatrix: [Float]? = abs(sat - 1.0) > 1e-4 ? saturationColorMatrix(sat) : nil
        return AcrylicGraphDesc(
            saturationMatrix: satMatrix,
            luminosityColor: SIMD4<Float>(r, g, b, min(max(luminosityOpacity, 0.0), 1.0)),
            luminosityBlendMode: D2D1_BLEND_MODE_COLOR_VALUE,
            tintColor: SIMD4<Float>(r, g, b, min(max(tintOpacity, 0.0), 1.0)),
            tintBlendMode: D2D1_BLEND_MODE_LUMINOSITY_VALUE
        )
    }

    public func luminosityARGB() -> [UInt8] {
        let a = UInt8(min(max((min(max(luminosityOpacity, 0.0), 1.0) * 255.0).rounded(), 0.0), 255.0))
        return [a, tint[0], tint[1], tint[2]]
    }

    public func tintARGB() -> [UInt8] {
        let a = UInt8(min(max((min(max(tintOpacity, 0.0), 1.0) * 255.0).rounded(), 0.0), 255.0))
        return [a, tint[0], tint[1], tint[2]]
    }
}

/// Applies a row-major Direct2D 5x4 color matrix to an opaque sRGB `[r, g, b]` color (`apply_color_matrix_srgb`).
public func applyColorMatrixSRGB(_ m: [Float], _ rgb: [Float]) -> [Float] {
    guard m.count == 20, rgb.count >= 3 else { return rgb }
    let r = rgb[0], g = rgb[1], b = rgb[2]
    let outR = r * m[0] + g * m[4] + b * m[8] + m[12] + m[16]
    let outG = r * m[1] + g * m[5] + b * m[9] + m[13] + m[17]
    let outB = r * m[2] + g * m[6] + b * m[10] + m[14] + m[18]
    return [min(max(outR, 0.0), 1.0), min(max(outG, 0.0), 1.0), min(max(outB, 0.0), 1.0)]
}

private func d2dLum(_ rgb: [Float]) -> Float {
    0.30 * rgb[0] + 0.59 * rgb[1] + 0.11 * rgb[2]
}

private func d2dSetLum(_ c: [Float], targetL: Float) -> [Float] {
    let d = targetL - d2dLum(c)
    var out = [c[0] + d, c[1] + d, c[2] + d]
    let l = d2dLum(out)
    let n = min(out[0], min(out[1], out[2]))
    let x = max(out[0], max(out[1], out[2]))
    if n < 0.0 && (l - n) > 1e-6 {
        for i in 0..<3 {
            out[i] = l + ((out[i] - l) * l) / (l - n)
        }
    }
    if x > 1.0 && (x - l) > 1e-6 {
        for i in 0..<3 {
            out[i] = l + ((out[i] - l) * (1.0 - l)) / (x - l)
        }
    }
    return [min(max(out[0], 0.0), 1.0), min(max(out[1], 0.0), 1.0), min(max(out[2], 0.0), 1.0)]
}

/// Simulates Direct2D's Acrylic Luminosity + Color (+ optional Saturation) blend on an sRGB backdrop (`simulate_acrylic_srgb`).
public func simulateAcrylicSRGB(_ recipe: AcrylicRecipe, backdrop: [Float]) -> [Float] {
    let g = recipe.graphDesc()
    let base = g.saturationMatrix.map { applyColorMatrixSRGB($0, backdrop) } ?? backdrop
    let lumFg = [g.luminosityColor.x, g.luminosityColor.y, g.luminosityColor.z]
    let lumA = g.luminosityColor.w
    let lumBlended = d2dSetLum(base, targetL: d2dLum(lumFg))
    let afterLum = [
        min(max(lumBlended[0] * lumA + base[0] * (1.0 - lumA), 0.0), 1.0),
        min(max(lumBlended[1] * lumA + base[1] * (1.0 - lumA), 0.0), 1.0),
        min(max(lumBlended[2] * lumA + base[2] * (1.0 - lumA), 0.0), 1.0),
    ]
    let tintFg = [g.tintColor.x, g.tintColor.y, g.tintColor.z]
    let tintA = g.tintColor.w
    let colorBlended = d2dSetLum(tintFg, targetL: d2dLum(afterLum))
    return [
        min(max(colorBlended[0] * tintA + afterLum[0] * (1.0 - tintA), 0.0), 1.0),
        min(max(colorBlended[1] * tintA + afterLum[1] * (1.0 - tintA), 0.0), 1.0),
        min(max(colorBlended[2] * tintA + afterLum[2] * (1.0 - tintA), 0.0), 1.0),
    ]
}

/// Evaluates straight SourceOver compositing of an ARGB flat tint over an opaque sRGB backdrop (`simulate_flat_tint_srgb`).
public func simulateFlatTintSRGB(_ argb: [UInt8], backdrop: [Float]) -> [Float] {
    let a = Float(argb[0]) / 255.0
    let fg = [Float(argb[1]) / 255.0, Float(argb[2]) / 255.0, Float(argb[3]) / 255.0]
    return [
        min(max(fg[0] * a + backdrop[0] * (1.0 - a), 0.0), 1.0),
        min(max(fg[1] * a + backdrop[1] * (1.0 - a), 0.0), 1.0),
        min(max(fg[2] * a + backdrop[2] * (1.0 - a), 0.0), 1.0),
    ]
}

/// WCAG 2.1 contrast ratio between two sRGB colors in `0...1` (`wcag_contrast`).
public func wcagContrast(_ a: [Float], _ b: [Float]) -> Float {
    func lin(_ c: Float) -> Float {
        c <= 0.03928 ? c / 12.92 : powf((c + 0.055) / 1.055, 2.4)
    }
    func lum(_ c: [Float]) -> Float {
        0.2126 * lin(c[0]) + 0.7152 * lin(c[1]) + 0.0722 * lin(c[2])
    }
    let la = lum(a), lb = lum(b)
    let hi = max(la, lb), lo = min(la, lb)
    return (hi + 0.05) / (lo + 0.05)
}

// MARK: - Single Host-Availability Probe & Bounded Acrylic Brush Cache (`windows/probe.rs`)

public enum WindowsHostUnavailableReason: Sendable, Equatable {
    case unsupportedBuild
    case dwmCompositionDisabled(String)
    case dispatcherQueue(String)
    case compositor(String)
    case hostBackdropBrush(String)
}

public enum WindowsHostAvailability: Sendable, Equatable {
    case available(build: UInt32)
    case unavailable(build: UInt32?, reason: WindowsHostUnavailableReason)

    public func summary() -> String {
        switch self {
        case .available(let build):
            return "Windows build \(build): compositor available"
        case .unavailable(let build, let reason):
            let buildStr = build.map { "Windows build \($0)" } ?? "Windows build unknown"
            switch reason {
            case .unsupportedBuild:
                return "\(buildStr): requires build \(WINDOWS_MIN_HOST_BACKDROP_BUILD)+ for DWMWA_USE_HOSTBACKDROPBRUSH"
            case .dwmCompositionDisabled(let err):
                return "\(buildStr): DwmIsCompositionEnabled unavailable (\(err))"
            case .dispatcherQueue(let err):
                return "\(buildStr): CreateDispatcherQueueController failed (\(err))"
            case .compositor(let err):
                return "\(buildStr): Compositor::new failed (\(err))"
            case .hostBackdropBrush(let err):
                return "\(buildStr): CreateHostBackdropBrush failed (\(err))"
            }
        }
    }
}

public protocol WindowsHostProbeSeam {
    associatedtype CompositorHandle
    associatedtype BackdropBrushHandle

    mutating func windowsBuild() -> UInt32?
    mutating func dwmCompositionEnabled() -> Result<Bool, WindowsMaterialError>
    mutating func ensureDispatcherQueue() -> Result<Void, WindowsMaterialError>
    mutating func createCompositor() -> Result<CompositorHandle, WindowsMaterialError>
    mutating func createHostBackdropBrush(compositor: CompositorHandle) -> Result<BackdropBrushHandle, WindowsMaterialError>
    mutating func closeBackdropBrush(_ brush: BackdropBrushHandle)
    mutating func closeCompositor(_ compositor: CompositorHandle)
}

public struct WindowsMaterialError: Error, Sendable, Equatable, CustomStringConvertible, ExpressibleByStringLiteral {
    public let message: String
    public init(_ message: String) { self.message = message }
    public init(stringLiteral value: String) { self.message = value }
    public var description: String { message }
}

/// Runs the single Windows 11 host-availability probe (`probe::probe_host_with`).
public func probeWindowsHost<S: WindowsHostProbeSeam>(seam: inout S) -> WindowsHostAvailability {
    let build = seam.windowsBuild()
    guard let buildNum = build, buildNum >= WINDOWS_MIN_HOST_BACKDROP_BUILD else {
        return .unavailable(build: build, reason: .unsupportedBuild)
    }
    switch seam.dwmCompositionEnabled() {
    case .success(true):
        break
    case .success(false):
        return .unavailable(build: buildNum, reason: .dwmCompositionDisabled("DwmIsCompositionEnabled returned FALSE"))
    case .failure(let err):
        return .unavailable(build: buildNum, reason: .dwmCompositionDisabled(err.message))
    }
    if case .failure(let err) = seam.ensureDispatcherQueue() {
        return .unavailable(build: buildNum, reason: .dispatcherQueue(err.message))
    }
    let compositor: S.CompositorHandle
    switch seam.createCompositor() {
    case .success(let c):
        compositor = c
    case .failure(let err):
        return .unavailable(build: buildNum, reason: .compositor(err.message))
    }
    let backdrop: S.BackdropBrushHandle
    switch seam.createHostBackdropBrush(compositor: compositor) {
    case .success(let b):
        backdrop = b
    case .failure(let err):
        seam.closeCompositor(compositor)
        return .unavailable(build: buildNum, reason: .hostBackdropBrush(err.message))
    }
    seam.closeBackdropBrush(backdrop)
    seam.closeCompositor(compositor)
    return .available(build: buildNum)
}

/// Maximum resident Acrylic brushes cached per target (`MAX_ACRYLIC_CACHE_ENTRIES`).
public let MAX_ACRYLIC_CACHE_ENTRIES: Int = MAX_NATIVE_MATERIALS_CAP

/// Bounded per-target LRU cache of compiled Acrylic brushes with fail-latching (`probe::AcrylicBrushCache`).
public final class AcrylicBrushCache<Brush> {
    private var brushes: [AcrylicBrushKey: (brush: Brush, stamp: UInt64)] = [:]
    private var clock: UInt64 = 0
    public let maxEntries: Int
    public private(set) var isFailed: Bool = false

    public init(maxEntries: Int = MAX_ACRYLIC_CACHE_ENTRIES) {
        self.maxEntries = max(1, maxEntries)
    }

    public var count: Int { brushes.count }

    public func getOrCreate(
        key: AcrylicBrushKey,
        create: (AcrylicBrushKey) -> Result<Brush, WindowsMaterialError>,
        close: (Brush) -> Void
    ) -> Result<Brush?, WindowsMaterialError> {
        if isFailed {
            return .success(nil)
        }
        clock &+= 1
        let stamp = clock
        if var existing = brushes[key] {
            existing.stamp = stamp
            brushes[key] = existing
            return .success(existing.brush)
        }
        switch create(key) {
        case .success(let brush):
            brushes[key] = (brush, stamp)
            return .success(brush)
        case .failure(let err):
            isFailed = true
            let evicted = Array(brushes.values)
            brushes.removeAll()
            for entry in evicted {
                close(entry.brush)
            }
            return .failure(err)
        }
    }

    /// Evicts and closes the least-recently-used entries not satisfying `inUse` until within `maxEntries`.
    public func evictUnused(inUse: (AcrylicBrushKey) -> Bool, close: (Brush) -> Void) {
        while brushes.count > maxEntries {
            let victim = brushes
                .filter { !inUse($0.key) }
                .min { $0.value.stamp < $1.value.stamp }?.key
            guard let victim, let removed = brushes.removeValue(forKey: victim) else { break }
            close(removed.brush)
        }
    }

    public func clear(close: (Brush) -> Void) {
        let evicted = Array(brushes.values)
        brushes.removeAll()
        for entry in evicted {
            close(entry.brush)
        }
    }
}

/// All six `(SystemMaterial, dark)` pairs compiled by the Windows 11 Acrylic backend.
public let ALL_WINDOWS_ACRYLIC_VARIANTS: [(SystemMaterial, Bool)] = [
    (.glass, false),
    (.glass, true),
    (.popover, false),
    (.popover, true),
    (.sidebar, false),
    (.sidebar, true),
]

/// Seam for compiling Acrylic brushes without opening a window (`probe::AcrylicFactorySeam`).
public protocol AcrylicFactorySeam: WindowsHostProbeSeam {
    associatedtype EffectBrushHandle

    mutating func createAcrylicBrush(
        compositor: CompositorHandle,
        backdrop: BackdropBrushHandle,
        recipe: AcrylicRecipe
    ) -> Result<EffectBrushHandle, WindowsMaterialError>

    mutating func closeEffectBrush(_ brush: EffectBrushHandle)
}

/// Compiles `recipes` and closes every created COM handle in reverse order even on partial failure (`compile_acrylic_recipes_with`).
public func compileAcrylicRecipes<S: AcrylicFactorySeam>(
    seam: inout S,
    recipes: [AcrylicRecipe]
) -> Result<Int, WindowsMaterialError> {
    if case .failure(let err) = seam.ensureDispatcherQueue() { return .failure(err) }
    let compositor: S.CompositorHandle
    switch seam.createCompositor() {
    case .success(let c): compositor = c
    case .failure(let err): return .failure(err)
    }
    let backdrop: S.BackdropBrushHandle
    switch seam.createHostBackdropBrush(compositor: compositor) {
    case .success(let b): backdrop = b
    case .failure(let err):
        seam.closeCompositor(compositor)
        return .failure(err)
    }
    var brushes: [S.EffectBrushHandle] = []
    brushes.reserveCapacity(recipes.count)
    var failure: WindowsMaterialError? = nil
    recipeLoop: for recipe in recipes {
        switch seam.createAcrylicBrush(compositor: compositor, backdrop: backdrop, recipe: recipe) {
        case .success(let brush): brushes.append(brush)
        case .failure(let err):
            failure = err
            break recipeLoop
        }
    }
    let compiled = brushes.count
    for brush in brushes.reversed() {
        seam.closeEffectBrush(brush)
    }
    seam.closeBackdropBrush(backdrop)
    seam.closeCompositor(compositor)
    if let failure { return .failure(failure) }
    return .success(compiled)
}

// MARK: - Windows Material Seam & Controller (`windows::WindowsMaterialSeam` / `Controller`)

public protocol WindowsMaterialSeam {
    mutating func probeHost() -> WindowsHostAvailability
    mutating func setHandoverTopmost(hwnd: Int, topmost: Bool) -> Result<Void, WindowsMaterialError>
    mutating func setHostBackdropBrush(hwnd: Int, enabled: Bool) -> Result<Void, WindowsMaterialError>
    mutating func createTarget(hwnd: Int) -> Result<Void, WindowsMaterialError>
    mutating func destroyTarget()
    mutating func createVisual(slotId: Int) -> Result<Void, WindowsMaterialError>
    mutating func updateVisual(slotId: Int, spec: WindowsVisualSpec) -> Result<Void, WindowsMaterialError>
    mutating func hideVisual(slotId: Int) -> Result<Void, WindowsMaterialError>
    mutating func removeVisual(slotId: Int)
    mutating func commit() -> Result<Void, WindowsMaterialError>
}

public extension WindowsMaterialSeam {
    mutating func probeHost() -> WindowsHostAvailability {
        .available(build: WINDOWS_MIN_HOST_BACKDROP_BUILD)
    }
}

/// Pure controller managing Windows 11 material activation, visual syncing, pooling, and rollback (`windows::Controller`).
public final class WindowsMaterialController {
    private struct PooledSlot {
        let id: Int
        let material: SystemMaterial
        var owner: UInt64?
        var lastSpec: WindowsVisualSpec?
    }

    public let mode: MaterialMode
    public let clip: WindowsClipKind
    public let tint: WindowsTintMode
    public private(set) var state: WindowsMaterialState = .idle
    public private(set) var hostAvailability: WindowsHostAvailability?
    private var hadMaterials: Bool = false
    private var nextSlotId: Int = 0
    private var slots: [PooledSlot] = []

    public init(
        mode: MaterialMode = .auto,
        clip: WindowsClipKind = .rectangle,
        tint: WindowsTintMode = .acrylic
    ) {
        self.mode = mode
        self.clip = clip
        self.tint = tint
    }

    public var isNative: Bool {
        if case .active = state { return true }
        return false
    }

    public func update<S: WindowsMaterialSeam>(
        hwnd: Int?,
        inputs: WindowsMaterialInputs,
        found: Bool,
        seam: inout S
    ) -> Bool {
        let wasActive = isNative
        hadMaterials = found
        let effects = WindowsMaterialMachine.step(
            state: &state,
            event: .frame(hwnd: hwnd, inputs: inputs, found: found)
        )
        var rebuild = false
        for effect in effects {
            switch effect {
            case .activate(let h):
                if hostAvailability == nil {
                    hostAvailability = seam.probeHost()
                }
                if case .unavailable = hostAvailability {
                    let failEffects = WindowsMaterialMachine.step(
                        state: &state,
                        event: .hostProbeUnavailable(found: wasActive && found)
                    )
                    return failEffects.contains(.rebuildFrame)
                }
                if case .failure = activate(hwnd: h, seam: &seam) {
                    let failEffects = WindowsMaterialMachine.step(
                        state: &state,
                        event: .activationFailed(hwnd: h, found: wasActive && found)
                    )
                    return failEffects.contains(.rebuildFrame)
                }
            case .teardown(let h):
                teardownActive(hwnd: h, seam: &seam)
            case .rebuildFrame:
                rebuild = true
            case .requestRedraw:
                break
            }
        }
        return rebuild
    }

    public func onPolicyChanged<S: WindowsMaterialSeam>(
        _ policy: WindowsEffectsPolicy,
        seam: inout S
    ) -> Bool {
        let effects = WindowsMaterialMachine.step(
            state: &state,
            event: .policyChanged(policy: policy, hadMaterials: hadMaterials)
        )
        var redraw = false
        for effect in effects {
            switch effect {
            case .teardown(let h): teardownActive(hwnd: h, seam: &seam)
            case .requestRedraw: redraw = true
            case .activate, .rebuildFrame: break
            }
        }
        return redraw
    }

    public func present<S: WindowsMaterialSeam>(
        draws: [MaterialDraw],
        dark: Bool,
        seam: inout S,
        present presentFn: () -> Void
    ) -> Bool {
        presentFn()
        guard case .active(let hwnd) = state else { return true }
        let capped = Array(draws.prefix(MAX_NATIVE_MATERIALS_CAP))
        if capped.isEmpty {
            teardown(seam: &seam)
            return true
        }

        // Assign slots preserving owner identity, else free slot of same material.
        var taken = Array(repeating: false, count: slots.count)
        var assigned: [Int?] = Array(repeating: nil, count: capped.count)
        for (i, draw) in capped.enumerated() {
            if let v = slots.indices.first(where: { !taken[$0] && slots[$0].material == draw.material && slots[$0].owner == draw.id }) {
                taken[v] = true
                assigned[i] = v
            }
        }
        for (i, draw) in capped.enumerated() where assigned[i] == nil {
            if let v = slots.indices.first(where: { !taken[$0] && slots[$0].material == draw.material }) {
                taken[v] = true
                assigned[i] = v
            }
        }

        var changed = false
        var activeIndices = Array(repeating: false, count: slots.count)
        for (i, draw) in capped.enumerated() {
            let k: Int
            if let existing = assigned[i] {
                k = existing
            } else {
                let slotId = nextSlotId
                nextSlotId += 1
                if case .failure = seam.createVisual(slotId: slotId) {
                    rollbackAndLatch(hwnd: hwnd, seam: &seam)
                    return false
                }
                slots.append(PooledSlot(id: slotId, material: draw.material, owner: nil, lastSpec: nil))
                activeIndices.append(false)
                k = slots.count - 1
            }
            activeIndices[k] = true
            slots[k].owner = draw.id
            let spec = WindowsVisualSpec.fromDraw(draw, clip: clip, tintMode: tint, dark: dark)
            if slots[k].lastSpec != spec {
                if case .failure = seam.updateVisual(slotId: slots[k].id, spec: spec) {
                    rollbackAndLatch(hwnd: hwnd, seam: &seam)
                    return false
                }
                slots[k].lastSpec = spec
                changed = true
            }
        }

        for k in slots.indices where !activeIndices[k] && slots[k].lastSpec != nil {
            if case .failure = seam.hideVisual(slotId: slots[k].id) {
                rollbackAndLatch(hwnd: hwnd, seam: &seam)
                return false
            }
            slots[k].lastSpec = nil
            slots[k].owner = nil
            changed = true
        }

        // Keep at most one spare visual per material kind (matches macOS pooling bounds).
        var k = slots.count
        while k > 0 {
            k -= 1
            if slots[k].lastSpec == nil && slots[..<k].contains(where: { $0.lastSpec == nil && $0.material == slots[k].material }) {
                let removed = slots.remove(at: k)
                seam.removeVisual(slotId: removed.id)
                changed = true
            }
        }

        if changed, case .failure = seam.commit() {
            rollbackAndLatch(hwnd: hwnd, seam: &seam)
            return false
        }
        return true
    }

    public func teardown<S: WindowsMaterialSeam>(seam: inout S) {
        hadMaterials = false
        for effect in WindowsMaterialMachine.step(state: &state, event: .teardown) {
            if case .teardown(let h) = effect {
                teardownActive(hwnd: h, seam: &seam)
            }
        }
    }

    public func onDeviceLoss<S: WindowsMaterialSeam>(seam: inout S) {
        hadMaterials = false
        for effect in WindowsMaterialMachine.step(state: &state, event: .deviceLoss) {
            if case .teardown(let h) = effect {
                teardownActive(hwnd: h, seam: &seam)
            }
        }
    }

    private func activate<S: WindowsMaterialSeam>(hwnd: Int, seam: inout S) -> Result<Void, WindowsMaterialError> {
        if case .failure(let err) = seam.setHandoverTopmost(hwnd: hwnd, topmost: true) {
            state = .failed(hwnd: hwnd)
            return .failure(err)
        }
        if case .failure(let err) = seam.createTarget(hwnd: hwnd) {
            seam.destroyTarget()
            _ = seam.setHandoverTopmost(hwnd: hwnd, topmost: false)
            state = .failed(hwnd: hwnd)
            return .failure(err)
        }
        if case .failure(let err) = seam.setHostBackdropBrush(hwnd: hwnd, enabled: true) {
            seam.destroyTarget()
            _ = seam.setHostBackdropBrush(hwnd: hwnd, enabled: false)
            _ = seam.setHandoverTopmost(hwnd: hwnd, topmost: false)
            state = .failed(hwnd: hwnd)
            return .failure(err)
        }
        state = .active(hwnd: hwnd)
        return .success(())
    }

    private func teardownActive<S: WindowsMaterialSeam>(hwnd: Int, seam: inout S) {
        slots.removeAll()
        seam.destroyTarget()
        _ = seam.setHostBackdropBrush(hwnd: hwnd, enabled: false)
        _ = seam.setHandoverTopmost(hwnd: hwnd, topmost: false)
    }

    private func rollbackAndLatch<S: WindowsMaterialSeam>(hwnd: Int, seam: inout S) {
        teardownActive(hwnd: hwnd, seam: &seam)
        state = .failed(hwnd: hwnd)
    }
}
