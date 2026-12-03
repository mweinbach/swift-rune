import Foundation
import Rune

// Code-editing key operations on `TextEdit`: tab indent/outdent and auto-indent on Enter
// (`crates/rune-kit/src/code_editor/edit.rs`, upstream `9c9667f5c`).

/// Indentation inserted by `Tab` and auto-indent, and removed by `Shift+Tab`
/// (`rune_kit::code_editor::IndentStyle`).
public enum IndentStyle: Sendable, Hashable {
    /// Insert up to `n` ASCII spaces (minimum 1; defaults to 4).
    case spaces(Int)
    /// Insert a literal tab character (`\t`), with `Shift+Tab` removing one tab or up to 4 spaces.
    case tabs

    /// `IndentStyle::default()`: `.spaces(4)`.
    public init() {
        self = .spaces(4)
    }

    /// The default indentation unit (`.spaces(4)`).
    public static let `default`: IndentStyle = .spaces(4)

    /// Column width of one indentation stop (clamped to at least 1).
    public var width: Int {
        switch self {
        case .spaces(let n): return n <= 0 ? 1 : n
        case .tabs: return 4
        }
    }

    /// One indentation unit as a string.
    public var unit: String {
        switch self {
        case .tabs: return "\t"
        case .spaces(let n): return String(repeating: " ", count: max(n, 1))
        }
    }
}

/// Editing behaviour flags applied by `CodeEditor`'s key handler (`edit.rs::EditOptions`).
internal struct CodeEditorEditOptions: Sendable, Equatable {
    var indent: IndentStyle
    var indentWithTab: Bool
    var autoIndent: Bool
    var autoClosePairs: Bool
}

// MARK: - TextEdit byte helpers (`TextEdit::{range, line_of_byte, line_range}` are not public in Swift)

extension TextEdit {
    /// `TextEdit::range()`: the ordered `(start, end)` UTF-8 selection bounds.
    internal var ceRange: (Int, Int) {
        (min(anchor, cursor), max(anchor, cursor))
    }

    /// `TextEdit::is_composing()`: an IME preedit is active.
    internal var ceIsComposing: Bool {
        if let preedit, !preedit.text.isEmpty { return true }
        return false
    }

    /// `TextEdit::line_of_byte`: zero-based logical line index containing `byte`.
    internal func ceLineOfByte(_ byte: Int) -> Int {
        CodeEditorBytes.lineOfByte(Array(text.utf8), byte)
    }

    /// `TextEdit::line_range`: UTF-8 range of logical line `line`, excluding its `\n`.
    internal func ceLineRange(_ line: Int) -> Range<Int> {
        CodeEditorBytes.lineRange(Array(text.utf8), line)
    }
}

/// Byte-slice helpers shared by the code editor files.
internal enum CodeEditorBytes {
    static func lineOfByte(_ bytes: [UInt8], _ byte: Int) -> Int {
        let end = min(max(0, byte), bytes.count)
        var count = 0
        var i = 0
        while i < end {
            if bytes[i] == 0x0A { count += 1 }
            i += 1
        }
        return count
    }

    static func lineRange(_ bytes: [UInt8], _ line: Int) -> Range<Int> {
        var cur = 0
        var lo = 0
        for (i, b) in bytes.enumerated() where b == 0x0A {
            if cur == line { return lo..<i }
            lo = i + 1
            cur += 1
        }
        if cur == line { return lo..<bytes.count }
        return bytes.count..<bytes.count
    }

    /// `text[range].split('\n')` as UTF-8 byte ranges (empty segments kept).
    static func splitLines(_ bytes: [UInt8], _ range: Range<Int>) -> [Range<Int>] {
        var out: [Range<Int>] = []
        var lo = range.lowerBound
        var i = range.lowerBound
        while i < range.upperBound {
            if bytes[i] == 0x0A {
                out.append(lo..<i)
                lo = i + 1
            }
            i += 1
        }
        out.append(lo..<range.upperBound)
        return out
    }

    static func string(_ bytes: [UInt8], _ range: Range<Int>) -> String {
        let lo = min(max(0, range.lowerBound), bytes.count)
        let hi = min(max(lo, range.upperBound), bytes.count)
        return String(decoding: bytes[lo..<hi], as: UTF8.self)
    }

    /// First Unicode scalar of `bytes[from...]` (`text[a..].chars().next()`).
    static func scalar(after from: Int, in bytes: [UInt8]) -> Unicode.Scalar? {
        guard from < bytes.count else { return nil }
        return string(bytes, from..<min(bytes.count, from + 4)).unicodeScalars.first
    }

