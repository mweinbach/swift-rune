import Testing
@testable import Rune

@MainActor
@Suite("Window close keys, assistive presses and user vetoes")
struct WindowCloseChordTests {
    private enum Claim { case physical, logical, neither }
    private struct State {
        var claim: Claim
        var seen: [KeyFallback?] = []
        var events: [String] = []
        var deferring = false
    }

    private func runtime(_ claim: Claim) -> Runtime<State> {
        let runtime = Runtime(state: State(claim: claim), viewport: Vec2(260, 128)) { state, _ in
            el().key(state.deferring ? "save-prompt" : "document").size(100, 75)
                .focusable().autofocus()
                .onPhysicalInput { state, event, tx in
                    guard case .key = event else { return false }
                    state.seen.append(tx.keyFallback())
                    return state.claim == .physical
                }
                .onKey { state, _, _ in
                    guard state.claim == .logical else { return false }
                    state.events.append("logical")
                    return true
                }
        }
        runtime.onClose = { state, _ in state.events.append("close"); return true }
        _ = runtime.frame(at: 0)
        return runtime
    }

    private func deferClose(_ state: inout State, _ tx: inout Tx) -> CloseResponse {
        state.events.append("request")
        state.deferring = true
        tx.setWindowTitle("Save before closing")
        return .defer
    }

    @Test func anAltF4ClaimDoesNotDisableLaterNativeCloses() {
        for claim in [Claim.physical, .logical] {
            let runtime = runtime(claim)
            let keyboard = Win32Keyboard()
            let taken = keyboard.key(vk: 0x73, scan: 0x3e, down: true, repeated: false,
                                     mods: Mods(alt: true), altGr: false, to: runtime, at: 0.1)
            #expect(taken)
            #expect(runtime.state.seen == [.close])
            #expect(runtime.state.events == (claim == .logical ? ["logical"] : []))
            #expect(runtime.takeNativeShellAction() == .none)

            let closed = runtime.requestNativeClose(fromUser: true, hook: { state, _ in
                state.events.append("request")
                return .close
            }, at: 0.2)
            #expect(closed)
            #expect(runtime.state.events.suffix(2) == ["request", "close"])
        }
    }

    @Test func unclaimedAltF4IsAUserRequestOnlyOnTheInitialPress() {
        let runtime = runtime(.neither)
        let keyboard = Win32Keyboard()
        func send(_ mods: Mods = Mods(alt: true), down: Bool = true,
                  repeated: Bool = false, closable: Bool = true) {
            _ = keyboard.key(vk: 0x73, scan: 0x3e, down: down, repeated: repeated, mods: mods,
                             altGr: false, closable: closable, to: runtime, at: 0.1)
        }
        send(repeated: true)
        send(down: false)
        send(closable: false)
        send(Mods(shift: true, alt: true))
        send(Mods(ctrl: true, alt: true))
        #expect(runtime.state.seen == [nil, nil, nil, nil, nil])
        #expect(runtime.takeNativeShellAction() == .none)
        send()
        #expect(runtime.takeNativeShellAction() == .userClose)
        #expect(runtime.takeNativeShellAction() == .none)
        #expect(!runtime.requestNativeClose(fromUser: true, hook: deferClose, at: 0.2))
        _ = runtime.frame(at: 0.25)
        #expect(runtime.element(byKey: "save-prompt") != nil)
        #expect(runtime.windowTitle == "Save before closing")
        #expect(runtime.state.events == ["request"])
        #expect(runtime.requestNativeClose(fromUser: false, hook: deferClose, at: 0.3))
        #expect(runtime.state.events == ["request", "close"])
    }

    @Test func unclaimedCommandWAndAccessibleCaptionCloseUseTheSameVeto() {
        for caption in [true, false] {
            let runtime = runtime(.neither)
            if caption {
                runtime.syncWindowsCaption(TitlebarCaption(height: 30))
                _ = runtime.frame(at: 0.1)
                #expect(runtime.accessibilityAction("rune-caption-close", .press))
            } else {
                let mods = Mods(cmd: true)
                let press = PhysicalInput.key(key: .keyW, mods: mods, pressed: true, repeat: false)
                let event = KeyEvent(key: .command("w"), mods: mods)
                #expect(runtime.physicalKeyInputWithFallback(
                    press, key: event, base: "w", fallback: .close, at: 0.1))
            }
            #expect(runtime.takeNativeShellAction() == .userClose)
            #expect(!runtime.requestNativeClose(fromUser: true, hook: deferClose, at: 0.2))
            #expect(runtime.state.events == ["request"])
            #expect(runtime.windowTitle == "Save before closing")
        }
    }
}
