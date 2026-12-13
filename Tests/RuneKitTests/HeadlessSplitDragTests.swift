import Rune
import RuneKit
import Testing

@Suite("Point and proportional splitter state")
struct HeadlessSplitDragTests {
    private typealias State = Headless.SplitDragState
    private typealias Config = Headless.SplitDragConfig

    @Test func idleAndClickLifecycle() {
        var s = State()
        for event: Headless.SplitDragEvent in [
            .moved(position: 100), .release, .cancel, .reset(value: .nan),
            .reanchor(origin: 1, baseValue: 2, min: 3, max: 4)
        ] {
            #expect(s.step(event).isEmpty)
            #expect(s.isIdle)
        }
        #expect(s.step(.reset(value: 1)).effect == .reset(value: 1))
        #expect(s.isIdle)
        let down = Headless.SplitDragEvent.press(origin: 8, value: 30, min: 12, max: 40)
        s.step(down)
        #expect(s.isPressed && s.isActive)
        #expect(s.bounds?.0 == 12 && s.bounds?.1 == 40)
        #expect(s.step(.release).effect == .commit(value: 30, changed: false))
        s.step(down)
        #expect(s.step(.cancel).effect == .cancel(restore: 30, changed: false))
        #expect(s.initialValue == nil && s.baseValue == nil && s.currentValue == nil && s.bounds == nil)
        #expect(MemoryLayout<State>.size <= 32)
        #expect(MemoryLayout<Headless.SplitDragEffects>.size <= 16)
    }

    @Test func hysteresisAndDirection() {
        var s = State()
        let config = Config.points().threshold(4).direction(.fromReversed(true))
        s.step(.press(origin: 100, value: 50, min: 0, max: 100), config)
        #expect(s.step(.moved(position: 103.9), config).isEmpty)
        let moved = s.step(.moved(position: 104), config)
        #expect(moved.becameDragging && moved.live == 46)
        #expect(s.step(.moved(position: 101), config).live == 49)
        #expect(s.step(.moved(position: 101), config).isEmpty)
        #expect(s.step(.moved(position: 300), config).live == 0)
        #expect(s.step(.moved(position: 400), config).isEmpty)
        #expect(s.step(.release, config).effect == .commit(value: 0, changed: true))

        s.step(.press(origin: 10, value: 10, min: 0, max: 10))
        #expect(s.step(.moved(position: 10)).isEmpty)
        #expect(s.step(.moved(position: 11)) == .init(becameDragging: true))
        #expect(s.step(.cancel).effect == .cancel(restore: 10, changed: false))
        #expect(Headless.DragDirection.forward.apply(.infinity) == 0)
        #expect(Headless.DragDirection.reversed.apply(-1) == 1)
    }

    @Test func stalePressAndInvalidMovesDoNotStealTheDrag() {
        let config = Config.points().ignoreMultiClick()
        var s = State()
        let multi = Headless.SplitDragEvent.press(origin: 20, value: 40, min: 0, max: 10, clicks: 2)
        s.step(multi, config)
        #expect(s.isIdle)
        s.step(.press(origin: 50, value: 30, min: 0, max: .infinity, clicks: 0), config)
        let prior = s
        s.step(multi, config)
        for bad: Float in [.infinity, -.infinity, .nan] {
            s.step(.moved(position: bad))
            s.step(.moved(position: 51), config.scale(bad))
            s.step(.press(origin: bad, value: 20, min: 10, max: 30))
            s.step(.press(origin: 1, value: bad, min: 10, max: 30))
            s.step(.reanchor(origin: 1, baseValue: bad, min: 10, max: 30))
            s.step(.reset(value: bad))
            #expect(s.sameBits(prior))
        }
        #expect(s.step(.moved(position: 51), config.scale(0)).isEmpty)
        #expect(s.step(.moved(position: 51), config.scale(-1)).isEmpty)
        #expect(s.step(.moved(position: 51), config).live == 31)
        s.step(multi)
        #expect(s.initialValue == 40 && s.isPressed)
        #expect(s.step(.moved(position: 30)).live == 10)
        #expect(s.step(.cancel).effect == .cancel(restore: 40, changed: true))
        #expect(clampValue(8, min: 6, max: 3) == 6)
        #expect(clampValue(8, min: .nan, max: 3) == nil)
        #expect(clampValue(8, min: 2, max: -.infinity) == nil)
        #expect(clampValue(8, min: 3, max: .infinity) == 8)
        #expect(clampValue(.infinity, min: 3, max: .infinity) == nil)
        let cleaned = config.bucketStep(-1).threshold(.nan).epsilon(.infinity)
        #expect(cleaned.bucketStep == nil && cleaned.threshold == 0 && cleaned.epsilon == 0)
    }

