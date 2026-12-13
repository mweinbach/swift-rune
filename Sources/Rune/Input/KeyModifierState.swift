import Foundation

/// Extended lock and modifier state kept apart from `Mods` (`rune_edit::KeyModifierState`,
/// upstream `39ebfbf6f` + `bcd0aec10`): Caps Lock, Num Lock, Scroll Lock, AltGr
/// (`ISO_Level3_Shift` / W3C `"AltGraph"`), Hyper (Linux XKB `Hyper` / DOM `"Hyper"`) and Linux
/// XKB `Meta` when it is mapped apart from `Alt` and `Super`. Lock flags never affect chord
/// matching, and `Mods` stays a literal-constructible five-field struct. All flags default to `false`.
public struct KeyModifierState: Sendable, Hashable, CustomDebugStringConvertible {
    private var bits: UInt16

    private static let capsLockBit: UInt16 = 1 << 0
    private static let numLockBit: UInt16 = 1 << 1
    private static let scrollLockBit: UInt16 = 1 << 2
    private static let altGraphBit: UInt16 = 1 << 3
    private static let hyperBit: UInt16 = 1 << 4
    private static let xkbMetaBit: UInt16 = 1 << 5

    public init() { bits = 0 }

    @inline(__always)
    private func setting(_ mask: UInt16, _ active: Bool) -> KeyModifierState {
        var copy = self
        copy.bits = active ? (bits | mask) : (bits & ~mask)
        return copy
    }

    /// Whether Caps Lock is currently active (toggled on).
    public var capsLock: Bool { bits & Self.capsLockBit != 0 }
    /// Whether Num Lock is currently active (toggled on).
    public var numLock: Bool { bits & Self.numLockBit != 0 }
    /// Whether Scroll Lock is currently active (toggled on).
    public var scrollLock: Bool { bits & Self.scrollLockBit != 0 }
    /// Whether AltGr (`ISO_Level3_Shift` / W3C `"AltGraph"`) is currently active.
    public var altGraph: Bool { bits & Self.altGraphBit != 0 }
    /// Whether the Hyper modifier is currently active (e.g. Linux XKB virtual `Hyper` on `Mod3`
    /// or `Mod4`, distinct from `Super` / `Mods.logo`, or browser DOM `"Hyper"`).
    public var hyper: Bool { bits & Self.hyperBit != 0 }
    /// Whether Linux XKB's virtual `Meta` modifier is active on a bit distinct from `Alt` and
    /// `Super` (e.g. `altwin:meta_win`). Always `false` when XKB aliases `Meta` onto `Alt`'s
    /// `Mod1` bit, and on non-XKB hosts.
    public var xkbMeta: Bool { bits & Self.xkbMetaBit != 0 }

    /// A copy with `capsLock` set to `active`.
    public func withCapsLock(_ active: Bool) -> KeyModifierState { setting(Self.capsLockBit, active) }
    /// A copy with `numLock` set to `active`.
    public func withNumLock(_ active: Bool) -> KeyModifierState { setting(Self.numLockBit, active) }
    /// A copy with `scrollLock` set to `active`.
    public func withScrollLock(_ active: Bool) -> KeyModifierState { setting(Self.scrollLockBit, active) }
    /// A copy with `altGraph` set to `active`.
    public func withAltGraph(_ active: Bool) -> KeyModifierState { setting(Self.altGraphBit, active) }
    /// A copy with `hyper` set to `active`.
    public func withHyper(_ active: Bool) -> KeyModifierState { setting(Self.hyperBit, active) }
    /// A copy with `xkbMeta` set to `active`.
    public func withXkbMeta(_ active: Bool) -> KeyModifierState { setting(Self.xkbMetaBit, active) }

    /// Whether no extended modifier or lock flag is set.
    public var isEmpty: Bool { bits == 0 }

    /// Focus loss drops the held (non-lock) flags: AltGr, Hyper and XKB Meta (`physical.rs`).
    internal func clearingHeld() -> KeyModifierState {
        withAltGraph(false).withHyper(false).withXkbMeta(false)
    }

    public var debugDescription: String {
        "KeyModifierState { caps_lock: \(capsLock), num_lock: \(numLock), scroll_lock: \(scrollLock), alt_graph: \(altGraph), hyper: \(hyper), xkb_meta: \(xkbMeta) }"
    }
}

