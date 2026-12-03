import Foundation

// Modifier double-press global shortcuts (e.g. double-tap Option / Right Control / Shift / Super)
// (`shortcuts/double_tap.rs`, b95c7652a).
//
// Modeled as an explicit `DoubleTapState` machine (`idle -> firstDown -> firstUp(atMs) ->
// secondDown -> idle`, plus `cancelledDown` when another key is pressed while the first tap is
// still held so releasing that chord never looks like a clean first tap).

/// Default maximum interval between releasing the first modifier tap and starting the second tap
/// (350 ms) (`rune::DEFAULT_DOUBLE_PRESS_INTERVAL`).
public let defaultDoublePressInterval: Duration = .milliseconds(350)

/// A modifier key that can be registered as a global double-press shortcut (`rune::ShortcutModifier`).
///
/// Side-agnostic cases (`ctrl`, `alt`, `shift`, `super`) match either physical side of that
/// modifier. Side-specific cases (`leftAlt`, `rightAlt`, …) match only that physical key.
/// `alt` is Option on macOS; `super` is Command on macOS and the Windows/Super key elsewhere.
public enum ShortcutModifier: Sendable, Hashable, CaseIterable, CustomStringConvertible {
    case ctrl
    case leftCtrl
    case rightCtrl
    case alt
    case leftAlt
    case rightAlt
    case shift
    case leftShift
    case rightShift
    case `super`
    case leftSuper
    case rightSuper

    /// Converts a side-agnostic `ChordMod`, resolving `.primary` for the current platform
    /// (`super` on macOS, `ctrl` elsewhere) (`ShortcutModifier::from_chord_mod`).
    public static func fromChordMod(_ modifier: ChordMod) -> ShortcutModifier? {
        fromChordMod(modifier, on: .current)
    }

    /// Like `fromChordMod(_:)`, resolving `.primary` for `platform` (`from_chord_mod_on`).
    /// Returns `nil` for modifiers global double-press does not track (e.g. Hyper).
    public static func fromChordMod(_ modifier: ChordMod, on platform: KeyPlatform) -> ShortcutModifier? {
        switch modifier {
        case .primary: return platform == .mac ? .super : .ctrl
        case .ctrl: return .ctrl
        case .alt: return .alt
        case .shift: return .shift
        case .super: return .super
        case .hyper: return nil
        }
    }

    /// Converts a per-side `ModifierKey` (`ShortcutModifier::from_modifier`). Returns `nil` for
    /// modifiers that global double-press backends do not track (`fn`, AltGraph, Hyper, Meta).
    public static func fromModifier(_ modifier: ModifierKey) -> ShortcutModifier? {
        switch modifier {
        case .shiftLeft: return .leftShift
        case .shiftRight: return .rightShift
        case .controlLeft: return .leftCtrl
        case .controlRight: return .rightCtrl
        case .altLeft: return .leftAlt
        case .altRight: return .rightAlt
        case .superLeft: return .leftSuper
        case .superRight: return .rightSuper
        default: return nil
        }
    }

    /// Which side of the keyboard this target specifies, or `nil` for side-agnostic cases.
    public var side: KeySide? {
        switch self {
        case .leftCtrl, .leftAlt, .leftShift, .leftSuper: return .left
        case .rightCtrl, .rightAlt, .rightShift, .rightSuper: return .right
        case .ctrl, .alt, .shift, .super: return nil
        }
    }

    /// Bitmask of the 8 physical modifier keys covered by `self`.
    internal var mask: UInt8 {
        switch self {
        case .leftCtrl: return 1 << 0
        case .rightCtrl: return 1 << 1
        case .ctrl: return (1 << 0) | (1 << 1)
        case .leftAlt: return 1 << 2
        case .rightAlt: return 1 << 3
        case .alt: return (1 << 2) | (1 << 3)
        case .leftShift: return 1 << 4
        case .rightShift: return 1 << 5
        case .shift: return (1 << 4) | (1 << 5)
        case .leftSuper: return 1 << 6
        case .rightSuper: return 1 << 7
        case .super: return (1 << 6) | (1 << 7)
        }
    }

