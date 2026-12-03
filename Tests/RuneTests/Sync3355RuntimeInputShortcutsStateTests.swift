import Foundation
import XCTest
@testable import Rune

/// Ports `shortcuts/hold_tests.rs` and `shortcuts/double_tap_tests.rs` (b95c7652a).
final class Sync3355RuntimeInputShortcutsStateTests: XCTestCase {
    // MARK: hold_tests.rs

    func testPressAndReleaseAlternateAndDeduplicateRepeats() {
        var state = ShortcutHoldState.idle
        XCTAssertEqual(stepShortcutHold(&state, .press), [.emit(.pressed)])
        XCTAssertEqual(state, .held)
        XCTAssertTrue(stepShortcutHold(&state, .press).isEmpty)
        XCTAssertTrue(stepShortcutHold(&state, .press).isEmpty)
        XCTAssertEqual(state, .held)
        XCTAssertEqual(stepShortcutHold(&state, .release), [.emit(.released)])
        XCTAssertEqual(state, .idle)
        XCTAssertTrue(stepShortcutHold(&state, .release).isEmpty)
        XCTAssertEqual(state, .idle)
    }

    func testCancelSynthesizesReleaseOnlyWhenHeld() {
        var state = ShortcutHoldState.idle
        XCTAssertTrue(stepShortcutHold(&state, .cancel).isEmpty)
        XCTAssertEqual(state, .idle)

        XCTAssertEqual(stepShortcutHold(&state, .press), [.emit(.pressed)])
        XCTAssertEqual(stepShortcutHold(&state, .cancel), [.emit(.released)])
        XCTAssertEqual(state, .idle)
        XCTAssertTrue(stepShortcutHold(&state, .cancel).isEmpty)
    }

    func testTrackerIsolatesMultipleShortcutsAndCleansUpOnReleaseOrCancel() {
        var tracker = ShortcutHoldTracker()
        let (a, b): (UInt32, UInt32) = (1, 2)

        XCTAssertNil(tracker.transition(a, .released))
        XCTAssertEqual(tracker.transition(a, .pressed), .pressed)
        XCTAssertNil(tracker.transition(a, .pressed))
        XCTAssertEqual(tracker.transition(b, .pressed), .pressed)

        XCTAssertEqual(tracker.cancel(a), .released)
        XCTAssertNil(tracker.cancel(a))
        XCTAssertNil(tracker.transition(a, .released))

        XCTAssertEqual(tracker.transition(b, .released), .released)
        XCTAssertNil(tracker.cancel(b))
    }

    // MARK: double_tap_tests.rs

    func testDoubleTapFiresWithinWindowAndEmitsReleaseForHoldToTalk() {
        var state = DoubleTapState.idle
        let target = ShortcutModifier.rightAlt
        let window: UInt64 = 350

        // First tap: down at 100, up at 150.
        XCTAssertTrue(stepDoubleTap(&state, target: target, maxIntervalMs: window, .modifierDown(key: .rightAlt, atMs: 100, otherModifiersHeld: false)).isEmpty)
        XCTAssertEqual(state, .firstDown(key: .rightAlt))
        // OS auto-repeat while first press is held does nothing.
        XCTAssertTrue(stepDoubleTap(&state, target: target, maxIntervalMs: window, .modifierDown(key: .rightAlt, atMs: 130, otherModifiersHeld: false)).isEmpty)
        XCTAssertEqual(state, .firstDown(key: .rightAlt))

        XCTAssertTrue(stepDoubleTap(&state, target: target, maxIntervalMs: window, .modifierUp(key: .rightAlt, atMs: 150)).isEmpty)
        XCTAssertEqual(state, .firstUp(key: .rightAlt, atMs: 150))

        // Second tap at exact boundary (150 + 350 = 500) fires Pressed.
        XCTAssertEqual(stepDoubleTap(&state, target: target, maxIntervalMs: window, .modifierDown(key: .rightAlt, atMs: 500, otherModifiersHeld: false)), [.emit(.pressed)])
        XCTAssertEqual(state, .secondDown(key: .rightAlt))

        // Hold-to-talk after double-tap: auto-repeats and unrelated keys do not cancel the hold.
        XCTAssertTrue(stepDoubleTap(&state, target: target, maxIntervalMs: window, .modifierDown(key: .rightAlt, atMs: 800, otherModifiersHeld: false)).isEmpty)
        XCTAssertTrue(stepDoubleTap(&state, target: target, maxIntervalMs: window, .otherKeyDown).isEmpty)
        XCTAssertEqual(state, .secondDown(key: .rightAlt))

        // Releasing the modifier ends the hold with Released.
        XCTAssertEqual(stepDoubleTap(&state, target: target, maxIntervalMs: window, .modifierUp(key: .rightAlt, atMs: 1800)), [.emit(.released)])
        XCTAssertEqual(state, .idle)
    }

