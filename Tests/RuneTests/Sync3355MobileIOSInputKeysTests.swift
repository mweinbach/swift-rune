import Foundation
import Testing
import RuneMotion
@testable import Rune

private func raw(_ hid: Int, _ flags: Int = 0, _ chars: String = "", _ unmod: String = "") -> IOSRawUIKey {
    IOSRawUIKey(hidUsage: hid, modifierFlags: flags, characters: chars, charactersIgnoringModifiers: unmod)
}

private func ev(_ key: Key, _ mods: Mods = .none) -> KeyEvent { KeyEvent(key: key, mods: mods) }

/// Ports of `crates/rune/src/platform/ios/keys_tests.rs` (upstream 23f463aa9 + dc55e616e).
@Suite("Sync3355 iOS hardware keys (platform/ios/keys_tests.rs)")
struct Sync3355MobileIOSInputKeysTests {
    @Test func keylessUIKitNavigationPressesDeliverPhysicalKeysAndLeaveMediaToTheSystem() throws {
        let cases: [(Int, Key)] = [
            (0, .arrowUp), (1, .arrowDown), (2, .arrowLeft), (3, .arrowRight),
            (4, .enter), (5, .escape), (30, .pageUp), (31, .pageDown)
        ]
        for (type, expected) in cases {
            let raw = try #require(IOSKeys.rawUIKey(fromPressType: type))
            let down = try #require(IOSKeys.map(raw, pressed: true))
            let up = try #require(IOSKeys.map(raw, pressed: false))
            #expect(down.logical?.key == expected && down.mods == .none)
            #expect(down.physical != nil && down.physical == up.physical)
            #expect(down.text == (expected == .enter ? "\r" : nil))
            #expect(up.text == nil)
        }
        #expect(IOSKeys.rawUIKey(fromPressType: 6) == nil)
        #expect(IOSKeys.rawUIKey(fromPressType: 999) == nil)
    }

    @Test("map_mods_routes_command_to_cmd_and_logo_like_macos")
    func mapModsRoutesCommandLikeMacOS() {
        #expect(IOSKeys.mods(flags: 0) == Mods.none)
        let cmd = IOSKeys.mods(flags: IOSKeys.modifierCommand)
        #expect(cmd == Mods(cmd: true, logo: true))
        #expect(IOSKeys.mods(flags: IOSKeys.modifierControl) == Mods(ctrl: true))
        let all = IOSKeys.mods(flags: IOSKeys.modifierShift | IOSKeys.modifierControl | IOSKeys.modifierAlternate
            | IOSKeys.modifierCommand | IOSKeys.modifierAlphaShift | IOSKeys.modifierNumericPad)
        #expect(all == Mods(shift: true, ctrl: true, alt: true, cmd: true, logo: true))
        #expect(!IOSKeys.lockState(flags: 0).capsLock)
        #expect(IOSKeys.lockState(flags: IOSKeys.modifierAlphaShift).capsLock)
    }

