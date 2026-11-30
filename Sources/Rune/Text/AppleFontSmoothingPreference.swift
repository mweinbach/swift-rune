import Foundation
#if !os(WASI) && canImport(CoreFoundation)
import CoreFoundation
#endif

/// The user's `AppleFontSmoothing` preference (`text/macos.rs::smoothing_allowed_by_user`,
/// `text/coretext_match.rs::smoothing_allowed_by_user`, upstream `#954`).
///
/// Retina-like text follows `AppleFontSmoothing` 0 on macOS, as AppKit, SwiftUI and GPUI do:
/// `FontSmoothing.on` then draws as `.off` (the `ApplePipeline.unsmoothed` pipeline). The value
/// is read once per process, from this app's domain or the global one
/// (`CFPreferencesCopyAppValue(…, kCFPreferencesCurrentApplication)`); a string counts as its
/// number, as `NSUserDefaults` reads one. Off macOS smoothing stays allowed.
public enum AppleFontSmoothingPreference {
    /// The integer level a preference value holds: a number as is, a string parsed (trimmed) as an
    /// integer, anything else `nil` (`value.downcast::<CFNumber>()` / `CFString` → `parse::<i64>`).
    /// A `CFBoolean` (`defaults write … -bool false`) is neither a `CFNumber` nor a `CFString`, so
    /// it reads as `nil` and smoothing stays on, as upstream's downcasts fail for it.
    public static func level(from value: Any?) -> Int64? {
        guard let value else { return nil }
        #if canImport(Darwin)
        let cf = value as CFTypeRef
        let type = CFGetTypeID(cf)
        if type == CFNumberGetTypeID() {
            // `CFNumber::as_i64`: `CFNumberGetValue(…, SInt64Type)` reporting a lossy conversion
            // (a fraction such as `-float 0.5`, or out of range) gives `None`.
            var v: Int64 = 0
            return CFNumberGetValue((cf as! CFNumber), .sInt64Type, &v) ? v : nil
        }
        if type == CFStringGetTypeID() {
            return Int64((cf as! String).trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return nil
        #else
        if let string = value as? String {
            return Int64(string.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        guard let number = value as? NSNumber else { return nil }
        #if !os(WASI) && canImport(CoreFoundation)
        guard CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        #else
        guard type(of: number) != type(of: NSNumber(value: true)) else { return nil }
        #endif
        return Int64(exactly: number)
        #endif
    }

    /// Apple's standard default font-smoothing strength (`2` = medium) when `AppleFontSmoothing` is unset.
    public static let defaultLevel: Int = 2

    /// Parses a preference value into Apple's integer smoothing level `0...3`
    /// (`0` = off, `1` = light, `2` = medium/default, `3` = strong).
    /// Unset or non-integer values return `defaultLevel` (`2`).
    public static func parseLevel(_ value: Any?) -> Int {
        guard let raw = level(from: value) else {
            return defaultLevel
        }
        return min(3, max(0, Int(clamping: raw)))
    }

    /// Reads the live `AppleFontSmoothing` level (`0...3`) fresh on demand from `CFPreferences`.
    /// Off macOS (or when unset), returns `defaultLevel` (`2`).
    public static func currentLevel() -> Int {
        #if os(macOS)
        let key = "AppleFontSmoothing" as CFString
        let value = CFPreferencesCopyAppValue(key, kCFPreferencesCurrentApplication)
        return parseLevel(value)
        #else
        return defaultLevel
        #endif
    }

    /// Whether a preference value lets text smooth: false only when it reads 0 (`level != Some(0)`).
    public static func allows(value: Any?) -> Bool {
        level(from: value) != 0
    }

    /// `AppleFontSmoothing` read once (`OnceLock`); true off macOS.
    public static let smoothingAllowedByUser: Bool = {
        #if os(macOS)
        let key = "AppleFontSmoothing" as CFString
        guard let value = CFPreferencesCopyAppValue(key, kCFPreferencesCurrentApplication) else {
            return true
        }
        return allows(value: value)
        #else
        return true
        #endif
    }()
}

extension FontSmoothing {
    /// `FontSmoothing::pipeline` with the user's preference given: `.on` draws as `.off` when the
    /// user turned smoothing off (`AppleFontSmoothing` 0); otherwise every stage for smoothed modes
    /// and all but the dilation for the rest.
    public func pipeline(smoothingAllowedByUser allowed: Bool) -> ApplePipeline {
        let resolved = (self == .systemDefault) ? Self.classic : self
        if resolved == .on && !allowed {
            return .unsmoothed
        }
        return isEnabled ? .smoothed : .unsmoothed
    }
}
