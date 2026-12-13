import Foundation
import Testing
@testable import Rune
import RuneMotion

@Suite("Window, app and system appearance")
struct WindowColorSchemeTests {
    @Test func appearanceNamesDefaultAndUnknownEncoding() {
        #expect(ColorScheme.default == .system)
        #expect(ColorScheme.system.explicitTheme == nil)
        #expect(ColorScheme.system.macOSAppearanceName == nil)
        #expect(ColorScheme.dark.macOSAppearanceName == "NSAppearanceNameDarkAqua")
        #expect(ColorScheme.light.macOSAppearanceName == "NSAppearanceNameAqua")
        for scheme in [ColorScheme.system, .dark, .light] {
            #expect(ColorScheme(encoded: scheme.encoded) == scheme)
        }
        for value: UInt8 in [3, 7, 128, 255] { #expect(ColorScheme(encoded: value) == .system) }
    }

    @Test func platformInheritanceAndAppliedThemeAreIndependentOfOSObservation() {
        #expect(windowThemeForPlatform(window: .system, app: .dark, platform: .macOS) == nil)
        #expect(windowThemeForPlatform(window: .system, app: .light, platform: .windows) == .light)
        #expect(windowThemeForPlatform(window: .dark, app: .light, platform: .windows) == .dark)
        #expect(windowThemeForPlatform(window: .system, app: .system, platform: .windows) == nil)
        var applied: ColorScheme?
        var seen: [ColorScheme?] = []
        for system in [true, true, false, false, true] {
            let target = windowThemeForPlatform(window: .system, app: .system, platform: .linux(systemDark: system))
            syncWindowTheme(&applied, target: target) { seen.append($0) }
        }
        #expect(seen == [.dark, .light, .dark])
        applied = nil
        #expect(syncWindowTheme(&applied, target: .dark) { seen.append($0) })
        #expect(seen.count == 4)
        #expect(!resolveWindowDark(theme: "light", osDark: true, windowTheme: .dark))
        #expect(resolveWindowDark(theme: nil, osDark: true, windowTheme: .light))
        #expect(!resolveWindowDark(theme: nil, osDark: nil, windowTheme: .light))
        #expect(resolveWindowDark(theme: nil, osDark: nil, windowTheme: nil))
        #expect(!resolveThemeChangedDark(osDark: false, eventTheme: .dark))
    }

    @Test func macAutoPreservesTheRealSystemValueWhileAppAppearanceIsForced() {
        #expect(parseMacOSInterfaceStyle("  dArK\n"))
        #expect(!parseMacOSInterfaceStyle(nil))
        let cache = MacSystemDarkCache()
        #expect(cache.get() == nil)
        #expect(!cache.refresh(true).changed)
        #expect(cache.getOrInit { Issue.record("Unexpected second system read"); return false })
        #expect(resolveMacOSSystemDark(liveAppDark: nil, defaultsStyle: nil,
                                       switchesAutomatically: true, cachedDark: cache.get()))
        #expect(!resolveMacOSSystemDark(liveAppDark: false, defaultsStyle: "dark",
                                        switchesAutomatically: true, cachedDark: cache.get()))
        #expect(!resolveMacOSSystemDark(liveAppDark: nil, defaultsStyle: "light",
                                        switchesAutomatically: false, cachedDark: cache.get()))
        #expect(cache.refresh(false).changed)
        #expect(!cache.refresh(false).changed)
        #expect(cache.get() == false)
    }

    @Test func windowOverrideDoesNotChangeCxAndCLIWinsOverTheWindow() {
        var observed: [Bool] = []
        let rt = Runtime<Void>(state: (), viewport: Vec2(240, 90), pixelScale: 1, systemDark: false) { _, cx in
            observed.append(cx.systemDark)
            return el().size(240, 90)
        }
        rt.seedWindowAppearance(.system)
        _ = rt.frame(at: 0)
        #expect(rt.effectiveColorSchemeWithApp(.dark) == .dark)
        #expect(rt.captionDarkWithApp(.dark))
        #expect(!rt.captionDarkWithApp(.light))
        #expect(!rt.setColorScheme(.dark))
        #expect(rt.surfaceDarkWithApp(.light))
        #expect(!rt.systemDark)
        rt.syncWindowsCaption(TitlebarCaption(height: 30))
        _ = rt.frame(at: 0.1)
        #expect(rt.setColorScheme(.light))
        #expect(rt.needsCommit)
        #expect(!rt.setColorScheme(.light))
        _ = rt.frame(at: 0.2)
        #expect(observed.allSatisfy { !$0 })
        rt.setSystemDark(true)
        _ = rt.frame(at: 0.3)
        #expect(observed.last == true)
        #expect(!rt.captionDarkWithApp(.dark))
        rt.seedWindowAppearance(.light, override: true)
        #expect(rt.effectiveColorSchemeWithApp(.light) == .dark)
    }

    @Test func opaqueAppRootWinsForTheSurfaceAndCaptionUsesItsOwnPolarity() {
        let app = App(title: "Appearance", size: Vec2(240, 90), state: ()) { _, _ in
            El<Void>().key("app").size(240, 90).bg(.white)
        }.colorScheme(.dark)
        #expect(app.intoSpec().colorScheme == .dark)
        let rt = app.makeRuntime(pixelScale: 1, systemDark: false)
        _ = rt.frame(at: 0)
        #expect(rt.captionDark())
        #expect(!rt.surfaceDark())
        rt.syncWindowsCaption(TitlebarCaption(height: 30))
        _ = rt.frame(at: 0.1)
        #expect(rt.backdropDark() == false)
        #expect(!rt.surfaceDark())
        rt.clearColor = .transparent
        #expect(rt.backdropDark() == nil)
        #expect(rt.surfaceDark())
        rt.update { _, tx in tx.setColorScheme(.light) }
        #expect(rt.takeColorScheme() == .light)
        #expect(!rt.surfaceDark())
        #expect(!rt.captionDark())
    }
}
