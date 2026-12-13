import Foundation

/// DOM `KeyboardEvent.key` names for Rune keys (`crates/rune/src/input/key_table.rs`
/// `dom_key` / `key_from_dom`, upstream `f61899696`; lock and layout keys from `39ebfbf6f`).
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
        (.media(.playPause), "MediaPlayPause"),
        (.media(.play), "MediaPlay"),
        (.media(.pause), "MediaPause"),
        (.media(.next), "MediaTrackNext"),
        (.media(.previous), "MediaTrackPrevious"),
        (.media(.stop), "MediaStop"),
        (.media(.fastForward), "MediaFastForward"),
        (.media(.rewind), "MediaRewind"),
        (.browserBack, "BrowserBack"),
        (.browserForward, "BrowserForward"),
    ]

    /// Rune treats a key name as a character only for one Unicode scalar.
    /// A multi-scalar grapheme or long unknown name can stop after scalar two.
    @inline(__always)
    static func singleCharacter(_ name: String) -> Character? {
        var scalars = name.unicodeScalars.makeIterator()
        guard let first = scalars.next(), scalars.next() == nil else { return nil }
        return Character(first)
    }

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
    return DomKeyNames.singleCharacter(name) != nil ? .text(name) : nil
}

/// Physical keyboard position names follow W3C UI Events and are case-sensitive.
/// Most positions have Swift lower-camel cases with the same spelling.
public func domCode(_ key: PhysicalKeyCode) -> String? {
    switch key {
    case .superLeft: return "MetaLeft"
    case .superRight: return "MetaRight"
    case .meta: return nil
    default:
        let value = key.rawValue
        return value.prefix(1).uppercased() + value.dropFirst()
    }
}

private let physicalCodesByName: [String: PhysicalKeyCode] = Dictionary(
    uniqueKeysWithValues: PhysicalKeyCode.allCases.compactMap { key in domCode(key).map { ($0, key) } }
)

/// Find the physical switch identified by a DOM KeyboardEvent.code independent of layout.
public func physicalKeyFromDom(_ code: String) -> PhysicalKeyCode? {
    physicalCodesByName[code]
}

public extension PhysicalKeyCode {
    var domCode: String? { Rune.domCode(self) }
    init?(domCode: String) {
        guard let physical = physicalKeyFromDom(domCode) else { return nil }
        self = physical
    }
}

extension Chord {
    /// `matches`, reading the handler's `Tx` too (`Chord::matches_tx`, `bcd0aec10`): a chord that
    /// names `hyper` needs `Tx.keyModifierState().hyper`, and a key typed with Linux XKB's distinct
    /// `Meta` held (`xkbMeta`) never matches.
    public func matchesTx(_ ev: KeyEvent, _ tx: Tx) -> Bool {
        matchesTx(ev, tx, on: tx.keyPlatform())
    }

    /// `matchesTx` with `platform`'s conventions (`Chord::matches_tx_on`).
    public func matchesTx(_ ev: KeyEvent, _ tx: Tx, on platform: KeyPlatform) -> Bool {
        matches(ev, base: tx.keyBase(), physical: tx.physicalKey(),
                keyModifierState: tx.keyModifierState(), on: platform)
    }

    /// Prefer the layout's base character. Only fall back to the US physical
    /// key for non-ASCII layouts, preserving remaps between Latin layouts.
    internal func matches(
        _ ev: KeyEvent, base: Character? = nil, physical: PhysicalKeyCode? = nil,
        keyModifierState ext: KeyModifierState, on platform: KeyPlatform
    ) -> Bool {
        guard !ext.xkbMeta else { return false }
        let want = ChordBits.fold(chordModBits, platform: platform)
        let held = ChordBits.held(ev.mods, platform: platform) | (ext.hyper ? ChordBits.hyper : 0)
        let base = base.map(ChordTable.lowerChar)
        // The keyboard may have produced a conjunct or several non-Latin
        // scalars for a single physical key. Match the layout's base first.
        // A mixed or ASCII string could be pasted text, even if Swift would
        // display the entire string as one grapheme.
        if case .text(let text) = ev.key, !text.unicodeScalars.dropFirst().isEmpty {
            guard want == held, case .char(let c) = chordKey,
                  text.unicodeScalars.allSatisfy({ !$0.isASCII }) else { return false }
            return base == c || (base?.isASCII != true && c.isASCII && physical.flatMap(IOSKeys.usChar) == c)
        }
        guard let actual = ChordTable.chordKey(from: ev.key) else { return false }
        guard case .char(let c) = chordKey else { return want == held && actual == chordKey }
        guard case .char(let character) = actual else { return false }
        let typed = foldCtrlChar(ev, on: platform) ?? character
        if want == held {
            if typed == c || base == c { return true }
            if base == nil, ev.mods.shift, ChordTable.usUnshifted(typed) == c { return true }
            return c.isASCII && !typed.isASCII && base?.isASCII != true && physical.flatMap(IOSKeys.usChar) == c
        }
        // A layout may require Shift to type punctuation (e.g. '+' on US).
        return held == want | ChordBits.shift && !c.isLetter && !c.isNumber && typed == c && base != c
    }
}

extension Keybind where Action == Void {
    public func matchesTx(_ event: KeyEvent, _ tx: Tx) -> Bool {
        matchesTx(event, tx, on: tx.keyPlatform())
    }

    public func matchesTx(_ event: KeyEvent, _ tx: Tx, on platform: KeyPlatform) -> Bool {
        chords(on: platform).contains { $0.matchesTx(event, tx, on: platform) }
    }
}
