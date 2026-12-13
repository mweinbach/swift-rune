#if os(Windows)
import CRuneWin32

/// STA subscription owned by a single desktop window. A first tap may
/// precede startup hooks and a missing framework must only be tried once.
@MainActor
final class WindowsInputPane {
    private var subscription: OpaquePointer?
    private var initialized = false
    private var closed = false

    func install(_ window: OpaquePointer) {
        guard !closed else { return }
        guard !initialized else {
            LaunchMarks.spanNote("startup.hook.input_pane", "present")
            return
        }
        initialized = true
        let native = LaunchMarks.timed(("startup.hook.input_pane.begin", "startup.hook.input_pane.end")) {
            rune_win_input_pane_open(rune_win_hwnd(window))
        }
        if closed { rune_win_input_pane_close(native); return }
        subscription = native
        LaunchMarks.spanNote("startup.hook.input_pane", native == nil ? "failed" : "installed")
    }

    func close<State>(_ runtime: Runtime<State>) {
        guard !closed else { return }
        closed = true
        let native = subscription
        subscription = nil
        rune_win_input_pane_close(native)
        if native != nil { runtime.setKeyboardInset(0) }
    }

    func takeWake() -> Bool { rune_win_input_pane_take_wake(subscription) != 0 }
    func hardwareKey() { rune_win_input_pane_hardware_key(subscription) }
    func tabletMode() { rune_win_input_pane_tablet_mode(subscription) }

    func syncInset<State>(_ runtime: Runtime<State>) {
        guard let subscription else { return }
        let inset = rune_win_input_pane_inset(subscription, runtime.windowScale())
        if inset != runtime.keyboardInset() { runtime.setKeyboardInset(inset) }
    }

    func syncFocus<State>(_ runtime: Runtime<State>, window: OpaquePointer) -> Bool {
        guard !closed else { return false }
        let tap = runtime.takeFieldTap()
        if tap && !initialized { install(window) }
        guard let subscription else { return false }
        let editable = runtime.mobileEditableField().map { $0.mode != .none } ?? false
        let inset = rune_win_input_pane_focus(subscription, runtime.windowFocused ? 1 : 0,
                                              editable ? 1 : 0, tap ? 1 : 0, runtime.windowScale())
        guard !closed, inset >= 0, inset != runtime.keyboardInset() else { return false }
        runtime.setKeyboardInset(inset)
        return true
    }
}
#endif
