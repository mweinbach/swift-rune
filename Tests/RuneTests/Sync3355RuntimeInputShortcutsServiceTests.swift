import Foundation
import XCTest
@testable import Rune

/// Ports the b95c7652a additions to `shortcuts/service/tests.rs` and `service/machine_tests.rs`
/// (hold-to-talk release delivery, synthetic release on unregister, modifier double-press
/// registration, conflicts, and backend lifetime with mixed triggers).
final class Sync3355RuntimeInputShortcutsServiceTests: XCTestCase {
    private typealias Events = [String]

    private func makeApp(_ title: String) -> App<Events> {
        App<Events>(title: title, size: Vec2(100, 100), state: []) { _, _ in el() }
    }

    private func chord(_ text: String) -> ParsedShortcut {
        try! ParsedShortcut.parseOn(text)
    }

    private func label(_ phase: ShortcutPhase) -> String {
        phase == .pressed ? "pressed" : "released"
    }

    /// Runs every queued update as the guard's host, returning the runtime's state.
    private func drain(_ guardObj: ShortcutGuard, _ shared: AppShared<Events>, _ runtime: Runtime<Events>) -> Events {
        guardObj.withReceiving {
            _ = shared.applyStateUpdates(to: runtime, at: 0)
        }
        return runtime.state
    }

    // MARK: service/tests.rs

    func testHoldShortcutEmitsPressAndReleaseDeduplicatesAndSynthesizesReleaseOnUnregister() {
        let app = makeApp("hold")
            .globalShortcut("ctrl+alt+a") { s, _ in s.append("press-only pressed") }
            .globalShortcutHold("ctrl+alt+space") { s, ev, _ in s.append("hold \(ev.phase == .pressed ? "pressed" : "released")") }
        let handle = app.handle()
        let shared = app.sharedHandle.shared
        let runtime = app.makeRuntime()
        let guardObj = ShortcutGuard.attach(shared: shared, wake: Waker {}, headless: true)
        defer { guardObj.close() }
        XCTAssertTrue(handle.takeShortcutErrors().isEmpty)

        // A press-only handler ignores Released phases cleanly.
        let pressOnly = chord("ctrl+alt+a")
        XCTAssertNoThrow(try shared.shortcuts.firePhase(pressOnly, .pressed).get())
        XCTAssertNoThrow(try shared.shortcuts.firePhase(pressOnly, .released).get())
        XCTAssertEqual(drain(guardObj, shared, runtime), ["press-only pressed"])
        runtime.state.removeAll()

        // The hold handler receives Pressed once (repeat deduplicated) and Released once (orphan ignored).
        let holdChord = chord("ctrl+alt+space")
        for phase: ShortcutPhase in [.released, .pressed, .pressed, .released, .released] {
            XCTAssertNoThrow(try shared.shortcuts.firePhase(holdChord, phase).get())
        }
        XCTAssertEqual(drain(guardObj, shared, runtime), ["hold pressed", "hold released"])
        runtime.state.removeAll()

        // Runtime hold shortcut: unregistering while held synthesizes one Released.
        let ptt = chord("ctrl+alt+p")
        let id = try! handle.registerHoldShortcut(ptt) { s, ev, _ in s.append("ptt \(ev.id) \(ev.phase == .pressed ? "pressed" : "released")") }.get()
        XCTAssertNoThrow(try shared.shortcuts.firePhase(ptt, .pressed).get())
        XCTAssertEqual(drain(guardObj, shared, runtime), ["ptt \(id) pressed"])

        // Even if a real release is already queued before unregister, the handler observes exactly one Released.
        XCTAssertNoThrow(try shared.shortcuts.firePhase(ptt, .released).get())
        XCTAssertNoThrow(try handle.unregisterShortcut(id).get())
        XCTAssertEqual(drain(guardObj, shared, runtime), ["ptt \(id) pressed", "ptt \(id) released"])
        runtime.state.removeAll()

        // Unregistering when Pressed was queued but never yet delivered synthesizes nothing.
        let id2 = try! handle.registerHoldShortcut(ptt) { s, ev, _ in s.append("ptt2 \(ev.phase == .pressed ? "pressed" : "released")") }.get()
        XCTAssertNoThrow(try shared.shortcuts.firePhase(ptt, .pressed).get())
        XCTAssertNoThrow(try handle.unregisterShortcut(id2).get())
        XCTAssertEqual(drain(guardObj, shared, runtime), [])
    }

