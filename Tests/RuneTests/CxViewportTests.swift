import Testing
@testable import Rune

/// Mirrors runtime/cx/viewport_tests.rs and exercises Swift's memo replay and staged builds.
@Suite(.serialized)
struct CxViewportTests {
    private final class Seen: @unchecked Sendable {
        var views = 0
        var size: (Float, Float) = (0, 0)
        var visible = SIMD4<Float>.zero
        var ideal: (Float, Float) = (0, 0)
        var inset: Float = 0
        var resizes = false
        var builds = [0, 0, 0, 0]

        func read<T>(_ cx: Cx<T>) {
            views += 1
            size = cx.windowSize()
            visible = cx.visibleViewport()
            ideal = cx.unoccludedViewportSize()
            inset = cx.keyboardInset()
            resizes = cx.keyboardResizesViewport()
        }

        func runtime(_ width: Float, _ height: Float, zoom: Float = 1) -> Runtime<Int> {
            Runtime(state: 0, viewport: Vec2(width, height), pixelScale: 1) { _, cx in
                cx.zoom(zoom)
                self.read(cx)
                return el().w(10).h(10)
            }
        }
    }

    @Test func desktopAndOverlayKeyboard() {
        let seen = Seen()
        let rt = seen.runtime(1280, 720)
        _ = rt.frame(at: 0)
        #expect(seen.size == (1280, 720))
        #expect(seen.visible == [0, 0, 1280, 720])
        #expect(seen.ideal == seen.size)
        #expect(!seen.resizes && seen.inset == 0)
        rt.setViewport(Vec2(390, 844), pixelScale: 2)
        for (index, inset) in [Float(312), 356, 0].enumerated() {
            rt.setKeyboardInset(inset)
            _ = rt.frame(at: Double(index + 1) / 60)
            #expect(seen.size == (390, 844))
            #expect(seen.ideal == seen.size)
            #expect(seen.visible == [0, 0, 390, 844 - inset])
            #expect(!seen.resizes && seen.inset == inset)
        }
    }

    @Test func zoomAppliesOnceAndExplicitRectWinsOverPanAndInset() {
        let seen = Seen()
        let rt = seen.runtime(600, 800, zoom: 2)
        rt.setKeyboardInset(300)
        _ = rt.frame(at: 0)
        #expect(seen.visible == [0, 0, 300, 250])
        #expect(seen.ideal == (300, 400))
        rt.setVisualViewportY(120...500)
        _ = rt.frame(at: 0.02)
        #expect(seen.visible == [0, 60, 300, 190])
        rt.setVisibleViewport([20, 40, 500, 600])
        rt.setUnoccludedViewportSize(Vec2(600, 1000))
        rt.setKeyboardResizesViewport(true)
        _ = rt.frame(at: 0.04)
        #expect(seen.visible == [10, 20, 250, 300])
        #expect(seen.ideal == (300, 500))
        #expect(seen.resizes)
        rt.setVisibleViewport(nil)
        rt.setUnoccludedViewportSize(nil)
        rt.setKeyboardResizesViewport(false)
        rt.setVisualViewportY(nil)
        _ = rt.frame(at: 0.06)
        #expect(seen.visible == [0, 0, 300, 250])
        #expect(seen.ideal == (300, 400))
        #expect(!seen.resizes)
    }

    @Test func sanitizedInputsClampAndDeduplicate() {
        #expect(MemoryLayout<HostViewportState>.size <= 28)
        let seen = Seen()
        let rt = seen.runtime(390, 699)
        _ = rt.frame(at: 0)
        rt.setVisibleViewport([-4, 24, 999, 999])
        _ = rt.frame(at: 0.02)
        #expect(seen.views == 2)
        #expect(seen.visible == [0, 24, 390, 675])
        rt.setVisibleViewport([.nan, 24, 999, 999])
        _ = rt.frame(at: 0.04)
        #expect(seen.views == 2)
        rt.setVisibleViewport([.infinity, -.infinity, .nan, -4])
        rt.setUnoccludedViewportSize(Vec2(-1, .infinity))
        _ = rt.frame(at: 0.06)
        #expect(seen.visible == .zero)
        #expect(seen.ideal == (0, 0))
        rt.setVisibleViewport(nil)
        rt.setUnoccludedViewportSize(nil)
        _ = rt.frame(at: 0.08)
        #expect(seen.visible == [0, 0, 390, 699])
        #expect(seen.ideal == seen.size)
        rt.setVisualViewportY(-100...900)
        _ = rt.frame(at: 0.10)
        #expect(seen.visible == [0, 0, 390, 699])
    }