    /// True if physical modifier key `pressed` satisfies `self`.
    public func matchesKey(_ pressed: ShortcutModifier) -> Bool {
        (mask & pressed.mask) != 0
    }

    /// True if registering both `self` and `other` would overlap on at least one physical key.
    public func conflicts(with other: ShortcutModifier) -> Bool {
        (mask & other.mask) != 0
    }

    public var description: String {
        switch self {
        case .ctrl: return "ctrl"
        case .leftCtrl: return "left_ctrl"
        case .rightCtrl: return "right_ctrl"
        case .alt: return "alt"
        case .leftAlt: return "left_alt"
        case .rightAlt: return "right_alt"
        case .shift: return "shift"
        case .leftShift: return "left_shift"
        case .rightShift: return "right_shift"
        case .super: return "super"
        case .leftSuper: return "left_super"
        case .rightSuper: return "right_super"
        }
    }

    /// Parses a modifier name, ignoring case, `_`, `-` and spaces (`impl FromStr for ShortcutModifier`).
    public static func parse(_ input: String) throws(ShortcutError) -> ShortcutModifier {
        let normalized = String(
            input.trimmingCharacters(in: .whitespacesAndNewlines)
                .filter { $0 != "_" && $0 != "-" && $0 != " " }
                .lowercased()
        )
        switch normalized {
        case "ctrl", "control": return .ctrl
        case "leftctrl", "lctrl", "leftcontrol", "controlleft": return .leftCtrl
        case "rightctrl", "rctrl", "rightcontrol", "controlright": return .rightCtrl
        case "alt", "option", "opt": return .alt
        case "leftalt", "lalt", "leftoption", "loption", "altleft": return .leftAlt
        case "rightalt", "ralt", "rightoption", "roption", "altright": return .rightAlt
        case "shift": return .shift
        case "leftshift", "lshift", "shiftleft": return .leftShift
        case "rightshift", "rshift", "shiftright": return .rightShift
        case "super", "cmd", "command", "meta", "win", "logo": return .super
        case "leftsuper", "lsuper", "leftcmd", "lcmd", "leftcommand", "leftwin", "superleft": return .leftSuper
        case "rightsuper", "rsuper", "rightcmd", "rcmd", "rightcommand", "rightwin", "superright": return .rightSuper
        default: throw .invalidAccelerator(input)
        }
    }

    /// Failable parse (`str::parse::<ShortcutModifier>().ok()`).
    public init?(_ input: String) {
        guard let parsed = try? Self.parse(input) else { return nil }
        self = parsed
    }
}

/// A modifier double-press global shortcut specification (`rune::DoublePress`).
///
/// Fires when `modifier` is pressed and released without any other key in between, then pressed
/// again within `maxInterval` (default `defaultDoublePressInterval`, 350 ms). When registered with
/// a phase-aware handler, the second press delivers `.pressed` and releasing the modifier delivers
/// `.released` (hold-to-talk after double-tap).
public struct DoublePress: Sendable, Hashable, CustomStringConvertible {
    public private(set) var modifier: ShortcutModifier
    public private(set) var maxInterval: Duration

    /// Creates a double-press specification with `defaultDoublePressInterval` (350 ms).
    public init(_ modifier: ShortcutModifier) {
        self.modifier = modifier
        self.maxInterval = defaultDoublePressInterval
    }

    /// Sets the maximum interval between the release of the first tap and the start of the second.
    public func within(_ maxInterval: Duration) -> DoublePress {
        var copy = self
        copy.maxInterval = maxInterval
        return copy
    }

    internal func validate() -> Result<Void, ShortcutError> {
        if maxInterval <= .zero {
            return .failure(.invalidAccelerator("double-press interval must be greater than zero"))
        }
        return .success(())
    }

