import Testing
@testable import Rune

/// crates/rune/src/runtime/{anchor_boundary_tests,anchor_fit_tests,cx/viewport_tests}.rs
@Suite("Keyboard-aware attached overlays")
struct KeyboardAwareAnchorsTests {
    private final class Seen {
        var top: Side?
        var mid: Side?
        var submenu: [Float]?
    }

    @Test func portraitInsetsFlipOnlyTheObstructedMenusAndLeaveTheScrimFullScreen() {
        let rt = Runtime(state: Seen(), viewport: Vec2(390, 844), pixelScale: 1) { state, cx in
            state.top = cx.anchorPlacement("top-pop")?.0
            state.mid = cx.anchorPlacement("mid-pop")?.0
            let triggers: [El<Seen>] = [
                el().key("top").absolute(x: 20, y: 70).size(80, 24),
                el().key("bot").absolute(x: 20, y: 740).size(80, 24),
                el().key("mid").absolute(x: 20, y: 440).size(80, 24),
                el().key("exact").absolute(x: 200, y: 400).size(80, 24),
            ]
            return col().size(390, 844).children(triggers)
                .child(col().key("top-pop").size(120, 60).anchored("top", side: .top, gap: 4))
                .child(col().key("bot-pop").size(120, 60).anchored("bot", side: .bottom, gap: 4))
                .child(col().key("mid-pop").size(120, 80).anchored("mid", side: .bottom, gap: 4))
                .child(col().key("exact-pop").size(120, 72).anchored("exact", side: .bottom, gap: 4))
                .child(el().key("scrim").size(390, 844).anchoredBackdrop("mid"))
        }
        rt.setSafeArea(top: 59, bottom: 34)
        _ = rt.frame(at: 0)
        #expect(rt.presented("top-pop")?.rect == [20, 98, 120, 60])
        #expect(rt.state.top == .bottom)
        #expect(rt.presented("bot-pop")?.rect == [20, 676, 120, 60])
        #expect(rt.presented("mid-pop")?.rect == [20, 468, 120, 80])
        #expect(rt.state.mid == .bottom)
        #expect(rt.presented("scrim")?.rect == [0, 0, 390, 844])
        rt.setKeyboardInset(336)
        _ = rt.frame(at: 1.0 / 60)
        #expect(rt.presented("mid-pop")?.rect == [20, 356, 120, 80])
        #expect(rt.state.mid == .top)
        #expect(rt.presented("exact-pop")?.rect == [200, 428, 120, 72])
        #expect(rt.presented("scrim")?.rect == [0, 0, 390, 844])
    }

    @Test func horizontalNotchesAndNestedMenusAreAppliedBeforeLayoutReadback() {
        let landscape = Runtime(state: (), viewport: Vec2(852, 393), pixelScale: 1) { _, _ in
            col().sizeFull()
                .child(el().key("r").absolute(x: 720, y: 100).size(40, 24))
                .child(el().key("l").absolute(x: 60, y: 100).size(40, 24))
                .child(col().key("right").size(120, 40).anchored("r", side: .right, gap: 4))
                .child(col().key("left").size(120, 40).anchored("l", side: .bottom, align: .center, gap: 4))
        }
        landscape.setSafeArea(right: 59, bottom: 21, left: 59)
        _ = landscape.frame(at: 0)
        #expect(landscape.presented("right")?.rect == [596, 100, 120, 40])
        #expect(landscape.presented("left")?.rect == [67, 128, 120, 40])
        let rt = Runtime(state: Seen(), viewport: Vec2(390, 844), pixelScale: 1) { state, cx in
            state.submenu = cx.layout("submenu")
            return col().sizeFull()
                .child(el().key("btn").absolute(x: 20, y: 440).size(80, 24))
                .child(col().key("parent").size(120, 80).anchored("btn", side: .bottom, gap: 4)
                    .child(el().key("item").size(120, 30)))
                .child(col().key("submenu").size(100, 50).anchored("item", side: .right, gap: 4))
        }
        rt.setSafeArea(top: 59, bottom: 34)
        rt.setKeyboardInset(336)
        _ = rt.frame(at: 0)
        #expect(rt.presented("submenu")?.rect == [144, 356, 100, 50])
        #expect(rt.state.submenu == [144, 356, 100, 50])
    }

    @Test func fittedMenusFollowExplicitAndVisualViewportChangesWithoutWindowReads() {
        func menu(_ zoom: Bool) -> Runtime<Bool> {
            Runtime(state: zoom, viewport: zoom ? Vec2(600, 800) : Vec2(390, 844), pixelScale: 1) { zoomed, cx in
                if zoomed { cx.zoom(2) }
                let rows: [El<Bool>] = (0..<40).map { el().key("r\($0)").w(100).h(20) }
                let list = col().key("scroll").shrink().minH(0).scroll(ScrollSpec(stickBottom: false))
                    .child(col().key("rows").children(rows))
                return col().sizeFull()
                    .child(el().key("target").absolute(x: 20, y: zoomed ? 40 : 100)
                        .size(zoomed ? 60 : 80, zoomed ? 20 : 24))
                    .child(col().key("menu").w(100).child(list).anchoredFit("target", side: .bottom, gap: 4))
            }
        }
        let rt = menu(false)
        rt.setSafeArea(top: 59, bottom: 34)
        rt.setKeyboardInset(336)
        _ = rt.frame(at: 0)
        #expect(rt.presented("menu")?.rect == [20, 128, 100, 371])
        rt.setVisibleViewport([0, 80, 390, 320])
        _ = rt.frame(at: 1.0 / 60)
        #expect(rt.presented("menu")?.rect == [20, 128, 100, 263])
        rt.setVisibleViewport(nil)
        rt.setVisualViewportY(70...440)
        _ = rt.frame(at: 2.0 / 60)
        #expect(rt.presented("menu")?.rect == [20, 128, 100, 303])

        let zoomed = menu(true)
        zoomed.setSafeArea(top: 48, bottom: 32)
        zoomed.setKeyboardInset(300)
        _ = zoomed.frame(at: 0)
        #expect(zoomed.presented("menu")?.rect == [20, 64, 100, 177])
    }

    @Test func keyboardAwarenessIsSharedAndStaysLatchedAcrossReuseAndResize() {
        let rt = Runtime(state: 0, viewport: Vec2(390, 844), pixelScale: 1) { value, cx in
            _ = cx.windowSize()
            _ = cx.safeArea()
            _ = cx.unoccludedViewportSize()
            if value > 0 {
                return memo("keyboard", deps: 0) {
                    let sub: Cx<String> = cx.retype()
                    _ = sub.keyboardInset()
                    return el().key("inner").size(10, 10)
                }
            }
            return el().size(10, 10)
        }
        #expect(!rt.keyboardInsetRead())
        _ = rt.frame(at: 0)
        #expect(!rt.keyboardInsetRead())
        for value in [1, 2, 0] {
            rt.update { state, _ in state = value }
            _ = rt.frame(at: rt.currentTime + 1.0 / 60)
            #expect(rt.keyboardInsetRead())
        }
        rt.setViewport(Vec2(400, 844), pixelScale: 1)
        _ = rt.frame(at: rt.currentTime + 1.0 / 60)
        #expect(rt.keyboardInsetRead())
        let visible = Runtime(state: (), viewport: Vec2(390, 844), pixelScale: 1) { _, cx in
            _ = cx.visibleViewport()
            return el().size(10, 10)
        }
        _ = visible.frame(at: 0)
        #expect(visible.keyboardInsetRead())
    }
}
