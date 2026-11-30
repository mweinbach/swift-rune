import Testing
@testable import Rune
@testable import RuneKit

/// Integration tests for window-wide `Cx.pressOnReturn()` across RuneKit buttons,
/// titlebar controls, dialogs, and popovers (`crates/rune-kit/tests/integration/press_on_return.rs`, #2923).
@Suite("Press on Return Integration (#2923)")
@MainActor
struct PressOnReturnTests {
    private struct State {
        var windowReturn: Bool = false
        var btnPresses: Int = 0
        var iconPresses: Int = 0
        var nonFocusablePresses: Int = 0
        var headerActions: [String] = []
        var dialogOpen: Bool = false
        var dialogCloseDisabled: Bool = false
        var dialogCloses: Int = 0
        var dialogDefaults: Int = 0
        var popoverOpen: Bool = false
        var popoverCloses: Int = 0
    }

    private static func view(_ s: State, _ cx: inout Cx<State>) -> El<State> {
        if s.windowReturn {
            cx.pressOnReturn()
        }
        let k = Kit.neutral(dark: true)
        var layer: [El<State>] = []

        let trailingControls: El<State> = row()
            .gap(4.0)
            .itemsCenter()
            .child(
                IconButton<State>(key: "header-minimize", svg: k.glyph.close)
                    .label("Minimize")
                    .onPress { $0.headerActions.append("header-minimize") }
                    .build(k)
                    .key("header-minimize")
            )
            .child(
                IconButton<State>(key: "header-maximize", svg: k.glyph.close)
                    .label("Maximize")
                    .onPress { $0.headerActions.append("header-maximize") }
                    .build(k)
                    .key("header-maximize")
            )
            .child(
                IconButton<State>(key: "header-close", svg: k.glyph.close)
                    .label("Close")
                    .onPress { $0.headerActions.append("header-close") }
                    .build(k)
                    .key("header-close")
            )

        let titlebar = WindowTitlebar<State>.fromInsets(cx.chromeInsets())
            .trailing(trailingControls)
            .build(k)

        let popTrigger = Button<State>("Details")
            .onPress { $0.popoverOpen = true }
            .build(k)
            .key("popover-trigger")
        let pop = Popover<State>("details")
            .title("Details")
            .trigger(popTrigger)
            .open(s.popoverOpen)
            .onClose { st in
                st.popoverOpen = false
                st.popoverCloses += 1
            }
            .child(text("Popover body"))
            .build(kit: k, layer: &layer, cx: cx)

        let body: El<State> = col()
            .wFull()
            .hFull()
            .gap(8.0)
            .child(titlebar)
            .child(
                Button<State>("Save")
                    .onPress { $0.btnPresses += 1 }
                    .build(k)
                    .key("kit-btn")
            )
            .child(
                IconButton<State>(svg: k.glyph.close)
                    .label("Dismiss")
                    .onPress { $0.iconPresses += 1 }
                    .build(k)
                    .key("kit-icon")
            )
            .child(
                el()
                    .key("non-focusable")
                    .role(.button)
                    .label("Click only")
                    .size(80.0, 24.0)
                    .focusable(false)
                    .onClick { $0.nonFocusablePresses += 1 }
            )
            .child(pop)

        Dialog<State>("confirm", "Confirm")
            .open(s.dialogOpen)
            .closeDisabled(s.dialogCloseDisabled)
            .onClose { st in
                st.dialogOpen = false
                st.dialogCloses += 1
            }
            .child(el().key("dialog-note").size(100.0, 20.0).focusable(true))
            .child(
                Button<State>("Confirm")
                    .onPress { $0.dialogDefaults += 1 }
                    .build(k)
                    .key("dialog-ok")
                    .defaultButton()
            )
            .build(kit: k, layer: &layer)

        return RuneKit.root(body, layer)
    }

    private static func sendKey(_ rt: Runtime<State>, _ key: Key, clock: inout Double) {
        clock += 0.016
        _ = rt.keyDown(KeyEvent(key: key, mods: .none), at: clock)
        for _ in 0..<5 {
            clock += 0.016
            _ = rt.frame(at: clock)
        }
    }

    private static func stepFrames(_ rt: Runtime<State>, count: Int = 5, clock: inout Double) {
        for _ in 0..<count {
            clock += 0.016
            _ = rt.frame(at: clock)
        }
    }

    private static func focusedKey(_ rt: Runtime<State>) -> String? {
        rt.elements().first(where: { $0.focused })?.key
    }

