/// An immutable selection payload. Only text is public. Local drops can
/// preserve allowed formatting without serializing or parsing clipboard HTML.
public struct DraggedSlice: Sendable, Equatable {
    public let plain: String
    internal let marks: [RichMarkRange]
    internal let blocks: [Block]
    internal let softBreaks: [Int]
    internal let rich: Bool

    public var isEmpty: Bool { plain.isEmpty }
}

/// Record dropped byte runs instead of a per-byte table for long single-line
/// insertions. Replacing one LF with a space does not shift later offsets.
internal struct FlattenedRichLine {
    private let source: String
    private var drops: [(end: Int, total: Int)] = []
    private(set) var text = ""

    init(_ value: String) {
        source = value
        text.reserveCapacity(value.utf8.count)
        var offset = 0, endsSpace = false, dropping = false
        for scalar in value.unicodeScalars {
            let next: Unicode.Scalar
            switch scalar {
            case "\n" where !text.isEmpty && !endsSpace: next = " "
            case "\n", "\r", "\u{2028}", "\u{2029}":
                dropping = true
                offset += scalar.utf8.count
                continue
            default: next = scalar
            }
            if dropping {
                drops.append((offset, offset - text.utf8.count))
                dropping = false
            }
            text.unicodeScalars.append(next)
            endsSpace = next == " "
            offset += scalar.utf8.count
        }
        if dropping { drops.append((offset, offset - text.utf8.count)) }
    }

    func offset(_ byte: Int) -> Int {
        guard byte > 0 else { return 0 }
        let bytes = source.utf8
        guard byte < bytes.count else { return text.utf8.count }
        // A malformed mark inside a UTF-8 scalar has no source boundary.
        guard bytes[bytes.index(bytes.startIndex, offsetBy: byte)] & 0xC0 != 0x80 else { return 0 }
        var lo = 0, hi = drops.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if drops[mid].end <= byte { lo = mid + 1 } else { hi = mid }
        }
        let prior = lo == 0 ? 0 : drops[lo - 1].total
        let limit = lo == drops.count ? text.utf8.count : drops[lo].end - drops[lo].total
        return min(limit, max(0, byte - prior))
    }
}

extension TextEdit {
    /// Drop positions use model UTF-8 offsets. A pill can be moved as a
    /// unit but may never be split by a new insertion.
    internal func snapDropOffset(_ destination: Int) -> Int {
        let offset = clampScalarBoundary(destination)
        guard let (start, end) = pillAround(offset) else { return offset }
        return offset - start < end - offset ? start : end
    }

    public func extractDragSlice() -> DraggedSlice? {
        guard !isSecure, hasSelection else { return nil }
        let range = selectedUTF8Range
        let (a, b) = coverPills(range.lowerBound, range.upperBound)
        guard a >= 0, b > a, b <= textByteCount else { return nil }
        let content = text
        let bytes = content.utf8
        let start = bytes.index(bytes.startIndex, offsetBy: a)
        let end = bytes.index(bytes.startIndex, offsetBy: b)
        let plain = String(content[start..<end])
        guard isRichEnabled else {
            return DraggedSlice(plain: plain, marks: [], blocks: [], softBreaks: [], rich: false)
        }
        let marks = richMarks.compactMap { m -> RichMarkRange? in
            guard m.start < b && m.end > a else { return nil }
            if m.mark.isPill && (m.start < a || m.end > b) { return nil }
            let lower = max(a, m.start) - a, upper = min(b, m.end) - a
            guard lower < upper else { return nil }
            return RichMarkRange(lower..<upper, m.mark)
        }
        let first = lineIndexOfUTF8(a)
        let last = first + plain.utf8.reduce(0) { $0 + ($1 == 10 ? 1 : 0) }
        let blocks = (first...last).map { $0 < blockStorage.count ? blockStorage[$0] : .paragraph }
        let breaks = softBreaks.compactMap { $0 > first && $0 <= last ? $0 - first : nil }
        return DraggedSlice(plain: plain, marks: marks, blocks: blocks, softBreaks: breaks, rich: true)
    }

    /// Cross-editor moves check that the target accepts the whole payload
    /// before deleting anything from the source.
    public func canInsertFullDragSliceAt(_ destination: Int, _ slice: DraggedSlice) -> Bool {
        canInsertFullDragSliceWith(destination, slice, singleLine: !multiline, secure: isSecure)
    }

    public func canInsertFullDragSliceWith(
        _ destination: Int, _ slice: DraggedSlice, singleLine: Bool, secure: Bool,
        revealedOverride: Bool? = nil, budgetOverride: InputBudget? = nil
    ) -> Bool {
        guard !slice.isEmpty else { return false }
        let clean = Self.sanitizeInput(slice.plain, multiline: !singleLine, isSecure: secure)
        guard !clean.isEmpty else { return false }
        guard let budget = budgetOverride ?? activeBudget(userInput: true) else { return true }
        let replaceAll = secure && !(revealedOverride ?? isRevealed) && !singleLine && isPristine
        let at = snapDropOffset(destination)
        let range = replaceAll ? 0..<textByteCount : at..<at
        return fit(budget, replacing: range, with: clean).utf8.count == clean.utf8.count
    }