    /// Last Unicode scalar of `bytes[..<upTo]` (`text[..a].chars().next_back()`).
    static func scalar(before upTo: Int, in bytes: [UInt8]) -> Unicode.Scalar? {
        guard upTo > 0, upTo <= bytes.count else { return nil }
        var start = upTo - 1
        while start > 0 && (bytes[start] & 0xC0) == 0x80 { start -= 1 }
        return string(bytes, start..<upTo).unicodeScalars.last
    }
}

// MARK: - Key handling

/// Handles code-editor keys (`Tab`, `Shift+Tab`, `Enter`, and opt-in auto-close pairs).
///
/// Returns `true` when the key was consumed. Never intercepts keys while an IME composition is
/// active or when command/control/alt modifiers are held (`edit.rs::handle_code_key`).
internal func codeEditorHandleKey(_ edit: inout TextEdit, _ ev: KeyEvent, _ opts: CodeEditorEditOptions) -> Bool {
    if edit.ceIsComposing || edit.isSecure {
        return false
    }
    let m = ev.mods
    if m.cmd || m.ctrl || m.alt || m.logo {
        return false
    }
    switch ev.key {
    case .tab where opts.indentWithTab:
        if m.shift {
            outdentSelection(&edit, opts.indent)
        } else {
            indentSelection(&edit, opts.indent)
        }
        return true
    case .enter where !m.shift:
        if opts.autoIndent {
            autoIndentEnter(&edit, opts.indent)
        } else {
            edit.insert("\n")
        }
        return true
    case .backspace where opts.autoClosePairs && !m.shift:
        return codeEditorHandleAutoCloseBackspace(&edit)
    case .text(let s) where opts.autoClosePairs:
        let scalars = Array(s.unicodeScalars)
        if scalars.count == 1 {
            return codeEditorHandleAutoCloseChar(&edit, scalars[0])
        }
        return false
    default:
        return false
    }
}

// MARK: - Indent / outdent / auto-indent

/// Indents the caret to the next tab stop (when empty) or indents every line touched by the
/// current selection. Wrapped in one undo group (`code_editor::indent_selection`).
@discardableResult
public func indentSelection(_ edit: inout TextEdit, _ style: IndentStyle) -> Bool {
    let (a, b) = edit.ceRange
    let bytes = Array(edit.text.utf8)
    if a == b {
        let insert = singleCaretIndent(bytes, a, style)
        edit.undoGroup { e in
            e.insert(insert)
        }
        return true
    }
    let forward = edit.cursor >= edit.anchor
    let firstLine = CodeEditorBytes.lineOfByte(bytes, a)
    let lastLine = selectionLastLine(bytes, a, b)
    let blockStart = CodeEditorBytes.lineRange(bytes, firstLine).lowerBound
    let blockEnd = CodeEditorBytes.lineRange(bytes, lastLine).upperBound
    let unit = style.unit
    let ulen = unit.utf8.count

    var out = ""
    out.reserveCapacity((blockEnd - blockStart) + (lastLine - firstLine + 1) * ulen)
    var newA = a
    var newB = b
    var offset = blockStart
    for (idx, lineRange) in CodeEditorBytes.splitLines(bytes, blockStart..<blockEnd).enumerated() {
        if idx > 0 {
            out.append("\n")
        }
        let lineStart = offset
        out.append(unit)
        out.append(CodeEditorBytes.string(bytes, lineRange))
        // Preserve a whole-line selection starting at column 0; shift interior starts with their text.
        if a > lineStart {
            newA += ulen
        }
        if b > lineStart || (firstLine == lastLine && b == lineStart) {
            newB += ulen
        }
        offset += lineRange.count + 1
    }

    edit.undoGroup { e in
        e.setSelection(anchor: blockStart, focus: blockEnd)
        e.insert(out)
        if forward {
            e.setSelection(anchor: newA, focus: newB)
        } else {
            e.setSelection(anchor: newB, focus: newA)
        }
    }
    return true
}

