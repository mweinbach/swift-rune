import Rune

/// A single, optional text field follows the active line. File-level history
/// spans line breaks, joins and pastes, independent of field remounts.
struct DiffEditing: Sendable, Equatable {
    enum Keyed { case pass, kept, moved, changed, done }

    private struct Snapshot: Sendable, Equatable {
        var lines: [String]
        var line: Int
        var caret: Int
    }

    private(set) var file: Int
    private var oldPath: String?
    private let newPath: String
    private var similarity: UInt8?
    private var oldMode: String?
    private var newMode: String?
    private var old: String
    private var initialNew: String
    private var lines: [String]
    private let eol: String
    private let finalEOL: Bool
    private(set) var line = 1
    var field = TextEdit()
    private var goal: Int?
    private var typing: Int?
    private var undo: [Snapshot] = []
    private var redo: [Snapshot] = []
    private let indent: String
    let options: DiffOptions

    init?(file: Int, diff: FileDiff, line: Int, options: DiffOptions) {
        guard Self.canEdit(diff), let old = diff.text(.old), let new = diff.text(.new) else { return nil }
        self.file = file
        self.oldPath = diff.status == .added || diff.oldPath == "/dev/null" ? nil : diff.oldPath
        newPath = diff.newPath
        similarity = diff.similarity
        oldMode = diff.oldMode
        newMode = diff.newMode
        self.old = old
        initialNew = new
        finalEOL = new.utf8.last == 10
        eol = new.contains("\r\n") ? "\r\n" : "\n"
        lines = Self.split(new, finalEOL: finalEOL)
        indent = Self.indentUnit(lines)
        self.options = options
        go(line, caret: 0)
    }

    static func canEdit(_ diff: FileDiff) -> Bool {
        diff.backing == .sourceBacked && !diff.isBinary && diff.status != .deleted &&
            !diff.newPath.isEmpty && diff.newPath != "/dev/null" && diff.soleSide != .old
    }

    func textAt(_ number: Int) -> String { lines[number - 1] }
    var lineCount: Int { lines.count }
    var text: String { lines.joined(separator: eol) + (finalEOL ? eol : "") }
    private var current: String { lines[line - 1] }

    func diff(restoring: Bool = false) -> FileDiff {
        var result = FileDiff.betweenWith(oldPath: oldPath, newPath: newPath, old: old,
                                          new: restoring ? initialNew : text, options: options)
        result.similarity = similarity
        result.oldMode = oldMode
        result.newMode = newMode
        return result
    }

    /// A refresh may reorder files or advance the base version. Keep the
    /// selection and history only if it still represents the same new text.
    mutating func carry(file: Int, diff: FileDiff) -> Bool {
        guard !diff.isBinary, diff.status != .deleted, diff.newPath.utf8.elementsEqual(newPath.utf8),
              let old = diff.text(.old), let new = diff.text(.new),
              (new.utf8.last == 10) == finalEOL,
              Self.split(new, finalEOL: finalEOL).elementsEqual(lines, by: { $0.utf8.elementsEqual($1.utf8) }) else { return false }
        self.file = file
        self.oldPath = diff.status == .added || diff.oldPath == "/dev/null" ? nil : diff.oldPath
        similarity = diff.similarity
        oldMode = diff.oldMode
        newMode = diff.newMode
        self.old = old
        initialNew = new
        return true
    }

    private mutating func go(_ target: Int, caret: Int) {
        line = min(max(target, 1), lines.count)
        field = TextEdit(current, multiline: false)
        field.setCaret(Self.floorByte(current, caret))
        field.focused = true
    }

    mutating func place(line: Int, column: Float) {
        let target = min(max(line, 1), lines.count)
        var byte = 0
        var col = 0
        if column.isFinite && column > 0 {
            for scalar in lines[target - 1].unicodeScalars {
                let width = scalar == "\t" ? 4 - col % 4 : 1
                if column < Float(col) + Float(width) * 0.5 { break }
                col += width
                byte += scalar.utf8.count
            }
        }
        typing = nil
        goal = nil
        go(target, caret: byte)
    }

    mutating func sync() -> Bool {
        let text = field.text
        goal = nil
        if !text.utf8.contains(where: { $0 == 10 || $0 == 13 }) {
            if text.utf8.elementsEqual(current.utf8) { return false }
            record(typing: true)
            lines[line - 1] = text
        } else {
            record(typing: false)
            replaceLine(text, caret: field.cursor)
        }
        return true
    }

    mutating func paste(_ text: String) -> Bool {
        guard text.utf8.contains(where: { $0 == 10 || $0 == 13 || $0 == 9 }) else { return false }
        record(typing: false)
        let (head, tail) = sides()
        replaceLine(head + text + tail, caret: head.utf8.count + text.utf8.count)
        return true
    }

    private func sides() -> (String, String) {
        let selection = field.selectedUTF8Range
        let before = Self.floorByte(current, selection.lowerBound)
        let after = Self.floorByte(current, selection.upperBound)
        return (String(decoding: current.utf8.prefix(before), as: UTF8.self),
                String(decoding: current.utf8.dropFirst(after), as: UTF8.self))
    }

    private mutating func replaceLine(_ text: String, caret: Int) {
        var down = 0
        var at = 0
        for byte in text.utf8.prefix(Self.floorByte(text, caret)) {
            if byte == 10 { down += 1; at = 0 } else { at += 1 }
        }
        lines.replaceSubrange(line - 1..<line, with: Self.split(text, finalEOL: false))
        typing = nil
        go(line + down, caret: at)
    }