    func testTimeoutExpiredStartsFreshFirstTapWithoutFiring() {
        var state = DoubleTapState.idle
        let target = ShortcutModifier.alt
        let window: UInt64 = 350

        _ = stepDoubleTap(&state, target: target, maxIntervalMs: window, .modifierDown(key: .leftAlt, atMs: 0, otherModifiersHeld: false))
        _ = stepDoubleTap(&state, target: target, maxIntervalMs: window, .modifierUp(key: .leftAlt, atMs: 50))
        XCTAssertEqual(state, .firstUp(key: .leftAlt, atMs: 50))

        // 351 ms after FirstUp: expired. Becomes a fresh FirstDown so a quick follow-up tap fires.
        XCTAssertTrue(stepDoubleTap(&state, target: target, maxIntervalMs: window, .modifierDown(key: .rightAlt, atMs: 401, otherModifiersHeld: false)).isEmpty)
        XCTAssertEqual(state, .firstDown(key: .rightAlt))

        _ = stepDoubleTap(&state, target: target, maxIntervalMs: window, .modifierUp(key: .rightAlt, atMs: 450))
        XCTAssertEqual(stepDoubleTap(&state, target: target, maxIntervalMs: window, .modifierDown(key: .leftAlt, atMs: 600, otherModifiersHeld: false)), [.emit(.pressed)])
    }

    func testInterveningKeyCancelsInFirstDownAndFirstUp() {
        var state = DoubleTapState.idle
        let target = ShortcutModifier.alt
        let window: UInt64 = 350

        // Chord while held (e.g. Alt+Tab): CancelledDown so releasing Alt returns to Idle, not FirstUp.
        _ = stepDoubleTap(&state, target: target, maxIntervalMs: window, .modifierDown(key: .leftAlt, atMs: 0, otherModifiersHeld: false))
        _ = stepDoubleTap(&state, target: target, maxIntervalMs: window, .otherKeyDown)
        XCTAssertEqual(state, .cancelledDown(key: .leftAlt))
        _ = stepDoubleTap(&state, target: target, maxIntervalMs: window, .modifierUp(key: .leftAlt, atMs: 80))
        XCTAssertEqual(state, .idle)
        // Next tap is a fresh FirstDown, never a second tap.
        XCTAssertTrue(stepDoubleTap(&state, target: target, maxIntervalMs: window, .modifierDown(key: .leftAlt, atMs: 120, otherModifiersHeld: false)).isEmpty)
        XCTAssertEqual(state, .firstDown(key: .leftAlt))

        // Intervening key between tap 1 and tap 2 cancels FirstUp.
        _ = stepDoubleTap(&state, target: target, maxIntervalMs: window, .modifierUp(key: .leftAlt, atMs: 150))
        XCTAssertEqual(state, .firstUp(key: .leftAlt, atMs: 150))
        _ = stepDoubleTap(&state, target: target, maxIntervalMs: window, .otherKeyDown)
        XCTAssertEqual(state, .idle)
        XCTAssertTrue(stepDoubleTap(&state, target: target, maxIntervalMs: window, .modifierDown(key: .leftAlt, atMs: 200, otherModifiersHeld: false)).isEmpty)
        XCTAssertEqual(state, .firstDown(key: .leftAlt))
    }

    func testSideSpecificTargetIgnoresOppositeSideAndCancelsPendingFirstUp() {
        var state = DoubleTapState.idle
        let target = ShortcutModifier.rightCtrl
        let window: UInt64 = 350

        // LeftCtrl alone never starts RightCtrl.
        _ = stepDoubleTap(&state, target: target, maxIntervalMs: window, .modifierDown(key: .leftCtrl, atMs: 0, otherModifiersHeld: false))
        XCTAssertEqual(state, .idle)

        // RightCtrl tap followed by LeftCtrl cancels FirstUp.
        _ = stepDoubleTap(&state, target: target, maxIntervalMs: window, .modifierDown(key: .rightCtrl, atMs: 10, otherModifiersHeld: false))
        _ = stepDoubleTap(&state, target: target, maxIntervalMs: window, .modifierUp(key: .rightCtrl, atMs: 40))
        XCTAssertEqual(state, .firstUp(key: .rightCtrl, atMs: 40))
        _ = stepDoubleTap(&state, target: target, maxIntervalMs: window, .modifierDown(key: .leftCtrl, atMs: 100, otherModifiersHeld: false))
        XCTAssertEqual(state, .idle)
    }

