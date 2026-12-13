import Testing
import RuneMotion
@testable import Rune

@Suite("Desktop host key translation and covered redraws")
struct HostWindowInputParityTests {
    @Test func pendingDisplayTicksDeduplicateSlotsAndPreserveFirstSeenOrder() {
        var pending = PendingDisplayTicks<Int>()
        let initial = pending.take()
        #expect(initial.isEmpty)
        for slot in [2, 0, 2, 1, 0] { pending.push(slot) }
        let first = pending.take()
        #expect(first == [2, 0, 1])
        let drained = pending.take()
        #expect(drained.isEmpty)
        pending.push(3)
        pending.clear()
        let afterExit = pending.take()
        #expect(afterExit.isEmpty)
    }

    @Test func turnUsesTheMostRecentPulseAndLeavesReentrantTicksForNextTurn() throws {
        var pending = PendingDisplayTicks<Int>()
        let windows = [DisplayLinkMediaPulses(), DisplayLinkMediaPulses()]
        func tick(_ slot: Int, _ time: Double) {
            if windows[slot].receive(timestamp: time, target: time + 0.01, duration: 0.01, firedAt: time) {
                pending.push(slot)
            }
        }
        tick(1, 1)
        tick(0, 1.1)
        tick(1, 1.2)
        var delivered: [Double] = []
        for slot in pending.take() {
            let pulse = try #require(windows[slot].take())
            delivered.append(pulse.firedAt)
            if slot == 1 { tick(1, 1.3) }
        }
        #expect(delivered == [1.2, 1.1])
        let nextTurn = pending.take()
        #expect(nextTurn == [1])
        #expect(windows[1].take()?.firedAt == 1.3)
    }

    @Test func desktopOriginIsScaledWithoutLosingFullWidthOffsets() {
        #expect(WindowEvent.screenOrigin((0, 0), scale: 1) == .zero)
        let position = WindowEvent.screenOrigin((2560, 120), primary: (1920, 0), scale: 2)
        #expect(position == Vec2(320, 60))
        #expect(WindowEvent.screenOrigin((-960, -240), scale: 1.5) == Vec2(-640, -160))
        let large = WindowEvent.screenOrigin((.max, .min), primary: (.min, .max), scale: 1)
        #expect(large.x.isFinite && large.x > 0 && large.y.isFinite && large.y < 0)
        let moved = Runtime(state: [[Float]](), viewport: Vec2(120, 60), pixelScale: 2) { _, _ in
            col().size(120, 60).onScreenLayout { state, rect in state.append(rect) }
        }
        _ = moved.frame(at: 0)
        moved.setWindowPixels((2560, 120))
        moved.setWindowOrigin(position, at: 0.1)
        #expect(moved.state.last == [320, 60, 120, 60])
        let drag = moved.screenPixels(at: Vec2(4, 3))
        #expect(drag?.0 == 2568 && drag?.1 == 126)
        moved.setWindowPixels(nil)
        #expect(moved.screenPixels(at: .zero) == nil)
    }

    @Test func dueCoveredFrameSurvivesDelayedSwapChainAcquisition() {
        var draw = Win32CoveredDraw()
        #expect(draw == .current)
        let unrequested = !draw.beginIfDue(at: 0)
        #expect(unrequested)
        draw.asked(at: 0.25)
        #expect(draw == .owed(first: 0.25, at: 0.5))
        draw.asked(at: 0.4)
        let delayed = !draw.beginIfDue(at: 0.5)
        #expect(delayed)
        let due = draw.beginIfDue(at: 0.65)
        #expect(due)
        #expect(draw == .drawing)
        #expect(draw.deadline == nil)
        // A slot timeout can let more messages through before we get a drawable.
        draw.asked(at: 0.8)
        let afterSlotTimeout = draw.beginIfDue(at: 0.8)
        #expect(afterSlotTimeout)
        #expect(!draw.isDue(at: 1.1))
        draw.drawn()
        #expect(draw == .current)
        for i in 0..<10 { draw.asked(at: 2 + Double(i) / 10) }
        #expect(draw.deadline == 3)
        draw.drawn() // Uncovered before the deferred draw.
        let uncovered = !draw.beginIfDue(at: 3)
        #expect(uncovered)
    }

