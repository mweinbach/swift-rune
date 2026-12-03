import Foundation

/// DOM `KeyboardEvent.key` names for Rune keys (`crates/rune/src/input/key_table.rs`
/// `dom_key` / `key_from_dom`, upstream `f61899696`; lock and layout keys from `39ebfbf6f`).
///
/// Swift's `Key` has no media or browser-navigation cases, so upstream's `MediaPlayPause`,
/// `MediaTrackNext`, `BrowserBack`, … rows have no Swift counterpart here.
internal enum DomKeyNames {
    /// Named keys and their DOM names, in upstream `NAMED_KEYS` order.
    static let named: [(key: Key, dom: String)] = [
        (.enter, "Enter"),
        (.tab, "Tab"),
        (.escape, "Escape"),
        (.backspace, "Backspace"),
        (.delete, "Delete"),
        (.insert, "Insert"),
        (.home, "Home"),
        (.end, "End"),
        (.pageUp, "PageUp"),
        (.pageDown, "PageDown"),
        (.arrowLeft, "ArrowLeft"),
        (.arrowRight, "ArrowRight"),
        (.arrowUp, "ArrowUp"),
        (.arrowDown, "ArrowDown"),
        (.contextMenu, "ContextMenu"),
        (.printScreen, "PrintScreen"),
        (.capsLock, "CapsLock"),
        (.numLock, "NumLock"),
        (.scrollLock, "ScrollLock"),
        (.modeChange, "ModeChange"),
        (.groupNext, "GroupNext"),
        (.pause, "Pause"),
    ]

    /// `parse_function_key(name, 'F')`: `"F1"`..`"F24"`, no leading zero or sign.
    static func functionKey(_ name: String) -> UInt8? {
        guard name.hasPrefix("F") else { return nil }
        let rest = name.dropFirst()
        guard !rest.isEmpty, rest.allSatisfy({ $0.isASCII && $0.isNumber }), !rest.hasPrefix("0"),
              let n = UInt8(rest), (1...24).contains(n) else { return nil }
        return n
    }
}

/// The DOM `KeyboardEvent.key` name of `key` (`rune::dom_key`): a character key's text, `"F1"`..
/// `"F24"`, or the named key's DOM name (`"ArrowLeft"`, `"Enter"`, `"CapsLock"`). Space is `" "`,
/// as in the DOM. `nil` for a key with no DOM name Rune knows (a lone modifier).
public func domKey(_ key: Key) -> String? {
    switch key {
    case .text(let t): return t
    case .command(let c): return String(c)
    case .f(let n): return "F\(n)"
    case .space: return " "
    default: return DomKeyNames.named.first(where: { $0.key == key })?.dom
    }
}

/// The `Key` for a DOM `KeyboardEvent.key` name (`rune::key_from_dom`): one character as
/// `Key.text`, `"F1"`..`"F24"`, or a named key's DOM name. Case-sensitive; `nil` for names Rune
/// doesn't handle (script names such as `"Left"`, or lone modifiers such as `"Shift"`).
public func keyFromDom(_ name: String) -> Key? {
    if let n = DomKeyNames.functionKey(name) { return .f(n) }
    if let row = DomKeyNames.named.first(where: { $0.dom == name }) { return row.key }
    return name.count == 1 ? .text(name) : nil
}

extension Chord {
    /// `matches`, reading the handler's `Tx` too (`Chord::matches_tx`, `bcd0aec10`): a chord that
    /// names `hyper` needs `Tx.keyModifierState().hyper`, and a key typed with Linux XKB's distinct
    /// `Meta` held (`xkbMeta`) never matches.
    public func matchesTx(_ ev: KeyEvent, _ tx: Tx) -> Bool {
        matchesTx(ev, tx, on: .current)
    }

    /// `matchesTx` with `platform`'s conventions (`Chord::matches_tx_on`).
    public func matchesTx(_ ev: KeyEvent, _ tx: Tx, on platform: KeyPlatform) -> Bool {
        matches(ev, keyModifierState: tx.keyModifierState(), on: platform)
    }

    /// `matches_with(.., ext, ..)`: the Hyper bit comes from `ext`, never from `ev.mods`.
    internal func matches(_ ev: KeyEvent, keyModifierState ext: KeyModifierState, on platform: KeyPlatform) -> Bool {
        if ext.xkbMeta { return false }
        let wantsHyper = (chordModBits & ChordBits.hyper) != 0
        guard wantsHyper == ext.hyper else { return false }
        guard wantsHyper else { return matches(ev, on: platform) }
        let rest = mods(on: platform).filter { $0 != .hyper }
        return Chord(chordMods: rest, key: chordKey, platform: platform).matches(ev, on: platform)
    }
}
