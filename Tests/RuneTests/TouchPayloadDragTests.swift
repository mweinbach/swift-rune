import RuneMotion
import Testing
@testable import Rune

@Suite("Typed payloads on touch screens")
struct TouchPayloadDragTests {
    private struct Board {
        var enabled = true
        var disableFirst = false
        var policyRows = false
        var magnify = false
        var taps: [Int] = []
        var menus: [Int] = []
        var starts: [Int] = []
        var active: Int?
        var atDrop: [Int?] = []
        var events: [String] = []
        var drops: [Int] = []
        var ends: [PayloadDragOutcome] = []
        var parent: [DragPhase] = []
        var cancelled = 0
    }

    private func folder() -> El<Board> {
        el().key("target").size(160, 200)
            .onPayloadHover { state, hover, _ in
                if hover.entered() { state.events.append("enter") }
                else if hover.left() { state.events.append("leave") }
                else { state.events.append("over") }
                state.active = hover.left() ? nil : hover.downcastRef(Int.self)
            }
            .onPayloadDropAs(Int.self) { state, id, _, _ in
                state.atDrop.append(state.active)
                state.events.append("drop")
                state.drops.append(id)
            }
    }

    private func board(_ state: Board = Board()) -> Runtime<Board> {
        let rt = Runtime(state: state, viewport: Vec2(360, 200), pixelScale: 1) { state, _ in
            let rows: [El<Board>] = (0..<20).map { i in
                var child: El<Board> = el().key("row\(i)").wFull().h(40).shrink(0)
                    .onClick { (state: inout Board) in state.taps.append(i) }
                    .onSecondaryClick { state, _, _ in state.menus.append(i) }
                    .onDragPayload { state in state.enabled ? DragPayload(i) : nil }
                    .onPayloadDragStart { state, item, _ in
                        if let id = item.downcastRef(Int.self) { state.starts.append(id) }
                    }
                    .onPayloadDragEnd { state, result, _ in
                        state.events.append("end")
                        state.ends.append(result)
                    }
                if i == 0 && state.disableFirst { child = child.disabled(true) }
                if state.policyRows {
                    if i == 0 { child = child.touchDragsAtOnce() }
                    if i == 1 { child = child.touchDragAxis(true) }
                }
                return child
            }
            let list: El<Board> = col().key("list").size(200, 200).scrollY().children(rows)
            let root = row().size(360, 200).children([list, folder()])
            return state.magnify ? root.onMagnify { _, _, _ in true } : root
        }
        _ = rt.frame(at: 0)
        return rt
    }

    @Test func swipePansAndDisarmsThePayloadWhileATapStillClicks() {
        let rt = board()
        rt.touch(id: 1, phase: .started, at: Vec2(100, 140), time: 0)
        #expect(rt.appDragState.isPending)
        #expect(rt.wakeDeadline() == 0.5)
        for i in 1...5 {
            rt.touch(id: 1, phase: .moved, at: Vec2(100, 140 - Float(i) * 15), time: Double(i) * 0.01)
        }
        #expect(rt.appDragState.isIdle)
        #expect(rt.wakeDeadline() == nil)
        rt.touch(id: 1, phase: .ended, at: Vec2(100, 65), time: 0.055)
        _ = rt.frame(at: 0.07)
        #expect(rt.scrollOffset(forKey: "list").y >= 65)
        _ = rt.frame(at: 0.9)
        #expect(rt.state.starts.isEmpty && rt.state.ends.isEmpty)
        #expect(rt.state.taps.isEmpty && rt.state.menus.isEmpty)
        #expect(rt.takeHaptics().isEmpty)

        let tap = board()
        tap.touch(id: 1, phase: .started, at: Vec2(100, 20), time: 0)
        tap.touch(id: 1, phase: .moved, at: Vec2(102, 21), time: 0.05)
        tap.touch(id: 1, phase: .ended, at: Vec2(102, 21), time: 0.08)
        _ = tap.frame(at: 0.09)
        #expect(tap.state.taps == [0])
        #expect(tap.appDragState.isIdle)
        #expect(tap.state.starts.isEmpty && tap.state.ends.isEmpty)
        #expect(tap.takeHaptics().isEmpty)
        #expect(tap.wakeDeadline() == nil)
    }