    @Test func characterBaseUsesOneScalarAndKeepsSingleScalarCaseExpansions() {
        for (name, expected) in [
            ("a", "a" as String?), ("Ö", "Ö"), ("М", "М"), ("e\u{301}", nil),
            ("", nil), ("xy", nil), ("😀", "😀"),
        ] {
            let event = RawKeyEvent(physicalKey: .unidentified(.unidentified), logicalKey: .character(name),
                                    keyWithoutModifiers: .character(name), pressed: true)
            #expect(event.baseCharacter.map(String.init) == expected)
        }
        let shift = Mods(shift: true)
        #expect(WebKeyMap.keyBase(key: "Ö", mods: shift) == "ö")
        #expect(WebKeyMap.keyBase(key: "М", mods: shift) == "м")
        #expect(WebKeyMap.keyBase(key: "İ", mods: shift) == "İ")
        #expect(WebKeyMap.keyBase(key: "{", mods: shift) == nil)
        #expect(WebKeyMap.keyBase(key: "@", mods: Mods(alt: true)) == nil)
        #expect(WebKeyMap.keyBase(key: " ", mods: Mods(alt: true)) == " ")
    }

    @Test func physicalTextPrefersLayoutSupplementUnlessItCarriesControlCodes() {
        for supplement in [nil, "", "\u{3}", "a\r", "\u{85}"] {
            #expect(RawKeyEvent.typedText(supplement, fallback: "c") == "c")
        }
        #expect(RawKeyEvent.typedText("''", fallback: nil) == "''")
        #expect(RawKeyEvent.typedText("É", fallback: "e") == "É")
        for (text, mods) in [("\u{200c}", Mods(shift: true)), ("\u{a0}", Mods(alt: true))] {
            let event = MacWindowEvent.rawKey(code: 49, key: .space, characters: text, unmodified: " ",
                                             pressed: true, isRepeat: false, mods: mods)
            #expect(event.text == text)
            #expect(event.consumedMods == mods)
            #expect(event.baseCharacter == " ")
        }
    }

    @Test func commandKeysUseUSPositionsOnlyForNonASCIIChords() {
        let ctrl = Mods(ctrl: true, cmd: true)
        // SDL scancode V on a Russian layout, semicolon on a German layout, and
        // Q on a French layout. The underlying keyboard position stays available.
        #expect(LinuxDesktopKey.logical(0x043c, mods: ctrl, scan: 25) == .command("v"))
        #expect(LinuxDesktopKey.logical(0x00f6, mods: ctrl, scan: 51) == .command(";"))
        #expect(LinuxDesktopKey.logical(97, mods: ctrl, scan: 20) == .command("a"))
        #expect(LinuxDesktopKey.logical(0x043c, mods: .none, scan: 25) == .text("м"))
        #expect(LinuxDesktopKey.logical(0x043c, mods: ctrl) == .command("м"))
    }

    @MainActor private func keyboardRuntime() -> Runtime<[KeyEvent]> {
        let runtime = Runtime(state: [KeyEvent](), viewport: Vec2(128, 72), pixelScale: 1,
                              onKey: { keys, key, _ in keys.append(key); return true }) { _, _ in
            col().size(128, 72)
        }
        _ = runtime.frame(at: 0)
        return runtime
    }

