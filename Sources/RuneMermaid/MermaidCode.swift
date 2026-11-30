import Foundation
import Rune

/// Code in diagram labels, set in the app's monospace face: `backtick` spans, labels that read
/// as code as a whole (`past = tokens.slice(0, i + 1)`, `unavailableLayer`), and file paths
/// and identifiers inside prose (`environment.ts (available)`). Prose stays prose: a label
/// is code as a whole only when it has a code mark (a call, an arrow, an assignment, brackets)
/// and most of its words are code (`canvas/code.rs`).
struct MermaidCode: Equatable, Sendable {
    /// UTF-8 byte ranges in the label's shown text that are code.
    var ranges: [Range<Int>] = []
    /// Whether the entire label is code.
    var whole: Bool = false

    var isEmpty: Bool { ranges.isEmpty }

    /// The spans that set the code in `font`'s size, monospaced; code inside prose sits on a
    /// `pill` when one is given, as inline code does in Markdown.
    func spans(font: TextStyle, pill: Color?) -> [RichSpan] {
        let size = MermaidCode.monoSize(font)
        return ranges.map { r in
            var s = RichSpan(r).mono().size(size)
            if let bg = pill, !whole {
                s = s.bg(bg).pad(2.5)
            }
            return s
        }
    }

    /// Monospace runs a point smaller than the text around them, so they match its x-height.
    static func monoSize(_ font: TextStyle) -> Float {
        max(font.size - 1.0, font.size * 0.88)
    }

    /// `s` without the backticks that mark its code spans, and where its code is.
    static func split(_ s: String) -> (String, MermaidCode) {
        if s.utf8.filter({ $0 == UInt8(ascii: "`") }).count >= 2 {
            let (text, ranges) = ticked(s)
            if !ranges.isEmpty {
                let whole = ranges.count == 1 && ranges[0] == (0..<text.utf8.count)
                return (text, MermaidCode(ranges: ranges, whole: whole))
            }
        }
        if readsAsCode(s) {
            return (s, MermaidCode(ranges: [0..<s.utf8.count], whole: !s.isEmpty))
        }
        let ranges = codeWords(s)
        let whole = ranges.count == 1 && ranges[0] == (0..<s.utf8.count)
        return (s, MermaidCode(ranges: ranges, whole: whole))
    }

    /// Backtick pairs taken out, and the UTF-8 byte ranges between them; an unpaired one stays as written.
    private static func ticked(_ s: String) -> (String, [Range<Int>]) {
        var out = ""
        out.reserveCapacity(s.utf8.count)
        var ranges: [Range<Int>] = []
        var rest = s[...]
        while let open = rest.firstIndex(of: "`") {
            let afterOpen = rest.index(after: open)
            guard let close = rest[afterOpen...].firstIndex(of: "`") else { break }
            out.append(contentsOf: rest[..<open])
            let start = out.utf8.count
            out.append(contentsOf: rest[afterOpen..<close])
            let end = out.utf8.count
            if end > start {
                ranges.append(start..<end)
            }
            rest = rest[rest.index(after: close)...]
        }
        out.append(contentsOf: rest)
        return (out, ranges)
    }

    /// Whether the whole of `s` reads as code: it has a mark only code has, and more than half
    /// its words carry code punctuation.
    static func readsAsCode(_ s: String) -> Bool {
        let t = trimWhitespace(s[...])
        if t.isEmpty { return false }
        let words = splitUnicodeWhitespace(t)
        if words.count == 1 {
            return codeWord(trimWord(t)) || (hasMark(t) && words[0].unicodeScalars.contains(where: \.properties.isAlphabetic))
        }
        let codeish = words.filter { w in
            w.unicodeScalars.contains { scalar in
                guard scalar.isASCII else { return false }
                switch scalar.value {
                case 0x28, 0x29, 0x5B, 0x5D, 0x7B, 0x7D, // ()[]{}
                     0x3D, 0x3C, 0x3E, 0x2E, 0x3A, 0x5F, // =<>.:_
                     0x24, 0x2A, 0x2B, 0x2F, 0x26, 0x7C, 0x21: // $*+/&|!
                    return true
                default:
                    return false
                }
            }
        }.count
        return hasMark(t) && codeish * 2 > words.count
    }

