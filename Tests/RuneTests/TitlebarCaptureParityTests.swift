import Testing
@testable import Rune
import RuneMotion

@Suite("Window drag thresholds, touch pairing and native titlebar toggles")
struct TitlebarCaptureParityTests {
    private func bar(_ region: Bool = true) -> Runtime<Int> {
        let rt = Runtime(state: 0, viewport: Vec2(440,200), pixelScale: 1) { _, _ in
            var root: El<Int> = col().size(440,200)
            if region {
                root = root.child(row().key("bar").size(440,80).windowDrag())
            }
            return root.child(el().size(100,60).onPress { s, _ in s += 1 })
        }
        rt.doubleClickInterval = 0.3
        _ = rt.frame(at: 0)
        return rt
    }

    @Test func delayedWindowDragWaitsForOneAxisAndCancelsAtReleaseOrLeave() {
        let rt = bar()
        rt.setDeferTitlebarDrag(true)
        let p = Vec2(120, 36)
        rt.pointerDown(at: p, at: 0.01)
        #expect(rt.takeTitlebarAction() == nil)
        rt.pointerMove(to: Vec2(127.5,43.5), at: 0.02)
        #expect(rt.takeTitlebarAction() == nil)
        rt.pointerMove(to: Vec2(120,44), at: 0.03)
        #expect(rt.takeTitlebarAction() == .drag)
        rt.pointerMove(to: Vec2(140,44), at: 0.04)
        #expect(rt.takeTitlebarAction() == nil)
        rt.pointerUp(at: Vec2(140,44), at: 0.05)
        for i in 1...3 {
            let now = Double(i)
            rt.pointerDown(at: p, at: now)
            #expect(rt.takeTitlebarAction() == nil)
            if i == 1 { rt.pointerLeave(at: now+0.01) }
            if i == 2 { rt.pointerUp(at: p, at: now+0.01) }
            if i == 3 { rt.windowFocus(false, at: now+0.01) }
            rt.pointerMove(to: Vec2(60,45), at: now+0.02)
            #expect(rt.takeTitlebarAction() == nil)
            rt.pointerUp(at: p, at: now+0.03)
        }
        rt.windowFocus(true, at: 4)
        rt.pointerDown(at: p, at: 4.1)
        rt.pointerUp(at: p, at: 4.11)
        rt.pointerDown(at: p, at: 4.2)
        #expect(rt.takeTitlebarAction() == .doubleClick)
        rt.pointerMove(to: Vec2(80,36), at: 4.22)
        #expect(rt.takeTitlebarAction() == nil)
    }

    @Test(arguments: [true, false])
    func touchDoubleTapUsesFortyPointDistanceAcrossRegionAndNativeBand(_ region: Bool) {
        let rt = bar(region)
        if !region { rt.setNativeTitlebarBand(60) }
        func tap(_ id: UInt64, _ p: Vec2, _ t: Double) -> TitlebarAction? {
            rt.touch(id: id, phase: .started, at: p, time: t)
            let result = rt.takeTitlebarAction()
            rt.touch(id: id, phase: .ended, at: p, time: t + 0.02)
            return result
        }
        #expect(tap(1, Vec2(120,20), 0) == nil)
        #expect(tap(2, Vec2(144,52), 0.12) == .doubleClick)
        #expect(tap(3, Vec2(120,20), 1) == nil)
        #expect(tap(4, Vec2(165,20), 1.12) == nil)
        rt.pointerDown(at: Vec2(165,20), at: 1.2)
        #expect(rt.takeTitlebarAction() != .doubleClick)
        rt.pointerUp(at: Vec2(165,20), at: 1.22)
        rt.pointerDown(at: Vec2(170,20), at: 1.27)
        #expect(rt.takeTitlebarAction() != .doubleClick)
    }

    @Test func blockingMaximizeDropsOnlyPressesPredatingCompletion() {
        var state = TitlebarMachine()
        state.beginToggle()
        state.pressRegion(now: 0, x: 100, y: 40, interval: 0.5)
        #expect(state.action == nil && !state.pressResize())
        state.clear()
        state.endToggle(until: 1.4)
        state.endToggle(until: 1.3)
        state.pressRegion(now: 1.39, x: 100, y: 40, interval: 0.5)
        #expect(state.action == nil)
        state.pressRegion(now: 1.4, x: 100, y: 40, interval: 0.5)
        #expect(state.action == .drag)
        state.pressRegion(now: 1.5, x: 100, y: 40, interval: 0.5)
        #expect(state.action == .doubleClick)
    }

    @Test func windowMenuFiresOnlyOnTheSelectedEdge() {
        let rt = bar()
        let p = Vec2(128, 40)
        rt.setWindowMenuTrigger(.onPress)
        rt.secondaryDown(at: p, at: 0)
        #expect(rt.takeWindowMenu() == .pointer)
        rt.secondaryUp(at: p, at: 0.01)
        #expect(rt.takeWindowMenu() == nil)
        rt.setWindowMenuTrigger(.onRelease)
        rt.secondaryDown(at: p, at: 1)
        #expect(rt.takeWindowMenu() == nil)
        rt.secondaryUp(at: Vec2(180,48), at: 1.1)
        #expect(rt.takeWindowMenu() == .pointer)
        rt.secondaryDown(at: p, at: 2)
        rt.secondaryUp(at: Vec2(25,100), at: 2.1)
        #expect(rt.takeWindowMenu() == nil)
    }
}