    func testDoublePressRegistersConflictsCleanlyAndSupportsHoldMode() {
        let app = makeApp("double")
            .globalDoublePress(ShortcutModifier.leftAlt) { s, _ in s.append("left-alt pressed") }
            .globalDoublePressHold(DoublePress(.rightAlt).within(.milliseconds(300))) { s, ev, _ in
                s.append("right-alt \(ev.phase == .pressed ? "pressed" : "released")")
            }
        let handle = app.handle()
        let shared = app.sharedHandle.shared
        let runtime = app.makeRuntime()
        let guardObj = ShortcutGuard.attach(shared: shared, wake: Waker {}, headless: true)
        defer { guardObj.close() }
        XCTAssertTrue(handle.takeShortcutErrors().isEmpty)

        // Side-agnostic Alt overlaps LeftAlt/RightAlt and fails with a conflict naming this App.
        guard case .failure(.alreadyInUse) = handle.registerDoublePress(ShortcutModifier.alt, { _, _ in }) else {
            return XCTFail("side-agnostic alt must conflict with left/right alt")
        }
        // A zero interval is rejected.
        guard case .failure(.invalidAccelerator) = handle.registerDoublePress(DoublePress(.shift).within(.zero), { _, _ in }) else {
            return XCTFail("zero interval must be rejected")
        }

        // Press-only double-press fires on Pressed and ignores Released; hold mode delivers both.
        XCTAssertNoThrow(try shared.shortcuts.fireDoublePress(.leftAlt, .pressed).get())
        XCTAssertNoThrow(try shared.shortcuts.fireDoublePress(.leftAlt, .released).get())
        XCTAssertNoThrow(try shared.shortcuts.fireDoublePress(.rightAlt, .pressed).get())
        XCTAssertNoThrow(try shared.shortcuts.fireDoublePress(.rightAlt, .released).get())
        XCTAssertEqual(drain(guardObj, shared, runtime), ["left-alt pressed", "right-alt pressed", "right-alt released"])

        // Unregistering a runtime double-press-hold while held synthesizes Released.
        runtime.state.removeAll()
        let id = try! handle.registerDoublePressHold(ShortcutModifier.rightCtrl) { s, ev, _ in
            s.append("right-ctrl \(ev.phase == .pressed ? "pressed" : "released")")
        }.get()
        XCTAssertNoThrow(try shared.shortcuts.fireDoublePress(.rightCtrl, .pressed).get())
        XCTAssertEqual(drain(guardObj, shared, runtime), ["right-ctrl pressed"])
        XCTAssertNoThrow(try handle.unregisterShortcut(id).get())
        XCTAssertEqual(drain(guardObj, shared, runtime), ["right-ctrl pressed", "right-ctrl released"])
    }

    func testNativeBackendStaysConnectedWhileEitherChordOrDoublePressIsRegistered() {
        final class Counter: @unchecked Sendable {
            let lock = NSLock()
            var drops = 0
            var wantsRelease: [UInt32: Bool] = [:]
            func drop() { lock.lock(); drops += 1; lock.unlock() }
            var value: Int { lock.lock(); defer { lock.unlock() }; return drops }
        }
        final class TrackingDriver: ShortcutPhaseBackendDriver {
            let counter: Counter
            init(_ counter: Counter) { self.counter = counter }
            func register(id: UInt32, shortcut: ParsedShortcut) -> Result<Void, ShortcutError> { .success(()) }
            func register(id: UInt32, shortcut: ParsedShortcut, details: ShortcutDetails) -> Result<Void, ShortcutError> {
                counter.lock.lock(); counter.wantsRelease[id] = details.wantsRelease; counter.lock.unlock()
                return .success(())
            }
            func registerDoublePress(id: UInt32, trigger: DoublePress, wantsRelease: Bool) -> Result<Void, ShortcutError> {
                counter.lock.lock(); counter.wantsRelease[id] = wantsRelease; counter.lock.unlock()
                return .success(())
            }
            func unregister(id: UInt32) -> Result<Void, ShortcutError> { .success(()) }
            deinit { counter.drop() }
        }
        let counter = Counter()
        let app = makeApp("mixed")
            .globalShortcutHold("ctrl+alt+super+f21") { _, _, _ in }
            .globalDoublePress(ShortcutModifier.rightAlt) { _, _ in }
        let handle = app.handle()
        let guardObj = ShortcutGuard.attachWith(
            shared: app.sharedHandle.shared, wake: Waker {}, headless: false,
            connect: { _, _ in .success(TrackingDriver(counter)) }
        )
        XCTAssertTrue(handle.takeShortcutErrors().isEmpty)
        counter.lock.lock()
        XCTAssertEqual(counter.wantsRelease.values.sorted { !$0 && $1 }, [false, true], "hold chords ask the backend for releases; press-only double-press does not")
        counter.lock.unlock()

        let extra = try! handle.registerDoublePress(ShortcutModifier.leftShift) { _, _ in }.get()
        XCTAssertNoThrow(try handle.unregisterShortcut(extra).get())
        XCTAssertEqual(counter.value, 0, "backend stays alive while other triggers remain")
        guardObj.close()
        XCTAssertEqual(counter.value, 1, "backend drops once host shuts down")
    }

