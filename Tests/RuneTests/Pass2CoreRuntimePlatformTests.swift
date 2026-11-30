import Foundation
import Testing
@testable import Rune
import RuneMotion
import RuneRef

// MARK: - 1. Cx.pressOnReturn() (#2923)

@Suite("Pass2 Cx.pressOnReturn (#2923)", .serialized)
struct Pass2PressOnReturnTests {
    struct State: Sendable {
        var optIn: Bool = true
        var useOnKey: Bool = false
        var log: [String] = []
    }

    private func makeRuntime(optIn: Bool = true, useOnKey: Bool = false) -> Runtime<State> {
        let rt = Runtime<State>(
            state: State(optIn: optIn, useOnKey: useOnKey),
            viewport: Vec2(400, 300),
            pixelScale: 1
        ) { state, cx in
            if state.optIn {
                cx.pressOnReturn()
            }
            var actionBtn: El<State> = el()
                .key("action")
                .size(100, 30)
                .focusable()
                .onClick { s, _ in s.log.append("action") }
            if state.useOnKey {
                actionBtn = actionBtn.onKey { s, ev, _ in
                    if ev.key == .enter {
                        s.log.append("onKey")
                        return true
                    }
                    return false
                }
            }
            let passive: El<State> = el()
                .key("passive")
                .size(100, 30)
                .focusable()
            let defaultBtn: El<State> = el()
                .key("confirm")
                .size(100, 30)
                .focusable()
                .defaultButton()
                .onClick { s, _ in s.log.append("confirm") }
            return col()
                .size(400, 300)
                .child(actionBtn)
                .child(passive)
                .child(defaultBtn)
        }
        _ = rt.frame(at: 0)
        return rt
    }

    @Test("Opt-in activates focused control on unmodified Return and preempts defaultButton")
    func optInPreemptsDefaultButton() {
        let rt = makeRuntime(optIn: true)
        rt.update(at: 0.01) { _, tx in tx.focus("action") }
        _ = rt.frame(at: 0.02)

        let handled = rt.keyDown(KeyEvent(key: .enter, mods: .none), at: 0.05)
        #expect(handled)
        #expect(rt.state.log == ["action"])

        // Held Return repeat does not double-fire.
        let repeatHandled = rt.keyDown(KeyEvent(key: .enter, mods: .none), isRepeat: true, at: 0.1)
        #expect(repeatHandled)
        #expect(rt.state.log == ["action"])

        // Modified Return does not activate the control.
        let cmdReturn = rt.keyDown(KeyEvent(key: .enter, mods: Mods(cmd: true)), at: 0.15)
        #expect(!cmdReturn)
        #expect(rt.state.log == ["action"])
    }

    @Test("Without opt-in Return goes to defaultButton; stopping opt-in reverts behavior")
    func defaultOffAndDynamicRevert() {
        let rt = makeRuntime(optIn: false)
        rt.update(at: 0.01) { _, tx in tx.focus("action") }
        _ = rt.frame(at: 0.02)

        #expect(rt.keyDown(KeyEvent(key: .enter, mods: .none), at: 0.05))
        #expect(rt.state.log == ["confirm"])

        // Enable opt-in -> Return presses focused button.
        rt.update(at: 0.1) { s, _ in s.optIn = true }
        _ = rt.frame(at: 0.11)
        #expect(rt.keyDown(KeyEvent(key: .enter, mods: .none), at: 0.15))
        #expect(rt.state.log == ["confirm", "action"])

        // Stop calling cx.pressOnReturn() -> reverts to defaultButton.
        rt.update(at: 0.2) { s, _ in s.optIn = false }
        _ = rt.frame(at: 0.21)
        #expect(rt.keyDown(KeyEvent(key: .enter, mods: .none), at: 0.25))
        #expect(rt.state.log == ["confirm", "action", "confirm"])
    }

    @Test("Focusable control without onClick does not swallow Return ahead of defaultButton; onKey wins")
    func passiveFocusableAndOnKeyPrecedence() {
        let rt = makeRuntime(optIn: true)
        rt.update(at: 0.01) { _, tx in tx.focus("passive") }
        _ = rt.frame(at: 0.02)

        #expect(rt.keyDown(KeyEvent(key: .enter, mods: .none), at: 0.05))
        #expect(rt.state.log == ["confirm"])

        let rtKey = makeRuntime(optIn: true, useOnKey: true)
        rtKey.update(at: 0.01) { _, tx in tx.focus("action") }
        _ = rtKey.frame(at: 0.02)
        #expect(rtKey.keyDown(KeyEvent(key: .enter, mods: .none), at: 0.05))
        #expect(rtKey.state.log == ["onKey"])
    }
}

// MARK: - 2. Programmatic PointerMode (#2924)

@Suite("Pass2 Programmatic PointerMode (#2924)", .serialized)
struct Pass2PointerModeTests {
    struct GrabFail: Error, Equatable {}

    @Test("PointerMode constructors, flags, and encoding")
    func pointerModeValueSemantics() {
        #expect(PointerMode.free == PointerMode(grab: .none, hidden: false))
        #expect(!PointerMode.free.isTaken)
        #expect(PointerMode.hidden().hidden && PointerMode.hidden().grab == .none && PointerMode.hidden().isTaken)
        #expect(PointerMode.confined().grab == .confined && !PointerMode.confined().hidden && PointerMode.confined().isTaken)
        #expect(PointerMode.locked().grab == .locked && PointerMode.locked().hidden && PointerMode.locked().isTaken)
        #expect(PointerMode.confined().withHidden(true).hidden)
        #expect(PointerMode.locked().withGrab(.none) == PointerMode.hidden())
        #expect(PointerMode.free.encodedUInt8 != PointerMode.locked().encodedUInt8)
    }