    @Test func unreadChangesStayOutOfTheBuild() {
        let seen = Seen()
        let rt = Runtime<Int>(state: 0, viewport: Vec2(390, 700), pixelScale: 1) { _, _ in
            seen.views += 1
            return el().w(5).h(5)
        }
        _ = rt.frame(at: 0)
        rt.setVisibleViewport([12, 18, 100, 100])
        rt.setUnoccludedViewportSize(Vec2(390, 900))
        rt.setKeyboardResizesViewport(true)
        _ = rt.frame(at: 0.02)
        #expect(seen.views == 1)
        #expect(!rt.windowSizeRead)
    }

    @Test func memoAndRegionReplayOnlyTheirOwnDependencies() {
        let seen = Seen()
        let rt = Runtime<Int>(state: 0, viewport: Vec2(390, 780), pixelScale: 1) { tick, cx in
            let vis: El<Int> = region("vis-region") {
                let v = cx.visibleViewport()
                if MemoScope.current?.isVerificationDryRun != true {
                    seen.builds[0] += 1
                    seen.visible = v
                }
                return col().child(el().key("v-\(v.w)").w(10).h(10))
            }
            let ideal: El<Int> = memo("unocc-memo", deps: 0) {
                let u = cx.unoccludedViewportSize()
                if MemoScope.current?.isVerificationDryRun != true {
                    seen.builds[1] += 1
                    seen.ideal = u
                }
                return col().child(el().key("u-\(u.1)").w(10).h(10))
            }
            let mode: El<Int> = region("mode-region") {
                let resizes = cx.keyboardResizesViewport()
                if MemoScope.current?.isVerificationDryRun != true {
                    seen.builds[2] += 1
                    seen.resizes = resizes
                }
                return col().child(el().key(resizes ? "resize" : "overlay").w(10).h(10))
            }
            let other: El<Int> = region("static-region") {
                if MemoScope.current?.isVerificationDryRun != true { seen.builds[3] += 1 }
                return col().child(el().key("static").w(10).h(10))
            }
            return col().key("root-\(tick)").child(vis).child(ideal).child(mode).child(other)
        }
        _ = rt.frame(at: 0)
        #expect(seen.builds == [1, 1, 1, 1])
        rt.update { state, _ in state += 1 }
        _ = rt.frame(at: 0.02)
        #expect(seen.builds == [1, 1, 1, 1])
        #expect(rt.windowSizeRead)
        rt.setUnoccludedViewportSize(Vec2(390, 780))
        rt.setKeyboardResizesViewport(true)
        rt.setViewport(Vec2(390, 460), pixelScale: 1)
        _ = rt.frame(at: 0.04)
        #expect(seen.visible == [0, 0, 390, 460])
        #expect(seen.ideal == (390, 780))
        #expect(seen.resizes)
        #expect(seen.builds == [2, 1, 2, 1])
        rt.setVisibleViewport([0, 24, 390, 400])
        _ = rt.frame(at: 0.06)
        #expect(seen.visible == [0, 24, 390, 400])
        #expect(seen.builds == [3, 1, 2, 1])
        rt.setVisibleViewport(nil)
        rt.setUnoccludedViewportSize(nil)
        rt.setKeyboardResizesViewport(false)
        rt.setViewport(Vec2(780, 390), pixelScale: 1)
        _ = rt.frame(at: 0.08)
        #expect(seen.ideal == (780, 390))
        #expect(!seen.resizes)
        #expect(seen.builds == [4, 2, 3, 1])
    }

    @Test func nestedStageReplacesWindowValuesAndPropagatesReads() {
        let seen = Seen()
        let rt = Runtime<Int>(state: 0, viewport: Vec2(390, 460), pixelScale: 1) { _, cx in
            var nested: Cx<Void> = cx.retype()
            nested.setWindowSize(Vec2(200, 150))
            seen.read(nested)
            cx.absorb(nested)
            return el().w(10).h(10)
        }
        rt.setVisibleViewport([10, 40, 360, 350])
        rt.setUnoccludedViewportSize(Vec2(390, 844))
        rt.setKeyboardResizesViewport(true)
        _ = rt.frame(at: 0)
        #expect(seen.visible == [0, 0, 200, 150])
        #expect(seen.ideal == (200, 150))
        #expect(!seen.resizes)
        rt.setKeyboardResizesViewport(false)
        _ = rt.frame(at: 0.02)
        #expect(seen.views == 2)
    }
}
