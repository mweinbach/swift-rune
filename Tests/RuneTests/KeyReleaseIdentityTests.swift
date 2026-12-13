import Testing
@testable import Rune
import RuneMotion

@Suite("Held keys and input method releases")
struct KeyReleaseIdentityTests {
    @Test func overlappingPressesKeepTheirOwnFocusAcrossRepeatsAndShift() {
        var keys = KeyReleases()
        keys.down(composing: false, imeConsumed: false, repeat: false,
                  physical: .keyA, logical: .text("a")) { "first" }
        keys.down(composing: false, imeConsumed: false, repeat: true,
                  physical: .keyA, logical: .text("A")) { "other" }
        keys.down(composing: false, imeConsumed: false, repeat: false,
                  physical: .keyB, logical: .text("b")) { "second" }

        let swallowed = keys.eat(composing: true, physical: .keyA, logical: .text("A"))
        let first = keys.route(physical: .keyA, logical: .text("A"))
        let second = keys.route(physical: .keyB, logical: .text("b"))
        let alreadyReleased = keys.route(physical: .keyA, logical: .text("a"))
        #expect(!swallowed)
        #expect(first == "first")
        #expect(second == "second")
        #expect(alreadyReleased == nil)
    }

    @Test func syntheticKeysAndPhysicalOnlyComposition() {
        var keys = KeyReleases()
        keys.down(composing: false, imeConsumed: false, repeat: false,
                  physical: nil, logical: .f(9)) { "ptt" }
        keys.down(composing: false, imeConsumed: false, repeat: false,
                  physical: .keyN, logical: nil) { "field" }
        let ime = keys.eat(composing: true, physical: .keyN, logical: .text("n"))
        #expect(ime)
        keys.down(composing: true, imeConsumed: true, repeat: false,
                  physical: .keyA, logical: nil) { "field" }
        keys.releaseUnrouted(composing: true, physical: .keyA, logical: .text("A"))
        let stale = keys.eat(composing: false, physical: .keyA, logical: .text("a"))
        #expect(!stale)
        let held = keys.route(physical: .f9, logical: .f(9))
        #expect(held == "ptt")
    }

    @Test func imeSuppressionIsPerKeyAndExpiresOnNextNormalPress() {
        var keys = KeyReleases()
        keys.down(composing: true, imeConsumed: true, repeat: false,
                  physical: .enter, logical: .enter) { "field" }
        keys.down(composing: true, imeConsumed: true, repeat: false,
                  physical: .escape, logical: .escape) { "field" }
        let consumed = keys.eat(composing: false, physical: .enter, logical: .enter)
        let second = keys.eat(composing: false, physical: .enter, logical: .enter)
        #expect(consumed && !second)
        keys.down(composing: false, imeConsumed: false, repeat: false,
                  physical: .keyA, logical: .text("a")) { "field" }
        let stale = keys.eat(composing: false, physical: .escape, logical: .escape)
        #expect(!stale)
        keys.imeTookKey()
        let space = keys.eat(composing: false, physical: .space, logical: .text(" "))
        let again = keys.eat(composing: false, physical: .space, logical: .text(" "))
        #expect(space && !again)
        keys.down(composing: true, imeConsumed: true, repeat: false,
                  physical: .enter, logical: .enter) { "field" }
        keys.clearImeEat()
        let cleared = keys.eat(composing: false, physical: .enter, logical: .enter)
        let retained = keys.route(physical: .keyA, logical: .text("a"))
        #expect(!cleared && retained == "field")
        keys.down(composing: false, imeConsumed: false, repeat: false,
                  physical: .keyA, logical: .text("a")) { "field" }
        keys.imeTookKey()
        keys.lost()
        let lost = keys.eat(composing: false, physical: .keyA, logical: .text("a"))
        let target = keys.route(physical: .keyA, logical: .text("a"))
        #expect(!lost && target == nil)
    }

    private struct Editor {
        var edit = TextEdit()
        var downs: [Key] = []
        var ups: [Key] = []
        var ancestor: [Key] = []
        var swallow = false
    }

    @MainActor private func focused() -> Runtime<Editor> {
        let rt = Runtime<Editor>(state: Editor(), viewport: Vec2(240, 80)) { _, _ in
            el().wFull().hFull()
                .onKeyUp { state, ev, _ in
                    state.ancestor.append(ev.key)
                    return true
                }
                .child(textInput(key: "editor", \Editor.edit).size(200, 40)
                    .onPhysicalInput { state, ev, _ in
                        if case .key(_, _, false, _, _, _) = ev { return state.swallow }
                        return false
                    }
                    .onInputKey { state, ev, _ in
                        state.downs.append(ev.key)
                        if case .f = ev.key { return true }
                        return ev.key == .pageDown
                    }
                    .onKeyUp { state, ev, _ in
                        state.ups.append(ev.key)
                        return false
                    })
        }
        _ = rt.frame(at: 0)
        rt.update { _, tx in tx.focus("editor") }
        _ = rt.frame(at: 0.001)
        return rt
    }