    @Test func holdLiftsWithoutPanningAndDropObservesHoverUntilTerminalLeave() {
        let rt = board()
        rt.touch(id: 1, phase: .started, at: Vec2(100, 20), time: 0)
        rt.touch(id: 1, phase: .moved, at: Vec2(103, 22), time: 0.2)
        _ = rt.frame(at: 0.49)
        #expect(!rt.isAppDragging())
        #expect(rt.takeHaptics().isEmpty)
        _ = rt.frame(at: 0.51)
        #expect(rt.isAppDragging())
        #expect(rt.state.starts == [0])
        #expect(rt.state.menus.isEmpty)
        #expect(rt.takeHaptics() == [.impact(.medium)])
        #expect(rt.appDragPreviewRect() != nil)
        rt.touch(id: 1, phase: .moved, at: Vec2(100, 120), time: 0.55)
        _ = rt.frame(at: 0.56)
        #expect(rt.scrollOffset(forKey: "list").y == 0)
        rt.touch(id: 1, phase: .moved, at: Vec2(260, 100), time: 0.6)
        _ = rt.frame(at: 0.61)
        #expect(rt.appDragHovered() == "target")
        #expect(rt.state.events == ["enter"])
        rt.touch(id: 1, phase: .moved, at: Vec2(280, 110), time: 0.62)
        _ = rt.frame(at: 0.63)
        rt.touch(id: 1, phase: .ended, at: Vec2(280, 110), time: 0.65)
        _ = rt.frame(at: 0.66)
        #expect(!rt.touching())
        #expect(rt.appDragHovered() == nil)
        #expect(rt.appDragPreviewRect() == nil)
        #expect(rt.wakeDeadline() == nil)
        #expect(rt.state.drops == [0])
        #expect(rt.state.atDrop == [0])
        #expect(rt.state.active == nil)
        #expect(rt.state.events == ["enter", "over", "drop", "leave", "end"])
        #expect(rt.state.ends == [.dropped])
        #expect(rt.state.taps.isEmpty)

        rt.setTouchLongPress(0.25)
        _ = rt.frame(at: 1)
        rt.touch(id: 2, phase: .started, at: Vec2(100, 60), time: 1)
        _ = rt.frame(at: 1.24)
        #expect(!rt.isAppDragging())
        _ = rt.frame(at: 1.26)
        #expect(rt.state.starts == [0, 1])
        #expect(rt.takeHaptics() == [.impact(.medium)])
        rt.touch(id: 2, phase: .ended, at: Vec2(100, 60), time: 1.3)
        _ = rt.frame(at: 1.31)
        #expect(rt.state.ends == [.dropped, .cancelled])
        #expect(rt.state.taps.isEmpty)
    }

    @Test(arguments: [false, true])
    func cancelSecondContactAndWindowBlurAbortWithoutDrop(lifted: Bool) {
        for cause in ["cancel", "second finger", "blur"] {
            let rt = board(Board(magnify: cause == "second finger"))
            rt.touch(id: 1, phase: .started, at: Vec2(100, 20), time: 0)
            if lifted {
                _ = rt.frame(at: 0.51)
                rt.touch(id: 1, phase: .moved, at: Vec2(260, 100), time: 0.55)
                _ = rt.frame(at: 0.56)
                #expect(rt.appDragHovered() == "target")
            }
            let t = lifted ? 0.60 : 0.10
            if cause == "blur" {
                rt.dispatchFocus(false, at: t)
            } else if cause == "second finger" {
                rt.touch(id: 2, phase: .started, at: Vec2(180, 80), time: t)
            } else {
                rt.touch(id: 1, phase: .cancelled, at: Vec2(100, 20), time: t)
            }
            _ = rt.frame(at: t + 0.01)
            rt.touch(id: 1, phase: .ended, at: Vec2(260, 100), time: t + 0.02)
            if cause == "second finger" {
                rt.touch(id: 2, phase: .ended, at: Vec2(180, 80), time: t + 0.03)
            }
            _ = rt.frame(at: t + 0.65)
            #expect(!rt.touching(), "Interrupted by \(cause)")
            #expect(rt.appDragState.isIdle, "Interrupted by \(cause)")
            #expect(rt.state.taps.isEmpty)
            #expect(rt.state.drops.isEmpty, "Interrupted by \(cause)")
            #expect(rt.state.ends == (lifted ? [.cancelled] : []), "Interrupted by \(cause)")
            #expect(rt.state.active == nil)
        }
    }

