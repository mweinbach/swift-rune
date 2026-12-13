import Foundation
#if canImport(UIKit) && os(iOS)
import UIKit
#endif

// iOS hardware-keyboard press routing (`crates/rune/src/platform/ios/presses.rs` + the key parts of
// `platform/ios/machine.rs` / `driver.rs`, upstream 23f463aa9 + dc55e616e).
//
// Upstream registers `pressesBegan/Changed/Ended/Cancelled:withEvent:` on `RuneView`, converts each
// `UIPress.key` into a `RawUiKey`, steps the view machine (`Event::KeyDown/KeyChanged/KeyUp/
// KeyRepeatTimer`) and executes `Effect::Key/ModifiersChanged/ScheduleKeyRepeat/KeysLost`. Swift's
// `RuneIOSView` is a native UIKit subclass, so the machine is the pure `IOSHardwareKeyboard` below,
// runtime delivery is `IOSKeyDelivery`, and the UIKit glue is the non-generic `IOSPressRouter`.

/// Pure hardware-keyboard state machine for `RuneIOSView` (key parts of `ios::machine::State`).
public struct IOSHardwareKeyboard: Sendable, Hashable {
    public enum Event: Sendable, Hashable {
        /// `pressesBegan:withEvent:`.
        case keyDown(IOSRawUIKey)
        /// `pressesChanged:withEvent:` (modifier flags changed while keys are held).
        case keyChanged(IOSRawUIKey)
        /// `pressesEnded:withEvent:` / `pressesCancelled:withEvent:`.
        case keyUp(IOSRawUIKey)
        /// One-shot repeat timer armed by `Effect.scheduleRepeat` fired.
        case repeatTimer(AttemptToken)
        /// View backgrounded, detached from its window or destroyed (`cancel_hardware_keys`).
        case cancel
    }

    public enum Effect: Sendable, Hashable {
        case key(IOSMappedKey, pressed: Bool, repeat: Bool)
        case modifiersChanged(Mods, IOSKeyLockState)
        case scheduleRepeat(attempt: AttemptToken, secs: Double)
        case keysLost
    }

    public private(set) var repeatState: IOSKeyRepeatState = .idle
    public private(set) var held = IOSHeldKeys()
    public private(set) var lastMods: Mods = .none
    public private(set) var lastLockState = IOSKeyLockState()
    private var seq = Seq()

    public init() {}

    /// Advances the machine. `canDraw` mirrors upstream `State::can_draw()` (foreground, window
    /// attached, surface attached, not destroyed); `attached` mirrors `Surface::Attached`.
    ///
    /// Every non-empty result that delivers a key or modifier change should wake the frame loop
    /// (upstream appends `Effect::StartDisplayLink` via `ensure_link_running`).
    public mutating func step(_ event: Event, canDraw: Bool = true, attached: Bool = true) -> [Effect] {
        switch event {
        case .keyDown(let raw):
            guard canDraw, let mapped = IOSKeys.map(raw, pressed: true) else { return [] }
            held.press(raw.hidUsage, mods: mapped.mods)
            lastMods = mapped.mods
            lastLockState = mapped.lockState
            let repeatFx = IOSKeyRepeat.step(&seq, &repeatState, .press(mapped))
            var out: [Effect] = [.key(mapped, pressed: true, repeat: false)]
            for case .schedule(let attempt, let secs) in repeatFx {
                out.append(.scheduleRepeat(attempt: attempt, secs: secs))
            }
            return out
        case .keyChanged(let raw):
            guard canDraw else { return [] }
            let mods = IOSKeys.mods(flags: raw.modifierFlags)
            let lock = IOSKeys.lockState(flags: raw.modifierFlags)
            guard mods != lastMods || lock != lastLockState else { return [] }
            lastMods = mods
            lastLockState = lock
            held.noteMods(mods)
            _ = IOSKeyRepeat.step(&seq, &repeatState, .modifiersChanged(mods))
            return [.modifiersChanged(mods, lock)]
        case .keyUp(let raw):
            guard let mapped = IOSKeys.map(raw, pressed: false) else { return [] }
            held.release(raw.hidUsage, mods: mapped.mods)
            lastMods = mapped.mods
            lastLockState = mapped.lockState
            _ = IOSKeyRepeat.step(&seq, &repeatState, .release(mapped))
            return attached ? [.key(mapped, pressed: false, repeat: false)] : []
        case .repeatTimer(let attempt):
            guard canDraw else {
                _ = IOSKeyRepeat.step(&seq, &repeatState, .cancel)
                return []
            }
            return IOSKeyRepeat.step(&seq, &repeatState, .timer(attempt)).map { fx in
                switch fx {
                case .emitRepeat(let key): return .key(key, pressed: true, repeat: true)
                case .schedule(let attempt, let secs): return .scheduleRepeat(attempt: attempt, secs: secs)
                }
            }
        case .cancel:
            _ = IOSKeyRepeat.step(&seq, &repeatState, .cancel)
            let hadKeys = held.clearAny()
            let hadMods = lastMods != .none || !lastLockState.isEmpty
            lastMods = .none
            lastLockState = IOSKeyLockState()
            return (hadKeys || hadMods) ? [.keysLost] : []
        }
    }
}

