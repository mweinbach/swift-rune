#if !RuneKitCoreOnly || RuneKitCodeEditor
import Foundation
import Rune

// Matching-bracket lookup and opt-in bracket/quote auto-closing for `CodeEditor`
// (`crates/rune-kit/src/code_editor/brackets.rs`, upstream `9c9667f5c`).

extension CodeEditorBrackets {
    /// Maximum bytes scanned in one direction when searching for a matching bracket.
    static let maxScan: Int = 64 * 1024
}

/// Finds the matching `()`, `[]`, or `{}` bracket pair at or immediately before `caret`
/// (`code_editor::match_bracket` / `brackets::find_matching_bracket`).
///
/// Returns `(open, close)` with `open < close` as UTF-8 byte offsets of the two single-byte ASCII
/// delimiters, or `nil` if the caret is not adjacent to a matched pair.
public func matchBracket(_ text: String, _ caret: Int) -> (Int, Int)? {
    CodeEditorBrackets.findMatchingBracket(Array(text.utf8), caret)
}

internal enum CodeEditorBrackets {
    static func findMatchingBracket(_ bytes: [UInt8], _ rawCaret: Int) -> (Int, Int)? {
        let caret = min(max(0, rawCaret), bytes.count)
        // Prefer the delimiter directly under/after the caret; fall back to the one just before it.
        var candidates: [Int] = [caret]
        if caret > 0 { candidates.append(caret - 1) }
        for pos in candidates {
            guard pos < bytes.count else { continue }
            let b = bytes[pos]
            if let close = openerToCloser(b) {
                if let other = scanForward(bytes, pos, b, close) {
                    return (pos, other)
                }
            } else if let open = closerToOpener(b), let other = scanBackward(bytes, pos, open, b) {
                return (other, pos)
            }
        }
        return nil
    }

    private static func openerToCloser(_ b: UInt8) -> UInt8? {
        switch b {
        case UInt8(ascii: "("): return UInt8(ascii: ")")
        case UInt8(ascii: "["): return UInt8(ascii: "]")
        case UInt8(ascii: "{"): return UInt8(ascii: "}")
        default: return nil
        }
    }

    private static func closerToOpener(_ b: UInt8) -> UInt8? {
        switch b {
        case UInt8(ascii: ")"): return UInt8(ascii: "(")
        case UInt8(ascii: "]"): return UInt8(ascii: "[")
        case UInt8(ascii: "}"): return UInt8(ascii: "{")
        default: return nil
        }
    }

    private static let backslash = UInt8(ascii: "\\")
    private static let dquote = UInt8(ascii: "\"")
    private static let squote = UInt8(ascii: "'")
    private static let backtick = UInt8(ascii: "`")
    private static let newline = UInt8(ascii: "\n")

    private static func scanForward(_ bytes: [UInt8], _ start: Int, _ open: UInt8, _ close: UInt8) -> Int? {
        let limit = min(start + maxScan, bytes.count)
        var depth = 1
        var i = start + 1
        var inQuote: UInt8? = nil
        while i < limit {
            let b = bytes[i]
            if let q = inQuote {
                if b == backslash {
                    i += 2
                    continue
                }
                if b == q {
                    inQuote = nil
                }
                i += 1
                continue
            }
            if b == dquote || b == backtick {
                inQuote = b
            } else if b == squote {
                // Skip short char literals ('x', '\n') without tripping on Rust lifetimes ('a).
                if let end = shortCharLiteralEnd(bytes, i) {
                    i = end
                    continue
                }
            } else if b == open {
                depth += 1
            } else if b == close {
                depth -= 1
                if depth == 0 {
                    return i
                }
            }
            i += 1
        }
        return nil
    }

    private static func scanBackward(_ bytes: [UInt8], _ start: Int, _ open: UInt8, _ close: UInt8) -> Int? {
        let floor = max(0, start - maxScan)
        var depth = 1
        var i = start
        var inQuote: UInt8? = nil
        while i > floor {
            i -= 1
            let b = bytes[i]
            if let q = inQuote {
                if b == q && !isEscaped(bytes, i) {
                    inQuote = nil
                }
                continue
            }
            if (b == dquote || b == backtick) && !isEscaped(bytes, i) {
                inQuote = b
            } else if b == squote && !isEscaped(bytes, i) {
                if let litStart = shortCharLiteralStart(bytes, i) {
                    i = litStart
                }
            } else if b == close {
                depth += 1
            } else if b == open {
                depth -= 1
                if depth == 0 {
                    return i
                }
            }
        }
        return nil
    }

    private static func isEscaped(_ bytes: [UInt8], _ pos: Int) -> Bool {
        var backslashes = 0
        var i = pos
        while i > 0 && bytes[i - 1] == backslash {
            backslashes += 1
            i -= 1
        }
        return backslashes % 2 == 1
    }

    private static func at(_ bytes: [UInt8], _ i: Int) -> UInt8? {
        i >= 0 && i < bytes.count ? bytes[i] : nil
    }

