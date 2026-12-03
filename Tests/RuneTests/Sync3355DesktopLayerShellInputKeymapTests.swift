import Foundation
import Testing
@testable import Rune

/// Upstream `a48b98368` (`layer_shell_machine/keymap_cache_tests.rs`, `layer_shell/keys_tests.rs`
/// keymap-reuse case) and `7a0e834c6` (`platform/wayland/keyboard_repeat_tests.rs`, behavior level).
@Suite struct Sync3355DesktopLayerShellInputKeymapTests {
    final class FakeKeymap: Sendable {
        let text: String
        let compileID: Int
        init(text: String, compileID: Int) {
            self.text = text
            self.compileID = compileID
        }
    }

    private func req<T>(_ value: T?, sourceLocation: SourceLocation = #_sourceLocation) throws -> T {
        try #require(value, sourceLocation: sourceLocation)
    }

    // MARK: - keymap_cache_tests.rs

    @Test func reusesCachedEntryForSamePayloadAndReplacesOnLayoutChange() throws {
        var cache = WaylandKeymapCache<FakeKeymap>()
        var compiles = 0
        let compile = { (text: String) -> FakeKeymap? in
            compiles += 1
            return FakeKeymap(text: text, compileID: compiles)
        }

        let usPayload = "xkb_keymap { layout = us; };"
        var first: FakeKeymap? = try req(cache.getOrCompile(usPayload, compile: compile))
        var second: FakeKeymap? = try req(cache.getOrCompile(usPayload, compile: compile))
        #expect(compiles == 1, "identical payload must reuse the cached keymap")
        #expect(first === second, "cache hit must return the same handle")

        // Different payload with the exact same byte length must still invalidate the cache.
        let dePayload = "xkb_keymap { layout = de; };"
        #expect(usPayload.utf8.count == dePayload.utf8.count)
        weak var firstWeak = first
        first = nil
        second = nil
        #expect(firstWeak != nil, "cache retains the active keymap while idle")

        let deFirst = try req(cache.getOrCompile(dePayload, compile: compile))
        #expect(compiles == 2, "new payload of same length must recompile")
        #expect(deFirst.text == dePayload)
        #expect(firstWeak == nil, "replacing the entry must release the old keymap")

        let deSecond = try req(cache.getOrCompile(dePayload, compile: compile))
        #expect(compiles == 2, "repeated new layout must hit the updated entry")
        #expect(deFirst === deSecond)

        // Different byte length also invalidates and replaces cleanly.
        let frPayload = "xkb_keymap { layout = fr_azerty; };"
        let fr = try req(cache.getOrCompile(frPayload, compile: compile))
        #expect(compiles == 3)
        #expect(fr.text == frPayload)

        // Bounded to one entry: switching back to an earlier payload recompiles.
        let usAgain = try req(cache.getOrCompile(usPayload, compile: compile))
        #expect(compiles == 4)
        #expect(usAgain.text == usPayload)
    }

    @Test func failedCompileReturnsNilAndPreservesCachedEntry() throws {
        var cache = WaylandKeymapCache<FakeKeymap>()
        var compiles = 0

        var first: FakeKeymap? = try req(cache.getOrCompile("valid_layout") { text in
            compiles += 1
            return FakeKeymap(text: text, compileID: compiles)
        })
        #expect(compiles == 1)

        let failed = cache.getOrCompile("corrupt_layout") { _ -> FakeKeymap? in
            compiles += 1
            return nil
        }
        #expect(failed == nil)
        #expect(compiles == 2)

        // The previous valid entry must remain cached and usable without recompiling.
        var afterFail: FakeKeymap? = try req(cache.getOrCompile("valid_layout") { _ -> FakeKeymap? in
            Issue.record("must reuse preserved cache entry")
            return nil
        })
        #expect(first === afterFail)
        #expect(compiles == 2)

        // Explicit clear drops the entry so the next request compiles again.
        weak var weakFirst = first
        first = nil
        afterFail = nil
        cache.clear()
        #expect(weakFirst == nil)

        let rebuilt = try req(cache.getOrCompile("valid_layout") { text in
            compiles += 1
            return FakeKeymap(text: text, compileID: compiles)
        })
        #expect(rebuilt.compileID == 3 && compiles == 3)
    }

    @Test func cacheKeyIsLengthPlusBlake3Digest() {
        let a = WaylandKeymapCache<Int>.Key.of("xkb_keymap { layout = us; };")
        let b = WaylandKeymapCache<Int>.Key.of("xkb_keymap { layout = de; };")
        #expect(a.len == b.len)
        #expect(a.hash.count == 32 && b.hash.count == 32)
        #expect(a != b)
        #expect(a == WaylandKeymapCache<Int>.Key.of("xkb_keymap { layout = us; };"))
    }