    /// A call (`name(`), an arrow, an assignment, a spread, an index or a type's brackets.
    private static func hasMark(_ t: Substring) -> Bool {
        let bytes = Array(t.utf8)
        var call = false
        if bytes.count >= 2 {
            for i in 0..<(bytes.count - 1) {
                if bytes[i + 1] == UInt8(ascii: "(") && (isAsciiAlphanumeric(bytes[i]) || bytes[i] == UInt8(ascii: "_") || bytes[i] == UInt8(ascii: "$")) {
                    call = true
                    break
                }
            }
        }
        return call || t.contains("=>") || t.contains(" = ") || t.contains("...") || t.contains("[]") || t.contains("::") || t.contains("{ ")
    }

    /// The words of prose `s` that are code on their own: file paths and identifiers.
    private static func codeWords(_ s: String) -> [Range<Int>] {
        var out: [Range<Int>] = []
        let utf8 = s.utf8
        for word in splitUnicodeWhitespace(s[...]) {
            let core = trimWord(word)
            if core.isEmpty || !codeWord(core) { continue }
            let start = utf8.distance(from: s.startIndex, to: core.startIndex)
            let end = utf8.distance(from: s.startIndex, to: core.endIndex)
            out.append(start..<end)
        }
        return out
    }

    /// A word without the punctuation prose wraps it in (a parenthesis it doesn't close, a
    /// trailing comma or full stop).
    private static func trimWord(_ input: Substring) -> Substring {
        func isQuoteOrPunct(_ c: Character) -> Bool {
            c == "\"" || c == "'" || c == "," || c == ";" || c == "?" || c == "!"
        }
        var w = input
        while let f = w.first, isQuoteOrPunct(f) { w = w.dropFirst() }
        while let l = w.last, isQuoteOrPunct(l) { w = w.dropLast() }
        while let l = w.last, l == "." || l == ":" { w = w.dropLast() }

        func opens(_ sub: Substring) -> Int {
            sub.utf8.filter { $0 == UInt8(ascii: "(") || $0 == UInt8(ascii: "[") || $0 == UInt8(ascii: "{") }.count
        }
        func closes(_ sub: Substring) -> Int {
            sub.utf8.filter { $0 == UInt8(ascii: ")") || $0 == UInt8(ascii: "]") || $0 == UInt8(ascii: "}") }.count
        }
        while let f = w.first, (f == "(" || f == "["), opens(w) > closes(w) {
            w = w.dropFirst()
        }
        while let l = w.last, (l == ")" || l == "]"), closes(w) > opens(w) {
            w = w.dropLast()
        }
        while let l = w.last, l == "," || l == "." || l == ":" { w = w.dropLast() }
        return w
    }

    /// A file name or path (`host.ts`, `packages/core/src`, `/api/users`), an identifier
    /// (`unavailableLayer`, `is_water`, `Self::new`) or a call (`fetch()`).
    private static func codeWord(_ w: Substring) -> Bool {
        if w.utf8.count < 2 || !w.utf8.contains(where: isAsciiAlphabetic) {
            return false
        }
        if w.hasSuffix("()") && w.utf8.count > 2 {
            return isIdent(w.dropLast(2))
        }
        if w.contains("::") {
            return splitByDoubleColon(w).allSatisfy(isIdent)
        }
        return isPath(w) || (isIdent(w) && (isCamel(w) || isSnake(w)))
    }

    private static func splitByDoubleColon(_ w: Substring) -> [Substring] {
        var parts: [Substring] = []
        var cur = w.startIndex
        while let r = w[cur...].range(of: "::") {
            parts.append(w[cur..<r.lowerBound])
            cur = r.upperBound
        }
        parts.append(w[cur...])
        return parts
    }

    private static func isIdent(_ w: Substring) -> Bool {
        guard let first = w.utf8.first, !isAsciiDigit(first) else { return false }
        return w.utf8.allSatisfy { isAsciiAlphanumeric($0) || $0 == UInt8(ascii: "_") || $0 == UInt8(ascii: "$") }
    }

