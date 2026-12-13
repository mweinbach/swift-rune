import Rune
import RuneIOSHello
import Testing

@Suite("iOS hello application")
struct IOSHelloTests {
    private func makeRuntime(focusNote: Bool = false) -> Runtime<IOSHelloState> {
        Runtime(state: IOSHelloState(focusNote: focusNote), viewport: Vec2(393, 852),
                pixelScale: 3, systemDark: true, view: iosHelloView)
    }

    @Test func safeAreaKeyboardAndLightSwitch() throws {
        let rt = makeRuntime()
        rt.setSafeArea(top: 59, bottom: 34)
        _ = rt.frame(at: 0)
        let resting = try #require(rt.find("switch"))
        rt.setKeyboardInset(310)
        _ = rt.frame(at: 0.1)
        let raised = try #require(rt.find("switch"))
        // Keyboard overlap already includes the bottom safe area.
        #expect(abs(resting.y - raised.y - (310 - 34) / 2) < 1)
        rt.pointerDown(at: raised, at: 0.11)
        rt.pointerUp(at: raised, at: 0.12)
        _ = rt.frame(at: 0.13)
        #expect(rt.state.on)
        #expect(rt.state.taps == 1)
        rt.setSystemDark(false)
        _ = rt.frame(at: 0.15)
        #expect(!rt.systemDark)
        #expect(rt.state.on)
    }

    @Test func initialFocusAndNoteEditing() {
        let rt = makeRuntime(focusNote: true)
        _ = rt.frame(at: 0)
        _ = rt.frame(at: 0.016)
        #expect(rt.focusedKey == "note")
        #expect(!rt.state.focusNote)
        _ = rt.keyDown(KeyEvent(key: .text("Rune")), at: 0.02)
        _ = rt.frame(at: 0.032)
        #expect(rt.state.note.text == "Rune")
    }

    @Test func focusFlagUsesTheNativeHostConvention() {
        #expect(!IOSHelloState.fromEnvironment([:]).focusNote)
        #expect(!IOSHelloState.fromEnvironment(["RUNE_IOS_HELLO_FOCUS": ""]).focusNote)
        #expect(!IOSHelloState.fromEnvironment(["RUNE_IOS_HELLO_FOCUS": "0"]).focusNote)
        #expect(IOSHelloState.fromEnvironment(["RUNE_IOS_HELLO_FOCUS": "1"]).focusNote)
        #expect(RuneIOSHello.app(state: IOSHelloState()).headlessRuntime().state == IOSHelloState())
    }
}
