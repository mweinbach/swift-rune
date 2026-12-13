import Foundation

extension SystemAccent {
    static func fromAndroid(argb: Int32?, selection: Int32?) -> SystemAccent {
        func decode(_ signed: Int32) -> Color {
            let value = UInt32(bitPattern: signed)
            return Color.srgb(Float(value >> 16 & 255) / 255, Float(value >> 8 & 255) / 255,
                              Float(value & 255) / 255, Float(value >> 24) / 255)
        }
        var accent = Self.default
        if let argb {
            let color = decode(argb)
            accent = Self(lightAccent: color, darkAccent: color)
        }
        if let selection {
            let tint = decode(selection)
            accent = accent.withSelection(light: tint, dark: tint)
        }
        return accent
    }
}

/// Settings from the owning Activity or SurfaceView. The JNI transport is
/// separate from accessibility tree observation and remains live without AT.
public extension AndroidMachine {
    static func androidAnimatorScaleIsReduced(_ scale: Float?, animatorsEnabled: Bool?) -> Bool {
        scale == 0 || animatorsEnabled == false
    }

    static func androidContrastIsIncreased(_ highTextContrastEnabled: Bool, uiModeContrast: Float?) -> Bool {
        highTextContrastEnabled || (uiModeContrast.map { $0.isFinite && $0 >= 0.5 } ?? false)
    }
}

final class AndroidHostSettings {
    private let forceReducedMotion: Bool
    private let ime: AndroidImeInsetSession

    init(forceReducedMotion: Bool = false, ime: AndroidImeInsetSession = AndroidImeInsetSession()) {
        self.ime = ime
        self.forceReducedMotion = forceReducedMotion
    }

    private struct Preferences: Decodable {
        let fontScale: Float
        let touch: Bool
        let accent: Int32?
        let selection: Int32?
        let blurEnabled: Bool?
        let animatorScale: Float?
        let animatorsEnabled: Bool?
        let highTextContrast: Bool?
        let uiContrast: Float?
        let languages: [String]?
        let is24Hour: Bool?
    }
    private struct Folds: Decodable {
        let values: [Int32]
        let density: Float
    }
    private struct Insets: Decodable {
        let safe: [Float]
        let ime: Float
        let density: Float
    }
    private var touchControls: Bool?

    private final class NativePreferences: @unchecked Sendable {
        let lock = NSLock()
        var reduced = false
        var motion = false
        var contrast = false
    }
    private static let transparency = NativePreferences()
    static var reducedMotion: Bool { transparency.lock.withLock { transparency.motion } }
    static var increasedContrast: Bool { transparency.lock.withLock { transparency.contrast } }
    static var reducedTransparency: Bool { transparency.lock.withLock { transparency.reduced } }

    /// Returns nil for unrelated bridge messages and false for malformed or
    /// unchanged settings. An input device can change the active pointer
    /// without a subsequent blur-state update overriding that choice.
    func apply<State>(_ operation: String, data: Data, to runtime: Runtime<State>,
                      pages: AndroidPageStack? = nil) -> Bool? {
        if let event = ime.decode(operation, data: data) {
            guard let keyboard = ime.animation.step(event), keyboard != runtime.keyboardInset() else { return false }
            runtime.setKeyboardInset(keyboard)
            pages?.setKeyboardInset(keyboard)
            return true
        }
        let decoder = JSONDecoder()
        switch operation {
        case "displayFeatures":
            guard let folds = try? decoder.decode(Folds.self, from: data) else { return false }
            let features = AndroidMachine.decodeDisplayFeatures(folds.values, scale: folds.density)
            let changed = runtime.setDisplayFeatures(features)
            pages?.setDisplayFeatures(features)
            return changed
        case "windowInsets":
            guard let packet = try? decoder.decode(Insets.self, from: data), packet.safe.count == 4,
                  packet.density.isFinite, packet.density > 0 else { return false }
            let safe = SIMD4<Float>(packet.safe.map { max(0, $0) / packet.density })
            let keyboard = max(0, packet.ime) / packet.density
            var changed = runtime.setSafeAreaInsets(safe)
            pages?.setSafeArea(safe)
            if let settled = ime.animation.windowInsets(keyboard: keyboard) {
                changed = changed || runtime.keyboardInset() != settled
                runtime.setKeyboardInset(settled)
                pages?.setKeyboardInset(settled)
            }
            return changed
        case "systemSettings":
            guard let value = try? decoder.decode(Preferences.self, from: data) else { return false }
            let accent = SystemAccent.fromAndroid(argb: value.accent, selection: value.selection)
            let reduced = value.blurEnabled == false
            let motion = AndroidMachine.androidAnimatorScaleIsReduced(
                value.animatorScale, animatorsEnabled: value.animatorsEnabled
            )
            let contrast = AndroidMachine.androidContrastIsIncreased(
                value.highTextContrast == true, uiModeContrast: value.uiContrast
            )
            #if os(Android)
            SystemAccent.setCurrent(accent)
            Self.transparency.lock.withLock {
                Self.transparency.reduced = reduced
                Self.transparency.motion = motion
                Self.transparency.contrast = contrast
            }
            #endif
            let effective = reduced || SystemPreferences.reducedTransparencyPreset()
            let effectiveMotion = motion || forceReducedMotion
            let effectiveContrast = contrast || SystemPreferences.increasedContrastPreset()
            let scale = AndroidMachine.sanitizeTextScale(value.fontScale)
            var changed = runtime.systemAccent() != accent || runtime.systemReducedTransparency() != effective
                || runtime.systemTextScale() != scale
                || runtime.systemReducedMotion() != effectiveMotion || runtime.systemIncreasedContrast() != effectiveContrast
            if let is24 = value.is24Hour {
                let cycle = HourCycle.setAndroidIs24Hour(is24)
                changed = runtime.syncOSHourCycleEvent(cycle) || changed
                changed = (pages?.setHourCycle(cycle) ?? false) || changed
            }
            if let languages = value.languages {
                changed = runtime.receivePlatformLanguages(languages) || changed
            }
            if touchControls != value.touch {
                touchControls = value.touch
                changed = runtime.setPrimaryPointer(value.touch ? .touch : .hover) || changed
            }
            runtime.setSystemAccent(accent)
            runtime.setSystemReducedTransparency(effective)
            runtime.setSystemTextScale(scale)
            runtime.setSystemReducedMotion(effectiveMotion)
            runtime.setSystemIncreasedContrast(effectiveContrast)
            pages?.setAccent(accent)
            pages?.setReducedTransparency(effective)
            pages?.setReducedMotion(effectiveMotion)
            pages?.setIncreasedContrast(effectiveContrast)
            pages?.setTouchControls(value.touch)
            pages?.setTextScale(scale)
            return changed
        default: return nil
        }
    }
}
