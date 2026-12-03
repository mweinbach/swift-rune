import Foundation
import Testing
@testable import Rune
import RuneMotion

/// Upstream `crates/rune/src/runtime/input/pointer/drag_tests.rs` (eab1bc147, `Drag::escaped`).
@Suite("Upstream Sync 3355 Runtime Drag: Drag.escaped (eab1bc147)")
struct Sync3355RuntimeDragEscapedTests {
    struct CE: Equatable, CustomStringConvertible {
        var cancelled: Bool
        var escaped: Bool
        init(_ c: Bool, _ e: Bool) { cancelled = c; escaped = e }
        var description: String { "(\(cancelled), \(escaped))" }
    }

    struct PhaseCE: Equatable {
        var phase: DragPhase
        var cancelled: Bool
        var escaped: Bool
    }

    struct DragLog {
        var ups: [CE] = []
        var all: [PhaseCE] = []
        var escapes = 0
        var modal = false
        var show = true
    }

    static func plainView(_ s: DragLog) -> El<DragLog> {
        var root: El<DragLog> = col().w(200).h(200).focusable(true).onKey { s, ev, _ in
            if ev.key == .escape {
                s.escapes += 1
                return true
            }
            return false
        }
        if s.show {
            root = root.child(
                el().key("box").size(200, 200)
                    .onDrag { s, d, _ in
                        s.all.append(PhaseCE(phase: d.phase, cancelled: d.cancelled(), escaped: d.escaped()))
                        if d.phase == .up { s.ups.append(CE(d.cancelled(), d.escaped())) }
                    }
                    .pointerButtons([.secondary])
            )
        }
        if s.modal {
            root = root.child(
                col().key("dialog").size(120, 80)
                    .child(el().key("ok").size(40, 20).focusable(true))
                    .modal(clickOutside: true) { s in s.modal = false }
            )
        }
        return root
    }

    static func makeRuntime(_ s: DragLog = DragLog()) -> Runtime<DragLog> {
        let rt = Runtime(state: s, viewport: Vec2(200, 200)) { s, _ in plainView(s) }
        _ = rt.frame(at: 0)
        return rt
    }

    static func runDrag(_ end: (Runtime<DragLog>) -> Void) -> DragLog {
        let rt = makeRuntime()
        rt.pointerDown(at: Vec2(50, 50), at: 0.01)
        rt.pointerMove(to: Vec2(80, 50), at: 0.02)
        end(rt)
        _ = rt.frame(at: 1.0 / 60.0)
        return rt.state
    }

    static let escape = KeyEvent(key: .escape)

    static func physicalEscape(_ pressed: Bool) -> PhysicalInput {
        .key(key: .escape, mods: .none, pressed: pressed, repeat: false)
    }

