import Foundation
import Testing
@testable import Rune

/// Upstream `e410b2f23` (`Tx::key_inferred`), `39ebfbf6f` (lock keys, `Modifier::AltGraph`,
/// `Tx::key_modifier_state`) and `bcd0aec10` (Hyper / XKB Meta) — the core-side
/// `runtime/input/modifier_keys_tests.rs` tests.
@Suite("Sync 3355: runtime input — modifier keys, key_inferred, lock/AltGr/Hyper/Meta state")
@MainActor
struct Sync3355RuntimeInputModifierKeysTests {
    typealias Entry = (key: Key, inferred: Bool, physical: PhysicalKeyCode?)

    private static func key(_ code: PhysicalKeyCode, _ pressed: Bool, _ mods: Mods = .none) -> PhysicalInput {
        .key(key: code, mods: mods, pressed: pressed, repeat: false)
    }

    private static func same(_ a: [Entry], _ b: [Entry]) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { $0.key == $1.key && $0.inferred == $1.inferred && $0.physical == $1.physical }
    }

    struct Tap {
        var edit = TextEdit()
        var app: [Entry] = []
        var field: [Entry] = []
        var up: [Entry] = []
        var appTakes = true
        var altArmed = false
        var altTaps = 0
    }

    private func tapRuntime() -> Runtime<Tap> {
        var tapEdit = TextEdit()
        tapEdit.multiline = false
        let rt = Runtime(
            state: Tap(edit: tapEdit),
            viewport: Vec2(300, 200),
            pixelScale: 1.0,
            onKey: { s, ev, tx in
                s.app.append((ev.key, tx.keyInferred(), tx.physicalKey()))
                switch ev.key {
                case .modifier(.altLeft, pressed: true):
                    s.altArmed = true
                case .modifier(.altLeft, pressed: false):
                    if s.altArmed && !tx.keyInferred() { s.altTaps += 1 }
                    s.altArmed = false
                default:
                    s.altArmed = false
                }
                return s.appTakes
            },
            view: { _, _ in
                col().w(300).h(200)
                    .onKeyUp { s, ev, tx in
                        s.up.append((ev.key, tx.keyInferred(), tx.physicalKey()))
                        return true
                    }
                    .children([
                        textInput(key: "field", \Tap.edit).w(200).h(32)
                            .onInputKey { s, ev, tx in
                                guard case .modifier = ev.key else { return false }
                                s.field.append((ev.key, tx.keyInferred(), tx.physicalKey()))
                                return false
                            },
                    ])
            }
        )
        rt.setModifierKeys(true)
        _ = rt.frame(at: 0)
        return rt
    }

    @Test("inferred_modifier_releases_are_marked_on_tx_across_all_handlers")
    func inferredModifierReleasesAreMarkedOnTxAcrossAllHandlers() {
        #expect(!Tx().keyInferred(), "default Tx is not inferred")
        let rt = tapRuntime()
        let alt = Mods(alt: true)
        let shift = Mods(shift: true)
        var t = 0.0
        func send(_ ev: PhysicalInput) { t += 0.01; _ = rt.physicalWithFallback(ev, fallbackKey: nil, at: t) }
        func frame() { t += 0.01; _ = rt.frame(at: t) }

        // 1. Real physical Alt tap: neither press nor release is inferred; counts as a tap.
        send(Self.key(.altLeft, true)); frame()
        send(.modifiers(alt)); frame()
        send(Self.key(.altLeft, false, alt)); frame()
        send(.modifiers(.none)); frame()
        #expect(rt.state.altTaps == 1)
        #expect(Self.same(rt.state.app, [
            (.modifier(.altLeft, pressed: true), false, .altLeft),
            (.modifier(.altLeft, pressed: false), false, .altLeft),
        ]))

        // 2. Wayland Alt+Tab leave: Modifiers(empty) then focus loss synthesizes one inferred
        // release, which does NOT trigger a tap.
        rt.state.app.removeAll()
        rt.windowFocus(true, at: t)
        send(Self.key(.altLeft, true)); frame()
        send(.modifiers(alt)); frame()
        send(.modifiers(.none))
        rt.windowFocus(false, at: t)
        frame()
        #expect(rt.state.altTaps == 1, "Alt+Tab leave must not trigger a lone Alt tap")
        #expect(Self.same(rt.state.app, [
            (.modifier(.altLeft, pressed: true), false, .altLeft),
            (.modifier(.altLeft, pressed: false), true, nil),
        ]))

        // 3. FocusLost / keysLost release (including Fn, which has no Mods flag): inferred.
        rt.state.app.removeAll()
        rt.windowFocus(true, at: t)
        send(Self.key(.fn, true)); frame()
        rt.keysLost(at: t)
        frame()
        #expect(Self.same(rt.state.app, [
            (.modifier(.fn, pressed: true), false, .fn),
            (.modifier(.fn, pressed: false), true, nil),
        ]))

        // 4. Focused field (`onInputKey`) and unclaimed `onKeyUp` both observe `keyInferred`.
        rt.windowFocus(true, at: t)
        rt.update(at: t) { s, tx in
            s.app.removeAll()
            s.field.removeAll()
            s.up.removeAll()
            s.appTakes = false
            tx.focus("field")
        }
        frame()
        send(Self.key(.shiftLeft, true)); frame()
        send(.modifiers(shift)); frame()
        send(.modifiers(.none)); frame()
        #expect(Self.same(rt.state.field, [
            (.modifier(.shiftLeft, pressed: true), false, .shiftLeft),
            (.modifier(.shiftLeft, pressed: false), true, nil),
        ]))
        #expect(Self.same(rt.state.up, [
            (.modifier(.shiftLeft, pressed: false), true, nil),
        ]))

        // 5. Direct key events and regular keys are never marked inferred.
        rt.state.app.removeAll()
        rt.state.appTakes = true
        t += 0.01
        _ = rt.keyDown(KeyEvent(key: .modifier(.altLeft, pressed: false), mods: .none), at: t)
        _ = rt.keyDown(KeyEvent(key: .text("a"), mods: .none), at: t + 0.001)
        frame()
        // Swift's `keyDown` inherits the last pressed physical key for hosts that deliver the
        // physical and logical halves separately (AppKit), so only `keyInferred` is compared here.
        #expect(rt.state.app.first?.key == .modifier(.altLeft, pressed: false))
        #expect(rt.state.app.first?.inferred == false)
        #expect(rt.state.app.count == 1, "focused field consumed the text key")
    }

    struct Log {
        var entries: [(ModifierKey, Bool, Bool, PhysicalKeyCode?)] = []
    }

    private func logRuntime() -> Runtime<Log> {
        let rt = Runtime(
            state: Log(),
            viewport: Vec2(100, 100),
            pixelScale: 1.0,
            onKey: { s, ev, tx in
                if case .modifier(let m, let pressed) = ev.key {
                    s.entries.append((m, pressed, tx.keyInferred(), tx.physicalKey()))
                    return true
                }
                return false
            },
            view: { _, _ in el().w(100).h(100) }
        )
        rt.setModifierKeys(true)
        _ = rt.frame(at: 0)
        return rt
    }

    private static func sameLog(_ a: [(ModifierKey, Bool, Bool, PhysicalKeyCode?)], _ b: [(ModifierKey, Bool, Bool, PhysicalKeyCode?)]) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { $0.0 == $1.0 && $0.1 == $1.1 && $0.2 == $1.2 && $0.3 == $1.3 }
    }

    @Test("leading_modifiers_before_same_frame_physical_release_stays_non_inferred")
    func leadingModifiersBeforeSameFramePhysicalReleaseStaysNonInferred() {
        let rt = logRuntime()
        let alt = Mods(alt: true)
        let ctrl = Mods(ctrl: true)
        let ctrlAlt = Mods(ctrl: true, alt: true)
        var t = 0.0
        func send(_ ev: PhysicalInput) { t += 0.001; _ = rt.physicalWithFallback(ev, fallbackKey: nil, at: t) }
        func frame() { t += 0.01; _ = rt.frame(at: t) }

        // Windows WM_SYSKEYDOWN / WM_SYSKEYUP order: ModifiersChanged arrives right before the
        // matching KeyboardInput in the same frame batch.
        send(.modifiers(alt))
        send(Self.key(.altLeft, true, alt))
        frame()
        rt.state.entries.removeAll()
        send(.modifiers(.none))
        send(Self.key(.altLeft, false, .none))
        frame()
        #expect(Self.sameLog(rt.state.entries, [(.altLeft, false, false, .altLeft)]),
                "a real physical key-up right behind Modifiers(empty) stays non-inferred")

        // Mixed: Ctrl+Alt held, then Modifiers(empty) followed only by AltLeft's physical release:
        // ControlLeft is inferred-released while AltLeft is released by its physical key-up.
        rt.state.entries.removeAll()
        send(.modifiers(ctrl))
        send(Self.key(.controlLeft, true, ctrl))
        send(.modifiers(ctrlAlt))
        send(Self.key(.altLeft, true, ctrlAlt))
        frame()
        rt.state.entries.removeAll()
        send(.modifiers(.none))
        send(Self.key(.altLeft, false, .none))
        frame()
        #expect(Self.sameLog(rt.state.entries, [
            (.controlLeft, false, true, nil),
            (.altLeft, false, false, .altLeft),
        ]))

        // FocusLost barrier: a late key-up after window blur does not make the pre-blur
        // Modifiers(empty) release look physical.
        rt.state.entries.removeAll()
        rt.windowFocus(true, at: t)
        send(.modifiers(alt))
        send(Self.key(.altLeft, true, alt))
        frame()
        rt.state.entries.removeAll()
        send(.modifiers(.none))
        rt.windowFocus(false, at: t)
        send(Self.key(.altLeft, false, .none))
        frame()
        #expect(Self.sameLog(rt.state.entries, [(.altLeft, false, true, nil)]))
    }

    // MARK: - 39ebfbf6f: lock keys, AltGraph, key_modifier_state

    @Test("KeyModifierState: flags default off, builders set and clear each bit, Debug lists them")
    func keyModifierStateFlags() {
        let empty = KeyModifierState()
        #expect(empty.isEmpty && !empty.capsLock && !empty.numLock && !empty.scrollLock && !empty.altGraph && !empty.hyper && !empty.xkbMeta)
        let all = empty.withCapsLock(true).withNumLock(true).withScrollLock(true).withAltGraph(true).withHyper(true).withXkbMeta(true)
        #expect(all.capsLock && all.numLock && all.scrollLock && all.altGraph && all.hyper && all.xkbMeta && !all.isEmpty)
        #expect(all.withCapsLock(false).withNumLock(false).withScrollLock(false).withAltGraph(false).withHyper(false).withXkbMeta(false) == empty)
        #expect(all.debugDescription.contains("caps_lock: true") && all.debugDescription.contains("xkb_meta: true"))
        #expect(ModifierKey.altGraph.side == nil && ModifierKey.fn.side == nil)
        #expect(ModifierKey.hyperLeft.side == .left && ModifierKey.metaRight.side == .right)
    }

    @Test("Tx.keyModifierState mirrors the host state; focus loss clears AltGr/Hyper/Meta but keeps locks")
    func txKeyModifierStateAndFocusLoss() {
        struct S { var seen: [KeyModifierState] = [] }
        let rt = Runtime(
            state: S(),
            viewport: Vec2(100, 100),
            pixelScale: 1.0,
            onKey: { s, _, tx in s.seen.append(tx.keyModifierState()); return true },
            view: { _, _ in el().w(100).h(100) }
        )
        _ = rt.frame(at: 0)
        let state = KeyModifierState().withCapsLock(true).withNumLock(true).withAltGraph(true).withHyper(true).withXkbMeta(true)
        rt.setKeyModifierState(state)
        #expect(rt.keyModifierState() == state)
        _ = rt.keyDown(KeyEvent(key: .f(5)), at: 0.01)
        #expect(rt.state.seen.last == state)
        _ = rt.physicalWithFallback(.focusLost, fallbackKey: nil, at: 0.02)
        let after = rt.keyModifierState()
        #expect(after.capsLock && after.numLock, "locks survive focus loss")
        #expect(!after.altGraph && !after.hyper && !after.xkbMeta, "held AltGr/Hyper/Meta clear on focus loss")
    }

    @Test("AltGraph logical modifier is reported instead of AltRight, without the alt flag")
    func altGraphLogicalModifier() {
        let rt = logRuntime()
        _ = rt.physicalWithFallback(Self.key(.altRight, true), fallbackKey: nil, logicalModifier: .altGraph, at: 0.01)
        _ = rt.frame(at: 0.02)
        _ = rt.physicalWithFallback(Self.key(.altRight, false), fallbackKey: nil, logicalModifier: .altGraph, at: 0.03)
        _ = rt.frame(at: 0.04)
        #expect(Self.sameLog(rt.state.entries, [(.altGraph, true, false, .altRight), (.altGraph, false, false, .altRight)]))

        // A Modifiers change never releases AltGr (it has no Mods flag); focus loss does.
        rt.state.entries.removeAll()
        _ = rt.physicalWithFallback(Self.key(.altRight, true), fallbackKey: nil, logicalModifier: .altGraph, at: 0.05)
        _ = rt.physicalWithFallback(.modifiers(Mods(alt: true)), fallbackKey: nil, at: 0.06)
        _ = rt.physicalWithFallback(.modifiers(.none), fallbackKey: nil, at: 0.07)
        _ = rt.frame(at: 0.08)
        #expect(rt.state.entries.count == 1)
        _ = rt.physicalWithFallback(.focusLost, fallbackKey: nil, at: 0.09)
        _ = rt.frame(at: 0.1)
        #expect(Self.sameLog(rt.state.entries, [(.altGraph, true, false, .altRight), (.altGraph, false, true, nil)]))
    }

    @Test("Windows AltGr clears Ctrl/Alt flags while held (AltRight or AltGraph)")
    func altGraphClearsFlagsStateMachine() {
        var keys = ModifierKeysState(enabled: true)
        _ = keys.apply(.key(key: .controlLeft, mods: .none, pressed: true, repeat: false), consumed: false, altGrClearsFlags: true)
        _ = keys.apply(.modifiers(Mods(ctrl: true)), consumed: false, altGrClearsFlags: true)
        _ = keys.apply(.key(key: .altRight, mods: Mods(ctrl: true), pressed: true, repeat: false), logicalModifier: .altGraph, consumed: false, altGrClearsFlags: true)
        let out = keys.apply(.modifiers(.none), consumed: false, altGrClearsFlags: true)
        #expect(out.isEmpty, "AltGr held: Windows clearing Ctrl's flag is not a release")
        #expect(keys.heldMask & ModifierKeysState.bit(.controlLeft) != 0)
    }

    @Test("Lock and layout keys: chord names, DOM names, keycaps, ChordKey round trip")
    func lockAndLayoutKeys() throws {
        for (name, key, chordKey) in [
            ("capslock", Key.capsLock, ChordKey.capsLock),
            ("numlock", .numLock, .numLock),
            ("modechange", .modeChange, .modeChange),
            ("groupnext", .groupNext, .groupNext),
        ] {
            let chord = try Chord.parse(name)
            #expect(chord.chordKey == chordKey)
            #expect(chord.key == key)
            #expect(chord.matches(KeyEvent(key: key)))
            #expect(chord.canonicalString == name)
            #expect(ChordTable.chordKey(from: key) == chordKey)
        }
        #expect(try Chord.parse("capslock").label(on: .mac) == "⇪")
        #expect(try Chord.parse("capslock").label(on: .windows) == "Caps Lock")
        #expect(try Chord.parse("numlock").label(on: .linux) == "Num Lock")
        #expect(Keycaps.keyLabel(KeyEvent(key: .capsLock)).label == "Caps")
        #expect(Keycaps.keyLabel(KeyEvent(key: .numLock)).label == "NumLk")
        #expect(Keycaps.keyLabel(KeyEvent(key: .modeChange)).label == "Mode")
        #expect(Keycaps.keyLabel(KeyEvent(key: .groupNext)).label == "Grp")
        #expect(Keycaps.keyLabel(KeyEvent(key: .modifier(.altGraph, pressed: true))).label == "AltGr")
        #expect(Keycaps.keyLabel(KeyEvent(key: .modifier(.hyperLeft, pressed: true))).label == "Hyper")
        #expect(Keycaps.keyLabel(KeyEvent(key: .modifier(.metaRight, pressed: true))).label == "Meta")

        // Text fields ignore the lock keys.
        var edit = TextEdit("ab")
        for key in [Key.capsLock, .numLock, .modeChange, .groupNext] {
            #expect(edit.handleKey(KeyEvent(key: key)) == .ignored)
        }
        #expect(edit.text == "ab")
    }

    // MARK: - bcd0aec10: Hyper / XKB Meta

    @Test("Hyper and XKB Meta modifier keys pair by side, never set Mods, and release on focus loss")
    func hyperAndMetaModifierKeys() {
        let rt = logRuntime()
        var t = 0.0
        func send(_ ev: PhysicalInput, _ logical: ModifierKey? = nil) {
            t += 0.01
            _ = rt.physicalWithFallback(ev, fallbackKey: nil, logicalModifier: logical, at: t)
        }
        // A dedicated Hyper key code maps to HyperLeft; logical overrides report the rest.
        send(Self.key(.hyper, true))
        send(Self.key(.capsLock, true), .hyperRight)
        send(Self.key(.superLeft, true), .metaLeft)
        send(Self.key(.superRight, true), .metaRight)
        _ = rt.frame(at: t + 0.01)
        #expect(rt.state.entries.map(\.0) == [.hyperLeft, .hyperRight, .metaLeft, .metaRight])
        #expect(rt.state.entries.allSatisfy { $0.1 && !$0.2 })
        // Modifiers changes never release them (no Mods flag).
        send(.modifiers(Mods(logo: true)))
        send(.modifiers(.none))
        _ = rt.frame(at: t + 0.01)
        #expect(rt.state.entries.count == 4)
        rt.state.entries.removeAll()
        send(.focusLost)
        _ = rt.frame(at: t + 0.01)
        #expect(rt.state.entries.map(\.0) == [.hyperLeft, .hyperRight, .metaLeft, .metaRight])
        #expect(rt.state.entries.allSatisfy { !$0.1 && $0.2 }, "focus loss infers every release")

        var keys = ModifierKeysState(enabled: true)
        let press = keys.apply(Self.key(.capsLock, true), logicalModifier: .hyperLeft, consumed: false)
        #expect(press.first?.mods == Mods.none, "Hyper never sets a Mods flag")
        #expect(ModifierKeysState.pair(.hyperLeft) == ModifierKeysState.bit(.hyperLeft) | ModifierKeysState.bit(.hyperRight))
        #expect(ModifierKeysState.pair(.metaRight) == ModifierKeysState.bit(.metaLeft) | ModifierKeysState.bit(.metaRight))
        #expect(ModifierKeysState.allModifiers.count == 14)
    }

    @Test("hyper chords parse, label and match only through matchesTx; xkb_meta never matches")
    func hyperChords() throws {
        let chord = try Chord.parse("hyper+k")
        #expect(chord.mods(on: .linux) == [.hyper])
        #expect(chord.mods(on: .mac) == [.hyper])
        #expect(chord.canonicalString == "hyper+k")
        #expect(chord.label(on: .linux) == "Hyper+K")
        #expect(try Chord.parse("ctrl+hyper+k").mods(on: .linux) == [.primary, .hyper])
        #expect(throws: ChordError.self) { try Chord.parse("hyper+hyper+k") }
        // "meta" stays an alias of Super.
        #expect(try Chord.parse("meta+k") == (try Chord.parse("super+k")))

        let ev = KeyEvent(key: .text("k"))
        #expect(!chord.matches(ev, on: .linux), "plain matches never sees Hyper")
        var tx = Tx()
        #expect(!chord.matchesTx(ev, tx, on: .linux))
        tx.keyModifierStateValue = KeyModifierState().withHyper(true)
        #expect(chord.matchesTx(ev, tx, on: .linux))
        #expect(!(try Chord.parse("k")).matchesTx(ev, tx, on: .linux), "Hyper held: a bare chord doesn't match")
        tx.keyModifierStateValue = KeyModifierState().withXkbMeta(true)
        #expect(!(try Chord.parse("k")).matchesTx(ev, tx, on: .linux), "XKB Meta held never matches")
        tx.keyModifierStateValue = KeyModifierState()
        #expect((try Chord.parse("k")).matchesTx(ev, tx, on: .linux))
    }

    @Test("Hyper+k and Meta+k in a focused text field never insert text and reach onKey")
    func hyperAndMetaTextNeverInsert() {
        struct S { var edit = TextEdit(); var app: [Key] = [] }
        let rt = Runtime(
            state: S(),
            viewport: Vec2(200, 100),
            pixelScale: 1.0,
            onKey: { s, ev, _ in s.app.append(ev.key); return true },
            view: { _, _ in col().children([textInput(key: "field", \S.edit).w(150).h(30)]) }
        )
        _ = rt.frame(at: 0)
        rt.update(at: 0.01) { _, tx in tx.focus("field") }
        _ = rt.frame(at: 0.02)
        rt.setKeyModifierState(KeyModifierState().withHyper(true))
        _ = rt.keyDown(KeyEvent(key: .text("k")), at: 0.03)
        _ = rt.frame(at: 0.04)
        rt.setKeyModifierState(KeyModifierState().withXkbMeta(true))
        _ = rt.keyDown(KeyEvent(key: .text("m")), at: 0.05)
        _ = rt.frame(at: 0.06)
        #expect(rt.state.edit.text.isEmpty, "Hyper/Meta chords must not insert text into focused inputs")
        #expect(rt.state.app == [.text("k"), .text("m")])
        rt.setKeyModifierState(KeyModifierState())
        _ = rt.keyDown(KeyEvent(key: .text("x")), at: 0.07)
        _ = rt.frame(at: 0.08)
        #expect(rt.state.edit.text == "x")
    }

    // MARK: - input/xkb_mods.rs

    private static let mod1: UInt32 = 1 << 3
    private static let mod3: UInt32 = 1 << 5
    private static let mod4: UInt32 = 1 << 6
    private static let mod5: UInt32 = 1 << 7

    @Test("caps_hyper_keeps_super_mod4_and_hyper_mod3_completely_distinct")
    func capsHyperKeepsSuperAndHyperDistinct() {
        let (m1, m3, m4) = (Self.mod1, Self.mod3, Self.mod4)
        let masks = XkbModMasks.resolve(XkbRawModMasks(alt: m1, superMod: m4, hyper: m3, meta: m1, mod1: m1, mod4: m4))
        #expect(masks == XkbResolvedModMasks(alt: m1, superMod: m4, hyper: m3, meta: 0))
        #expect(!masks.superActive(m3) && masks.hyperActive(m3) && !masks.metaActive(m3) && !masks.altActive(m3))
        #expect(masks.superActive(m4) && !masks.hyperActive(m4))
        #expect(masks.superActive(m3 | m4) && masks.hyperActive(m3 | m4))
        #expect(masks.altActive(m1) && !masks.metaActive(m1))
    }

    @Test("altwin_hyper_win_and_meta_win_on_mod4_do_not_falsely_set_super")
    func altwinHyperAndMetaWin() {
        let (m1, m4) = (Self.mod1, Self.mod4)
        let hyperWin = XkbModMasks.resolve(XkbRawModMasks(alt: m1, superMod: 0, hyper: m4, meta: m1, mod1: m1, mod4: m4))
        #expect(!hyperWin.superActive(m4), "Hyper on Mod4 must not set Super")
        #expect(hyperWin.hyperActive(m4) && !hyperWin.metaActive(m4))
        let metaWin = XkbModMasks.resolve(XkbRawModMasks(alt: m1, superMod: 0, hyper: 0, meta: m4, mod1: m1, mod4: m4))
        #expect(!metaWin.superActive(m4), "Meta on Mod4 must not set Super")
        #expect(!metaWin.hyperActive(m4) && metaWin.metaActive(m4) && !metaWin.altActive(m4))
    }

    @Test("legacy_shared_mod4_preserves_super_without_fabricating_hyper")
    func legacySharedMod4() {
        let (m1, m4) = (Self.mod1, Self.mod4)
        let legacy = XkbModMasks.resolve(XkbRawModMasks(alt: m1, superMod: m4, hyper: m4, meta: m1, mod1: m1, mod4: m4))
        #expect(legacy.superActive(m4) && !legacy.hyperActive(m4) && !legacy.metaActive(m1))
    }

    @Test("distinct_super_hyper_and_meta_all_work_simultaneously")
    func distinctSuperHyperMeta() {
        let (m1, m3, m4, m5) = (Self.mod1, Self.mod3, Self.mod4, Self.mod5)
        let masks = XkbModMasks.resolve(XkbRawModMasks(alt: m1, superMod: m4, hyper: m3, meta: m5, mod1: m1, mod4: m4))
        #expect(masks == XkbResolvedModMasks(alt: m1, superMod: m4, hyper: m3, meta: m5))
        let all = m1 | m3 | m4 | m5
        #expect(masks.altActive(all) && masks.superActive(all) && masks.hyperActive(all) && masks.metaActive(all))
        #expect(!masks.superActive(m3 | m5))
        #expect(masks.hyperActive(m3) && !masks.metaActive(m3))
        #expect(masks.metaActive(m5) && !masks.hyperActive(m5))
    }

    @Test("minimal_keymap_without_vmods_falls_back_to_mod1_and_mod4")
    func minimalKeymapFallback() {
        let (m1, m3, m4) = (Self.mod1, Self.mod3, Self.mod4)
        let minimal = XkbModMasks.resolve(XkbRawModMasks(mod1: m1, mod4: m4, mod5: 1 << 7))
        #expect(minimal == XkbResolvedModMasks.fallback)
        #expect(minimal.altActive(m1) && minimal.superActive(m4))
        #expect(!minimal.hyperActive(m3) && !minimal.metaActive(m1))
        let hyperOnly = XkbModMasks.resolve(XkbRawModMasks(hyper: m4, mod1: m1, mod4: m4))
        #expect(!hyperOnly.superActive(m4) && hyperOnly.hyperActive(m4))
    }

    @Test("probe_vmod_mask_recovers_unmapped_single_and_multi_bit_mappings")
    func probeVirtualModifierMask() {
        let (m3, m4) = (Self.mod3, Self.mod4)
        #expect(XkbModMasks.probeVirtualModifier { _ in false } == 0)
        #expect(XkbModMasks.probeVirtualModifier { ($0 & m3) == m3 } == m3)
        #expect(XkbModMasks.probeVirtualModifier { ($0 & (m3 | m4)) == (m3 | m4) } == m3 | m4)
        #expect(XkbModMasks.probeVirtualModifier { ($0 & (m3 | m4)) != 0 } == m3 | m4)
    }

    // MARK: - f61899696: dom_key / key_from_dom

    @Test("dom_key and key_from_dom round-trip named keys, F1-F24 and characters")
    func domKeyNames() {
        for row in DomKeyNames.named {
            #expect(domKey(row.key) == row.dom)
            #expect(keyFromDom(row.dom) == row.key)
        }
        for n in UInt8(1)...24 {
            #expect(keyFromDom("F\(n)") == .f(n))
            #expect(domKey(.f(n)) == "F\(n)")
        }
        for bad in ["F", "F0", "F01", "F+1", "F25", "f1"] {
            #expect(keyFromDom(bad) == (bad.count == 1 ? .text(bad) : nil), "should reject \(bad)")
        }
        for text in ["a", "A", " ", "é"] {
            #expect(keyFromDom(text) == .text(text))
            #expect(domKey(.text(text)) == text)
        }
        #expect(domKey(.space) == " ")
        #expect(domKey(.command("k")) == "k")
        #expect(keyFromDom("Left") == nil, "script names aren't DOM names")
        #expect(keyFromDom("Shift") == nil)
        #expect(domKey(.modifier(.shiftLeft, pressed: true)) == nil)
    }
}