    func testOtherModifierHeldPreventsStartingOrCompletingDoubleTap() {
        var state = DoubleTapState.idle
        let target = ShortcutModifier.shift
        let window: UInt64 = 350

        // Shift pressed while Cmd is held does not arm FirstDown.
        _ = stepDoubleTap(&state, target: target, maxIntervalMs: window, .modifierDown(key: .leftShift, atMs: 0, otherModifiersHeld: true))
        XCTAssertEqual(state, .idle)

        // Clean first tap, then second tap while another modifier is held cancels instead of firing.
        _ = stepDoubleTap(&state, target: target, maxIntervalMs: window, .modifierDown(key: .leftShift, atMs: 10, otherModifiersHeld: false))
        _ = stepDoubleTap(&state, target: target, maxIntervalMs: window, .modifierUp(key: .leftShift, atMs: 40))
        XCTAssertTrue(stepDoubleTap(&state, target: target, maxIntervalMs: window, .modifierDown(key: .leftShift, atMs: 100, otherModifiersHeld: true)).isEmpty)
        XCTAssertEqual(state, .idle)
    }

    func testCancelWhileSecondDownSynthesizesRelease() {
        var state = DoubleTapState.idle
        let target = ShortcutModifier.super
        let window: UInt64 = 350

        _ = stepDoubleTap(&state, target: target, maxIntervalMs: window, .modifierDown(key: .leftSuper, atMs: 0, otherModifiersHeld: false))
        _ = stepDoubleTap(&state, target: target, maxIntervalMs: window, .modifierUp(key: .leftSuper, atMs: 30))
        XCTAssertEqual(stepDoubleTap(&state, target: target, maxIntervalMs: window, .modifierDown(key: .leftSuper, atMs: 100, otherModifiersHeld: false)), [.emit(.pressed)])
        XCTAssertEqual(stepDoubleTap(&state, target: target, maxIntervalMs: window, .cancel), [.emit(.released)])
        XCTAssertEqual(state, .idle)
    }

    func testBankChecksConflictsTracksMultipleModifiersAndWidens32BitTimestamps() {
        var bank = DoubleTapBank()
        let leftAlt: UInt32 = 1
        let rightAlt: UInt32 = 2
        XCTAssertNoThrow(try bank.register(leftAlt, DoublePress(.leftAlt)).get())
        XCTAssertNoThrow(try bank.register(rightAlt, DoublePress(.rightAlt)).get())
        // Side-agnostic Alt overlaps both LeftAlt and RightAlt.
        XCTAssertEqual(bank.register(3, DoublePress(.alt)).shortcutFailure, .alreadyInUse(owner: nil))
        guard case .invalidAccelerator? = bank.register(4, DoublePress(.shift).within(.zero)).shortcutFailure else {
            return XCTFail("zero interval must be rejected")
        }

        // Simulate 32-bit tick wraparound across UInt32.max -> 100.
        var seen: [(UInt32, ShortcutPhase)] = []
        let t0 = bank.widenMs(UInt32.max - 50)
        bank.onModifierKey(.rightAlt, down: true, atMs: t0) { seen.append(($0, $1)) }
        let t1 = bank.widenMs(UInt32.max - 10)
        bank.onModifierKey(.rightAlt, down: false, atMs: t1) { seen.append(($0, $1)) }
        let t2 = bank.widenMs(100)
        bank.onModifierKey(.rightAlt, down: true, atMs: t2) { seen.append(($0, $1)) }
        XCTAssertEqual(seen.map(\.0), [rightAlt])
        XCTAssertEqual(seen.map(\.1), [.pressed])

        // Unregistering while held in SecondDown reports that a synthetic Released is needed.
        XCTAssertEqual(try bank.unregister(rightAlt).get(), true)
        XCTAssertEqual(try bank.unregister(leftAlt).get(), false)
        XCTAssertTrue(bank.isEmpty)
    }

