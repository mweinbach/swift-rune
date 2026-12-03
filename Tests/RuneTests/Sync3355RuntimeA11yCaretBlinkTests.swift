import Foundation
import Testing
@testable import Rune

/// Caret blinking in shown `KeyPolicy::None` (non-activating) overlays (upstream bf6616fc3,
/// `overlay/lifetime_tests.rs`). The overlay host sets `Runtime.nonactivatingOverlay` from its key
/// policy; these tests drive the runtime directly as the overlay would.
@Suite
struct Sync3355RuntimeA11yCaretBlinkTests {
    private static let caretColor = Color(r: 1, g: 0, b: 0, a: 1)

    struct S {
        var edit = TextEdit("hi")
        var allowBlink = true
    }

    private static func makeRuntime() -> Runtime<S> {
        Runtime<S>(state: S(), viewport: Vec2(200, 40)) { s, _ in
            el().size(200, 40).children([
                textInput(key: "field", \S.edit)
                    .label("field")
                    .size(200, 40)
                    .autofocus(true)
                    .caretBlink(s.allowBlink)
                    .caretColor(caretColor),
            ])
        }
    }

    private static func near(_ a: Double?, _ b: Double) -> Bool {
        guard let a else { return false }
        return abs(a - b) < 1e-6
    }

    /// A shown non-activating overlay never takes OS window focus, yet a focused `textInput` inside
    /// it must blink at the platform rate while visible, reset on external state updates, and stop
    /// waking when hidden, occluded, idle-timed-out, or opted out.
    @Test func nonActivatingOverlayCaretBlinksWhileShownAndStopsWhenHidden() {
        let rt = Self.makeRuntime()
        rt.nonactivatingOverlay = true
        rt.setSystemCaretBlink((0.5, 0.5))

        // 1. Hidden / prewarmed before reveal: solid caret, zero wakes.
        rt.setLiveVisible(false)
        _ = rt.renderFrame(at: 0.0)
        #expect(rt.caretBlinkMachine.isVisible, "prewarmed overlay still paints caret")
        #expect(rt.caretBlinkWakeDeadline() == nil, "hidden KeyPolicy::None overlay schedules zero blink wakes")

        // 2. Shown without any OS window focus event: blinks with zero view commits.
        rt.setLiveVisible(true)
        _ = rt.renderFrame(at: 0.0)
        let commitsAtShow = rt.viewCommitCount
        #expect(rt.caretBlinkMachine.isVisible, "caret starts visible on show")
        #expect(Self.near(rt.caretBlinkWakeDeadline(), 0.5), "blink wake armed")

        _ = rt.renderFrame(at: 0.5)
        #expect(!rt.caretBlinkMachine.isVisible, "caret hides after on period")
        #expect(Self.near(rt.caretBlinkWakeDeadline(), 1.0), "next wake armed")
        #expect(rt.viewCommitCount == commitsAtShow, "blink toggle must not re-run the view")

        _ = rt.renderFrame(at: 1.0)
        #expect(rt.caretBlinkMachine.isVisible, "caret reappears after off period")
        #expect(Self.near(rt.caretBlinkWakeDeadline(), 1.5), "next wake armed")
        #expect(rt.viewCommitCount == commitsAtShow, "blink cycle must not re-run the view")

        // 3. A spurious window blur on a KeyPolicy::None overlay neither hides the caret nor stops blinking.
        rt.dispatchFocus(false, at: 1.0)
        #expect(!rt.windowFocused)
        #expect(rt.caretWindowFocused, "KeyPolicy::None keeps drawing its caret while blurred")
        _ = rt.renderFrame(at: 1.0)
        #expect(rt.caretBlinkMachine.isVisible, "KeyPolicy::None keeps caret when the window is blurred")
        #expect(rt.caretBlinkWakeDeadline() != nil)
        _ = rt.renderFrame(at: 1.5)
        #expect(!rt.caretBlinkMachine.isVisible, "KeyPolicy::None still blinks off when blurred")

        // 4. An external edit while hidden immediately restores the caret for a full on period.
        rt.update(at: 1.6) { s, _ in s.edit = TextEdit("hi!") }
        _ = rt.renderFrame(at: 1.6)
        #expect(rt.caretBlinkMachine.isVisible, "external edit resets hidden caret to visible")
        #expect(Self.near(rt.caretBlinkWakeDeadline(), 2.1), "wake reset")

        // 5. Losing live visibility clears wakes immediately; resuming restarts from visible.
        _ = rt.renderFrame(at: 2.1)
        #expect(!rt.caretBlinkMachine.isVisible)
        rt.setLiveVisible(false)
        #expect(rt.caretBlinkWakeDeadline() == nil, "occluded/hidden overlay clears blink wakes")
        #expect(rt.caretBlinkMachine.isVisible, "hiding rests the caret solid")
        rt.setLiveVisible(true)
        _ = rt.renderFrame(at: 2.2)
        #expect(rt.caretBlinkMachine.isVisible, "resumed overlay restarts caret visible")
        #expect(Self.near(rt.caretBlinkWakeDeadline(), 2.7), "wake re-armed")

        // 6. Idle cutoff rests solid; hiding and re-showing restarts a fresh blink cycle.
        _ = rt.renderFrame(at: 70.0)
        #expect(rt.caretBlinkMachine.isVisible, "rests solid after 60 s idle")
        #expect(rt.caretBlinkWakeDeadline() == nil, "zero wakes once resting")
        rt.setLiveVisible(false)
        rt.setLiveVisible(true)
        _ = rt.renderFrame(at: 70.0)
        #expect(rt.caretBlinkMachine.isVisible)
        #expect(Self.near(rt.caretBlinkWakeDeadline(), 70.5), "show restarts blink")

        // 7. OS blink disabled and caretBlink(false) keep the caret solid with zero wakes.
        rt.setSystemCaretBlink(nil)
        _ = rt.renderFrame(at: 70.5)
        #expect(rt.caretBlinkMachine.isVisible)
        #expect(rt.caretBlinkWakeDeadline() == nil, "OS blink disabled schedules zero wakes")
        rt.setSystemCaretBlink((0.5, 0.5))
        _ = rt.renderFrame(at: 70.5)
        #expect(rt.caretBlinkWakeDeadline() != nil)

        rt.update(at: 71.0) { s, _ in s.allowBlink = false }
        _ = rt.renderFrame(at: 71.0)
        #expect(rt.caretBlinkMachine.isVisible)
        #expect(rt.caretBlinkWakeDeadline() == nil, "caretBlink(false) schedules zero wakes")
    }

