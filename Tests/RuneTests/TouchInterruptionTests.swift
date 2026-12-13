import Testing
import RuneMotion
@testable import Rune

@MainActor
@Suite("Pending touch cancellation and extra contacts")
struct TouchInterruptionTests {
    private struct Model {
        var taps = 0
        var menus = 0
        var starts = 0
        var pressing: [Bool] = []
        var contacts: [UInt64] = []
        var edit = TextEdit("alpha beta gamma")
    }

    private let a = Vec2(80, 40)
    private let b = Vec2(140, 40)

    private func target(payload: Bool = false, raw: Bool? = nil) -> Runtime<Model> {
        let rt = Runtime(state: Model(), viewport: Vec2(300, 200)) { _, _ in
            var button: El<Model> = el().key("button").size(300, 80)
                .onPress { s in s.taps += 1 }
                .onPressingChange { s, down, _ in s.pressing.append(down) }
                .onSecondaryClick { s, _, _ in s.menus += 1 }
            if payload {
                button = button.onDragPayload { _ in DragPayload(1) }
                    .onPayloadDragStart { s, _, _ in s.starts += 1 }
            }
            var pad: El<Model> = el().key("pad").size(300, 80)
            if let raw {
                pad = pad.onTouch { s, event, _ in s.contacts.append(event.id); return raw }
            }
            return col().sizeFull().child(button).child(pad)
                .child(textInput(key: "field", \.edit).size(300, 40))
        }
        _ = rt.frame(at: 0)
        return rt
    }

    @Test func postPinchFingerStillSuppressesHostActivation() {
        for cancelFirst in [false, true] {
            let rt = Runtime(state: Model(), viewport: Vec2(300, 200)) { _, _ in
                el().key("canvas").sizeFull()
                    .onPress { s in s.taps += 1 }
                    .onMagnify { _, _, _ in true }
            }
            _ = rt.frame(at: 0)
            rt.touchDown(id: 1, at: a, time: 0.01)
            rt.touchDown(id: 2, at: b, time: 0.02)
            rt.touchMove(id: 1, at: Vec2(50, 40), time: 0.03)
            rt.touchUp(id: 1, at: Vec2(50, 40), time: 0.04, cancelled: cancelFirst)
            #expect(rt.sync2921.touchMultiPhase == .postPinch(2))
            // The host reads this before it dispatches the last touch-up.
            #expect(rt.touching() && rt.touchSuppressesActivation)
            rt.touchUp(id: 2, at: b, time: 0.05)
            _ = rt.frame(at: 0.06)
            #expect(!rt.touching() && !rt.touchSuppressesActivation)
            #expect(rt.state.taps == 0)
        }
    }

    @Test func secondFingerDisarmsPressHoldAndPayload() {
        let rt = target(payload: true)
        rt.touchDown(id: 1, at: a, time: 0)
        _ = rt.frame(at: 0.01)
        #expect(rt.appDragState.isPending)
        #expect(rt.state.pressing == [true])
        rt.touchDown(id: 2, at: b, time: 0.02)
        #expect(rt.holdDeadline == nil)
        #expect(rt.slice2State.touchFinger?.mode == .multiPending(scroll: nil))
        #expect(rt.touchSuppressesActivation)
        #expect(rt.appDragState.isIdle)
        _ = rt.frame(at: 0.6)
        _ = rt.frame(at: 1.7)
        #expect(!rt.pressing() && !rt.isAppDragging())
        rt.touchUp(id: 2, at: b, time: 1.75)
        #expect(rt.touching() && rt.touchSuppressesActivation)
        rt.touchUp(id: 1, at: a, time: 1.8)
        _ = rt.frame(at: 1.82)
        #expect(!rt.touching())
        #expect(rt.state.pressing == [true, false])
        #expect(rt.state.taps == 0 && rt.state.menus == 0 && rt.state.starts == 0)
    }

    @Test func confirmationAndHostCommandsCannotResurrectAHold() throws {
        let timer = target(payload: true)
        timer.setTouchHoldPolicy(.confirmingTimer)
        timer.touchDown(id: 1, at: a, time: 0)
        _ = timer.frame(at: 0.55)
        guard case .confirm(let attempt) = timer.takeTouchHoldCommand() else {
            Issue.record("Missing pending confirmation")
            return
        }
        timer.touchDown(id: 2, at: b, time: 0.6)
        #expect(timer.takeTouchHoldCommand() == .cancel)
        #expect(!timer.confirmTouchHold(attempt, at: 0.65))
        #expect(!timer.isAppDragging())
        let host = target(payload: true)
        host.setTouchHoldPolicy(.hostContextMenu)
        host.touchDown(id: 1, at: a, time: 0)
        host.touchDown(id: 2, at: b, time: 0.05)
        #expect(!host.hostTouchHold(id: 1, at: 0.07))
        #expect(!host.isAppDragging())
    }

