/// Carbon keyboard positions shared by window and nonactivating panel dispatch.
enum MacKeyboardPosition {
    static func named(_ code: UInt16) -> Key? {
        switch code {
        case 36, 76: return .enter
        case 48: return .tab
        case 53: return .escape
        case 51: return .backspace
        case 117: return .delete
        case 114: return .insert
        case 123: return .arrowLeft
        case 124: return .arrowRight
        case 126: return .arrowUp
        case 125: return .arrowDown
        case 115: return .home
        case 119: return .end
        case 116: return .pageUp
        case 121: return .pageDown
        case 122: return .f(1)
        case 120: return .f(2)
        case 99: return .f(3)
        case 118: return .f(4)
        case 96: return .f(5)
        case 97: return .f(6)
        case 98: return .f(7)
        case 100: return .f(8)
        case 101: return .f(9)
        case 109: return .f(10)
        case 103: return .f(11)
        case 111: return .f(12)
        case 105: return .f(13)
        case 107: return .f(14)
        case 113: return .f(15)
        case 106: return .f(16)
        case 64: return .f(17)
        case 79: return .f(18)
        case 80: return .f(19)
        case 90: return .f(20)
        case 110: return .contextMenu
        default: return nil
        }
    }
}

/// Decode the key window's event before routing it to a panel. Keep AppKit's
/// original event for normal text and input methods. A hardware fallback is
/// needed for command events with an empty or control-character payload.
struct MacPopupKeyboard {
    let key: Key?
    let physical: PhysicalKeyCode?
    let mods: Mods
    let characters: String?
    let unmodified: String?

    init(code: UInt16, characters: String?, unmodified: String?, mods: Mods) {
        self.mods = mods
        let physical = MacWindowEvent.positions[code]
        self.physical = physical
        if let named = MacKeyboardPosition.named(code) {
            self.characters = nil
            self.unmodified = nil
            key = named
            return
        }
        let typed = Self.printable(characters)
        let base = Self.printable(unmodified)
        if physical == .space {
            let text = mods.cmd || mods.ctrl ? " " : typed ?? " "
            self.characters = text
            self.unmodified = " "
            key = text == " " ? .space : .text(text)
            return
        }
        let fallback = physical.flatMap(IOSKeys.usChar).map { String($0) }
        if mods.cmd, let character = Self.commandScalar(base ?? typed) ?? Self.commandScalar(fallback) {
            let command = String(character)
            self.characters = command
            self.unmodified = command
            let normalized = character.isASCII ? Character(command.lowercased()) : character
            key = character == " " ? .space : .command(normalized)
            return
        }
        let text = typed ?? base ?? fallback
        self.characters = text
        self.unmodified = base ?? fallback
        key = text.map(Key.text)
    }

    private static func commandScalar(_ value: String?) -> Character? {
        guard let value else { return nil }
        var scalars = value.unicodeScalars.makeIterator()
        guard let first = scalars.next(), scalars.next() == nil else { return nil }
        return Character(first)
    }

    private static func printable(_ value: String?) -> String? {
        guard let value, !value.isEmpty, !value.unicodeScalars.contains(where: {
            $0.properties.generalCategory == .control || (0xf700...0xf8ff).contains($0.value)
        }) else { return nil }
        return value
    }

    var passToApplication: Bool {
        if key == nil && physical == nil { return true }
        guard mods.cmd else { return false }
        switch key {
        case .tab, .command("q"), .command("h"), .command("m"), .command("`"): return true
        default: return false
        }
    }
}