    /// Key-taking overlays (and regular windows) keep gating caret blinking on native window focus.
    @Test func keyTakingOverlaysStillGateCaretBlinkOnWindowFocus() {
        let rt = Self.makeRuntime()
        #expect(!rt.nonactivatingOverlay)
        rt.setSystemCaretBlink((0.5, 0.5))

        // Unfocused (no focus event yet): solid caret, zero blink wakes.
        _ = rt.renderFrame(at: 0.0)
        #expect(rt.caretBlinkMachine.isVisible, "solid before focus")
        #expect(rt.caretBlinkWakeDeadline() == nil, "zero blink wakes before window focus")
        _ = rt.renderFrame(at: 0.5)
        #expect(rt.caretBlinkMachine.isVisible, "stays solid without focus")

        // Focused: blinks normally.
        rt.dispatchFocus(true, at: 1.0)
        _ = rt.renderFrame(at: 1.0)
        #expect(rt.caretBlinkMachine.isVisible, "visible on focus")
        #expect(rt.caretBlinkWakeDeadline() != nil, "blink wake armed on focus")
        _ = rt.renderFrame(at: 1.5)
        #expect(!rt.caretBlinkMachine.isVisible, "blinks off when focused")
        _ = rt.renderFrame(at: 2.0)
        #expect(rt.caretBlinkMachine.isVisible, "blinks back on when focused")

        // Blurred: hides the caret, zero wakes.
        rt.dispatchFocus(false, at: 2.0)
        #expect(!rt.caretWindowFocused, "blurred key-taking window draws no caret")
        _ = rt.renderFrame(at: 2.0)
        #expect(rt.caretBlinkWakeDeadline() == nil, "blurred overlay schedules zero wakes")
    }
}
