import Rune

/// Keyboard access keys use a single Unicode scalar and UTF-8 offsets for
/// underlines. A displayed suffix never becomes part of the accessible name.
internal enum MenuAccessKey {
    #if os(macOS) || os(iOS) || os(Android)
    static let defaultAltActivation = false
    #else
    static let defaultAltActivation = true
    #endif

    static func matches(_ a: Character, _ b: Character) -> Bool {
        a.lowercased().unicodeScalars.elementsEqual(b.lowercased().unicodeScalars)
    }

    static func underlined(_ label: String, key: Character) -> (String, Range<Int>) {
        var offset = 0
        for scalar in label.unicodeScalars {
            let end = offset + scalar.utf8.count
            if matches(Character(scalar), key) { return (label, offset..<end) }
            offset = end
        }
        let suffix = key.uppercased()
        let start = offset + 1
        return (label + "(" + suffix + ")", start..<(start + suffix.utf8.count))
    }

    static func label<State>(
        _ title: String, key: Character?, show: Bool,
        font: TextStyle, ink: Color, truncate: Bool
    ) -> El<State> {
        let node: El<State>
        if show, let key {
            let (label, range) = underlined(title, key: key)
            node = text(label).spans([RichSpan(range).underline(color: ink)])
        } else {
            node = text(title)
        }
        let styled = node.key("label").font(font).color(ink)
        return truncate ? styled.truncate() : styled
    }

    static func character(_ event: KeyEvent, base: Character? = nil) -> Character? {
        func printable(_ key: Character) -> Bool {
            guard key.unicodeScalars.count == 1, let scalar = key.unicodeScalars.first else { return false }
            return !scalar.properties.isWhitespace && scalar.properties.generalCategory != .control
        }
        if case .text(let text) = event.key, text.unicodeScalars.count == 1,
           let key = text.first, printable(key) { return key }
        if let base, printable(base) { return base }
        return nil
    }

    static func isLoneAltRelease(_ event: KeyEvent) -> Bool {
        switch event.key {
        case .modifier(.altLeft, pressed: false), .modifier(.altRight, pressed: false): true
        default: false
        }
    }

    static func isPlainF10(_ event: KeyEvent) -> Bool {
        event.key == .f(10) && event.mods == .none
    }

    static func isAltChord(_ event: KeyEvent, tx: Tx) -> Bool {
        let mods = event.mods
        let extra = tx.keyModifierState()
        return mods.alt && !mods.ctrl && !mods.cmd && !mods.logo && !mods.shift
            && !extra.altGraph && !extra.hyper && !extra.xkbMeta
    }

    static func isPlain(_ event: KeyEvent, tx: Tx) -> Bool {
        let mods = event.mods
        let extra = tx.keyModifierState()
        return !mods.alt && !mods.ctrl && !mods.cmd && !mods.logo && !extra.hyper && !extra.xkbMeta
    }
}

internal struct MenuMnemonicTarget<State> {
    let key: Character
    let rowKey: String
    let activate: ((inout State, inout Tx) -> Void)?

    /// A repeated unique access key is consumed without invoking the action
    /// again. Duplicates cycle matching rows and leave the choice to Enter.
    static func wire(_ node: El<State>, targets: [Self]) -> El<State> {
        guard !targets.isEmpty else { return node }
        return node.chainOnKey { state, event, tx in
            guard MenuAccessKey.isPlain(event, tx: tx),
                  let char = MenuAccessKey.character(event) else { return false }
            let focused = tx.focused()
            var first: Self?
            var multiple = false
            var seen = false
            for target in targets where MenuAccessKey.matches(target.key, char) {
                if seen {
                    tx.focus(target.rowKey, focusVisible: true)
                    return true
                }
                if first == nil { first = target } else { multiple = true }
                seen = focused == target.rowKey
            }
            guard let first else { return false }
            if multiple {
                tx.focus(first.rowKey, focusVisible: true)
            } else if !tx.keyRepeat() {
                if let activate = first.activate { activate(&state, &tx) }
                else { tx.focus(first.rowKey, focusVisible: true) }
            }
            return true
        }
    }
}
