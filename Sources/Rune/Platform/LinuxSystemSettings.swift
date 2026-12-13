import Foundation
#if os(Linux)
import CRuneLinux
#endif

/// Supply the last run's appearance before opening the first window.
/// On Linux the first frame can use it while the desktop portal responds.
/// Rune calls `keep` on a serial worker when an answer changes the saved
/// appearance. Other platforms obtain these preferences synchronously.
public func lastAppearance(_ last: Appearance?, keep: @escaping @Sendable (Appearance) -> Void) {
    #if os(Linux)
    LinuxSystemSettings.cache.install(last, keep: keep)
    #endif
}

/// An immutable snapshot of the portal and GSettings values that apply
/// before per-window overrides. The host owns the GSettings objects.
struct LinuxSystemSettings: Sendable, Equatable {
    var scheme: Bool?
    var hourCycle: HourCycle?
    var accent = SystemAccent.default
    var reducedMotion = false
    var increasedContrast = false
    var reducedTransparency = false
    var doubleClickInterval = 0.5
    var textScale: Float = 1
    var scrollBars = SystemScrollBars.default
    var cursorBlink: Bool?
    var cursorBlinkTime: UInt32?
    var buttonLayout: LinuxTitlebar.ButtonLayout?
    var layoutSource: LinuxTitlebar.LayoutSource = .none

    final class Cache: @unchecked Sendable {
        private let lock = NSLock()
        private var value = LinuxSystemSettings()
        var current: LinuxSystemSettings { lock.withLock { value } }

        #if os(Linux)
        private let worker = DispatchQueue(label: "rune.appearance")
        private var keep: (@Sendable (Appearance) -> Void)?
        private var delivered: Appearance?
        private var answeredScheme = false
        private var answeredMotion = false
        private var seeded = false

        func install(_ last: Appearance?, keep: @escaping @Sendable (Appearance) -> Void) {
            guard !PreferencesLeftToApp.isLeft else { return }
            let old = lock.withLock {
                let previous = self.keep
                self.keep = keep
                delivered = last
                if let last {
                    seeded = true
                    if !answeredScheme, let dark = last.dark { value.scheme = dark }
                    if !answeredMotion { value.reducedMotion = last.reducedMotion }
                }
                return previous
            }
            // Releasing captures can run application code.
            withExtendedLifetime(old) {}
        }

        /// A SettingChanged signal can arrive before ReadAll. Adopt the
        /// keys already answered, preserving the others until completion.
        /// Newly opened windows must not rewind an existing answer.
        func receive(_ input: LinuxSystemSettings, portal: UInt32, ready: Bool) -> LinuxSystemSettings {
            guard !PreferencesLeftToApp.isLeft else { return LinuxSystemSettings() }
            return lock.withLock {
                var next = input
                let gotScheme = ready || portal & UInt32(RUNE_SETTING_SCHEME) != 0
                let gotMotion = ready || portal & UInt32(RUNE_SETTING_MOTION) != 0
                if gotScheme { answeredScheme = true }
                else if answeredScheme || (seeded && value.scheme != nil) { next.scheme = value.scheme }
                if gotMotion { answeredMotion = true }
                else if answeredMotion || seeded { next.reducedMotion = value.reducedMotion }
                value = next
                let answer = Appearance(dark: next.scheme, reducedMotion: next.reducedMotion)
                if (gotScheme || gotMotion), let keep, answer != delivered {
                    delivered = answer
                    worker.async { keep(answer) }
                }
                return next
            }
        }
        #endif
    }

    static let cache = Cache()

    static var current: Self {
        if PreferencesLeftToApp.isLeft { return Self() }
        return cache.current
    }

    static func milliseconds(_ value: Int64) -> Double {
        value > 0 ? Double(min(max(50, value), 5000)) / 1000 : 0.5
    }

    static func xftDPI(_ resources: String) -> Double? {
        X11Settings.resourceDPI(resources)
    }

