#if os(Windows)
import CRuneWin32

enum WindowsPreferences {
    private static let dark = DesktopAppearanceCache<Bool?>()
    private static let accent = DesktopAppearanceCache<SystemAccent>()
    private static let bars = DesktopAppearanceCache<SystemScrollBars>()

    struct Palette {
        var accent: SystemAccent?
        var autoHide: Bool?
    }

    static func readUISettings() -> Palette {
        var light: UInt32 = 0, dark: UInt32 = 0, selection: UInt32 = 0
        var autoHide: Int32 = -1
        let valid = rune_win_ui_colors(&light, &dark, &selection, &autoHide) != 0
        func rgba(_ value: UInt32) -> SIMD4<UInt8> {
            SIMD4(UInt8(truncatingIfNeeded: value), UInt8(truncatingIfNeeded: value >> 8),
                  UInt8(truncatingIfNeeded: value >> 16), UInt8(truncatingIfNeeded: value >> 24))
        }
        let accent = valid ? SystemAccent.fromWindows(lightDark1: rgba(light), darkLight2: rgba(dark),
                                                      selectionColorRef: selection) : nil
        return Palette(accent: accent, autoHide: autoHide < 0 ? nil : autoHide != 0)
    }

    static func settingsChanged(area: [UInt16]?) {
        PlatformLanguages.notifySettingChange(area)
        let native = rune_win_preferences()
        let palette = readUISettings()
        dark.store(native.dark < 0 ? nil : native.dark != 0)
        accent.refresh(if: Win32DarkMode.shouldRefreshColorPolicyArea(area)) { palette.accent }
        bars.store(.resolveWindows(autoHide: palette.autoHide, dynamic: UInt32(native.overlay_scrollbars)))
    }

    static var reducedTransparency: Bool { rune_win_reduced_transparency() != 0 }
    static var uiTextScale: Float? { SystemTextScale.fromDouble(rune_win_ui_text_scale()) }

    static func read(contrast override: SystemContrast? = nil) -> SystemPreferences {
        let native = rune_win_preferences()
        func color(_ rgb: UInt32) -> Color {
            Color.srgb(Float((rgb >> 16) & 255) / 255, Float((rgb >> 8) & 255) / 255,
                       Float(rgb & 255) / 255, 1)
        }
        let highContrast = native.high_contrast != 0 ? SystemContrast(
            window: color(native.window), text: color(native.text), highlight: color(native.highlight),
            highlightText: color(native.highlight_text), disabled: color(native.disabled),
            button: color(native.button), buttonText: color(native.button_text), link: color(native.link)
        ) : nil
        let tint = accent.getOrInit {
            let palette = readUISettings()
            bars.store(.resolveWindows(autoHide: palette.autoHide, dynamic: UInt32(native.overlay_scrollbars)))
            if let tint = palette.accent { return tint }
            // Swift Rune's DWM fallback is also usable before WinRT is initialized.
            let base = color(native.accent)
            let selection = color(native.highlight)
            return SystemAccent(lightAccent: base, darkAccent: base).withSelection(light: selection, dark: selection)
        }
        return SystemPreferences(
            darkMode: dark.getOrInit { native.dark < 0 ? nil : native.dark != 0 }, reducedMotion: native.reduced_motion != 0,
            contrast: override ?? highContrast, accent: tint,
            doubleClickInterval: Double(native.double_click_ms) / 1000,
            scrollBarStyle: scrollBars().isOverlay ? .overlay : .alwaysVisible
        )
    }

    static func rereadScrollBars() -> SystemScrollBars {
        let result = SystemScrollBars.resolveWindows(autoHide: readUISettings().autoHide,
                                                     dynamic: UInt32(rune_win_preferences().overlay_scrollbars))
        bars.store(result)
        return result
    }

    static func scrollBars() -> SystemScrollBars {
        bars.getOrInit {
            .resolveWindows(autoHide: readUISettings().autoHide,
                            dynamic: UInt32(rune_win_preferences().overlay_scrollbars))
        }
    }

    static func changedScrollBars(_ stamp: inout DesktopPreferenceStamp) -> SystemScrollBars? {
        stamp.sample(bars, read: scrollBars)
    }
}
#endif
