import Testing
@testable import Rune
import RuneMotion

@Suite("Pointer velocity, drag memory and held press slop")
struct DragVelocityParityTests {
    private struct Model {
        var events: [Drag] = []
        var buttons: [PointerButton] = []
        var presses = 0
        var double = 0
        var menus = 0
    }

    private func box(slop: Float = 4) -> Runtime<Model> {
        let rt = Runtime(state: Model(), viewport: Vec2(280, 200), pixelScale: 1) { _, _ in
            el().size(280, 200).key("drag")
                .pointerButtons([.secondary])
                .clickSlop(slop)
                .onClick { $0.presses += 1 }
                .onDoubleClick { s, _ in s.double += 1 }
                .onSecondaryClick { s, _, _ in s.menus += 1 }
                .onDrag { (s: inout Model, d: inout Drag, tx: inout Tx) in
                    if d.phase == .down {
                        d.data = 7
                        d.dataXY = Vec2(2, 3)
                        d.dataRect = SIMD4(4, 5, 6, 7)
                    }
                    s.events.append(d)
                    s.buttons.append(tx.button)
                }
        }
        _ = rt.frame(at: 0)
        return rt
    }

    @Test func mouseVelocityDataAndPause() throws {
        let rt = box()
        rt.pointerDown(at: Vec2(20, 120), at: 0)
        for i in 1...6 {
            let p = Vec2(20 + Float(i) * 8, 120 - Float(i) * 4)
            rt.pointerMove(to: p, at: Double(i) * 0.008)
        }
        rt.pointerUp(at: Vec2(68, 96), at: 0.056)
        let down = try #require(rt.state.events.first)
        let up = try #require(rt.state.events.last)
        #expect(down.velocity == .zero && down.phase == .down)
        #expect(up.phase == .up && up.time == 0.056)
        #expect(abs(up.velocity.x - 1000) < 1 && abs(up.velocity.y + 500) < 1)
        #expect(up.data == 7 && up.dataXY == Vec2(2, 3) && up.dataRect == SIMD4(4, 5, 6, 7))
        #expect(rt.state.presses == 0)
        rt.pointerDown(at: Vec2(20, 120), at: 1)
        rt.pointerMove(to: Vec2(60, 120), at: 1.024)
        rt.pointerUp(at: Vec2(60, 120), at: 1.25)
        #expect(rt.state.events.last?.velocity == .zero)
        rt.pointerDown(at: Vec2(20, 120), at: 2)
        rt.pointerMove(to: Vec2(60, 120), at: 2.02)
        rt.cancelPointer(at: 2.04)
        #expect(rt.state.events.last?.velocity == .zero)
        #expect(rt.state.events.last?.isCancelled == true && rt.state.events.last?.data == 7)
    }

    @Test func touchEpochAndPause() throws {
        let rt = box()
        rt.touch(id: 1, phase: .started, at: Vec2(20,120), time: 10)
        rt.touch(id: 1, phase: .moved, at: Vec2(24,118), time: 10.008)
        rt.touch(id: 1, phase: .moved, at: Vec2(32,114), time: 10.024)
        rt.touch(id: 1, phase: .moved, at: Vec2(40,110), time: 10.040)
        rt.touch(id: 1, phase: .moved, at: Vec2(48,106), time: 10.056)
        rt.touch(id: 1, phase: .ended, at: Vec2(48,106), time: 10.072)
        let up = try #require(rt.state.events.last)
        #expect(up.time == 10.072 && up.pointerId == 1 && up.touch)
        #expect(abs(up.velocity.x - 500) < 1 && abs(up.velocity.y + 250) < 1)
        rt.touch(id: 2, phase: .started, at: Vec2(20,120), time: 20)
        rt.touch(id: 2, phase: .moved, at: Vec2(40,120), time: 20.016)
        rt.touch(id: 2, phase: .ended, at: Vec2(40,120), time: 20.2)
        #expect(rt.state.events.last?.velocity == .zero)
    }

    @Test func optedInSecondaryDragReportsVelocityAndOwnsMenuOnlyPastSlop() throws {
        let rt = box(slop: 12)
        let p = Vec2(40,20)
        rt.secondaryDown(at: p, at: 0)
        #expect(rt.secondaryClaim() == "app")
        rt.pointerMove(to: Vec2(48,24), at: 0.016)
        rt.secondaryUp(at: Vec2(48,24), at: 0.032)
        #expect(rt.state.menus == 1)
        rt.secondaryDown(at: p, at: 1)
        rt.pointerMove(to: Vec2(48,24), at: 1.016)
        rt.pointerMove(to: Vec2(56,28), at: 1.032)
        rt.secondaryUp(at: Vec2(56,28), at: 1.048)
        let up = try #require(rt.state.events.last)
        #expect(up.phase == .up && abs(up.velocity.x - 500) < 1 && abs(up.velocity.y - 250) < 1)
        #expect(rt.state.buttons.allSatisfy { $0 == .secondary })
        #expect(rt.state.menus == 1)
        #expect(rt.state.presses == 0)
    }

