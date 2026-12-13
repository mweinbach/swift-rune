import Foundation
import RuneMotion

public extension ColorScheme {
    /// An explicit per-window scheme wins. A system window inherits the app.
    func effectiveForWindow(_ app: Self) -> Self { self == .system ? app : self }

    func isDark(_ systemDark: Bool) -> Bool {
        switch self {
        case .system: return systemDark
        case .dark: return true
        case .light: return false
        }
    }

    func effectiveDark(app: Self, systemDark: Bool) -> Bool {
        effectiveForWindow(app).isDark(systemDark)
    }

    func surfaceDark(backdropDark: Bool?, systemDark: Bool) -> Bool {
        backdropDark ?? isDark(systemDark)
    }
}

internal extension ColorScheme {
    var encoded: UInt8 {
        switch self {
        case .system: return 0
        case .light: return 1
        case .dark: return 2
        }
    }

    init(encoded: UInt8) {
        self = encoded == 1 ? .light : encoded == 2 ? .dark : .system
    }

    var macOSAppearanceName: String? {
        switch self {
        case .system: return nil
        case .light: return "NSAppearanceNameAqua"
        case .dark: return "NSAppearanceNameDarkAqua"
        }
    }

    var explicitTheme: Self? { self == .system ? nil : self }
}

internal enum ThemePlatform {
    case macOS, windows, linux(systemDark: Bool)
}

internal func windowThemeForPlatform(
    window: ColorScheme, app: ColorScheme, platform: ThemePlatform
) -> ColorScheme? {
    switch platform {
    case .macOS: return window.explicitTheme
    case .windows: return window.effectiveForWindow(app).explicitTheme
    case .linux(let dark): return window.effectiveDark(app: app, systemDark: dark) ? .dark : .light
    }
}

@discardableResult
internal func syncWindowTheme(
    _ applied: inout ColorScheme?, target: ColorScheme?, apply: (ColorScheme?) -> Void
) -> Bool {
    guard applied != target else { return false }
    applied = target
    apply(target)
    return true
}

internal func resolveWindowDark(theme: String?, osDark: Bool?, windowTheme: ColorScheme?) -> Bool {
    switch theme {
    case "dark": return true
    case "light": return false
    default: return osDark ?? (windowTheme != .light)
    }
}

internal func resolveThemeChangedDark(osDark: Bool?, eventTheme: ColorScheme) -> Bool {
    osDark ?? (eventTheme == .dark)
}

internal func parseMacOSInterfaceStyle(_ style: String?) -> Bool {
    style?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "dark"
}

internal func resolveMacOSSystemDark(
    liveAppDark: Bool?, defaultsStyle: String?, switchesAutomatically: Bool, cachedDark: Bool?
) -> Bool {
    if let liveAppDark { return liveAppDark }
    if switchesAutomatically, let cachedDark { return cachedDark }
    return parseMacOSInterfaceStyle(defaultsStyle)
}

/// Preserve the OS value when an app override masks NSApp.effectiveAppearance.
/// The reader runs outside the lock because it can call into AppKit.
internal final class MacSystemDarkCache: @unchecked Sendable {
    private let lock = NSLock()
    private var cached: Bool?

    func get() -> Bool? {
        lock.lock()
        defer { lock.unlock() }
        return cached
    }

    func getOrInit(_ read: () -> Bool) -> Bool {
        if let value = get() { return value }
        let value = read()
        lock.lock()
        defer { lock.unlock() }
        if let cached { return cached }
        cached = value
        return value
    }

    @discardableResult
    func refresh(_ dark: Bool) -> (value: Bool, changed: Bool) {
        lock.lock()
        defer { lock.unlock() }
        let changed = cached != nil && cached != dark
        cached = dark
        return (dark, changed)
    }
}

/// Updated on the UI thread when application requests are drained. Window
/// overrides and CLI capture themes do not change the OS value in Cx.
private final class AppColorSchemeStore: @unchecked Sendable {
    static let shared = AppColorSchemeStore()
    private let lock = NSLock()
    private var current: ColorScheme = .system

    var value: ColorScheme {
        get {
            lock.lock()
            defer { lock.unlock() }
            return current
        }
        set {
            lock.lock()
            current = newValue
            lock.unlock()
        }
    }
}

internal func appColorScheme() -> ColorScheme { AppColorSchemeStore.shared.value }
internal func setAppColorSchemeState(_ scheme: ColorScheme) { AppColorSchemeStore.shared.value = scheme }

internal struct WindowAppearance {
    var window: ColorScheme = .system
    var override: ColorScheme?
    var appliedApp: ColorScheme?
}

internal protocol RuntimeAppearance: AnyObject {
    var windowAppearance: WindowAppearance { get set }
    @discardableResult func setColorScheme(_ scheme: ColorScheme) -> Bool
    @discardableResult func setSystemChrome(_ chrome: SystemChrome) -> Bool
}

extension Runtime: RuntimeAppearance {
    internal func seedWindowAppearance(_ scheme: ColorScheme, override: Bool? = nil) {
        windowAppearance.window = scheme
        windowAppearance.override = override.map { $0 ? .dark : .light }
    }

    internal func effectiveColorSchemeWithApp(_ app: ColorScheme) -> ColorScheme {
        windowAppearance.override ?? windowAppearance.window.effectiveForWindow(app)
    }

    public func effectiveColorScheme() -> ColorScheme {
        effectiveColorSchemeWithApp(appColorScheme())
    }

    internal func captionDarkWithApp(_ app: ColorScheme) -> Bool {
        effectiveColorSchemeWithApp(app).isDark(systemDark)
    }

    internal func captionDark() -> Bool { effectiveColorScheme().isDark(systemDark) }

    internal func surfaceDarkWithApp(_ app: ColorScheme) -> Bool {
        effectiveColorSchemeWithApp(app).surfaceDark(backdropDark: backdropDark(), systemDark: systemDark)
    }

    public func surfaceDark() -> Bool {
        effectiveColorScheme().surfaceDark(backdropDark: backdropDark(), systemDark: systemDark)
    }

    /// Returns true when the native caption's default foreground must change.
    @discardableResult
    public func setColorScheme(_ scheme: ColorScheme) -> Bool {
        let before = captionDark()
        windowAppearance.window = scheme
        return before != captionDark() && dirtyCaptionForSchemeChange()
    }

    @discardableResult
    internal func dirtyCaptionForSchemeChange() -> Bool {
        guard kitHooks.titlebar.caption != nil else { return false }
        markNeedsCommit()
        return true
    }

    internal func refreshCaptionScheme() {
        guard kitHooks.titlebar.caption != nil else { return }
        let scheme = appColorScheme()
        if let applied = windowAppearance.appliedApp, scheme != applied {
            dirtyCaptionForSchemeChange()
        }
        windowAppearance.appliedApp = scheme
    }
}
