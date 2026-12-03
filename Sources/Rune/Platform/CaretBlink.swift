import Foundation
#if os(Windows)
import WinSDK
#endif

// =============================================================================
// Platform Caret Blink Timing (`platform/caret_blink.rs`, commit `7c3ebc0fd`)
// =============================================================================

/// System caret blink durations in seconds: visible (`on`) followed by hidden (`off`).
/// `nil` where `CaretBlinkTiming?` is stored means the user disabled blinking (steady caret).
public struct CaretBlinkTiming: Sendable, Equatable, Hashable {
    /// Default symmetric on/off blink duration in milliseconds where the platform exposes no rate.
    public static let defaultBlinkMs: Double = 500.0
    /// Default AppKit on/off blink duration in milliseconds when `NSUserDefaults` omits the keys.
    public static let macOSDefaultBlinkMs: Double = 560.0
    /// Default Windows on/off blink duration in milliseconds when `GetCaretBlinkTime` fails (0).
    public static let windowsDefaultBlinkMs: Double = 530.0
    /// Minimum allowed on/off phase in milliseconds to prevent spin from malformed OS settings.
    public static let minBlinkMs: Double = 50.0
    /// Maximum allowed on/off phase in milliseconds.
    public static let maxBlinkMs: Double = 60_000.0
    /// Bounds for a Linux full-cycle `cursor-blink-time` / `CursorBlinkRate` value in milliseconds
    /// (half on, half off).
    public static let minLinuxCycleMs: UInt32 = 100
    public static let maxLinuxCycleMs: UInt32 = 120_000

    /// Fallback timing (0.5 s on, 0.5 s off) for web, headless, and platforms without a system rate.
    public static let `default` = CaretBlinkTiming(
        on: defaultBlinkMs / 1000.0,
        off: defaultBlinkMs / 1000.0
    )

    /// Visible phase duration in seconds.
    public var on: Double
    /// Hidden phase duration in seconds.
    public var off: Double

    public init(on: Double, off: Double) {
        self.on = on
        self.off = off
    }

    /// Builds a timing from millisecond on/off periods, returning `nil` when either side is
    /// non-positive or non-finite (steady caret), and clamping positive values to
    /// `minBlinkMs...maxBlinkMs`.
    @inline(__always)
    public static func fromMillis(onMs: Double, offMs: Double) -> CaretBlinkTiming? {
        guard onMs.isFinite, offMs.isFinite, onMs > 0.0, offMs > 0.0 else {
            return nil
        }
        return CaretBlinkTiming(
            on: min(max(onMs, minBlinkMs), maxBlinkMs) / 1000.0,
            off: min(max(offMs, minBlinkMs), maxBlinkMs) / 1000.0
        )
    }

    /// Builds a timing from second on/off periods, returning `nil` when either side is
    /// non-positive or non-finite, and clamping positive values to the safe millisecond range.
    @inline(__always)
    public static func fromSeconds(on: Double, off: Double) -> CaretBlinkTiming? {
        fromMillis(onMs: on * 1000.0, offMs: off * 1000.0)
    }

    /// Returns the `(on, off)` durations in seconds.
    @inline(__always)
    public var secondsPair: (Double, Double) {
        (on, off)
    }
}

/// Native caret blink timing queries and per-platform decoders (`platform/caret_blink.rs`).
public enum CaretBlink {
    /// Decodes Windows' `GetCaretBlinkTime()` return value (milliseconds):
    /// - `UInt32.max` (`INFINITE`) means the user disabled caret blinking -> `nil` (steady caret).
    /// - `0` indicates a Win32 failure -> Windows' 530 ms default.
    /// - Any positive millisecond value -> symmetric on/off period clamped to `minBlinkMs...maxBlinkMs`.
    public static func windows(_ ms: UInt32) -> CaretBlinkTiming? {
        if ms == UInt32.max {
            return nil
        }
        if ms == 0 {
            return CaretBlinkTiming.fromMillis(
                onMs: CaretBlinkTiming.windowsDefaultBlinkMs,
                offMs: CaretBlinkTiming.windowsDefaultBlinkMs
            )
        }
        let d = Double(ms)
        return CaretBlinkTiming.fromMillis(onMs: d, offMs: d)
    }

    /// Decodes macOS's `NSTextInsertionPointBlinkPeriodOn` / `NSTextInsertionPointBlinkPeriodOff`
    /// defaults (milliseconds). Missing keys default to AppKit's 560 ms; non-positive or non-finite
    /// values disable blinking (`nil`).
    public static func macOS(onMs: Double?, offMs: Double?) -> CaretBlinkTiming? {
        let on = onMs ?? CaretBlinkTiming.macOSDefaultBlinkMs
        let off = offMs ?? CaretBlinkTiming.macOSDefaultBlinkMs
        return CaretBlinkTiming.fromMillis(onMs: on, offMs: off)
    }