    @Test("Programmatic pointer mode state machine releases on focus loss and restores on return")
    func programmaticStateMachineFocusLifecycle() {
        var state = ProgrammaticPointerState.free
        let reqEffects = stepProgrammaticPointerMode(state: &state, event: .set(mode: .locked(), focused: true, supported: true))
        #expect(reqEffects == [.sync])
        #expect(state.requested == .locked())
        #expect(state.applied == .free)

        let appliedEffects = stepProgrammaticPointerMode(state: &state, event: .applied(.locked()))
        #expect(appliedEffects.isEmpty)
        #expect(state.applied == .locked())

        // Focus loss releases pointer and keeps desired mode for focus return.
        let lostEffects = stepProgrammaticPointerMode(state: &state, event: .focus(focused: false, supported: true))
        #expect(lostEffects == [.sync])
        #expect(state.applied == .free)
        #expect(state.requested == .locked())

        // Focus return re-requests saved mode.
        let gainEffects = stepProgrammaticPointerMode(state: &state, event: .focus(focused: true, supported: true))
        #expect(gainEffects == [.sync])
        #expect(state.requested == .locked())

        // Requesting .free while unfocused cancels pending restore.
        _ = stepProgrammaticPointerMode(state: &state, event: .focus(focused: false, supported: true))
        let cancelEffects = stepProgrammaticPointerMode(state: &state, event: .set(mode: .free, focused: false, supported: true))
        #expect(cancelEffects.isEmpty)
        let gainAfterCancel = stepProgrammaticPointerMode(state: &state, event: .focus(focused: true, supported: true))
        #expect(gainAfterCancel.isEmpty)
    }

    @Test("WindowPointerGrab fallback semantics and idempotent sync")
    func windowPointerGrabFallbacksAndIdempotency() {
        // Locked falls back to Confined on X11-like error.
        let fallback = WindowPointerGrab.applyGrabMode(.locked) { target -> Result<Void, GrabFail> in
            target == .locked ? .failure(GrabFail()) : .success(())
        }
        #expect(fallback == .success(.confined))

        // Locked failing both returns combined PointerGrabError.
        let bothFail = WindowPointerGrab.applyGrabMode(.locked) { _ -> Result<Void, GrabFail> in
            .failure(GrabFail())
        }
        #expect(bothFail == .failure(PointerGrabError(locked: GrabFail(), confined: GrabFail())))

        // Confined failing (macOS) degrades to .none and never upgrades to .locked.
        var triedLocked = false
        let macConfined = WindowPointerGrab.applyGrabMode(.confined) { target -> Result<Void, GrabFail> in
            if target == .locked { triedLocked = true }
            return .failure(GrabFail())
        }
        #expect(macConfined == .success(.none))
        #expect(!triedLocked)

        // Idempotent sync avoids redundant OS calls.
        let rt = Runtime<Int>(state: 0, viewport: Vec2(300, 200), pixelScale: 1) { _, _ in
            el().size(300, 200)
        }
        rt.setPointerLockPolicy(.immediate)
        rt.setPointerMode(.locked(), at: 0)
        var grab = WindowPointerGrab()
        var calls = 0
        _ = grab.sync(runtime: rt, focused: true) { _ -> Result<Void, GrabFail> in
            calls += 1
            return .success(())
        }
        #expect(calls == 1)
        #expect(rt.pointerMode == .locked())
        _ = grab.sync(runtime: rt, focused: true) { _ -> Result<Void, GrabFail> in
            calls += 1
            return .success(())
        }
        #expect(calls == 1)

        // Motion scaling & cursor resolution.
        #expect(WindowPointerGrab.resolveCursor(.pointer, hideCursor: true, focused: true) == .hidden)
        #expect(WindowPointerGrab.resolveCursor(.pointer, hideCursor: false, focused: true) == .pointer)
        let scaled = WindowPointerGrab.scaleMotion(dx: 10, dy: -6, scaleFactor: 2, isLogicalPoints: false)
        #expect(scaled == Vec2(5, -3))
    }

