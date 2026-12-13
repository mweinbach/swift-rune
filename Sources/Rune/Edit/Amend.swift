/// UTF-8 differences are measured on scalar boundaries. Positions in the
/// replacement retain their scalar ordinal, including after case conversion.
private struct EditAmendment {
    let previous: String
    let updated: String
    let start: Int
    let end: Int
    let length: Int

    init(from previous: String, to updated: String) {
        self.previous = previous
        self.updated = updated
        let (start, removed, inserted) = HistoryText.diff(previous, updated)
        self.start = start
        self.end = start + removed
        length = inserted
    }

    func offset(_ byte: Int) -> Int {
        let source = previous.utf8
        var pos = min(max(byte, 0), source.count)
        while pos > 0 && !HistoryText.isBoundary(previous, pos) { pos -= 1 }
        if pos <= start { return pos }
        if pos >= end { return pos - (end - start) + length }
        let a = source.index(source.startIndex, offsetBy: start)
        let b = source.index(a, offsetBy: pos - start)
        let count = previous.unicodeScalars.distance(from: a, to: b)
        let lo = updated.utf8.index(updated.utf8.startIndex, offsetBy: start)
        let hi = updated.utf8.index(lo, offsetBy: length)
        guard let index = updated.unicodeScalars.index(lo, offsetBy: count, limitedBy: hi) else { return start + length }
        return updated.utf8.distance(from: updated.utf8.startIndex, to: index)
    }

    func range(_ span: Range<Int>, atomic: Bool = false) -> Range<Int>? {
        if span.upperBound <= start { return span }
        if span.lowerBound >= end {
            let shift = length - (end - start)
            return (span.lowerBound + shift)..<(span.upperBound + shift)
        }
        if atomic { return nil }
        let a = offset(span.lowerBound), b = offset(span.upperBound)
        return a < b ? a..<b : nil
    }

    func adjustLines(_ edit: inout TextEdit) {
        let bytes = previous.utf8, next = updated.utf8
        let a = bytes.index(bytes.startIndex, offsetBy: start)
        let b = bytes.index(bytes.startIndex, offsetBy: end)
        let c = next.index(next.startIndex, offsetBy: start)
        let d = next.index(c, offsetBy: length)
        let removed = bytes[a..<b].reduce(0) { $0 + ($1 == 10 ? 1 : 0) }
        let inserted = next[c..<d].reduce(0) { $0 + ($1 == 10 ? 1 : 0) }
        guard removed > 0 || inserted > 0 else { return }
        let line = bytes[..<a].reduce(0) { $0 + ($1 == 10 ? 1 : 0) }
        let last = line + removed
        // If the first removed line was empty, keep the block of the next line.
        let takeNext = line < last && (a == bytes.startIndex || bytes[bytes.index(before: a)] == 10)
            && bytes[bytes.index(before: b)] == 10 && bytes[a] == 10
        let source = takeNext ? last : line
        let merged = edit.blockStorage.indices.contains(source) ? edit.blockStorage[source] : .paragraph
        let continuation: Block = merged == .code ? .code : .paragraph
        if edit.blockStorage.indices.contains(last) {
            edit.blockStorage.spliceLines(line...last, merged: merged, inserted: inserted, continuation: continuation)
        }
        if !edit.softBreaks.isEmpty {
            let soft = edit.softBreaks.contains(source)
            edit.softBreaks = edit.softBreaks.compactMap { i in
                if i < line { return i }
                if i > last { return i - removed + inserted }
                return nil
            }
            if soft && line > 0 { edit.softBreaks.append(line) }
        }
    }
}

extension TextEdit.HistoryChange {
    /// Fold an app-side formatter into the previous edit. Keep disjoint
    /// changes as distinct shifts so undo preserves concealed ranges between them.
    mutating func amend(mid: String, next: Self) -> Bool {
        if shifts.isEmpty && (at + inserted.utf8.count < next.at || next.at + next.removed.utf8.count < at) {
            DisplayTransforms.push(&shifts, TransformShift(at: at, del: removed.utf8.count, ins: inserted.utf8.count))
        }
        join(mid: mid, next: next)
        let (prefix, deleted, added) = HistoryText.diff(removed, inserted)
        if prefix > 0 || deleted != removed.utf8.count || added != inserted.utf8.count {
            removed = HistoryText.slice(removed, prefix, prefix + deleted)
            inserted = HistoryText.slice(inserted, prefix, prefix + added)
            at += prefix
        }
        return !removed.isEmpty || !inserted.isEmpty || before.marks != after.marks ||
            before.richMarks != after.richMarks || before.blocks != after.blocks || before.softBreaks != after.softBreaks
    }
}

public extension TextEdit {
    /// Normalize the current draft, keeping the most recent typed change and
    /// its correction in one undo step. Preserves active IME and pristine state.
    mutating func amendText(_ next: String) {
        guard !HistoryText.sameBytes(next, text) else { return }
        syncRichInvariants()
        let before = captureUndoBaseline()
        let diff = EditAmendment(from: text, to: next)
        setSelectionRaw(anchor: diff.offset(anchor), cursor: diff.offset(cursor))
        if !isSecure {
            for i in secondaryCaretsStorage.indices {
                let previous = secondaryCaretsStorage[i]
                secondaryCaretsStorage[i] = SecondaryCaret(anchor: diff.offset(previous.anchor), focus: diff.offset(previous.focus))
            }
            if !marks.isEmpty {
                marks = marks.compactMap { item in
                    guard let range = diff.range(item.utf8Range) else { return nil }
                    var changed = item
                    changed.utf8Range = range
                    return changed
                }
            }
            if !richMarks.isEmpty {
                richMarks = richMarks.compactMap { item in
                    guard let range = diff.range(item.range, atomic: item.mark.isPill) else { return nil }
                    return RichMarkRange(range, item.mark)
                }
            }
            diff.adjustLines(&self)
        }
        setTextStorageRaw(next)
        if !isSecure { noteTextReplace(diff.start, diff.end, diff.length) }
        caretColumn = .free
        caretAffinity = .downstream
        syncRichInvariants()
        normalizeCarets()
        recordUndoChange(before: before, amending: true)
    }

    /// Recall a complete plain draft as a separate, undoable operation. Model
    /// replacement bypasses input limits, collapses the caret, and ends IME.
    mutating func replaceTextRecorded(_ next: String) {
        if isSecure { replaceText(next); return }
        syncRichInvariants()
        breakHistoryGroup()
        let unchanged = HistoryText.sameBytes(next, text) && marks.isEmpty && richMarks.isEmpty
            && softBreaks.isEmpty && blockStorage.isPlain
        let before = unchanged ? nil : captureUndoBaseline()
        let oldCount = text.utf8.count
        let end = next.utf8.count
        setSelectionRaw(anchor: end, cursor: end)
        secondaryCaretsStorage.removeAll()
        typingStyle = .inherited
        caretColumn = .free
        caretAffinity = .downstream
        cancelPreedit()
        guard !unchanged else { return }
        setTextStorageRaw(next)
        marks.removeAll()
        richMarks.removeAll()
        blockStorage = SparseBlocks(count: 0)
        softBreaks.removeAll()
        noteTextReplace(0, oldCount, end)
        syncRichInvariants()
        markEdited()
        recordUndoChange(before: before)
    }
}
