import Rune

/// Events from a source-backed diff's new-side editor. The owner decides
/// whether Escape saves pending work, cancels it, or leaves the editor open.
public enum DiffEdit: Sendable, Equatable {
    case started, changed, left, escape
}

extension DiffState {
    /// Only files with both source texts and a writable new side can start a session.
    public func canEdit(_ file: Int = 0) -> Bool {
        files.indices.contains(file) && DiffEditing.canEdit(files[file])
    }

    /// Expand the complete file and edit its new side. Line numbers are one-based.
    @discardableResult
    public mutating func startEdit(_ file: Int = 0, line: UInt32 = 1, options: DiffOptions = .default) -> Bool {
        guard files.indices.contains(file),
              let session = DiffEditing(file: file, diff: files[file], line: Int(clamping: line), options: options)
        else { return false }
        editSession = session
        setSelection(nil)
        storedCursor = nil
        cursorBeforePress = nil
        applyEdit(session)
        return true
    }

    /// Keep the edited patch and return to normal selection and copying.
    public mutating func stopEdit() {
        guard editSession != nil else { return }
        editSession = nil
        measuredWidths = DiffMeasuredWidths()
        invalidateRows()
    }

    /// Revert to the new-side source that opened the current session, or the
    /// most recent matching document supplied by setFiles.
    @discardableResult
    public mutating func cancelEdit() -> Bool {
        guard let session = editSession else { return false }
        editSession = nil
        applyEdit(session, restoring: true)
        return true
    }

    public var editing: Int? { editSession?.file }
    public var editText: String? { editSession?.text }
    public var editLine: DiffLineRef? {
        editSession.map { DiffLineRef(side: .new, line: UInt32(clamping: $0.line)) }
    }
    public var editKey: String? { editing.map { "df\($0).edit" } }

    var editField: TextEdit? {
        get { editSession?.field }
        set { if let newValue { editSession?.field = newValue } }
    }

    func editPlaces(_ file: Int) -> Bool { editing != nil && (editing == file || canEdit(file)) }

    func editAt(_ file: Int, _ source: DiffLineRef) -> Bool {
        editing == file && source == editLine
    }

    @discardableResult
    mutating func editInput(keyPrefix: String = "diff", tx: inout Tx) -> Int? {
        guard editSession?.sync() == true, let session = editSession else { return nil }
        applyEdit(session)
        revealEditCaret(keyPrefix: keyPrefix, tx: &tx)
        return session.file
    }

    mutating func editTyped(_ event: KeyEvent, keyPrefix: String = "diff", tx: inout Tx) -> DiffEditing.Keyed {
        guard let result = editSession?.key(event) else { return .pass }
        switch result {
        case .changed:
            if let session = editSession { applyEdit(session) }
        case .moved: invalidateRows()
        default: return result
        }
        revealEditCaret(keyPrefix: keyPrefix, tx: &tx)
        return result
    }

    mutating func editPaste(_ text: String, keyPrefix: String = "diff", tx: inout Tx) -> Bool {
        guard editSession?.paste(text) == true, let session = editSession else { return false }
        applyEdit(session)
        revealEditCaret(keyPrefix: keyPrefix, tx: &tx)
        return true
    }

    mutating func editPlace(_ file: Int, line: UInt32, column: Float) {
        guard let options = editSession?.options else { return }
        if editing != file && !startEdit(file, line: line, options: options) { return }
        editSession?.place(line: Int(clamping: line), column: column)
        invalidateRows()
    }

    mutating func restoreEditing(_ session: DiffEditing?) {
        guard var session else { return }
        for (file, diff) in files.enumerated() where session.carry(file: file, diff: diff) {
            editSession = session
            revealAll(file)
            return
        }
    }

    private mutating func applyEdit(_ session: DiffEditing, restoring: Bool = false) {
        let file = session.file
        guard files.indices.contains(file) else { return }
        var updated = files
        updated[file] = session.diff(restoring: restoring)
        sharedStorage = SharedFileDiffs(updated)
        preparedSides[file] = nil
        attachedLines[file] = nil
        ui[file] = DiffFileUI()
        if !restoring { revealAll(file) }
        highlightCache = highlightCache.dropping([file], side: .new)
        measuredWidths = DiffMeasuredWidths()
        invalidateRows()
    }

    private mutating func revealAll(_ file: Int) {
        for (gap, descriptor) in baseGaps(file: file).enumerated() {
            guard let length = descriptor.len, length > 0 else { continue }
            ui[file].expansions[gap] = GapExpansion(top: Int(clamping: length))
            ui[file].expandedGaps.insert(gap)
        }
    }

    private mutating func revealEditCaret(keyPrefix: String, tx: inout Tx) {
        guard let editKey, let file = editing, let at = editLine else { return }
        if let row = rowOfLine(file: file, side: .new, line: at.line), !visibleRows.isEmpty {
            if row < navigationPosition() {
                reveal(row, belowHeader: true, keyPrefix: keyPrefix, tx: &tx)
                return
            }
            if !reachesVisibleBottom(row) { return }
        }
        tx.scrollIntoView("\(keyPrefix)-\(editKey)")
    }

    /// Identical documents normally show a note. Editing projects their real
    /// context rows, plus an empty row if a line break was just inserted at EOF.
    func appendEditRows(file: Int, rows: inout [DiffRow]) {
        guard let session = editSession, session.file == file else { return }
        let diff = files[file]
        let context = diff.hunks.isEmpty ? Int(clamping: min(diff.newLen() ?? 0, diff.oldLen() ?? .max)) : 0
        var lastNew = 0
        for row in rows {
            if let number = row.line(on: .new)?.newNumber { lastNew = max(number, lastNew) }
        }
        guard lastNew < session.lineCount else { return }
        rows.reserveCapacity(rows.count + (session.lineCount - lastNew))
        for n in (lastNew + 1)...session.lineCount {
            let line = DiffLine(kind: n <= context ? .context : .addition,
                                oldNumber: n <= context ? n : nil, newNumber: n, text: session.textAt(n))
            rows.append(mode == .unified ? .unified(line, intraOld: [], intraNew: []) : .splitOnly(line))
        }
    }
}
