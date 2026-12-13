import Testing
@testable import Rune

/// runtime/tests/pointer_drag.rs and runtime/input/action/queue.rs.
@MainActor @Suite("Outbound drag callback order")
struct DragOutFrameTests {
    private struct Document {
        var log: [String] = []
        var activations: [PressActivation?] = []
        var offer = true
        var hidden = false
        var dragging = false
        var presses = 0
        var localDrags = 0
    }

    private func window(afterFrame: Bool = false) -> Runtime<Document> {
        let rt = Runtime(state: Document(), viewport: Vec2(200, 200)) { doc, _ -> El<Document> in
            if doc.hidden { return el().sizeFull() }
            func tile(_ key: String, _ threshold: Float) -> El<Document> {
                el().key(key).size(100, 40)
                    .onClick { $0.presses += 1 }
                    .onDrag { state, _, _ in state.localDrags += 1 }
                    .dragThreshold(threshold)
                    .dragOut { state in state.offer ? DragItem().text(key) : nil }
                    .onDragStart { state, tx in
                        state.log.append("start " + key)
                        state.activations.append(tx.pressActivation())
                        state.dragging = true
                    }
                    .onDragOutEnd { state, outcome, tx in
                        state.log.append("end \(key) \(outcome)")
                        state.activations.append(tx.pressActivation())
                        state.dragging = false
                    }
            }
            return col().sizeFull().child(tile("near", 3)).child(tile("far", 12))
        }
        rt.takesDragOutAfterFrame = afterFrame
        _ = rt.frame(at: 0)
        return rt
    }

    private func drag(_ rt: Runtime<Document>, row y: Float = 10, at time: Double = 0.01) {
        let p = Vec2(10, y)
        rt.pointerMove(to: p, at: time)
        rt.pointerDown(at: p, at: time)
        rt.pointerMove(to: Vec2(40, y), at: time)
    }

    @Test func thresholdAndCaptureAreDecidedBeforeTheFrame() throws {
        let rt = window()
        for (y, at, past, key) in [(Float(10), Float(13), Float(13.5), "near"), (50, 22, 23, "far")] {
            let p = Vec2(10, y)
            rt.pointerMove(to: p, at: 0.01)
            rt.pointerDown(at: p, at: 0.02)
            rt.pointerMove(to: Vec2(at, y), at: 0.03)
            #expect(rt.takeDragOut() == nil)
            #expect(rt.pointerCaptured)
            rt.pointerMove(to: Vec2(past, y), at: 0.04)
            let start = try #require(rt.takeDragOut())
            #expect(start.path.hasSuffix(key))
            #expect(start.press == p)
            #expect(!rt.pointerCaptured && rt.pointer() == nil)
            #expect(rt.takeDragOut() == nil)
            #expect(rt.state.log.isEmpty)
            rt.pointerUp(at: Vec2(past, y), at: 0.05)
            rt.dragEndSink().push(path: start.path, .copied)
        }
        #expect(rt.hasPendingInput && rt.dragEndsPending)
        _ = rt.frame(at: 0.06)
        #expect(rt.state.log == ["start near", "end near copied", "start far", "end far copied"])
        #expect(rt.events.contains { $0.hasPrefix("drag-end Copied ") })
        #expect(rt.state.localDrags == 0 && rt.state.presses == 0)
        #expect(!rt.dragEndsPending && !rt.isDraggingOut)
    }

    @Test(arguments: [false, true])
    func capturePrecedesViewChangesAndStartKeepsThePressActivation(afterFrame: Bool) throws {
        let rt = window(afterFrame: afterFrame)
        drag(rt)
        if afterFrame { _ = rt.frame(at: 0.02) }
        let start = try #require(rt.takeDragOut())
        #expect(!rt.state.dragging && rt.state.log.isEmpty)
        #expect(rt.hasPendingInput && !rt.dragEndsPending)
        rt.pointerUp(at: Vec2(40, 10), at: 0.03)
        _ = rt.frame(at: 0.04)
        #expect(rt.state.dragging && rt.state.log == ["start near"])
        #expect(rt.state.activations == [.activating])
        #expect(!rt.hasPendingInput)
        rt.queueDragEnd(path: start.path, .cancelled)
        #expect(rt.state.dragging && rt.dragEndsPending)
        _ = rt.frame(at: 0.05)
        #expect(rt.state.log == ["start near", "end near cancelled"])
        #expect(rt.state.activations == [.activating, nil])
        #expect(!rt.state.dragging && !rt.isDraggingOut)
    }

