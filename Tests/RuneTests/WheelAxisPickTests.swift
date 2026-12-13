import Testing
@testable import Rune

@MainActor
@Suite("Wheel intent, direction and phased latching")
struct WheelAxisPickTests {
    private func fixture(synth: Bool = false, width: Float = 900, rtl: Bool = false,
                         optIn: Bool = false) -> Runtime<Void> {
        let rt = Runtime(state: (), viewport: Vec2(300, 300)) { _, _ in
            let strip: El<Void> = col().key("strip").size(300, 100).dir(rtl ? .rtl : .ltr).scrollX()
                .scrollXWheel(optIn)
                .child(el().size(width, 100).shrink(0))
            return col().key("page").size(300, 300).scrollY()
                .child(col().size(300, 1000).shrink(0).child(strip))
        }
        _ = rt.frame(at: 0)
        rt.setTrackpadMomentum(synth)
        return rt
    }

    private func horizontal(_ rt: Runtime<Void>) -> Bool {
        if case .horizontal = rt.inputMachines.wheelLock.owner { return true }
        return false
    }

    @Test func firstDiagonalNeedsHorizontalIntentAndRoom() throws {
        let cases: [(Float, Float, Float, Float, Bool, Bool)] = [
            (900, 0, 0.4, 0.2, false, false), (900, 0, -0.4, 0.2, false, false),
            (900, 0, 4, 2, false, false), (900, 600, -4, 2, false, false),
            (900, 0.25, 4, 2, false, false), (900, 599.75, -4, 2, false, false),
            (100, 0, -4, 2, false, false), (900, 0, -4, 2, false, true),
            (900, 600, 4, 2, false, true), (900, 100, 4, 2, false, true),
            (900, 100, -4, 2, false, true), (900, 0, -0.25, 0, false, true),
            (900, 0, -4, 2, true, false), (900, 0, 4, 2, true, true),
        ]
        for synth in [false, true] {
            for (width, offset, dx, dy, rtl, across) in cases {
                let rt = fixture(synth: synth, width: width, rtl: rtl)
                let path = try #require(rt.element(byKey: "strip")?.path)
                rt.scrollOffsets[path] = Vec2(offset, 0)
                rt.wheelEvent(WheelEvent(dx: dx, dy: dy, phase: .began).at(50, 50), now: 0.01)
                #expect(horizontal(rt) == across, "dx=\(dx) dy=\(dy) offset=\(offset) rtl=\(rtl) synth=\(synth)")
                rt.wheelEvent(WheelEvent(dy: 20).at(50, 50), now: 0.02)
                #expect(horizontal(rt) == across, "dx=\(dx) dy=\(dy) offset=\(offset) rtl=\(rtl) synth=\(synth)")
            }
        }
    }

    @Test func diagonalSlopPreservesFractions() {
        for synth in [false, true] {
            for across in [false, true] {
                let rt = fixture(synth: synth)
                let delta = WheelEvent(dx: across ? -0.4 : -0.1, dy: across ? -0.1 : -0.4).at(50, 50)
                rt.wheelEvent(delta.phase(.began), now: 0.01)
                rt.wheelEvent(delta, now: 0.02)
                #expect(rt.inputMachines.wheelLock.owner == .unpicked)
                #expect(rt.scrollOffset(forKey: "strip").x == 0)
                #expect(rt.scrollOffset(forKey: "page").y == 0)
                rt.wheelEvent(delta, now: 0.03)
                #expect(horizontal(rt) == across)
                let x = rt.scrollOffset(forKey: "strip").x
                let y = rt.scrollOffset(forKey: "page").y
                #expect(abs((across ? x : y) - 1.2) < 0.001)
                #expect((across ? y : x) == 0)
                rt.wheelEvent(WheelEvent(dx: -20, dy: -20).at(50, 50), now: 0.04)
                #expect(horizontal(rt) == across)
            }
        }
    }

    @Test func edgePushCanReverseWithoutLift() {
        for synth in [false, true] {
            for rtl in [false, true] {
                let rt = fixture(synth: synth, rtl: rtl)
                let out: Float = rtl ? -0.8 : 0.8
                let delta = WheelEvent(dx: out, dy: 0.2).at(50, 50)
                rt.wheelEvent(delta.phase(.began), now: 0.01)
                rt.wheelEvent(delta, now: 0.02)
                #expect(rt.inputMachines.wheelLock.owner == .unpicked)
                let reverse = WheelEvent(dx: -out, dy: 0.2).at(50, 50)
                rt.wheelEvent(reverse, now: 0.03)
                rt.wheelEvent(reverse, now: 0.04)
                #expect(horizontal(rt))
                #expect(abs(rt.scrollOffset(forKey: "strip").x - 1.6) < 0.001)
            }
        }
    }