    @Test func reanchoringPreservesTheOriginalValue() {
        let config = Config.points().threshold(4)
        var s = State()
        s.step(.press(origin: 0, value: 44, min: 44, max: 500), config)
        s.step(.reanchor(origin: 0, baseValue: 180, min: 180, max: 500), config)
        #expect(s.currentValue == 180)
        #expect(s.step(.moved(position: 2), config).isEmpty)
        var copy = s
        #expect(s.step(.release, config).effect == .commit(value: 180, changed: true))
        #expect(copy.step(.cancel).effect == .cancel(restore: 44, changed: true))
        s.step(.press(origin: 0, value: 200, min: 100, max: 500))
        #expect(s.step(.moved(position: 5)).live == 205)
        s.step(.reanchor(origin: 5, baseValue: 205, min: 280, max: 500))
        #expect(s.isDragging && s.initialValue == 200 && s.baseValue == 205 && s.currentValue == 280)
        copy = s
        #expect(s.step(.release).effect == .commit(value: 280, changed: true))
        let update = copy.step(.moved(position: 10))
        #expect(!update.becameDragging && update.live == 280)
        #expect(copy.step(.moved(position: 100)).live == 300)
        #expect(copy.step(.cancel).effect == .cancel(restore: 200, changed: true))
    }

    @Test func bucketsAndExactEdgesDefeatJitterSuppression() {
        let cfg = Config.points().bucketStep(4).epsilon(0.25)
        var s = State()
        s.step(.press(origin: 0, value: 240, min: 200, max: 246), cfg)
        #expect(s.step(.moved(position: -0.1), cfg) == .init(becameDragging: true))
        #expect(s.step(.moved(position: 2), cfg) == .init(effect: .updateLive(242)))
        #expect(s.step(.moved(position: 3.9), cfg) == .init(effect: .updateLive(243.9)))
        #expect(s.step(.moved(position: 4), cfg) == .init(effect: .updateLive(244), bucketOrBoundCrossed: true))
        #expect(s.step(.moved(position: 20), cfg) == .init(effect: .updateLive(246), bucketOrBoundCrossed: true))
        #expect(s.step(.moved(position: 40), cfg).isEmpty)
        let coarse = cfg.bucketStep(32)
        s.step(.press(origin: 0, value: 200.1, min: 200, max: 400), coarse)
        let min = s.step(.moved(position: -5), coarse)
        #expect(min.live == 200 && min.bucketOrBoundCrossed)
        #expect(s.step(.release, coarse).effect == .commit(value: 200, changed: true))
    }

    @Test func returningFromAPreviouslyCommittedBucket() {
        var s = State()
        let cfg = Config.points().bucketStep(32).epsilon(0.25)
        s.step(.press(origin: 0, value: 100, min: 0, max: 500), cfg)
        #expect(s.step(.moved(position: 30), cfg).bucketOrBoundCrossed)
        var exact = s
        #expect(s.step(.moved(position: 27), cfg).bucketOrBoundCrossed)
        let back = s.step(.moved(position: 0), cfg)
        #expect(back.live == 100 && !back.bucketOrBoundCrossed)
        var cancel = s
        #expect(s.step(.release).effect == .commit(value: 100, changed: true))
        #expect(cancel.step(.cancel, cfg).effect == .cancel(restore: 100, changed: true))
        #expect(exact.step(.moved(position: 0), cfg).bucketOrBoundCrossed)
        #expect(exact.step(.release, cfg).effect == .commit(value: 100, changed: false))
    }