    @Test(arguments: [false, true])
    func untakenAndCancelledPressesEndInTheSameTurn(cancel: Bool) {
        let rt = window()
        drag(rt)
        if cancel {
            rt.cancelPointer(at: 0.02)
            #expect(rt.takeDragOut() == nil)
        }
        #expect(rt.state.log.isEmpty)
        _ = rt.frame(at: 0.03)
        #expect(rt.takeDragOut() == nil)
        #expect(!rt.state.dragging && !rt.isDraggingOut)
        #expect(rt.events.contains { $0.hasPrefix("drag-end Cancelled ") })
        _ = rt.frame(at: 0.04)
        #expect(rt.state.log == ["start near", "end near cancelled"])
    }

    @Test(arguments: [true, false])
    func newPressDiscardsUntakenRequestEvenBeforeThreshold(afterFrame: Bool) {
        let rt = window(afterFrame: afterFrame)
        drag(rt)
        rt.pointerUp(at: Vec2(40, 10), at: 0.02)
        let next = Vec2(10, 50)
        rt.pointerDown(at: next, at: 0.03)
        #expect(rt.takeDragOut() == nil)
        #expect(rt.state.log.isEmpty)
        rt.pointerUp(at: next, at: 0.04)
        _ = rt.frame(at: 0.05)
        #expect(rt.state.presses == 1)
        #expect(rt.state.log == ["start near", "end near cancelled"])
        #expect(!rt.isDraggingOut)
    }

    @Test func twoUnclaimedRequestsDoNotOverlap() {
        let rt = window()
        drag(rt)
        rt.pointerUp(at: Vec2(40, 10), at: 0.02)
        drag(rt, row: 50, at: 0.03)
        _ = rt.frame(at: 0.04)
        #expect(rt.state.log == ["start near", "end near cancelled", "start far", "end far cancelled"])
        #expect(rt.takeDragOut() == nil)
    }

    @Test(arguments: [true, false])
    func previousEndRunsBeforeNewStartEvenOnTheSamePath(samePath: Bool) throws {
        let rt = window()
        drag(rt)
        let first = try #require(rt.takeDragOut())
        _ = rt.frame(at: 0.02)
        let secondKey = samePath ? "near" : "far"
        drag(rt, row: samePath ? 10 : 50, at: 0.03)
        let second = try #require(rt.takeDragOut())
        rt.queueDragEnd(path: first.path, .cancelled)
        _ = rt.frame(at: 0.04)
        let log = ["start near", "end near cancelled", "start " + secondKey]
        #expect(rt.state.log == log && rt.state.dragging)
        rt.update(at: 0.05) { state, tx in state.hidden = true; tx.instant() }
        _ = rt.frame(at: 0.06)
        #expect(rt.find(secondKey) == nil)
        rt.queueDragEnd(path: second.path, .moved)
        _ = rt.frame(at: 0.07)
        #expect(rt.state.log == log + ["end \(secondKey) moved"])
        #expect(!rt.isDraggingOut && !rt.state.dragging)
    }

    @Test func noOfferKeepsThePressAndTracksCrossingTheEdge() {
        let rt = window()
        rt.state.offer = false
        drag(rt)
        #expect(rt.pressedPointerInside)
        rt.pointerMove(to: Vec2(150, 10), at: 0.02)
        #expect(rt.pointerCaptured && !rt.pressedPointerInside)
        #expect(rt.takeDragOut() == nil)
        rt.pointerUp(at: Vec2(20, 10), at: 0.03)
        _ = rt.frame(at: 0.04)
        #expect(rt.state.presses == 1 && rt.state.localDrags == 0)
        #expect(rt.state.log.isEmpty)
        #expect(rt.hasDragOut())
        rt.setOsDrag(false)
        #expect(!rt.hasDragOut())
        drag(rt, at: 0.05)
        rt.pointerUp(at: Vec2(40, 10), at: 0.06)
        _ = rt.frame(at: 0.07)
        #expect(rt.takeDragOut() == nil)
        #expect(rt.state.localDrags > 0 && rt.state.presses == 2)
    }
}