    /// Clamps a positive Linux full-cycle caret blink time (milliseconds) to
    /// `minLinuxCycleMs...maxLinuxCycleMs`, preserving `0` as explicitly disabled.
    public static func clampLinuxCycleMs(_ ms: UInt32) -> UInt32 {
        if ms == 0 {
            return 0
        }
        return min(max(ms, CaretBlinkTiming.minLinuxCycleMs), CaretBlinkTiming.maxLinuxCycleMs)
    }

    /// Decodes Linux's `cursor-blink` (`Bool`) and `cursor-blink-time` / KDE `CursorBlinkRate`
    /// (full-cycle milliseconds, half on and half off):
    /// - `enabled == false` or `cycleMs == 0` -> `nil` (steady caret).
    /// - `cycleMs == ms` -> half `ms` on, half `ms` off.
    /// - Neither disabled nor timed -> 500 ms on / 500 ms off default.
    public static func linux(enabled: Bool?, cycleMs: UInt32?) -> CaretBlinkTiming? {
        if enabled == false {
            return nil
        }
        switch cycleMs {
        case .some(0):
            return nil
        case .some(let ms):
            let half = Double(clampLinuxCycleMs(ms)) * 0.5
            return CaretBlinkTiming.fromMillis(onMs: half, offMs: half)
        case nil:
            return .default
        }
    }

    /// Parses KDE's `[KDE]` `CursorBlinkRate` (full cycle in milliseconds; `<= 0` disables blinking).
    public static func parseKdeGlobalsCursorBlinkMs(_ contents: String) -> UInt32? {
        let stripped: Substring
        if contents.hasPrefix("\u{feff}") {
            stripped = contents.dropFirst()
        } else {
            stripped = contents[...]
        }
        var inKde = false
        for rawLine in stripped.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix(";") {
                continue
            }
            if line.hasPrefix("[") && line.hasSuffix("]") {
                let inner = line.dropFirst().dropLast().trimmingCharacters(in: .whitespaces)
                inKde = (inner == "KDE")
                continue
            }
            guard inKde, let eq = line.firstIndex(of: "=") else {
                continue
            }
            let key = line[..<eq].trimmingCharacters(in: .whitespaces)
            guard key == "CursorBlinkRate" else { continue }
            let val = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            guard let ms = Int64(val) else { return nil }
            if ms <= 0 {
                return 0
            }
            let clampedU32 = UInt32(min(ms, Int64(UInt32.max)))
            return clampLinuxCycleMs(clampedU32)
        }
        return nil
    }

    /// Queries the current platform's system caret blink timing (`caret_blink::current()`).
    /// Returns `nil` when the user has explicitly disabled caret blinking (steady caret).
    public static func current() -> CaretBlinkTiming? {
        #if os(macOS)
        let defaults = UserDefaults.standard
        let read: (String) -> Double? = { key in
            guard defaults.object(forKey: key) != nil else { return nil }
            return defaults.double(forKey: key)
        }
        return macOS(
            onMs: read("NSTextInsertionPointBlinkPeriodOn"),
            offMs: read("NSTextInsertionPointBlinkPeriodOff")
        )
        #elseif os(Windows)
        let ms = GetCaretBlinkTime()
        return windows(ms)
        #elseif os(Linux)
        // `leavePreferencesToApp()` keeps the default blink without portal or kdeglobals reads.
        if PreferencesLeftToApp.isLeft { return .default }
        if let resolved = PortalCaretBlink.shared.resolved() {
            return resolved
        }
        if let kdeMs = readLinuxKdeGlobalsCursorBlinkMs() {
            _ = PortalCaretBlink.shared.recordFallbackTime(kdeMs)
            return PortalCaretBlink.shared.resolved() ?? linux(enabled: nil, cycleMs: kdeMs)
        }
        return .default
        #else
        return .default
        #endif
    }

    #if os(Linux)
    private static func readLinuxKdeGlobalsCursorBlinkMs() -> UInt32? {
        if PreferencesLeftToApp.isLeft { return nil }
        let env = ProcessInfo.processInfo.environment
        let configDir: String
        if let xdg = env["XDG_CONFIG_HOME"], !xdg.isEmpty {
            configDir = xdg
        } else if let home = env["HOME"], !home.isEmpty {
            configDir = home + "/.config"
        } else {
            return nil
        }
        let path = configDir + "/kdeglobals"
        guard let contents = try? String(contentsOfFile: path, encoding: .utf8) else {
            return nil
        }
        return parseKdeGlobalsCursorBlinkMs(contents)
    }
    #endif
}