    @Test("maps_arrows_navigation_editing_and_system_keys")
    func mapsNavigationEditingAndSystemKeys() throws {
        let cases: [(Int, PhysicalKeyCode?, Key?, Bool)] = [
            (IOSKeys.hidLeftArrow, .arrowLeft, .arrowLeft, true),
            (IOSKeys.hidRightArrow, .arrowRight, .arrowRight, true),
            (IOSKeys.hidUpArrow, .arrowUp, .arrowUp, true),
            (IOSKeys.hidDownArrow, .arrowDown, .arrowDown, true),
            (IOSKeys.hidEscape, .escape, .escape, true),
            (IOSKeys.hidTab, .tab, .tab, true),
            (IOSKeys.hidReturnOrEnter, .enter, .enter, true),
            (IOSKeys.hidKeypadEnter, .numpadEnter, .enter, true),
            (IOSKeys.hidDeleteOrBackspace, .backspace, .backspace, true),
            (IOSKeys.hidDeleteForward, .delete, .delete, true),
            (IOSKeys.hidHome, .home, .home, true),
            (IOSKeys.hidEnd, .end, .end, true),
            (IOSKeys.hidPageUp, .pageUp, .pageUp, true),
            (IOSKeys.hidPageDown, .pageDown, .pageDown, true),
            (IOSKeys.hidInsert, .insert, .insert, true),
            // Lock keys (39ebfbf6f `Key.capsLock` / `Key.numLock`) never repeat.
            (IOSKeys.hidCapsLock, .capsLock, .capsLock, false),
            // Swift `PhysicalKeyCode` lacks ScrollLock/PrintScreen/Pause/ContextMenu: logical only.
            (IOSKeys.hidScrollLock, nil, .scrollLock, false),
            (IOSKeys.hidPrintScreen, nil, .printScreen, false),
            (IOSKeys.hidPause, nil, .pause, false),
            (IOSKeys.hidApplication, nil, .contextMenu, false),
        ]
        for (hid, phys, key, repeats) in cases {
            let m = try #require(IOSKeys.map(raw(hid), pressed: true), "hid=\(hid)")
            #expect(m.physical == phys, "hid=\(hid)")
            #expect(m.logical == key.map { ev($0) }, "hid=\(hid)")
            #expect(m.repeats == repeats, "hid=\(hid)")
            #expect(!m.isModifier)
        }
        // NumLock has no Swift physical code but maps its logical key and never repeats.
        let numLock = try #require(IOSKeys.map(raw(IOSKeys.hidKeypadNumLock), pressed: true))
        #expect(numLock.physical == nil)
        #expect(numLock.logical == ev(.numLock))
        #expect(!numLock.repeats)

        // Enter and Tab carry control text on press, none on release, and zero consumed mods.
        let enterDown = try #require(IOSKeys.map(raw(IOSKeys.hidReturnOrEnter, 0, "\r", "\r"), pressed: true))
        #expect(enterDown.text == "\r")
        #expect(enterDown.consumedMods == Mods.none)
        let enterUp = try #require(IOSKeys.map(raw(IOSKeys.hidReturnOrEnter, 0, "\r", "\r"), pressed: false))
        #expect(enterUp.text == nil)
        let shiftTab = try #require(IOSKeys.map(raw(IOSKeys.hidTab, IOSKeys.modifierShift, "\t", "\t"), pressed: true))
        #expect(shiftTab.logical?.key == .tab)
        #expect(shiftTab.logical?.mods.shift == true)
        #expect(shiftTab.text == "\t")
        #expect(shiftTab.consumedMods == Mods.none)
    }

    @Test("maps_all_function_keys_f1_through_f24")
    func mapsAllFunctionKeys() throws {
        for n in UInt8(1)...12 {
            let m = try #require(IOSKeys.map(raw(IOSKeys.hidF1 + Int(n) - 1), pressed: true))
            #expect(m.logical == ev(.f(n)))
            #expect(m.physical != nil)
            #expect(m.repeats)
        }
        for n in UInt8(13)...24 {
            let m = try #require(IOSKeys.map(raw(IOSKeys.hidF13 + Int(n) - 13), pressed: true))
            #expect(m.logical == ev(.f(n)))
            #expect(m.physical != nil)
            #expect(m.repeats)
        }
        #expect(IOSKeys.physicalKey(fromHID: IOSKeys.hidF1) == .f1)
        #expect(IOSKeys.physicalKey(fromHID: IOSKeys.hidF12) == .f12)
        #expect(IOSKeys.physicalKey(fromHID: IOSKeys.hidF13) == .f13)
        #expect(IOSKeys.physicalKey(fromHID: IOSKeys.hidF24) == .f24)
    }

