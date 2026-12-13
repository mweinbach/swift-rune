import Foundation

// Host side of upstream `39ebfbf6f` (lock keys, `Modifier::AltGraph`, `Tx::key_modifier_state`)
// and `bcd0aec10` (XKB Hyper / Meta): pure mappings from each native host's modifier flags to
// `KeyModifierState`, so every host calls `Runtime.setKeyModifierState(_:)` with the same
// decisions upstream's winit patch makes (`vendor/winit.patch`, `host_events::map_key_modifier_state`),
// and the decisions stay tested headless on every platform.

/// Pure native-modifier → `KeyModifierState` mappings for the desktop hosts.
public enum HostKeyModifierState {
    // MARK: AppKit

    /// `NSEvent.ModifierFlags.capsLock` raw value (`NSEventModifierFlagCapsLock`, `1 << 16`).
    public static let appKitCapsLockFlag: UInt = 1 << 16

    /// AppKit `modifierFlags` (`NSEvent.modifierFlags.rawValue`) → `KeyModifierState`.
    ///
    /// Upstream's macOS winit (`platform_impl/macos/event.rs::event_mods`) only reports Caps Lock:
    /// Macs have no Num Lock / Scroll Lock state, Option is never AltGraph, and there is no Hyper or
    /// XKB Meta.
    public static func appKit(modifierFlags raw: UInt) -> KeyModifierState {
        KeyModifierState().withCapsLock(raw & appKitCapsLockFlag != 0)
    }

    // MARK: Win32

    /// Bits of `CRuneWin32`'s `modifiers()` (`WindowKeyboard.h`): Shift 1, Ctrl 2, Alt 4, Win 8,
    /// Right Alt held 16, and the `GetKeyState` toggle bits Caps Lock 32, Num Lock 64,
    /// Scroll Lock 128.
    public enum Win32Bits {
        public static let control: UInt32 = 2
        public static let rightAlt: UInt32 = 16
        public static let capsLockToggled: UInt32 = 32
        public static let numLockToggled: UInt32 = 64
        public static let scrollLockToggled: UInt32 = 128
    }

    /// Win32 `modifiers()` bits → `KeyModifierState` (`keyboard_layout.rs::get_mods`): Caps Lock,
    /// Num Lock and Scroll Lock come from the `GetKeyState` toggle bit; AltGraph is Right Alt with
    /// the synthetic Control Windows adds for AltGr layouts (the host's `altGr` rule).
    public static func win32(_ bits: UInt32) -> KeyModifierState {
        let altGr = bits & Win32Bits.rightAlt != 0 && bits & Win32Bits.control != 0
        return KeyModifierState()
            .withCapsLock(bits & Win32Bits.capsLockToggled != 0)
            .withNumLock(bits & Win32Bits.numLockToggled != 0)
            .withScrollLock(bits & Win32Bits.scrollLockToggled != 0)
            .withAltGraph(altGr)
    }

    // MARK: Linux (SDL2 desktop host, GTK overlay host)

    /// Bits of `CRuneLinux`'s `RuneLinuxEvent.modifiers` (`CRuneLinux.h`): Shift 1, Control 2,
    /// Alt 4, Super 8, AltGr 16 (`KMOD_MODE`, or Right Alt resolved as `ISO_Level3_Shift`), and
    /// the lock bits Caps Lock 32 (`KMOD_CAPS` / `GDK_LOCK_MASK`), Num Lock 64 (`KMOD_NUM`),
    /// Scroll Lock 128 (`KMOD_SCROLL`, SDL ≥ 2.0.18).
    public enum LinuxBits {
        public static let altGr: UInt32 = 16
        public static let capsLock: UInt32 = 32
        public static let numLock: UInt32 = 64
        public static let scrollLock: UInt32 = 128
        public static let hyper: UInt32 = 256
        public static let xkbMeta: UInt32 = 512
    }

    /// `RuneLinuxEvent.modifiers` → `KeyModifierState` (`xkb/state.rs` lock / LevelThree flags).
    /// Native XKB events carry the virtual modifier bits when the layout provides them.
    public static func linux(_ bits: UInt32) -> KeyModifierState {
        KeyModifierState()
            .withCapsLock(bits & LinuxBits.capsLock != 0)
            .withNumLock(bits & LinuxBits.numLock != 0)
            .withScrollLock(bits & LinuxBits.scrollLock != 0)
            .withAltGraph(bits & LinuxBits.altGr != 0)
            .withHyper(bits & LinuxBits.hyper != 0)
            .withXkbMeta(bits & LinuxBits.xkbMeta != 0)
    }

    // MARK: XKB (Wayland / layer-shell keymaps)

    /// A layer-shell `key_modifier_state` result → the runtime's `KeyModifierState`.
    public static func xkb(_ state: WaylandKeymapKeys.ModifierState) -> KeyModifierState {
        KeyModifierState()
            .withCapsLock(state.capsLock)
            .withNumLock(state.numLock)
            .withScrollLock(state.scrollLock)
            .withAltGraph(state.altGraph)
            .withHyper(state.hyper)
            .withXkbMeta(state.xkbMeta)
    }
}

extension WaylandKeymapKeys.ModifierState {
    /// This XKB state as the runtime's `KeyModifierState` (`Runtime.setKeyModifierState(_:)`).
    public var keyModifierState: KeyModifierState { HostKeyModifierState.xkb(self) }
}

extension WaylandKeymapKeys.LockKey {
    /// The runtime `Key` for this lock / group key (`Key::{CapsLock, NumLock, ScrollLock,
    /// ModeChange, GroupNext}`, `39ebfbf6f`).
    public var key: Key {
        switch self {
        case .capsLock: return .capsLock
        case .numLock: return .numLock
        case .scrollLock: return .scrollLock
        case .modeChange: return .modeChange
        case .groupNext: return .groupNext
        }
    }
}