    func testModifierParsingConversionsAndPlatformTranslationHelpers() throws {
        XCTAssertEqual(try ShortcutModifier.parse("right_option"), .rightAlt)
        XCTAssertEqual(try ShortcutModifier.parse("ralt"), .rightAlt)
        XCTAssertEqual(try ShortcutModifier.parse("Option"), .alt)
        XCTAssertEqual(try ShortcutModifier.parse("left-ctrl"), .leftCtrl)
        XCTAssertEqual(try ShortcutModifier.parse("cmd"), .super)
        XCTAssertNil(ShortcutModifier("hyper"))
        XCTAssertEqual(ShortcutModifier.rightAlt.side, .right)
        XCTAssertNil(ShortcutModifier.alt.side)
        XCTAssertEqual(ShortcutModifier.fromChordMod(.primary, on: .mac), .super)
        XCTAssertEqual(ShortcutModifier.fromChordMod(.primary, on: .windows), .ctrl)
        XCTAssertEqual(ShortcutModifier.fromModifier(.altRight), .rightAlt)
        XCTAssertNil(ShortcutModifier.fromModifier(.fn))
        XCTAssertNil(ShortcutModifier.fromChordMod(.hyper, on: .linux))
        for untracked in [ModifierKey.altGraph, .hyperLeft, .hyperRight, .metaLeft, .metaRight] {
            XCTAssertNil(ShortcutModifier.fromModifier(untracked))
        }
        XCTAssertEqual(ShortcutModifier.rightAlt.description, "right_alt")
        XCTAssertEqual(DoublePress(.rightAlt).description, "double-right_alt")
        XCTAssertEqual(DoublePress(.alt).maxInterval, defaultDoublePressInterval)
        XCTAssertEqual(DoublePress(.alt).maxIntervalMs, 350)
        XCTAssertEqual(DoublePress(.alt).within(.milliseconds(300)).maxIntervalMs, 300)

        // Carbon event kinds.
        XCTAssertEqual(GlobalShortcutKeyDecoding.carbonEventPhase(5), .pressed)
        XCTAssertEqual(GlobalShortcutKeyDecoding.carbonEventPhase(6), .released)
        XCTAssertNil(GlobalShortcutKeyDecoding.carbonEventPhase(99))

        // macOS NSEventTypeFlagsChanged decoding (device-dependent + fallback).
        func flags(_ keyCode: UInt16, _ raw: UInt64) -> [String]? {
            GlobalShortcutKeyDecoding.macosFlagsChanged(keyCode: keyCode, flags: raw).map { ["\($0.modifier)", "\($0.isDown)", "\($0.otherModifiersHeld)"] }
        }
        XCTAssertEqual(flags(61, (1 << 19) | 0x0040), ["right_alt", "true", "false"])
        XCTAssertEqual(flags(61, 0), ["right_alt", "false", "false"])
        // Left Option still held when Right Option is pressed -> other mods held.
        XCTAssertEqual(flags(61, (1 << 19) | 0x0020 | 0x0040), ["right_alt", "true", "true"])
        // Command also held -> other mods held.
        XCTAssertEqual(flags(58, (1 << 19) | (1 << 20) | 0x0020), ["left_alt", "true", "true"])
        // Synthetic event without device bits falls back to the generic flag.
        XCTAssertEqual(flags(56, 1 << 17), ["left_shift", "true", "false"])
        XCTAssertNil(flags(49, 0))

        // Win32 virtual keys.
        XCTAssertEqual(GlobalShortcutKeyDecoding.win32VkToModifier(0xA5), .rightAlt)
        XCTAssertEqual(GlobalShortcutKeyDecoding.win32VkToModifier(0xA3), .rightCtrl)
        XCTAssertEqual(GlobalShortcutKeyDecoding.win32VkToModifier(0x5B), .leftSuper)
        XCTAssertNil(GlobalShortcutKeyDecoding.win32VkToModifier(0x20))

        // X11 GetKeyboardMapping keysyms.
        let syms: [UInt32] = [0, 0, 0xffe1, 0, 0xffea, 0, 0xffe4, 0, 0xffeb, 0]
        let mapped = GlobalShortcutKeyDecoding.x11ModifierKeycodes(minKeycode: 50, keysymsPerKeycode: 2, keysyms: syms)
        XCTAssertEqual(mapped.map(\.keycode), [51, 52, 53, 54])
        XCTAssertEqual(mapped.map(\.modifier), [.leftShift, .rightAlt, .rightCtrl, .leftSuper])
        XCTAssertTrue(GlobalShortcutKeyDecoding.x11ModifierKeycodes(minKeycode: 8, keysymsPerKeycode: 0, keysyms: syms).isEmpty)
        XCTAssertEqual(GlobalShortcutKeyDecoding.x11KeysymToModifier(0xffea), .rightAlt)
        XCTAssertNil(GlobalShortcutKeyDecoding.x11KeysymToModifier(0x61))
    }

