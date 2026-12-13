import Foundation
import Testing
@testable import Rune
#if os(Linux)
import CRuneLinux
#endif

@Suite("System text scale and desktop settings")
struct DesktopTextScaleTests {
    typealias Scale = SystemTextScale

    @Test func sanitizesBeforeNarrowingAndResolvesPlatformSizes() {
        #expect(Scale.fromDouble(.leastNonzeroMagnitude) == 0.25)
        #expect(Scale.fromDouble(.greatestFiniteMagnitude) == 5)
        for value: Double in [.infinity, -.infinity, .nan, 0, -1] {
            #expect(Scale.fromDouble(value) == nil)
            #expect(Scale.fromMacOSBodyPoints(value) == nil)
        }
        #expect(Scale.fromWindowsPercent(0) == nil)
        #expect(Scale.fromWindowsPercent(.max) == 5)
        #expect(Scale.fromWindowsPercent(145) == 1.45)
        #expect(Scale.fromIOSCategory("UICTContentSizeCategoryM") == Float(16.0 / 17.0))
        #expect(Scale.fromMacOSBodyPoints(13) == 1)
        #expect(Scale.fromMacOSBodyPoints(19.5) == 1.5)
        #expect(Scale.fromMacOSBodyPoints(1) == 0.25)
        #expect(Scale.fromMacOSBodyPoints(500) == 5)
        #expect(Scale.resolveMacOSScale(preferredBodyPoints: 26, systemFontSize: 13) == 2)
        #expect(Scale.resolveMacOSScale(preferredBodyPoints: nil, systemFontSize: 26) == 2)
        #expect(Scale.resolveMacOSScale(preferredBodyPoints: .infinity, systemFontSize: 19.5) == 1.5)
        #expect(Scale.resolveMacOSScale(preferredBodyPoints: -1, systemFontSize: nil) == 1)
        #expect(PlatformTextScale.default == Scale.defaultScale)
    }

    @Test func presetWinsAndDisableFlagAvoidsOSReads() {
        PreferencesLeftToApp.withOverride(true) {
            #expect(Scale.cached(["RUNE_TEXT_SCALE": "  1.375  "]) == 1.375)
            #expect(Scale.current(["RUNE_TEXT_SCALE": "7"]) == 5)
            #if os(Linux)
            #expect(Scale.cached(["RUNE_TEXT_SCALE": "-2"]) == 1)
            #expect(Scale.current([:]) == 1)
            #endif
            #expect(LinuxSystemSettings.current == LinuxSystemSettings())
        }
        for raw in ["", "-2", "0", "NaN", "inf", "200%"] {
            #expect(Scale.parseEnv(raw) == nil)
        }
    }

