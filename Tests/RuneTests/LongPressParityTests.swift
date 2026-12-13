import Foundation
import Testing
@testable import Rune
import RuneMotion

@Suite("Long press, payload precedence and held drag")
struct LongPressParityTests {
    private struct Model {
        var taps = 0
        var menus = 0
        var presses: [PointerEvent] = []
        var points: [PointerEvent?] = []
        var drags: [Drag] = []
        var normal: [Drag] = []
        var visible = true
        var disabled = false
        var banner = false
        var backgroundHover: [Bool] = []
    }

    private let p = Vec2(60, 55)

    private func basic(delay: Double = 0, slop: Float = 4) -> Runtime<Model> {
        let rt = Runtime<Model>(state: Model(), viewport: Vec2(220, 200), pixelScale: 1) { state, _ in
            var root: El<Model> = el().size(220, 200)
            if state.visible {
                let item: El<Model> = el().key("pad").absolute(x: 20, y: 30).size(100, 80)
                    .onLongPress { s, ev, tx in s.presses.append(ev); s.points.append(tx.pressPoint()) }
                    .onClick { $0.taps += 1 }
                    .onSecondaryClick { s, _, _ in s.menus += 1 }
                    .longPressDelay(9).longPressDelay(delay).clickSlop(slop).disabled(state.disabled)
                root = root.child(item)
            }
            return root
        }
        rt.dispatchFocus(true, at: 0)
        _ = rt.frame(at: 0)
        return rt
    }

    @Test func stationaryMouseFiresOnceWithPressContextAndSuppressesClick() throws {
        let rt = basic()
        rt.pointerDown(at: p, at: 0)
        #expect(rt.nextWakeDeadline == 0.5)
        _ = rt.frame(at: 0.25)
        #expect(rt.state.presses.isEmpty)
        _ = rt.frame(at: 0.5)
        let press = try #require(rt.state.presses.first)
        #expect(press.x == 40 && press.y == 25 && press.w == 100 && press.h == 80)
        #expect(press.windowX == p.x && press.windowY == p.y)
        #expect(press.pressing && !press.touch)
        #expect(rt.state.points == [press])
        #expect(rt.nextWakeDeadline == nil)
        _ = rt.frame(at: 1)
        rt.pointerUp(at: p, at: 1.2)
        #expect(rt.state.presses.count == 1 && rt.state.taps == 0 && rt.state.menus == 0)
        rt.pointerDown(at: p, at: 1.3)
        rt.pointerUp(at: p, at: 1.32)
        rt.secondaryDown(at: p, at: 1.4)
        rt.secondaryUp(at: p, at: 1.42)
        #expect(rt.state.taps == 1 && rt.state.menus == 1)
    }

    @Test(arguments: ["early", "slop", "leave", "blur", "secondary", "unmount", "disabled", "cancel"])
    func cancelledHoldsNeverFire(_ reason: String) {
        let rt = basic()
        rt.pointerDown(at: p, at: 0)
        switch reason {
        case "early": rt.pointerUp(at: p, at: 0.1)
        case "slop": rt.pointerMove(to: Vec2(65, 55), at: 0.1)
        case "leave": rt.pointerLeave(at: 0.1)
        case "blur": rt.dispatchFocus(false, at: 0.1)
        case "secondary": rt.secondaryDown(at: p, at: 0.1)
        case "unmount": rt.update { $0.visible = false; _ = $1 }
        case "disabled": rt.update { $0.disabled = true; _ = $1 }
        default: rt.cancelPointer(at: 0.1)
        }
        _ = rt.frame(at: 0.12)
        #expect(rt.holdDeadline == nil)
        _ = rt.frame(at: 1)
        #expect(rt.state.presses.isEmpty)
    }