    @Test func ratioBoundsAndUnclampedDrag() {
        let max = Float.greatestFiniteMagnitude
        let (a, b) = ratioBounds(available: 20, minFirst: max, minSecond: max)
        #expect(a == 0.5 && b == a)
        #expect(clampRatio(0.75, available: 20, minFirst: 10, minSecond: 30) == 0.25)
        #expect(clampRatio(.nan, available: .infinity, minFirst: 0, minSecond: .nan) == 0.5)
        #expect(clampRatio(-0.5, available: 500, minFirst: 200, minSecond: 100) == 0.4)
        var s = State()
        let cfg = Config.ratio(400)
        s.step(.press(origin: 10, value: 0.1, min: 0.25, max: 0.75), cfg)
        #expect(s.step(.moved(position: 30), cfg).live == 0.25)
        #expect(s.step(.moved(position: 70), cfg).isEmpty)
        #expect(s.step(.moved(position: 170), cfg).live == 0.5)
        #expect(s.step(.cancel, cfg).effect == .cancel(restore: 0.1, changed: true))
    }

    @Test func keyboardStepsRespectAxisAndModifiers() {
        let cfg = Headless.SplitKeyConfig.horizontal(.reversed, fine: 2, coarse: 12, min: 0, max: 50).home(20).end(.infinity)
        func step(_ key: Key, _ mods: Mods = .none, _ current: Float = 10) -> Headless.SplitKeyOutcome {
            stepKey(current, KeyEvent(key: key, mods: mods), cfg)
        }
        #expect(step(.arrowLeft) == .set(value: 12, changed: true))
        #expect(step(.arrowDown) == .unhandled)
        #expect(step(.arrowRight, Mods(shift: true)) == .set(value: 0, changed: true))
        #expect(step(.arrowRight, .none, 0) == .set(value: 0, changed: false))
        #expect(step(.arrowRight, .none, .nan) == .unhandled)
        #expect(step(.home, .none, .nan) == .set(value: 20, changed: true))
        #expect(step(.end, .none, .nan) == .set(value: 50, changed: true))
        #expect(step(.home, Mods(shift: true)) == .unhandled)
        for mods in [Mods(cmd: true), Mods(ctrl: true), Mods(alt: true), Mods(logo: true)] {
            #expect(step(.arrowRight, mods) == .unhandled)
            #expect(step(.home, mods) == .unhandled)
        }
        let shift = Headless.SplitKeyConfig.shiftOnly(.vertical, direction: .forward, coarse: 32, min: 100, max: .infinity).end(.infinity)
        #expect(stepKey(110, .init(key: .arrowUp, mods: .none), shift) == .unhandled)
        #expect(stepKey(110, .init(key: .arrowUp, mods: .init(shift: true)), shift) == .set(value: 100, changed: true))
        #expect(stepKey(110, .init(key: .end, mods: .none), shift) == .set(value: 110, changed: false))
        let tiny = Headless.SplitKeyConfig.vertical(.forward, fine: 0.1, coarse: 5, min: 100, max: 120).epsilon(0.25)
        #expect(stepKey(100.1, .init(key: .arrowUp, mods: .none), tiny) == .set(value: 100, changed: true))
    }

    @Test func signedZeroAndAnchorArePartOfIdentity() {
        var a = State(), b = State()
        a.step(.press(origin: -0.0, value: 5, min: 0, max: 10))
        b.step(.press(origin: 0.0, value: 5, min: 0, max: 10))
        #expect(a == b)
        #expect(!a.sameBits(b))
        #expect(a.sameBits(a))
        a.step(.moved(position: 1))
        b.step(.moved(position: 1))
        #expect(!a.sameBits(b))
        a = b
        b.step(.reanchor(origin: 0, baseValue: 5, min: 0, max: 10))
        #expect(a.currentValue == 6 && b.currentValue == 5)
        #expect(!a.sameBits(b))
    }
}
