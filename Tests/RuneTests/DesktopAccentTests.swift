import Testing
@testable import Rune

@Suite("Native accent, focus and selection")
struct DesktopAccentTests {
    @Test func hostPaletteUpdatesAllValuesAndSkipsRepeats() {
        let runtime = Runtime(state: (), viewport: Vec2(90, 45)) { _, _ in el() }
        _ = runtime.frame(at: 0)
        let bars = SystemScrollBars(bars: .always, scrollerOverlay: false, jumpToClick: true)
        let tint = SystemAccent.default.withSelection(light: .black, dark: .white)
        #expect(runtime.syncDesktopPalette(tint, bars: bars))
        #expect(runtime.systemAccent() == tint)
        #expect(runtime.systemScrollBars() == .always)
        #expect(!runtime.systemScrollerOverlay() && runtime.systemScrollerJumps())
        _ = runtime.frame(at: 1)
        #expect(!runtime.syncDesktopPalette(tint, bars: bars))
        #expect(!runtime.needsCommit)
    }

    @Test func perWindowPaintStampsTrackOnlyRealPreferenceChanges() {
        let cache = DesktopAppearanceCache<ScrollBars>()
        var first = DesktopPreferenceStamp(), second = DesktopPreferenceStamp()
        var reads = 0
        func read() -> ScrollBars {
            reads += 1
            return cache.getOrInit { .whenScrolling }
        }
        #expect(cache.paintGeneration == 0)
        let initial = first.sample(cache, read: read)
        #expect(initial == .whenScrolling)
        #expect(cache.paintGeneration == 1)
        // The first read populated the cache while sampling it.
        let stable = first.sample(cache, read: read)
        let known = first.sample(cache, read: read)
        let sibling = second.sample(cache, read: read)
        #expect(stable == initial && known == nil && sibling == initial && reads == 3)
        #expect(!cache.store(.whenScrolling))
        #expect(cache.paintGeneration == 1)
        #expect(cache.store(.always))
        #expect(cache.paintGeneration == 2)
        let raced = first.sample(cache) {
            let old = read()
            cache.store(.whenScrolling)
            return old
        }
        #expect(raced == .always)
        let caughtUp = first.sample(cache, read: read)
        let currentSibling = second.sample(cache, read: read)
        #expect(caughtUp == .whenScrolling && currentSibling == .whenScrolling)
        #expect(reads == 6)
    }

    @Test func defaultPaletteAndGammaTransfer() {
        let accent = SystemAccent.default
        #expect(accent.accent(dark: false).hex() == "#007affff")
        #expect(accent.accent(dark: true).hex() == "#0a84ffff")
        #expect(accent.focus(dark: false).hex() == "#007aff80")
        #expect(accent.focus(dark: true).hex() == "#0a84ff80")
        #expect(accent.selection(dark: false).hex() == "#007aff4d")
        #expect(accent.selection(dark: true).hex() == "#0a84ff4d")
        for channel in UInt8.min...UInt8.max {
            let c = SystemAccent.fromSRGBA([channel, channel, channel, channel])
            let scalar = Float(channel) / 255
            let expected = Color.srgb(scalar, scalar, scalar, scalar)
            #expect(c == expected)
            #expect(c.a == scalar)
        }
    }