    /// `maxInterval` in whole milliseconds, saturating (`DoublePress::max_interval_ms`).
    internal var maxIntervalMs: UInt64 {
        let (seconds, attoseconds) = maxInterval.components
        guard seconds >= 0 else { return 0 }
        let (whole, overflow) = UInt64(seconds).multipliedReportingOverflow(by: 1000)
        if overflow { return .max }
        let (sum, overflow2) = whole.addingReportingOverflow(UInt64(max(0, attoseconds) / 1_000_000_000_000_000))
        return overflow2 ? .max : sum
    }

    public var description: String { "double-\(modifier)" }
}

/// Anything accepted where `impl Into<DoublePress>` is (`From<ShortcutModifier> for DoublePress`).
public protocol DoublePressConvertible: Sendable {
    var doublePress: DoublePress { get }
}

extension DoublePress: DoublePressConvertible {
    public var doublePress: DoublePress { self }
}

extension ShortcutModifier: DoublePressConvertible {
    public var doublePress: DoublePress { DoublePress(self) }
}

// MARK: - State machine (`double_tap.rs::State/Event/Effect/step`)

/// Explicit state of one modifier double-press detector.
internal enum DoubleTapState: Sendable, Equatable {
    /// Waiting for the first press of the target modifier.
    case idle
    /// First press of `key` is currently held down with no intervening key yet.
    case firstDown(key: ShortcutModifier)
    /// First press of `key` was cleanly released at `atMs`; waiting for the second press.
    case firstUp(key: ShortcutModifier, atMs: UInt64)
    /// Second press of `key` fired `.pressed` and is currently held down.
    case secondDown(key: ShortcutModifier)
    /// Another key or modifier was pressed while `key` was held; wait for `key` to come up
    /// so releasing a chord (such as Alt+Tab) never transitions into `firstUp`.
    case cancelledDown(key: ShortcutModifier)
}

/// Input event fed to one modifier double-press state machine.
internal enum DoubleTapEvent: Sendable, Equatable {
    case modifierDown(key: ShortcutModifier, atMs: UInt64, otherModifiersHeld: Bool)
    case modifierUp(key: ShortcutModifier, atMs: UInt64)
    case otherKeyDown
    /// Unregistered, session closed, or hook torn down.
    case cancel
}

/// Side effect produced by `stepDoubleTap`.
internal enum DoubleTapEffect: Sendable, Equatable {
    case emit(ShortcutPhase)
}

/// Transitions one modifier double-press detector cleanly (`double_tap.rs::step`).
internal func stepDoubleTap(
    _ state: inout DoubleTapState,
    target: ShortcutModifier,
    maxIntervalMs: UInt64,
    _ event: DoubleTapEvent
) -> [DoubleTapEffect] {
    switch state {
    case .idle:
        if case let .modifierDown(key, _, false) = event, target.matchesKey(key) {
            state = .firstDown(key: key)
        }
        return []

    case .firstDown(let held):
        switch event {
        case .modifierDown(let key, _, _) where key == held:
            // Auto-repeat of the held modifier key.
            return []
        case .modifierDown, .otherKeyDown:
            state = .cancelledDown(key: held)
            return []
        case .modifierUp(let key, let atMs) where key == held:
            state = .firstUp(key: held, atMs: atMs)
            return []
        case .modifierUp:
            return []
        case .cancel:
            state = .idle
            return []
        }

    case .cancelledDown(let held):
        switch event {
        case .modifierUp(let key, _) where key == held:
            state = .idle
        case .cancel:
            state = .idle
        default:
            break
        }
        return []

    case .firstUp(_, let atMs):
        switch event {
        case let .modifierDown(key, now, false) where target.matchesKey(key):
            if now &- min(now, atMs) <= maxIntervalMs {
                state = .secondDown(key: key)
                return [.emit(.pressed)]
            }
            // Window expired: treat this press as a fresh first tap.
            state = .firstDown(key: key)
            return []
        case .modifierDown, .otherKeyDown, .cancel:
            state = .idle
            return []
        case .modifierUp:
            // Trailing release of a modifier that was already up or unrelated.
            return []
        }

    case .secondDown(let held):
        switch event {
        case .modifierUp(let key, _) where key == held:
            state = .idle
            return [.emit(.released)]
        case .cancel:
            state = .idle
            return [.emit(.released)]
        default:
            // Auto-repeat or unrelated key while holding the second press.
            return []
        }
    }
}