    @Test("Runtime diverts pointer input when locked, accumulates raw deltas/buttons, and lets Escape pass through")
    func runtimeLockedDiversionAndEscapePassthrough() {
        struct GameState: Sendable {
            var clicks = 0
            var escapes = 0
            var seenMode: PointerMode = .free
            var rawDx: Float = 0
            var rawButtons: [PointerButtonEvent] = []
        }

        let rt = Runtime<GameState>(
            state: GameState(),
            viewport: Vec2(300, 200),
            pixelScale: 1,
            onKey: { state, ev, tx in
                if ev.key == .escape {
                    state.escapes += 1
                    state.rawDx += tx.takeRawPointerMotion().x
                    state.rawButtons.append(contentsOf: tx.takeRawPointerButtons())
                    return true
                }
                return false
            }
        ) { state, cx in
            let mode = cx.pointerMode
            return el()
                .key("arena")
                .size(300, 200)
                .onClick { s, tx in
                    s.clicks += 1
                    s.seenMode = mode
                    tx.setPointerMode(.locked())
                }
        }
        rt.setPointerLockPolicy(.immediate)
        _ = rt.frame(at: 0)

        // Click requests .locked()
        rt.pointerDown(at: Vec2(50, 50), at: 0.01)
        rt.pointerUp(at: Vec2(50, 50), at: 0.02)
        _ = rt.frame(at: 0.03)
        #expect(rt.state.clicks == 1)
        #expect(rt.requestedPointerMode == .locked())

        // Host applies .locked()
        rt.reportAppliedPointerMode(.locked(), at: 0.04)
        #expect(rt.pointerMode == .locked())
        #expect(rt.divertsPointerInput)
        #expect(rt.wantsRawPointerMotion)

        // Pointer down/up while locked diverts away from UI clicks and records raw buttons.
        rt.pointerDown(at: Vec2(50, 50), button: .primary, at: 0.05)
        rt.pointerUp(at: Vec2(50, 50), button: .primary, at: 0.06)
        rt.pointerMotion(dx: 12, dy: -4, at: 0.07)
        #expect(rt.state.clicks == 1)

        // Escape passes through to app onKey (does NOT auto-release programmatic mode) and drains raw buffers.
        let escHandled = rt.keyDown(KeyEvent(key: .escape, mods: .none), at: 0.08)
        #expect(escHandled)
        #expect(rt.state.escapes == 1)
        #expect(rt.pointerMode == .locked())
        #expect(rt.state.rawDx == 12)
        #expect(rt.state.rawButtons == [.down(.primary), .up(.primary)])

        // Buffers drained cleanly.
        #expect(rt.takeRawPointerMotion() == .zero)
        #expect(rt.takeRawPointerButtons().isEmpty)

        // Focus loss releases applied mode while retaining requested mode for focus return.
        rt.dispatchFocus(false, at: 0.1)
        #expect(rt.pointerMode == .free)
        #expect(rt.pointerGrabDesire(focused: false).grab == .none)
        #expect(rt.requestedPointerMode == .locked())
        rt.dispatchFocus(true, at: 0.12)
        #expect(rt.requestedPointerMode == .locked())
        #expect(rt.pointerGrabDesire(focused: true).programmatic == .locked())
    }
}

// MARK: - 3. QuitReason (#2926)

@Suite("Pass2 QuitReason (#2926)", .serialized)
struct Pass2QuitReasonTests {
    @Test("QuitReason classification, merging, and task-local scoped queries")
    func quitReasonSemanticsAndScopedQueries() {
        #expect(!QuitReason.user.isSessionEnd)
        #expect(QuitReason.sessionEnd.isSessionEnd)
        #expect(!QuitReason.unknown.isSessionEnd)

        #expect(QuitReason.user.merged(with: .sessionEnd) == .sessionEnd)
        #expect(QuitReason.sessionEnd.merged(with: .user) == .sessionEnd)
        #expect(QuitReason.unknown.merged(with: .user) == .user)

        // macOS Apple Event reason codes.
        #expect(MacOSQuitAppleEvent.classifyQuitReason(nil) == .user)
        #expect(MacOSQuitAppleEvent.classifyQuitReason(MacOSQuitAppleEvent.logOut) == .sessionEnd)
        #expect(MacOSQuitAppleEvent.classifyQuitReason(MacOSQuitAppleEvent.reallyLogOut) == .sessionEnd)
        #expect(MacOSQuitAppleEvent.classifyQuitReason(MacOSQuitAppleEvent.showRestartDialog) == .sessionEnd)
        #expect(MacOSQuitAppleEvent.classifyQuitReason(MacOSQuitAppleEvent.restart) == .sessionEnd)
        #expect(MacOSQuitAppleEvent.classifyQuitReason(MacOSQuitAppleEvent.showShutdownDialog) == .sessionEnd)
        #expect(MacOSQuitAppleEvent.classifyQuitReason(MacOSQuitAppleEvent.shutDown) == .sessionEnd)
        #expect(MacOSQuitAppleEvent.classifyQuitReason(0x1234_5678) == .unknown)

        // Win32 WM_QUERYENDSESSION / WM_ENDSESSION classification.
        #expect(Win32SessionQuit.classifyMessage(Win32SessionQuit.wmQueryEndSession, wParam: 0) == .query(.sessionEnd))
        #expect(Win32SessionQuit.classifyMessage(Win32SessionQuit.wmEndSession, wParam: 1) == .end(.sessionEnd))
        #expect(Win32SessionQuit.classifyMessage(Win32SessionQuit.wmEndSession, wParam: 0) == .cancel)
        #expect(Win32SessionQuit.classifyMessage(0x0010, wParam: 0) == .other)

        // Scoped task-local quit queries.
        #expect(!quitting())
        #expect(quitReason() == nil)
        #expect(!sessionEnding())

        QuitLifecycle.withScopedQuit(.request(.sessionEnd)) {
            #expect(!quitting())
            #expect(quitReason() == .sessionEnd)
            #expect(sessionEnding())
        }
        QuitLifecycle.withScopedQuit(.quitting(.user)) {
            #expect(quitting())
            #expect(quitReason() == .user)
            #expect(!sessionEnding())
        }
        #expect(!quitting())
        #expect(quitReason() == nil)
    }