    /// `lowerCamel`: two lower-case letters, then an upper-case one followed by a lower-case one.
    private static func isCamel(_ w: Substring) -> Bool {
        let b = Array(w.utf8)
        guard b.count >= 5, isAsciiLower(b[0]), isAsciiLower(b[1]) else { return false }
        for i in 0..<(b.count - 1) {
            if isAsciiUpper(b[i]) && isAsciiLower(b[i + 1]) { return true }
        }
        return false
    }

    private static func isSnake(_ w: Substring) -> Bool {
        let b = Array(w.utf8)
        guard b.count >= 3 else { return false }
        for i in 0..<(b.count - 2) {
            if isAsciiAlphanumeric(b[i]) && b[i + 1] == UInt8(ascii: "_") && isAsciiAlphanumeric(b[i + 2]) {
                return true
            }
        }
        return false
    }

    private static func isPath(_ w: Substring) -> Bool {
        let allowed = w.utf8.allSatisfy { b in
            isAsciiAlphanumeric(b) || b == UInt8(ascii: ".") || b == UInt8(ascii: "_") || b == UInt8(ascii: "-") ||
                b == UInt8(ascii: "/") || b == UInt8(ascii: "@") || b == UInt8(ascii: "~") || b == UInt8(ascii: "$") ||
                b == UInt8(ascii: "*")
        }
        if !allowed { return false }
        let file: Substring
        if let slash = w.lastIndex(of: "/") {
            file = w[w.index(after: slash)...]
        } else {
            file = w
        }
        var named = false
        if let dot = file.lastIndex(of: ".") {
            let stem = file[..<dot]
            let ext = file[file.index(after: dot)...]
            let lastStem: Substring
            if let prevDot = stem.lastIndex(of: ".") {
                lastStem = stem[stem.index(after: prevDot)...]
            } else {
                lastStem = stem
            }
            let stemOk = lastStem.utf8.count >= 2 || lastStem.hasPrefix("_") || lastStem.hasPrefix(".")
            let extOk = (1...6).contains(ext.utf8.count) && (ext.utf8.first.map(isAsciiAlphabetic) ?? false) && ext.utf8.allSatisfy(isAsciiAlphanumeric)
            named = stemOk && extOk
        }
        let slashes = w.utf8.filter { $0 == UInt8(ascii: "/") }.count
        let rooted = w.hasPrefix("/") || w.hasPrefix("~") || w.hasPrefix("@") || w.hasPrefix("./") || w.hasPrefix("../")
        return named || (slashes >= 2 && !w.contains("//")) || (rooted && slashes >= 1 && w.utf8.count > 2)
    }

    private static func trimWhitespace(_ s: Substring) -> Substring {
        var sub = s
        while let f = sub.unicodeScalars.first, f.properties.isWhitespace {
            sub = Substring(sub.unicodeScalars.dropFirst())
        }
        while let l = sub.unicodeScalars.last, l.properties.isWhitespace {
            sub = Substring(sub.unicodeScalars.dropLast())
        }
        return sub
    }

    private static func splitUnicodeWhitespace(_ s: Substring) -> [Substring] {
        var out: [Substring] = []
        var idx = s.startIndex
        var wordStart: String.Index? = nil
        while idx < s.endIndex {
            let isWS = s.unicodeScalars[idx].properties.isWhitespace
            if isWS {
                if let ws = wordStart {
                    out.append(s[ws..<idx])
                    wordStart = nil
                }
            } else if wordStart == nil {
                wordStart = idx
            }
            idx = s.unicodeScalars.index(after: idx)
        }
        if let ws = wordStart {
            out.append(s[ws..<s.endIndex])
        }
        return out
    }

    @inline(__always) private static func isAsciiUpper(_ b: UInt8) -> Bool { b >= 0x41 && b <= 0x5A }
    @inline(__always) private static func isAsciiLower(_ b: UInt8) -> Bool { b >= 0x61 && b <= 0x7A }
    @inline(__always) private static func isAsciiDigit(_ b: UInt8) -> Bool { b >= 0x30 && b <= 0x39 }
    @inline(__always) private static func isAsciiAlphabetic(_ b: UInt8) -> Bool { isAsciiUpper(b) || isAsciiLower(b) }
    @inline(__always) private static func isAsciiAlphanumeric(_ b: UInt8) -> Bool { isAsciiAlphabetic(b) || isAsciiDigit(b) }
}
