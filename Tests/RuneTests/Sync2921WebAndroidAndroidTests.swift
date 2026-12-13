import Foundation
import RuneMotion
import Testing
@testable import Rune

// MARK: - Wave 1B Android Platform Parity Tests (eff95e80..596e51e7)

@Suite("Wave 1B Android Platform Parity")
struct Sync2921WebAndroidAndroidTests {

    // MARK: - 1. Touch (`touch_tests.rs`)

    @Test func touchActionToPhaseMapsEveryActionAndFlagCanceled() {
        #expect(AndroidTouch.actionToPhase(AndroidTouch.actionDown) == .started)
        #expect(AndroidTouch.actionToPhase(AndroidTouch.actionPointerDown) == .started)
        #expect(AndroidTouch.actionToPhase(AndroidTouch.actionPointerDown | (2 << 8)) == .started)

        #expect(AndroidTouch.actionToPhase(AndroidTouch.actionMove) == .moved)

        #expect(AndroidTouch.actionToPhase(AndroidTouch.actionUp) == .ended)
        #expect(AndroidTouch.actionToPhase(AndroidTouch.actionPointerUp) == .ended)
        #expect(AndroidTouch.actionToPhase(AndroidTouch.actionPointerUp | (1 << 8)) == .ended)

        // API 33+ FLAG_CANCELED turns UP / POINTER_UP into cancelled (never a tap).
        #expect(AndroidTouch.actionToPhase(AndroidTouch.actionUp, flags: AndroidTouch.flagCanceled) == .cancelled)
        #expect(AndroidTouch.actionToPhase(AndroidTouch.actionPointerUp | (1 << 8), flags: AndroidTouch.flagCanceled) == .cancelled)
        #expect(AndroidTouch.actionToPhase(AndroidTouch.actionCancel) == .cancelled)

        for ignored: Int32 in [
            AndroidTouch.actionOutside,
            AndroidTouch.actionHoverMove,
            AndroidTouch.actionScroll,
            AndroidTouch.actionHoverEnter,
            AndroidTouch.actionHoverExit,
            99,
            -1,
        ] {
            #expect(AndroidTouch.actionToPhase(ignored) == nil)
        }
    }

    @Test func touchCoordinateTimestampPointerIdAndLongPressConversions() {
        #expect(AndroidTouch.pxToDpPoint(xPx: 300, yPx: 600, scale: 3) == Vec2(100, 200))
        #expect(AndroidTouch.pxToDpPoint(xPx: 50, yPx: 80, scale: 0) == Vec2(50, 80))
        #expect(AndroidTouch.pxToDpPoint(xPx: 50, yPx: 80, scale: .nan) == Vec2(50, 80))
        #expect(AndroidTouch.pxToDpPoint(xPx: .nan, yPx: 80, scale: 2) == nil)
        #expect(AndroidTouch.pxToDpPoint(xPx: 50, yPx: .infinity, scale: 2) == nil)

        #expect(AndroidTouch.pointerIdToUInt64(0) == 0)
        #expect(AndroidTouch.pointerIdToUInt64(7) == 7)
        #expect(AndroidTouch.pointerIdToUInt64(-1) != AndroidTouch.pointerIdToUInt64(0))

        #expect(abs(AndroidTouch.eventTimeMsToSeconds(12_345) - 12.345) < 1e-9)

        #expect(AndroidTouch.longPressMsToSeconds(400) == 0.4)
        #expect(AndroidTouch.longPressMsToSeconds(1000) == 1.0)
        #expect(AndroidTouch.longPressMsToSeconds(1500) == 1.5)
        #expect(AndroidTouch.longPressMsToSeconds(0) == nil)
        #expect(AndroidTouch.longPressMsToSeconds(-400) == nil)
    }

    @Test func touchPipelineDrivesTapCanceledSuppressionAndLongPress() {
        struct S {
            var taps = 0
            var holds = 0
        }
        let rt = Runtime<S>(
            state: S(),
            viewport: Vec2(360, 640),
            pixelScale: 3.0
        ) { _, _ in
            col().size(360, 640).child(
                el().key("btn")
                    .size(360, 60)
                    .onClick { s in s.taps += 1 }
                    .onSecondaryClick { s, _, _ in s.holds += 1 }
            )
        }
        _ = rt.frame(at: 0)

        let scale: Float = 3.0
        let feed: (Int32, Int32, Int32, Float, Float, Int64) -> Void = { action, flags, id, xPx, yPx, tMs in
            guard let phase = AndroidTouch.actionToPhase(action, flags: flags),
                  let pt = AndroidTouch.pxToDpPoint(xPx: xPx, yPx: yPx, scale: scale) else { return }
            AndroidTouch.dispatch(
                to: rt,
                id: AndroidTouch.pointerIdToUInt64(id),
                phase: phase,
                x: pt.x,
                y: pt.y,
                timeSeconds: AndroidTouch.eventTimeMsToSeconds(tMs),
                longPressSeconds: AndroidTouch.longPressMsToSeconds(400)
            )
        }

        // 1. Tap commits press.
        feed(AndroidTouch.actionDown, 0, 0, 180 * scale, 30 * scale, 1_000)
        feed(AndroidTouch.actionUp, 0, 0, 180 * scale, 30 * scale, 1_040)
        _ = rt.frame(at: 1.06)
        #expect(rt.state.taps == 1)

        // 2. FLAG_CANCELED cancels without firing tap.
        feed(AndroidTouch.actionDown, 0, 0, 180 * scale, 30 * scale, 1_100)
        feed(AndroidTouch.actionUp, AndroidTouch.flagCanceled, 0, 180 * scale, 30 * scale, 1_130)
        _ = rt.frame(at: 1.15)
        #expect(rt.state.taps == 1)

        // 3. Long press shifts wake deadline to 400 ms instead of 500 ms.
        feed(AndroidTouch.actionDown, 0, 0, 180 * scale, 30 * scale, 1_200)
        _ = rt.frame(at: 1.62)
        #expect(rt.state.holds == 1)
        feed(AndroidTouch.actionUp, 0, 0, 180 * scale, 30 * scale, 1_650)
        _ = rt.frame(at: 1.66)
        #expect(rt.state.taps == 1)
    }

    @Test func popupFallbackRoutesOrCancelsPendingMenus() {
        struct S { var picked: String? = nil }
        let rt = Runtime<S>(state: S(), viewport: Vec2(360, 640), pixelScale: 2) { _, _ in
            el().key("root").size(360, 640)
        }
        _ = rt.frame(at: 0)
        rt.update(at: 0.01) { _, tx in
            let menu = PopupMenu().item(PopupMenuItem(id: "copy", title: "Copy"))
            tx.popupMenu(menu, at: Vec2(20, 40)) { (s: inout S, chosen, _) in
                s.picked = chosen
            }
        }
        _ = rt.frame(at: 0.015)
        var fallback = AndroidLayerHostPopupFallback()
        let shown = fallback.poll(from: rt)
        #expect(shown != nil)
        #expect(fallback.active?.isOpen == true)
        #expect(fallback.resolve("copy", in: rt) == true)
        _ = rt.frame(at: 0.02)
        #expect(rt.state.picked == "copy")
        #expect(fallback.active == nil)

        // Cancel clears queued popups cleanly.
        rt.update(at: 0.03) { _, tx in
            tx.popupMenu(PopupMenu().item(PopupMenuItem(id: "x", title: "X")), at: Vec2(10, 10)) { (s: inout S, chosen, _) in
                s.picked = chosen
            }
        }
        _ = rt.frame(at: 0.035)
        _ = fallback.poll(from: rt)
        fallback.cancel(in: rt)
        #expect(fallback.active == nil)
    }

    // MARK: - 2. Editor (`editor_tests.rs`)