/// Widens wrapping 32-bit OS millisecond timestamps (Win32 `KBDLLHOOKSTRUCT.time`, X11 `Time`)
/// into monotonic `UInt64` milliseconds without drifting or underflowing at 49.7-day wraparound
/// (`double_tap.rs::MonotonicMs`).
internal struct ShortcutMonotonicMs: Sendable {
    private var state: (last: UInt32, total: UInt64)?

    init() {}

    mutating func advance(_ rawMs: UInt32) -> UInt64 {
        guard let (lastRaw, total) = state else {
            state = (rawMs, 0)
            return 0
        }
        let delta = rawMs &- lastRaw
        // Guard against tiny out-of-order timestamps (treat a huge backward jump > 2^31 as 0).
        guard delta < 0x8000_0000 else { return total }
        let (next, overflow) = total.addingReportingOverflow(UInt64(delta))
        let value = overflow ? UInt64.max : next
        state = (rawMs, value)
        return value
    }
}

/// Manages all active modifier double-press detectors on a native backend (`double_tap.rs::DoubleTapBank`).
/// A value type; `ShortcutDoubleTapDispatcher` wraps it with a lock and a sink for backends.
internal struct DoubleTapBank: Sendable {
    private struct Entry: Sendable {
        var id: UInt32
        var trigger: DoublePress
        var state: DoubleTapState
    }

    private var entries: [Entry] = []
    private var heldMods: UInt8 = 0
    private var clock = ShortcutMonotonicMs()

    init() {}

    var isEmpty: Bool { entries.isEmpty }

    func contains(_ id: UInt32) -> Bool { entries.contains { $0.id == id } }

    mutating func register(_ id: UInt32, _ trigger: DoublePress) -> Result<Void, ShortcutError> {
        if case .failure(let error) = trigger.validate() { return .failure(error) }
        if entries.contains(where: { $0.trigger.modifier.conflicts(with: trigger.modifier) }) {
            return .failure(.alreadyInUse(owner: nil))
        }
        entries.append(Entry(id: id, trigger: trigger, state: .idle))
        return .success(())
    }

    /// Removes `id`. Returns `.success(true)` if the registration was in `secondDown` and needs a
    /// synthetic `.released`.
    mutating func unregister(_ id: UInt32) -> Result<Bool, ShortcutError> {
        guard let pos = entries.firstIndex(where: { $0.id == id }) else {
            return .failure(.unknownId("\(id)"))
        }
        var entry = entries.remove(at: pos)
        let emitted = stepDoubleTap(&entry.state, target: entry.trigger.modifier, maxIntervalMs: entry.trigger.maxIntervalMs, .cancel)
        if entries.isEmpty { heldMods = 0 }
        return .success(emitted.contains(.emit(.released)))
    }

    /// Converts a wrapping 32-bit millisecond timestamp into monotonic `UInt64` ms.
    mutating func widenMs(_ rawMs: UInt32) -> UInt64 { clock.advance(rawMs) }

    /// Feeds a physical modifier key down/up using internal held-modifier tracking (Windows, X11).
    mutating func onModifierKey(
        _ key: ShortcutModifier,
        down: Bool,
        atMs: UInt64,
        emit: (UInt32, ShortcutPhase) -> Void
    ) {
        let bit = key.mask
        let otherModifiersHeld = (heldMods & ~bit) != 0
        if down { heldMods |= bit } else { heldMods &= ~bit }
        onModifierFlags(key, down: down, otherModifiersHeld: otherModifiersHeld, atMs: atMs, emit: emit)
    }

