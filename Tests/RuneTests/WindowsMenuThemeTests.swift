import Testing
@testable import Rune

struct WindowsMenuThemeTests {
    private enum Call: Equatable {
        case mode(Int32), refresh, flush
    }
    private struct Theme: Win32UxthemeSeam {
        var calls: [Call] = []
        mutating func setPreferredAppMode(_ mode: Int32) { calls.append(.mode(mode)) }
        mutating func refreshColorPolicy() { calls.append(.refresh) }
        mutating func flushMenuThemes() { calls.append(.flush) }
    }

    @Test func genericAndImmersiveNotificationsAreTheOnlyRefreshes() {
        #expect(Win32DarkMode.shouldRefreshColorPolicyArea(nil))
        for s in ["ImmersiveColorSet", "IMMERSIVECOLORSET", "immersivecolorset"] {
            #expect(Win32DarkMode.shouldRefreshColorPolicyArea(Array(s.utf16)))
        }
        for s in ["", "ImmersiveColorSet\0", "ImmersiveColorSets", "International", "İmmersiveColorSet",
                  String(repeating: "x", count: 64)] {
            #expect(!Win32DarkMode.shouldRefreshColorPolicyArea(Array(s.utf16)))
        }
    }

    @Test func matchingSystemWindowRemainsAdaptive() {
        for dark in [false, true] {
            for backdrop in [nil, false, true] as [Bool?] {
                for scheme in [ColorScheme.system, .dark, .light] {
                    let theme = Win32DarkMode.menuThemeForWindow(
                        effectiveScheme: scheme, backdropDark: backdrop, systemDark: dark
                    )
                    let surface = backdrop ?? (scheme == .system ? dark : scheme == .dark)
                    let adaptive = scheme == .system && surface == dark
                    #expect(theme == (adaptive ? .system : surface ? .dark : .light))
                }
            }
        }
    }

    @Test func scopedQueriesRefreshBeforeReadingAndRestoreTheCurrentBase() {
        var controller = Win32DarkMode.ModeController()
        var ux = Theme()
        controller.setBase(.system).run(on: &ux)
        controller.enterQuery(flushIfSystem: true).run(on: &ux)
        controller.exitQuery().run(on: &ux)
        #expect(ux.calls == [.mode(1), .flush, .refresh, .flush])
        ux.calls.removeAll()
        controller.setBase(.light).run(on: &ux)
        controller.enterQuery(flushIfSystem: true).run(on: &ux)
        #expect(controller.resolvedMode == Win32DarkMode.allowDark)
        #expect(ux.calls == [.mode(3), .flush, .mode(1), .refresh])
        ux.calls.removeAll()
        controller.setBase(.dark).run(on: &ux)
        controller.enterQuery(flushIfSystem: false).run(on: &ux)
        controller.exitQuery().run(on: &ux)
        #expect(ux.calls == [.refresh] && controller.pendingFlush)
        controller.exitQuery().run(on: &ux)
        #expect(ux.calls == [.refresh, .mode(2), .flush])
        #expect(!controller.pendingFlush && controller.queryDepth == 0)
    }

    @Test func modalScopesNestAndRestoreAcrossReentrantFocusChanges() {
        var controller = Win32DarkMode.ModeController()
        var ux = Theme()
        controller.setBase(.light).run(on: &ux)
        let dark = controller.pushPopup(dark: true)
        dark.actions.run(on: &ux)
        let light = controller.pushPopup(dark: false)
        light.actions.run(on: &ux)
        #expect(ux.calls == [.mode(3), .flush, .mode(2), .flush, .mode(3), .flush])
        #expect(dark.previous == nil && light.previous == true)
        ux.calls.removeAll()
        controller.enterQuery(flushIfSystem: true).run(on: &ux)
        controller.setBase(.system).run(on: &ux)
        controller.popPopup(previous: light.previous).run(on: &ux)
        #expect(ux.calls == [.mode(1), .refresh])
        controller.exitQuery().run(on: &ux)
        #expect(ux.calls == [.mode(1), .refresh, .mode(2), .flush])
        controller.popPopup(previous: dark.previous).run(on: &ux)
        #expect(controller.resolvedMode == Win32DarkMode.allowDark)
        #expect(Array(ux.calls.suffix(2)) == [.mode(1), .flush])
    }
}
