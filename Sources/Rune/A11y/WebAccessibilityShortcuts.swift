/// ARIA exposes shortcuts as a space-separated list of chords. Preserve
/// printable key spelling and the authored order of modifier keys.
enum WebAccessibilityShortcuts {
    private static func modifier(_ glyph: Character) -> String? {
        switch glyph {
        case "⌘": "Meta"
        case "⌥": "Alt"
        case "⇧": "Shift"
        case "⌃": "Control"
        default: nil
        }
    }

    private static func namedKey(_ key: Substring) -> String {
        let token = String(key)
        let ascii = token.utf8.count <= 10 && token.utf8.allSatisfy { $0 < 128 }
        switch ascii ? token.lowercased() : token {
        case "ctrl", "control": return "Control"
        case "cmd", "command", "meta", "super": return "Meta"
        case "alt", "opt", "option": return "Alt"
        case "shift": return "Shift"
        case "esc", "escape", "⎋": return "Escape"
        case "return", "enter", "⏎", "↩", "↵", "⌤": return "Enter"
        case "backspace", "⌫": return "Backspace"
        case "del", "delete", "⌦": return "Delete"
        case "tab", "⇥": return "Tab"
        case "space", "spacebar", "␣": return "Space"
        case "ins", "insert": return "Insert"
        case "home", "↖": return "Home"
        case "end", "↘": return "End"
        case "pgup", "pageup", "⇞": return "PageUp"
        case "pgdn", "pagedown", "⇟": return "PageDown"
        case "up", "arrowup", "↑": return "ArrowUp"
        case "down", "arrowdown", "↓": return "ArrowDown"
        case "left", "arrowleft", "←": return "ArrowLeft"
        case "right", "arrowright", "→": return "ArrowRight"
        default: return token
        }
    }

    private static func normalizeChord(_ chord: String) -> String {
        var rest = chord[...]
        var tokens: [String] = []
        while !rest.isEmpty {
            if rest.first == "+" {
                // The literal plus key can occur alone, at the end of a
                // chord or followed by a separator before another token.
                tokens.append("+")
                rest.removeFirst()
                if rest.first == "+" { rest.removeFirst() }
                continue
            }
            let separator = rest.firstIndex(of: "+")
            var key = rest[..<(separator ?? rest.endIndex)]
            while let glyph = key.first, let name = modifier(glyph) {
                tokens.append(name)
                key.removeFirst()
            }
            if !key.isEmpty { tokens.append(namedKey(key)) }
            guard let separator else { break }
            rest = rest[rest.index(after: separator)...]
            if rest.isEmpty { tokens.append("+") }
        }
        return tokens.joined(separator: "+")
    }

    static func normalize(_ raw: String) -> String? {
        let words = raw.split(whereSeparator: \.isWhitespace)
        var chords: [String] = []
        var i = 0
        while i < words.count {
            var chord = String(words[i])
            i += 1
            while i + 1 < words.count && words[i] == "+" {
                chord.append("+")
                chord.append(contentsOf: words[i + 1])
                i += 2
            }
            let canonical = normalizeChord(chord)
            if !canonical.isEmpty { chords.append(canonical) }
        }
        return chords.isEmpty ? nil : chords.joined(separator: " ")
    }
}