    @Test func windowsMapsAccentAndBGRHighlightsAndRequiresBothVariants() throws {
        let light: SIMD4<UInt8> = [0, 95, 184, 255]
        let dark: SIMD4<UInt8> = [96, 205, 255, 255]
        #expect(SystemAccent.fromWindows(lightDark1: nil, darkLight2: dark) == nil)
        #expect(SystemAccent.fromWindows(lightDark1: light, darkLight2: nil) == nil)
        let blue = try #require(SystemAccent.fromWindows(lightDark1: light, darkLight2: dark,
                                                       selectionColorRef: 0x00ab5522))
        #expect(blue.lightAccent.hex() == "#005fb8ff")
        #expect(blue.darkAccent.hex() == "#60cdffff")
        #expect(blue.lightFocus.hex() == "#005fb880")
        #expect(blue.darkFocus.hex() == "#60cdff80")
        #expect(blue.lightSelection.hex() == "#2255abff")
        #expect(blue.lightSelection == blue.darkSelection)
        #expect(blue.withFocus(light: .black, dark: .white).lightSelection == blue.lightSelection)
        #expect(blue.withSelection(light: .black, dark: .white).darkFocus == blue.darkFocus)
        #expect(SystemAccent.fromColorRef(0xf0cfa100).hex() == "#00a1cfff")
    }

    @Test func cacheInitializesOnceAndPreservesLastGoodAccentOnError() {
        let cache = DesktopAppearanceCache<SystemAccent>()
        var reads = 0
        func sample() -> SystemAccent { reads += 1; return .default }
        func refresh(_ area: String?, _ palette: SystemAccent?) -> Bool {
            cache.refresh(if: Win32DarkMode.shouldRefreshColorPolicyArea(area.map { Array($0.utf16) })) {
                reads += 1
                return palette
            }
        }
        #expect(cache.getOrInit(sample) == .default)
        #expect(cache.getOrInit(sample) == .default)
        #expect(reads == 1)
        let next = SystemAccent.default.withSelection(light: .black, dark: .white)
        for invalid in ["", "ImmersiveColorSet ", "ImmersiveColor", "intl", "ÍmmersiveColorSet"] {
            #expect(!refresh(invalid, next))
        }
        #expect(reads == 1)
        #expect(refresh("iMMERSIVEcOLORsET", next))
        #expect(!refresh(nil, nil))
        #expect(cache.getOrInit(sample) == next)
        #expect(!refresh(nil, next))
        #expect(refresh(nil, .default))
    }

    @Test func cachesUnknownDarkModeAndPrefersLiveScrollbars() {
        var reads = 0
        let dark = DesktopAppearanceCache<Bool?>()
        func read() -> Bool? { reads += 1; return nil }
        #expect(dark.getOrInit(read) == nil)
        #expect(dark.getOrInit(read) == nil)
        #expect(reads == 1)
        #expect(dark.store(false))
        #expect(!dark.store(false))
        #expect(dark.store(true))
        #expect(dark.getOrInit(read) == true)
        #expect(dark.store(nil))
        #expect(dark.getOrInit(read) == nil)
        #expect(reads == 1)
        #expect(SystemScrollBars.resolveWindows(autoHide: nil, dynamic: nil) == .default)
        #expect(SystemScrollBars.resolveWindows(autoHide: false, dynamic: 1).bars == .always)
        #expect(SystemScrollBars.resolveWindows(autoHide: true, dynamic: 0).bars == .whenScrolling)
        #expect(SystemScrollBars.resolveWindows(autoHide: nil, dynamic: 0).bars == .always)
        #expect(SystemScrollBars.resolveWindows(autoHide: nil, dynamic: 9).bars == .whenScrolling)
    }

    @Test @MainActor func changingSelectionTintAloneInvalidatesMemoAndSelectsAppearance() {
        var selected = Color.transparent
        var builds = 0
        let runtime = Runtime<Int>(state: 0, viewport: Vec2(100, 40), pixelScale: 1, systemDark: true) { _, cx in
            selected = cx.selectionColor()
            let probe: El<Int> = memo("selection", deps: 0) {
                builds += 1
                return el().size(10, 10)
            }
            return el().child(probe)
        }
        _ = runtime.frame(at: 0)
        #expect(selected == SystemAccent.default.darkSelection)
        #expect(builds == 1)
        let selection = SystemAccent.default.withSelection(
            light: SystemAccent.fromSRGBA([179, 215, 255, 255]),
            dark: SystemAccent.fromSRGBA([63, 99, 139, 255])
        )
        runtime.setSystemAccent(selection)
        _ = runtime.frame(at: 0.1)
        #expect(selected.hex() == "#3f638bff" && builds == 2)
        runtime.setSystemAccent(selection)
        _ = runtime.frame(at: 0.15)
        #expect(builds == 2)
        runtime.systemDark = false
        _ = runtime.frame(at: 0.2)
        #expect(selected.hex() == "#b3d7ffff" && builds == 3)
        runtime.setSystemTextScale(25)
        #expect(runtime.systemTextScale() == 5)
        runtime.setSystemTextScale(0.01)
        #expect(runtime.systemTextScale() == 0.25)
        runtime.setSystemTextScale(.infinity)
        #expect(runtime.systemTextScale() == 1)
    }

    #if os(Windows)
    @Test func validatesLiveColorsOnCallingAndWorkerThreads() async throws {
        let foreground = WindowsPreferences.readUISettings().accent
        let background = await Task.detached { WindowsPreferences.readUISettings().accent }.value
        for result in [foreground, background] {
            let palette = try #require(result)
            for dark in [true, false] {
                let value = palette.accent(dark: dark)
                for component in [value.r, value.g, value.b, value.a] {
                    #expect(component.isFinite && component >= 0 && component <= 1)
                }
                #expect(palette.focus(dark: dark).a == value.a * 0.5)
            }
        }
    }
    #endif
}
