import Testing
@testable import RuneKit
@testable import Rune
import RuneMotion

@MainActor
@Suite("Overlay scroll bar hit testing")
struct ScrollBarHitGateTests {
    private struct Buttons {
        var count = 20
        var clicks: [Int] = []
        var style = KitScrollBarStyle.neutral(dark: true)
        var rtl = false
    }

    private func list(_ buttons: Buttons = Buttons(), onView: @escaping () -> Void = {}) -> Runtime<Buttons> {
        let rt = Runtime(state: buttons, viewport: Vec2(340, 120), pixelScale: 1) { state, _ in
            onView()
            let rows: [El<Buttons>] = (0..<state.count).map { i in
                row().key("row-\(i)").wFull().h(32).itemsCenter()
                    .child(El<Buttons>().grow(1).h(32))
                    .child(El<Buttons>().key("btn-\(i)").size(20, 20).onPress { $0.clicks.append(i) })
            }
            let view: El<Buttons> = col().key("scroll").wFull().h(120).scroll(stickBottom: false)
                .child(col().wFull().children(rows)).scrollBarStyled(state.style)
            return col().size(340, 120).dir(state.rtl ? .rtl : .ltr).child(view)
        }
        rt.setSystemScrollBars(.whenScrolling)
        _ = rt.frame(at: 0)
        return rt
    }

    private func frames(_ runtime: Runtime<Buttons>, _ count: Int, _ time: inout Double) {
        for _ in 0..<count {
            time += 1.0 / 60
            _ = runtime.frame(at: time)
        }
    }

    private func click(_ runtime: Runtime<Buttons>, _ point: Vec2, _ time: inout Double, hover: Bool = true) {
        if hover {
            runtime.pointerMove(to: point, at: time)
            frames(runtime, 1, &time)
        }
        runtime.pointerDown(at: point, at: time)
        runtime.pointerUp(at: point, at: time)
        frames(runtime, 1, &time)
    }

    @Test func hoverNeedsTimeBeforeItCanInterceptViewContent() {
        let rt = list(Buttons(count: 3))
        var time = 0.0
        frames(rt, 2, &time)
        let xs: [Float] = [337, 332, 328]
        for x in xs { click(rt, Vec2(x, 16), &time) }
        #expect(rt.state.clicks == [0, 0, 0])
        rt.pointerMove(to: Vec2(100, 16), at: time)
        frames(rt, 2, &time)
        rt.update { state, _ in state.count = 5; state.clicks = [] }
        frames(rt, 2, &time)
        #expect(rt.element(byKey: "scroll-bar")?.opacity == 0)
        for x in xs {
            #expect(rt.elementAtWith(x, 16, pick: Pick().interactive())?.key == "btn-0")
            click(rt, Vec2(x, 16), &time, hover: false)
        }
        #expect(rt.state.clicks == [0, 0, 0])
        rt.pointerMove(to: Vec2(100, 60), at: time)
        frames(rt, 90, &time)
        for x in xs { click(rt, Vec2(x, 16), &time) }
        #expect(rt.state.clicks == [0, 0, 0, 0, 0, 0])
        rt.pointerMove(to: Vec2(100, 60), at: time)
        frames(rt, 5, &time)
        click(rt, Vec2(337, 110), &time, hover: false)
        #expect(rt.state.clicks.last == 3)
        #expect(rt.scrollOffset64(forKey: "scroll").y == 0)
        #expect(rt.liveOnlyWarnings.isEmpty)
    }

    @Test func settledHoverAndWheelRevealMakeTheThumbDraggableWithoutRebuilding() throws {
        for wheel in [true, false] {
            var views = 0
            let rt = list { views += 1 }
            rt.checkLiveOnly(false)
            var time = 0.0
            frames(rt, 2, &time)
            let before = views
            if wheel {
                rt.wheel(WheelEvent(dy: -32), at: Vec2(100, 60), now: time)
            } else {
                rt.pointerMove(to: Vec2(337, 16), at: time)
            }
            frames(rt, 14, &time)
            let rect = try #require(rt.element(byKey: "thumb")?.rect)
            let point = Vec2(rect[0] + rect[2] * 0.5, rect[1] + rect[3] * 0.5)
            let target = rt.elementAtWith(point.x, point.y, pick: Pick().interactive())?.key
            #expect(target == (wheel ? "press-strip" : "press-hover"))
            rt.pointerMove(to: point, at: time)
            rt.pointerDown(at: point, at: time)
            let moved = Vec2(point.x, point.y + 40)
            rt.pointerMove(to: moved, at: time)
            frames(rt, 1, &time)
            rt.pointerUp(at: moved, at: time)
            frames(rt, 2, &time)
            #expect(rt.scrollOffset64(forKey: "scroll").y > 100)
            #expect(rt.state.clicks.isEmpty)
            #expect(views == before)
            rt.pointerMove(to: Vec2(100, 60), at: time)
            frames(rt, 110, &time)
            #expect(rt.element(byKey: "scroll-bar")?.opacity == 0)
        }
    }

    @Test func scrollOnlyIgnoresTheEmptyTrackAndHoldsAShownThumb() throws {
        let rt = list(Buttons(style: .neutral(dark: true).scrollOnly()))
        var time = 0.0
        frames(rt, 2, &time)
        rt.pointerMove(to: Vec2(335, 16), at: time)
        frames(rt, 40, &time)
        #expect(rt.element(byKey: "scroll-bar")?.opacity == 0)
        click(rt, Vec2(335, 16), &time)
        #expect(rt.state.clicks == [0])
        rt.wheel(WheelEvent(dy: -20), at: Vec2(100, 60), now: time)
        frames(rt, 8, &time)
        let rect = try #require(rt.element(byKey: "thumb")?.rect)
        rt.pointerMove(to: Vec2(rect[0] + rect[2] * 0.5, rect[1] + rect[3] * 0.5), at: time)
        frames(rt, 90, &time)
        #expect((rt.element(byKey: "scroll-bar")?.opacity ?? 0) > 0.99)
        rt.pointerMove(to: Vec2(335, 110), at: time)
        frames(rt, 100, &time)
        #expect(rt.element(byKey: "scroll-bar")?.opacity == 0)
    }

    @Test func alwaysVisibleAndGutterBarsDoNotUseDelayedTargets() {
        let base = KitScrollBarStyle.neutral(dark: true)
        for style in [base.alwaysVisible(), base.gutter(), base.gutter().alwaysVisible()] {
            let rt = list(Buttons(style: style))
            var time = 0.0
            frames(rt, 2, &time)
            #expect(rt.element(byKey: "press-strip") == nil)
            #expect(rt.element(byKey: "press-hover") == nil)
        }
        #expect(!base.gutter().inside().gutter)
        #expect(!base.inside().gutter().inside)
        #expect(base.gutter().inside().thumbOnly().thumbOnly)
        let rt = list(Buttons(style: base.alwaysVisible().thumbOnly()))
        var time = 0.0
        frames(rt, 2, &time)
        click(rt, Vec2(337, 110), &time)
        #expect(rt.state.clicks == [3])
        #expect(rt.scrollOffset64(forKey: "scroll").y == 0)
    }

    @Test func rightToLeftHitStripAlsoPassesEarlyClicksThrough() {
        let rt = list(Buttons(rtl: true))
        var time = 0.0
        frames(rt, 2, &time)
        click(rt, Vec2(3, 16), &time)
        #expect(rt.state.clicks == [0])
        frames(rt, 16, &time)
        #expect(rt.elementAtWith(3, 16, pick: Pick().interactive())?.key == "press-hover")
    }
}