    @Test func releaseSuppressesWideDriftEvenAfterReturningInside() {
        let rt = box(slop: 12)
        for base in [0.0, 0.12] {
            rt.pointerDown(at: Vec2(40,20), at: base)
            rt.pointerMove(to: Vec2(48,20), at: base + 0.01)
            rt.pointerUp(at: Vec2(48,20), at: base + 0.02)
        }
        #expect(rt.state.presses == 2 && rt.state.double == 1)
        rt.pointerDown(at: Vec2(40,20), at: 1)
        rt.pointerMove(to: Vec2(53,20), at: 1.01)
        rt.pointerMove(to: Vec2(40,20), at: 1.02)
        rt.pointerUp(at: Vec2(40,20), at: 1.03)
        #expect(rt.state.presses == 2)
        for points in [-1, Float.nan, .infinity] {
            let item: El<Model> = el().clickSlop(points)
            #expect(item.handlers.clickSlop == 0)
        }
        #expect(!PressRun.withinDragSlop(.zero, Vec2(6,6), touch: true, clickSlop: 100))
        #expect(PressRun.withinDragSlop(.zero, Vec2(5,6), touch: true, clickSlop: 1))
    }

    @Test func multiTapDistanceAndInputDeviceAreIndependentOfDrift() {
        var run = PressRun()
        let first = run.press(path: "a", at: 0, point: .zero, interval: 0.35, touch: true)
        let next = run.press(path: "a", at: 0.2, point: Vec2(24, 32), interval: 0.35, touch: true)
        let mouse = run.press(path: "a", at: 0.24, point: Vec2(24, 32), interval: 0.35)
        let right = run.press(path: "a", at: 0.25, point: Vec2(24, 32), interval: 0.35, button: .secondary)
        #expect([first, next, mouse, right] == [1, 2, 1, 1])
        #expect(!PressRun.withinSlop(.zero, Vec2(25,32), touch: true))
        #expect(!PressRun.withinSlop(.zero, Vec2(5,0)))
    }

    @Test func edgeAndClaimedDragSeedVelocityBeforeThreshold() throws {
        let handler = DragHandler.new { (s: inout Model, drag: inout Drag, _: inout Tx) in
            if drag.phase == .down { drag.data = 42 }
            s.events.append(drag)
        }
        let rt = Runtime(state: Model(), viewport: Vec2(300, 150), pixelScale: 1) { _, _ in
            let button: El<Model> = el().key("button").size(300,150).onClick { $0.presses += 1 }
            return col().size(300,150).claimsDragAxis(true).onDragHandler(handler)
                .onEdgeDrag(.left, width: 20) { state, drag, tx in handler.call(&state, &drag, &tx) }
                .child(button)
        }
        _ = rt.frame(at: 0)
        rt.touch(id: 1, phase: .started, at: Vec2(5,50), time: 50)
        rt.touch(id: 1, phase: .moved, at: Vec2(8,50), time: 50.3)
        rt.touch(id: 1, phase: .moved, at: Vec2(40,50), time: 50.316)
        rt.touch(id: 1, phase: .ended, at: Vec2(40,50), time: 50.332)
        let edge = try #require(rt.state.events.last)
        #expect(edge.phase == .up && edge.edge == .left && edge.data == 42)
        #expect(abs(edge.velocity.x - 2000) < 5 && edge.velocity.y == 0)
        rt.pointerDown(at: Vec2(100,50), at: 1)
        rt.pointerMove(to: Vec2(110,50), at: 1.016)
        rt.pointerMove(to: Vec2(120,50), at: 1.032)
        rt.pointerUp(at: Vec2(120,50), at: 1.048)
        let last = try #require(rt.state.events.last)
        #expect(last.phase == .up && last.edge == nil && last.data == 42)
        #expect(abs(last.velocity.x - 625) < 1 && last.velocity.y == 0)
        #expect(rt.state.presses == 0)
    }

    @Test func stationaryTouchRepeatUsesFrameClockAndPreservesPressModifiers() throws {
        let rt = Runtime(state: Model(), viewport: Vec2(200, 200), pixelScale: 1) { _, _ in
            el().key("pad").size(200, 200).onDrag { (s: inout Model, d: inout Drag, tx: inout Tx) in
                if d.phase == .down { d.dataXY = Vec2(12, 34) }
                if d.phase == .move {
                    if tx.dragRepeat() { s.events.append(d) }
                    tx.dragRepeatAfter(0.032)
                }
            }
        }
        _ = rt.frame(at: 0)
        let shift = Mods(shift: true)
        _ = rt.physicalInput(.modifiers(shift), at: 0)
        rt.touch(id: 1, phase: .started, at: Vec2(20,100), time: 900)
        _ = rt.physicalInput(.modifiers(.none), at: 0.001)
        rt.touch(id: 1, phase: .moved, at: Vec2(36,100), time: 900.016)
        for n in 0...10 { _ = rt.frame(at: Double(n) * 0.016) }
        #expect(rt.state.events.count >= 2)
        let last = try #require(rt.state.events.last)
        #expect(last.velocity == .zero && last.time >= 900.1)
        #expect(last.pressMods() == shift && last.dataXY == Vec2(12, 34))
        rt.touch(id: 1, phase: .ended, at: Vec2(36,100), time: 900.2)
        let count = rt.state.events.count
        _ = rt.frame(at: 0.5)
        #expect(rt.state.events.count == count)
    }

