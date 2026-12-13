import Testing
import RuneMotion
@testable import Rune

@Suite("Mouse drag transfer across a child drag axis")
struct OrthogonalDragClaimTests {
    private struct Model {
        var axis: Bool? = true
        var child: [Drag] = []
        var parent: [Drag] = []
        var order: [String] = []
        var childPressing: [Bool] = []
        var parentPressing: [Bool] = []
        var taps = 0
    }

    private func make(axis: Bool? = true, parent: Bool = false) -> Runtime<Model> {
        let rt = Runtime(state: Model(axis: axis), viewport: Vec2(200, 200), pixelScale: 1) { model, _ in
            var row: El<Model> = el().key("row").size(200, 80).focusable(true)
                .press(.white).onPress { $0.taps += 1 }
                .onPressingChange { s, p, _ in s.childPressing.append(p) }
                .onDragMut { s, d, _ in
                    if d.phase == .down { d.data = 42 }
                    if d.isCancelled { s.order.append("cancel") }
                    s.child.append(d)
                }
            if let axis = model.axis { row = row.claimsDragAxis(axis) }
            return col().key("list").sizeFull().dragThreshold(8).onPress { $0.taps += 1 }
                .onPressingChange { s, p, _ in s.parentPressing.append(p) }
                .onDrag { s, d, _ in
                    if d.phase == .down { s.order.append("start") }
                    s.parent.append(d)
                }.claimsDragAxis(parent).child(row)
        }
        _ = rt.frame(at: 0)
        return rt
    }

    @Test func crossingTheThresholdEndsTheChildBeforeReplayingDownAtTheOriginalPoint() throws {
        let rt = make()
        rt.pointerDown(at: Vec2(100, 40), at: 0.01)
        _ = rt.frame(at: 0.02)
        rt.pointerMove(to: Vec2(100, 42), at: 0.03)
        _ = rt.frame(at: 0.04)
        #expect(rt.state.parent.isEmpty)
        rt.pointerMove(to: Vec2(101, 60), at: 0.05)
        _ = rt.frame(at: 0.06)
        #expect(rt.focusedKey == "row")
        #expect(rt.pressedKey == "list")
        rt.pointerMove(to: Vec2(101, 90), at: 0.07)
        rt.pointerUp(at: Vec2(101, 90), at: 0.08)
        _ = rt.frame(at: 0.09)
        #expect(rt.pressedPath == nil && rt.state.taps == 0)
        #expect(rt.state.childPressing == [true, false])
        #expect(rt.state.parentPressing == [true, false])
        #expect(rt.state.order == ["cancel", "start"])
        let releases = rt.state.child.filter { $0.phase == .up }
        let end = try #require(releases.first)
        #expect(releases.count == 1)
        #expect(end.isCancelled && !end.isEscaped && end.data == 42)
        #expect(end.delta == Vec2(1, 20) && end.velocity == .zero)
        #expect(rt.state.parent.first?.data == 0)
        #expect(rt.state.parent.map(\.phase) == [.down, .move, .move, .up])
        #expect(rt.state.parent.map(\.delta) == [.zero, Vec2(1, 20), Vec2(1, 50), Vec2(1, 50)])
    }

    @Test func ownAxisWinsEvenAfterCrossingTheOtherThreshold() {
        let rt = make()
        rt.pointerDown(at: Vec2(60, 40), at: 0.01)
        rt.pointerMove(to: Vec2(85, 41), at: 0.02)
        rt.pointerMove(to: Vec2(85, 120), at: 0.03)
        rt.pointerUp(at: Vec2(85, 120), at: 0.04)
        _ = rt.frame(at: 0.05)
        #expect(rt.state.parent.isEmpty && rt.pressedPath == nil)
        #expect(rt.state.child.last?.delta == Vec2(25, 80))
        #expect(rt.state.child.last?.isCancelled == false)
        #expect(rt.state.childPressing == [true, false] && rt.state.parentPressing.isEmpty)
    }

    @Test func escapeCancelsOnlyTheActiveOwnerWithoutAnotherChildRelease() {
        let rt = make()
        rt.pointerDown(at: Vec2(100, 40), at: 0.01)
        rt.pointerMove(to: Vec2(100, 70), at: 0.02)
        _ = rt.keyDown(KeyEvent(key: .escape), at: 0.03)
        rt.pointerUp(at: Vec2(100, 70), at: 0.04)
        _ = rt.frame(at: 0.05)
        #expect(rt.pressedPath == nil && rt.state.taps == 0)
        #expect(rt.state.child.filter { $0.phase == .up }.count == 1)
        #expect(rt.state.parent.filter { $0.phase == .up }.count == 1)
        #expect(rt.state.parent.last?.isCancelled == true && rt.state.parent.last?.isEscaped == true)
        #expect(rt.state.childPressing == [true, false])
        #expect(rt.state.parentPressing == [true, false])
    }

    @Test func verticalChildCanYieldHorizontallyAndUnrestrictedDragsStayLocal() {
        for axis: Bool? in [false, true, nil] {
            let rt = make(axis: axis, parent: true)
            rt.pointerDown(at: Vec2(40, 30), at: 0.01)
            rt.pointerMove(to: Vec2(80, 30), at: 0.02)
            rt.pointerUp(at: Vec2(80, 30), at: 0.03)
            _ = rt.frame(at: 0.04)
            if axis == false {
                #expect(rt.state.child.last?.isCancelled == true)
                #expect(rt.state.parent.map(\.phase) == [.down, .move, .up])
            } else {
                #expect(rt.state.parent.isEmpty)
                #expect(rt.state.child.last?.isCancelled == false)
            }
        }
    }

    @Test func midSlopRebuildRevalidatesTheDescendantAxis() {
        for next: Bool? in [false, nil, true] {
            let rt = make()
            rt.pointerDown(at: Vec2(30, 30), at: 0.01)
            rt.pointerMove(to: Vec2(30, 32), at: 0.02)
            _ = rt.frame(at: 0.03)
            rt.update(at: 0.04) { model, _ in model.axis = next }
            _ = rt.frame(at: 0.05)
            rt.pointerMove(to: Vec2(30, 60), at: 0.06)
            rt.pointerUp(at: Vec2(30, 60), at: 0.07)
            _ = rt.frame(at: 0.08)
            #expect(rt.state.parent.isEmpty == (next != true))
            #expect(rt.state.child.last?.isCancelled == (next == true))
            #expect(rt.pressedPath == nil)
        }
    }
}