    @Test func editorConfigMapsEveryInputModeSingleLineAndSecureCombination() {
        let base = AndroidEditorInfo.imeFlagNoExtractUi | AndroidEditorInfo.imeFlagNoFullscreen

        #expect(AndroidEditor.config(mode: .text, singleLine: false, secure: false) ==
            AndroidEditorConfig(inputType: 0x2_0001, imeOptions: base))
        #expect(AndroidEditor.config(mode: .text, singleLine: true, secure: false) ==
            AndroidEditorConfig(inputType: 0x01, imeOptions: base | AndroidImeAction.done))
        #expect(AndroidEditor.config(mode: .email, singleLine: true, secure: false) ==
            AndroidEditorConfig(inputType: 0x21, imeOptions: base | AndroidImeAction.done))
        #expect(AndroidEditor.config(mode: .url, singleLine: true, secure: false) ==
            AndroidEditorConfig(inputType: 0x11, imeOptions: base | AndroidImeAction.done))
        #expect(AndroidEditor.config(mode: .numeric, singleLine: true, secure: false) ==
            AndroidEditorConfig(inputType: 0x02, imeOptions: base | AndroidImeAction.done))
        #expect(AndroidEditor.config(mode: .decimal, singleLine: true, secure: false) ==
            AndroidEditorConfig(inputType: 0x2002, imeOptions: base | AndroidImeAction.done))
        #expect(AndroidEditor.config(mode: .tel, singleLine: true, secure: false) ==
            AndroidEditorConfig(inputType: 0x03, imeOptions: base | AndroidImeAction.done))
        #expect(AndroidEditor.config(mode: .search, singleLine: true, secure: false) ==
            AndroidEditorConfig(inputType: 0x01, imeOptions: base | AndroidImeAction.search))
        #expect(AndroidEditor.config(mode: .search, singleLine: false, secure: false) ==
            AndroidEditorConfig(inputType: 0x01, imeOptions: base | AndroidImeAction.search))

        // Secure variants add NO_PERSONALIZED_LEARNING.
        let sec = base | AndroidEditorInfo.imeFlagNoPersonalizedLearning
        #expect(AndroidEditor.config(mode: .text, singleLine: true, secure: true) ==
            AndroidEditorConfig(inputType: 0x81, imeOptions: sec | AndroidImeAction.done))
        #expect(AndroidEditor.config(mode: .text, singleLine: false, secure: true) ==
            AndroidEditorConfig(inputType: 0x2_0081, imeOptions: sec))
        #expect(AndroidEditor.config(mode: .numeric, singleLine: true, secure: true) ==
            AndroidEditorConfig(inputType: 0x12, imeOptions: sec | AndroidImeAction.done))
        #expect(AndroidEditor.config(mode: .decimal, singleLine: true, secure: true) ==
            AndroidEditorConfig(inputType: 0x2012, imeOptions: sec | AndroidImeAction.done))

        // InputMode.none suppresses soft keyboard.
        #expect(AndroidEditor.config(mode: .none, singleLine: true, secure: false) == nil)
        #expect(AndroidEditor.config(mode: .none, singleLine: false, secure: false) == nil)
        #expect(AndroidEditor.config(mode: .none, singleLine: true, secure: true) == nil)
    }

    // MARK: - 3. Input (`input_tests.rs`)

    @Test func inputModifierBitsMapCtrlAsPrimaryAndMetaAsLogo() {
        #expect(AndroidInput.mapMods(0) == Mods.none)

        let shift = AndroidInput.mapMods(0x01)
        #expect(shift.shift && !shift.cmd && !shift.ctrl && !shift.alt && !shift.logo)

        let ctrlLeft = AndroidInput.mapMods(0x2000)
        #expect(ctrlLeft.ctrl && ctrlLeft.cmd && !ctrlLeft.logo && !ctrlLeft.shift && !ctrlLeft.alt)

        let altRight = AndroidInput.mapMods(0x20)
        #expect(altRight.alt && !altRight.cmd && !altRight.ctrl)

        let meta = AndroidInput.mapMods(0x10000)
        #expect(meta.logo && !meta.cmd && !meta.ctrl)

        let all = AndroidInput.mapMods(
            AndroidMetaMask.shift | AndroidMetaMask.alt | AndroidMetaMask.ctrl | AndroidMetaMask.meta
        )
        #expect(all.shift && all.alt && all.ctrl && all.cmd && all.logo)
    }

    @Test func inputNamedNavigationEditingFunctionAndMediaKeysMapAccurately() {
        let cases: [(Int32, AndroidMappedKey)] = [
            (AndroidKeyCode.dpadUp, .rune(.arrowUp)),
            (AndroidKeyCode.dpadDown, .rune(.arrowDown)),
            (AndroidKeyCode.dpadLeft, .rune(.arrowLeft)),
            (AndroidKeyCode.dpadRight, .rune(.arrowRight)),
            (AndroidKeyCode.tab, .rune(.tab)),
            (AndroidKeyCode.enter, .rune(.enter)),
            (AndroidKeyCode.numpadEnter, .rune(.enter)),
            (AndroidKeyCode.del, .rune(.backspace)),
            (AndroidKeyCode.forwardDel, .rune(.delete)),
            (AndroidKeyCode.moveHome, .rune(.home)),
            (AndroidKeyCode.moveEnd, .rune(.end)),
            (AndroidKeyCode.pageUp, .rune(.pageUp)),
            (AndroidKeyCode.pageDown, .rune(.pageDown)),
            (AndroidKeyCode.escape, .rune(.escape)),
            (AndroidKeyCode.insert, .rune(.insert)),
            (AndroidKeyCode.forward, .browserForward),
            (AndroidKeyCode.menu, .rune(.contextMenu)),
            (AndroidKeyCode.sysrq, .rune(.printScreen)),
            (AndroidKeyCode.capsLock, .rune(.capsLock)),
            (AndroidKeyCode.numLock, .rune(.numLock)),
            (AndroidKeyCode.scrollLock, .rune(.scrollLock)),
            (AndroidKeyCode.`break`, .rune(.pause)),
            (AndroidKeyCode.f1, .rune(.f(1))),
            (AndroidKeyCode.f1 + 4, .rune(.f(5))),
            (AndroidKeyCode.f12, .rune(.f(12))),
            (AndroidKeyCode.mediaPlayPause, .media(.playPause)),
            (AndroidKeyCode.mediaPlay, .media(.play)),
            (AndroidKeyCode.mediaPause, .media(.pause)),
            (AndroidKeyCode.mediaNext, .media(.next)),
            (AndroidKeyCode.mediaPrevious, .media(.previous)),
            (AndroidKeyCode.mediaStop, .media(.stop)),
            (AndroidKeyCode.mediaFastForward, .media(.fastForward)),
            (AndroidKeyCode.mediaRewind, .media(.rewind)),
        ]
        for (code, expected) in cases {
            let ev = AndroidInput.mapKeyEvent(keyCode: code, metaState: 0, unicodeChar: 0, unmodifiedChar: 0)
            #expect(ev?.key == expected)
            #expect(ev?.mods == Mods.none)
        }
    }

    @Test func inputSystemModifierAndDeadKeysReturnNilAndPrintablesCtrlChordsMap() {
        #expect(AndroidInput.mapKeyEvent(keyCode: 4, metaState: 0, unicodeChar: 0, unmodifiedChar: 0) == nil) // BACK
        #expect(AndroidInput.mapKeyEvent(keyCode: 3, metaState: 0, unicodeChar: 0, unmodifiedChar: 0) == nil) // HOME
        #expect(AndroidInput.mapKeyEvent(keyCode: 24, metaState: 0, unicodeChar: 0, unmodifiedChar: 0) == nil) // VOL UP
        #expect(AndroidInput.mapKeyEvent(keyCode: 59, metaState: 0x01, unicodeChar: 0, unmodifiedChar: 0) == nil) // SHIFT_L

        let deadGrave = Int32(bitPattern: AndroidMetaMask.combiningAccent | UInt32(UnicodeScalar("`").value))
        #expect(AndroidInput.mapKeyEvent(keyCode: AndroidKeyCode.grave, metaState: 0, unicodeChar: deadGrave, unmodifiedChar: 0x60) == nil)

        // Direct Unicode + emoji
        let eAcute = AndroidInput.mapKeyEvent(keyCode: AndroidKeyCode.a, metaState: 0x01, unicodeChar: Int32(UnicodeScalar("É").value), unmodifiedChar: Int32(UnicodeScalar("é").value))
        #expect(eAcute?.key == .rune(.text("É")))
        #expect(eAcute?.mods.shift == true)

        let emoji = AndroidInput.mapKeyEvent(keyCode: 0, metaState: 0, unicodeChar: Int32(UnicodeScalar("😀").value), unmodifiedChar: 0)
        #expect(emoji?.key == .rune(.text("😀")))

        // Shift+Space ZWNJ
        let zwnj = AndroidInput.mapKeyEvent(keyCode: AndroidKeyCode.space, metaState: 0x01, unicodeChar: 0x200C, unmodifiedChar: 0x20)
        #expect(zwnj?.key == .rune(.text("\u{200C}")))

        // Alt fallback to unmodified char
        let altD = AndroidInput.mapKeyEvent(keyCode: AndroidKeyCode.a + 3, metaState: 0x02, unicodeChar: 0, unmodifiedChar: Int32(UnicodeScalar("d").value))
        #expect(altD?.key == .rune(.text("d")))
        #expect(altD?.mods.alt == true)

        // Synthetic US fallback
        #expect(AndroidInput.mapKeyEvent(keyCode: AndroidKeyCode.a, metaState: 0, unicodeChar: 0, unmodifiedChar: 0)?.key == .rune(.text("a")))
        #expect(AndroidInput.mapKeyEvent(keyCode: AndroidKeyCode.a, metaState: 0x01, unicodeChar: 0, unmodifiedChar: 0)?.key == .rune(.text("A")))

        // Ctrl chords (QWERTY, QWERTZ, Cyrillic -> US fallback, Ctrl+Space)
        let ctrlC = AndroidInput.mapKeyEvent(keyCode: AndroidKeyCode.a + 2, metaState: 0x1000, unicodeChar: 0, unmodifiedChar: Int32(UnicodeScalar("c").value))
        #expect(ctrlC?.key == .rune(.command("c")))
        #expect(ctrlC?.mods.cmd == true && ctrlC?.mods.ctrl == true)

        let qwertzZ = AndroidInput.mapKeyEvent(keyCode: AndroidKeyCode.a + 24, metaState: 0x1001, unicodeChar: 0, unmodifiedChar: Int32(UnicodeScalar("z").value))
        #expect(qwertzZ?.key == .rune(.command("z")))
        #expect(qwertzZ?.mods.shift == true)

        let cyrillicV = AndroidInput.mapKeyEvent(keyCode: AndroidKeyCode.a + 21, metaState: 0x1000, unicodeChar: 0, unmodifiedChar: Int32(UnicodeScalar("м").value))
        #expect(cyrillicV?.key == .rune(.command("v")))

        let ctrlSpace = AndroidInput.mapKeyEvent(keyCode: AndroidKeyCode.space, metaState: 0x1000, unicodeChar: 0, unmodifiedChar: 0x20)
        #expect(ctrlSpace?.key == .rune(.text(" ")))
        #expect(ctrlSpace?.mods.cmd == true)
    }

    @Test func inputEditorActionsComposingCommitAndDeadKeyEscapeCancel() {
        #expect(AndroidInput.mapEditorAction(AndroidImeAction.none) == nil)
        #expect(AndroidInput.mapEditorAction(99) == nil)
        for code in [AndroidImeAction.unspecified, AndroidImeAction.go, AndroidImeAction.search, AndroidImeAction.send, AndroidImeAction.done] {
            #expect(AndroidInput.mapEditorAction(code)?.runeKeyEvent == KeyEvent(key: .enter))
        }
        #expect(AndroidInput.mapEditorAction(AndroidImeAction.next)?.runeKeyEvent == KeyEvent(key: .tab))
        #expect(AndroidInput.mapEditorAction(AndroidImeAction.previous)?.runeKeyEvent == KeyEvent(key: .tab, mods: Mods(shift: true)))

        #expect(AndroidInput.composingTextEvent(text: "hello", newCursorPosition: 1) == .preedit("hello", cursorUTF8: 5..<5, clauses: []))
        #expect(AndroidInput.composingTextEvent(text: "hello", newCursorPosition: 0) == .preedit("hello", cursorUTF8: 0..<0, clauses: []))
        #expect(AndroidInput.composingTextEvent(text: "hello", newCursorPosition: -3) == .preedit("hello", cursorUTF8: 0..<0, clauses: []))
        #expect(AndroidInput.composingTextEvent(text: "", newCursorPosition: 1) == .preedit("", cursorUTF8: nil, clauses: []))
        #expect(AndroidInput.commitTextEvent(text: "👋") == .commit("👋"))

        #expect(AndroidInput.clampDeleteCount(-5) == 0)
        #expect(AndroidInput.clampDeleteCount(0) == 0)
        #expect(AndroidInput.clampDeleteCount(3) == 3)
        #expect(AndroidInput.clampDeleteCount(100_000) == AndroidMetaMask.maxDeleteSurrounding)

        // Hardware keyboard dead-key Escape cancels pending accent cleanly.
        var kb = AndroidHardwareKeyboard()
        let accent = UInt32(0x8000_0000) | UInt32(UnicodeScalar("´").value)
        #expect(kb.translate(action: 0, code: 48, character: accent) { _, _ in 0 } == .consumed)
        #expect(kb.translate(action: 0, code: AndroidKeyCode.escape, character: 0) { _, _ in 0 } == .consumed)
        // Next 'e' produces plain 'e', not composed 'é'.
        #expect(kb.translate(action: 0, code: 33, character: UInt32(UnicodeScalar("e").value)) { _, _ in UInt32(UnicodeScalar("é").value) } == .key(.text("e")))
    }

    // MARK: - 4. IME Window (`ime_window_tests.rs`)

    @Test func imeWindowUtf16ConversionsNeverSplitSurrogatesAndHandleZwjEmoji() {
        let s = "aé日😀b"
        #expect(AndroidImeUtf16.utf16Length(s) == 6)

        let pairs: [(Int, Int)] = [(0, 0), (1, 1), (2, 3), (3, 6), (5, 10), (6, 11)]
        for (u16, byte) in pairs {
            #expect(AndroidImeUtf16.byteToUtf16(s, byte: byte) == u16)
            #expect(AndroidImeUtf16.utf16ToByteFloor(s, utf16: u16) == byte)
            #expect(AndroidImeUtf16.utf16ToByteCeil(s, utf16: u16) == byte)
        }

        // Offset 4 falls between high/low surrogates of '😀': floor -> 6, ceil -> 10.
        #expect(AndroidImeUtf16.utf16ToByteFloor(s, utf16: 4) == 6)
        #expect(AndroidImeUtf16.utf16ToByteCeil(s, utf16: 4) == 10)
        #expect(AndroidImeUtf16.utf16ToByteFloor(s, utf16: 99) == 11)
        #expect(AndroidImeUtf16.utf16ToByteCeil(s, utf16: 99) == 11)

        // ZWJ family emoji: 4 supplementary scalars + 3 ZWJs = 11 UTF-16 code units.
        let family = "👨‍👩‍👧‍👦"
        #expect(AndroidImeUtf16.utf16Length(family) == 11)
        for u in 0...12 {
            let f = AndroidImeUtf16.utf16ToByteFloor(family, utf16: u)
            let c = AndroidImeUtf16.utf16ToByteCeil(family, utf16: u)
            #expect(f <= c)
            #expect(f >= 0 && c <= family.utf8.count)
        }
    }

    @Test func imeWindowCursorQueriesMidCompositionAndGboardSuggestionFlow() {
        var w = AndroidImeWindow()
        let _ = w.syncAfterFrame(
            imeAllowed: true,
            imeText: ImeText(startUTF8: 0, text: "a😀b👋c", selectionUTF8: 5..<6),
            preedit: nil,
            hostRestarted: true
        )
        #expect(w.selectedText() == "b")
        #expect(w.windowText() == "a😀b👋c")
        #expect(w.selectionState()?.toArray() == [3, 4, -1, -1])

        // Requesting 1 UTF-16 unit before '😀' does not split surrogate pair.
        #expect(w.textBeforeCursor(-1) == nil)
        #expect(w.textBeforeCursor(0) == "")
        #expect(w.textBeforeCursor(1) == "")
        #expect(w.textBeforeCursor(2) == "😀")
        #expect(w.textBeforeCursor(3) == "a😀")

        #expect(w.textAfterCursor(-1) == nil)
        #expect(w.textAfterCursor(0) == "")
        #expect(w.textAfterCursor(1) == "")
        #expect(w.textAfterCursor(2) == "👋")
        #expect(w.textAfterCursor(3) == "👋c")

        // Mid-composition queries answer from pre-composition window even when imeText == nil.
        var comp = AndroidImeWindow()
        let s0 = comp.syncAfterFrame(
            imeAllowed: true,
            imeText: ImeText(startUTF8: 0, text: "hello ", selectionUTF8: 6..<6),
            preedit: nil,
            hostRestarted: true
        )
        #expect(s0 == .none)

        let s1 = comp.syncAfterFrame(
            imeAllowed: true,
            imeText: nil,
            preedit: ("😀x", 5..<5),
            hostRestarted: false
        )
        #expect(comp.isComposing)
        #expect(s1 == AndroidImeWindowSync(
            restartInput: false,
            updateSelection: AndroidImeSelectionState(selStart: 9, selEnd: 9, composingStart: 6, composingEnd: 9)
        ))
        #expect(comp.windowText() == "hello 😀x")
        #expect(comp.textBeforeCursor(100) == "hello 😀x")
        #expect(comp.textAfterCursor(100) == "")
        #expect(comp.selectedText() == nil)
        // Idle frame emits no redundant updateSelection.
        #expect(comp.syncAfterFrame(imeAllowed: true, imeText: nil, preedit: ("😀x", 5..<5), hostRestarted: false) == .none)

        // End-to-end Gboard suggestion pick on a real Runtime<TextEdit>.
        struct EdState { var edit = TextEdit("hi ") }
        let rt = Runtime<EdState>(state: EdState(), viewport: Vec2(320, 200), pixelScale: 2) { _, _ in
            col().size(320, 200).child(
                textInput(key: "ed", \EdState.edit).size(280, 60)
            )
        }
        _ = rt.frame(at: 0)
        if let pos = rt.find("ed") {
            rt.pointerMove(to: pos, at: 0.01)
            rt.pointerDown(at: pos, at: 0.01)
            rt.pointerUp(at: pos, at: 0.02)
            _ = rt.frame(at: 0.03)
        }
        var liveWin = AndroidImeWindow()
        let edSnap = AndroidEditor.sample(from: rt)
        let preedit: (text: String, cursor: Range<Int>?)? = rt.focusedPreedit().map { raw in
            (raw.text, raw.cursor.flatMap { $0.count >= 2 ? min($0[0], $0[1])..<max($0[0], $0[1]) : nil })
        }
        _ = liveWin.syncAfterFrame(imeAllowed: edSnap.config != nil, imeText: rt.focusedImeSnapshot(), preedit: preedit, hostRestarted: edSnap.reset)
        #expect(liveWin.textBeforeCursor(100) == "hi ")

        // Composing 'w', then commit "world " replaces preedit cleanly.
        let didCompose = liveWin.apply(.setComposingText(text: "w", newCursorPosition: 1), to: rt, at: 0.04)
        #expect(didCompose)
        #expect(liveWin.textBeforeCursor(100) == "hi w")
        _ = rt.frame(at: 0.05)
        let didCommit = liveWin.apply(.commitText("world "), to: rt, at: 0.06)
        #expect(didCommit)
        _ = rt.frame(at: 0.07)
        #expect(rt.state.edit.text == "hi world ")
    }

    // MARK: - 5. Lifecycle Machine (`machine_tests.rs`)

    @Test func machineSurfaceLossRecreationAndTwentyHomeTrips() {
        var s = AndroidMachineState()
        #expect(AndroidMachine.step(&s, event: .resumed).array.isEmpty)

        let e1 = AndroidMachine.step(&s, event: .surfaceCreated(widthPx: 1080, heightPx: 2400, scale: 3, dark: true)).array
        #expect(e1.first == .attachSurface(viewport: Vec2(360, 800), scale: 3))
        #expect(e1.contains(.setDark(true)))
        #expect(e1.contains(.scheduleFrame))
        #expect(s.isAttached)

        #expect(AndroidMachine.step(&s, event: .frame).array == [.drawFrame])
        #expect(AndroidMachine.step(&s, event: .frameDone(animating: false)).array.isEmpty)

        // Surface lost detaches without destroying; stale frame draws nothing.
        #expect(AndroidMachine.step(&s, event: .surfaceDestroyed).array == [.detachSurface])
        #expect(s.surface == .detached && !s.destroyed)
        #expect(AndroidMachine.step(&s, event: .frame).array.isEmpty)

        // 20 Home/return background trips with cached safe-area replay.
        _ = AndroidMachine.step(&s, event: .insetsChanged(safeAreaPx: SIMD4(96, 0, 72, 0), keyboardPx: 0, scale: 3))
        _ = AndroidMachine.step(&s, event: .surfaceCreated(widthPx: 1080, heightPx: 2400, scale: 3, dark: false))
        _ = AndroidMachine.step(&s, event: .frame)
        _ = AndroidMachine.step(&s, event: .frameDone(animating: false))

        var draws = 0
        for trip in 0..<20 {
            _ = AndroidMachine.step(&s, event: .paused)
            #expect(AndroidMachine.step(&s, event: .surfaceDestroyed).array == [.detachSurface])
            #expect(AndroidMachine.step(&s, event: .wake).array.isEmpty)
            #expect(AndroidMachine.step(&s, event: .frame).array.isEmpty)

            if trip % 2 == 0 {
                #expect(AndroidMachine.step(&s, event: .resumed).array.isEmpty)
                let c = AndroidMachine.step(&s, event: .surfaceCreated(widthPx: 1080, heightPx: 2400, scale: 3, dark: false)).array
                #expect(c.contains(.setSafeArea(SIMD4(32, 0, 24, 0))))
                #expect(c.contains(.scheduleFrame))
            } else {
                let c = AndroidMachine.step(&s, event: .surfaceCreated(widthPx: 1080, heightPx: 2400, scale: 3, dark: false)).array
                #expect(!c.contains(.scheduleFrame))
                #expect(AndroidMachine.step(&s, event: .resumed).array == [.scheduleFrame])
            }
            #expect(AndroidMachine.step(&s, event: .frame).array == [.drawFrame])
            draws += 1
            #expect(AndroidMachine.step(&s, event: .frameDone(animating: false)).array.isEmpty)
        }
        #expect(draws == 20 && !s.destroyed)
    }

    @Test func machineRotationKeyboardInsetsWithoutResizeDarkModeAndBack() {
        var s = AndroidMachineState()
        _ = AndroidMachine.step(&s, event: .resumed)
        _ = AndroidMachine.step(&s, event: .surfaceCreated(widthPx: 1080, heightPx: 2400, scale: 3, dark: true))
        _ = AndroidMachine.step(&s, event: .frame)
        _ = AndroidMachine.step(&s, event: .frameDone(animating: false))

        // Rotate portrait -> landscape.
        let r = AndroidMachine.step(&s, event: .surfaceChanged(widthPx: 2400, heightPx: 1080, scale: 3)).array
        #expect(r == [.resizeSurface(viewport: Vec2(800, 360), scale: 3), .scheduleFrame])

        // Cutout moves while frame already scheduled -> no duplicate ScheduleFrame.
        let cut = AndroidMachine.step(&s, event: .insetsChanged(safeAreaPx: SIMD4(0, 0, 48, 96), keyboardPx: 0, scale: 3)).array
        #expect(cut == [.setSafeArea(SIMD4(0, 0, 16, 32))])
        _ = AndroidMachine.step(&s, event: .frame)
        _ = AndroidMachine.step(&s, event: .frameDone(animating: false))

        // Keyboard opens (900px = 300dp): safeArea unchanged, NO resizeSurface emitted!
        let kb = AndroidMachine.step(&s, event: .insetsChanged(safeAreaPx: SIMD4(0, 0, 48, 96), keyboardPx: 900, scale: 3)).array
        #expect(kb == [.setKeyboardInset(300), .scheduleFrame])
        #expect(s.safeArea == SIMD4(0, 0, 16, 32))
        #expect(s.keyboardInset == 300)

        // Identical insets emit nothing.
        #expect(AndroidMachine.step(&s, event: .insetsChanged(safeAreaPx: SIMD4(0, 0, 48, 96), keyboardPx: 900, scale: 3)).array.isEmpty)

        // Dark mode emits only on change.
        _ = AndroidMachine.step(&s, event: .frame)
        _ = AndroidMachine.step(&s, event: .frameDone(animating: false))
        #expect(AndroidMachine.step(&s, event: .darkModeChanged(true)).array.isEmpty)
        #expect(AndroidMachine.step(&s, event: .darkModeChanged(false)).array == [.setDark(false), .scheduleFrame])

        // Back press scheduling & destroy idempotency.
        _ = AndroidMachine.step(&s, event: .frame)
        _ = AndroidMachine.step(&s, event: .frameDone(animating: false))
        #expect(AndroidMachine.step(&s, event: .backPressed).array == [.dispatchBack])
        #expect(AndroidMachine.step(&s, event: .backDone(consumed: false)).array.isEmpty)
        #expect(AndroidMachine.step(&s, event: .backDone(consumed: true)).array == [.scheduleFrame])
        let dest = AndroidMachine.step(&s, event: .destroy).array
        #expect(dest == [.cancelFrame, .detachSurface, .shutdown])
        #expect(AndroidMachine.step(&s, event: .backPressed).array.isEmpty)
    }

    @Test func machineBackEscapeConsumesPanelModalFieldBlurButNotFocusedButton() {
        // 1. Unfocused panel dismissed by onKey Escape.
        struct PanelApp { var open = true }
        let panelRt = Runtime<PanelApp>(
            state: PanelApp(),
            viewport: Vec2(360, 800),
            pixelScale: 3,
            onKey: { s, ev, _ in
                if ev.key == .escape && s.open {
                    s.open = false
                    return true
                }
                return false
            }
        ) { s, _ in
            var root: El<PanelApp> = col().size(360, 800)
            if s.open { root = root.child(el().key("panel").size(300, 200)) }
            return root
        }
        _ = panelRt.frame(at: 0)
        #expect(AndroidMachine.dispatchBackEscape(to: panelRt, at: 0.01) == true)
        #expect(!panelRt.state.open)
        #expect(AndroidMachine.dispatchBackEscape(to: panelRt, at: 0.02) == false)

        // 2. Focused button must NOT trap Back.
        struct ButtonApp { var clicks = 0 }
        let btnRt = Runtime<ButtonApp>(state: ButtonApp(), viewport: Vec2(360, 800), pixelScale: 3) { _, _ in
            col().size(360, 800).child(
                el().key("btn").role(.button).label("Action").focusable(true)
                    .size(120, 44)
                    .onClick { s in s.clicks += 1 }
            )
        }
        _ = btnRt.frame(at: 0)
        if let pt = btnRt.find("btn") {
            btnRt.pointerMove(to: pt, at: 0.01)
            btnRt.pointerDown(at: pt, at: 0.01)
            btnRt.pointerUp(at: pt, at: 0.01)
            _ = btnRt.frame(at: 0.02)
        }
        #expect(btnRt.state.clicks == 1)
        #expect(btnRt.focusedPath != nil)
        #expect(AndroidMachine.dispatchBackEscape(to: btnRt, at: 0.03) == false)
    }

    // MARK: - 6. Surface Guard (`surface_tests.rs`)

    @Test func surfaceAcquireGuardedAndResizeConfigSafety() {
        // Lost GPU never calls getTexture or reconfigure.
        var getCalls = 0
        var reconfigCalls = 0
        let lostRes: AndroidSurfaceAcquire<UInt32> = AndroidSurfaceGuard.acquireGuarded(
            gpuLost: { true },
            hasSurface: true,
            getTexture: { getCalls += 1; return .ready(1) },
            reconfigure: { reconfigCalls += 1; return .success(()) }
        )
        #expect(lostRes == .missed(.unconfigured))
        #expect(getCalls == 0 && reconfigCalls == 0)

        // Mid-acquire GPU loss skips reconfigure.
        var midLost = false
        let midRes: AndroidSurfaceAcquire<UInt32> = AndroidSurfaceGuard.acquireGuarded(
            gpuLost: { midLost },
            hasSurface: true,
            getTexture: { getCalls += 1; midLost = true; return .outdatedOrLost },
            reconfigure: { reconfigCalls += 1; return .success(()) }
        )
        #expect(midRes == .missed(.unconfigured))
        #expect(getCalls == 1 && reconfigCalls == 0)

        // Single Outdated -> reconfigure -> retry succeeds.
        var attempt = 0
        var rec = 0
        let recovered: AndroidSurfaceAcquire<UInt32> = AndroidSurfaceGuard.acquireGuarded(
            gpuLost: { false },
            hasSurface: true,
            getTexture: { attempt += 1; return attempt == 1 ? .outdatedOrLost : .ready(9) },
            reconfigure: { rec += 1; return .success(()) }
        )
        #expect(recovered == .ready(9))
        #expect(attempt == 2 && rec == 1)

        // Persistent Outdated exhausts 1 retry.
        var outGets = 0
        var outRecs = 0
        let exhausted: AndroidSurfaceAcquire<UInt32> = AndroidSurfaceGuard.acquireGuarded(
            gpuLost: { false },
            hasSurface: true,
            getTexture: { outGets += 1; return .outdatedOrLost },
            reconfigure: { outRecs += 1; return .success(()) }
        )
        #expect(exhausted == .missed(.outdated))
        #expect(outGets == 2 && outRecs == 2)

        // applyResizeConfig keeps previous dimensions & GaveUp health on error.
        var cfg = AndroidSurfaceConfiguration(width: 1080, height: 1920)
        var health = AndroidEmbedSurfaceHealth.ready
        health.step(.missed(.unconfigured))
        #expect(health == .gaveUp)
        let failedResize = AndroidSurfaceGuard.applyResizeConfig(&cfg, surfaceHealth: &health, size: (1440, 2560)) { candidate in
            #expect((candidate.width, candidate.height) == (1440, 2560))
            return .failure(AndroidSurfaceError("refused"))
        }
        if case .success = failedResize { Issue.record("expected failure") }
        #expect((cfg.width, cfg.height) == (1080, 1920))
        #expect(health == .gaveUp)

        // Same dimensions skips configure and resets health to .ready.
        var cfgCalls = 0
        let sameResize = AndroidSurfaceGuard.applyResizeConfig(&cfg, surfaceHealth: &health, size: (1080, 1920)) { _ in
            cfgCalls += 1
            return .success(())
        }
        if case .failure = sameResize { Issue.record("expected success") }
        #expect(cfgCalls == 0 && health == .ready)

        // Accepted resize commits new dimensions & resets health.
        health.step(.missed(.unconfigured))
        let okResize = AndroidSurfaceGuard.applyResizeConfig(&cfg, surfaceHealth: &health, size: (1440, 2560)) { _ in
            cfgCalls += 1
            return .success(())
        }
        if case .failure = okResize { Issue.record("expected success") }
        #expect(cfgCalls == 1 && (cfg.width, cfg.height) == (1440, 2560) && health == .ready)

        // Retrying maxLostRetries reaches .gaveUp.
        var retryHealth = AndroidEmbedSurfaceHealth.ready
        for i in 1..<Int(AndroidEmbedSurfaceHealth.maxLostRetries) {
            #expect(retryHealth.step(.missed(.outdated)) == true)
            #expect(retryHealth == .retrying(failures: UInt8(i)))
        }
        #expect(retryHealth.step(.missed(.outdated)) == false)
        #expect(retryHealth == .gaveUp)
    }

    // MARK: - 7. Page Stack (`stack_tests.rs`)

    @Test func pageStackPushBackEscapeOnCloseRequestKeepRunningAndShutdown() {
        final class Log: @unchecked Sendable {
            var events: [String] = []
        }
        let log = Log()

        struct RootState {}
        struct PrefsState {
            var dirty = true
            var edit = TextEdit("abc")
        }

        let rootApp = App(title: "main", size: Vec2(360, 800), state: RootState()) { _, _ in
            el().key("root").size(360, 800)
        }.onClose { _, _ in
            log.events.append("main:close")
            return true
        }
        let prefsApp = App(title: "prefs", size: Vec2(360, 800), state: PrefsState()) { _, _ in
            col().size(360, 800)
                .child(textInput(key: "prefs-input", \PrefsState.edit).size(240, 40))
                .child(
                    el().key("clear-dirty")
                        .size(120, 40)
                        .onClick { st in st.dirty = false }
                )
        }.onCloseRequest { s, _ in
            log.events.append(s.dirty ? "prefs:defer" : "prefs:allow")
            return s.dirty ? .defer : .close
        }.onClose { _, _ in
            log.events.append("prefs:close")
            return true
        }

        let prefsSpec = AppWindowSpec.fromApp("prefs", prefsApp)
            .onCreated { _ in log.events.append("prefs:created") }
            .onReady { _ in log.events.append("prefs:ready") }

        let stack = AndroidPageStack()
        stack.setInitial([AppWindowSpec.fromApp("main", rootApp).boxed()])
        #expect(stack.depth == 1 && stack.topKey == "main")

        // Push Preferences over Main.
        let prefsHandle = stack.openPage(prefsSpec)
        #expect(stack.depth == 2 && stack.topKey == "prefs")
        #expect(log.events.contains("prefs:created"))
        #expect(!prefsHandle.isReady)

        // First frame marks ready and fires onReady.
        _ = stack.stepTopFrame()
        #expect(prefsHandle.isReady)
        #expect(log.events.contains("prefs:ready"))

        // Tap text field -> Back #1 blurs field without calling onCloseRequest or onClose.
        #expect(stack.tapTop("prefs-input"))
        #expect(stack.topHasFocus)
        #expect(stack.handleBack() == .consumed)
        #expect(!stack.topHasFocus)
        #expect(stack.topKey == "prefs")
        #expect(!log.events.contains("prefs:defer"))

        // Back #2 consults onCloseRequest -> returns .defer -> stays open.
        #expect(stack.handleBack() == .consumed)
        #expect(stack.topKey == "prefs")
        #expect(log.events.contains("prefs:defer"))

        // Clear dirty -> Back #3 allows close, runs onClose, pops and drops non-keepRunning page.
        #expect(stack.tapTop("clear-dirty"))
        #expect(stack.handleBack() == .consumed)
        #expect(stack.depth == 1 && stack.topKey == "main")
        #expect(!stack.hasLiveKey("prefs"))
        #expect(log.events.contains("prefs:close"))

        // Root Back returns .unhandled so the Activity can leave.
        #expect(stack.handleBack() == .unhandled)

        // Secondary keepRunning window via App.window starts hidden, opens via handle, retains across Back.
        var mainWithChild = App(title: "root2", size: Vec2(360, 800), state: RootState()) { _, _ in
            el().key("root2").size(360, 800)
        }.onClose { _, _ in
            log.events.append("root2:close")
            return true
        }
        let childApp = App(title: "drawer", size: Vec2(360, 800), state: RootState()) { _, _ in
            el().key("drawer").size(360, 800)
        }.colorScheme(.light).onClose { _, _ in
            log.events.append("drawer:close")
            return true
        }
        let (_, drawerHandle) = mainWithChild.window(AppWindowSpec.fromApp("drawer", childApp))
        stack.setInitial([AppWindowSpec.fromApp("root2", mainWithChild).boxed()])
        #expect(stack.visibleKeys == ["root2"])
        #expect(stack.hasLiveKey("drawer"))

        // Opening via handle pushes drawer and applies ColorScheme.light despite dark env.
        stack.setDark(true)
        drawerHandle.open()
        #expect(stack.pump() == true)
        #expect(stack.visibleKeys == ["root2", "drawer"])
        #expect(stack.topPage?.runtimeSystemDark == false)

        // Back closes drawer, runs onClose, retains live slot because secondary sets keepRunning.
        #expect(stack.handleBack() == .consumed)
        #expect(stack.visibleKeys == ["root2"])
        #expect(stack.hasLiveKey("drawer"))
        let closeCount = log.events.filter { $0 == "drawer:close" }.count
        // Closing again while already hidden does not double-run onClose.
        drawerHandle.close()
        _ = stack.pump()
        #expect(log.events.filter { $0 == "drawer:close" }.count == closeCount)

        // Reopen and shutdown runs onClose top-to-bottom.
        drawerHandle.show()
        _ = stack.pump()
        log.events.removeAll()
        stack.shutdown()
        #expect(log.events == ["drawer:close", "root2:close"])
        #expect(!drawerHandle.isReady)
    }

    // MARK: - 8. Selection Overlay (`selection_tests.rs`)

    @Test func selectionOverlayCaretTimeoutToolbarAvoidanceDragMagnifierAndSuspendRestore() {
        func anchor(_ x: Float, _ top: Float, _ bottom: Float, _ visible: Bool) -> AndroidHandleAnchor {
            AndroidHandleAnchor(x: x, top: top, bottom: bottom, visible: visible)
        }
        func caretSnap(_ a: AndroidHandleAnchor, rev: UInt64) -> AndroidTouchSelectionSnapshot {
            AndroidTouchSelectionSnapshot(
                kind: .fieldCaret,
                revision: rev,
                start: a,
                contentRect: a.visible ? SIMD4(a.x, a.top, a.x, a.bottom) : .zero
            )
        }
        func rangeSnap(_ s: AndroidHandleAnchor, _ e: AndroidHandleAnchor, _ rect: SIMD4<Float>) -> AndroidTouchSelectionSnapshot {
            AndroidTouchSelectionSnapshot(kind: .fieldRange, revision: 1, start: s, end: e, contentRect: rect)
        }

        // 1. Caret 4s auto-hide and revision tracking.
        var st = AndroidSelectionState()
        #expect(AndroidSelection.step(&st, event: .sync(now: 1.0, snapshot: caretSnap(anchor(40, 10, 30, true), rev: 0), menu: nil)).array.isEmpty)
        #expect(st.mode == .hidden)

        let e1 = AndroidSelection.step(&st, event: .sync(now: 2.0, snapshot: caretSnap(anchor(40, 10, 30, true), rev: 1), menu: nil)).array
        #expect(st.wakeAfterSeconds(now: 2.0) == AndroidSelection.caretHandleTimeoutSeconds)
        #expect(e1.count == 1)

        #expect(AndroidSelection.step(&st, event: .tick(now: 5.9)).array.isEmpty)
        let e2 = AndroidSelection.step(&st, event: .tick(now: 6.0)).array
        #expect(e2 == [.apply(AndroidSelectionPresentation())])
        #expect(st.mode == .hidden)

        // 2. Toolbar avoidance clears 48dp handle foot.
        let actions: AndroidToolbarActions = [.cut, .copy, .paste]
        let snap = rangeSnap(anchor(20, 100, 120, true), anchor(110, 100, 120, true), SIMD4(20, 100, 110, 120))
        let e3 = AndroidSelection.step(&st, event: .sync(now: 7.0, snapshot: snap, menu: actions)).array
        if case .apply(let pres) = e3.first {
            #expect(pres.toolbarActions == actions)
            #expect(pres.toolbarRect == SIMD4(20, 100, 110, 120 + AndroidSelection.handleTargetDp))
        } else {
            Issue.record("expected Apply effect")
        }

        // 3. Drag hides toolbar, tracks magnifier midpoint, reopens toolbar on release.
        let grab = AndroidSelection.step(&st, event: .handleGrab(handle: .end, x: 110, y: 110)).array
        #expect(grab.contains(.resolveTextMenu(nil)))
        #expect(grab.contains(.grabHandle(handle: .end, x: 110, y: 110)))
        if case .apply(let p)? = grab.last {
            #expect(p.toolbarActions.isEmpty)
            #expect(p.magnifier == Vec2(110, 110))
        }
        let rel = AndroidSelection.step(&st, event: .handleRelease(now: 7.5)).array
        #expect(rel.contains(.releaseHandle))
        #expect(rel.contains(.requestTextMenu))

        // 4. Home/rotation Suspend & Resume restores handles and requests toolbar.
        _ = AndroidSelection.step(&st, event: .sync(now: 8.0, snapshot: snap, menu: [.copy]))
        #expect(AndroidSelection.step(&st, event: .suspend).array == [.apply(AndroidSelectionPresentation())])
        _ = AndroidSelection.step(&st, event: .resume)
        let res = AndroidSelection.step(&st, event: .sync(now: 9.0, snapshot: snap, menu: nil)).array
        #expect(res.contains(.requestTextMenu))

        // 5. Toolbar actions filtering & JNI codes.
        let menu = PopupMenu()
            .item(PopupMenuItem(id: "cut", title: "Cut", enabled: false))
            .item(PopupMenuItem(id: "copy", title: "Copy", enabled: true))
            .item(PopupMenuItem(id: "paste", title: "Paste", enabled: true))
            .item(PopupMenuItem(id: "select-all", title: "Select All", enabled: true))
        let nonempty = AndroidToolbarActions.fromPopupMenu(menu, canSelectAll: true)
        #expect(!nonempty.contains(.cut) && nonempty.contains(.copy) && nonempty.contains(.paste) && nonempty.contains(.selectAll))
        let emptyField = AndroidToolbarActions.fromPopupMenu(menu, canSelectAll: false)
        #expect(!emptyField.contains(.selectAll))
        #expect(AndroidToolbarActions.actionId(forCode: AndroidToolbarActionCode.cut) == "cut")
        #expect(AndroidToolbarActions.actionId(forCode: AndroidToolbarActionCode.dismissed) == nil)
        #expect(AndroidSelectionHandleKind.fromJni(2) == .caret)
        #expect(AndroidSelectionHandleKind.fromJni(99) == nil)
        #expect(AndroidSelection.mergeWake(5.0, 2.0) == 2.0)
    }

    // MARK: - 9. Haptics (`haptics_tests.rs`)

    @Test func hapticsConstantsApiLevelTiersCooldownAndFlush() {
        #expect(AndroidHapticFeedbackConstants.longPress == 0)
        #expect(AndroidHapticFeedbackConstants.virtualKey == 1)
        #expect(AndroidHapticFeedbackConstants.keyboardTap == 3)
        #expect(AndroidHapticFeedbackConstants.clockTick == 4)
        #expect(AndroidHapticFeedbackConstants.contextClick == 6)
        #expect(AndroidHapticFeedbackConstants.confirm == 16)
        #expect(AndroidHapticFeedbackConstants.reject == 17)
        #expect(AndroidHapticFeedbackConstants.segmentTick == 26)
        #expect(AndroidHapticFeedbackConstants.segmentFrequentTick == 27)

        let all: [AndroidHapticCue] = [
            .selection, .impactLight, .impactMedium, .impactHeavy, .impactSoft, .impactRigid,
            .notifySuccess, .notifyWarning, .notifyError,
        ]
        #expect(all.map { AndroidHaptics.feedbackConstant(for: $0, apiLevel: 21) } == [4, 1, 3, 0, 4, 3, 1, 3, 0])
        #expect(all.map { AndroidHaptics.feedbackConstant(for: $0, apiLevel: 26) } == [4, 1, 3, 6, 4, 6, 1, 3, 0])
        #expect(all.map { AndroidHaptics.feedbackConstant(for: $0, apiLevel: 30) } == [4, 1, 3, 6, 4, 6, 16, 3, 17])
        #expect(all.map { AndroidHaptics.feedbackConstant(for: $0, apiLevel: 35) } == [26, 1, 3, 6, 27, 6, 16, 3, 17])

        // 30 ms cooldown coalesces rapid identical cues.
        var cooldown = AndroidHapticCooldown()
        #expect(cooldown.shouldFire(.selection, at: 1.000) == true)
        #expect(cooldown.shouldFire(.selection, at: 1.015) == false)
        #expect(cooldown.shouldFire(.notifySuccess, at: 1.015) == true)
        #expect(cooldown.shouldFire(.selection, at: 1.031) == true)

        // Flush delivers FIFO when play == true and discards when play == false.
        var played: [Int32] = []
        AndroidHaptics.flushWith([Haptic.success, Haptic.selection], apiLevel: 35, play: true) { played.append($0) }
        #expect(played == [AndroidHapticFeedbackConstants.confirm, AndroidHapticFeedbackConstants.segmentTick])

        played.removeAll()
        AndroidHaptics.flushWith([Haptic.error, Haptic.impact(.heavy)], apiLevel: 35, play: false) { played.append($0) }
        #expect(played.isEmpty)
    }

    // MARK: - 10. Document Picker (`picker_tests.rs`)

    @Test func pickerCoordinatorMimeMappingFallbackNamesAndRefusals() throws {
        // MIME mapping
        #expect(AndroidPicker.openMimeTypes(filters: []) == ("*/*", []))
        #expect(AndroidPicker.openMimeTypes(filters: [("Images", ["png"])]) == ("image/png", []))
        #expect(AndroidPicker.openMimeTypes(filters: [("Data", ["csv", "json"])]) == ("*/*", ["text/csv", "application/json"]))
        #expect(AndroidPicker.openMimeTypes(filters: [("Any", ["png", "*"])]) == ("*/*", []))
        #expect(AndroidPicker.openMimeTypes(filters: [("Unknown", ["xyz123"])]) == ("*/*", []))
        #expect(AndroidPicker.createMimeType(fileName: "note.txt", filters: []) == "text/plain")
        #expect(AndroidPicker.createMimeType(fileName: "untitled", filters: [("PDF", ["pdf"])]) == "application/pdf")
        #expect(AndroidPicker.createMimeType(fileName: "untitled", filters: []) == "application/octet-stream")
        #expect(AndroidPicker.extensionToMime(".WEBP") == "image/webp")
        #expect(AndroidPicker.extensionToMime("wasm") == "application/wasm")
        #expect(AndroidPicker.extensionToMime("unknownext") == nil)

        // Fallback display name percent-decoding & splitting.
        #expect(AndroidPicker.fallbackDisplayName("content://com.android.externalstorage.documents/document/primary%3ADocuments%2Fmy%20file.txt") == "my file.txt")
        #expect(AndroidPicker.fallbackDisplayName("content://docs/photo.png?foo=1#bar") == "photo.png")
        #expect(AndroidPicker.fallbackDisplayName("content://docs/") == "document")

        // Coordinator end-to-end open + save + stale-ID fencing + refusals.
        final class Store: @unchecked Sendable {
            var docs: [String: Data] = ["content://docs/1": Data("hello saf".utf8)]
        }
        let store = Store()
        let coord = AndroidDocumentPickCoordinator()
        var received: [AndroidDocumentPickOutcome] = []

        let opts = FileDialogOptions().filter("Images", extensions: ["png"])
        let reqId = coord.request(kind: .open, multiple: false, handles: true, options: opts) { received.append($0) }
        #expect(reqId != nil)

        guard case .start(let req) = coord.takePick() else {
            Issue.record("expected .start")
            return
        }
        #expect(req.action == .open(multiple: false))
        #expect(req.mimeType == "image/png")
        #expect(coord.takePick() == .none)

        // Stale ID is ignored.
        #expect(coord.deliverPick(id: req.id + 99, answer: .cancelled) { uri in
            AndroidDocumentProvider(uri: uri, read: { _ in Data() }, write: { _, _ in })
        } == false)

        // Matching ID delivers readable/writable RuneFileHandle with path == nil.
        #expect(coord.deliverPick(
            id: req.id,
            answer: .picked([AndroidPickedDocument(uri: "content://docs/1", name: "photo.png")])
        ) { uri in
            AndroidDocumentProvider(
                uri: uri,
                read: { u in store.docs[u] ?? Data() },
                write: { u, d in store.docs[u] = d }
            )
        } == true)

        if case .handles(let handles?)? = received.last, let h = handles.first {
            #expect(h.name == "photo.png")
            #expect(h.path == nil)
            #expect(try h.readData() == Data("hello saf".utf8))
            try h.writeData(Data("updated".utf8))
            #expect(store.docs["content://docs/1"] == Data("updated".utf8))
        } else {
            Issue.record("expected delivered handle")
        }

        // Folder and path-based requests are refused immediately.
        var refusedErr: FileDialogError?
        _ = coord.request(kind: .folder, handles: true) { outcome in
            if case .failure(let err) = outcome { refusedErr = err }
        }
        #expect(coord.takePick() == .refused)
        #expect(refusedErr?.message == AndroidPicker.errFolderUnsupported)

        refusedErr = nil
        _ = coord.request(kind: .open, handles: false) { outcome in
            if case .failure(let err) = outcome { refusedErr = err }
        }
        #expect(coord.takePick() == .refused)
        #expect(refusedErr?.message == AndroidPicker.errPathUnsupported)
    }

    // MARK: - 11. Clipboard & URL Opener (`clipboard/android_tests.rs`)

    @Test func clipboardPrepareFormAssembleContentProviderUriAndUrlOpener() {
        // Minimal valid 1x1 PNG header + IHDR (24+ bytes).
        let validPng = Data([
            0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
            0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
            0x00, 0x00, 0x00, 0x02, 0x00, 0x00, 0x00, 0x01,
            0x08, 0x06, 0x00, 0x00, 0x00,
        ])
        let img = ClipboardImage.fromPNG(validPng)
        #expect(img != nil)

        #expect(AndroidClipboard.prepareForm(.plain("hello")) == .success(.text("hello")))
        #expect(AndroidClipboard.prepareForm(AndroidClipboardWrite(content: ClipboardContent("hi", html: "<b>hi</b>"))) ==
            .success(.html(text: "hi", html: "<b>hi</b>")))
        #expect(AndroidClipboard.prepareForm(AndroidClipboardWrite(content: ClipboardContent("cap", html: "<img/>", image: img))) ==
            .success(.image(validPng)))
        #expect(AndroidClipboard.prepareForm(.plain("top-secret", secret: true)) == .success(.secret("top-secret")))

        // Files-only fails instead of wiping clipboard; files with fallback text writes text.
        let filesOnly = AndroidClipboardWrite(content: ClipboardContent("", files: [URL(fileURLWithPath: "/tmp/a.txt")]))
        if case .success = AndroidClipboard.prepareForm(filesOnly) {
            Issue.record("files-only must fail")
        }
        let filesWithText = AndroidClipboardWrite(content: ClipboardContent("fallback", files: [URL(fileURLWithPath: "/tmp/a.txt")]))
        #expect(AndroidClipboard.prepareForm(filesWithText) == .success(.text("fallback")))

        // assembleContent: empty & invalid PNG -> nil.
        #expect(AndroidClipboard.assembleContent(text: nil, html: nil, png: nil) == nil)
        #expect(AndroidClipboard.assembleContent(text: nil, html: "", png: Data("not a png".utf8)) == nil)

        // Image-only clip sets isRich == true and hasPlain == false.
        let imgOnly = AndroidClipboard.assembleContent(text: nil, html: nil, png: validPng)
        #expect(imgOnly?.text == "")
        #expect(imgOnly?.isRich == true)
        #expect(imgOnly?.hasPlain == false)
        #expect(imgOnly?.image?.pngData == validPng)

        // Oversized HTML dropped while text stays.
        let huge = String(repeating: "x", count: AndroidClipboard.maxRichBytes + 1)
        let capped = AndroidClipboard.assembleContent(text: "ok", html: huge, png: nil)
        #expect(capped?.text == "ok" && capped?.html == nil)

        // In-memory backend revision & sensitivity tracking.
        let backend = InMemoryAndroidClipboardBackend()
        #expect(backend.revision() == 0)
        _ = backend.write(.plain("pw", secret: true))
        #expect(backend.isLastWriteSensitive && backend.revision() == 1 && backend.readText() == "pw")
        _ = backend.clear()
        #expect(backend.readContent(all: true) == nil && backend.revision() == 2)

        // RuneClipboardProvider URI validation.
        let uri = AndroidClipboard.providerImageUri(packageName: "dev.rune.app", token: "abc-123")
        #expect(AndroidClipboard.parseProviderImageToken(uri: uri, packageName: "dev.rune.app") == "abc-123")
        #expect(AndroidClipboard.parseProviderImageToken(uri: uri, packageName: "other.pkg") == nil)

        // AndroidUrlOpener allows https/mailto and rejects javascript/file.
        var opened: [String] = []
        if case .failure = AndroidUrlOpener.open("https://example.com", via: { opened.append($0); return true }) {
            Issue.record("https should succeed")
        }
        #expect(opened == ["https://example.com"])
        if case .success = AndroidUrlOpener.open("javascript:alert(1)", via: { _ in true }) {
            Issue.record("javascript: must be rejected")
        }
    }

    // MARK: - 12. TalkBack Focusable, Scroll Throttle & Bridge (`focusable_tests.rs`, `throttle_tests.rs`, `bridge.rs`)

    @Test func talkBackFocusableGroupingAndBoundsQuery() {
        let update = AndroidA11yTreeUpdate(
            root: 1,
            focus: 1,
            nodes: [
                (1, AndroidA11yNodeData(role: .window, label: "Gallery", children: [2, 3], bounds: AndroidA11yRect(x0: 0, y0: 0, x1: 360, y1: 800), transform: .scale(2.0))),
                (2, AndroidA11yNodeData(role: .scrollView, children: [4], bounds: AndroidA11yRect(x0: 0, y0: 0, x1: 360, y1: 800), transform: .translate(dx: 0, dy: -50))),
                (3, AndroidA11yNodeData(role: .other, label: "Saved")),
                (4, AndroidA11yNodeData(role: .group, children: [5, 6, 7, 10, 30])),
                (5, AndroidA11yNodeData(role: .label, value: "Welcome", bounds: AndroidA11yRect(x0: 16, y0: 100, x1: 200, y1: 124))),
                (6, AndroidA11yNodeData(role: .button, label: "Continue", actions: [.click, .focus])),
                (7, AndroidA11yNodeData(role: .label, value: "   ")),
                (10, AndroidA11yNodeData(role: .listItem, label: "Wi-Fi Connected", children: [11, 12], bounds: AndroidA11yRect(x0: 0, y0: 200, x1: 300, y1: 248))),
                (11, AndroidA11yNodeData(role: .label, value: "Wi-Fi")),
                (12, AndroidA11yNodeData(role: .label, value: "Connected")),
                (30, AndroidA11yNodeData(role: .heading, label: "Settings", children: [31], bounds: AndroidA11yRect(x0: 0, y0: 260, x1: 300, y1: 290))),
                (31, AndroidA11yNodeData(role: .label, value: "Settings")),
            ]
        )

        var idx = AndroidA11yTreeIndex()
        idx.applyUpdate(update)
        #expect(idx.focusIsRoot == true)
        #expect(idx.propsForNode(1) == AndroidA11yNodeProps())
        #expect(idx.propsForNode(2) == AndroidA11yNodeProps())
        #expect(idx.propsForNode(5) == AndroidA11yNodeProps(screenReaderFocusable: true, heading: false))
        #expect(idx.propsForNode(6) == AndroidA11yNodeProps())
        #expect(idx.propsForNode(7) == AndroidA11yNodeProps())
        #expect(idx.propsForNode(10) == AndroidA11yNodeProps(screenReaderFocusable: true, heading: false))
        #expect(idx.propsForNode(11) == AndroidA11yNodeProps())
        #expect(idx.propsForNode(12) == AndroidA11yNodeProps())
        #expect(idx.propsForNode(30) == AndroidA11yNodeProps(screenReaderFocusable: true, heading: true))
        #expect(idx.propsForNode(31) == AndroidA11yNodeProps())

        // Scale 2.0 + translate(0, -50): x=[32, 400], y=[(100-50)*2=100, (124-50)*2=148].
        #expect(idx.indexedBounds(for: 5) == [32, 100, 400, 148])
        let flags = idx.flagsForQuery(AndroidA11yNodeQuery(
            className: "android.widget.TextView",
            boundsPx: [32, 100, 400, 148],
            contentDescription: "Welcome"
        ))
        #expect(flags == AndroidA11yFlags.screenReaderFocusable)

        // Heading query returns both flags; grouped Label returns 0.
        let headingFlags = idx.flagsForQuery(AndroidA11yNodeQuery(
            className: "android.view.View",
            boundsPx: [0, 420, 600, 480],
            contentDescription: "Settings",
            childCount: 1
        ))
        #expect(headingFlags == (AndroidA11yFlags.screenReaderFocusable | AndroidA11yFlags.heading))
    }

    @Test func a11yScrollThrottlePacingFlingAndStaleWakeFencing() {
        var seq = Seq()
        var state = AndroidA11yThrottle.State.rest

        // At rest: every frame syncs immediately.
        for i in 0..<4 {
            #expect(AndroidA11yThrottle.step(seq: &seq, state: &state, event: .frame(now: Double(i) * 0.008, scrolling: false)).array == [.syncNow])
            #expect(state == .rest)
        }

        // First scroll frame syncs immediately; frame 8 ms later holds and schedules 92 ms wake.
        #expect(AndroidA11yThrottle.step(seq: &seq, state: &state, event: .frame(now: 1.0, scrolling: true)).array == [.syncNow])
        let held = AndroidA11yThrottle.step(seq: &seq, state: &state, event: .frame(now: 1.008, scrolling: true)).array
        guard case .wakeAfter(let attempt, let delay)? = held.first else {
            Issue.record("expected wakeAfter")
            return
        }
        #expect(abs(delay - 0.092) < 1e-6)

        // Frames inside 100 ms cooldown emit nothing.
        for ms in [16.0, 33.0, 50.0, 99.0] {
            #expect(AndroidA11yThrottle.step(seq: &seq, state: &state, event: .frame(now: 1.0 + ms / 1000.0, scrolling: true)).array.isEmpty)
        }

        // Resting frame flushes immediately and invalidates stale wake attempt.
        #expect(AndroidA11yThrottle.step(seq: &seq, state: &state, event: .frame(now: 1.05, scrolling: false)).array == [.syncNow])
        #expect(state == .rest)
        #expect(AndroidA11yThrottle.step(seq: &seq, state: &state, event: .wake(attempt: attempt, now: 1.1, scrolling: false)).array.isEmpty)

        // 1-second 120 Hz fling syncs ~10 times spaced >= 100 ms apart.
        var syncTimes: [Double] = []
        for frame in 0..<120 {
            let now = 2.0 + Double(frame) / 120.0
            let effs = AndroidA11yThrottle.step(seq: &seq, state: &state, event: .frame(now: now, scrolling: true)).array
            if effs.contains(.syncNow) { syncTimes.append(now) }
        }
        #expect((9...11).contains(syncTimes.count))
        for i in 1..<syncTimes.count {
            #expect(syncTimes[i] - syncTimes[i - 1] >= AndroidA11yThrottle.scrollSyncIntervalSeconds - 1e-9)
        }

        // Reset returns to rest.
        #expect(AndroidA11yThrottle.step(seq: &seq, state: &state, event: .reset).array.isEmpty)
        #expect(state == .rest)
    }

    @Test func logcatSanitizeBridgeContractsAndHostCoordinator() {
        #expect(AndroidLogcat.tag == "Rune")
        #expect(AndroidLogcat.sanitize("ok\0line") == "ok line")
        var logged: [(AndroidLogPriority, String, String)] = []
        AndroidLogcat.write(priority: .error, text: "boom\0x") { p, t, m in logged.append((p, t, m)) }
        #expect(logged.count == 1 && logged[0].0 == .error && logged[0].1 == "Rune" && logged[0].2 == "boom x")

        // Bridge contract table covers all RuneView & RuneClipboard native methods and callbacks.
        #expect(AndroidBridgeContracts.runeViewNativeMethods.count == 74)
        #expect(AndroidBridgeContracts.runeClipboardNativeMethods.count == 1)
        #expect(AndroidBridgeContracts.runeViewCallbacks.count == 22)
        #expect(AndroidBridgeContracts.runeClipboardCallbacks.count == 7)

        #expect(AndroidBridgeContracts.runeViewNativeMethods.contains {
            $0.methodName == "nativeUserPresenceResult" && $0.signature == "(JILjava/lang/String;)V"
        })
        #expect(AndroidBridgeContracts.runeViewCallbacks.contains {
            $0.methodName == "startUserPresence" && $0.signature == "(JLjava/lang/String;Ljava/lang/String;Z)V"
        })
        let methods = Dictionary(uniqueKeysWithValues: AndroidBridgeContracts.runeViewNativeMethods.map { ($0.methodName, $0.signature) })
        let callbacks = Dictionary(uniqueKeysWithValues: AndroidBridgeContracts.runeViewCallbacks.map { ($0.methodName, $0.signature) })
        #expect(methods["nativeInit"] == "(Ljava/lang/String;)V")
        #expect(methods["nativeCommitContent"] == "(Ljava/lang/String;[BLjava/lang/String;)Z")
        #expect(methods["nativeReattach"] == "(J)Z")
        #expect(methods["nativeSaveState"] == "()[B")
        #expect(methods["nativeBackProgressed"] == "(FFI)V")
        #expect(methods["nativeA11yNodeSemantics"] == "(IILjava/lang/String;IIIIZLjava/lang/String;Ljava/lang/String;IZZ)Ljava/lang/String;")
        #expect(callbacks["setImeState"] == "(ZZIILjava/lang/String;ZIIIIZ)V")
        #expect(callbacks["updateSelectionUi"] == "(ZFFFZFFFZFFFZFFI[Ljava/lang/String;Ljava/lang/String;FFFF)V")
        #expect(callbacks["setExcludeFromCapture"] == "(Z)V")
        #expect(callbacks["getCredentials"] == "()Ldev/rune/RuneCredentials;")
        #expect(AndroidBridgeContracts.runeClipboardNativeMethods.first?.methodName == "nativeOnRevisionChanged")

        // HostCoordinator drives surface + page stack + Back end-to-end.
        struct S {}
        let host = AndroidHostCoordinator()
        host.pages.setInitial([AppWindowSpec.fromApp("main", App(title: "main", size: Vec2(360, 800), state: S()) { _, _ in
            el().key("root").size(360, 800)
        }).boxed()])
        _ = host.handle(.resumed)
        _ = host.handle(.surfaceCreated(widthPx: 1080, heightPx: 2400, scale: 3, dark: true))
        #expect(host.surface.isAttached && host.surface.generation == 1 && host.scheduledFrames == 1)
        _ = host.handle(.frame)
        #expect(host.handleBack() == false)
        _ = host.handle(.destroy)
        #expect(host.didShutdown && !host.surface.isAttached)
    }
}
