import Foundation
import Testing
@testable import Rune

@MainActor
@Suite("Creation titlebar, view overrides and macOS inset")
struct TitlebarControlsTests {
    @Test func viewChangesCompareResolvedControlsAndCannotReplaceFrameOwnership() {
        let base = Titlebar(height: 36).trafficLights(14, 15)
        let none = TitlebarSet()
        #expect(base.hasControls)
        #expect(!base.hasOwnFrame)
        #expect(!TitlebarSet(titlebar: base).changes(none, base: base))
        #expect(!TitlebarSet(height: 36).changes(none, base: base))
        #expect(!TitlebarSet(height: 42).changes(none, base: nil))
        #expect(TitlebarSet(height: 42).changes(none, base: base))
        #expect(TitlebarSet(titlebar: Titlebar(height: 36)).changes(none, base: base))
        #expect(TitlebarSet(titlebar: base.trafficLights(18, 15)).changes(none, base: base))
        let owned = base.ownFrame(true)
        #expect(!TitlebarSet(titlebar: owned).changes(none, base: base))
        #expect(!TitlebarSet(titlebar: base).changes(none, base: owned))
        #expect(!TitlebarSet(titlebar: owned).over(base).hasOwnFrame)
        let hidden = base.controls(false)
        let override = TitlebarSet(titlebar: hidden, height: 44).over(owned)
        #expect(override.hasOwnFrame)
        #expect(override.height == 44)
        #expect(!override.hasControls)
        #expect(hidden.controls(true) == base)
        #expect(TitlebarSet(titlebar: hidden).changes(none, base: base))
        #expect(!TitlebarSet(titlebar: hidden).changes(none, base: hidden))
        #expect(!TitlebarSet(height: 44).over(hidden).hasControls)
    }

    @Test func hidingTheLightsRetainsTheIntegratedDraggableBand() {
        let explicit = Chrome(trafficLights: (24, 6))
        let bar = Titlebar(height: 35)
        #expect(bar.macChrome(.standard).trafficLightsX == 16)
        #expect(bar.macChrome(.standard).trafficLightsY == 11)
        #expect(Titlebar(height: 10).macChrome(.standard).trafficLightsY == 0)
        #expect(bar.macChrome(explicit).trafficLightsX == 24)
        let custom = bar.trafficLights(19, 14)
        #expect(custom.macChrome(explicit).trafficLightsX == 19)
        #expect(custom.controls(false).macChrome(explicit) == .titlebarIntegrated)
    }

