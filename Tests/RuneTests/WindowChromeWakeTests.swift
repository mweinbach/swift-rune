import Testing
@testable import Rune

@Suite("Host settings invalidate the mounted view and memoized contents")
struct WindowChromeWakeTests {
    @Test func defaultWindowChromeMatchesSharedWindowsAndHonorsExplicitStyle() {
        let app = App<Void>(title: "Preferences", size: Vec2(300, 120), state: ()) { _, cx in
            col().wFull().pt(cx.titlebarInset() > 0 ? 44 : 12)
                .child(el().key("first").size(160, 28))
        }
        let shared = SharedWindowSpec<Void>("child", title: "Child", size: app.size) { _, _ in el() }
        #expect(app.chromeStyle == .default)
        #expect(shared.chrome == app.chromeStyle)
        for (style, offset) in [(app, Float(44)), (app.chrome(.standard), 12), (app.chrome(.borderless), 12)] {
            let rt = style.headlessRuntime()
            _ = rt.frame(at: 0)
            #expect(rt.presented("first")?.rect[1] == offset)
        }
    }

    @Test func titlebarInsetPositionsAndRestoresContent() {
        let rt = Runtime<Void>(state: (), viewport: Vec2(300, 40), pixelScale: 1) { _, cx in
            row().size(300, 40).child(el().key("leading").w(cx.titlebarInset()))
                .child(el().key("title").size(50, 20))
        }
        _ = rt.frame(at: 0)
        #expect(rt.presented("title")?.rect[0] == 0)
        rt.setTitlebarInset(Chrome.default.titlebarInset())
        _ = rt.frame(at: 0.1)
        _ = rt.frame(at: 5)
        #expect(rt.presented("title")?.rect[0] == 67)
        rt.setTitlebarInset(0)
        _ = rt.frame(at: 5.1)
        _ = rt.frame(at: 10)
        #expect(rt.presented("title")?.rect[0] == 0)
        #expect(Chrome.standard.titlebarInset() == 0)
    }

    @Test func accentAndFocusColorReachFrozenVersion() {
        let rt = Runtime<Void>(state: (), viewport: Vec2(300, 40), pixelScale: 1, systemDark: true) { _, cx in
            let accent = cx.accent(), focus = cx.focusColor()
            return row().size(300, 40)
                .child(el().key("accent").size(accent.g * 100, 10))
                .child(memo("ring", 0) { el().size(focus.a * 100, 10) })
        }
        func widths() -> [Float] {
            ["accent", "ring"].map { ((rt.presented($0)?.rect[2] ?? -1) * 10).rounded() / 10 }
        }
        _ = rt.frame(at: 0)
        #expect(widths() == [23.1, 50])
        let pink = Color(r: 1, g: 0.2, b: 0.6)
        rt.setSystemAccent(SystemAccent(lightAccent: pink, darkAccent: pink)
            .withFocus(light: pink, dark: pink.alpha(0.7)))
        _ = rt.frame(at: 0.1)
        _ = rt.frame(at: 5)
        #expect(widths() == [20, 70])
    }

    #if !os(iOS) && !os(tvOS) && !os(visionOS)
    @Test func scrollBarPolicyAndAutomaticOverlayAffectScopedReads() {
        var directReads = [Bool]()
        var memoReads = [Bool]()
        let rt = Runtime<Void>(state: (), viewport: Vec2(300, 40), pixelScale: 1) { _, cx in
            let overlay = cx.overlayScrollBars()
            directReads.append(overlay)
            return row().size(300, 40)
                .child(el().key("cx").size(overlay ? 20 : 80, 10))
                .child(memo("memo", 0) {
                    let automatic = systemScrollBars().isOverlay(scrollerOverlay: systemScrollerOverlay())
                    memoReads.append(automatic)
                    return el().size(automatic ? 30 : 90, 10)
                })
        }
        func widths(_ at: Double) -> [Float] {
            // Rust frame(dt) applies an elapsed duration after the commit.
            // Swift frame(at:) starts motion at an absolute commit timestamp.
            _ = rt.frame(at: at)
            #expect(directReads.last == memoReads.last)
            if at > 0 { _ = rt.frame(at: at + 5) }
            return ["cx", "memo"].map { rt.presented($0)?.rect[2] ?? -1 }
        }
        #expect(widths(0) == [20, 30])
        rt.setSystemScrollBars(.always)
        #expect(widths(5) == [80, 90])
        rt.setSystemScrollBars(.automatic)
        rt.setSystemScrollerOverlay(true)
        #expect(widths(10) == [20, 30])
        rt.setSystemScrollerOverlay(false)
        #expect(widths(15) == [80, 90])
        #expect(directReads == [true, false, true, false])
        #expect(memoReads == directReads)
    }
    #endif
}
