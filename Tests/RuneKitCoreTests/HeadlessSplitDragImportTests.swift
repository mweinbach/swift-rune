import RuneHeadless
import Testing

@Suite("Headless split controls need no styled imports")
struct HeadlessSplitDragImportTests {
    @Test func pointerAndKeys() {
        var drag = SplitDragState()
        let cfg = SplitDragConfig.ratio(400)
        drag.step(.press(origin: 20, value: 0.25, min: 0, max: 1), cfg)
        let move = drag.step(.moved(position: 120), cfg)
        #expect(move.live == 0.5)
        let finish = drag.step(.cancel, cfg)
        #expect(finish.effect == .cancel(restore: 0.25, changed: true))
        let keys = SplitKeyConfig.horizontal(.forward, fine: 1, coarse: 10, min: 0, max: 40)
        #expect(stepKey(2, .init(key: .arrowRight, mods: .none), keys) == .set(value: 3, changed: true))
        #expect(clampRatio(0.1, available: 100, minFirst: 50, minSecond: 20) == 0.5)
    }

    @Test func missingDragReleaseRecoversAcrossMoves() {
        var g = Grip<Int>()
        g.press(1, at: .zero)
        #expect(g.pointer(.zero) == nil)
        #expect(g.pointer(.init(1, 0)) == nil)
        #expect(g.moved(to: .init(1, 0)) == 1)
        g.hold(2)
        #expect(g.pointer(.init(1, 0)) == nil)
        #expect(g.pointer(.init(2, 0)) == nil)
        #expect(g.pointer(.init(2, 0)) == nil)
        #expect(g.pointer(.init(3, 0)) == 2)
        #expect(!g.isHeld)
        g.hold(3)
        #expect(g.press(4) == 3)
        #expect(g.lose() == 4)
        #expect(g.lose() == nil)
    }
}