    @Test func nestedHorizontalChainsBeforeRubberBand() throws {
        let rt = Runtime(state: (), viewport: Vec2(300, 100)) { _, _ in
            row().key("outer").size(300, 100).scrollX().child(
                row().key("inner").size(900, 100).shrink(0).scrollX().child(
                    el().size(1200, 100).shrink(0)))
        }
        _ = rt.frame(at: 0)
        rt.setTrackpadMomentum(true)
        let outer = try #require(rt.element(byKey: "outer")?.path)
        let inner = try #require(rt.element(byKey: "inner")?.path)
        rt.scrollOffsets[outer] = Vec2(100, 0)
        _ = rt.frame(at: 0.1)
        rt.wheelEvent(WheelEvent(dx: 40, phase: .began).at(50, 50), now: 0.2)
        #expect(rt.inputMachines.wheelLock.owner == .horizontal(outer))
        #expect(rt.scrollOffset(forKey: "inner").x == 0)
        #expect(abs(rt.scrollOffset(forKey: "outer").x - 60) < 0.01)
        rt.wheelEvent(WheelEvent(phase: .ended).at(50, 50), now: 0.21)
        let outerMax = try #require(rt.scrollMaxExtents[outer]?.x)
        let innerMax = try #require(rt.scrollMaxExtents[inner]?.x)
        rt.scrollOffsets[outer] = Vec2(outerMax, 0)
        rt.scrollOffsets[inner] = Vec2(innerMax, 0)
        _ = rt.frame(at: 0.4)
        rt.wheelEvent(WheelEvent(dx: -50, phase: .began).at(50, 50), now: 0.5)
        #expect(rt.inputMachines.wheelLock.owner == .horizontal(inner))
        #expect(rt.scrollOffset(forKey: "inner").x > innerMax)
    }

    @Test func queuedOpeningAndPrecisionBelongToTheirOwnRuns() {
        var lock = WheelLock()
        let first = lock.gesture
        let held = lock.opening(first, dx: -0.8, dy: 0.2)
        #expect(held == nil)
        lock.restart(pending: first)
        let second = lock.gesture
        let next = lock.opening(second, dx: 0.1, dy: -0.4)
        #expect(next == nil)
        lock.syncGesture(first)
        let firstMoved = lock.opening(first, dx: -0.8, dy: 0.2)
        let secondMoved = lock.opening(second, dx: 0.2, dy: -0.8)
        #expect(firstMoved == SIMD2(-1.6, 0.4))
        #expect(secondMoved == SIMD2(0.3, -1.2))
        lock.lost(pending: nil)
        #expect(lock.owner == .unpicked)
        #expect(lock.ownerOf(first) == nil)
        let notches = [lock.notched(at: 0, whole: true), lock.notched(at: 0.1, whole: false),
                       lock.notched(at: 0.2, whole: true), lock.notched(at: 0.8, whole: true)]
        #expect(notches == [true, false, false, true])
    }

    @Test func cancellationNeverBridgesIntoMomentum() {
        for synth in [false, true] {
            let rt = fixture(synth: synth)
            rt.wheelEvent(WheelEvent(dy: -30, phase: .began).at(50, 50), now: 0.01)
            rt.wheelEvent(WheelEvent(dy: -30).at(50, 50), now: 0.02)
            let before = rt.scrollOffset(forKey: "page").y
            #expect(before == 60)
            rt.wheelEvent(WheelEvent(phase: .ended).cancelled(true).at(50, 50), now: 0.03)
            #expect(rt.slice2State.trackpad == .idle)
            _ = rt.frame(at: 0.04)
            #expect(rt.scrollOffset(forKey: "page").y == before)
            // The first pan moved the strip up by 60 pt, leaving 40 pt visible.
            rt.wheelEvent(WheelEvent(dx: -10, phase: .began).at(50, 20), now: 0.05)
            #expect(!rt.inputMachines.wheelLock.momentum)
            #expect(horizontal(rt))
            #expect(rt.scrollOffset(forKey: "strip").x == 10)
        }
    }