    @Test("App.onQuitRequestWithReason and headless script quit_request parsing")
    func appHookAndHeadlessScriptParsing() throws {
        var seenReason: QuitReason?
        let app = App<Int>("QuitTest", size: Vec2(200, 120), init: { 0 }) { _, _ in
            el().size(200, 120)
        }.onQuitRequestWithReason { _, reason, _ in
            seenReason = reason
            return .defer
        }
        var state = 0
        var tx = Tx()
        let resp = app.effectiveOnQuitRequestHook?(&state, .sessionEnd, &tx)
        #expect(resp == .defer)
        #expect(seenReason == .sessionEnd)

        let json = """
        [
          {"t": 0.0, "quit_request": true},
          {"t": 0.1, "quit_request": "user"},
          {"t": 0.2, "quit_request": "session_end"},
          {"t": 0.3, "quit_request": "session-end"},
          {"t": 0.4, "quit_request": "unknown"},
          {"t": 0.5, "quit_request": true, "reason": "session_end"}
        ]
        """
        let steps = try HeadlessRunner.parseScript(jsonData: Data(json.utf8))
        #expect(steps.count == 6)
        #expect(steps[0].action == .quitRequest)
        #expect(steps[1].action == .quitRequestWithReason(.user))
        #expect(steps[2].action == .quitRequestWithReason(.sessionEnd))
        #expect(steps[3].action == .quitRequestWithReason(.sessionEnd))
        #expect(steps[4].action == .quitRequestWithReason(.unknown))
        #expect(steps[5].action == .quitRequestWithReason(.sessionEnd))

        #expect(throws: ToolingError.self) {
            _ = try HeadlessRunner.parseScript(jsonData: Data(#"[{"t": 0.0, "quit_request": "bogus"}]"#.utf8))
        }
    }
}

// MARK: - 4. MotionIntent.composite (#2930)

@Suite("Pass2 MotionIntent.composite (#2930)", .serialized)
struct Pass2MotionIntentCompositeTests {
    @Test("Composite ancestor exempts internal ink overlaps while catching external overlaps")
    func compositeExemptsInternalOverlapOnly() {
        #expect(MotionIntent.composite.rawValue == (1 << 7))

        func makeRec(markComposite: Bool, includeExternal: Bool) -> MotionGateRecording {
            let rec = MotionGateRecording(size: (400, 300), hz: 60.0)
            rec.frames = 2
            let groupIdx = rec.track("root/badge", parent: nil)
            let leafA = rec.track("root/badge/fill", parent: groupIdx)
            let leafB = rec.track("root/badge/label", parent: groupIdx)
            let external = includeExternal ? rec.track("root/outside", parent: nil) : nil

            let groupPaint = MotionGatePaint(rank: 1, intent: markComposite ? MotionIntent.composite.rawValue : 0)
            let paintA = MotionGatePaint(rank: 2)
            let paintB = MotionGatePaint(rank: 3)
            let paintExt = MotionGatePaint(rank: 4)

            let box: [Float] = [20, 20, 80, 40]
            for f in 0..<2 {
                rec.tracks[groupIdx].frames.append((f, MotionGateSnap(rect: box, vis: box, op: 1, scale: 1, flags: 0)))
                rec.tracks[groupIdx].paint.append(groupPaint)

                rec.tracks[leafA].frames.append((f, MotionGateSnap(rect: box, vis: box, op: 1, scale: 1, flags: MotionGateSnapFlags.button)))
                rec.tracks[leafA].paint.append(paintA)

                rec.tracks[leafB].frames.append((f, MotionGateSnap(rect: box, vis: box, op: 1, scale: 1, flags: MotionGateSnapFlags.button)))
                rec.tracks[leafB].paint.append(paintB)

                if let ext = external {
                    rec.tracks[ext].frames.append((f, MotionGateSnap(rect: box, vis: box, op: 1, scale: 1, flags: MotionGateSnapFlags.button)))
                    rec.tracks[ext].paint.append(paintExt)
                }
            }
            return rec
        }

        // Without .composite -> ink-overlap fires.
        let ungrouped = motionGateCheck(makeRec(markComposite: false, includeExternal: false))
        #expect(ungrouped.contains { $0.kind == "ink-overlap" })

        // With .composite -> internal overlap is exempted.
        let compositeOnly = motionGateCheck(makeRec(markComposite: true, includeExternal: false))
        #expect(!compositeOnly.contains { $0.kind == "ink-overlap" })

        // External overlapping leaf outside the .composite parent still reports ink-overlap.
        let compositePlusExternal = motionGateCheck(makeRec(markComposite: true, includeExternal: true))
        #expect(compositePlusExternal.contains { $0.kind == "ink-overlap" })
    }
}

// MARK: - 5. ImePurpose & El.imePurpose (#2942)

@Suite("Pass2 ImePurpose (#2942)", .serialized)
struct Pass2ImePurposeTests {
    @Test("El.imePurpose propagates from active imeCursor and restores normal on ordinary textInput")
    func imePurposeRuntimePropagationAndReset() {
        struct S: Sendable {
            var value: TextEdit = TextEdit("hi")
            var showCaret: Bool = true
        }
        let rt = Runtime<S>(state: S(), viewport: Vec2(300, 200), pixelScale: 1) { state, _ in
            col().size(300, 200)
                .child(
                    state.showCaret
                        ? el().key("term-caret").size(2, 16).imeCursor().imePurpose(.terminal)
                        : el().key("no-caret").size(2, 16)
                )
                .child(
                    textInput(key: "field", \S.value)
                        .size(200, 30)
                )
        }
        _ = rt.frame(at: 0)
        #expect(rt.imePurpose == .terminal)
        #expect(rt.effectiveImePurpose == .terminal)

        // Focusing an ordinary text input restores .normal.
        rt.update(at: 0.05) { _, tx in tx.focus("field") }
        _ = rt.frame(at: 0.06)
        #expect(rt.imePurpose == .normal)
        #expect(rt.effectiveImePurpose == .normal)
    }

