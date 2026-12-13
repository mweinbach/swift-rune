import Testing
@testable import Rune

@Suite("Windows UI Automation host focus")
struct WindowsAccessibilityFocusTests {
    @Test func focusRequiresBothHandlesAndAnActiveWindow() throws {
        typealias UIA = Win32UiaFocus
        for foreground in [0, 1, 2] {
            for focus in [0, 1, 2] {
                let sample = UIA.NativeFocus.fromHandles(hwnd: 1, foreground: foreground, focus: focus)
                let expected = foreground == 1 && focus == 1
                var state = UIA.HostFocus.unfocused
                let activate = try #require(UIA.focusEventForMessage(message: UIA.wmActivate, wparam: 2) { sample })
                #expect(UIA.step(state: &state, event: activate).array == (expected ? [.updateAdapter(true)] : []))
                #expect(UIA.step(state: &state, event: .setFocus(sample)).array.isEmpty)
                #expect(state.isFocused == expected)
                let minimized = try #require(UIA.focusEventForMessage(message: UIA.wmActivate, wparam: 0x10002) {
                    Issue.record("Minimization should clear focus without consulting the thread")
                    return sample
                })
                #expect(UIA.step(state: &state, event: minimized).array == (expected ? [.updateAdapter(false)] : []))
                #expect(state == .unfocused)
            }
        }
        #expect(!UIA.NativeFocus.fromHandles(hwnd: 0, foreground: 0, focus: 0).isFocused)
    }
}