    @Test func insetsPreserveOlderSwiftPayloadsAndRoundTripBothHeights() throws {
        let old = Data(#"{"leading":20,"trailing":30,"top":40}"#.utf8)
        let decoded = try JSONDecoder().decode(ChromeInsets.self, from: old)
        #expect(decoded == ChromeInsets(leading: 20, trailing: 30, height: 40, top: 0))
        let full = decoded.withTop(28)
        #expect(full.zoomed(2) == ChromeInsets(leading: 10, trailing: 15, height: 20, top: 14))
        #expect(full.bits() == [Float(20), 30, 40, 28].map(\.bitPattern))
        #expect(try JSONDecoder().decode(ChromeInsets.self, from: JSONEncoder().encode(full)) == full)
        let older = Data(#"{"height":44,"insetLeading":16,"insetTrailing":7,"showsTitle":true}"#.utf8)
        let bar = try JSONDecoder().decode(Titlebar.self, from: older)
        #expect(bar.hasControls && !bar.hasOwnFrame && bar.showsTitle)
        #expect(bar.insetLeading == 16 && bar.insetTrailing == 7)
        let updated = bar.controls(false).ownFrame(true)
        #expect(try JSONDecoder().decode(Titlebar.self, from: JSONEncoder().encode(updated)) == updated)
    }

    @Test func topSetterAndInsetsSetterAgreeAcrossMemosAndZoom() throws {
        let cache = MemoCache()
        var seen: [ChromeInsets] = []
        var rebuilt: [Float] = []
        let rt = Runtime<Bool>(state: false, viewport: Vec2(320, 200)) { zoomed, cx in
            if zoomed { cx.zoom(2) }
            let insets = cx.chromeInsets()
            let top = cx.fullScreenTopInset()
            seen.append(insets)
            // The viewport owns the root origin. A child moves with the inset
            // while its memoized content also depends on that environment value.
            return col().size(300, 200).pt(top).child(
                memo("header", deps: "constant", cache: cache) {
                    rebuilt.append(top)
                    return el().size(300, 32 + top)
                }
            )
        }
        _ = rt.frame(at: 0)
        #expect(seen.last == .zero)
        #expect(rebuilt == [0])
        #expect(rt.element(byKey: "header")?.target[1] == 0)
        rt.setFullScreenState(true)
        rt.setFullScreenTopInset(52)
        _ = rt.frame(at: 0.1)
        #expect(rt.windowChromeInsets().top == 52)
        #expect(rt.element(byKey: "header")?.target[1] == 52)
        #expect(seen.last?.top == 52 && rebuilt.last == 52)
        let commits = rt.viewCommitCount
        rt.setFullScreenTopInset(52)
        _ = rt.frame(at: 0.2)
        #expect(rt.viewCommitCount == commits)
        rt.setChromeInsets(ChromeInsets(leading: 12, height: 40, top: 28))
        #expect(rt.fullScreenTopInset() == 28)
        rt.update(at: 0.3) { zoomed, tx in zoomed = true; tx.instant() }
        _ = rt.frame(at: 0.3)
        #expect(rt.windowChromeInsets().top == 28)
        #expect(seen.last == ChromeInsets(leading: 6, height: 20, top: 14))
        #expect(rebuilt.last == 14)
        rt.setFullScreenTopInset(-12)
        _ = rt.frame(at: 0.4)
        #expect(rt.windowChromeInsets() == ChromeInsets(leading: 12, height: 40))
        #expect(seen.last?.top == 0 && rebuilt.last == 0)
        var invalid = ChromeInsets(height: 42)
        invalid.top = .nan
        rt.setChromeInsets(invalid)
        #expect(rt.fullScreenTopInset() == 0)
        rt.setFullScreenTopInset(.infinity)
        #expect(rt.windowChromeInsets().top == 0)
    }

    @Test func fractionalNativeHitBoxesRespectMirroringAndEnabledState() {
        var caption = TitlebarCaption(height: 31.5, mirrored: false, minimizable: false)
        let rects = caption.rects(width: 320, scale: 1.25)
        #expect(rects.map(\.0) == [.minimize, .maximize, .close])
        #expect(rects[2].1 == [273.6, 0, 46.4, 31.2])
        #expect(caption.hit(width: 320, scale: 1.25, at: Vec2(295, 2)) == .close)
        #expect(caption.hit(width: 320, scale: 1.25, at: Vec2(248, 2)) == .maximize)
        #expect(caption.hit(width: 320, scale: 1.25, at: Vec2(190, 2)) == nil)
        #expect(caption.hit(width: 320, scale: 1.25, at: Vec2(295, 31.2)) == nil)
        caption.mirrored = true
        #expect(caption.hit(width: 320, scale: 1.25, at: .zero) == .close)
        #expect(caption.hit(width: 320, scale: 1.25, at: Vec2(46.4, 0)) == .maximize)
        caption.hidden = true
        #expect(caption.hit(width: 320, scale: 1.25, at: .zero) == nil)
    }

    @Test func headlessMacChromeTracksControlsAndKeepsTheTopInset() {
        let bar = Titlebar(height: 40).trafficLights(18, 12)
        let rt = Runtime<Bool>(state: true, viewport: Vec2(360, 120)) { shown, cx in
            cx.setTitlebar(bar.controls(shown))
            return el().key("app")
        }
        rt.setHeadlessChrome(.standard, titlebar: bar, borderless: false, platform: .macOS)
        rt.setFullScreenTopInset(12)
        _ = rt.frame(at: 0)
        #expect(rt.headlessChromeCurrent == bar.macChrome(.standard))
        #expect(rt.windowChromeInsets().height == 40)
        #expect(rt.windowChromeInsets().top == 12)
        rt.update(at: 1) { shown, tx in shown = false; tx.instant() }
        _ = rt.frame(at: 1)
        // runtime/input/titlebar.rs::headless_chrome_with suppresses the
        // simulated traffic lights while keeping titlebar drag regions enabled.
        #expect(rt.headlessChromeCurrent == Chrome(fullSizeContent: false, trafficLights: nil, dragRegions: true))
        #expect(rt.headlessChromeCurrent.trafficLightRectsIn(width: 360, rtl: false) == nil)
        #expect(rt.windowChromeInsets() == ChromeInsets(height: 40, top: 12))
    }
}