    #if os(Linux)
    func publish(portal: UInt32, ready: Bool) -> Self {
        guard !PreferencesLeftToApp.isLeft else { return Self() }
        let resolved = Self.cache.receive(self, portal: portal, ready: ready)
        SystemAccent.setCurrent(resolved.accent)
        SystemTextScale.publish(resolved.textScale)
        PortalCaretBlink.shared.setLinuxSnapshot(enabled: resolved.cursorBlink, cycleMs: resolved.cursorBlinkTime)
        if let layout = resolved.buttonLayout {
            _ = LinuxTitlebar.recordLayout(layout, source: resolved.layoutSource)
        }
        return resolved
    }
    #endif

    func preferences(contrast: SystemContrast?) -> SystemPreferences {
        SystemPreferences(darkMode: scheme, reducedMotion: reducedMotion, contrast: contrast,
                          accent: accent, doubleClickInterval: doubleClickInterval,
                          scrollBarStyle: scrollBars.isOverlay ? .overlay : .alwaysVisible)
    }

    #if os(Linux)
    init(_ native: RuneLinuxPreferences, display: SystemTextScale.LinuxDisplayState,
         files: LinuxPreferenceFiles = .init(), portal: UInt32 = 0) {
        self.init()
        switch native.hourCycle {
        case 12: hourCycle = .h12
        case 24: hourCycle = .h24
        default: hourCycle = nil
        }
        let desktopScheme = native.dark >= 0 ? native.dark != 0 : nil
        if portal & UInt32(RUNE_SETTING_SCHEME) != 0 {
            scheme = desktopScheme
        } else {
            scheme = LinuxColorScheme.resolveColorSchemeFallback(
                isKde: files.kde, kdeglobals: { files.kdeDark },
                gsettings: { desktopScheme }, gtkIni: { files.gtkDark }
            )
        }
        if native.hasAccent {
            let color = Color.srgb(Float(native.red), Float(native.green), Float(native.blue), 1)
            accent = SystemAccent(lightAccent: color, darkAccent: color)
        }
        reducedMotion = native.reducedMotion == 1
        increasedContrast = native.increasedContrast == 1
        reducedTransparency = native.reducedTransparency == 1
        if portal & UInt32(RUNE_SETTING_MOTION) == 0, let disabled = files.animationDisabled {
            reducedMotion = disabled
        }
        if portal & UInt32(RUNE_SETTING_TRANSPARENCY) == 0, let reduced = files.transparencyReduced {
            reducedTransparency = reduced
        }
        let click: Int64
        if portal & UInt32(RUNE_SETTING_DOUBLE_CLICK) != 0 {
            click = native.doubleClickTime
        } else if files.kde || native.doubleClickTime <= 0 {
            click = files.doubleClickMS ?? 500
        } else {
            click = native.doubleClickTime
        }
        doubleClickInterval = Self.milliseconds(click)
        textScale = display.resolveCached(leftToApp: false) {
            SystemTextScale.fromDouble(native.textScale) ?? 1
        }
        if native.overlayScrolling == 0 {
            scrollBars = SystemScrollBars(bars: .always)
        }
        if native.cursorBlink >= 0 { cursorBlink = native.cursorBlink != 0 }
        if native.cursorBlinkTime >= 0 { cursorBlinkTime = UInt32(clamping: native.cursorBlinkTime) }
        if portal & UInt32(RUNE_SETTING_BLINK_TIME) == 0, let ms = files.cursorBlinkMS,
           files.kde || cursorBlinkTime == nil { cursorBlinkTime = ms }
        let local = native.buttonLayout.map { LinuxTitlebar.ButtonLayout.parse(String(cString: $0)) }
        layoutSource = .init(rawValue: Int(native.layoutSource)) ?? .none
        if layoutSource.rawValue >= LinuxTitlebar.LayoutSource.portalGnome.rawValue {
            buttonLayout = local
        } else {
            buttonLayout = LinuxTitlebar.resolveButtonLayoutFallback(
                isKde: files.kde, kwinrc: { files.kwinLayout }, gsettings: { local }, gtkIni: { files.gtkLayout }
            )
            layoutSource = buttonLayout == nil ? .none : .fallback
        }
    }
    #endif

    init() {}
}
