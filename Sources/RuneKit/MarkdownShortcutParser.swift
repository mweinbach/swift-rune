import Foundation
import Rune

/// Conservative shortcut grammar for Markdown inline code. Names are
/// case-sensitive so common identifiers like "ctrl-x" remain ordinary code.
internal enum MarkdownShortcutParser {
    typealias Strokes = [[String]]
    private enum Modifier: UInt8 {
        case control, alternate, shift, command, superKey, meta, win, hyper
    }

    private struct Prefix {
        var seen: UInt8 = 0
        var labels: [String] = []

        mutating func add(_ word: String) -> Bool {
            guard let modifier = MarkdownShortcutParser.modifier(word) else { return false }
            let bit = UInt8(1) << modifier.rawValue
            guard seen & bit == 0 else { return false }
            seen |= bit
            labels.append(word.uppercased())
            return true
        }
    }

    private static func modifier(_ value: String) -> Modifier? {
        switch value {
        case "⌃", "Ctrl", "CTRL", "Control", "CONTROL": .control
        case "⌥", "Alt", "ALT", "Opt", "OPT", "Option", "OPTION": .alternate
        case "⇧", "Shift", "SHIFT": .shift
        case "⌘", "Cmd", "CMD", "Command", "COMMAND": .command
        case "Super", "SUPER": .superKey
        case "Meta", "META": .meta
        case "Win", "WIN": .win
        case "Hyper", "HYPER": .hyper
        default: nil
        }
    }

    private static func isModifierGlyph(_ c: Character) -> Bool {
        c == "⌃" || c == "⌥" || c == "⇧" || c == "⌘"
    }

    private static func isSymbol(_ c: Character) -> Bool {
        c.unicodeScalars.count == 1 && isKeyboardSymbol(c.unicodeScalars.first!)
    }

    private static func isAlphanumeric(_ c: Character) -> Bool {
        c.isASCII && (c.isLetter || c.isNumber)
    }

    private static func key(_ value: String) -> String? {
        guard !value.isEmpty else { return nil }
        if value.count == 1, let c = value.first {
            guard !isModifierGlyph(c) else { return nil }
            if isAlphanumeric(c) || isSymbol(c) || "/,.[]-=`\\';+?~:<>←→↑↓↖↘␣".contains(c) {
                return value.uppercased()
            }
            return nil
        }
        guard value.utf8.count <= 16, value.utf8.allSatisfy({ $0 < 128 }) else { return nil }
        let lower = value.lowercased()
        if lower.first == "f" {
            let digits = lower.dropFirst()
            guard digits.first != "0", digits.first != "+", let n = Int(digits), (1...24).contains(n) else { return nil }
            return "F\(n)"
        }
        switch lower {
        case "esc", "escape", "tab", "enter", "return", "space", "backspace", "bksp", "delete", "del",
             "insert", "ins", "home", "end", "pgup", "pgdn", "pageup", "pagedown", "page up", "page down",
             "capslock", "caps lock", "pause", "break", "prtsc", "menu":
            return value.uppercased()
        case "spacebar": return "SPACE"
        case "up", "arrowup": return "↑"
        case "down", "arrowdown": return "↓"
        case "left", "arrowleft": return "←"
        case "right", "arrowright": return "→"
        case "printscreen": return "PRINT SCREEN"
        case "contextmenu": return "MENU"
        case "plus": return "+"
        case "minus": return "-"
        case "equal", "equals": return "="
        case "comma": return ","
        case "period": return "."
        case "slash": return "/"
        case "backslash": return "\\"
        case "backquote", "backtick": return "`"
        default: return nil
        }
    }

    private static func chord(_ value: String) -> (caps: [String], modified: Bool)? {
        guard let first = value.first else { return nil }
        var prefix = Prefix()
        if isModifierGlyph(first) {
            var rest = value[...]
            while let glyph = rest.first, isModifierGlyph(glyph) {
                guard prefix.add(String(glyph)) else { return nil }
                rest = rest.dropFirst()
                if let sep = rest.first, sep == "+" || sep == "-", rest.count > 1 {
                    rest = rest.dropFirst()
                    if rest.count == 1, rest.first == sep { return nil }
                }
            }
            if !rest.isEmpty {
                guard let last = key(String(rest)) else { return nil }
                prefix.labels.append(last)
            }
            return (prefix.labels, true)
        }
        if value.count == 1, isSymbol(first) { return ([value], false) }
        switch value {
        case "Esc", "Backspace", "PgUp", "PgDn", "Page Up", "Page Down", "Caps Lock":
            return ([value.uppercased()], false)
        default: break
        }
        guard let sep = value.first(where: { $0 == "+" || $0 == "-" }) else { return nil }
        let parts = value.split(separator: sep, omittingEmptySubsequences: false)
        guard let last = parts.last, parts.count >= 2, let label = key(String(last)) else { return nil }
        if parts.count == 2, parts[0] == "Option" || parts[0] == "OPTION",
           last.count == 1, let character = last.first, isAlphanumeric(character) { return nil }
        for word in parts.dropLast() where !prefix.add(String(word)) { return nil }
        return (prefix.labels + [label], true)
    }

    private static func endsWith(_ token: Substring, word: String) -> Bool {
        guard token.suffix(word.count).lowercased() == word else { return false }
        guard let prior = token.dropLast(word.count).last else { return true }
        return prior == "+" || prior == "-" || isModifierGlyph(prior)
    }

    private static func parts(_ raw: String) -> [String] {
        let words = raw.split(whereSeparator: \.isWhitespace)
        var parts: [String] = []
        var i = 0
        while i < words.count {
            let word = words[i]
            if i + 1 < words.count {
                let next = words[i + 1].lowercased()
                if (endsWith(word, word: "page") && (next == "up" || next == "down"))
                    || (endsWith(word, word: "caps") && next == "lock") {
                    parts.append("\(word) \(words[i + 1])")
                    i += 2
                    continue
                }
            }
            parts.append(String(word))
            i += 1
        }
        return parts
    }

    static func strokes(_ raw: String) -> Strokes? {
        guard !raw.isEmpty, raw.utf8.count <= 48, raw.first?.isWhitespace == false, raw.last?.isWhitespace == false,
              !raw.utf8.contains(where: { $0 == 9 || $0 == 10 || $0 == 13 }) else { return nil }
        guard raw.contains(where: \.isWhitespace) else { return chord(raw).map { [$0.caps] } }
        let parts = parts(raw)
        guard let first = parts.first, let last = parts.last else { return nil }
        if parts.count == 1 { return chord(first).map { [$0.caps] } }
        let spaced = first.allSatisfy(isModifierGlyph) || modifier(first) == .control || modifier(first) == .command
        if spaced, let label = key(last) {
            var prefix = Prefix()
            let valid = parts.dropLast().allSatisfy { word in
                if word.allSatisfy(isModifierGlyph) { return word.allSatisfy { prefix.add(String($0)) } }
                return prefix.add(word)
            }
            if valid && !prefix.labels.isEmpty { return [prefix.labels + [label]] }
        }
        guard parts.count <= 3 else { return nil }
        var result: Strokes = []
        for part in parts {
            guard let chord = chord(part), chord.modified, chord.caps.count >= 2 else { return nil }
            result.append(chord.caps)
        }
        return result
    }
}