    /// Feeds a physical modifier key down/up when the platform supplies authoritative
    /// `otherModifiersHeld` directly (macOS `NSEventTypeFlagsChanged`).
    mutating func onModifierFlags(
        _ key: ShortcutModifier,
        down: Bool,
        otherModifiersHeld: Bool,
        atMs: UInt64,
        emit: (UInt32, ShortcutPhase) -> Void
    ) {
        let event: DoubleTapEvent = down
            ? .modifierDown(key: key, atMs: atMs, otherModifiersHeld: otherModifiersHeld)
            : .modifierUp(key: key, atMs: atMs)
        dispatch(event, emit: emit)
    }

    /// Feeds any non-modifier key-down so pending double-presses cancel cleanly.
    mutating func onOtherKeyDown(emit: (UInt32, ShortcutPhase) -> Void) {
        dispatch(.otherKeyDown, emit: emit)
    }

    private mutating func dispatch(_ event: DoubleTapEvent, emit: (UInt32, ShortcutPhase) -> Void) {
        for index in entries.indices {
            let target = entries[index].trigger.modifier
            let window = entries[index].trigger.maxIntervalMs
            for case .emit(let phase) in stepDoubleTap(&entries[index].state, target: target, maxIntervalMs: window, event) {
                emit(entries[index].id, phase)
            }
        }
    }
}

// MARK: - Platform translation helpers (pure; used by S3's native backends)

/// Pure key/event decoders that native backends feed into `DoubleTapBank`
/// (`double_tap.rs::{carbon_event_phase, macos_flags_changed, win32_vk_to_modifier, x11_modifier_keycodes}`).
internal enum GlobalShortcutKeyDecoding {
    /// Maps Carbon `GetEventKind` values (`kEventHotKeyPressed = 5`, `kEventHotKeyReleased = 6`)
    /// to a `ShortcutPhase`.
    static func carbonEventPhase(_ kind: UInt32) -> ShortcutPhase? {
        switch kind {
        case 5: return .pressed
        case 6: return .released
        default: return nil
        }
    }

    /// Decodes a macOS `NSEventTypeFlagsChanged` `(keyCode, modifierFlags)` pair into
    /// `(modifier, isDown, otherModifiersHeld)`.
    ///
    /// Uses AppKit's device-dependent side flags (`NX_DEVICEL*KEYMASK` / `NX_DEVICER*KEYMASK`) when
    /// present so holding both sides of a modifier reports each side accurately, falling back to
    /// the generic modifier flag bits for synthetic events without device bits.
    static func macosFlagsChanged(keyCode: UInt16, flags: UInt64) -> (modifier: ShortcutModifier, isDown: Bool, otherModifiersHeld: Bool)? {
        let shift: UInt64 = 1 << 17
        let control: UInt64 = 1 << 18
        let option: UInt64 = 1 << 19
        let command: UInt64 = 1 << 20
        let allMods = shift | control | option | command

        let devLCtrl: UInt64 = 0x0001
        let devLShift: UInt64 = 0x0002
        let devRShift: UInt64 = 0x0004
        let devLCmd: UInt64 = 0x0008
        let devRCmd: UInt64 = 0x0010
        let devLOpt: UInt64 = 0x0020
        let devROpt: UInt64 = 0x0040
        let devRCtrl: UInt64 = 0x2000

        let modifier: ShortcutModifier
        let generic: UInt64
        let thisDev: UInt64
        let otherDev: UInt64
        switch keyCode {
        case 56: (modifier, generic, thisDev, otherDev) = (.leftShift, shift, devLShift, devRShift)
        case 60: (modifier, generic, thisDev, otherDev) = (.rightShift, shift, devRShift, devLShift)
        case 59: (modifier, generic, thisDev, otherDev) = (.leftCtrl, control, devLCtrl, devRCtrl)
        case 62: (modifier, generic, thisDev, otherDev) = (.rightCtrl, control, devRCtrl, devLCtrl)
        case 58: (modifier, generic, thisDev, otherDev) = (.leftAlt, option, devLOpt, devROpt)
        case 61: (modifier, generic, thisDev, otherDev) = (.rightAlt, option, devROpt, devLOpt)
        case 55: (modifier, generic, thisDev, otherDev) = (.leftSuper, command, devLCmd, devRCmd)
        case 54: (modifier, generic, thisDev, otherDev) = (.rightSuper, command, devRCmd, devLCmd)
        default: return nil
        }

        let pairDev = thisDev | otherDev
        let isDown = (flags & pairDev) != 0 ? (flags & thisDev) != 0 : (flags & generic) != 0
        let otherModsHeld = ((flags & allMods) & ~generic) != 0 || (flags & otherDev) != 0
        return (modifier, isDown, otherModsHeld)
    }