    @Test func x11SuppressesDoubleScalingOnlyWhenXftIsActive() {
        #expect(!Scale.winitX11ScaleOverride(nil))
        #expect(!Scale.winitX11ScaleOverride(""))
        for value in ["randr", "1", "2", " ", "invalid"] {
            #expect(Scale.winitX11ScaleOverride(value))
        }
        for dpi: Double? in [nil, 0, -100, .infinity, .nan] {
            #expect(Scale.resolveLinuxScale(display: .x11, xftDPI: dpi, winitScaleOverride: false,
                                            osScale: 1.5) == 1.5)
        }
        for dpi: Double in [96, 120, 144, 192] {
            #expect(Scale.resolveLinuxScale(display: .x11, xftDPI: dpi, winitScaleOverride: false,
                                            osScale: 1.5) == 1)
            #expect(Scale.resolveLinuxScale(display: .x11, xftDPI: dpi, winitScaleOverride: true,
                                            osScale: 1.5) == 1.5)
            #expect(Scale.resolveLinuxScale(display: .wayland, xftDPI: dpi, winitScaleOverride: false,
                                            osScale: 1.5) == 1.5)
        }
        #expect(LinuxSystemSettings.xftDPI("Xft.dpi:\t144\nXft.rgba: rgb") == 144)
        #expect(LinuxSystemSettings.xftDPI("Xft.dpi: NaN\nXft.dpi: -3") == nil)
        #expect(LinuxSystemSettings.xftDPI("Xft.dpi2: 144\n Xft.dpi : 120") == 120)
    }

    @Test func desktopSwitchesAndLiveDpiDoNotQueryX11FromWaylandOrCachedReaders() {
        let state = Scale.LinuxDisplayState()
        var xftReads = 0, osReads = 0
        func readDPI() -> Double? { xftReads += 1; return 144 }
        func readOS() -> Float { osReads += 1; return 1.5 }
        #expect(state.display == .unknown)
        state.setDisplay(wayland: true, leftToApp: false, winitScaleOverride: false, readXftDPI: readDPI)
        #expect(state.display == .wayland)
        #expect(state.resolveCached(leftToApp: false, readOSScale: readOS) == 1.5)
        state.setDisplay(wayland: false, leftToApp: true, winitScaleOverride: false, readXftDPI: readDPI)
        #expect(state.display == .x11)
        #expect(state.resolveCurrent(leftToApp: true, winitScaleOverride: false,
                                     readXftDPI: readDPI, readOSScale: readOS) == 1)
        #expect(osReads == 1 && xftReads == 0)
        #expect(state.resolveCurrent(leftToApp: false, winitScaleOverride: false,
                                     readXftDPI: readDPI, readOSScale: readOS) == 1)
        #expect(state.resolveCached(leftToApp: false, readOSScale: readOS) == 1)
        #expect(osReads == 1 && xftReads == 1)
        state.refreshX11DPI(winitScaleOverride: false) { nil }
        #expect(state.resolveCached(leftToApp: false, readOSScale: readOS) == 1.5)
        state.refreshX11DPI(winitScaleOverride: true, readXftDPI: readDPI)
        #expect(osReads == 2 && xftReads == 1)
        state.refreshX11DPI(winitScaleOverride: false) {
            state.setDisplay(wayland: true, leftToApp: false, winitScaleOverride: false, readXftDPI: readDPI)
            return 144
        }
        #expect(state.display == .wayland)
        #expect(state.resolveCached(leftToApp: false, readOSScale: readOS) == 1.5)
    }

    @Test func everyDesktopKeyRequiresItsOwnNamespace() {
        #expect(PortalSettingsKey.allCases.count == 13)
        for option in PortalSettingsKey.allCases {
            let (group, name) = option.portalAddress
            #expect(PortalSettingsKey.runeKey(namespace: group, key: name, leftToApp: false) == option)
            #expect(PortalSettingsKey.runeKey(namespace: group, key: name, leftToApp: true) == nil)
            #expect(PortalSettingsKey.runeKey(namespace: "other", key: name, leftToApp: false) == nil)
        }
        #expect(LinuxSystemSettings.milliseconds(-1) == 0.5)
        #expect(LinuxSystemSettings.milliseconds(1) == 0.05)
        #expect(LinuxSystemSettings.milliseconds(400) == 0.4)
        #expect(LinuxSystemSettings.milliseconds(9999) == 5)
    }

    #if os(Linux)
    @Test func decodesNativeSnapshotWithoutOverwritingAppOverrides() {
        var native = RuneLinuxPreferences()
        native.dark = 0
        native.reducedMotion = 1
        native.reducedTransparency = 1
        native.increasedContrast = 1
        native.cursorBlinkTime = 750
        native.cursorBlink = 0
        native.overlayScrolling = 0
        native.hasAccent = true
        native.red = 1
        native.doubleClickTime = 290
        native.textScale = 1.25
        let display = Scale.LinuxDisplayState()
        let value = LinuxSystemSettings(native, display: display)
        #expect(value.scheme == false && value.reducedMotion && value.reducedTransparency && value.increasedContrast)
        #expect(value.cursorBlink == false && value.cursorBlinkTime == 750)
        #expect(value.doubleClickInterval == 0.29)
        #expect(value.textScale == 1.25)
        #expect(value.scrollBars.bars == .always && !value.scrollBars.isOverlay)
        #expect(value.scrollBars.scrollerOverlay == SystemScrollBars.default.scrollerOverlay)
        #expect(value.accent.lightAccent == Color.srgb(1, 0, 0, 1))
        display.setDisplay(wayland: false, leftToApp: false, winitScaleOverride: false) { 120 }
        #expect(LinuxSystemSettings(native, display: display).textScale == 1)
    }
    #elseif os(Windows)
    @Test func uiSettingsIsReadableOnUIAndWorkerThreads() async {
        let initial = WindowsPreferences.uiTextScale
        let other = await Task.detached { WindowsPreferences.uiTextScale }.value
        for result in [initial, other] {
            #expect(result.map { $0.isFinite && $0 >= 0.25 && $0 <= 5 } == true)
        }
    }
    #endif
}
