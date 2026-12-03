// Layer-shell side of upstream `39ebfbf6f` (CapsLock/NumLock/ModeChange/GroupNext keys,
// `Modifier::AltGraph`, `Tx::key_modifier_state`) and `bcd0aec10` (distinguish XKB Super, Hyper
// and Meta): the pure keysym/modifier decisions from `platform/layer_shell.rs`
// (`named_keysym`, `modifier_keysym`, `key_mods`, `key_modifier_state`), tested headless.
//
// The core `Key` / `Modifier` / `KeyModifierState` / `ResolvedModMasks` types belong to the
// input layer (`input/xkb_mods.rs`, `edit/keys.rs`), so these helpers speak in small local
// vocabularies and plain booleans/bitmasks that any XKB- or GDK-backed host can feed.

/// Pure XKB keysym and modifier-state decisions for Wayland layer-shell keyboards.
public enum WaylandKeymapKeys {
    /// Lock and group keys `named_keysym` names (`Key::{CapsLock, NumLock, ScrollLock,
    /// ModeChange, GroupNext}`, `39ebfbf6f`).
    public enum LockKey: Sendable, Equatable, CaseIterable {
        case capsLock, numLock, scrollLock, modeChange, groupNext
    }

    /// The lock/group key an XKB keysym is (`named_keysym` arms `0xffe5`, `0xff7f`, `0xff14`,
    /// `0xff7e`, `0xfe08`).
    public static func lockKeysym(_ symbol: UInt32) -> LockKey? {
        switch symbol {
        case 0xffe5: return .capsLock     // Caps_Lock
        case 0xff7f: return .numLock      // Num_Lock
        case 0xff14: return .scrollLock   // Scroll_Lock
        case 0xff7e: return .modeChange   // Mode_switch
        case 0xfe08: return .groupNext    // ISO_Next_Group
        default: return nil
        }
    }

    /// Layout-level logical modifier overrides (`Modifier::{AltGraph, HyperLeft, HyperRight,
    /// MetaLeft, MetaRight}`).
    public enum LogicalModifier: Sendable, Equatable, CaseIterable {
        case altGraph, hyperLeft, hyperRight, metaLeft, metaRight
    }

    /// `modifier_keysym(symbol, base_symbol)`: `ISO_Level3_*` → `AltGraph`, `Hyper_L/R` →
    /// `HyperLeft/Right`, `Meta_L/R` → `MetaLeft/Right` unless the key's level-0 keysym is
    /// `Alt_L/R` (a shifted Alt producing Meta stays Alt). `baseSymbol` is the first keysym of
    /// shift level 0 in the key's current layout.
    public static func modifierKeysym(_ symbol: UInt32, baseSymbol: UInt32?) -> LogicalModifier? {
        let shiftedAlt = baseSymbol == 0xffe9 || baseSymbol == 0xffea
        switch symbol {
        case 0xfe03, 0xfe04, 0xfe05: return .altGraph  // ISO_Level3_Shift/Latch/Lock
        case 0xffed: return .hyperLeft
        case 0xffee: return .hyperRight
        case 0xffe7: return shiftedAlt ? nil : .metaLeft
        case 0xffe8: return shiftedAlt ? nil : .metaRight
        default: return nil
        }
    }

    /// Disjoint real-modifier bitmasks for `xkb_state_serialize_mods(EFFECTIVE)`; mirrors
    /// `input/xkb_mods.rs::ResolvedModMasks` field-for-field so a host can pass the input
    /// layer's resolution straight through.
    public struct ModMasks: Sendable, Equatable {
        public var alt: UInt32
        public var superMod: UInt32
        public var hyper: UInt32
        public var meta: UInt32

        public init(alt: UInt32, superMod: UInt32, hyper: UInt32, meta: UInt32) {
            self.alt = alt
            self.superMod = superMod
            self.hyper = hyper
            self.meta = meta
        }

        /// `ResolvedModMasks::fallback()`: before a keymap arrives (or when it fails to compile),
        /// `Alt = Mod1`, `Super = Mod4`.
        public static let fallback = ModMasks(alt: 1 << 3, superMod: 1 << 6, hyper: 0, meta: 0)

