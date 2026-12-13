import Rune

/// A side and line scoped to one document in the comparison.
public struct DiffCursor: Sendable, Hashable {
    public var file: Int
    public var at: DiffLineRef

    public init(file: Int = 0, at: DiffLineRef) {
        self.file = file
        self.at = at
    }

    public init(file: Int = 0, side: DiffSide, line: UInt32) {
        self.init(file: file, at: DiffLineRef(side: side, line: line))
    }
}

public enum DiffAction: Sendable, Equatable {
    case ignored
    case handled
    case select(DiffLineRange?)
    case comment(DiffLineRange)
}

extension DiffState {
    public var cursor: DiffCursor? {
        guard let storedCursor, validCursor(storedCursor) else { return nil }
        return storedCursor
    }

    public mutating func setCursor(_ position: DiffCursor?) {
        guard let position, validCursor(position) else {
            storedCursor = nil
            return
        }
        storedCursor = position
        cursorSide = position.at.side
    }

    private func validCursor(_ point: DiffCursor) -> Bool {
        guard rowOfLine(file: point.file, side: point.at.side, line: point.at.line) != nil else { return false }
        return singleColumn(file: point.file).map { $0 == point.at.side } ?? true
    }

    var cursorRow: Int? {
        guard let cursor else { return nil }
        return rowOfLine(file: cursor.file, side: cursor.at.side, line: cursor.at.line)
    }

    /// Key of the actual Swift element carrying the row's accessible label.
    /// Each split code pane has its own identity.
    public func cursorKey(keyPrefix: String = "diff") -> String? {
        guard let cursor, let row = cursorRow else { return nil }
        let prefix = cursor.file == 0 ? keyPrefix : "\(keyPrefix)-f\(cursor.file)"
        let local = row - rowIndex.sections[cursor.file].first - 1
        guard mode == .split else { return "\(prefix)-row-\(local)" }
        let suffix = cursor.at.side == .old ? "o" : "n"
        let kind: String
        switch rowIndex.sections[cursor.file].rows[local] {
        case .splitPair: kind = "s"
        case .splitOnly(let line):
            switch line.kind {
            case .context: kind = "c"
            case .addition: kind = "a"
            case .deletion: kind = "d"
            }
        default: return nil
        }
        return "\(prefix)-\(kind)\(suffix)-\(local)-pane"
    }

    private func position(on row: Int, preferred: DiffSide) -> DiffCursor? {
        guard let meta = rowMeta(row), meta.kind == .line else { return nil }
        func point(_ side: DiffSide) -> DiffCursor? {
            (side == .new ? meta.newLine : meta.oldLine).map { DiffCursor(file: meta.file, side: side, line: $0) }
        }
        if let only = singleColumn(file: meta.file) { return point(only) }
        let first: DiffSide = mode == .split ? preferred : .new
        return point(first) ?? point(first == .old ? .new : .old)
    }

    private func firstLine(atOrAfter row: Int) -> Int? {
        let count = rowCount
        return (min(max(row, 0), count)..<count).first { rowMeta($0)?.kind == .line }
    }

    private func lastLine(atOrBefore row: Int) -> Int? {
        let limit = min(rowCount, max(0, row + 1))
        return (0..<limit).last { rowMeta($0)?.kind == .line }
    }

    private func stepping(_ distance: Int) -> Int? {
        guard var row = cursorRow else {
            let start = navigationPosition()
            return (distance < 0 ? lastLine(atOrBefore: start) : firstLine(atOrAfter: start)) ?? firstLine(atOrAfter: 0)
        }
        for _ in 0..<abs(distance) {
            let target = distance < 0 ? lastLine(atOrBefore: row - 1) : firstLine(atOrAfter: row + 1)
            guard let target else { break }
            row = target
        }
        return row
    }

    private var pageStep: Int {
        guard !visibleRows.isEmpty else { return 20 }
        let layout = rowIndex
        let visible = visibleEntries(in: layout)
        let lines = visible.count { layout.codeRow(for: $0) != nil }
        return max(1, lines - 1)
    }