    @Test("maps_letters_digits_punctuation_space_and_numpad")
    func mapsLettersDigitsSpaceNumpad() throws {
        for i in 0..<26 {
            let ch = Character(UnicodeScalar(UInt8(ascii: "a") + UInt8(i)))
            let s = String(ch)
            let m = try #require(IOSKeys.map(raw(IOSKeys.hidA + i, 0, s, s), pressed: true))
            #expect(m.logical == ev(.text(s)))
            #expect(m.base == ch)
            #expect(m.text == s)
            #expect(m.consumedMods == Mods.none)
            #expect(m.physical != nil)
        }
        let shiftA = try #require(IOSKeys.map(raw(IOSKeys.hidA, IOSKeys.modifierShift, "A", "a"), pressed: true))
        #expect(shiftA.physical == .keyA)
        #expect(shiftA.logical == ev(.text("A"), Mods(shift: true)))
        #expect(shiftA.base == "a")
        #expect(shiftA.text == "A")
        #expect(shiftA.consumedMods == Mods(shift: true))

        for (idx, digit) in ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"].enumerated() {
            let m = try #require(IOSKeys.map(raw(IOSKeys.hid1 + idx, 0, digit, digit), pressed: true))
            #expect(m.logical == ev(.text(digit)))
            #expect(m.base == Character(digit))
            #expect(m.physical != nil)
        }

        let space = try #require(IOSKeys.map(raw(IOSKeys.hidSpacebar, 0, " ", " "), pressed: true))
        #expect(space.physical == .space)
        #expect(space.logical == ev(.text(" ")))
        #expect(space.base == " ")

        let optSpace = try #require(IOSKeys.map(raw(IOSKeys.hidSpacebar, IOSKeys.modifierAlternate, "\u{00a0}", " "), pressed: true))
        #expect(optSpace.logical?.key == .text("\u{00a0}"))
        #expect(optSpace.consumedMods == Mods(alt: true))

        let cmdSpace = try #require(IOSKeys.map(raw(IOSKeys.hidSpacebar, IOSKeys.modifierCommand, " ", " "), pressed: true))
        #expect(cmdSpace.logical == ev(.text(" "), IOSKeys.mods(flags: IOSKeys.modifierCommand)))

