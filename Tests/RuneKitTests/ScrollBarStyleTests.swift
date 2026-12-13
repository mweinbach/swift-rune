import Rune
import RuneKit
import Testing

@MainActor
struct ScrollBarStyleTests {
    private let kit = Kit.neutral(dark: true)
    private var contrast: SystemContrast {
        SystemContrast(window: .black, text: .white, highlight: Color.hex("#8ee3f0")!,
            highlightText: Color.hex("#263b50")!, disabled: Color.hex("#a6a6a6")!,
            button: Color.hex("#181818")!, buttonText: .white, link: Color.hex("#75e9fc")!)
    }

    @Test func palettesAndIndividualOverrides() throws {
        for style: KitScrollBarStyle in [.fromKit(kit), .scrollView(kit), .native(kit), .menuScroll(kit), .windows(kit)] {
            #expect(style.thumbPressColor == nil)
            #expect(style.trackBorderColor == nil && style.trackBorderWidth == nil)
            #expect(style.systemContrast(nil) == style)
        }
        let native = KitScrollBarStyle.native(kit)
        #expect(native.arrowInk(.white).arrowInkHover(.black).arrowInkPress(.white)
            .arrowHover(.white).arrowPress(.black) == native)
        let windows = KitScrollBarStyle.windows(kit)
        #expect(windows.arrows?.ink == kit.c.iconMuted && windows.arrows?.inkHover == kit.c.iconBase)
        #expect(windows.arrows?.inkPress == nil)
        let style = windows.systemContrast(contrast)
        #expect(style.thumbColor == contrast.buttonText)
        #expect(style.thumbHoverColor == contrast.highlight && style.thumbPressColor == contrast.highlight)
        #expect(style.trackColor == contrast.window && style.trackHoverColor == nil)
        #expect(style.trackBorderWidth == 1 && style.trackBorderColor == contrast.buttonText)
        #expect(style.arrows?.ink == contrast.buttonText)
        #expect(style.arrows?.inkHover == contrast.highlightText && style.arrows?.inkPress == contrast.button)
        #expect(style.arrows?.hover == contrast.highlight && style.arrows?.press == contrast.buttonText)
        let changed = style.arrowPress(.black).arrowInkPress(.white).thumbPress(.black)
        #expect(changed.arrows?.press == .black && changed.arrows?.inkPress == .white)
        #expect(changed.thumbPressColor == .black && changed.trackBorderColor == style.trackBorderColor)
        var forced = kit
        forced.forced = contrast.highlight
        let automatic = KitScrollBarStyle.windows(forced)
        #expect(automatic.trackColor == forced.c.bgBase && automatic.trackBorderColor == forced.c.textBase)
        #expect(automatic.thumbColor == forced.c.textBase)
        #expect(automatic.thumbHoverColor == contrast.highlight && automatic.thumbPressColor == contrast.highlight)
        let arrows = try #require(automatic.arrows)
        #expect(arrows.ink == forced.c.textBase && arrows.inkHover == forced.c.textContrast)
        #expect(arrows.inkPress == forced.c.bgBase && arrows.press == forced.c.textBase)
        #expect(automatic.systemContrast(contrast) == style)
    }

    @Test func windowsContrastPalettesRemainLegible() throws {
        let colors = [
            ["#202020", "#ffffff", "#8ee3f0", "#263b50", "#a6a6a6", "#75e9fc"],
            ["#fffaef", "#3d3d3d", "#903909", "#fff5e3", "#6d6d6d", "#1c5e75"],
            ["#2d3236", "#ffffff", "#a1bfde", "#212d3b", "#a6a6a6", "#70ebde"],
            ["#000000", "#ffffff", "#d6b4fd", "#2b2b2b", "#a6a6a6", "#8080ff"],
        ]
        func luminance(_ color: Color) -> Float { 0.2126 * color.r + 0.7152 * color.g + 0.0722 * color.b }
        func legible(_ a: Color, _ b: Color) -> Bool {
            let x = luminance(a), y = luminance(b)
            return (max(x, y) + 0.05) / (min(x, y) + 0.05) >= 4.5
        }
        for row in colors {
            let c = try row.map { try #require(Color.hex($0)) }
            let palette = SystemContrast(window: c[0], text: c[1], highlight: c[2], highlightText: c[3],
                disabled: c[4], button: c[0], buttonText: c[1], link: c[5])
            let style = KitScrollBarStyle.windows(kit).systemContrast(palette)
            let arrows = try #require(style.arrows)
            let track = try #require(style.trackColor)
            for color in [style.thumbColor, style.thumbHoverColor, try #require(style.thumbPressColor),
                          try #require(style.trackBorderColor), arrows.ink] {
                #expect(legible(track, color))
            }
            #expect(legible(arrows.hover, arrows.inkHover))
            #expect(legible(arrows.press, try #require(arrows.inkPress)))
        }
    }

    @MainActor
    private final class Driver {
        let rt: Runtime<KitScrollBarStyle>
        var time: Double = 0

        init(_ style: KitScrollBarStyle, rtl: Bool = false, xy: Bool = false) {
            rt = Runtime(state: style, viewport: Vec2(200, 100)) { style, _ in
                let viewport: El<KitScrollBarStyle>
                if xy {
                    viewport = col().key("scroll").size(200, 100).scrollXY()
                        .child(el().key("canvas").size(800, 600))
                        .scrollBarsXYStyled(vertical: style, horizontal: style.horizontal())
                } else if style.horizontal {
                    viewport = row().key("scroll").size(200, 100).scrollX()
                        .child(el().key("canvas").size(800, 100)).scrollBarStyled(style)
                } else {
                    viewport = col().key("scroll").wFull().h(100).scroll(stickBottom: false)
                        .child(col().children((0..<20).map { i in el().key("row\(i)").wFull().h(20) }))
                        .scrollBarStyled(style)
                }
                return col().size(200, 100).dir(rtl ? .rtl : .ltr).child(viewport)
            }
            rt.checkLiveOnly(false)
            frames(2)
        }
        func frames(_ count: Int = 30) {
            for _ in 0..<count {
                time += 1 / 60
                _ = rt.frame(at: time)
            }
        }
        func element(_ key: String) throws -> ElementInfo {
            try #require(rt.elements().first { $0.key == key && !$0.exiting }, "Missing element \(key)")
        }
        func move(_ p: Vec2) { rt.pointerMove(to: p, at: time); frames() }
        func press(_ p: Vec2) { rt.pointerDown(at: p, at: time); frames() }
        func release(_ p: Vec2) { rt.pointerUp(at: p, at: time); frames() }
    }

    @Test func stripBorderTracksOrientationWithoutChangingThickness() throws {
        let base = KitScrollBarStyle.windows(kit)
        let edged = base.trackBorder(2, .white)
        #expect(edged.trackBorderWidth == 2 && edged.trackBorderColor == .white)
        for width: Float in [0, -1, .nan, .infinity, -.infinity] {
            let cleared = edged.trackBorder(width, .white)
            #expect(cleared.trackBorderWidth == nil && cleared.trackBorderColor == nil)
        }
        for (rtl, horizontal) in [(false, false), (true, false), (false, true)] {
            let d = Driver(edged.horizontal(horizontal), rtl: rtl)
            let bar = try d.element("scroll-bar")
            #expect(bar.borderColor == .white)
            #expect(bar.rect[horizontal ? 3 : 2] == ScrollBarMetrics.windowsStrip)
        }
        let both = Driver(edged, xy: true)
        #expect(try both.element("scroll-bar").borderColor == .white)
        #expect(try both.element("scroll-bar-x").borderColor == .white)
        let cleared = Driver(edged.trackBorder(0, .white))
        #expect(try cleared.element("scroll-bar").borderColor == nil)
    }

    @Test func thumbPressFollowsOnlyTheActiveDragWithoutViewCommits() throws {
        let rest = try #require(Color.hex("#445566"))
        let hover = try #require(Color.hex("#6688aa"))
        let press = try #require(Color.hex("#ff3366"))
        let d = Driver(KitScrollBarStyle.windows(kit).thumb(rest).thumbHover(hover).thumbPress(press))
        let base = d.rt.viewCommitCount
        let start = Vec2(191, 24)
        #expect(try d.element("thumb").fill == rest)
        d.move(start)
        #expect(try d.element("thumb").fill == hover)
        d.press(start)
        #expect(try d.element("thumb").fill == press)
        d.move(Vec2(60, 40))
        #expect(try d.element("thumb").fill == press)
        d.release(Vec2(60, 40))
        #expect(try d.element("thumb").fill == rest)
        let rect = try d.element("thumb").rect
        let point = Vec2(191, rect[1] + rect[3] / 2)
        d.move(point)
        d.press(point)
        #expect(try d.element("thumb").fill == press)
        d.release(point)
        #expect(try d.element("thumb").fill == hover)
        d.move(Vec2(191, 94))
        d.press(Vec2(191, 94))
        #expect(try d.element("thumb").fill != press)
        d.release(Vec2(191, 94))
        #expect(d.rt.viewCommitCount == base)
    }

    @Test func liveArrowInkAndContrastToggle() throws {
        let base = KitScrollBarStyle.windows(kit)
        let rest = base.arrowInk(.black).arrowInkHover(.white)
            .arrowHover(contrast.highlight).arrowPress(contrast.button)
        let d = Driver(rest)
        let bottom = Vec2(191, 91)
        #expect(try d.element("arrow-end").textColor == .black)
        d.move(bottom)
        #expect(try d.element("arrow-end").textColor == .white)
        d.press(bottom)
        #expect(try d.element("arrow-end").textColor == .white)
        d.release(bottom)
        d.move(Vec2(20, 30))
        d.rt.update(at: d.time) { state, _ in state = state.systemContrast(contrast) }
        d.frames()
        #expect(try d.element("scroll-bar").fill == contrast.window)
        #expect(try d.element("scroll-bar").borderColor == contrast.buttonText)
        #expect(try d.element("thumb").fill == contrast.buttonText)
        d.move(bottom)
        #expect(try d.element("arrow-end").fill == contrast.highlight)
        #expect(try d.element("arrow-end").textColor == contrast.highlightText)
        d.press(bottom)
        #expect(try d.element("arrow-end").fill == contrast.buttonText)
        #expect(try d.element("arrow-end").textColor == contrast.button)
        d.release(bottom)
        d.rt.update(at: d.time) { state, _ in state = base }
        d.frames()
        #expect(try d.element("scroll-bar").borderColor == nil)
        #expect(try d.element("arrow-end").textColor == kit.c.iconBase)
    }
}
