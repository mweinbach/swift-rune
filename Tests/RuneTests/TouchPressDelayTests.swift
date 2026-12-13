// crates/rune/src/runtime/input/touch/press_delay_tests.rs
import RuneMotion
import Testing
@testable import Rune

@MainActor
@Suite("Touch press feedback inside scrolling viewports")
struct TouchPressDelayTests {
    private struct Model {
        var taps: [Int] = []
        var holds = 0
        var drags: [DragPhase] = []
    }
    private let point = Vec2(100, 180)

    private func rig(horizontal: Bool = false, claim: Bool = false, hold: Bool = false) -> Runtime<Model> {
        let rt = Runtime(state: Model(), viewport: Vec2(200, 440)) { _, _ in
            var list: El<Model> = horizontal ? row().scrollX() : col().scrollY(stickBottom: false)
            for index in 0..<20 {
                var item: El<Model> = el().key("row\(index)").size(horizontal ? 40 : 200, horizontal ? 320 : 40)
                    .shrink(0).press(.white).pressScale(0.9).pressOffset(2, 3)
                    .onPress { state in state.taps.append(index) }
                if index == 0 {
                    item = item.onDrag { state, drag, _ in state.drags.append(drag.phase) }
                } else if hold {
                    item = item.longPressDelay(0.3).onLongPress { state, _, _ in state.holds += 1 }
                }
                list = list.child(item)
            }
            var root: El<Model> = col().size(200, 440)
                .child(list.key("list").size(200, 320))
                .child(col().size(200, 80).scrollY(stickBottom: false)
                    .child(el().key("short").size(200, 40).press(.white).pressScale(0.9)
                        .onPress { state in state.taps.append(100) }))
                .child(el().key("outside").size(200, 40).press(.white).pressScale(0.9)
                    .onPress { state in state.taps.append(99) })
            if claim {
                root = root.onDrag { state, drag, _ in state.drags.append(drag.phase) }.claimsDragAxis(true)
            }
            return root
        }
        _ = rt.frame(at: 0)
        _ = rt.frame(at: 0.25)
        return rt
    }

    private func tracks(_ rt: Runtime<Model>, _ key: String = "row4") throws -> SIMD4<Float> {
        let slot = try #require(rt.flatNodes.firstIndex { $0.key == key })
        let id = rt.flatNodes[slot].nodeId
        let tint = rt.liveStore.get(Runtime<Model>.pressTrackId(id), Runtime<Model>.pressProp) ?? 0
        let offset = rt.pressOffsetValue(for: id)
        return SIMD4(tint, rt.pressScaleValue(for: id), offset.x, offset.y)
    }

    @Test(arguments: [false, true])
    func swipeNeverFlashesAndSameFrameLiftCancelsPromotedFeedback(promote: Bool) throws {
        let rt = rig()
        rt.touch(phase: .started, at: point, time: 0.25)
        #expect(rt.pressedKey == "row4")
        #expect(rt.touchPressDelayDeadline == 0.37)
        _ = rt.frame(at: 0.36)
        #expect(try tracks(rt) == SIMD4(0, 1, 0, 0))
        let time: Double = promote ? 0.49 : 0.361
        if promote {
            _ = rt.frame(at: 0.37)
            _ = rt.frame(at: 0.48)
            let pressed = try tracks(rt)
            #expect(pressed.x > 0 && pressed.y < 1 && pressed.z > 0 && pressed.w > 0)
        }
        rt.touch(phase: .moved, at: Vec2(point.x, point.y - 35), time: time)
        rt.touch(phase: .ended, at: Vec2(point.x, point.y - 35), time: time + 0.001)
        _ = rt.frame(at: time + 0.01)
        #expect(rt.touchPressDelayDeadline == nil)
        #expect(try tracks(rt) == SIMD4(0, 1, 0, 0))
        #expect(rt.state.taps.isEmpty)
    }

    @Test func exactDeadlinePromotesAndLeavesLongPressArmed() throws {
        let rt = rig(hold: true)
        rt.touch(phase: .started, at: point, time: 0.25)
        #expect(rt.wakeDeadline() == 0.37)
        _ = rt.frame(at: 0.36)
        #expect(try tracks(rt) == SIMD4(0, 1, 0, 0))
        _ = rt.frame(at: 0.37)
        #expect(rt.touchPressDelayDeadline == nil)
        #expect(rt.wakeDeadline() == 0.55)
        #expect(rt.pressVisualActive)
        let shown = try tracks(rt)
        #expect(shown.x > 0 && shown.y < 1)
        _ = rt.frame(at: 0.55)
        #expect(rt.state.holds == 1)
        rt.touch(phase: .ended, at: point, time: 0.59)
        #expect(rt.state.taps.isEmpty)
    }