    // MARK: - keys_tests.rs::a_keyboard_surface_reuses_the_compiled_keymap_until_the_seat_sends_another

    struct Masks: Equatable, Sendable { var hyper: UInt32 }

    @Test func aKeyboardSurfaceReusesTheCompiledKeymapUntilTheSeatSendsAnother() throws {
        var compiler = WaylandKeymapCompiler<FakeKeymap, Masks>()
        let compile = { (text: String) -> FakeKeymap? in
            text.hasPrefix("xkb_keymap") ? FakeKeymap(text: text, compileID: 0) : nil
        }
        let resolve = { (map: FakeKeymap) -> Masks in Masks(hyper: map.text.contains("Hyper_L") ? 1 << 5 : 0) }
        let us = "xkb_keymap { q, Q }"
        let azerty = "xkb_keymap { a, A; key <CAPS> { [ Hyper_L ] }; }"

        #expect(compiler.compilations == 0)
        let first = try req(compiler.compileKeymap(us, compile: compile, resolveMasks: resolve))
        #expect(compiler.compilations == 1)
        let second = try req(compiler.compileKeymap(us, compile: compile, resolveMasks: resolve))
        #expect(compiler.compilations == 1, "same seat payload must reuse the compiled keymap")
        #expect(first.keymap === second.keymap)
        #expect(first.masks == Masks(hyper: 0))

        let bad = compiler.compileKeymap("not a valid xkb keymap", compile: compile, resolveMasks: resolve)
        #expect(bad == nil)
        #expect(compiler.compilations == 2)
        let afterBad = try req(compiler.compileKeymap(us, compile: compile, resolveMasks: resolve))
        #expect(compiler.compilations == 2, "failed compile must not evict cached keymap")
        #expect(afterBad.keymap === first.keymap)

        // A layout change compiles the new payload, replaces the entry and refreshes the masks.
        let next = try req(compiler.compileKeymap(azerty, compile: compile, resolveMasks: resolve))
        #expect(compiler.compilations == 3)
        #expect(next.keymap !== first.keymap)
        #expect(next.masks.hyper == 1 << 5, "new keymap must refresh cached modifier masks")
        let nextCached = try req(compiler.compileKeymap(azerty, compile: compile, resolveMasks: resolve))
        #expect(compiler.compilations == 3)
        #expect(nextCached.keymap === next.keymap)

        // Each owner (upstream: each thread) keeps its own cache and counter.
        var other = WaylandKeymapCompiler<FakeKeymap, Masks>()
        _ = other.compileKeymap(us, compile: compile, resolveMasks: resolve)
        #expect(other.compilations == 1)
        #expect(compiler.compilations == 3)

        compiler.clear()
        #expect(compiler.compilations == 0)
        _ = compiler.compileKeymap(azerty, compile: compile, resolveMasks: resolve)
        #expect(compiler.compilations == 1)
    }

    // MARK: - layer_shell_tests.rs::special_keysyms_are_named_keys (39ebfbf6f + bcd0aec10)

    typealias Keys = WaylandKeymapKeys

    @Test func specialKeysymsAreLockKeysAndLogicalModifiers() {
        for (symbol, key) in [(UInt32(0xffe5), Keys.LockKey.capsLock), (0xff7f, .numLock), (0xff14, .scrollLock), (0xff7e, .modeChange), (0xfe08, .groupNext)] {
            #expect(Keys.lockKeysym(symbol) == key, "keysym \(symbol)")
        }
        #expect(Keys.lockKeysym(0x61) == nil)
        for symbol in [UInt32(0xfe03), 0xfe04, 0xfe05] {
            #expect(Keys.modifierKeysym(symbol, baseSymbol: symbol) == .altGraph, "keysym \(symbol)")
            #expect(Keys.lockKeysym(symbol) == nil, "AltGraph routes via modifier keys, not Key")
        }
        #expect(Keys.modifierKeysym(0xffed, baseSymbol: 0xffed) == .hyperLeft)
        #expect(Keys.modifierKeysym(0xffee, baseSymbol: 0xffee) == .hyperRight)
        #expect(Keys.modifierKeysym(0xffe7, baseSymbol: 0xffe7) == .metaLeft)
        #expect(Keys.modifierKeysym(0xffe8, baseSymbol: 0xffe8) == .metaRight)
        // Shifted Alt_L/Alt_R producing Meta_L/Meta_R must stay AltLeft/AltRight, not override to Meta.
        #expect(Keys.modifierKeysym(0xffe7, baseSymbol: 0xffe9) == nil)
        #expect(Keys.modifierKeysym(0xffe8, baseSymbol: 0xffea) == nil)
        #expect(Keys.modifierKeysym(0xffe9, baseSymbol: 0xffe9) == nil)
    }