    func testPressOnlyBackendRefusesDoublePressAsUnsupportedAndReportsStartupError() {
        final class PressOnlyDriver: ShortcutBackendDriver {
            func register(id: UInt32, shortcut: ParsedShortcut) -> Result<Void, ShortcutError> { .success(()) }
            func unregister(id: UInt32) -> Result<Void, ShortcutError> { .success(()) }
        }
        let app = makeApp("portal-like")
            .globalDoublePress(ShortcutModifier.rightSuper) { _, _ in }
        let handle = app.handle()
        let guardObj = ShortcutGuard.attachWith(
            shared: app.sharedHandle.shared, wake: Waker {}, headless: false,
            connect: { _, _ in .success(PressOnlyDriver()) }
        )
        defer { guardObj.close() }
        XCTAssertEqual(handle.takeShortcutErrors(), [.unsupported])
        guard case .failure(.unsupported) = handle.registerDoublePressHold(ShortcutModifier.leftSuper, { _, _, _ in }) else {
            return XCTFail("a backend without double-press support must refuse it")
        }
    }

    func testDoublePressClaimsNameTheOtherAppAndChordsNeverConflictWithDoublePresses() {
        final class Accept: ShortcutPhaseBackendDriver {
            func register(id: UInt32, shortcut: ParsedShortcut) -> Result<Void, ShortcutError> { .success(()) }
            func registerDoublePress(id: UInt32, trigger: DoublePress, wantsRelease: Bool) -> Result<Void, ShortcutError> { .success(()) }
            func unregister(id: UInt32) -> Result<Void, ShortcutError> { .success(()) }
        }
        let claims = ShortcutProcessClaims()
        let doubleClaims = ShortcutDoublePressClaims()
        func engine(_ title: String) -> ShortcutServiceEngine {
            ShortcutServiceEngine(
                title: title, wayland: false, sink: { _, _, _ in },
                connect: { _, _ in .failure(.unsupported) },
                bindings: .connected(native: Accept(), registrations: [:]),
                claims: claims, doublePressClaims: doubleClaims
            )
        }
        let first = engine("First")
        let second = engine("Second")
        XCTAssertNoThrow(try first.registerTrigger(id: 0x7100_0001, trigger: .doublePress(DoublePress(.rightCtrl)), details: .default).get())
        let dup = second.registerTrigger(id: 0x7100_0002, trigger: .doublePress(DoublePress(.ctrl)), details: .hold())
        XCTAssertEqual(dup.shortcutFailure, .alreadyInUse(owner: "First"))
        // A chord never conflicts with a double-press.
        XCTAssertNoThrow(try second.registerTrigger(id: 0x7100_0003, trigger: .chord(chord("ctrl+alt+shift+f19")), details: .default).get())
        // Releasing the first engine's registration frees the modifier for the second.
        XCTAssertNoThrow(try first.unregister(id: 0x7100_0001).get())
        XCTAssertEqual(doubleClaims.count, 0)
        XCTAssertNoThrow(try second.registerTrigger(id: 0x7100_0004, trigger: .doublePress(DoublePress(.ctrl)), details: .default).get())
        XCTAssertEqual(second.owner(ofDoublePress: DoublePress(.leftCtrl)), "Second")
        second.release()
        XCTAssertEqual(doubleClaims.count, 0)
        XCTAssertEqual(claims.count, 0)
    }

    // MARK: service/machine_tests.rs