    @Test func declinedAndDisabledSourcesDoNotLift() {
        let rt = board(Board(enabled: false))
        rt.touch(id: 1, phase: .started, at: Vec2(100, 60), time: 0)
        _ = rt.frame(at: 0.51)
        #expect(rt.appDragState.isIdle)
        #expect(rt.state.menus == [1])
        #expect(rt.takeHaptics().isEmpty)
        rt.touch(id: 1, phase: .ended, at: Vec2(100, 60), time: 0.55)
        _ = rt.frame(at: 0.56)
        #expect(rt.state.taps.isEmpty)
        let disabled = board(Board(disableFirst: true))
        disabled.touch(id: 1, phase: .started, at: Vec2(100, 20), time: 0)
        _ = disabled.frame(at: 0.51)
        #expect(!disabled.isAppDragging())
        #expect(disabled.takeHaptics().isEmpty)
        disabled.cancelPointer(at: 0.52)
    }

    @Test func axisPriorityAndImmediateDragOverrideTheListPan() {
        let rt = board(Board(policyRows: true))
        rt.touch(id: 1, phase: .started, at: Vec2(100, 20), time: 0)
        #expect(rt.wakeDeadline() == nil)
        rt.touch(id: 1, phase: .moved, at: Vec2(100, 32), time: 0.01)
        #expect(rt.isAppDragging())
        #expect(rt.scrollOffset(forKey: "list").y == 0)
        rt.touch(id: 1, phase: .moved, at: Vec2(260, 80), time: 0.02)
        rt.touch(id: 1, phase: .ended, at: Vec2(260, 80), time: 0.03)
        _ = rt.frame(at: 0.04)
        #expect(rt.state.drops == [0])
        rt.touch(id: 2, phase: .started, at: Vec2(100, 60), time: 0.1)
        rt.touch(id: 2, phase: .moved, at: Vec2(130, 62), time: 0.11)
        #expect(rt.isAppDragging())
        rt.touch(id: 2, phase: .moved, at: Vec2(260, 80), time: 0.12)
        rt.touch(id: 2, phase: .ended, at: Vec2(260, 80), time: 0.13)
        _ = rt.frame(at: 0.14)
        #expect(rt.state.drops == [0, 1])
        rt.touch(id: 3, phase: .started, at: Vec2(100, 60), time: 0.2)
        rt.touch(id: 3, phase: .moved, at: Vec2(102, 10), time: 0.22)
        #expect(rt.appDragState.isIdle)
        rt.touch(id: 3, phase: .ended, at: Vec2(102, 10), time: 0.24)
        _ = rt.frame(at: 0.25)
        #expect(!rt.isAppDragging())
        #expect(rt.scrollOffset(forKey: "list").y >= 40)
    }

    @Test func longPressPayloadAlsoScrollsWhileHeldAtTheEdge() {
        let rt = board()
        rt.touch(id: 1, phase: .started, at: Vec2(100, 20), time: 0)
        _ = rt.frame(at: 0.51)
        #expect(rt.isAppDragging())
        rt.touch(id: 1, phase: .moved, at: Vec2(100, 196), time: 0.55)
        for i in 0..<12 { _ = rt.frame(at: 0.56 + Double(i) / 60) }
        #expect(rt.scrollOffset(forKey: "list").y > 0)
        rt.touch(id: 1, phase: .ended, at: Vec2(100, 196), time: 0.8)
        _ = rt.frame(at: 0.81)
        #expect(!rt.isAppDragging())
        #expect(!rt.dragEdgeScrollActive)
    }

    @Test func freePayloadLiftsOnSwipeOrHoldWithOnlyTheHoldGivingFeedback() {
        let rt = Runtime(state: Board(), viewport: Vec2(360, 200), pixelScale: 1) { _, _ in
            let src: El<Board> = el().key("src").size(200, 200).dragPayload(7)
                .onClick { (state: inout Board) in state.taps.append(7) }
                .onPayloadDragStart { state, item, _ in
                    if let id = item.downcastRef(Int.self) { state.starts.append(id) }
                }
            return row().size(360, 200).children([src, folder()])
        }
        _ = rt.frame(at: 0)
        for id: UInt64 in [1, 2] {
            let start = Double(id - 1)
            _ = rt.frame(at: start)
            rt.touch(id: id, phase: .started, at: Vec2(60, 60), time: start)
            let lift = start + (id == 1 ? 0.02 : 0.52)
            if id == 1 {
                rt.touch(id: id, phase: .moved, at: Vec2(260, 60), time: lift)
            }
            _ = rt.frame(at: lift)
            #expect(rt.isAppDragging())
            #expect(rt.takeHaptics() == (id == 1 ? [] : [.impact(.medium)]))
            rt.touch(id: id, phase: .moved, at: Vec2(265, 60), time: lift + 0.01)
            rt.touch(id: id, phase: .ended, at: Vec2(265, 60), time: lift + 0.02)
            _ = rt.frame(at: lift + 0.03)
            #expect(rt.state.starts == Array(repeating: 7, count: Int(id)))
            #expect(rt.state.drops == rt.state.starts)
            #expect(!rt.isAppDragging())
            #expect(rt.state.taps.isEmpty)
        }
    }