extension Tx {
    /// Extended lock and modifier state as this handler runs (`Tx::key_modifier_state`): Caps
    /// Lock, Num Lock, Scroll Lock, AltGr, Hyper, and Linux XKB `Meta` when mapped apart from
    /// `Alt` and `Super`. Kept separate from `Tx.mods` and `KeyEvent.mods` so active lock keys
    /// never affect chord matching.
    public func keyModifierState() -> KeyModifierState { keyModifierStateValue }

    /// Whether the `Key.modifier(_, pressed: false)` release a key handler is seeing was inferred
    /// by Rune from a modifier-state change (`PhysicalInput.modifiers`) or focus loss
    /// (`PhysicalInput.focusLost`) rather than from a physical key-up (`Tx::key_inferred`,
    /// upstream `e410b2f23`). True for those synthesized releases (for example when Alt+Tab
    /// leaves the window without a key-up); false for physical presses and releases, direct
    /// `Runtime.keyDown` events, non-modifier keys, and outside key handlers.
    ///
    /// Hold handlers still see the release so held state never sticks on focus loss; tap
    /// handlers (such as a lone Alt tap opening a menu) can ignore releases where this is true.
    public func keyInferred() -> Bool { keyInferredValue }
}

extension Runtime {
    /// `physicalInput` for hosts that know the layout-level modifier a physical key produces
    /// (`DriverBridge::physical_with_modifier`, `39ebfbf6f`/`bcd0aec10`): AltGr
    /// (`NamedKey::AltGraph` / `ISO_Level3_Shift`) on `AltRight`, Hyper (`Hyper_L`/`Hyper_R`) or a
    /// dedicated XKB Meta (`Meta_L`/`Meta_R`, not shifted Alt), so `App.modifierKeys()` reports
    /// `ModifierKey.altGraph` / `.hyperLeft` / `.metaLeft` instead of the physical key's modifier.
    @discardableResult
    public func physicalInput(
        _ event: PhysicalInput,
        fallbackKey: KeyEvent? = nil,
        baseChar: Character? = nil,
        logicalModifier: ModifierKey?,
        at now: Double
    ) -> Bool {
        dispatchPendingPaintHover(at: now, allowSettleBeforeInput: event != .focusLost || InputTime.arrival() != nil)
        let prevCode = currentPhysicalKey
        let prevBase = currentKeyBase
        let prevRepeat = currentKeyRepeat
        defer {
            currentPhysicalKey = prevCode
            currentKeyBase = prevBase
            currentKeyRepeat = prevRepeat
        }
        if case .key(let code, _, _, let isRepeat, _, _) = event {
            currentPhysicalKey = code
            currentKeyBase = baseChar
            currentKeyRepeat = isRepeat
        }
        return physicalWithFallback(event, fallbackKey: fallbackKey, logicalModifier: logicalModifier, at: now)
    }

    /// Sets the extended modifier and lock state reported by `Tx.keyModifierState()`
    /// (`Runtime::set_key_modifier_state`). Hosts call it whenever the platform's modifier
    /// flags change (winit `ModifiersChanged`, AppKit `flagsChanged`, DOM `getModifierState`).
    public func setKeyModifierState(_ state: KeyModifierState) {
        inputMachines.keyModifierState = state
    }

    // A blur may arrive before the first mount, or after a queued physical
    // key release. Clear transient state even when no handler ran.
    internal func clearHeldHostModifiers() {
        inputMachines.keyModifierState = inputMachines.keyModifierState.clearingHeld()
        inputMachines.currentMods = .none
        inputMachines.controlClick = .ordinary
    }

    /// The extended modifier and lock state hosts last reported (`Runtime::key_modifier_state`).
    public func keyModifierState() -> KeyModifierState {
        inputMachines.keyModifierState
    }

    /// Hyper / distinct XKB Meta chords never insert text into a focused field and reach app key
    /// handlers instead (`keys.rs` `input_handles`, upstream `bcd0aec10`).
    internal func hyperOrMetaTextChord(_ ev: KeyEvent) -> Bool {
        guard case .text = ev.key else { return false }
        let ext = inputMachines.keyModifierState
        return ext.hyper || ext.xkbMeta
    }
}