    func testNoBackendConnectsWhileAnEmptyBackendBinds() {
        let trigger = ShortcutTrigger.chord(chord("ctrl+alt+shift+f22"))
        var none = ShortcutTriggerBindingsState<Int>.disconnected
        guard case .connect? = stepShortcutTriggerBindings(&none, event: .register(id: 1, trigger: trigger, claimed: false)).first else {
            return XCTFail("a disconnected engine connects first")
        }
        var empty = ShortcutTriggerBindingsState<Int>.connected(native: 0, registrations: [:])
        guard case .bind? = stepShortcutTriggerBindings(&empty, event: .register(id: 1, trigger: trigger, claimed: false)).first else {
            return XCTFail("an empty connected engine binds")
        }
    }

    func testTheLastUnregistrationClosesBeforeDisclaimingAndReleaseClosesFirst() {
        let trigger = ShortcutTrigger.chord(chord("ctrl+alt+shift+f22"))
        var state = ShortcutTriggerBindingsState<Int>.connected(native: 0, registrations: [1: trigger])
        let effects = stepShortcutTriggerBindings(&state, event: .unbound(1))
        guard effects.count == 2, case .disconnect = effects[0], case .disclaim = effects[1] else {
            return XCTFail("the native goes first, so the claim outlives the grab it describes: \(effects)")
        }

        state = .connected(native: 0, registrations: [1: trigger])
        let released = stepShortcutTriggerBindings(&state, event: .release)
        guard released.count == 2, case .disconnect = released[0], case .disclaimAll = released[1] else {
            return XCTFail("release disconnects then disclaims all: \(released)")
        }
        guard case .disconnected = state else { return XCTFail("release leaves the engine disconnected") }
    }

    func testTriggerConflictsAndLookupsMatchUpstream() {
        let a = ShortcutTrigger.chord(chord("ctrl+alt+k"))
        let b = ShortcutTrigger.chord(chord("ctrl+alt+k"))
        let c = ShortcutTrigger.chord(chord("ctrl+alt+j"))
        let alt = ShortcutTrigger.doublePress(DoublePress(.alt))
        let rightAlt = ShortcutTrigger.doublePress(DoublePress(.rightAlt).within(.milliseconds(200)))
        let rightCtrl = ShortcutTrigger.doublePress(DoublePress(.rightCtrl))
        XCTAssertTrue(a.conflicts(with: b))
        XCTAssertFalse(a.conflicts(with: c))
        XCTAssertTrue(alt.conflicts(with: rightAlt), "intervals don't matter; overlapping keys do")
        XCTAssertFalse(rightAlt.conflicts(with: rightCtrl))
        XCTAssertFalse(a.conflicts(with: alt))

        var state = ShortcutTriggerBindingsState<Int>.virtual([:])
        XCTAssertTrue(stepShortcutTriggerBindings(&state, event: .register(id: 1, trigger: rightAlt, claimed: false)).isEmpty)
        XCTAssertTrue(stepShortcutTriggerBindings(&state, event: .register(id: 2, trigger: a, claimed: false)).isEmpty)
        guard case .refuse(.alreadyInUse)? = stepShortcutTriggerBindings(&state, event: .register(id: 3, trigger: alt, claimed: false)).first else {
            return XCTFail("virtual bindings refuse an overlapping double-press")
        }
        XCTAssertEqual(state.findDoublePress(.rightAlt), 1)
        XCTAssertNil(state.findDoublePress(.leftAlt))
        XCTAssertEqual(state.find(chord("ctrl+alt+k")), 2)
        XCTAssertTrue(state.hasConflict(alt))
        XCTAssertFalse(state.hasConflict(rightCtrl))
    }

    func testShortcutDetailsTrimAndCarryReleasePreference() {
        XCTAssertEqual(ShortcutDetails.default, ShortcutDetails(id: nil, description: nil, wantsRelease: false))
        XCTAssertEqual(ShortcutDetails.hold().wantsRelease, true)
        let named = ShortcutDetails.namedHold("  ptt  ", "   ")
        XCTAssertEqual(named.id, "ptt")
        XCTAssertNil(named.description)
        XCTAssertTrue(named.wantsRelease)
        XCTAssertFalse(ShortcutDetails.named("a", "b").wantsRelease)
    }
}

extension Result {
    fileprivate var shortcutFailure: Failure? {
        if case .failure(let error) = self { return error }
        return nil
    }
}