    // MARK: Swift backend dispatcher (S3 hook surface)

    func testDispatcherDecodesPlatformEventsAndSinksPhasesOutsideItsLock() {
        final class Seen: @unchecked Sendable {
            let lock = NSLock()
            var events: [(UInt32, ShortcutPhase)] = []
            func add(_ id: UInt32, _ phase: ShortcutPhase) { lock.lock(); events.append((id, phase)); lock.unlock() }
        }
        let seen = Seen()
        let dispatcher = ShortcutDoubleTapDispatcher { id, phase, token in
            XCTAssertNil(token)
            seen.add(id, phase)
        }
        XCTAssertTrue(dispatcher.isEmpty)
        XCTAssertNoThrow(try dispatcher.register(7, DoublePress(.rightAlt)).get())
        XCTAssertNoThrow(try dispatcher.register(8, DoublePress(.leftCtrl)).get())
        XCTAssertTrue(dispatcher.contains(7))

        // macOS: Right Option tap, tap again within 350 ms, release.
        dispatcher.handleMacOSFlagsChanged(keyCode: 61, flags: (1 << 19) | 0x0040, timestampSeconds: 1.000)
        dispatcher.handleMacOSFlagsChanged(keyCode: 61, flags: 0, timestampSeconds: 1.050)
        dispatcher.handleMacOSFlagsChanged(keyCode: 61, flags: (1 << 19) | 0x0040, timestampSeconds: 1.200)
        dispatcher.handleMacOSFlagsChanged(keyCode: 61, flags: 0, timestampSeconds: 1.900)
        XCTAssertEqual(seen.events.map(\.0), [7, 7])
        XCTAssertEqual(seen.events.map(\.1), [.pressed, .released])

        // Win32: Left Ctrl tap, a letter in between cancels, then a clean double-tap fires.
        dispatcher.handleWin32Key(vk: 0xA2, down: true, rawTimeMs: 10)
        dispatcher.handleWin32Key(vk: 0xA2, down: false, rawTimeMs: 40)
        dispatcher.handleWin32Key(vk: 0x41, down: true, rawTimeMs: 60)
        dispatcher.handleWin32Key(vk: 0xA2, down: true, rawTimeMs: 90)
        XCTAssertEqual(seen.events.count, 2, "an intervening key cancels the pending double-press")
        dispatcher.handleWin32Key(vk: 0xA2, down: false, rawTimeMs: 120)
        dispatcher.handleWin32Key(vk: 0xA2, down: true, rawTimeMs: 200)
        XCTAssertEqual(seen.events.last.map(\.0), 8)
        XCTAssertEqual(seen.events.last.map(\.1), .pressed)

        // Unregistering a held registration is silent: the hub synthesizes the release.
        XCTAssertNoThrow(try dispatcher.unregister(8).get())
        XCTAssertEqual(seen.events.count, 3)
        XCTAssertEqual(dispatcher.unregister(8).shortcutFailure, .unknownId("8"))
        XCTAssertNoThrow(try dispatcher.unregister(7).get())
        XCTAssertTrue(dispatcher.isEmpty)
    }

    func testMonotonicMsWidensWrapsAndIgnoresBackwardJumps() {
        var clock = ShortcutMonotonicMs()
        XCTAssertEqual(clock.advance(UInt32.max - 1), 0)
        XCTAssertEqual(clock.advance(3), 5)
        XCTAssertEqual(clock.advance(2), 5, "a small backward step is held, not underflowed")
        XCTAssertEqual(clock.advance(13), 15)
    }
}

extension Result {
    fileprivate var shortcutFailure: Failure? {
        if case .failure(let error) = self { return error }
        return nil
    }
}