    // MARK: - keys_tests.rs::xkb_virtual_modifiers_distinguish_super_hyper_and_meta_in_layer_shell

    @Test func xkbVirtualModifiersDistinguishSuperHyperAndMetaInLayerShell() {
        let mod1: UInt32 = 1 << 3, mod3: UInt32 = 1 << 5, mod4: UInt32 = 1 << 6
        func mods(_ eff: UInt32, _ masks: Keys.ModMasks) -> (alt: Bool, logo: Bool) {
            let f = Keys.keyModFlags(shift: false, ctrl: false, effective: eff, masks: masks)
            return (f.alt, f.logo)
        }
        func ext(_ eff: UInt32, _ masks: Keys.ModMasks) -> Keys.ModifierState {
            Keys.keyModifierState(.init(effective: eff), masks: masks)
        }

        // 1. caps:hyper (Super=Mod4, Hyper=Mod3, Alt=Mod1): Hyper does NOT set Mods.logo.
        let capsHyper = Keys.ModMasks(alt: mod1, superMod: mod4, hyper: mod3, meta: 0)
        #expect(!mods(mod3, capsHyper).logo, "Hyper on Mod3 must not set Mods.logo")
        #expect(ext(mod3, capsHyper).hyper && !ext(mod3, capsHyper).xkbMeta)
        #expect(mods(mod4, capsHyper).logo, "Super on Mod4 must set Mods.logo")
        #expect(!ext(mod4, capsHyper).hyper && !ext(mod4, capsHyper).xkbMeta)
        #expect(mods(mod3 | mod4, capsHyper).logo)
        #expect(ext(mod3 | mod4, capsHyper).hyper)

        // 2. altwin:hyper_win (Super unmapped, Hyper=Mod4): Mod4 reports hyper, NOT Mods.logo.
        let hyperWin = Keys.ModMasks(alt: mod1, superMod: 0, hyper: mod4, meta: 0)
        #expect(!mods(mod4, hyperWin).logo, "Hyper on Mod4 must not falsely set Mods.logo")
        #expect(ext(mod4, hyperWin).hyper)
        #expect(!ext(mod4, hyperWin).xkbMeta)

        // 3. altwin:meta_win (Super unmapped, Meta=Mod4, Alt=Mod1): Mod4 reports xkbMeta, NOT logo/alt.
        let metaWin = Keys.ModMasks(alt: mod1, superMod: 0, hyper: 0, meta: mod4)
        #expect(!mods(mod4, metaWin).logo && !mods(mod4, metaWin).alt, "Meta on Mod4 must not set Mods.logo or Mods.alt")
        #expect(ext(mod4, metaWin).xkbMeta && !ext(mod4, metaWin).hyper)
        #expect(mods(mod1, metaWin).alt)
        #expect(!ext(mod1, metaWin).xkbMeta)

        // Fallback before a keymap: Alt = Mod1, Super = Mod4, no Hyper/Meta.
        #expect(mods(mod1, .fallback).alt && mods(mod4, .fallback).logo)
        #expect(!ext(mod3 | mod4, .fallback).hyper && !ext(mod4, .fallback).xkbMeta)
    }