    /// Maps a Win32 `KBDLLHOOKSTRUCT.vkCode` to a physical left/right `ShortcutModifier`.
    static func win32VkToModifier(_ vk: UInt32) -> ShortcutModifier? {
        switch vk {
        case 0xA0: return .leftShift   // VK_LSHIFT
        case 0xA1: return .rightShift  // VK_RSHIFT
        case 0xA2: return .leftCtrl    // VK_LCONTROL
        case 0xA3: return .rightCtrl   // VK_RCONTROL
        case 0xA4: return .leftAlt     // VK_LMENU
        case 0xA5: return .rightAlt    // VK_RMENU
        case 0x5B: return .leftSuper   // VK_LWIN
        case 0x5C: return .rightSuper  // VK_RWIN
        default: return nil
        }
    }

    /// Maps one X11 keysym (`XK_Shift_L` … `XK_Super_R`) to its physical `ShortcutModifier`.
    static func x11KeysymToModifier(_ sym: UInt32) -> ShortcutModifier? {
        switch sym {
        case 0xffe1: return .leftShift
        case 0xffe2: return .rightShift
        case 0xffe3: return .leftCtrl
        case 0xffe4: return .rightCtrl
        case 0xffe9: return .leftAlt
        case 0xffea: return .rightAlt
        case 0xffeb: return .leftSuper
        case 0xffec: return .rightSuper
        default: return nil
        }
    }

    /// Maps X11 `GetKeyboardMapping` keysyms to `(keycode, ShortcutModifier)` pairs for the 8
    /// physical modifier keys (`XK_Shift_L/R`, `XK_Control_L/R`, `XK_Alt_L/R`, `XK_Super_L/R`).
    static func x11ModifierKeycodes(minKeycode: UInt8, keysymsPerKeycode: UInt8, keysyms: [UInt32]) -> [(keycode: UInt8, modifier: ShortcutModifier)] {
        let per = Int(keysymsPerKeycode)
        guard per > 0 else { return [] }
        var out: [(keycode: UInt8, modifier: ShortcutModifier)] = []
        var index = 0
        var start = 0
        while start < keysyms.count {
            let code = Int(minKeycode) + index
            guard code <= Int(UInt8.max) else { break }
            let syms = keysyms[start..<min(start + per, keysyms.count)]
            let modifier = syms.lazy.compactMap(x11KeysymToModifier).first
            if let modifier { out.append((UInt8(code), modifier)) }
            index += 1
            start += per
        }
        return out
    }
}

// MARK: - Backend-facing dispatcher (S3 hook surface)

/// Thread-safe double-press detector a native backend owns: it holds a lock-guarded
/// `DoubleTapBank` plus the engine's `ShortcutSink`, decodes raw platform key events, and
/// forwards emitted phases to the sink outside the lock. Mirrors the `DoubleTapState` wrapper in
/// upstream `macos.rs` / `windows.rs` / `x11.rs` so S3's backends only plumb events.
internal final class ShortcutDoubleTapDispatcher: @unchecked Sendable {
    private let lock = NSLock()
    private var bank = DoubleTapBank()
    private let sink: ShortcutSink