    private mutating func moveCursor(_ row: Int?, extend: Bool, keyPrefix: String, tx: inout Tx) -> DiffAction {
        guard let row, let next = position(on: row, preferred: cursorSide) else { return .ignored }
        let previous = cursor
        storedCursor = next
        if visibleRows.isEmpty {
            visibleFile = next.file
            navigationRow = row
        }
        if !visibleRows.isEmpty && row < navigationPosition() {
            reveal(row, belowHeader: true, keyPrefix: keyPrefix, tx: &tx)
        } else if reachesVisibleBottom(row) {
            tx.scrollIntoView("\(keyPrefix)-\(rowIndex.entries[row].key)")
        }
        guard extend else { return .handled }
        let before = selectedRange
        let anchor: DiffLineRef
        if let previous, previous.file == next.file {
            if let before, before.file == next.file, before.end == previous.at { anchor = before.start }
            else { anchor = previous.at }
        } else {
            anchor = next.at
        }
        let selection = DiffLineRange(file: next.file, start: anchor, end: next.at)
        setSelection(selection)
        return before == selection ? .handled : .select(selection)
    }

    private mutating func switchSide(_ side: DiffSide) -> DiffAction {
        guard mode == .split, let cursor, side != cursor.at.side, singleColumn(file: cursor.file) == nil,
              let row = cursorRow, let next = position(on: row, preferred: side), next.at.side == side else { return .ignored }
        setCursor(next)
        return .handled
    }

    private mutating func jump(file: Bool, forward: Bool, keyPrefix: String, tx: inout Tx) -> DiffAction {
        let moved = file ? nextFile(forward: forward, keyPrefix: keyPrefix, tx: &tx)
            : nextHunk(forward: forward, keyPrefix: keyPrefix, tx: &tx)
        guard moved else { return .ignored }
        if cursor != nil, let navigationRow, let row = firstLine(atOrAfter: navigationRow),
           let next = position(on: row, preferred: cursorSide), !file || next.file == visibleFile {
            storedCursor = next
        }
        return .handled
    }

    func commentRange(for point: DiffCursor) -> DiffLineRange {
        if let selectedRange, selectedRange.file == point.file, contains(selectedRange, at: point.at) {
            return selectedRange
        }
        return .line(point.at, file: point.file)
    }

    func allowsNavigation(_ tx: Tx, keyPrefix: String) -> Bool {
        guard !tx.textFocused() else { return false }
        guard tx.focused() != nil, !tx.keyOnFocused() else { return true }
        guard tx.focusWithin(keyPrefix) else { return false }
        for note in annotations {
            let file = note.file == 0 ? keyPrefix : "\(keyPrefix)-f\(note.file)"
            if tx.focusWithin("\(file)-note-\(note.id)") { return false }
        }
        return true
    }

    /// Dispatch a focus-scoped keyboard action without assuming a particular view.
    public mutating func handleKey(_ event: KeyEvent, keyPrefix: String = "diff", tx: inout Tx) -> DiffAction {
        let mods = event.mods
        switch event.key {
        case .command("c") where mods.primaryAlone, .text("c") where mods.primaryCommand && mods.primaryAlone:
            guard let text = selectedText() else { return .ignored }
            tx.copyText(text)
            return .handled
        default: break
        }
        guard !mods.cmd, !mods.ctrl, !mods.alt, !mods.logo, allowsNavigation(tx, keyPrefix: keyPrefix) else { return .ignored }
        let activate = tx.focused() == nil || tx.keyOnFocused()
        let target: Int?
        switch event.key {
        case .arrowDown: target = stepping(1)
        case .arrowUp: target = stepping(-1)
        case .pageDown: target = stepping(pageStep)
        case .pageUp: target = stepping(-pageStep)
        case .home: target = firstLine(atOrAfter: 0)
        case .end: target = lastLine(atOrBefore: rowCount - 1)
        case .arrowLeft where !mods.shift: return switchSide(.old)
        case .arrowRight where !mods.shift: return switchSide(.new)
        case .text("j") where !mods.shift: return jump(file: false, forward: true, keyPrefix: keyPrefix, tx: &tx)
        case .text("k") where !mods.shift: return jump(file: false, forward: false, keyPrefix: keyPrefix, tx: &tx)
        case .text("]") where !mods.shift: return jump(file: true, forward: true, keyPrefix: keyPrefix, tx: &tx)
        case .text("[") where !mods.shift: return jump(file: true, forward: false, keyPrefix: keyPrefix, tx: &tx)
        case .text(" ") where !mods.shift && activate:
            guard let cursor else { return .ignored }
            let single = DiffLineRange.line(cursor.at, file: cursor.file)
            let next = selectedRange == single ? nil : single
            setSelection(next)
            return .select(next)
        case .enter where !mods.shift && activate:
            guard let cursor else { return .ignored }
            return .comment(commentRange(for: cursor))
        case .escape where !mods.shift && selectedRange != nil:
            setSelection(nil)
            return .select(nil)
        default: return .ignored
        }
        return moveCursor(target, extend: mods.shift, keyPrefix: keyPrefix, tx: &tx)
    }
}
