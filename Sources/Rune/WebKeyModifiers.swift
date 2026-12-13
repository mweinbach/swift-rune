import Foundation

/// Browser keyboard modifier and lock-key state carried on every DOM key event
/// (`input::host_events::modifiers_from_web_flags`, upstream `39ebfbf6f` CapsLock/NumLock/
/// ScrollLock/AltGraph and `bcd0aec10` Hyper).
///
/// `bridge.js` reads `KeyboardEvent.getModifierState` for the lock keys, AltGraph and Hyper;
/// the Swift web host keeps the latest snapshot so `Tx`-level key modifier state can follow it,
/// and clears it when the page loses focus (`finish_focus`).
public struct WebKeyModifierState: Sendable, Equatable, Hashable {
    public var shift: Bool
    public var ctrl: Bool
    public var alt: Bool
    public var meta: Bool
    public var capsLock: Bool
    public var numLock: Bool
    public var scrollLock: Bool
    public var altGraph: Bool
    public var hyper: Bool

    public init(
        shift: Bool = false, ctrl: Bool = false, alt: Bool = false, meta: Bool = false,
        capsLock: Bool = false, numLock: Bool = false, scrollLock: Bool = false,
        altGraph: Bool = false, hyper: Bool = false
    ) {
        self.shift = shift
        self.ctrl = ctrl
        self.alt = alt
        self.meta = meta
        self.capsLock = capsLock
        self.numLock = numLock
        self.scrollLock = scrollLock
        self.altGraph = altGraph
        self.hyper = hyper
    }

    /// Decodes upstream `syncMods` bits (shift 1, ctrl 2, alt 4, meta 8, CapsLock 16,
    /// NumLock 32, ScrollLock 64, AltGraph 128, Hyper 256).
    public init(bits: UInt32) {
        self.init(
            shift: bits & 1 != 0, ctrl: bits & 2 != 0, alt: bits & 4 != 0, meta: bits & 8 != 0,
            capsLock: bits & 16 != 0, numLock: bits & 32 != 0, scrollLock: bits & 64 != 0,
            altGraph: bits & 128 != 0, hyper: bits & 256 != 0
        )
    }

    /// The same bit layout `bridge.js` dedupes `mods` events on.
    public var bits: UInt32 {
        (shift ? 1 : 0) | (ctrl ? 2 : 0) | (alt ? 4 : 0) | (meta ? 8 : 0)
            | (capsLock ? 16 : 0) | (numLock ? 32 : 0) | (scrollLock ? 64 : 0)
            | (altGraph ? 128 : 0) | (hyper ? 256 : 0)
    }

    /// The chord modifiers. Hyper never sets `logo` (`bcd0aec10`): only Meta (the browser's
    /// Command / Windows key) does. With AltGraph held, the Ctrl+Alt a Windows European layout
    /// reports is the AltGr shift, not a chord (`#1226`).
    public var mods: Mods {
        // web_mods publishes the shortcut bit as well as the physical
        // modifier. Chord resolution still distinguishes Control from Meta.
        let control = ctrl && !altGraph
        return Mods(shift: shift, ctrl: control, alt: alt && !altGraph, cmd: meta || control, logo: meta)
    }

    /// Whether any lock key is latched.
    public var anyLock: Bool { capsLock || numLock || scrollLock }

    /// The runtime's extended lock/modifier state (`Runtime.setKeyModifierState`, upstream
    /// `platform/web/input.rs` `key_modifier_state`). DOM has no XKB Meta, so it stays `false`.
    public var runtimeState: KeyModifierState {
        KeyModifierState()
            .withCapsLock(capsLock)
            .withNumLock(numLock)
            .withScrollLock(scrollLock)
            .withAltGraph(altGraph)
            .withHyper(hyper)
    }
}

extension WebAppHost {
    /// Records the browser's modifier and lock state from a key event and forwards a change to
    /// `onKeyModifierState`. Returns whether the snapshot changed.
    @discardableResult
    public func syncKeyModifierState(_ next: WebKeyModifierState) -> Bool {
        guard next != keyModifierState else { return false }
        keyModifierState = next
        onKeyModifierState?(next)
        return true
    }

    /// Focus left the page: no key is known to be held, and lock state is re-read on the next key
    /// (`finish_focus` resets `KeyModifierState::default()`).
    public func resetKeyModifierState() {
        syncKeyModifierState(WebKeyModifierState())
    }
}