    init(sink: @escaping ShortcutSink) {
        self.sink = sink
    }

    var isEmpty: Bool {
        lock.lock()
        defer { lock.unlock() }
        return bank.isEmpty
    }

    func contains(_ id: UInt32) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return bank.contains(id)
    }

    func register(_ id: UInt32, _ trigger: DoublePress) -> Result<Void, ShortcutError> {
        lock.lock()
        defer { lock.unlock() }
        return bank.register(id, trigger)
    }

    /// Removes `id`. Like upstream backends, a registration held in its second press is dropped
    /// silently: the hub's hold tracker synthesizes the clean `.released` on unregister.
    func unregister(_ id: UInt32) -> Result<Void, ShortcutError> {
        lock.lock()
        let result = bank.unregister(id)
        lock.unlock()
        switch result {
        case .success: return .success(())
        case .failure(let error): return .failure(error)
        }
    }

    /// macOS: feed an `NSEvent` of type `flagsChanged` (12) with its `keyCode`, raw
    /// `modifierFlags`, and `timestamp` seconds.
    func handleMacOSFlagsChanged(keyCode: UInt16, flags: UInt64, timestampSeconds: Double) {
        guard let (modifier, isDown, otherHeld) = GlobalShortcutKeyDecoding.macosFlagsChanged(keyCode: keyCode, flags: flags) else { return }
        let atMs: UInt64 = (timestampSeconds.isFinite && timestampSeconds >= 0) ? UInt64(min(timestampSeconds * 1000, Double(UInt64.max / 2))) : 0
        run { bank, emit in bank.onModifierFlags(modifier, down: isDown, otherModifiersHeld: otherHeld, atMs: atMs, emit: emit) }
    }

    /// Windows: feed a `WH_KEYBOARD_LL` event (`vkCode`, key-down vs key-up, `time`).
    func handleWin32Key(vk: UInt32, down: Bool, rawTimeMs: UInt32) {
        if let modifier = GlobalShortcutKeyDecoding.win32VkToModifier(vk) {
            run { bank, emit in
                let atMs = bank.widenMs(rawTimeMs)
                bank.onModifierKey(modifier, down: down, atMs: atMs, emit: emit)
            }
        } else if down {
            handleOtherKeyDown()
        }
    }

    /// X11: feed an XInput2/XRecord raw key event whose keycode was resolved through
    /// `GlobalShortcutKeyDecoding.x11ModifierKeycodes` (pass `nil` for non-modifier keys).
    func handleX11Key(modifier: ShortcutModifier?, down: Bool, rawTimeMs: UInt32) {
        if let modifier {
            run { bank, emit in
                let atMs = bank.widenMs(rawTimeMs)
                bank.onModifierKey(modifier, down: down, atMs: atMs, emit: emit)
            }
        } else if down {
            handleOtherKeyDown()
        }
    }

    /// Any platform: a non-modifier key went down, cancelling pending double-presses.
    func handleOtherKeyDown() {
        run { bank, emit in bank.onOtherKeyDown(emit: emit) }
    }

    /// Generic feed for backends that decode modifiers themselves.
    func handleModifier(_ modifier: ShortcutModifier, down: Bool, otherModifiersHeld: Bool, atMs: UInt64) {
        run { bank, emit in bank.onModifierFlags(modifier, down: down, otherModifiersHeld: otherModifiersHeld, atMs: atMs, emit: emit) }
    }

    private func run(_ body: (inout DoubleTapBank, (UInt32, ShortcutPhase) -> Void) -> Void) {
        var emitted: [(UInt32, ShortcutPhase)] = []
        lock.lock()
        if !bank.isEmpty {
            body(&bank) { id, phase in emitted.append((id, phase)) }
        }
        lock.unlock()
        for (id, phase) in emitted {
            sink(id, phase, nil)
        }
    }
}