    @Test func normalReleaseIsNeitherCancelledNorEscaped() {
        let st = Self.runDrag { $0.pointerUp(at: Vec2(80, 50), at: 0.03) }
        #expect(st.all == [
            PhaseCE(phase: .down, cancelled: false, escaped: false),
            PhaseCE(phase: .move, cancelled: false, escaped: false),
            PhaseCE(phase: .up, cancelled: false, escaped: false),
        ])
        #expect(st.ups == [CE(false, false)])
    }

    @Test func escapePathsMarkDragCancelledAndEscapedAndConsumeKey() {
        // 1. Logical key(Escape) mid-drag.
        var rt = Self.makeRuntime()
        rt.pointerDown(at: Vec2(50, 50), at: 0.01)
        rt.pointerMove(to: Vec2(80, 50), at: 0.02)
        #expect(rt.keyDown(Self.escape, at: 0.03))
        _ = rt.frame(at: 1.0 / 60.0)
        #expect(rt.state.ups == [CE(true, true)])
        #expect(rt.state.escapes == 0, "Escape cancelling a drag is consumed before key handlers")
        // Releasing the button afterwards delivers no second Up.
        rt.pointerUp(at: Vec2(80, 50), at: 0.04)
        _ = rt.frame(at: 2.0 / 60.0)
        #expect(rt.state.ups == [CE(true, true)])

        // 2. Escape pressed before any pointer move (stationary press).
        rt = Self.makeRuntime()
        rt.pointerDown(at: Vec2(50, 50), at: 0.01)
        _ = rt.keyDown(Self.escape, at: 0.02)
        _ = rt.frame(at: 1.0 / 60.0)
        #expect(rt.state.ups == [CE(true, true)])

        // 3. Physical input (headless / no logical fallback).
        var st = Self.runDrag { _ = $0.physicalInput(Self.physicalEscape(true), at: 0.03) }
        #expect(st.ups == [CE(true, true)])
        #expect(st.escapes == 0)

        // 4. Native physical key input (physical + logical fallback).
        st = Self.runDrag { _ = $0.physicalKeyInput(physical: .escape, key: .escape, at: 0.03) }
        #expect(st.ups == [CE(true, true)])
        #expect(st.escapes == 0)

        // 5. Escape release (pressed: false) does not cancel a held drag.
        st = Self.runDrag {
            _ = $0.physicalInput(Self.physicalEscape(false), at: 0.03)
            $0.pointerUp(at: Vec2(80, 50), at: 0.04)
        }
        #expect(st.ups == [CE(false, false)])

        // 6. Secondary-button drag cancelled by Escape.
        rt = Self.makeRuntime()
        rt.pointerDown(at: Vec2(50, 50), button: .secondary, at: 0.01)
        rt.pointerMove(to: Vec2(80, 50), at: 0.02)
        _ = rt.keyDown(Self.escape, at: 0.03)
        _ = rt.frame(at: 1.0 / 60.0)
        withKnownIssue("Swift gap (pre-existing): a secondary-button press does not start an onDrag drag on a pointerButtons([.secondary]) element") {
            #expect(rt.state.ups == [CE(true, true)])
        }
    }

    @Test func nonEscapeCancellationsAreCancelledButNotEscaped() {
        // 1. cancelPointer
        #expect(Self.runDrag { $0.cancelPointer(at: 0.03) }.ups == [CE(true, false)])
        // 2. Window focus lost
        #expect(Self.runDrag { $0.windowFocus(false, at: 0.03) }.ups == [CE(true, false)])
        // 3. Lost release
        #expect(Self.runDrag { $0.pointerReleaseLost(at: Vec2(80, 50), at: 0.03) }.ups == [CE(true, false)])
        // 4. Second primary press while a drag is held: old drag cancelled (not escaped), new ends normally.
        let st = Self.runDrag {
            $0.pointerDown(at: Vec2(60, 60), at: 0.5)
            $0.pointerUp(at: Vec2(60, 60), at: 0.51)
        }
        #expect(st.ups == [CE(true, false), CE(false, false)])

        // 5. Modal opening mid-drag.
        var rt = Self.makeRuntime()
        rt.pointerDown(at: Vec2(50, 50), at: 0.01)
        rt.pointerMove(to: Vec2(80, 50), at: 0.02)
        _ = rt.frame(at: 1.0 / 60.0)
        rt.update(at: 0.03) { s, _ in s.modal = true }
        _ = rt.frame(at: 2.0 / 60.0)
        _ = rt.frame(at: 3.0 / 60.0)
        withKnownIssue("Swift gap (pre-existing): a modal occluding a held drag does not cancel it (upstream push_drag_gone)") {
            #expect(rt.state.ups == [CE(true, false)])
        }

        // 6. Element unmounting mid-drag.
        rt = Self.makeRuntime()
        rt.pointerDown(at: Vec2(50, 50), at: 0.01)
        rt.pointerMove(to: Vec2(80, 50), at: 0.02)
        _ = rt.frame(at: 1.0 / 60.0)
        rt.update(at: 0.03) { s, _ in s.show = false }
        _ = rt.frame(at: 2.0 / 60.0)
        _ = rt.frame(at: 3.0 / 60.0)
        withKnownIssue("Swift gap (pre-existing): unmounting a dragged element does not deliver a cancelled .up via a fallback handler (upstream push_drag_gone)") {
            #expect(rt.state.ups == [CE(true, false)])
        }
    }

    @Test func touchDragDistinguishesEscapeFromTouchCancelAndScrollTakeover() {
        // 1. Touch drag cancelled by the system -> (true, false).
        var rt = Self.makeRuntime()
        rt.touch(id: 1, phase: .started, at: Vec2(50, 50), time: 0.0)
        rt.touch(id: 1, phase: .moved, at: Vec2(80, 50), time: 0.01)
        rt.touch(id: 1, phase: .cancelled, at: Vec2(80, 50), time: 0.02)
        _ = rt.frame(at: 1.0 / 60.0)
        #expect(rt.state.ups == [CE(true, false)])

        // 2. Touch drag cancelled by Escape -> (true, true).
        rt = Self.makeRuntime()
        rt.touch(id: 1, phase: .started, at: Vec2(50, 50), time: 0.0)
        rt.touch(id: 1, phase: .moved, at: Vec2(80, 50), time: 0.01)
        _ = rt.keyDown(Self.escape, at: 0.015)
        _ = rt.frame(at: 1.0 / 60.0)
        #expect(rt.state.ups == [CE(true, true)])
        rt.touch(id: 1, phase: .ended, at: Vec2(80, 50), time: 0.02)
        _ = rt.frame(at: 2.0 / 60.0)
        #expect(rt.state.ups == [CE(true, true)])

        // 3. Touch drag yielded to a vertical scroll pan -> (true, false).
        let srt = Runtime(state: [CE](), viewport: Vec2(200, 200)) { _, _ -> El<[CE]> in
            col().key("list").size(200, 200).scroll(stickBottom: false).children(
                (0..<20).map { i in
                    el().key("row\(i)").w(200).h(40)
                        .onDrag { ups, d, _ in
                            if d.phase == .up { ups.append(CE(d.cancelled(), d.escaped())) }
                        }
                        .touchDragAxis(true)
                }
            )
        }
        _ = srt.frame(at: 0)
        srt.touch(id: 2, phase: .started, at: Vec2(100, 120), time: 0.0)
        for i in 1...5 {
            srt.touch(id: 2, phase: .moved, at: Vec2(100 + Float(i), 120 - 15 * Float(i)), time: Double(i) * 0.01)
        }
        srt.touch(id: 2, phase: .ended, at: Vec2(105, 45), time: 0.06)
        _ = srt.frame(at: 1.0 / 60.0)
        #expect(srt.state == [CE(true, false)])
    }

    struct EdgeLog {
        var ups: [CE] = []
        var show = true
    }

    static func runEdge(_ end: (Runtime<EdgeLog>) -> Void) -> [CE] {
        let rt = Runtime(state: EdgeLog(), viewport: Vec2(200, 200)) { s, _ -> El<EdgeLog> in
            var root: El<EdgeLog> = col().size(200, 200)
            if s.show {
                root = root.child(
                    col().key("drawer").size(200, 200).onEdgeDrag(.left, width: 20) { s, d, _ in
                        if d.phase == .up { s.ups.append(CE(d.cancelled(), d.escaped())) }
                    }
                )
            }
            return root
        }
        _ = rt.frame(at: 0)
        rt.touch(id: 1, phase: .started, at: Vec2(5, 100), time: 0.0)
        rt.touch(id: 1, phase: .moved, at: Vec2(40, 100), time: 0.01)
        _ = rt.frame(at: 1.0 / 60.0)
        end(rt)
        _ = rt.frame(at: 2.0 / 60.0)
        return rt.state.ups
    }

    @Test func edgeDragDistinguishesEscapeFromOtherCancellationsAndNormalEnd() {
        #expect(Self.runEdge { $0.touch(id: 1, phase: .ended, at: Vec2(60, 100), time: 0.02) } == [CE(false, false)])
        #expect(Self.runEdge { _ = $0.keyDown(Self.escape, at: 0.02) } == [CE(true, true)])
        #expect(Self.runEdge { _ = $0.physicalKeyInput(physical: .escape, key: .escape, at: 0.02) } == [CE(true, true)])
        #expect(Self.runEdge { $0.touch(id: 1, phase: .cancelled, at: Vec2(40, 100), time: 0.02) } == [CE(true, false)])
        #expect(Self.runEdge { $0.cancelPointer(at: 0.02) } == [CE(true, false)])
        #expect(Self.runEdge { $0.windowFocus(false, at: 0.02) } == [CE(true, false)])
        withKnownIssue("Swift gap (pre-existing): unmounting an edge-drag element does not deliver a cancelled .up") {
            #expect(Self.runEdge {
                $0.update(at: 0.02) { s, _ in s.show = false }
                _ = $0.frame(at: 1.5 / 60.0)
            } == [CE(true, false)])
        }
    }

    @Test func escapeEndingSelectionDragDoesNotTaintEarlierCancelledDragInSameFrame() {
        let rt = Runtime(state: [CE](), viewport: Vec2(200, 200)) { _, _ -> El<[CE]> in
            col().size(200, 200)
                .child(el().key("box").size(200, 80).onDrag { ups, d, _ in
                    if d.phase == .up { ups.append(CE(d.cancelled(), d.escaped())) }
                })
                .child(text("selectable line for drag test").key("txt").selectable().size(200, 40))
        }
        _ = rt.frame(at: 0)
        // Cancel an onDrag via cancelPointer (escaped = false), then before the next frame start a
        // text selection drag and cancel it with Escape. The earlier Up must stay escaped = false.
        rt.pointerDown(at: Vec2(40, 40), at: 0.01)
        rt.pointerMove(to: Vec2(80, 40), at: 0.02)
        rt.cancelPointer(at: 0.03)
        rt.pointerDown(at: Vec2(20, 95), at: 0.5)
        rt.pointerMove(to: Vec2(100, 95), at: 0.51)
        _ = rt.keyDown(Self.escape, at: 0.52)
        _ = rt.frame(at: 1.0 / 60.0)
        #expect(rt.state == [CE(true, false)])
    }
}