    @Test func modifiersLatchPerButtonAndResetForNextCapture() throws {
        let rt = box()
        let all = Mods(shift: true, ctrl: true, alt: true, cmd: true, logo: true)
        _ = rt.physicalInput(.modifiers(all), at: 0)
        rt.pointerDown(at: Vec2(30, 20), at: 0.01)
        _ = rt.physicalInput(.modifiers(.none), at: 0.015)
        rt.pointerMove(to: Vec2(60, 20), at: 0.02)
        rt.cancelPointer(at: 0.03)
        #expect(rt.state.events.count == 3)
        #expect(rt.state.events.allSatisfy { $0.pressMods() == all })
        #expect(rt.state.events.last?.mods == Mods.none)
        rt.secondaryDown(at: Vec2(30, 20), mods: Mods(ctrl: true), at: 0.1)
        rt.pointerMove(to: Vec2(60, 20), mods: Mods(alt: true), at: 0.11)
        rt.secondaryUp(at: Vec2(60, 20), at: 0.12)
        #expect(rt.state.events.suffix(3).allSatisfy { $0.pressMods() == Mods(ctrl: true) })
        rt.pointerDown(at: Vec2(30, 20), at: 0.2)
        rt.pointerUp(at: Vec2(30, 20), at: 0.21)
        #expect(rt.state.events.suffix(2).allSatisfy { $0.pressMods() == .none })
    }

    @Test func freshViewReplacesTheHeldCallbackThenCancelsItOnlyOnce() throws {
        struct State {
            var version = 1
            var accepted = true
            var log: [(Int, Drag)] = []
        }
        let rt = Runtime(state: State(), viewport: Vec2(180,120), pixelScale: 1) { state, _ -> El<State> in
            let item: El<State> = el().key("box").size(180, 120)
            if !state.accepted { return item }
            let revision = state.version
            return item.onDrag { (s: inout State, drag: inout Drag, _: inout Tx) in
                if drag.phase == .down { drag.dataRect = SIMD4(20, 10, 12, -7) }
                s.log.append((revision, drag))
            }
        }
        _ = rt.frame(at: 0)
        rt.pointerDown(at: Vec2(20, 20), at: 0.01)
        rt.update(at: 0.015) { state, _ in state.version = 2 }
        _ = rt.frame(at: 0.02)
        rt.pointerMove(to: Vec2(28,20), at: 0.025)
        rt.update(at: 0.03) { state, _ in state.accepted = false }
        _ = rt.frame(at: 0.04)
        rt.pointerUp(at: Vec2(28,20), at: 0.05)
        _ = rt.frame(at: 0.06)
        #expect(rt.state.log.map { $0.0 } == [1, 2, 2])
        let terminal = try #require(rt.state.log.last?.1)
        #expect(terminal.cancelled() && terminal.phase == .up && !terminal.escaped())
        #expect(terminal.dataRect == SIMD4(20, 10, 12, -7))
    }

    @Test func diagonalCursorAndShadowsMirrorWithTheirOwnPolicies() throws {
        let rt = Runtime(state: true, viewport: Vec2(200, 120), pixelScale: 1) { rtl, _ in
            col().dir(rtl ? .rtl : .ltr).size(200, 120)
                .child(el().key("nw").size(200, 30).hit().cursor(.resizeNwse).mirrorInRtl()
                    .shadow(Shadow(x: 7)).maskLinear(0.75, [(0, 0), (1, 1)]))
                .child(el().size(200, 30).hit().cursor(.resizeNesw).mirrorInRtl())
                .child(el().size(200, 30).hit().cursor(.resizeNwse))
                .child(el().size(200, 30).hit().cursor(.grab).mirrorInRtl())
        }
        _ = rt.frame(at: 0)
        let item = try #require(rt.flatNodes.first { $0.key == "nw" })
        #expect(item.el.shadows.first?.x == -7 && item.el.mask?.angle == -0.75)
        for (i, expected) in [Cursor.resizeNesw, .resizeNwse, .resizeNwse, .grab].enumerated() {
            rt.pointerMove(to: Vec2(50, 15 + 30 * Float(i)), at: 0.01 * Double(i+1))
            #expect(rt.currentCursor() == expected)
        }
        rt.update(at: 0.1) { rtl, _ in rtl = false }
        _ = rt.frame(at: 0.11)
        rt.pointerMove(to: Vec2(50, 15), at: 0.12)
        #expect(rt.currentCursor() == .resizeNwse)
    }
}
