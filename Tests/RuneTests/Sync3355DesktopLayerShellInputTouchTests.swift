import Testing
@testable import Rune

/// Upstream `b67f62711` (`wl_touch.cancel` cancels touch drags): `layer_shell_machine_tests.rs`
/// `a_cancelled_finger_emits_cancel_and_never_release` plus the runtime side of
/// `overlay/draw_tests.rs::surface_input_cancel_cancels_active_drag_without_clicking_and_allows_next_tap`
/// (`Input::Cancel` → `PointerInput::Cancel` → `Runtime::cancel_pointer`).
@Suite struct Sync3355DesktopLayerShellInputTouchTests {
    private func step(_ finger: inout LayerShellTouchState, _ event: LayerShellTouchEvent) -> [LayerShellTouchEffect] {
        LayerShellTouchMachine.step(&finger, event: event)
    }

    @Test func aCancelledFingerEmitsCancelAndNeverRelease() {
        var finger = LayerShellTouchState.up
        let idle = step(&finger, .cancel)
        #expect(idle.isEmpty, "cancel with no active finger must emit nothing")
        let down = step(&finger, .down(id: 0, x: 1, y: 2))
        #expect(down == [.move(1, 2), .press])
        let motion = step(&finger, .motion(id: 0, x: 9, y: 2))
        #expect(motion == [.move(9, 2)])

        let got = step(&finger, .cancel)
        #expect(got == [.cancel], "a cancel ends the press as Cancel, never Release or Leave")
        #expect(finger == .up)

        // Late Up or redundant Cancel after Cancel emits nothing.
        let lateUp = step(&finger, .up(id: 0))
        let again = step(&finger, .cancel)
        #expect(lateUp.isEmpty && again.isEmpty)

        // A new touch after Cancel starts cleanly.
        let next = step(&finger, .down(id: 1, x: 4, y: 5))
        #expect(next == [.move(4, 5), .press])
    }

    struct S {
        var dragUps: [Bool] = []
        var presses = 0
        var buttonPresses = 0
    }

    /// The host routes the machine's `.cancel` to `Runtime.cancelPointer`: an active drag ends as a
    /// cancelled Up with no click, a cancelled plain press never clicks, and the next tap works.
    @Test func touchCancelCancelsActiveDragWithoutClickingAndAllowsNextTap() {
        let rt = Runtime(state: S(), viewport: Vec2(200, 120), pixelScale: 1) { _, _ in
            col().size(200, 120)
                .child(
                    el().key("drag").size(200, 60)
                        .onClick { $0.presses += 1 }
                        .onDrag { s, d, _ in
                            if d.phase == .up { s.dragUps.append(d.isCancelled) }
                        }
                )
                .child(
                    el().key("btn").size(200, 60)
                        .onClick { $0.buttonPresses += 1 }
                )
        }
        _ = rt.frame(at: 0)
        var finger = LayerShellTouchState.up
        var now = 0.0
        func feed(_ event: LayerShellTouchEvent) {
            now += 0.01
            for effect in LayerShellTouchMachine.step(&finger, event: event) {
                switch effect {
                case .move(let x, let y): rt.pointerMove(to: Vec2(x, y), at: now)
                case .press: rt.pointerDown(at: rt.pointerPosition, at: now)
                case .release: rt.pointerUp(at: rt.pointerPosition, at: now)
                case .leave: rt.pointerExit(at: now)
                case .cancel: rt.cancelPointer(at: now)
                }
            }
        }

        // 1. Touch down + drag + compositor cancel delivers one cancelled Up and no click.
        feed(.down(id: 0, x: 20, y: 20))
        feed(.motion(id: 0, x: 70, y: 20))
        _ = rt.frame(at: now)
        feed(.cancel)
        _ = rt.frame(at: now)
        #expect(rt.state.dragUps == [true], "touch cancel must cancel an active drag")
        #expect(rt.state.presses == 0, "touch cancel must not fire onClick")
        #expect(!rt.pressing())

        // 2. Cancelled press on a plain button does not click.
        feed(.down(id: 1, x: 20, y: 90))
        _ = rt.frame(at: now)
        feed(.cancel)
        _ = rt.frame(at: now)
        #expect(rt.state.buttonPresses == 0, "cancelled button touch must not click")

        // 3. A subsequent normal tap after cancel succeeds cleanly.
        feed(.down(id: 2, x: 20, y: 90))
        feed(.up(id: 2))
        _ = rt.frame(at: now)
        #expect(rt.state.buttonPresses == 1, "subsequent tap after cancel must still click")
    }
}