        private static func active(_ mask: UInt32, _ effective: UInt32) -> Bool {
            mask != 0 && effective & mask == mask
        }

        public func altActive(_ effective: UInt32) -> Bool { Self.active(alt, effective) }
        public func superActive(_ effective: UInt32) -> Bool { Self.active(superMod, effective) }
        public func hyperActive(_ effective: UInt32) -> Bool { Self.active(hyper, effective) }
        public func metaActive(_ effective: UInt32) -> Bool { Self.active(meta, effective) }
    }

    /// `key_mods(state, masks)`: Shift and Control come from their named modifiers; Alt and Super
    /// come from the keymap's resolved masks so Hyper/Meta layouts never set `Mods.alt`/`.logo`.
    /// Returns the four inputs of `key_table::mods_from_keys(shift, ctrl, alt, logo)`.
    public static func keyModFlags(
        shift: Bool,
        ctrl: Bool,
        effective: UInt32,
        masks: ModMasks
    ) -> (shift: Bool, ctrl: Bool, alt: Bool, logo: Bool) {
        (shift, ctrl, masks.altActive(effective), masks.superActive(effective))
    }

    /// Lock, AltGraph and XKB-only modifier state (`KeyModifierState`).
    public struct ModifierState: Sendable, Equatable {
        public var capsLock = false
        public var numLock = false
        public var scrollLock = false
        public var altGraph = false
        public var hyper = false
        public var xkbMeta = false

        public init(
            capsLock: Bool = false,
            numLock: Bool = false,
            scrollLock: Bool = false,
            altGraph: Bool = false,
            hyper: Bool = false,
            xkbMeta: Bool = false
        ) {
            self.capsLock = capsLock
            self.numLock = numLock
            self.scrollLock = scrollLock
            self.altGraph = altGraph
            self.hyper = hyper
            self.xkbMeta = xkbMeta
        }
    }

    /// What `key_modifier_state` reads from an `xkb_state` (all `STATE_MODS_EFFECTIVE`).
    public struct XkbModifierProbe: Sendable, Equatable {
        public var capsActive: Bool
        public var numActive: Bool
        /// `"ScrollLock"` modifier active.
        public var scrollLockActive: Bool
        /// `LED_NAME_SCROLL` lit.
        public var scrollLedActive: Bool
        /// The keymap declares a `"LevelThree"` modifier.
        public var levelThreeDeclared: Bool
        public var levelThreeActive: Bool
        /// `MOD_NAME_ISO_LEVEL3_SHIFT` (Mod5) active.
        public var isoLevel3Active: Bool
        /// `xkb_state_serialize_mods(EFFECTIVE)`.
        public var effective: UInt32

        public init(
            capsActive: Bool = false,
            numActive: Bool = false,
            scrollLockActive: Bool = false,
            scrollLedActive: Bool = false,
            levelThreeDeclared: Bool = false,
            levelThreeActive: Bool = false,
            isoLevel3Active: Bool = false,
            effective: UInt32 = 0
        ) {
            self.capsActive = capsActive
            self.numActive = numActive
            self.scrollLockActive = scrollLockActive
            self.scrollLedActive = scrollLedActive
            self.levelThreeDeclared = levelThreeDeclared
            self.levelThreeActive = levelThreeActive
            self.isoLevel3Active = isoLevel3Active
            self.effective = effective
        }
    }

    /// `key_modifier_state(state, masks)`: lock state, AltGraph (`LevelThree` when the keymap
    /// declares it, else `ISO_Level3_Shift`), and Hyper / XKB Meta from the resolved masks.
    public static func keyModifierState(_ probe: XkbModifierProbe, masks: ModMasks) -> ModifierState {
        ModifierState(
            capsLock: probe.capsActive,
            numLock: probe.numActive,
            scrollLock: probe.scrollLockActive || probe.scrollLedActive,
            altGraph: probe.levelThreeDeclared ? probe.levelThreeActive : probe.isoLevel3Active,
            hyper: masks.hyperActive(probe.effective),
            xkbMeta: masks.metaActive(probe.effective)
        )
    }
}