/// Queries the current platform's system caret blink timing (`platform/caret_blink.rs::current`).
/// Returns `nil` when the user has disabled blinking (steady caret).
public func systemCaretBlink() -> CaretBlinkTiming? {
    CaretBlink.current()
}

/// Thread-safe portal + fallback storage for Linux `cursor-blink` and `cursor-blink-time`
/// (`platform/caret_blink.rs::PortalCaretBlink`, `7c3ebc0fd`). Portal values take precedence over
/// one-shot fallback reads.
public final class PortalCaretBlink: @unchecked Sendable {
    public static let shared = PortalCaretBlink()

    private static let portalOnKnown: UInt8 = 1 << 0
    private static let portalOnOff: UInt8 = 1 << 1
    private static let fallbackOnKnown: UInt8 = 1 << 2
    private static let fallbackOnOff: UInt8 = 1 << 3

    private static let timeUnknown: UInt32 = 0
    private static let timeDisabled: UInt32 = 1
    private static let portalTimeBit: UInt32 = 1 << 31
    private static let timeMask: UInt32 = ~portalTimeBit

    private let lock = NSLock()
    private var onBits: UInt8 = 0
    private var timeBits: UInt32 = timeUnknown

    public init() {}

    public var hasPortalOn: Bool {
        lock.withLock { (onBits & Self.portalOnKnown) != 0 }
    }

    public var hasPortalTime: Bool {
        lock.withLock { (timeBits & Self.portalTimeBit) != 0 }
    }

    private static func encodeTime(_ ms: UInt32) -> UInt32 {
        let c = CaretBlink.clampLinuxCycleMs(ms)
        return c == 0 ? timeDisabled : c
    }

    private static func resolve(onBits: UInt8, timeBits: UInt32) -> CaretBlinkTiming?? {
        let enabled: Bool?
        if (onBits & portalOnKnown) != 0 {
            enabled = (onBits & portalOnOff) == 0
        } else if (onBits & fallbackOnKnown) != 0 {
            enabled = (onBits & fallbackOnOff) == 0
        } else {
            enabled = nil
        }
        let cycleMs: UInt32?
        switch timeBits & timeMask {
        case timeUnknown: cycleMs = nil
        case timeDisabled: cycleMs = 0
        case let ms: cycleMs = ms
        }
        guard enabled != nil || cycleMs != nil else {
            return nil
        }
        return .some(CaretBlink.linux(enabled: enabled, cycleMs: cycleMs))
    }

    private static func effective(onBits: UInt8, timeBits: UInt32) -> CaretBlinkTiming? {
        if let resolved = resolve(onBits: onBits, timeBits: timeBits) {
            return resolved
        }
        return .default
    }

    /// Returns `nil` when neither portal nor fallback has recorded a value yet; `.some(nil)` when
    /// blinking is explicitly disabled (steady caret); `.some(.some(timing))` when active.
    public func resolved() -> CaretBlinkTiming?? {
        lock.withLock {
            Self.resolve(onBits: onBits, timeBits: timeBits)
        }
    }

    @discardableResult
    public func recordPortalOn(_ enabled: Bool) -> Bool {
        lock.withLock {
            let prev = onBits
            let next = ((prev | Self.portalOnKnown) & ~Self.portalOnOff) | (enabled ? 0 : Self.portalOnOff)
            onBits = next
            return Self.effective(onBits: prev, timeBits: timeBits) != Self.effective(onBits: next, timeBits: timeBits)
        }
    }

    @discardableResult
    public func recordFallbackOn(_ enabled: Bool) -> Bool {
        lock.withLock {
            let prev = onBits
            if (prev & Self.portalOnKnown) != 0 { return false }
            let next = ((prev | Self.fallbackOnKnown) & ~Self.fallbackOnOff) | (enabled ? 0 : Self.fallbackOnOff)
            onBits = next
            return Self.effective(onBits: prev, timeBits: timeBits) != Self.effective(onBits: next, timeBits: timeBits)
        }
    }

    @discardableResult
    public func recordPortalTime(_ ms: UInt32) -> Bool {
        lock.withLock {
            let prev = timeBits
            let next = Self.encodeTime(ms) | Self.portalTimeBit
            timeBits = next
            return Self.effective(onBits: onBits, timeBits: prev) != Self.effective(onBits: onBits, timeBits: next)
        }
    }

    @discardableResult
    public func recordFallbackTime(_ ms: UInt32) -> Bool {
        lock.withLock {
            let prev = timeBits
            if (prev & Self.portalTimeBit) != 0 { return false }
            let next = Self.encodeTime(ms)
            timeBits = next
            return Self.effective(onBits: onBits, timeBits: prev) != Self.effective(onBits: onBits, timeBits: next)
        }
    }
}
