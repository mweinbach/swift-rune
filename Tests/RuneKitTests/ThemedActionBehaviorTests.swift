import Testing
@testable import Rune
@testable import RuneKit

@Suite("Themed action semantics")
struct ThemedActionBehaviorTests {
    private let kit = Kit.neutral(dark: false)

    private func send(_ key: Key, to runtime: Runtime<[String]>) {
        _ = runtime.keyDown(KeyEvent(key: key), at: runtime.currentTime)
        _ = runtime.keyUp(KeyEvent(key: key), at: runtime.currentTime)
        _ = runtime.frame(at: runtime.currentTime + 0.01)
    }

    @Test func ariaDisabledControlsCanBeTabbedButNeverPress() {
        let k = kit
        let button = Button<[String]>(key: "button", "Unavailable")
            .onPress { $0.append("button") }.ariaDisabled().pressOnReturn()
        let icon = IconButton<[String]>(key: "icon", svg: k.glyph.copy)
            .label("Copy").onPress { $0.append("icon") }.pressOnReturn().ariaDisabled()
        for control in [button.build(k), icon.build(k)] {
            #expect(control.focusable && !control.a11yDisabled)
            #expect(control._cold?.a11yAriaDisabled == true)
            #expect(control.handlers.onClick == nil)
            #expect(control.hoverBg == nil && control.pressBg == nil)
        }
        let disabled = button.disabled().build(k)
        #expect(disabled.a11yDisabled && !disabled.focusable)
        let runtime = Runtime<[String]>(state: [], viewport: Vec2(400, 200)) { _, _ in
            col().child(disabled.key("disabled")).child(button.build(k)).child(icon.build(k))
        }
        _ = runtime.frame(at: 0)
        for key in ["button", "icon"] {
            send(.tab, to: runtime)
            #expect(runtime.focusedKey == key)
            send(.enter, to: runtime)
            send(.text(" "), to: runtime)
            #expect(runtime.state.isEmpty)
        }
    }

    @Test func returnAndSpaceActivateTextIconAndToggle() {
        let k = kit
        let runtime = Runtime<[String]>(state: [], viewport: Vec2(400, 200)) { _, _ in
            let label = Button<[String]>(key: "label", "Open").onPress { $0.append("label") }
            let icon = IconButton<[String]>(key: "icon", svg: k.glyph.copy)
                .label("Copy").onPress { $0.append("icon") }
            let toggle = Button<[String]>(key: "toggle", "Pin").pressed(false)
                .onPress { $0.append("toggle") }
            return col()
                .child(label.ariaDisabled().ariaDisabled(false).pressOnReturn().build(k))
                .child(icon.pressOnReturn().build(k))
                .child(toggle.pressOnReturn().build(k))
                .child(Button<[String]>(key: "default", "Cancel").onPress { $0.append("default") }.build(k))
        }
        _ = runtime.frame(at: 0)
        var expected: [String] = []
        for token in ["label", "icon", "toggle", "default"] {
            send(.tab, to: runtime)
            #expect(runtime.focusedKey == token)
            send(.enter, to: runtime)
            if token != "default" { expected.append(token) }
            #expect(runtime.state == expected)
            send(.text(" "), to: runtime)
            expected.append(token)
            #expect(runtime.state == expected)
        }
    }
}
