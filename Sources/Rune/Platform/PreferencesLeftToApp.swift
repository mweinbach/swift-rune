import Foundation

// =============================================================================
// Leaving desktop preferences to the app
// (`platform/preferences.rs::leave_preferences_to_app`, `portal_appearance.rs::{rune_key,
//  start_worker_once}`, upstream a8272d8aa)
// =============================================================================

/// Tells Rune to leave desktop appearance and accessibility preferences to the app instead of
/// reading them from the desktop environment (`rune::leave_preferences_to_app`). Call once at
/// startup, before `App.run` or the first window or overlay.
///
/// On Linux, Rune then never opens the XDG Settings portal / GSettings appearance reader and never
/// reads `kdeglobals`: dark stays unknown, reduced motion and increased contrast stay `false`, text
/// scale stays `1.0`, and caret blink stays the default. `desktopSetting` watches keep working
/// (the portal starts lazily for them). Per-view overrides such as `Cx.reducedMotion` keep working.
/// On other platforms this is a safe no-op.
public func leavePreferencesToApp() {
    PreferencesLeftToApp.leave()
}

/// The process-wide `LEAVE_TO_APP` flag with a task-scoped test override (`test_overrides`).
public enum PreferencesLeftToApp {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var leaveToApp = false

    @TaskLocal static var override: Bool?

    /// `leave_preferences_to_app`.
    public static func leave() {
        lock.withLock { leaveToApp = true }
    }

    /// `left_to_app`: whether the app called `leavePreferencesToApp()` (or a test override is set).
    public static var isLeft: Bool {
        if let override { return override }
        return lock.withLock { leaveToApp }
    }

    /// Runs `body` with `left_to_app` overridden for the current task (`set_left_to_app`).
    public static func withOverride<T>(_ leave: Bool, _ body: () throws -> T) rethrows -> T {
        try $override.withValue(leave, operation: body)
    }
}

/// The Settings portal keys Rune tracks for its own preferences (`portal_appearance.rs::PortalKey`).
public enum PortalSettingsKey: Sendable, Equatable, CaseIterable {
    case colorScheme
    case contrast
    case reducedMotion
    case reducedTransparency
    case accentColor
    case buttonPlacement
    case overlayScrolling
    case enableAnimations
    case textScalingFactor
    case cursorBlink
    case cursorBlinkTime
    case doubleClick
    case buttonLayout

    public static let appearanceNamespace = "org.freedesktop.appearance"
    public static let colorSchemeKey = "color-scheme"
    public static let reducedTransparencyKey = "reduced-transparency"
    public static let accentColorKey = "accent-color"
    public static let buttonPlacementKey = "button-placement"
    public static let overlayScrollingKey = "overlay-scrolling"
    public static let contrastKey = "contrast"
    public static let reducedMotionKey = "reduced-motion"
    public static let gnomeInterfaceNamespace = "org.gnome.desktop.interface"
    public static let enableAnimationsKey = "enable-animations"
    public static let textScalingFactorKey = "text-scaling-factor"
    public static let cursorBlinkKey = "cursor-blink"
    public static let cursorBlinkTimeKey = "cursor-blink-time"
    public static let mouseNamespace = "org.gnome.desktop.peripherals.mouse"
    public static let doubleClickKey = "double-click"
    public static let wmNamespace = "org.gnome.desktop.wm.preferences"
    public static let buttonLayoutKey = "button-layout"

    /// The portal `(namespace, key)` this preference is read from.
    public var portalAddress: (namespace: String, key: String) {
        switch self {
        case .colorScheme: return (Self.appearanceNamespace, Self.colorSchemeKey)
        case .contrast: return (Self.appearanceNamespace, Self.contrastKey)
        case .reducedTransparency: return (Self.appearanceNamespace, Self.reducedTransparencyKey)
        case .accentColor: return (Self.appearanceNamespace, Self.accentColorKey)
        case .buttonPlacement: return (Self.appearanceNamespace, Self.buttonPlacementKey)
        case .overlayScrolling: return (Self.gnomeInterfaceNamespace, Self.overlayScrollingKey)
        case .reducedMotion: return (Self.appearanceNamespace, Self.reducedMotionKey)
        case .enableAnimations: return (Self.gnomeInterfaceNamespace, Self.enableAnimationsKey)
        case .textScalingFactor: return (Self.gnomeInterfaceNamespace, Self.textScalingFactorKey)
        case .cursorBlink: return (Self.gnomeInterfaceNamespace, Self.cursorBlinkKey)
        case .cursorBlinkTime: return (Self.gnomeInterfaceNamespace, Self.cursorBlinkTimeKey)
        case .doubleClick: return (Self.mouseNamespace, Self.doubleClickKey)
        case .buttonLayout: return (Self.wmNamespace, Self.buttonLayoutKey)
        }
    }

    /// `rune_key`: maps a Settings portal `(namespace, key)` to the Rune preference it drives;
    /// `nil` when preferences are left to the app or for keys Rune does not track.
    public static func runeKey(namespace: String, key: String, leftToApp: Bool) -> PortalSettingsKey? {
        guard !leftToApp else { return nil }
        return allCases.first { $0.portalAddress.namespace == namespace && $0.portalAddress.key == key }
    }
}

/// A one-shot worker start (`OnceLock<()>`), shared by preference startup and `desktopSetting`.
public final class PortalWorkerOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var started = false

    public init() {}

    /// Whether the worker was started.
    public var isStarted: Bool { lock.withLock { started } }

    /// `start_worker_once`: starts the worker unless preferences are left to the app and the caller
    /// is not `desktopSetting`. Returns whether `start` ran on this call.
    @discardableResult
    public func start(forDesktopSetting: Bool, leftToApp: Bool = PreferencesLeftToApp.isLeft, _ start: () -> Void) -> Bool {
        if !forDesktopSetting && leftToApp { return false }
        let first = lock.withLock { () -> Bool in
            if started { return false }
            started = true
            return true
        }
        if first { start() }
        return first
    }
}