    @Test @MainActor func unkeyedWindowsTextNeverBorrowsAHeldShortcutOrAnUnrelatedScan() {
        let keyboard = Win32Keyboard()
        let runtime = keyboardRuntime()
        let ctrl = Mods(shift: true, ctrl: true, cmd: true)
        var offeredToMenu = false
        let text = "aé 日本😀e\u{301}"
        for packet in [true, false] {
            for unit in text.utf16 {
                // KEYEVENTF_UNICODE uses VK_PACKET. Its scan may look like a physical
                // key, whereas a bare WM_CHAR has no preceding key message at all.
                if packet {
                    #expect(!keyboard.key(vk: 0xe7, scan: 0x1e, down: true, repeated: false,
                                          mods: ctrl, altGr: false, to: runtime, at: 0.1))
                }
                #expect(keyboard.character(unit, scan: packet ? 0x1e : 0, mods: ctrl,
                                           altGr: false, repeated: false, to: runtime, at: 0.2) { _, _ in
                    offeredToMenu = true
                    return true
                })
            }
        }
        #expect(!offeredToMenu)
        #expect(runtime.state == (text + text).unicodeScalars.map { KeyEvent(key: .text(String($0))) })
        for unit in [UInt16(8), 9, 10, 13, 27, 127, 0x85] {
            #expect(!keyboard.character(unit, scan: 0, mods: ctrl, altGr: false, repeated: false, to: runtime, at: 0.3))
        }
        let raw = WindowsWindowEvent.rawKey(vk: 0xe7, scan: 0x1e, layout: 0, shortcut: 0,
                                             pressed: true, isRepeat: false, mods: ctrl, altGr: false)
        #expect(raw.physicalInput == nil && raw.physicalKey == .unidentified(.unidentified))
    }

    @Test @MainActor func windowsScanZeroIsARealKeyAndCtrlBreakIsPause() {
        let keyboard = Win32Keyboard()
        let runtime = keyboardRuntime()
        let ctrl = Mods(ctrl: true, cmd: true)
        #expect(keyboard.key(vk: 0x43, scan: 0, down: true, repeated: false,
                             mods: ctrl, altGr: false, to: runtime, at: 0.1))
        #expect(!keyboard.character(3, scan: 0, mods: ctrl, altGr: false, repeated: false, to: runtime, at: 0.2))
        #expect(!keyboard.key(vk: 0x46, scan: 0, down: true, repeated: false,
                              mods: Mods(alt: true), altGr: false, to: runtime, at: 0.3))
        #expect(keyboard.character(102, scan: 0, mods: Mods(alt: true), altGr: false,
                                   repeated: false, to: runtime, at: 0.4))
        #expect(keyboard.key(vk: 0x03, scan: 0x146, down: true, repeated: false,
                             mods: ctrl, altGr: false, to: runtime, at: 0.5))
        #expect(keyboard.key(vk: 0x56, scan: 0x2f, down: true, repeated: false,
                             mods: ctrl, altGr: false, layoutCharacter: "М", shortcutCharacter: "м",
                             to: runtime, at: 0.6))
        #expect(keyboard.key(vk: 0x41, scan: 0x10, down: true, repeated: false,
                             mods: ctrl, altGr: false, layoutCharacter: "A", shortcutCharacter: "a",
                             to: runtime, at: 0.7))
        #expect(runtime.state == [
            KeyEvent(key: .command("c"), mods: ctrl),
            KeyEvent(key: .text("f"), mods: Mods(alt: true)),
            KeyEvent(key: .pause, mods: ctrl),
            KeyEvent(key: .command("v"), mods: ctrl),
            KeyEvent(key: .command("a"), mods: ctrl),
        ])
    }

    @Test @MainActor func altGrTextSpendsControlAndCommandAndBypassesMenuMatching() {
        let mods = Mods(ctrl: true, alt: true, cmd: true)
        let keyboard = Win32Keyboard()
        let runtime = keyboardRuntime()
        #expect(!keyboard.key(vk: 0x51, scan: 0x10, down: true, repeated: false,
                              mods: mods, altGr: true, layoutCharacter: "Q", shortcutCharacter: "@",
                              to: runtime, at: 0.1))
        var offeredToMenu = false
        #expect(keyboard.character(64, scan: 0x10, mods: mods, altGr: false,
                                   repeated: false, to: runtime, at: 0.2) { _, _ in
            offeredToMenu = true
            return true
        })
        #expect(!offeredToMenu)
        #expect(runtime.state == [KeyEvent(key: .text("@"))])
    }
}