        let kp5 = try #require(IOSKeys.map(raw(IOSKeys.hidKeypad1 + 4, IOSKeys.modifierNumericPad, "5", "5"), pressed: true))
        #expect(kp5.physical == .numpad5)
        #expect(kp5.logical == ev(.text("5")))
    }

    @Test("maps_command_shortcuts_ctrl_bindings_option_text_and_dead_keys")
    func mapsCommandCtrlOptionAndDeadKeys() throws {
        let cmdA = try #require(IOSKeys.map(raw(IOSKeys.hidA, IOSKeys.modifierCommand, "a", "a"), pressed: true))
        #expect(cmdA.physical == .keyA)
        #expect(cmdA.logical == ev(.command("a"), Mods(cmd: true, logo: true)))
        #expect(cmdA.base == "a")
        #expect(cmdA.consumedMods == Mods.none)

        let shiftCmdZ = try #require(IOSKeys.map(raw(IOSKeys.hidZ, IOSKeys.modifierCommand | IOSKeys.modifierShift, "Z", "z"), pressed: true))
        #expect(shiftCmdZ.logical == ev(.command("z"), Mods(shift: true, cmd: true, logo: true)))

        // Non-ASCII layout (Cyrillic 'ф' on KeyA) under ⌘ falls back to US `.command("a")`.
        let cmdCyr = try #require(IOSKeys.map(raw(IOSKeys.hidA, IOSKeys.modifierCommand, "ф", "ф"), pressed: true))
        #expect(cmdCyr.logical?.key == .command("a"))
        #expect(cmdCyr.base == "ф")

        // Ctrl+A carries "\u{01}" in `characters`; recovers "a" for Emacs bindings.
        let ctrlA = try #require(IOSKeys.map(raw(IOSKeys.hidA, IOSKeys.modifierControl, "\u{01}", "a"), pressed: true))
        #expect(ctrlA.logical == ev(.text("a"), Mods(ctrl: true)))
        #expect(ctrlA.base == "a")

        let optA = try #require(IOSKeys.map(raw(IOSKeys.hidA, IOSKeys.modifierAlternate, "å", "a"), pressed: true))
        #expect(optA.logical?.key == .text("å"))
        #expect(optA.base == "a")
        #expect(optA.consumedMods == Mods(alt: true))

        // Option+E dead key: physical key only.
        let deadE = try #require(IOSKeys.map(raw(IOSKeys.hidA + 4, IOSKeys.modifierAlternate, "", "e"), pressed: true))
        #expect(deadE.physical == .keyE)
        #expect(deadE.logical == nil)
        #expect(deadE.text == nil)
        #expect(!deadE.repeats)
    }

    @Test("uikit_string_fallback_and_standalone_modifier_keys")
    func uikitStringFallbackAndModifierKeys() throws {
        let left = try #require(IOSKeys.map(raw(0, 0, "UIKeyInputLeftArrow", "UIKeyInputLeftArrow"), pressed: true))
        #expect(left.physical == nil)
        #expect(left.logical == ev(.arrowLeft))
        #expect(IOSKeys.map(raw(0, 0, "UIKeyInputEscape", "UIKeyInputEscape"), pressed: true)?.logical == ev(.escape))
        #expect(IOSKeys.map(raw(0, 0, "UIKeyInputF5", "UIKeyInputF5"), pressed: true)?.logical == ev(.f(5)))
        #expect(IOSKeys.map(raw(0), pressed: true) == nil)

        let modCases: [(Int, Int, PhysicalKeyCode, ModifierKey)] = [
            (IOSKeys.hidLeftControl, IOSKeys.modifierControl, .controlLeft, .controlLeft),
            (IOSKeys.hidLeftShift, IOSKeys.modifierShift, .shiftLeft, .shiftLeft),
            (IOSKeys.hidLeftAlt, IOSKeys.modifierAlternate, .altLeft, .altLeft),
            (IOSKeys.hidLeftGUI, IOSKeys.modifierCommand, .superLeft, .superLeft),
            (IOSKeys.hidRightControl, IOSKeys.modifierControl, .controlRight, .controlRight),
            (IOSKeys.hidRightShift, IOSKeys.modifierShift, .shiftRight, .shiftRight),
            (IOSKeys.hidRightAlt, IOSKeys.modifierAlternate, .altRight, .altRight),
            (IOSKeys.hidRightGUI, IOSKeys.modifierCommand, .superRight, .superRight),
        ]
        for (hid, flags, phys, modKey) in modCases {
            #expect(IOSKeys.isModifierHID(hid))
            let m = try #require(IOSKeys.map(raw(hid, flags), pressed: true))
            #expect(m.physical == phys)
            #expect(m.logical == nil)
            #expect(m.isModifier)
            #expect(!m.repeats)
            #expect(m.modifierKey == modKey)
        }
    }

    @Test("repeat_machine_handles_delay_interval_stale_attempts_replacement_and_cancellation")
    func repeatMachine() throws {
        var seq = Seq()
        var state = IOSKeyRepeatState.idle
        let left = try #require(IOSKeys.map(raw(IOSKeys.hidLeftArrow), pressed: true))
        let right = try #require(IOSKeys.map(raw(IOSKeys.hidRightArrow), pressed: true))
        let shift = try #require(IOSKeys.map(raw(IOSKeys.hidLeftShift, IOSKeys.modifierShift), pressed: true))

        let fx0 = IOSKeyRepeat.step(&seq, &state, .press(shift))
        #expect(fx0.isEmpty)
        #expect(state == .idle)

        let fx1 = IOSKeyRepeat.step(&seq, &state, .press(left))
        guard case .schedule(let attempt1, let secs1)? = fx1.first, fx1.count == 1 else {
            Issue.record("unexpected effects: \(fx1)"); return
        }
        #expect(secs1 == IOSKeys.repeatDelaySecs)

        let wrong = IOSKeyRepeat.step(&seq, &state, .timer(AttemptToken(999)))
        #expect(wrong.isEmpty)

        let fx2 = IOSKeyRepeat.step(&seq, &state, .timer(attempt1))
        guard fx2.count == 2, case .emitRepeat(let k) = fx2[0], case .schedule(let attempt2, let secs2) = fx2[1] else {
            Issue.record("unexpected effects: \(fx2)"); return
        }
        #expect(k == left)
        #expect(secs2 == IOSKeys.repeatIntervalSecs)
        #expect(attempt1 != attempt2)

        let stale1 = IOSKeyRepeat.step(&seq, &state, .timer(attempt1))
        #expect(stale1.isEmpty)

        // Releasing an unrelated key does not stop Left's repeat.
        let relRight = IOSKeyRepeat.step(&seq, &state, .release(right))
        #expect(relRight.isEmpty)
        guard case .holding = state else { Issue.record("expected holding"); return }

        // Pressing Right replaces Left and invalidates attempt2.
        let fx3 = IOSKeyRepeat.step(&seq, &state, .press(right))
        guard case .schedule(let attempt3, let secs3)? = fx3.first, fx3.count == 1 else {
            Issue.record("unexpected effects: \(fx3)"); return
        }
        #expect(secs3 == IOSKeys.repeatDelaySecs)
        let stale2 = IOSKeyRepeat.step(&seq, &state, .timer(attempt2))
        #expect(stale2.isEmpty)

        // Releasing a modifier stops active repeat.
        let relShift = IOSKeyRepeat.step(&seq, &state, .release(shift))
        #expect(relShift.isEmpty)
        #expect(state == .idle)
        let stale3 = IOSKeyRepeat.step(&seq, &state, .timer(attempt3))
        #expect(stale3.isEmpty)

        _ = IOSKeyRepeat.step(&seq, &state, .press(left))
        _ = IOSKeyRepeat.step(&seq, &state, .modifiersChanged(Mods(cmd: true, logo: true)))
        #expect(state == .idle)
        _ = IOSKeyRepeat.step(&seq, &state, .press(left))
        _ = IOSKeyRepeat.step(&seq, &state, .cancel)
        #expect(state == .idle)
    }

    @Test("machine_integrates_hardware_keys_repeat_and_background_keys_lost")
    func machineIntegratesKeysRepeatAndKeysLost() throws {
        var kb = IOSHardwareKeyboard()
        let down = kb.step(.keyDown(raw(IOSKeys.hidLeftArrow)))
        guard down.count == 2, case .key(let key, true, false) = down[0],
              case .scheduleRepeat(let attempt, let secs) = down[1] else {
            Issue.record("unexpected keyDown effects: \(down)"); return
        }
        #expect(key.physical == .arrowLeft)
        #expect(secs == IOSKeys.repeatDelaySecs)

        let rep = kb.step(.repeatTimer(attempt))
        guard rep.count == 2, case .key(let rkey, true, true) = rep[0],
              case .scheduleRepeat(let attempt2, let secs2) = rep[1] else {
            Issue.record("unexpected repeat effects: \(rep)"); return
        }
        #expect(rkey.physical == .arrowLeft)
        #expect(secs2 == IOSKeys.repeatIntervalSecs)

        // Modifier change stops repeat and emits modifiersChanged.
        let modFx = kb.step(.keyChanged(raw(IOSKeys.hidLeftArrow, IOSKeys.modifierShift)))
        #expect(modFx == [.modifiersChanged(Mods(shift: true), IOSKeyLockState())])
        let staleRepeat = kb.step(.repeatTimer(attempt2))
        #expect(staleRepeat.isEmpty)

        // Backgrounding while keys/modifiers are held emits keysLost exactly once.
        let lost = kb.step(.cancel, canDraw: false, attached: false)
        #expect(lost == [.keysLost])
        #expect(kb.repeatState == IOSKeyRepeatState.idle)
        #expect(kb.lastMods == Mods.none)

        // KeyDown while backgrounded is ignored.
        let hidden = kb.step(.keyDown(raw(IOSKeys.hidA, 0, "a", "a")), canDraw: false)
        #expect(hidden.isEmpty)

        // Foreground: press + release emits release and clears held state.
        _ = kb.step(.keyDown(raw(IOSKeys.hidA, 0, "a", "a")))
        let up = kb.step(.keyUp(raw(IOSKeys.hidA, 0, "a", "a")))
        guard up.count == 1, case .key(_, false, false) = up[0] else {
            Issue.record("unexpected keyUp effects: \(up)"); return
        }
        #expect(kb.repeatState == IOSKeyRepeatState.idle)

        // Backgrounding after clean release emits no spurious keysLost.
        let clean = kb.step(.cancel, canDraw: false, attached: false)
        #expect(clean.isEmpty)
    }

    @Test("held keys cap and clear")
    func heldKeysTracker() {
        var held = IOSHeldKeys()
        for usage in 1...40 { held.press(usage, mods: .none) }
        #expect(held.usages.count == IOSKeys.maxHeldKeys)
        held.press(0, mods: .none)
        #expect(held.usages.count == IOSKeys.maxHeldKeys)
        let first = held.clearAny()
        let second = held.clearAny()
        #expect(first)
        #expect(!second)
        held.press(IOSKeys.hidA, mods: Mods(shift: true))
        held.release(IOSKeys.hidA, mods: .none)
        let afterRelease = held.clearAny()
        #expect(!afterRelease)
    }

    @Test("runtime_text_input_handles_ios_mapped_arrows_backspace_repeat_and_cmd_a")
    @MainActor
    func runtimeTextInputHandlesMappedKeys() throws {
        struct S { var edit = TextEdit("hello") }
        let style = TextStyle(size: 14, weight: 400)
        let rt = Runtime(state: S(), viewport: Vec2(400, 200), pixelScale: 2.0) { _, _ in
            col().size(400, 200).child(textInput(key: "editor", \S.edit).font(style).size(300, 40))
        }
        // iOS sets both Command and Logo. Resolve them with Apple's shortcut
        // conventions even when the test process runs on Windows or Linux.
        rt.setKeyPlatform(.mac)
        _ = rt.frame(at: 0)
        rt.update { _, tx in tx.focus("editor") }
        _ = rt.frame(at: 0)
        rt.update { s, _ in s.edit.setSelection(anchor: 5, focus: 5) }
        _ = rt.frame(at: 0)

        let left = try #require(IOSKeys.map(raw(IOSKeys.hidLeftArrow), pressed: true))
        IOSKeyDelivery.deliver(left, pressed: true, repeat: false, to: rt, at: 0.1)
        IOSKeyDelivery.deliver(left, pressed: true, repeat: true, to: rt, at: 0.2)
        IOSKeyDelivery.deliver(left, pressed: false, repeat: false, to: rt, at: 0.3)
        _ = rt.frame(at: 0.3)
        #expect(rt.state.edit.cursor == 3)

        let bs = try #require(IOSKeys.map(raw(IOSKeys.hidDeleteOrBackspace), pressed: true))
        IOSKeyDelivery.deliver(bs, pressed: true, repeat: false, to: rt, at: 0.4)
        _ = rt.frame(at: 0.4)
        #expect(rt.state.edit.text == "helo")
        #expect(rt.state.edit.cursor == 2)

        let cmdA = try #require(IOSKeys.map(raw(IOSKeys.hidA, IOSKeys.modifierCommand, "a", "a"), pressed: true))
        #expect(cmdA.logical?.key == .command("a"))
        #expect(cmdA.mods.cmd && cmdA.mods.logo && !cmdA.mods.ctrl)
        IOSKeyDelivery.deliver(cmdA, pressed: true, repeat: false, to: rt, at: 0.5)
        _ = rt.frame(at: 0.5)
        #expect(rt.state.edit.selectedText == "helo")
    }
}