    @MainActor private func send(_ rt: Runtime<Editor>, _ code: PhysicalKeyCode, _ key: Key?, down: Bool) {
        _ = rt.physicalWithFallback(.key(key: code, mods: .none, pressed: down, repeat: false),
                                    fallbackKey: key.map { KeyEvent(key: $0) }, at: 0.01)
        _ = rt.frame(at: 0.01)
    }

    @MainActor private func preedit(_ rt: Runtime<Editor>, _ s: String) {
        let preedit = ImePreedit(text: s, cursorUTF8: s.isEmpty ? nil : 0..<s.utf8.count)
        _ = rt.ime(.preedit(preedit), at: 0.01)
        _ = rt.frame(at: 0.01)
    }

    @Test(arguments: [false, true])
    @MainActor func unrelatedReleasesBubbleDuringPreedit(_ downBeforeIme: Bool) {
        let rt = focused()
        if downBeforeIme { send(rt, .f9, .f(9), down: true) }
        preedit(rt, "ni")
        #expect(rt.state.edit.preedit != nil)
        if !downBeforeIme { send(rt, .f9, .f(9), down: true) }
        send(rt, .f9, .f(9), down: false)
        send(rt, .keyI, .text("i"), down: false)
        _ = rt.keyDown(KeyEvent(key: .pageDown), at: 0.01)
        #expect(rt.keyUp(KeyEvent(key: .pageDown), at: 0.01))
        #expect(rt.state.downs == [.f(9), .pageDown])
        #expect(rt.state.ups == [.f(9), .pageDown])
        #expect(rt.state.ancestor == rt.state.ups)
        preedit(rt, "")
        _ = rt.ime(.commit("你"), at: 0.01)
        send(rt, .space, .text(" "), down: false)
        #expect(rt.state.edit.text == "你")
        #expect(rt.state.ups == [.f(9), .pageDown])
    }

    @Test @MainActor func consumedKeysStaySuppressedAfterCommit() {
        let rt = focused()
        send(rt, .f9, .f(9), down: true)
        preedit(rt, "ni")
        send(rt, .keyN, nil, down: true)
        send(rt, .enter, .enter, down: true)
        send(rt, .escape, .escape, down: true)
        #expect(rt.state.downs == [.f(9)])
        send(rt, .f9, .f(9), down: false)
        _ = rt.ime(.commit("你"), at: 0.01)
        send(rt, .keyN, .text("n"), down: false)
        send(rt, .enter, .enter, down: false)
        send(rt, .escape, .escape, down: false)
        #expect(rt.state.edit.text == "你")
        #expect(rt.state.ups == [.f(9)])
    }

    @Test @MainActor func cancelAndFinishPreserveOnlyOutstandingPresses() {
        let rt = focused()
        preedit(rt, "ka")
        _ = rt.keyDown(KeyEvent(key: .escape), at: 0.01)
        preedit(rt, "")
        #expect(!rt.keyUp(KeyEvent(key: .escape), at: 0.01))
        #expect(rt.keyUp(KeyEvent(key: .f(10)), at: 0.01))
        send(rt, .f9, .f(9), down: true)
        preedit(rt, "ni")
        preedit(rt, "")
        _ = rt.ime(.commit("你"), at: 0.01)
        send(rt, .f9, .f(9), down: false)
        send(rt, .space, .text(" "), down: false)
        send(rt, .keyX, .text("x"), down: false)
        #expect(rt.state.ups == [.f(10), .f(9), .text("x")])
        send(rt, .f9, .f(9), down: true)
        preedit(rt, "hao")
        _ = rt.finishComposition(at: 0.01)
        send(rt, .keyO, .text("o"), down: false)
        send(rt, .f9, .f(9), down: false)
        #expect(rt.state.edit.text == "你hao")
        #expect(rt.state.ups.suffix(2) == [.text("o"), .f(9)])
        preedit(rt, "a")
        _ = rt.keyDown(KeyEvent(key: .enter), at: 0.01)
        _ = rt.ime(.commit("あ"), at: 0.01)
        _ = rt.keyDown(KeyEvent(key: .text("z")), at: 0.01)
        #expect(rt.keyUp(KeyEvent(key: .text("z")), at: 0.01))
        #expect(rt.keyUp(KeyEvent(key: .enter), at: 0.01))
    }

    @Test @MainActor func physicalHandlerRemovesHeldEntry() {
        let rt = focused()
        send(rt, .f9, .f(9), down: true)
        rt.state.swallow = true
        send(rt, .f9, .f(9), down: false)
        rt.state.swallow = false
        preedit(rt, "ni")
        send(rt, .f9, .f(9), down: false)
        #expect(rt.state.ups.isEmpty)
    }
}