/// Outdents the active line (when selection is empty) or every line touched by the selection by
/// removing one leading tab or up to `style.width` leading spaces. Returns `true` if any byte
/// was removed (`code_editor::outdent_selection`).
@discardableResult
public func outdentSelection(_ edit: inout TextEdit, _ style: IndentStyle) -> Bool {
    let (a, b) = edit.ceRange
    let bytes = Array(edit.text.utf8)
    let forward = edit.cursor >= edit.anchor
    let firstLine = CodeEditorBytes.lineOfByte(bytes, a)
    let lastLine = selectionLastLine(bytes, a, b)
    let blockStart = CodeEditorBytes.lineRange(bytes, firstLine).lowerBound
    let blockEnd = CodeEditorBytes.lineRange(bytes, lastLine).upperBound
    let maxSpaces = style.width

    var out = ""
    out.reserveCapacity(blockEnd - blockStart)
    var newA = a
    var newB = b
    var totalRemoved = 0
    var offset = blockStart
    for (idx, lineRange) in CodeEditorBytes.splitLines(bytes, blockStart..<blockEnd).enumerated() {
        if idx > 0 {
            out.append("\n")
        }
        let lineStart = offset
        let lineBytes = Array(bytes[lineRange])
        let rm = leadingOutdentBytes(lineBytes, maxSpaces)
        out.append(String(decoding: lineBytes[rm...], as: UTF8.self))
        if rm > 0 {
            if a > lineStart {
                newA -= min(rm, a - lineStart)
            }
            if b > lineStart {
                newB -= min(rm, b - lineStart)
            }
            totalRemoved += rm
        }
        offset += lineBytes.count + 1
    }

    if totalRemoved == 0 {
        return false
    }
    edit.undoGroup { e in
        e.setSelection(anchor: blockStart, focus: blockEnd)
        e.insert(out)
        if forward {
            e.setSelection(anchor: newA, focus: newB)
        } else {
            e.setSelection(anchor: newB, focus: newA)
        }
    }
    return true
}

/// Inserts a newline preserving the current line's leading whitespace, adding one indent level
/// after an opening delimiter (`{`, `(`, `[`, `:`), and splitting an adjacent bracket pair
/// (`{|}`, `[|]`, `(|)`) onto its own indented line (`code_editor::auto_indent_enter`).
public func autoIndentEnter(_ edit: inout TextEdit, _ style: IndentStyle) {
    let (a, b) = edit.ceRange
    let bytes = Array(edit.text.utf8)
    let lineStart = CodeEditorBytes.lineRange(bytes, CodeEditorBytes.lineOfByte(bytes, a)).lowerBound
    let prefix = CodeEditorBytes.string(bytes, lineStart..<a)
    let indent = String(prefix.unicodeScalars.prefix { $0 == " " || $0 == "\t" })
    let beforeLast = prefix.unicodeScalars.reversed().first { $0 != " " && $0 != "\t" }
    let afterLineEnd = CodeEditorBytes.lineRange(bytes, CodeEditorBytes.lineOfByte(bytes, b)).upperBound
    let after = CodeEditorBytes.string(bytes, b..<max(b, afterLineEnd))
    let afterFirst = after.unicodeScalars.first { $0 != " " && $0 != "\t" }

    let unit = style.unit
    let splitsPair: Bool = {
        switch (beforeLast, afterFirst) {
        case ("{"?, "}"?), ("["?, "]"?), ("("?, ")"?): return true
        default: return false
        }
    }()
    let opensBlock: Bool = {
        switch beforeLast {
        case "{"?, "("?, "["?, ":"?: return true
        default: return false
        }
    }()

    if splitsPair {
        let insert = "\n\(indent)\(unit)\n\(indent)"
        let caret = a + 1 + indent.utf8.count + unit.utf8.count
        edit.undoGroup { e in
            e.insert(insert)
            e.setCaret(caret)
        }
    } else if opensBlock {
        let insert = "\n\(indent)\(unit)"
        edit.undoGroup { e in
            e.insert(insert)
        }
    } else {
        let insert = "\n\(indent)"
        edit.undoGroup { e in
            e.insert(insert)
        }
    }
}

private func singleCaretIndent(_ bytes: [UInt8], _ caret: Int, _ style: IndentStyle) -> String {
    switch style {
    case .tabs:
        return "\t"
    case .spaces(let raw):
        let tabW = max(raw, 1)
        let end = min(max(0, caret), bytes.count)
        var lineStart = 0
        var i = end
        while i > 0 {
            if bytes[i - 1] == 0x0A { lineStart = i; break }
            i -= 1
        }
        var col = 0
        for c in CodeEditorBytes.string(bytes, lineStart..<end).unicodeScalars {
            if c == "\t" {
                col += tabW - (col % tabW)
            } else {
                col += 1
            }
        }
        let spaces = tabW - (col % tabW)
        return IndentStyle.spaces(spaces).unit
    }
}

private func selectionLastLine(_ bytes: [UInt8], _ a: Int, _ b: Int) -> Int {
    let end = (b > a && b - 1 < bytes.count && bytes[b - 1] == 0x0A) ? b - 1 : b
    return CodeEditorBytes.lineOfByte(bytes, end)
}

private func leadingOutdentBytes(_ line: [UInt8], _ maxSpaces: Int) -> Int {
    if line.first == 0x09 {
        return 1
    }
    var n = 0
    for b in line.prefix(maxSpaces) {
        guard b == 0x20 else { break }
        n += 1
    }
    return n
}