    @Test("HostImeSync deduplicates purpose across frames and waylandContentType maps purposes")
    func hostImeSyncAndWaylandContentType() {
        let normalCt = LayerShellTextInput.waylandContentType(for: .normal)
        #expect(normalCt.hint == 0 && normalCt.purpose == 0)
        let passwordCt = LayerShellTextInput.waylandContentType(for: .password)
        #expect(passwordCt.hint == 0x40 && passwordCt.purpose == 9)
        let terminalCt = LayerShellTextInput.waylandContentType(for: .terminal)
        #expect(terminalCt.hint == 0 && terminalCt.purpose == 12)

        var sync = LayerShellTextInput.HostImeSync()
        let first = sync.step(
            reset: false,
            area: [10, 20, 2, 16],
            purpose: .terminal,
            secureFocus: false,
            focused: true,
            scale: 2
        )
        #expect(first.setAllowed == true)
        #expect(first.setPurpose == .terminal)
        #expect(first.cursorArea == [10, 20, 2, 16])

        // Identical second frame emits nothing.
        let second = sync.step(
            reset: false,
            area: [10, 20, 2, 16],
            purpose: .terminal,
            secureFocus: false,
            focused: true,
            scale: 2
        )
        #expect(second.setAllowed == nil)
        #expect(second.setPurpose == nil)
        #expect(second.cursorArea == nil)

        // clear() forgets non-normal purpose so the next frame republishes .terminal.
        sync.clear()
        #expect(sync.purpose == nil)
        let afterClear = sync.step(
            reset: false,
            area: [10, 20, 2, 16],
            purpose: .terminal,
            secureFocus: false,
            focused: true,
            scale: 2
        )
        #expect(afterClear.setPurpose == .terminal)
    }
}

// MARK: - 6. Core, Runtime, VirtualList & Latest Fixes

@Suite("Pass2 Core, Runtime, VirtualList & Latest Fixes", .serialized)
struct Pass2CoreAndVirtualListTests {
    @Test("El.setContent clears stale isolates and inline metadata; applyingIsolates drops bad ranges")
    func setContentAndIsolateSafety() {
        let base: El<Int> = text("hello world")
            .isolate(0..<5, .rtl)
            .pill()
        let replaced = base.setContent("hi")
        #expect(replaced.plainText == "hi")
        #expect(replaced._cold?.isolates == nil)

        // Stale / out-of-bounds / non-UTF8-boundary isolate ranges never trap.
        var emojiEl: El<Int> = text("👋")
        emojiEl = emojiEl.isolate(1..<3, .rtl).isolate(0..<99, .ltr)
        let isolated = emojiEl.applyingIsolates()
        #expect(isolated.plainText == "👋")
    }

    @Test("Tx.wakeDelay and Runtime.wakeAt ignore NaN/Inf and clamp huge deadlines to 1 year")
    func wakeAtSanitization() {
        #expect(Tx.wakeDelay(due: .nan, clock: 0) == nil)
        #expect(Tx.wakeDelay(due: .infinity, clock: 0) == nil)
        #expect(Tx.wakeDelay(due: -.infinity, clock: 0) == nil)
        #expect(Tx.wakeDelay(due: 1e300, clock: 0) == Tx.maxWakeDelaySeconds)
        #expect(Tx.wakeDelay(due: 5.0, clock: 10.0) == 0.0)
        #expect(Tx.wakeDelay(due: 12.5, clock: 10.0) == 2.5)

        let rt = Runtime<Int>(state: 0, viewport: Vec2(200, 100), pixelScale: 1) { _, _ in
            el().size(200, 100)
        }
        _ = rt.frame(at: 10.0)
        rt.wakeAt(.nan)
        rt.wakeAt(.infinity)
        #expect(rt.nextWakeDeadline == nil)

        rt.wakeAt(1e300)
        if let due = rt.nextWakeDeadline {
            #expect(due <= 10.0 + Tx.maxWakeDelaySeconds + 1.0)
        } else {
            Issue.record("Expected clamped finite wake deadline")
        }
    }

    @Test("VirtualListBookkeeping clamps out-of-bounds prefix/rowEnd and virtual stack fallbacks never trap")
    func virtualListClampingAndFallbacks() {
        var book = VirtualListBookkeeping()
        book.setKeys(["a", "b", "c"], commit: 1, offset: nil)
        #expect(book.prefix(-5) == 0)
        #expect(book.prefix(100) == book.prefix(3))
        #expect(book.rowEnd(-2) == 0)
        #expect(book.rowEnd(999) == book.rowEnd(3))

        // Virtual stack outside a scroll viewport & unkeyed rows render cleanly without trapping.
        let rt = Runtime<Int>(state: 0, viewport: Vec2(300, 200), pixelScale: 1) { _, _ in
            col().key("outer").size(300, 200).child(
                col().key("vlist").virtualize(24)
                    .child(el().size(300, 24))
                    .child(el().size(300, 24))
            )
        }
        _ = rt.frame(at: 0)
        #expect(!rt.elements().isEmpty)
    }