    @Test func delayFallbackPenMetricsAndMovementWithinClickSlop() throws {
        let rt = basic(delay: .nan, slop: 9)
        rt.setTouchLongPress(0.375)
        #expect(rt.touchLongPress() == 0.375)
        rt.pointerDownWith(at: p, kind: .pen, pointerId: 77, metrics: .init(pressure: 0.4), at: 0)
        rt.pointerMoveWith(to: Vec2(68, 55), kind: .pen, pointerId: 77, metrics: .init(pressure: 0.9), at: 0.02)
        _ = rt.frame(at: 0.375)
        let event = try #require(rt.state.presses.first)
        #expect(event.pointerKind == .pen && event.pointerId == 77 && event.metrics?.pressure == 0.9)
        #expect(event.windowX == 68)
        for invalid in [Double.infinity, .nan, 0, -1] {
            rt.setTouchLongPress(invalid)
            #expect(rt.touchLongPress() == 0.5)
        }
        rt.pointerUp(at: Vec2(68, 55), at: 0.5)
        let other = basic(delay: 0.25)
        other.setTouchLongPress(2)
        other.touchWithMetrics(id: 5, phase: .started, at: p, time: 12, metrics: .init(pressure: 0.5))
        #expect(other.nextWakeDeadline == 0.25)
        _ = other.frame(at: 0.25)
        let contact = try #require(other.state.presses.first)
        #expect(contact.touch && contact.pointerId == 5 && contact.metrics?.pressure == 0.5)
        other.touch(id: 5, phase: .ended, at: p, time: 12.3)
        #expect(other.state.taps == 0 && other.state.menus == 0)
    }

    @Test func innerPayloadWinsAndDeclineFallsBackToParent() {
        let rt = Runtime<Model>(state: Model(), viewport: Vec2(300, 140), pixelScale: 1) { _, _ in
            let parent: El<Model> = el().size(100, 100).longPressDelay(0.25)
                .onLongPress { s, ev, _ in s.presses.append(ev) }
            let some: El<Model> = el().size(100, 100).dragPayload(42)
            let none: El<Model> = el().size(100, 100).onDragPayload { _ in nil }
            return row().wFull().hFull().child(parent.child(some)).child(parent.child(none))
                .child(parent.dragPayload(7))
        }
        _ = rt.frame(at: 0)
        rt.touch(id: 1, phase: .started, at: Vec2(30, 30), time: 10)
        #expect(rt.holdDeadline == 0.5)
        _ = rt.frame(at: 0.5)
        #expect(rt.isAppDragging())
        #expect(rt.state.presses.isEmpty)
        rt.touch(id: 1, phase: .ended, at: Vec2(30, 30), time: 10.55)
        _ = rt.frame(at: 0.625)
        rt.touch(id: 2, phase: .started, at: Vec2(130, 30), time: 11)
        _ = rt.frame(at: 1.125)
        #expect(!rt.isAppDragging())
        #expect(rt.state.presses.count == 1)
        rt.touch(id: 2, phase: .ended, at: Vec2(130, 30), time: 11.6)
        rt.touch(id: 3, phase: .started, at: Vec2(230, 30), time: 12)
        _ = rt.frame(at: 1.375)
        #expect(!rt.isAppDragging())
        #expect(rt.state.presses.count == 2)
    }

    private func draggable() -> Runtime<Model> {
        let rt = Runtime<Model>(state: Model(), viewport: Vec2(220, 260), pixelScale: 1) { s, _ in
            var root: El<Model> = col().size(220, 260).itemsStart()
            if s.banner { root = root.child(el().h(40)) }
            if s.visible {
                let card: El<Model> = el().key("card").size(100, 80).cursor(.grabbing)
                    .longPressDelay(.milliseconds(250))
                    .onLongPress { s, ev, tx in s.presses.append(ev); tx.liveOnly() }
                    .onLongPressDrag { s, drag, tx in
                        if drag.phase == .down {
                            drag.data = 7
                            drag.dataXY = Vec2(8, 9)
                            drag.dataRect = SIMD4(10, 11, 12, 13)
                        }
                        s.drags.append(drag)
                        tx.liveOnly()
                    }
                root = root.child(col().child(card))
            }
            return root.child(el().key("bg").absolute(x: 120, y: 0).size(100, 260)
                .hover(.white).cursor(.pointer).onHoverChange { value, inside, tx in
                    value.backgroundHover.append(inside)
                    tx.liveOnly()
                })
        }
        rt.checkLiveOnly(false)
        _ = rt.frame(at: 0)
        return rt
    }