    @Test("Cx.pressOnReturn activates kit buttons, dialog, and popover close")
    func cxPressOnReturnActivatesKitButtonsDialogAndPopoverClose() {
        var clock = 0.0
        let rt = Runtime<State>(
            state: State(),
            viewport: Vec2(480.0, 360.0),
            pixelScale: 1.0,
            systemDark: true,
            view: Self.view
        )
        clock += 0.016
        _ = rt.frame(at: clock)

        // Default off: kit Button and IconButton ignore Return and activate on Space.
        rt.update(at: clock) { _, tx in tx.focus("kit-btn", focusVisible: true) }
        clock += 0.016
        _ = rt.frame(at: clock)
        Self.sendKey(rt, .enter, clock: &clock)
        #expect(rt.state.btnPresses == 0)
        Self.sendKey(rt, .text(" "), clock: &clock)
        #expect(rt.state.btnPresses == 1)

        rt.update(at: clock) { _, tx in tx.focus("kit-icon", focusVisible: true) }
        clock += 0.016
        _ = rt.frame(at: clock)
        Self.sendKey(rt, .enter, clock: &clock)
        #expect(rt.state.iconPresses == 0)

        // Default off: Dialog internal close IconButton ignores Return, closes on Space.
        rt.update(at: clock) { s, _ in s.dialogOpen = true }
        Self.stepFrames(rt, clock: &clock)
        rt.update(at: clock) { _, tx in tx.focus("close", focusVisible: true) }
        clock += 0.016
        _ = rt.frame(at: clock)
        #expect(Self.focusedKey(rt) == "close")
        Self.sendKey(rt, .enter, clock: &clock)
        #expect(rt.state.dialogOpen, "without Cx.pressOnReturn, Return routes to defaultButton")
        #expect(rt.state.dialogDefaults == 1)
        #expect(rt.state.dialogCloses == 0)
        Self.sendKey(rt, .text(" "), clock: &clock)
        #expect(!rt.state.dialogOpen)
        #expect(rt.state.dialogCloses == 1)

        // Enable window-wide Cx.pressOnReturn() without Cx.webFocus().
        rt.update(at: clock) { s, _ in s.windowReturn = true }
        Self.stepFrames(rt, clock: &clock)

        // Kit Button, IconButton, and WindowTitlebar caption buttons activate on Return.
        rt.update(at: clock) { _, tx in tx.focus("kit-btn", focusVisible: true) }
        clock += 0.016
        _ = rt.frame(at: clock)
        Self.sendKey(rt, .enter, clock: &clock)
        #expect(rt.state.btnPresses == 2)

        rt.update(at: clock) { _, tx in tx.focus("kit-icon", focusVisible: true) }
        clock += 0.016
        _ = rt.frame(at: clock)
        Self.sendKey(rt, .enter, clock: &clock)
        #expect(rt.state.iconPresses == 1)

        for key in ["header-minimize", "header-maximize", "header-close"] {
            rt.update(at: clock) { _, tx in tx.focus(key, focusVisible: true) }
            clock += 0.016
            _ = rt.frame(at: clock)
            Self.sendKey(rt, .enter, clock: &clock)
        }
        #expect(rt.state.headerActions == ["header-minimize", "header-maximize", "header-close"])

        // Non-focusable onClick element stays unfocusable (not converted into a webFocus Tab stop).
        rt.update(at: clock) { _, tx in tx.focus("non-focusable", focusVisible: true) }
        clock += 0.016
        _ = rt.frame(at: clock)
        #expect(Self.focusedKey(rt) != "non-focusable")

        // Dialog internal close IconButton activates on Return and preempts dialog's defaultButton.
        rt.update(at: clock) { s, _ in s.dialogOpen = true }
        Self.stepFrames(rt, clock: &clock)
        rt.update(at: clock) { _, tx in tx.focus("dialog-note", focusVisible: true) }
        clock += 0.016
        _ = rt.frame(at: clock)
        Self.sendKey(rt, .enter, clock: &clock)
        #expect(rt.state.dialogOpen, "Return on non-pressable focused control still fires defaultButton")
        #expect(rt.state.dialogDefaults == 2)

        rt.update(at: clock) { _, tx in tx.focus("close", focusVisible: true) }
        clock += 0.016
        _ = rt.frame(at: clock)
        #expect(Self.focusedKey(rt) == "close")
        Self.sendKey(rt, .enter, clock: &clock)
        #expect(!rt.state.dialogOpen, "Dialog internal close button closes on Return under Cx.pressOnReturn")
        #expect(rt.state.dialogCloses == 2)
        #expect(rt.state.dialogDefaults == 2, "focused close button preempted dialog defaultButton")

        // Disabled Dialog close button remains unfocusable and does not close on Return.
        rt.update(at: clock) { s, _ in
            s.dialogOpen = true
            s.dialogCloseDisabled = true
        }
        Self.stepFrames(rt, clock: &clock)
        rt.update(at: clock) { _, tx in tx.focus("close", focusVisible: true) }
        clock += 0.016
        _ = rt.frame(at: clock)
        #expect(Self.focusedKey(rt) != "close")
        rt.update(at: clock) { s, _ in
            s.dialogOpen = false
            s.dialogCloseDisabled = false
        }
        Self.stepFrames(rt, clock: &clock)

        // Popover internal close IconButton activates on Return and restores focus to trigger.
        rt.update(at: clock) { s, _ in s.popoverOpen = true }
        Self.stepFrames(rt, clock: &clock)
        rt.update(at: clock) { _, tx in tx.focus("close", focusVisible: true) }
        clock += 0.016
        _ = rt.frame(at: clock)
        #expect(Self.focusedKey(rt) == "close")
        Self.sendKey(rt, .enter, clock: &clock)
        #expect(!rt.state.popoverOpen, "Popover internal close button closes on Return under Cx.pressOnReturn")
        #expect(rt.state.popoverCloses == 1)
        #expect(Self.focusedKey(rt) == "popover-trigger")
    }
}