    @Test func verticalRunSurvivesBriefAxisTimeoutAndSmallPointerDrift() {
        let rt = fixture(optIn: true)
        rt.wheelXY(50, 200, 0, -50, now: 0.01)
        #expect(rt.scrollOffset(forKey: "page").y == 50)
        // The same wheel run survives small pointer drift, even after the
        // ordinary 100 ms axis timeout.
        let held = rt.inputMachines.wheelLock.verticalTarget(at: 0.2, x: 53, y: 201, dy: -10)
        #expect(held == rt.element(byKey: "page")?.path)
        #expect(rt.inputMachines.wheelLock.verticalTarget(at: 0.2, x: 51, y: 211, dy: -10) == nil)
        #expect(rt.inputMachines.wheelLock.verticalTarget(at: 0.55, x: 50, y: 200, dy: -10) == nil)
    }

    @Test func plainVerticalMouseWheelIsAnExplicitStripOptIn() {
        for rtl in [false, true] {
            let rt = fixture(rtl: rtl, optIn: true)
            rt.wheelXY(50, 50, 0, -60, now: 0.1)
            #expect(rt.scrollOffset(forKey: "strip").x == 60)
            #expect(rt.scrollOffset(forKey: "page").y == 0)
            rt.wheelXY(50, 50, 0, 20, now: 0.2)
            #expect(rt.scrollOffset(forKey: "strip").x == 40)
            rt.wheelEvent(WheelEvent(dy: -10).at(50, 50), now: 0.5)
            #expect(rt.scrollOffset(forKey: "strip").x == 40)
            #expect(rt.scrollOffset(forKey: "page").y == 10)
        }
        for (width, optIn) in [(Float(300), true), (900, false)] {
            let rt = fixture(width: width, optIn: optIn)
            rt.wheelXY(50, 50, 0, -60, now: 0.1)
            #expect(rt.scrollOffset(forKey: "page").y == 60)
            #expect(rt.scrollOffset(forKey: "strip").x == 0)
        }
    }

    @Test func modifiersRestartAnUnphasedGestureImmediately() {
        let rt = Runtime(state: [Bool](), viewport: Vec2(300, 200)) { _, _ in
            col().sizeFull().onWheel { state, event, _ in
                let take = event.mods.ctrl && event.mods.shift
                state.append(take)
                return take
            }.child(col().key("page").sizeFull().scrollY().child(el().h(4000).wFull().shrink(0)))
        }
        _ = rt.frame(at: 0)
        let wheel = WheelEvent(dy: -40, precise: false).at(150, 100)
        rt.wheelEvent(wheel, now: 0.01)
        _ = rt.frame(at: 0.02)
        #expect(rt.state == [false])
        #expect(rt.scrollOffset(forKey: "page").y == 40)
        rt.wheelEvent(wheel.mods(Mods(shift: true, ctrl: true, cmd: true)), now: 0.03)
        _ = rt.frame(at: 0.04)
        #expect(rt.state == [false, true])
        #expect(rt.scrollOffset(forKey: "page").y == 40)
        rt.wheelEvent(wheel, now: 0.05)
        _ = rt.frame(at: 0.06)
        #expect(rt.scrollOffset(forKey: "page").y == 80)
    }

    @Test func phasedScrollAndMomentumLatchAcrossColumns() {
        func column(_ key: String) -> El<Void> {
            col().key(key).size(400, 300).shrink(0).scrollY().child(el().h(4000).wFull().shrink(0))
        }
        let rt = Runtime(state: (), viewport: Vec2(800, 300)) { _, _ in
            row().key("strip").size(800, 300).scrollX().child(row().size(1200, 300).shrink(0)
                .child(column("first")).child(column("second")).child(column("third")))
        }
        _ = rt.frame(at: 0)
        var now = 0.0
        for (x, phase) in zip([Float(300), 390, 450, 500], [GesturePhase.began, .changed, .changed, .ended]) {
            now += 0.016
            rt.wheelEvent(WheelEvent(dy: -40, phase: phase).at(x, 150), now: now)
            _ = rt.frame(at: now + 0.001)
        }
        #expect(rt.scrollOffset(forKey: "first").y == 160)
        #expect(rt.scrollOffset(forKey: "second").y == 0)
        rt.wheelEvent(WheelEvent(dy: -20, phase: .began).at(550, 150), now: now + 0.02)
        rt.wheelEvent(WheelEvent(phase: .ended).at(550, 150), now: now + 0.03)
        #expect(rt.scrollOffset(forKey: "first").y == 180)
        #expect(rt.scrollOffset(forKey: "second").y == 0)
        rt.wheelEvent(WheelEvent(dy: -120, precise: false, mods: Mods(shift: true)).at(600, 150), now: now + 0.04)
        #expect(rt.scrollOffset(forKey: "strip").x == 120)
    }
}