    @Test func mouseInsideAScrollViewStillStartsImmediately() {
        let rt = board()
        rt.pointerDown(at: Vec2(100, 20), at: 0)
        rt.pointerMove(to: Vec2(260, 100), at: 0.02)
        _ = rt.frame(at: 0.03)
        #expect(rt.isAppDragging())
        #expect(rt.takeHaptics().isEmpty)
        #expect(rt.appDragHovered() == "target")
        #expect(rt.scrollOffset(forKey: "list").y == 0)
        rt.pointerUp(at: Vec2(260, 100), at: 0.04)
        _ = rt.frame(at: 0.05)
        #expect(!rt.isAppDragging())
        #expect(rt.state.drops == [0])
        #expect(rt.state.ends == [.dropped])
        #expect(rt.state.taps.isEmpty)
    }

    @Test func aVerticalSheetCanClaimTheOtherAxisOfAHorizontalPayload() {
        let rt = Runtime(state: Board(), viewport: Vec2(360, 200), pixelScale: 1) { _, _ in
            let child: El<Board> = el().key("row").size(200, 80)
                .dragPayload(7).touchDragAxis(true)
                .onPayloadDragStart { state, item, _ in
                    if let id = item.downcastRef(Int.self) { state.starts.append(id) }
                }
            let parent: El<Board> = col().key("sheet").size(200, 200).child(child)
                .onDrag { state, drag, _ in
                    state.parent.append(drag.phase)
                    if drag.isCancelled { state.cancelled += 1 }
                }
                .claimsDragAxis(false)
            return row().size(360, 200).children([parent, folder()])
        }
        _ = rt.frame(at: 0)
        rt.touch(id: 1, phase: .started, at: Vec2(100, 40), time: 0)
        rt.touch(id: 1, phase: .moved, at: Vec2(102, 110), time: 0.02)
        #expect(rt.appDragState.isIdle)
        rt.touch(id: 1, phase: .ended, at: Vec2(102, 110), time: 0.04)
        _ = rt.frame(at: 0.05)
        #expect(!rt.isAppDragging())
        #expect(rt.state.starts.isEmpty && rt.state.drops.isEmpty)
        #expect(rt.state.parent == [.down, .move, .up])
        #expect(rt.state.cancelled == 0)
        rt.state.parent = []
        rt.touch(id: 2, phase: .started, at: Vec2(100, 40), time: 0.1)
        rt.touch(id: 2, phase: .moved, at: Vec2(140, 42), time: 0.12)
        _ = rt.frame(at: 0.13)
        #expect(rt.isAppDragging())
        rt.touch(id: 2, phase: .moved, at: Vec2(260, 100), time: 0.14)
        rt.touch(id: 2, phase: .ended, at: Vec2(260, 100), time: 0.16)
        _ = rt.frame(at: 0.17)
        #expect(rt.state.starts == [7])
        #expect(rt.state.drops == [7])
        #expect(rt.state.parent.isEmpty)
    }

    @Test func browserConfirmationAndNativeContextMenuBothLiftThePayload() {
        for policy in [TouchHoldPolicy.confirmingTimer, .hostContextMenu] {
            let rt = board()
            rt.setTouchHoldPolicy(policy)
            rt.touch(id: 1, phase: .started, at: Vec2(100, 20), time: 0)
            _ = rt.frame(at: 0.51)
            #expect(!rt.isAppDragging())
            switch policy {
            case .confirmingTimer:
                guard case .confirm(let attempt) = rt.takeTouchHoldCommand() else {
                    Issue.record("Host did not receive a touch confirmation request")
                    return
                }
                #expect(rt.confirmTouchHold(attempt, at: 0.52))
            default:
                #expect(rt.hostTouchHold(id: 1, at: 0.52))
            }
            #expect(rt.isAppDragging())
            #expect(rt.takeHaptics() == [.impact(.medium)])
            rt.touch(id: 1, phase: .ended, at: Vec2(260, 100), time: 0.6)
            _ = rt.frame(at: 0.61)
            #expect(rt.state.drops == [0])
        }
    }
}