    @Test func heldDragRetainsMutableDataAndCaptureUntilRelease() throws {
        let rt = draggable()
        let before = rt.commitCount
        rt.pointerDown(at: p, at: 0)
        _ = rt.frame(at: 0.25)
        #expect(rt.pointerCaptured && rt.currentCursor() == .grabbing)
        let background = try #require(rt.flatNodes.first { $0.key == "bg" }).nodeId
        rt.pointerMove(to: Vec2(140, 62), at: 0.3)
        _ = rt.frame(at: 0.3)
        #expect(rt.currentCursor() == .grabbing)
        #expect(rt.state.backgroundHover.isEmpty)
        #expect(rt.hoverTarget(background) == 0)
        rt.pointerUp(at: Vec2(140, 62), at: 0.31)
        _ = rt.frame(at: 0.31)
        #expect(!rt.pointerCaptured && rt.currentCursor() == .pointer)
        #expect(rt.state.backgroundHover == [true])
        #expect(rt.hoverTarget(background) == 1)
        #expect(rt.state.drags.map(\.phase) == [.down, .move, .up])
        #expect(rt.state.drags.allSatisfy { $0.data == 7 && $0.dataXY == Vec2(8,9) && $0.dataRect.x == 10 })
        let up = try #require(rt.state.drags.last)
        #expect(up.delta == Vec2(80, 7))
        #expect(!up.cancelled() && !up.escaped())
        #expect(rt.commitCount == before)
    }

    @Test(arguments: ["escape", "blur", "removed", "cancel"])
    func cancellationSendsOneTerminalSample(_ cause: String) throws {
        let rt = draggable()
        rt.dispatchFocus(true, at: 0)
        rt.pointerDown(at: p, at: 0)
        _ = rt.frame(at: 0.25)
        switch cause {
        case "escape": _ = rt.keyDown(KeyEvent(key: .escape), at: 0.26)
        case "blur": rt.dispatchFocus(false, at: 0.26)
        case "removed": rt.update { state, _ in state.visible = false }
        default: rt.cancelPointer(at: 0.26)
        }
        _ = rt.frame(at: 0.28)
        rt.pointerUp(at: p, at: 0.29)
        #expect(rt.state.drags.map(\.phase) == [.down, .up])
        let up = try #require(rt.state.drags.last)
        #expect(up.data == 7 && up.cancelled() && up.escaped() == (cause == "escape"))
        #expect(up.velocity == .zero && !rt.pointerCaptured)
    }

    @Test func activeKeyRebindsAfterUnkeyedSiblingInsertion() throws {
        let rt = draggable()
        rt.pointerDown(at: p, at: 0)
        _ = rt.frame(at: 0.25)
        let before = try #require(rt.longPress.active?.path)
        rt.update { state, tx in state.banner = true; tx.instant() }
        _ = rt.frame(at: 0.26)
        let after = try #require(rt.longPress.active?.path)
        #expect(before != after)
        #expect(rt.pointerCaptured && rt.hoverCapturedPath == after)
        rt.pointerMove(to: Vec2(150, 70), at: 0.27)
        #expect(rt.currentCursor() == .grabbing)
        rt.pointerUp(at: Vec2(150, 70), at: 0.28)
        #expect(rt.state.drags.map(\.phase) == [.down, .move, .up])
        #expect(rt.state.drags.last?.local == Vec2(150, 30))
    }

    @Test func ordinaryTouchDragIsCancelledWhenHoldWins() {
        let rt = Runtime<Model>(state: Model(), viewport: Vec2(200, 150), pixelScale: 1) { _, _ in
            el().wFull().hFull().onDrag { state, event, _ in state.normal.append(event) }
                .longPressDelay(0.25).onLongPress { state, event, _ in state.presses.append(event) }
        }
        _ = rt.frame(at: 0)
        rt.touch(phase: .started, at: p, time: 0)
        _ = rt.frame(at: 0.25)
        rt.touch(phase: .ended, at: p, time: 0.26)
        #expect(rt.state.normal.map(\.phase) == [.down, .up])
        #expect(rt.state.normal.last?.isCancelled == true)
        #expect(rt.state.presses.count == 1)
    }
}