/// Delivers mapped hardware keys into a `Runtime` (upstream `driver.rs::IosApp::{key,
/// modifiers_changed, keys_lost}`).
public enum IOSKeyDelivery {
    /// Physical key + logical fallback + base char, or the logical key alone when no HID usage maps.
    /// Standalone modifier keys additionally dispatch `Key.modifier(_, pressed:)` like the macOS host.
    @MainActor
    @discardableResult
    public static func deliver<S>(_ key: IOSMappedKey, pressed: Bool, repeat isRepeat: Bool,
                                  to runtime: Runtime<S>, at now: Double) -> Bool {
        runtime.setKeyModifierState(key.lockState.runtimeState)
        if key.isModifier {
            runtime.dispatchModifiers(key.mods, at: now)
            var took = false
            if let physical = key.physical {
                took = runtime.physicalInput(.key(key: physical, mods: key.mods, pressed: pressed, repeat: false), at: now)
            }
            if let modKey = key.modifierKey {
                took = runtime.keyDown(KeyEvent(key: .modifier(modKey, pressed: pressed), mods: key.mods), at: now) || took
            }
            return took
        }
        if let physical = key.physical {
            return runtime.physicalInput(.key(key: physical, mods: key.mods, pressed: pressed, repeat: isRepeat,
                                              text: pressed ? key.text : nil, consumedMods: pressed ? key.consumedMods : .none),
                                         fallbackKey: key.logical, baseChar: key.base, at: now)
        }
        guard let ev = key.logical else { return false }
        if !pressed { return runtime.keyUp(ev, at: now) }
        return runtime.keyDown(ev, isRepeat: isRepeat, at: now)
    }

    /// `pressesChanged` modifier-only update.
    @MainActor
    public static func modifiersChanged<S>(_ mods: Mods, lockState: IOSKeyLockState = IOSKeyLockState(),
                                           to runtime: Runtime<S>, at now: Double) {
        runtime.setKeyModifierState(lockState.runtimeState)
        runtime.dispatchModifiers(mods, at: now)
        _ = runtime.physicalInput(.modifiers(mods), at: now)
    }

    /// Background / detach / destroy while keys were held: synthesize focus-lost physical input.
    @MainActor
    @discardableResult
    public static func keysLost<S>(_ runtime: Runtime<S>, at now: Double) -> Bool {
        runtime.setKeyModifierState(KeyModifierState())
        return runtime.physicalInput(.focusLost, at: now)
    }
}

#if canImport(UIKit) && os(iOS)
/// Non-generic UIKit glue for `RuneIOSView` hardware-keyboard presses (`presses.rs`).
///
/// Owns the `IOSHardwareKeyboard` machine and main-queue repeat timers. The view forwards its four
/// `presses*` overrides to `route(_:phase:)` and passes the returned set to `super`; non-keyboard
/// presses without a navigation fallback and keys the runtime did not take are returned.
@MainActor
public final class IOSPressRouter {
    public enum Phase: Sendable { case began, changed, ended, cancelled }

    public private(set) var machine = IOSHardwareKeyboard()
    /// Runtime delivery for one machine effect; return whether the runtime consumed the key.
    public var deliver: (IOSHardwareKeyboard.Effect) -> Bool = { _ in false }
    /// Whether the view can currently draw (foreground + window + surface attached).
    public var canDraw: () -> Bool = { true }
    /// Called after effects were delivered so the host can wake its frame loop.
    public var invalidate: () -> Void = {}

    public init() {}

    /// Snapshot of a `UIKey` for the pure mapper.
    public static func raw(_ key: UIKey) -> IOSRawUIKey {
        IOSRawUIKey(hidUsage: Int(key.keyCode.rawValue), modifierFlags: Int(truncatingIfNeeded: key.modifierFlags.rawValue),
                    characters: key.characters, charactersIgnoringModifiers: key.charactersIgnoringModifiers)
    }

    /// Routes a press batch; returns the presses that should be forwarded to `super`.
    public func route(_ presses: Set<UIPress>, phase: Phase) -> Set<UIPress> {
        var unhandled = Set<UIPress>()
        var any = false
        for press in presses {
            guard let raw = press.key.map(Self.raw) ?? IOSKeys.rawUIKey(fromPressType: Int(press.type.rawValue)) else {
                unhandled.insert(press)
                continue
            }
            let event: IOSHardwareKeyboard.Event
            switch phase {
            case .began: event = .keyDown(raw)
            case .changed: event = .keyChanged(raw)
            case .ended, .cancelled: event = .keyUp(raw)
            }
            let effects = machine.step(event, canDraw: canDraw())
            if effects.isEmpty {
                unhandled.insert(press)
                continue
            }
            any = true
            if !run(effects) && phase == .began { unhandled.insert(press) }
        }
        if any { invalidate() }
        return unhandled
    }

    /// Background, window detach or teardown: cancels repeat and reports lost keys.
    public func cancel() {
        if run(machine.step(.cancel, canDraw: false, attached: false)) { invalidate() }
    }

    @discardableResult
    private func run(_ effects: [IOSHardwareKeyboard.Effect]) -> Bool {
        var took = false
        for effect in effects {
            if case .scheduleRepeat(let attempt, let secs) = effect {
                let delay = min(max(secs, 0), 60)
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                    MainActor.assumeIsolated { self?.fire(attempt) }
                }
            } else {
                took = deliver(effect) || took
            }
        }
        return took
    }

    private func fire(_ attempt: AttemptToken) {
        let effects = machine.step(.repeatTimer(attempt), canDraw: canDraw())
        if !effects.isEmpty {
            run(effects)
            invalidate()
        }
    }
}
#endif