    @Test func keyModifierStateReportsLocksAndAltGraph() {
        let masks = Keys.ModMasks.fallback
        #expect(Keys.keyModifierState(.init(capsActive: true, numActive: true), masks: masks)
            == .init(capsLock: true, numLock: true))
        // ScrollLock comes from the modifier or the LED.
        #expect(Keys.keyModifierState(.init(scrollLedActive: true), masks: masks).scrollLock)
        #expect(Keys.keyModifierState(.init(scrollLockActive: true), masks: masks).scrollLock)
        // AltGraph reads LevelThree when declared, else ISO_Level3_Shift.
        #expect(Keys.keyModifierState(.init(levelThreeDeclared: true, levelThreeActive: true, isoLevel3Active: false), masks: masks).altGraph)
        #expect(!Keys.keyModifierState(.init(levelThreeDeclared: true, levelThreeActive: false, isoLevel3Active: true), masks: masks).altGraph)
        #expect(Keys.keyModifierState(.init(levelThreeDeclared: false, isoLevel3Active: true), masks: masks).altGraph)
    }

    // MARK: - keyboard_repeat_tests.rs (7a0e834c6, behavior level)

    typealias Scope = WaylandKeymapRepeatScope

    final class ScopeHarness {
        var state = Scope.State.initial
        var windows = Scope.Windows()
        func step(_ event: Scope.Event) -> Effects<Scope.Effect> {
            Scope.step(state: &state, windows: windows, event: event)
        }
    }

    @Test func waylandKeyboardRepeatIsScopedToLiveFocusedWindows() {
        let win: Scope.WindowID = 1
        let overlay: Scope.WindowID = 99
        let h = ScopeHarness()
        h.windows = Scope.Windows(live: [win])

        // Default cadence stays 40 ms gap after 200 ms.
        #expect(Scope.RepeatInfo.default == .repeat(gap: 0.040, delay: 0.200))

        // Focused live window: press delivers and arms the repeat timer after the delay.
        _ = h.step(.enter(surface: win))
        #expect(h.step(.pressed(keycode: 38, repeats: true)).array == [
            .key(window: win, keycode: 38, pressed: true, isRepeat: false),
            .armTimer(after: 0.200),
        ])
        #expect(h.step(.timer).array == [
            .key(window: win, keycode: 38, pressed: true, isRepeat: true),
            .armTimer(after: 0.040),
        ])

        // Entering a foreign surface (layer-shell overlay) drops the repeat and clears window_id.
        #expect(h.step(.enter(surface: overlay)).array == [.disarmTimer])
        #expect(h.state.windowID == nil && h.state.currentRepeat == nil && !h.state.timerArmed)
        // Keys pressed while the overlay holds focus never arm the window repeat.
        #expect(h.step(.pressed(keycode: 38, repeats: true)).array.isEmpty)
        #expect(!h.state.timerArmed)

        // A running repeat stops on the next tick once its window is closed.
        _ = h.step(.enter(surface: win))
        _ = h.step(.pressed(keycode: 40, repeats: true))
        h.windows.closed.insert(win)
        #expect(h.step(.timer).array.isEmpty)
        #expect(h.state.currentRepeat == nil && !h.state.timerArmed && h.state.windowID == nil)
        // A late release targets no dead window.
        #expect(h.step(.released(keycode: 40, repeats: true)).array.isEmpty)

        // Leave for a reaped window still clears a stale window_id.
        h.windows = Scope.Windows(live: [win])
        _ = h.step(.enter(surface: win))
        h.windows.live.remove(win)
        _ = h.step(.leave(surface: win))
        #expect(h.state.windowID == nil)

        // Modifiers without a live focused window are held for the next Enter (GNOME ordering).
        #expect(h.step(.modifiers).array.isEmpty)
        #expect(h.state.modifiersPending)
        h.windows.live.insert(win)
        #expect(h.step(.enter(surface: win)).array == [.modifiers(window: win)])
    }

    @Test func waylandKeyboardRepeatReleaseAndRepeatInfoStopTheMatchingRepeat() {
        let win: Scope.WindowID = 7
        let h = ScopeHarness()
        h.windows = Scope.Windows(live: [win])
        _ = h.step(.enter(surface: win))

        // Non-repeating keys never arm.
        #expect(h.step(.pressed(keycode: 50, repeats: false)).array == [
            .key(window: win, keycode: 50, pressed: true, isRepeat: false),
        ])
        _ = h.step(.pressed(keycode: 38, repeats: true))
        // Releasing another key keeps the repeat; releasing the repeating one stops it.
        #expect(h.step(.released(keycode: 50, repeats: false)).array == [
            .key(window: win, keycode: 50, pressed: false, isRepeat: false),
        ])
        #expect(h.state.timerArmed)
        #expect(h.step(.released(keycode: 38, repeats: true)).array == [
            .key(window: win, keycode: 38, pressed: false, isRepeat: false),
            .disarmTimer,
        ])

        // rate == 0 disables and stops a running repeat; a new rate restores repeat with its cadence.
        _ = h.step(.pressed(keycode: 38, repeats: true))
        #expect(h.step(.repeatInfo(rate: 0, delayMs: 500)).array == [.disarmTimer])
        #expect(h.state.repeatInfo == .disable)
        #expect(h.step(.pressed(keycode: 38, repeats: true)).array == [
            .key(window: win, keycode: 38, pressed: true, isRepeat: false),
        ])
        _ = h.step(.repeatInfo(rate: 50, delayMs: 300))
        #expect(h.state.repeatInfo == .repeat(gap: 0.020, delay: 0.300))
        #expect(h.step(.pressed(keycode: 38, repeats: true)).array == [
            .key(window: win, keycode: 38, pressed: true, isRepeat: false),
            .armTimer(after: 0.300),
        ])
        // Leave drops the repeat regardless of which window it was for.
        #expect(h.step(.leave(surface: win)).array == [.disarmTimer])
        #expect(h.state.windowID == nil)
    }
}
