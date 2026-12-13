// crates/rune/src/runtime/tests/tier1_accessors.rs
import RuneMotion
import Testing
@testable import Rune

@Suite("Runtime environment and host request latches", .serialized)
struct TierOneAccessorsTests {
    @Test func environmentIsASnapshotAndRepeatedAppearanceIsClean() {
        let rt = Runtime(state: false, viewport: Vec2(200, 120), pixelScale: 2, systemDark: true) { _, cx in
            el().key(cx.env().systemDark ? "dark" : "light").size(20, 20)
        }
        let original = rt.env()
        #expect(original == Env(systemDark: true, scale: 2))
        _ = rt.frame(at: 0)
        #expect(!rt.needsCommit)
        #expect(rt.element(byKey: "dark") != nil)
        rt.setSystemDark(true)
        #expect(!rt.needsCommit)
        rt.setSystemDark(false)
        #expect(rt.needsCommit)
        #expect(!rt.env().systemDark)
        _ = rt.frame(at: 0)
        #expect(!rt.needsCommit)
        #expect(rt.element(byKey: "light") != nil)
        rt.state = original.systemDark
        #expect(rt.state)
        #expect(!rt.env().systemDark)
    }

    @Test func zoomAndResizeKeepViewAndWindowUnitsDistinct() {
        let rt = Runtime(state: Float(1), viewport: Vec2(320, 240), pixelScale: 1) { scale, cx in
            cx.zoom(scale)
            return el().sizeFull()
        }
        func check(_ width: Float, _ height: Float, _ scale: Float, zoom: Float) {
            #expect(rt.windowViewport() == Vec2(width, height))
            #expect(rt.viewport == Vec2(width / zoom, height / zoom))
            #expect(rt.windowScale() == scale)
            #expect(rt.env().scale == scale * zoom)
            #expect(rt.scene.pixelScale == rt.env().scale)
        }
        check(320, 240, 1, zoom: 1)
        _ = rt.frame(at: 0)
        rt.setViewport(Vec2(400, 200), pixelScale: 2)
        check(400, 200, 2, zoom: 1)
        #expect(rt.needsCommit)
        _ = rt.frame(at: 0)
        #expect(!rt.needsCommit)
        rt.setViewport(Vec2(400, 200), pixelScale: 2)
        #expect(!rt.needsCommit)
        rt.update { scale, _ in scale = 2 }
        _ = rt.frame(at: 0)
        check(400, 200, 2, zoom: 2)
        rt.setViewport(Vec2(600, 300), pixelScale: 1.5)
        check(600, 300, 1.5, zoom: 2)
        #expect(rt.needsCommit)
    }

    @Test func reducedMotionAppliesAtCommitAndReconcilesStaleStores() {
        let rt = Runtime(state: Bool?.none, viewport: Vec2(100, 100)) { override, cx in
            if let override { cx.reducedMotion(override) }
            return el().size(40, 40)
        }
        func check(_ effective: Bool) {
            #expect(rt.reducedMotion == effective)
            #expect(rt.scene.reducedMotion == effective)
            #expect(rt.scrollStore.reducedMotion == effective)
            #expect(rt.liveStore.reducedMotion == effective)
        }
        _ = rt.frame(at: 0)
        #expect(!rt.systemReducedMotion())
        check(false)
        rt.setSystemReducedMotion(true)
        #expect(rt.systemReducedMotion())
        #expect(rt.needsCommit)
        check(false)
        _ = rt.frame(at: 0)
        check(true)
        rt.setSystemReducedMotion(true)
        #expect(!rt.needsCommit)
        rt.update { override, _ in override = false }
        _ = rt.frame(at: 0)
        #expect(rt.systemReducedMotion())
        check(false)
        rt.update { override, _ in override = nil }
        _ = rt.frame(at: 0)
        check(true)
        rt.setSystemReducedMotion(false)
        _ = rt.frame(at: 0)
        check(false)
        rt.update { override, _ in override = true }
        _ = rt.frame(at: 0)
        check(true)
        rt.scene.reducedMotion = false
        rt.liveStore.reducedMotion = false
        rt.scrollStore.reducedMotion = false
        rt.markNeedsCommit()
        _ = rt.frame(at: 0)
        check(true)
        #expect(!rt.systemReducedMotion())
        rt.update { override, _ in override = nil }
        _ = rt.frame(at: 0)
        check(false)
        // Preserve Swift's explicit, immediate preference assignment.
        rt.reducedMotion = true
        check(true)
        #expect(rt.systemReducedMotion())
    }

    @Test func scaledClockNormalizesNonfiniteInputsAndPausesIndependently() {
        let rt = Runtime(state: Float?.none) { scale, cx in
            if let scale { cx.timeScale(scale) }
            return el().size(40, 40)
        }
        _ = rt.frame(at: 0)
        #expect(rt.timeScale == 1)
        let cases: [(Float, Float)] = [(0.5, 0.5), (-3, 0), (-.infinity, 0), (16, 8),
                                      (.infinity, 8), (.nan, 1), (0.25, 0.25), (0, 0)]
        for (value, expected) in cases {
            rt.update { scale, _ in scale = value }
            _ = rt.frame(at: 0)
            #expect(rt.timeScale == expected)
            #expect(rt.timeScale.isFinite)
        }
        let t = rt.t, clock = rt.clock()
        _ = rt.frame(at: 0.25)
        #expect(rt.t == t)
        #expect(abs(rt.clock() - clock - 0.25) < 1e-9)
    }

    @Test func transparencyAndOneShotRequests() {
        let rt = Runtime(state: UInt32(0)) { _, _ in el().size(40, 40) }
        #expect(!rt.transparent())
        #expect(rt.takeCopyRequest() == nil)
        #expect(rt.takeShellRequest() == nil)
        rt.setTransparent(true)
        rt.state = rt.transparent() ? 1 : 0
        #expect(rt.state == 1)
        rt.update { _, tx in
            tx.copy("copied-via-latch")
            tx.closeWindow()
        }
        #expect(rt.takeCopyRequest() == "copied-via-latch")
        #expect(rt.takeCopyRequest() == nil)
        #expect(rt.takeShellRequest() == .close)
        #expect(rt.takeShellRequest() == nil)
        #expect(!rt.closeWindowRequested)
        rt.update { _, tx in tx.relaunch() }
        rt.update { _, tx in tx.closeWindow() }
        #expect(rt.takeShellRequest() == .relaunch)
        #expect(rt.takeHeadlessShell() == nil)
        #expect(!rt.quitRequested && !rt.relaunchRequested)
    }
}
