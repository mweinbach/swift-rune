import Testing
@testable import Rune

@Suite("Large Content Viewer")
struct LargeContentViewerTests {
    private let icon = IconSource(SVGIcon.svg("home", #"<svg viewBox="0 0 20 20"><path d="M0 0L10 0L0 10Z"/></svg>"#))

    @Test func emptyMetadataStaysColdAndClearingDoesNotAlterCopies() throws {
        let plain: El<Void> = el().size(48, 48)
        let empty = plain.largeContent("")
        #expect(plain._cold == nil && empty._cold == nil)
        let labeled = plain.largeContent("Home", icon: icon)
        let spec = try #require(labeled.largeContentRef())
        #expect(spec == LargeContentSpec.fromStatic("Home", icon: icon))
        #expect(!spec.isEmpty && spec.icon == icon)
        #expect(labeled.largeContent("", nil).largeContentRef() == nil)
        #expect(labeled.largeContentRef()?.title == "Home")
        #expect(plain.largeContent("", icon).largeContentRef()?.title == nil)
        #expect(plain.largeContent("", icon).largeContentRef()?.icon == icon)
        #expect(LargeContentSpec.fromStatic("").isEmpty)
    }

    @Test func nestedControlsObstructionAndModalFocus() {
        let icon = self.icon
        let rt = Runtime(state: 0, viewport: Vec2(300, 200), pixelScale: 2) { mode, _ in
            var root: El<Int> = col().size(300, 200).instantChanges()
                .child(row().size(300, 56)
                    .child(el().key("home").size(100, 56).largeContent("Home", icon))
                    .child(col().key("outer").size(100, 56).largeContent("Outer")
                        .child(el().key("inner").size(40, 40).largeContent("Inner")))
                    .child(el().size(50, 56).inert().largeContent("Inert"))
                    .child(el().size(50, 56).opacity(0).largeContent("Hidden")))
            if mode == 1 { root = root.child(el().pin(top: 0, right: 0, bottom: 0, left: 0)) }
            if mode == 2 { root = root.child(el().pin(top: 0, left: 0).size(80, 52).bg(.white)) }
            if mode == 3 {
                root = root.child(col().pin(top: 0, right: 0, bottom: 0, left: 0).modal()
                    .child(el().key("modal").size(80, 44).largeContent("Action")))
            }
            return root
        }
        _ = rt.frame(at: 0)
        #expect(rt.largeContentAt(20, 10)?.icon == icon)
        #expect(rt.largeContentAt(115, 15)?.title == "Inner")
        #expect(rt.largeContentAt(180, 45)?.title == "Outer")
        for point in [Vec2(225, 20), Vec2(275, 20), Vec2(20, 120), Vec2(-10, 10), Vec2(.nan, 10), Vec2(10, .infinity)] {
            #expect(rt.largeContentAt(point) == nil)
        }
        func change(_ mode: Int) {
            rt.update(at: Double(mode)) { state, tx in state = mode; tx.instant() }
            _ = rt.frame(at: Double(mode))
        }
        change(1)
        #expect(rt.largeContentAt(20, 10)?.key == "home")
        change(2)
        #expect(rt.largeContentAt(20, 10) == nil)
        #expect(rt.largeContentAt(115, 15)?.key == "inner")
        change(3)
        #expect(rt.largeContentAt(20, 10)?.key == "modal")
        #expect(rt.largeContentAt(180, 45) == nil)
    }

    @Test func clipAndWindowZoomApplyOnce() {
        let rt = Runtime(state: (), viewport: Vec2(400, 200), pixelScale: 1) { _, cx in
            cx.zoom(2)
            return col().size(200, 100)
                .child(col().key("scroller").size(100, 40).scrollY()
                    .child(el().key("first").size(100, 40).shrink(0).largeContent("First"))
                    .child(el().key("second").size(100, 40).shrink(0).largeContent("Second")))
        }
        _ = rt.frame(at: 0)
        #expect(rt.largeContentAtWindow(Vec2(40, 40))?.key == "first")
        #expect(rt.largeContentAtWindow(Vec2(40, 120)) == nil)
        rt.update(at: 1) { _, tx in tx.scrollToInstant("scroller", x: 0, y: 40) }
        _ = rt.frame(at: 1)
        #expect(rt.largeContentAtWindow(Vec2(40, 40))?.key == "second")
    }

    private struct Model {
        var taps = 0
        var nested = 0
        var touch = false
        var removed = false
    }

    @Test func liftQueuesOnlyOneTouchAndResolvesTheCurrentAncestor() throws {
        let rt = Runtime(state: Model(), viewport: Vec2(320, 80), pixelScale: 1) { model, _ in
            var bar: El<Model> = row().size(320, 56).instantChanges()
            if !model.removed {
                bar = bar.child(el().key("home").size(80, 56).largeContent("Home").onPress { s, tx in
                    s.taps += 1
                    s.touch = tx.touchTap() && tx.pressPointValue?.touch == true
                })
            }
            return bar.child(col().size(80, 56).onPress { s, _ in s.nested += 1 }
                    .child(el().key("inside").size(40, 40).largeContent("Nested")))
                .child(el().key("disabled").size(80, 56).ariaDisabled(true).largeContent("Disabled")
                    .onPress { s, _ in s.taps += 100 })
                .child(el().key("plain").size(80, 56).largeContent("Label"))
        }
        _ = rt.frame(at: 0)
        let home = try #require(rt.largeContentAt(30, 28))
        rt.touch(id: 1, phase: .started, at: Vec2(30, 28), time: 0.1)
        _ = rt.frame(at: 0.1)
        #expect(rt.activateLargeContentItem(home, point: Vec2(30, 28)))
        #expect(rt.state.taps == 0)
        rt.touch(id: 1, phase: .ended, at: Vec2(30, 28), time: 0.5)
        _ = rt.frame(at: 0.5)
        #expect(rt.state.taps == 1 && rt.state.touch)
        let nested = try #require(rt.largeContentAt(95, 20))
        #expect(rt.activateLargeContentNodeWindow(nested.nodeID, point: Vec2(95, 20)))
        _ = rt.frame(at: 0.6)
        #expect(rt.state.nested == 1)
        for x: Float in [190, 270] {
            let item = try #require(rt.largeContentAt(x, 28))
            #expect(!rt.activateLargeContentItem(item))
        }
        rt.update(at: 1) { s, tx in s.removed = true; tx.instant() }
        _ = rt.frame(at: 1)
        #expect(!rt.activateLargeContentItem(home))
        #expect(rt.state.taps == 1)
    }
}