    /// If `bytes[pos]` opens a 1-char or escaped char literal like `'a'` or `'\n'`, returns the byte
    /// index right after the closing `'`.
    private static func shortCharLiteralEnd(_ bytes: [UInt8], _ pos: Int) -> Int? {
        if at(bytes, pos + 1) == backslash {
            if at(bytes, pos + 3) == squote {
                return pos + 4
            }
        } else if let b = at(bytes, pos + 1), b != squote, b != newline, at(bytes, pos + 2) == squote {
            return pos + 3
        }
        return nil
    }

    /// If `bytes[pos]` closes a 1-char or escaped char literal, returns the index of the opening `'`.
    private static func shortCharLiteralStart(_ bytes: [UInt8], _ pos: Int) -> Int? {
        if pos >= 3 && bytes[pos - 2] == backslash && bytes[pos - 3] == squote && !isEscaped(bytes, pos - 3) {
            return pos - 3
        }
        if pos >= 2 && bytes[pos - 1] != squote && bytes[pos - 1] != newline && bytes[pos - 2] == squote {
            return pos - 2
        }
        return nil
    }

    static func pairCloser(_ open: Unicode.Scalar) -> Unicode.Scalar? {
        switch open {
        case "(": return ")"
        case "[": return "]"
        case "{": return "}"
        case "\"": return "\""
        case "'": return "'"
        case "`": return "`"
        default: return nil
        }
    }

    static func isClosingBracket(_ ch: Unicode.Scalar) -> Bool {
        ch == ")" || ch == "]" || ch == "}"
    }

    static func isQuote(_ ch: Unicode.Scalar) -> Bool {
        ch == "\"" || ch == "'" || ch == "`"
    }

    /// Rust `char::is_alphanumeric`: Alphabetic or a numeric general category.
    static func isAlphanumeric(_ ch: Unicode.Scalar) -> Bool {
        ch.properties.isAlphabetic || ch.properties.numericType != nil
    }
}

/// Handles opt-in bracket and quote auto-closing, selection wrapping, and closer overtype.
/// Returns `true` if the keystroke was handled (`brackets::handle_auto_close_char`).
internal func codeEditorHandleAutoCloseChar(_ edit: inout TextEdit, _ ch: Unicode.Scalar) -> Bool {
    let (a, b) = edit.ceRange
    let bytes = Array(edit.text.utf8)
    let chLen = String(ch).utf8.count

    // Non-empty selection: wrap with opening + closing pair and keep selection inside.
    if a < b {
        guard let close = CodeEditorBrackets.pairCloser(ch) else { return false }
        let selected = CodeEditorBytes.string(bytes, a..<b)
        let wrapped = "\(String(ch))\(selected)\(String(close))"
        edit.undoGroup { e in
            e.insert(wrapped)
            e.setSelection(anchor: a + chLen, focus: b + chLen)
        }
        return true
    }

    let nextCh = CodeEditorBytes.scalar(after: a, in: bytes)
    let prevCh = CodeEditorBytes.scalar(before: a, in: bytes)

    // Overtype an existing closing bracket or matching quote directly ahead of the caret.
    if (CodeEditorBrackets.isClosingBracket(ch) || CodeEditorBrackets.isQuote(ch)) && nextCh == ch {
        edit.setCaret(a + chLen)
        return true
    }

    guard let close = CodeEditorBrackets.pairCloser(ch) else { return false }

    // Avoid auto-closing quotes when typing apostrophes/lifetimes or directly before an identifier.
    if CodeEditorBrackets.isQuote(ch) {
        if let p = prevCh, CodeEditorBrackets.isAlphanumeric(p) || p == "_" || p == ch {
            return false
        }
        if let n = nextCh, CodeEditorBrackets.isAlphanumeric(n) || n == "_" {
            return false
        }
    } else if let n = nextCh, !n.properties.isWhitespace,
              !(n == ")" || n == "]" || n == "}" || n == "," || n == ";" || n == ":") {
        return false
    }

    let pair = "\(String(ch))\(String(close))"
    let caret = a + chLen
    edit.undoGroup { e in
        e.insert(pair)
        e.setCaret(caret)
    }
    return true
}

/// Deletes both halves of an empty matching pair (`()`, `[]`, `{}`, `""`, `''`, backticks) on
/// Backspace when opt-in auto-close is active (`brackets::handle_auto_close_backspace`).
internal func codeEditorHandleAutoCloseBackspace(_ edit: inout TextEdit) -> Bool {
    let (a, b) = edit.ceRange
    if a != b || a == 0 {
        return false
    }
    let bytes = Array(edit.text.utf8)
    guard let prev = CodeEditorBytes.scalar(before: a, in: bytes) else { return false }
    guard let next = CodeEditorBytes.scalar(after: a, in: bytes) else { return false }
    if CodeEditorBrackets.pairCloser(prev) != next {
        return false
    }
    let start = a - String(prev).utf8.count
    let end = a + String(next).utf8.count
    edit.undoGroup { e in
        e.setSelection(anchor: start, focus: end)
        e.insert("")
    }
    return true
}
#endif