    /// Insert a drop at an explicit model position and select the bytes
    /// actually inserted. Budgeted, secure and code targets use plain text.
    @discardableResult
    public mutating func insertDragSliceAt(_ destination: Int, _ slice: DraggedSlice) -> Range<Int>? {
        guard !slice.isEmpty else { return nil }
        syncRichInvariants()
        let at = snapDropOffset(destination)
        let line = multiline ? lineIndexOfUTF8(at) : 0
        let code = multiline && line < blockStorage.count && blockStorage[line] == .code
        guard isRichEnabled && slice.rich && !isSecure && !code && activeBudget(userInput: true) == nil else {
            guard insertTextAt(at, slice.plain) else { return nil }
            return selectedUTF8Range
        }
        let flat = multiline ? nil : FlattenedRichLine(slice.plain)
        let content = flat?.text ?? slice.plain
        guard !content.isEmpty else { return nil }
        return undoGroup { edit in
            edit.clearExtraCarets()
            let lineRange = edit.lineRangeUTF8(of: line)
            let original = line < edit.blockStorage.count ? edit.blockStorage[line] : .paragraph
            edit.applyRichReplace(range: at..<at, replacement: content, insertedMarks: [],
                                  newLineBlock: nil, markNewLinesSoft: false)
            edit.adjustMarks(replacedRange: at..<at, newLength: content.utf8.count)
            if edit.multiline {
                let canReplaceFirst = lineRange.isEmpty || (slice.blocks.count > 1 && lineRange.lowerBound == at)
                for (i, block) in slice.blocks.enumerated() where line + i < edit.blockStorage.count {
                    if i == 0 && (!canReplaceFirst || original != .paragraph) { continue }
                    edit.blockStorage[line + i] = edit.allowsBlock(block) ? block : .paragraph
                }
                for local in slice.softBreaks { edit.softBreaks.append(line + local) }
            }
            for mark in slice.marks where edit.allowsRichMark(mark.mark) {
                let start = at + (flat?.offset(mark.start) ?? mark.start)
                let end = at + (flat?.offset(mark.end) ?? mark.end)
                if start < end { edit.richMarks.append(RichMarkRange(start..<end, mark.mark)) }
            }
            let end = at + content.utf8.count
            edit.preedit = nil
            edit.markEdited()
            edit.typingStyle = .inherited
            edit.setSelectionRaw(anchor: at, cursor: end)
            edit.syncRichInvariants()
            return at..<end
        }
    }

    /// Copy or move the current selection in a single undo transaction.
    /// Moving into either endpoint is a no-op.
    @discardableResult
    public mutating func dragSelectionTo(_ destination: Int, copy: Bool) -> Bool {
        guard !isSecure else { return false }
        syncRichInvariants()
        let range = selectedUTF8Range
        guard !range.isEmpty else { return false }
        let (a, b) = coverPills(range.lowerBound, range.upperBound)
        let at = snapDropOffset(destination)
        guard at < a || at > b, let slice = extractDragSlice() else { return false }
        if copy { return insertDragSliceAt(at, slice) != nil }
        if let budget = activeBudget(userInput: true) {
            let clean = sanitizeInput(slice.plain)
            guard !clean.isEmpty, fit(budget, replacing: a..<b, with: clean).utf8.count == clean.utf8.count else {
                return false
            }
        }
        let adjusted = at < a ? at : at - (b - a)
        // Keep the original document if field policy rejects the inserted
        // half, e.g. a previously multiline selection dropped into one line.
        var moved = self
        let success = moved.undoGroup { edit in
            edit.clearExtraCarets()
            edit.applyRichReplace(range: a..<b, replacement: "", insertedMarks: [],
                                  newLineBlock: nil, markNewLinesSoft: false)
            edit.adjustMarks(replacedRange: a..<b, newLength: 0)
            return edit.insertDragSliceAt(adjusted, slice) != nil
        }
        if success { self = moved }
        return success
    }

    /// Delete only a still-selected source range after a cross-editor move.
    @discardableResult
    public mutating func deleteDragSource(_ expected: Range<Int>) -> Bool {
        guard !isSecure else { return false }
        syncRichInvariants()
        guard !expected.isEmpty, expected == selectedUTF8Range else { return false }
        clearExtraCarets()
        insertUser("")
        return true
    }

    /// Insert a plain-text drop without replacing the current selection.
    @discardableResult
    public mutating func insertTextAt(_ destination: Int, _ value: String) -> Bool {
        guard !value.isEmpty else { return false }
        syncRichInvariants()
        let at = snapDropOffset(destination)
        let clean = sanitizeInput(value)
        guard !clean.isEmpty else { return false }
        let hidden = isHiddenMultiline && isPristine
        let replacement = hidden ? 0..<textByteCount : at..<at
        guard !fit(replacing: replacement, with: clean).isEmpty else { return false }
        return undoGroup { edit in
            edit.clearExtraCarets()
            edit.setSelectionRaw(anchor: at, cursor: at)
            edit.insertUser(clean)
            let start = replacement.lowerBound
            guard edit.cursor > start else { return false }
            edit.setSelectionRaw(anchor: start, cursor: edit.cursor)
            return true
        }
    }
}