    @Test("Latest clamps non-finite debounce and survives refused worker spawns")
    func latestDebounceAndRefuseWorkers() {
        let pool = LatestPool(maxThreads: 1, idleExit: 0.1)
        let slot = Latest<Int>(pool: pool).debounce(.infinity)
        #expect(slot.debounceSeconds <= Tx.maxWakeDelaySeconds)
        slot.debounce(.nan)
        #expect(slot.debounceSeconds == 0)

        pool.setRefuseWorkers(true)
        slot.request(42) { $0 + 1 }
        // Upstream `2d480018f`: a refused worker thread leaves the request pending for the next submit.
        #expect(slot.isPending)
        pool.setRefuseWorkers(false)
        slot.request(42) { $0 + 1 }
        let deadline = Date().addingTimeInterval(2.0)
        var out: Int?
        while Date() < deadline {
            if let v = slot.take() { out = v; break }
            Thread.sleep(forTimeInterval: 0.005)
        }
        #expect(out == 43)
    }
}

// MARK: - 7. Tooling Bounds & Hot / FrameLog IO

@Suite("Pass2 Tooling Bounds & Hot IO", .serialized)
struct Pass2ToolingAndHotIOTests {
    @Test("Script time fields reject negative, >86400s, and 1e300; gesture dur rejects >600s and clamps steps")
    func scriptTimeAndGestureBounds() throws {
        // Out-of-range script times throw naming the field.
        let invalidScripts = [
            #"[{"t": 86401, "type": "wait"}]"#,
            #"[{"t": -1, "type": "wait"}]"#,
            #"[{"t": 1e300, "type": "wait"}]"#,
            #"[{"t": 0, "type": "click", "key": "a", "wait_s": 86401}]"#,
            #"[{"t": 0, "type": "click", "hold": 86401}]"#,
            #"[{"t": 0, "type": "double-click", "gap": 86401}]"#,
            #"[{"t": 0, "type": "type", "text": "a", "every": 86401}]"#,
            #"[{"t": 0, "type": "drop_files", "paths": ["a.txt"], "hover": 86401}]"#,
            #"[{"t": 0, "type": "drag", "dur": 601, "dx": 10}]"#,
            #"[{"t": 0, "type": "scroll", "dur": 601, "dy": 10}]"#,
            #"[{"t": 0, "type": "resize", "dur": 601, "dw": 10}]"#,
        ]
        for json in invalidScripts {
            #expect(throws: ToolingError.self) {
                _ = try HeadlessRunner.parseScript(jsonData: Data(json.utf8))
            }
        }

        // Valid boundaries succeed.
        let (zeroDur, zeroSteps) = try HeadlessRunner.gestureSteps(dur: 0.0, gesture: "scroll")
        #expect(zeroDur == 0.01 && zeroSteps == 2)
        let (maxDur, maxSteps) = try HeadlessRunner.gestureSteps(dur: 600.0, gesture: "resize")
        #expect(maxDur == 600.0 && maxSteps == 72_000)

        // Clock-safe waitUntil rejects unreachable waits and overflow.
        #expect(throws: ToolingError.self) {
            _ = try HeadlessRunner.waitUntil(startNs: 1_000, seconds: 1e25)
        }
        #expect(throws: ToolingError.self) {
            _ = try HeadlessRunner.waitUntil(startNs: UInt64.max - 10, seconds: 1.0)
        }

        // WindowScriptScheduler handles unreachable times cleanly without reading as done.
        var sched = WindowScriptScheduler(
            events: [ScriptStep(t: 1e25, position: .xy(1, 1), action: .move)],
            createdNs: 100
        )
        sched.start(at: 100)
        #expect(sched.nextAtNs() == nil)
        let dueAt100 = sched.takeDue(at: 100)
        #expect(dueAt100.isEmpty)
        let done = sched.takeDone()
        #expect(!done)
    }

    @Test("Strip cropsPx validates bounds and tiledStrip guards overflow")
    func stripCropValidationAndOverflow() throws {
        let valid = try HeadlessRunner.cropsPx([[1, 2, 4, 3]], scale: 2, frameWidth: 20, frameHeight: 16)
        #expect(valid == [[2, 4, 8, 6]])

        let badCrops: [[[Float]]] = [
            [[-1, 0, 2, 2]],
            [[0, 0, 0, 2]],
            [[0, 0, 2, 0]],
            [[10, 0, 2, 2]],
            [[Float.nan, 0, 2, 2]],
            [[0, 0, Float.infinity, 2]],
        ]
        for crops in badCrops {
            #expect(throws: ToolingError.self) {
                _ = try HeadlessRunner.cropsPx(crops, scale: 1, frameWidth: 10, frameHeight: 10)
            }
        }

        // Huge tile dimensions return nil rather than overflowing Int.
        let impossible = Frame(width: Int(UInt32.max), height: 2, rgba: [])
        #expect(HeadlessRunner.tiledStrip(frames: [impossible, impossible], cols: 2, gap: 4) == nil)
    }

    #if !os(WASI)
    @Test("FrameProfileLog and HotSnapshotIO report failed writes without crashing")
    func frameProfileLogAndHotSnapshotIO() throws {
        final class ErrorBox: @unchecked Sendable {
            let lock = NSLock()
            var messages: [String] = []
            func append(_ m: String) { lock.withLock { messages.append(m) } }
            var snapshot: [String] { lock.withLock { messages } }
        }
        let errors = ErrorBox()
        let badPath = "/nonexistent-dir-\(UUID().uuidString)/frame.jsonl"
        let log = FrameProfileLog.open(path: badPath, frames: 1_000_000) { msg in
            errors.append(msg)
        }
        #expect(!log.hasOpenStream)
        #expect(!errors.snapshot.isEmpty)
        log.push(FrameProfileLog.Row(frame: 0, commits: 1, shaped: 2, animating: false, totalMs: 1.5, why: ["input"]))
        #expect(log.rows.count == 1)

        // HotSnapshotIO succeeds on a valid temp path and returns .failure on a directory path.
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("rune-hot-io-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let targetFile = tmpDir.appendingPathComponent("park.txt").path
        let ok = HotSnapshotIO.atomicWrite(path: targetFile, data: Data("hello".utf8))
        if case .failure(let err) = ok {
            Issue.record("Expected atomicWrite to succeed, got: \(err)")
        }
        #expect(try String(contentsOfFile: targetFile, encoding: .utf8) == "hello")

        let fail = HotSnapshotIO.atomicWrite(path: tmpDir.path, data: Data("x".utf8))
        if case .success = fail {
            Issue.record("Expected atomicWrite over directory to fail gracefully")
        }
    }
    #endif
}