    @Test func liftOrderAndAdditionalFingersPreserveFocusedSelection() {
        for point in [a, Vec2(200, 180), Vec2(80, 120)] {
            for primaryFirst in [true, false] {
                let rt = target()
                rt.update { s, tx in
                    s.edit.setSelection(anchor: 6, focus: 10)
                    tx.focus("field")
                }
                _ = rt.frame(at: 0.01)
                let anchor = rt.state.edit.anchor, focus = rt.state.edit.cursor
                rt.touchDown(id: 1, at: point, time: 0.02)
                rt.touchDown(id: 2, at: b, time: 0.03)
                rt.touchDown(id: 3, at: a, time: 0.04)
                rt.touchMove(id: 3, at: Vec2(270, 155), time: 0.05)
                rt.touchUp(id: primaryFirst ? 1 : 2, at: point, time: 0.06)
                #expect(rt.touching() && rt.touchSuppressesActivation)
                rt.touchDown(id: 4, at: a, time: 0.07)
                rt.touchUp(id: primaryFirst ? 2 : 1, at: point, time: 0.08)
                rt.touchCancel(id: 3, at: a, time: 0.09)
                #expect(rt.touching() && rt.touchSuppressesActivation)
                rt.touchUp(id: 4, at: a, time: 0.10)
                _ = rt.frame(at: 0.11)
                #expect(!rt.touching() && !rt.touchSuppressesActivation)
                #expect(rt.state.taps == 0 && rt.state.menus == 0)
                #expect(rt.focusedKey == "field")
                #expect(rt.state.edit.anchor == anchor && rt.state.edit.cursor == focus)
                if point == a { #expect(rt.state.pressing == [true, false]) }
            }
        }
    }

    @Test func primaryStillPansAndFlingsInBothAxes() throws {
        for horizontal in [false, true] {
            let rt = Runtime(state: Model(), viewport: Vec2(300, 300)) { _, _ in
                let content: El<Model> = el().size(horizontal ? 2400 : 300, horizontal ? 300 : 2400)
                    .shrink(0).onPress { s in s.taps += 1 }
                    .onPressingChange { s, down, _ in s.pressing.append(down) }
                let viewport: El<Model> = horizontal ? row().scrollX() : col().scrollY()
                return viewport.key("list").size(300, 300).child(content)
            }
            _ = rt.frame(at: 0)
            let path = try #require(rt.scrollMaxExtents.keys.first)
            let axis = horizontal ? 0 : 1
            rt.touchDown(id: 1, at: Vec2(180, 180), time: 0)
            rt.touchDown(id: 2, at: Vec2(200, 180), time: 0.01)
            _ = rt.frame(at: 0.012)
            #expect(rt.state.pressing == [true, false])
            let lift = horizontal ? Vec2(100, 180) : Vec2(180, 100)
            rt.touchMove(id: 1, at: lift, time: 0.04)
            #expect(abs(rt.preciseScrollOffset(path: path)[axis] - 80) < 1)
            rt.touchUp(id: 1, at: lift, time: 0.045)
            rt.touchUp(id: 2, at: a, time: 0.046)
            for frame in 1...6 { _ = rt.frame(at: 0.05 + Double(frame) / 60) }
            #expect(rt.preciseScrollOffset(path: path)[axis] > 110)
            #expect(rt.state.taps == 0)
        }
    }

    @Test func extraContactCannotStartSelectionOrWindowDragging() {
        for caption in [false, true] {
            let rt = Runtime(state: 0, viewport: Vec2(400, 120)) { _, _ in
                let root: El<Int> = el().key("content").sizeFull()
                return caption ? root.windowDrag() : text("Some selectable text").key("content").sizeFull().selectable()
            }
            _ = rt.frame(at: 0)
            rt.touchDown(id: 1, at: Vec2(10, 16), time: 0)
            rt.touchDown(id: 2, at: Vec2(220, 20), time: 0.01)
            _ = rt.frame(at: 0.70)
            rt.touchMove(id: 1, at: Vec2(180, 16), time: 0.75)
            rt.touchUp(id: 2, at: Vec2(220, 20), time: 0.76)
            rt.touchUp(id: 1, at: Vec2(180, 16), time: 0.77)
            _ = rt.frame(at: 0.80)
            #expect(rt.takeTitlebarAction() == nil)
            #expect(rt.takeWindowMenu() == nil)
            #expect(rt.selectedText() == nil)
            #expect(!rt.touching())
        }
    }

    @Test func rawContactGetsFirstRefusalAtHoldDeadline() {
        for claimed in [false, true] {
            let rt = target(raw: claimed)
            let pad = Vec2(80, 120)
            rt.touchDown(id: 1, at: a, time: 0)
            _ = rt.frame(at: 0.01)
            #expect(rt.state.pressing == [true])
            rt.touchDown(id: 2, at: pad, time: 0.49)
            #expect(!rt.pendingTouches.isEmpty)
            _ = rt.frame(at: 0.55)
            #expect(rt.state.contacts == [2])
            #expect(rt.state.menus == (claimed ? 1 : 0))
            #expect(rt.state.pressing == [true, false])
            rt.touchUp(id: 1, at: a, time: 0.6)
            rt.touchUp(id: 2, at: pad, time: 0.61)
            _ = rt.frame(at: 0.63)
            #expect(rt.state.taps == 0 && !rt.touching())
        }
    }
}