    @Test(arguments: [TouchPhase.ended, .cancelled])
    func promotedPressLiftsOrCancelsWithoutAnotherWake(_ phase: TouchPhase) throws {
        let rt = rig()
        rt.touch(phase: .started, at: point, time: 0.25)
        _ = rt.frame(at: 0.36)
        #expect(rt.wakeDeadline() == 0.37)
        _ = rt.frame(at: 0.37)
        _ = rt.frame(at: 0.47)
        let pressed = try tracks(rt)
        #expect(pressed.x > 0.9 && pressed.y < 1)
        rt.touch(phase: phase, at: point, time: 0.48)
        _ = rt.frame(at: 0.49)
        #expect(rt.wakeDeadline() == nil)
        #expect(rt.state.taps == (phase == .ended ? [4] : []))
        for tick in 1...60 { _ = rt.frame(at: 0.49 + Double(tick) / 60) }
        #expect(try tracks(rt) == SIMD4(0, 1, 0, 0))
    }

    @Test func tapFlashesOnLiftAndReleaseReturnsToRest() throws {
        let rt = rig()
        rt.touch(phase: .started, at: point, time: 0.25)
        _ = rt.frame(at: 0.27)
        #expect(try tracks(rt) == SIMD4(0, 1, 0, 0))
        rt.touch(phase: .ended, at: point, time: 0.29)
        #expect(rt.touchPressDelayDeadline == nil)
        _ = rt.frame(at: 0.30)
        #expect(rt.state.taps == [4])
        let flash = try tracks(rt)
        #expect(flash.x > 0 && flash.y < 1 && flash.z > 0 && flash.w > 0)
        for tick in 1...60 { _ = rt.frame(at: 0.30 + Double(tick) / 60) }
        #expect(try tracks(rt) == SIMD4(0, 1, 0, 0))
    }

    @Test func immediateForShortOutsideDragMouseAndPen() {
        for y: Float in [20, 340, 420] {
            let rt = rig()
            rt.touch(phase: .started, at: Vec2(100, y), time: 0.25)
            #expect(rt.touchPressDelayDeadline == nil)
            #expect(rt.pressVisualActive)
        }
        for kind: PointerKind in [.mouse, .pen] {
            let rt = rig()
            rt.pointerDownWith(at: point, kind: kind, pointerId: 9, at: 0.25)
            #expect(rt.touchPressDelayDeadline == nil)
            #expect(rt.pressVisualActive)
        }
    }

    @Test func horizontalScrollAndClaimHandoffCancelDelay() throws {
        for claim in [false, true] {
            let rt = rig(horizontal: !claim, claim: claim)
            rt.touch(phase: .started, at: point, time: 0.25)
            #expect(rt.touchPressDelayDeadline != nil)
            rt.touch(phase: .moved, at: Vec2(point.x - 45, point.y), time: 0.28)
            #expect(rt.touchPressDelayDeadline == nil)
            rt.touch(phase: .ended, at: Vec2(point.x - 45, point.y), time: 0.30)
            _ = rt.frame(at: 0.31)
            #expect(rt.state.taps.isEmpty)
            if claim { #expect(!rt.state.drags.isEmpty) }
            #expect(try tracks(rt, claim ? "row4" : "row2") == SIMD4(0, 1, 0, 0))
        }
    }

    @Test func secondFingerCancelsPendingVisual() throws {
        let rt = rig()
        rt.touch(id: 1, phase: .started, at: point, time: 0.25)
        rt.touch(id: 2, phase: .started, at: Vec2(point.x + 30, point.y + 0), time: 0.28)
        _ = rt.frame(at: 0.5)
        #expect(rt.touchPressDelayDeadline == nil)
        #expect(try tracks(rt) == SIMD4(0, 1, 0, 0))
    }

    @Test(arguments: [TouchHoldPolicy.directTimer, .confirmingTimer, .hostContextMenu])
    func onlyMappedWebTimesCompensateForShortQueueing(_ policy: TouchHoldPolicy) throws {
        let rt = rig()
        rt.setTouchHoldPolicy(policy)
        rt.touch(phase: .started, at: point, time: 0.21)
        let due = try #require(rt.wakeDeadline())
        #expect(abs(due - (policy == .directTimer ? 0.37 : 0.33)) < 1e-9)
        for invalid: Double in [.nan, .infinity, 0, 1] {
            #expect(TouchPressDelay.deadline(now: 0.25, eventTime: invalid, policy: policy) == 0.37)
        }
    }
}