// MARK: - 8. Platform Safety Guards (macOS, Win32, Linux/Wayland/X11, Android)

@Suite("Pass2 Platform Safety Guards", .serialized)
struct Pass2PlatformSafetyTests {
    @Test("macOS PendingDropJoin lands exactly once and ignores late/extra callbacks")
    func pendingDropJoinLandsOnce() {
        var join = PendingDropJoin.registering(leading: [URL(fileURLWithPath: "/tmp/lead.txt")])
        join.addExpected(2)
        // Fast callback completes before finishRegistering() -> does not deliver prematurely.
        #expect(join.finishPromise(URL(fileURLWithPath: "/tmp/p1.txt")) == nil)
        #expect(join.finishPromise(URL(fileURLWithPath: "/tmp/p2.txt")) == nil)

        // finishRegistering() lands all URLs in order once.
        let landed = join.finishRegistering()
        #expect(landed == [
            URL(fileURLWithPath: "/tmp/lead.txt"),
            URL(fileURLWithPath: "/tmp/p1.txt"),
            URL(fileURLWithPath: "/tmp/p2.txt"),
        ])
        #expect(join.phase == .delivered)

        // Extra / late callbacks are ignored.
        #expect(join.finishPromise(URL(fileURLWithPath: "/tmp/late.txt")) == nil)
        #expect(join.finishRegistering() == nil)
    }

    @Test("Win32 DIB MAX_LAYERED_DIM rejection, Surround display capacity clamp, handover drift, and OleApartment")
    func win32DibAndComSafety() {
        #expect(Win32LayeredOverlay.validatedDibSpec(width: 8192, height: 8192) != nil)
        #expect(Win32LayeredOverlay.validatedDibSpec(width: 8193, height: 100) == nil)
        #expect(Win32LayeredOverlay.validatedDibSpec(width: 100, height: 8193) == nil)
        #expect(Win32LayeredOverlay.exceedsDibLimit((8193, 100)))
        #expect(!Win32LayeredOverlay.exceedsDibLimit((8192, 8192)))

        // Normal window on 11520x2160 Surround monitor clamps display capacity to 8192 so it boots on CPU.
        let cap = Win32LayeredOverlay.cpuDibCapacity(size: (1280, 720), display: (11520, 2160))
        #expect(cap == (8192, 2160))
        // >8192 window keeps its oversized width so it escalates to GPU.
        let oversized = Win32LayeredOverlay.cpuDibCapacity(size: (9000, 1000), display: (11520, 2160))
        #expect(oversized == (9000, 2160))
        #expect(Win32LayeredOverlay.exceedsDibLimit(oversized))

        // Handover drift compares only up to min(dibSize, readbackSize) without reading past dibBytes.
        let dib = [UInt8](repeating: 100, count: 2 * 2 * 4)
        let gpu = [UInt8](repeating: 100, count: 4 * 4 * 4)
        let drift = Win32LayeredOverlay.measureHandoverDrift(
            dibBytes: dib,
            dibSize: (2, 2),
            dibStride: 8,
            gpuBytes: gpu,
            readbackSize: (4, 4),
            readbackRow: 16
        )
        #expect(drift.comparedPixels == 4)
        #expect(drift.driftedPixels == 0)

        var ole = Win32LayeredOverlay.OleApartment.initialized()
        let firstUninit = ole.takeUninitialize()
        let secondUninit = ole.takeUninitialize()
        #expect(firstUninit)
        #expect(!secondUninit)
    }

    @Test("Linux/Wayland/X11 wire bounds, XKB overflow drop, 64-entry primary-selection cap, 256 MiB X11 frame cap, and Xft.dpi guard")
    func linuxWaylandX11Safety() {
        // XKB keycode overflow drop.
        #expect(LayerShellKeyboard.xkbKeycode(for: 0) == 8)
        #expect(LayerShellKeyboard.xkbKeycode(for: UInt32.max - 8) == UInt32.max)
        #expect(LayerShellKeyboard.xkbKeycode(for: UInt32.max - 7) == nil)
        #expect(LayerShellKeyboard.xkbKeycode(for: UInt32.max) == nil)

        // Wire double sanitization.
        #expect(LayerShellPointer.cleanWire(.nan) == 0.0)
        #expect(LayerShellPointer.cleanWire(.infinity) == 0.0)
        #expect(LayerShellPointer.cleanWire(-.infinity) == 0.0)
        #expect(LayerShellPointer.cleanWire(1e300) == LayerShellPointer.cleanWireLimit)
        #expect(LayerShellPointer.cleanWire(-1e300) == -LayerShellPointer.cleanWireLimit)

        var ptrState = LayerShellPointer.State.initial
        _ = LayerShellPointer.step(state: &ptrState, event: .axisSource(.finger))
        _ = LayerShellPointer.step(state: &ptrState, event: .axis(axis: .vertical, value: .nan))
        #expect(LayerShellPointer.step(state: &ptrState, event: .frame(mods: .none, framed: true)).isEmpty)

        // ReleasedOutputs bounded 16-entry ring.
        let released = LayerShellReleasedOutputs()
        for i in UInt32(1)...20 {
            released.note(protoId: i, name: i * 10)
        }
        #expect(released.lookup(protoId: 1) == nil)
        #expect(released.lookup(protoId: 20) == 200)
        released.forget(protoId: 20)
        #expect(released.lookup(protoId: 20) == nil)

        // Foreign display watch shutdown joins unconditionally when not on self thread.
        var joined = false
        let didJoin = LayerShellWatchLoop.shutdownForeignDisplayWatch(
            isSelfThread: false,
            markStoppedAndWake: {},
            joinReader: { joined = true }
        )
        #expect(didJoin && joined)
        #expect(!LayerShellWatchLoop.shutdownForeignDisplayWatch(isSelfThread: true, markStoppedAndWake: {}, joinReader: {}))

        // Wayland primary-selection 64-entry MIME cap retains best text MIME.
        var ps = WaylandPrimarySelection.State(availability: .available)
        _ = WaylandPrimarySelection.step(state: &ps, event: .seatAdded(seat: 1))
        _ = WaylandPrimarySelection.step(state: &ps, event: .dataOffer(seat: 1, offerId: 10))
        _ = WaylandPrimarySelection.step(state: &ps, event: .selection(seat: 1, offerId: 10))
        for i in 0..<(WaylandPrimarySelection.maxOfferMimes + 20) {
            _ = WaylandPrimarySelection.step(state: &ps, event: .offerMime(offerId: 10, mimeType: "application/x-fill-\(i)"))
        }
        #expect(ps.selectionMimes(forSeat: 1).count == WaylandPrimarySelection.maxOfferMimes)
        _ = WaylandPrimarySelection.step(state: &ps, event: .offerMime(offerId: 10, mimeType: "UTF8_STRING"))
        #expect(ps.selectionMimes(forSeat: 1).count == WaylandPrimarySelection.maxOfferMimes)
        #expect(ps.selectionMimes(forSeat: 1).contains("UTF8_STRING"))

        // X11 CPU frame buffer 256 MiB cap & overflow guard.
        #expect(LinuxCpuHandover.x11FrameLength(width: 8192, height: 8192) == LinuxCpuHandover.maxX11FrameBytes)
        #expect(LinuxCpuHandover.x11FrameLength(width: 8193, height: 8192) == nil)
        #expect(LinuxCpuHandover.x11FrameLength(width: UInt32.max, height: UInt32.max) == nil)

        // Xft.dpi NaN/Inf/<=0 guard -> 1.0, valid clamped 1...4.
        #expect(XWaylandMonitorSelection.parseXftScale("Xft.dpi: NaN\n") == 1.0)
        #expect(XWaylandMonitorSelection.parseXftScale("Xft.dpi: inf\n") == 1.0)
        #expect(XWaylandMonitorSelection.parseXftScale("Xft.dpi: -96\n") == 1.0)
        #expect(XWaylandMonitorSelection.parseXftScale("Xft.dpi: 0\n") == 1.0)
        #expect(XWaylandMonitorSelection.parseXftScale("Xft.dpi: 192\n") == 2.0)
        #expect(XWaylandMonitorSelection.parseXftScale("Xft.dpi: 960\n") == 4.0)
        #expect(XWaylandMonitorSelection.parseXftScale("Xft.dpi: 48\n") == 1.0)
    }

    @Test("AndroidJniGuard catches errors into fallback and sanitizes non-finite inputs")
    func androidJniGuardSafety() {
        struct Boom: Error {}
        var logged: [String] = []
        let fallback = AndroidJniGuard.run(
            entryPoint: "nativeCommitText",
            fallback: false,
            logSink: { _, _, msg in logged.append(msg) }
        ) {
            throw Boom()
        }
        #expect(!fallback)
        #expect(logged.count == 1)
        #expect(AndroidJniGuard.cleanFiniteFloat(.nan) == 0.0)
        #expect(AndroidJniGuard.cleanFiniteFloat(.infinity, fallback: 1.0) == 1.0)
        #expect(AndroidJniGuard.cleanPositiveDensity(.infinity) == 1.0)
        #expect(AndroidJniGuard.cleanPositiveDensity(-2.0) == 1.0)
        #expect(AndroidJniGuard.cleanPositiveDensity(2.5) == 2.5)
    }
}