    mutating func key(_ event: KeyEvent) -> Keyed {
        guard !field.isComposing else { return .pass }
        let mods = event.mods
        let range = field.selectedUTF8Range
        let atStart = range.isEmpty && range.lowerBound == 0
        let atEnd = range.isEmpty && range.upperBound == current.utf8.count
        let plain = !mods.cmd && !mods.ctrl && !mods.alt && !mods.logo
        if event.key != .arrowUp && event.key != .arrowDown { goal = nil }
        if event.key == .escape { return .done }
        if event.isCommand("z"), event.isCommandChord || event.key == .command("z") {
            if mods.shift {
                guard let next = redo.popLast() else { return .kept }
                undo.append(snapshot)
                restore(next)
            } else {
                guard let previous = undo.popLast() else { return .kept }
                redo.append(snapshot)
                restore(previous)
            }
            return .changed
        }
        switch event.key {
        case .arrowUp, .arrowDown:
            guard !mods.shift && !mods.alt && !mods.ctrl else { return .pass }
            let up = event.key == .arrowUp
            let target = up ? (mods.cmd ? 1 : max(1, line - 1)) : (mods.cmd ? lineCount : min(lineCount, line + 1))
            return vertical(to: target, up: up)
        case .home, .end:
            guard mods.ctrl && !mods.shift && !mods.alt && !mods.cmd else { return .pass }
            return event.key == .home ? vertical(to: 1, up: true) : vertical(to: lineCount, up: false)
        case .arrowLeft where atStart && plain && !mods.shift && line > 1:
            typing = nil
            go(line - 1, caret: lines[line - 2].utf8.count)
            return .moved
        case .arrowRight where atEnd && plain && !mods.shift && line < lineCount:
            typing = nil
            go(line + 1, caret: 0)
            return .moved
        case .enter where !mods.cmd && !mods.ctrl:
            record(typing: false)
            let (head, tail) = sides()
            let lead = current.prefix(while: { $0 == " " || $0 == "\t" })
            let keep = head.utf8.count > lead.utf8.count
            lines[line - 1] = head
            let next = keep ? String(lead + tail.drop(while: { $0 == " " || $0 == "\t" })) : tail
            lines.insert(next, at: line)
            go(line + 1, caret: keep ? lead.utf8.count : 0)
            return .changed
        case .backspace where atStart && plain && line > 1:
            return join(line - 1)
        case .delete where atEnd && plain && line < lineCount:
            return join(line)
        case .tab where plain:
            if mods.shift { return outdent() }
            record(typing: false)
            let (head, tail) = sides()
            lines[line - 1] = head + indent + tail
            go(line, caret: head.utf8.count + indent.utf8.count)
            return .changed
        default: return .pass
        }
    }

    private mutating func vertical(to target: Int, up: Bool) -> Keyed {
        if target == line {
            field.setCaret(up ? 0 : current.utf8.count)
            return .kept
        }
        let column = goal ?? current.utf8.prefix(Self.floorByte(current, field.cursor)).reduce(0) {
            $0 + (($1 & 0xc0) == 0x80 ? 0 : 1)
        }
        typing = nil
        let byte = lines[target - 1].unicodeScalars.prefix(column).reduce(0) { $0 + $1.utf8.count }
        go(target, caret: byte)
        goal = column
        return .moved
    }

    private mutating func join(_ first: Int) -> Keyed {
        record(typing: false)
        let suffix = lines.remove(at: first)
        let end = lines[first - 1].utf8.count
        lines[first - 1] += suffix
        go(first, caret: end)
        return .changed
    }

    private mutating func outdent() -> Keyed {
        let step = indent == "\t" ? 4 : indent.utf8.count
        let count = current.utf8.first == 9 ? 1 : current.utf8.prefix(step).prefix(while: { $0 == 32 }).count
        if count == 0 { return .kept }
        record(typing: false)
        let caret = max(0, field.cursor - count)
        lines[line - 1] = String(decoding: current.utf8.dropFirst(count), as: UTF8.self)
        go(line, caret: caret)
        return .changed
    }

    private var snapshot: Snapshot {
        Snapshot(lines: lines, line: line, caret: Self.floorByte(current, field.cursor))
    }

    private mutating func record(typing: Bool) {
        if typing && self.typing == line { return }
        undo.append(snapshot)
        if undo.count > 200 { undo.removeFirst() }
        redo.removeAll(keepingCapacity: true)
        self.typing = typing ? line : nil
    }

    private mutating func restore(_ snapshot: Snapshot) {
        lines = snapshot.lines
        typing = nil
        goal = nil
        go(snapshot.line, caret: snapshot.caret)
    }

    private static func split(_ text: String, finalEOL: Bool) -> [String] {
        let bytes = text.utf8.dropLast(finalEOL ? 1 : 0)
        return bytes.split(separator: 10, omittingEmptySubsequences: false).map {
            String(decoding: $0.dropLast($0.last == 13 ? 1 : 0), as: UTF8.self)
        }
    }

    private static func indentUnit(_ lines: [String]) -> String {
        var tabs = 0, spaced = 0, step: Int?
        for line in lines {
            if line.utf8.first == 9 { tabs += 1; continue }
            let spaces = line.utf8.prefix(while: { $0 == 32 }).count
            if spaces > 0 && spaces < line.utf8.count {
                spaced += 1
                step = min(step ?? 8, spaces)
            }
        }
        return tabs > spaced ? "\t" : String(repeating: " ", count: max(2, step ?? 4))
    }

    private static func floorByte(_ text: String, _ requested: Int) -> Int {
        let bytes = text.utf8
        var position = min(max(requested, 0), bytes.count)
        while position > 0 && position < bytes.count && (bytes[bytes.index(bytes.startIndex, offsetBy: position)] & 0xc0) == 0x80 {
            position -= 1
        }
        return position
    }
}
