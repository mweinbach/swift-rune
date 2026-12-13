import Foundation

extension WebAppHost {
    /// The native field reports UTF-16 offsets relative to the last window of model text it received.
    @discardableResult
    public func handleFieldSelection(
        key: String, base: Int, expected: String, anchor: Int, focus: Int, at now: Double
    ) -> Bool {
        applyFieldEvent(key: key, base: base, expected: expected, text: nil, anchor: anchor, focus: focus, at: now)
    }

    /// Applies an edited native text window through the focused editor's undo, rich text and change handlers.
    @discardableResult
    public func handleFieldEdit(
        key: String, base: Int, expected: String, text: String, anchor: Int, focus: Int, at now: Double
    ) -> Bool {
        applyFieldEvent(key: key, base: base, expected: expected, text: text, anchor: anchor, focus: focus, at: now)
    }

    /// Apply a browser replacement expressed in UTF-16 units relative to a
    /// committed context. Composition updates never invoke a change callback.
    @discardableResult
    internal func handleFieldReplacement(
        key: String, base: Int, expected: String, start: Int, end: Int, text: String,
        preedit: Bool, anchor: Int?, focus: Int?, at now: Double
    ) -> Bool {
        defer {
            if !preedit { invalidateFieldMirror() }
            syncField(activate: false)
        }
        guard let mirror = fieldMirror, !mirror.appIme, !mirror.secure, mirror.key == key,
              base >= mirror.base, base - mirror.base <= mirror.text.utf8.count,
              Runtime<State>.containsWindow(expected, in: mirror.text, at: base - mirror.base) else { return false }
        return runtime.applyWebFieldReplacement(key: key, base: base, expected: expected,
            start: start, end: end, text: text, preedit: preedit, anchor: anchor, focus: focus, at: now)
    }

    /// Password fields send only committed keystrokes. Their model value never enters the browser mirror.
    @discardableResult
    public func handleSecureFieldInsert(key: String, text: String, at now: Double) -> Bool {
        defer { invalidateFieldMirror(); syncField(activate: false) }
        guard runtime.focusedPath == key, fieldMirror?.key == key, fieldMirror?.secure == true,
              runtime.isEditableTextFieldFocused(), runtime.hasSecureFocus else { return false }
        return runtime.keyDown(KeyEvent(key: .text(text), mods: .none), at: now)
    }

    /// Replaces the focused secure field's whole text as one edit (browser autofill / password manager, `#1607`).
    @discardableResult
    public func handleSecureFieldReplace(key: String, text: String, at now: Double) -> Bool {
        runtime.enterWindowTurn()
        defer { runtime.leaveWindowTurn() }
        defer { invalidateFieldMirror(); syncField(activate: false) }
        guard runtime.focusedPath == key,
              runtime.isEditableTextFieldFocused(), runtime.hasSecureFocus,
              let el = runtime.focusedInputElement(at: key),
              let lens = el.handlers.activeEditLens(in: runtime.state) else { return false }
        let previous = lens.get(runtime.state)
        var edit = previous
        edit.cancelPreedit()
        edit.setSelectionRaw(anchor: 0, cursor: edit.text.utf8.count)
        edit.insertUser(text)
        if !edit.text.utf8.elementsEqual(previous.text.utf8) || edit.cursor != previous.cursor || edit.anchor != previous.anchor {
            runtime.deliverInputEdit(el: el, previousEdit: previous, newEdit: edit, editLens: lens, at: now)
            return true
        }
        return false
    }

    /// Applies a browser password-manager autofill targeting the paired credential peer (`#2572`).
    @discardableResult
    public func handleCredentialPeerAutofill(key: String, text: String, secure: Bool, at now: Double) -> Bool {
        runtime.enterWindowTurn()
        defer { runtime.leaveWindowTurn() }
        defer { invalidateFieldMirror(); syncField(activate: false) }
        guard !key.isEmpty,
              let peer = fieldMirror?.peer, peer.key == key, peer.secure == secure,
              runtime.isEditableTextField(at: key), let index = runtime.currentNodeIndex(key),
              runtime.isInSecureTextQuerySubtree(index) == secure,
              let peerEl = runtime.focusedInputElement(at: key),
              let lens = peerEl.handlers.activeEditLens(in: runtime.state) else { return false }
        let previous = lens.get(runtime.state)
        var edit = previous
        edit.cancelPreedit()
        edit.setSelectionRaw(anchor: 0, cursor: edit.text.utf8.count)
        edit.insertUser(text)
        if !edit.text.utf8.elementsEqual(previous.text.utf8) {
            runtime.deliverInputEdit(el: peerEl, previousEdit: previous, newEdit: edit, editLens: lens, at: now)
            return true
        }
        return false
    }

    /// Blurs the focused field when the browser's hidden input lost DOM focus externally (`#2313`).
    /// Ignores stale blur events whose `key` no longer matches `runtime.focusedPath`.
    @discardableResult
    public func handleFieldBlur(key: String, at now: Double) -> Bool {
        handleFieldBlur(key: key, escape: false, at: now)
    }

    func handleFieldBlur(key: String, escape: Bool, at now: Double) -> Bool {
        guard !key.isEmpty, runtime.focusedPath == key,
              runtime.focusedInputElement(at: key) != nil else { return false }
        if config.preserveHostFocus {
            runtime.releaseHostFocus(escape ? .escape : nil, at: now)
        } else {
            var tx = runtime.makeTx(at: now)
            tx.blur()
            runtime.applyTx(tx, at: now)
        }
        invalidateFieldMirror()
        syncField(activate: false)
        return true
    }

    private func applyFieldEvent(
        key: String, base: Int, expected: String, text: String?, anchor: Int, focus: Int, at now: Double
    ) -> Bool {
        // Mark mirror stale before syncing so DOM mutations always resync even if `onInputChange` cleared the field (`#1504`).
        defer {
            if text != nil { invalidateFieldMirror() }
            syncField(activate: false)
        }
        let matches = fieldMirror.map { $0.key == key && $0.base == base && !$0.secure && $0.text.utf8.elementsEqual(expected.utf8) } ?? false
        return runtime.applyNativeFieldChange(key: key, base: base, expected: expected, text: text,
                                              anchor: anchor, focus: focus, at: now, mirrorMatches: matches)
    }
}

extension Runtime {
    fileprivate func applyWebFieldReplacement(
        key: String, base: Int, expected: String, start: Int, end: Int, text: String,
        preedit: Bool, anchor: Int?, focus: Int?, at now: Double
    ) -> Bool {
        InputTime.noteDispatched()
        let dispatch = noteInput(at: now)
        defer { endInputDispatch(dispatch) }
        guard focusedPath == key, isEditableTextFieldFocused(), !hasSecureFocus,
              let el = focusedInputElement(at: key), let lens = el.handlers.activeEditLens(in: state),
              start >= 0, start <= end, end <= expected.utf8.count,
              let lower = Self.byteOffset(in: expected, utf16: start),
              let upper = Self.byteOffset(in: expected, utf16: end) else { return false }
        let previous = lens.get(state)
        guard Self.containsWindow(expected, in: previous.text, at: base) else { return false }

        var edit = previous
        edit.cancelPreedit()
        edit.setSelectionRaw(anchor: base + lower, cursor: base + upper)
        edit.snapToPills()
        let snapped = edit.anchor != base + lower || edit.cursor != base + upper
        if previous.preedit != nil || preedit { inputMachines.keyReleases.imeTookKey() }
        if preedit {
            let caret = text.utf8.count
            edit.setPreedit(text, cursor: caret..<caret)
        } else {
            edit.insertUser(text)
            // A length cap can reject an equal-byte replacement, or accept only a
            // prefix. Only adopt the browser's optimistic caret for the exact edit.
            let applied = edit.text.utf8.count == previous.text.utf8.count - (upper - lower) + text.utf8.count
                && Self.containsWindow(text, in: edit.text, at: base + lower)
            if !snapped, applied, let anchor, let focus,
               let a = Self.byteOffset(in: edit.text, utf16: anchor, from: base),
               let f = Self.byteOffset(in: edit.text, utf16: focus, from: base) {
                edit.setSelectionRaw(anchor: a, cursor: f)
                edit.snapToPills()
            }
        }
        if !preedit && !edit.text.utf8.elementsEqual(previous.text.utf8) {
            var committed = previous
            committed.cancelPreedit()
            deliverInputEdit(el: el, previousEdit: committed, newEdit: edit, editLens: lens, at: now)
            return lens.get(state).text.utf8.elementsEqual(edit.text.utf8)
        }
        writeEdit(edit, through: lens, path: focusedPath)
        pendingCaretFollow = true
        selectionState.pendingFollowCaret = true
        dirtyCommit(at: now, why: CommitWhy.input)
        return true
    }

    /// Apply a UTF-16 selection or text edit from a host input connection to its
    /// original UTF-8 model window. Reject edits to stale, read-only, disabled, or secure fields.
    /// Preserves existing CRLF line breaks when browsers normalize `<textarea>` newlines to LF (`#1542`).
    @discardableResult
    func applyNativeFieldChange(key: String, base: Int, expected: String, text: String?,
                                anchor: Int, focus: Int, at now: Double, mirrorMatches: Bool = true) -> Bool {
        InputTime.noteDispatched()
        let dispatch = noteInput(at: now)
        defer { endInputDispatch(dispatch) }
        guard mirrorMatches, focusedPath == key, let el = focusedInputElement(at: key),
              isEditableTextFieldFocused(), !hasSecureFocus,
              let lens = el.handlers.activeEditLens(in: state) else { return false }

        let previous = lens.get(state)
        let proposedRaw = text ?? expected
        guard !previous.isSecure else { return false }

        // Handle browsers normalizing `\r\n` -> `\n` inside `<textarea>` (`#1542`):
        // if `expected` does not match verbatim at `base`, check whether the model slice
        // normalizes CRLF -> LF to `expected`, and map UTF-16 offsets back onto the CRLF slice.
        let modelWindow: String
        let expectedCRLF: Bool
        if Self.containsWindow(expected, in: previous.text, at: base) {
            modelWindow = expected
            expectedCRLF = false
        } else if let rawSlice = Self.crlfMatchingWindow(lfExpected: expected, in: previous.text, at: base) {
            modelWindow = rawSlice
            expectedCRLF = true
        } else {
            return false
        }

        let proposed = expectedCRLF ? Self.restoreCRLF(fromOriginal: modelWindow, editedLF: proposedRaw) : proposedRaw
        guard let anchorByte = expectedCRLF
                ? Self.byteOffsetMappingLFtoCRLF(in: proposed, lfUTF16: anchor)
                : Self.byteOffset(in: proposed, utf16: anchor),
              let focusByte = expectedCRLF
                ? Self.byteOffsetMappingLFtoCRLF(in: proposed, lfUTF16: focus)
                : Self.byteOffset(in: proposed, utf16: focus)
        else { return false }

        var edit = previous
        if previous.preedit != nil {
            edit.cancelPreedit()
            inputMachines.keyReleases.imeTookKey()
        }
        let replacing = text != nil && !modelWindow.utf8.elementsEqual(proposed.utf8)
        if replacing {
            // Limit the edit to its changed scalars, keeping surrounding rich spans, pills and undo history.
            let change = Self.replacement(from: modelWindow, to: proposed, caret: focusByte)
            edit.cancelPreedit()
            edit.setSelectionRaw(anchor: base + change.oldRange.lowerBound, cursor: base + change.oldRange.upperBound)
            edit.snapToPills()
            edit.insertUser(change.inserted)
        }
        // A single-line editor may filter a pasted newline, or a pill may enlarge a replacement.
        // In that case Rune's resulting caret and model value must go back to the DOM.
        let matches = Self.containsWindow(proposed, in: edit.text, at: base)
            && edit.text.utf8.count - proposed.utf8.count == previous.text.utf8.count - modelWindow.utf8.count
        if matches {
            edit.setSelectionRaw(anchor: base + anchorByte, cursor: base + focusByte)
            edit.snapToPills()
        }
        if replacing && !edit.text.utf8.elementsEqual(previous.text.utf8) {
            deliverInputEdit(el: el, previousEdit: previous, newEdit: edit, editLens: lens, at: now)
            return matches && lens.get(state).text.utf8.elementsEqual(edit.text.utf8)
        }
        if edit.cursor != previous.cursor || edit.anchor != previous.anchor || previous.preedit != nil {
            writeEdit(edit, through: lens, path: focusedPath)
            pendingCaretFollow = true
            dirtyCommit(at: now, why: CommitWhy.input)
        }
        return matches
    }

    private static func byteOffset(in text: String, utf16 offset: Int, from base: Int = 0) -> Int? {
        let units = text.utf16
        guard base >= 0, base <= text.utf8.count, offset >= 0, offset <= text.utf8.count - base,
              let start = text.utf8.index(text.startIndex, offsetBy: base).samePosition(in: units),
              let index = units.index(start, offsetBy: offset, limitedBy: units.endIndex),
              let scalar = index.samePosition(in: text.unicodeScalars) else { return nil }
        return text.utf8.distance(from: text.startIndex, to: scalar)
    }

    /// Maps a DOM LF-only UTF-16 offset into a byte offset inside `crlfText`, treating each `\r\n` as 1 UTF-16 unit (`#1542`).
    internal static func byteOffsetMappingLFtoCRLF(in crlfText: String, lfUTF16 target: Int) -> Int? {
        guard target >= 0 else { return nil }
        let scalars = crlfText.unicodeScalars
        var idx = scalars.startIndex
        var units = 0
        while idx < scalars.endIndex {
            if units == target {
                return crlfText.utf8.distance(from: crlfText.startIndex, to: idx)
            }
            let s = scalars[idx]
            let next = scalars.index(after: idx)
            if s == "\r", next < scalars.endIndex, scalars[next] == "\n" {
                units += 1
                idx = scalars.index(after: next)
            } else {
                units += s.utf16.count
                idx = next
            }
        }
        return units == target ? crlfText.utf8.count : nil
    }

    /// Finds the slice of `value` starting at `base` whose CRLF->LF normalization equals `lfExpected`.
    internal static func crlfMatchingWindow(lfExpected: String, in value: String, at base: Int) -> String? {
        let bytes = value.utf8
        guard base >= 0, let start = bytes.index(bytes.startIndex, offsetBy: base, limitedBy: bytes.endIndex),
              start.samePosition(in: value.unicodeScalars) != nil else {
            return nil
        }
        let expBytes = Array(lfExpected.utf8)
        var pos = start
        var matched = 0
        while matched < expBytes.count && pos < bytes.endIndex {
            let b = bytes[pos]
            if b == 0x0D { // '\r'
                let next = bytes.index(after: pos)
                if next < bytes.endIndex && bytes[next] == 0x0A && expBytes[matched] == 0x0A {
                    pos = bytes.index(after: next)
                    matched += 1
                    continue
                }
            }
            guard b == expBytes[matched] else { return nil }
            pos = bytes.index(after: pos)
            matched += 1
        }
        guard matched == expBytes.count else { return nil }
        return String(decoding: bytes[start..<pos], as: UTF8.self)
    }

    /// Re-applies CRLF line breaks from `original` onto an LF-normalized `editedLF` string (`#1542`).
    internal static func restoreCRLF(fromOriginal original: String, editedLF: String) -> String {
        guard original.contains("\r\n") else { return editedLF }
        var out = ""
        out.reserveCapacity(editedLF.count + 8)
        var prevWasCR = false
        for scalar in editedLF.unicodeScalars {
            if scalar == "\n" && !prevWasCR {
                out.append("\r\n")
            } else {
                out.unicodeScalars.append(scalar)
            }
            prevWasCR = (scalar == "\r")
        }
        return out
    }

    fileprivate static func containsWindow(_ window: String, in value: String, at base: Int) -> Bool {
        let bytes = value.utf8
        guard base >= 0, let start = bytes.index(bytes.startIndex, offsetBy: base, limitedBy: bytes.endIndex),
              start.samePosition(in: value.unicodeScalars) != nil else {
            return false
        }
        return bytes[start...].starts(with: window.utf8)
    }

    /// With repeated characters, the DOM caret disambiguates which otherwise identical text was inserted/deleted.
    private static func replacement(from old: String, to new: String, caret: Int) -> (oldRange: Range<Int>, inserted: String) {
        let before = old.unicodeScalars
        let after = new.unicodeScalars
        var a = before.startIndex, b = after.startIndex
        var c = before.endIndex, d = after.endIndex
        let caretIndex = new.utf8.index(new.startIndex, offsetBy: min(max(0, caret), new.utf8.count))
        while a < c, b < caretIndex, before[a] == after[b] {
            before.formIndex(after: &a)
            after.formIndex(after: &b)
        }
        while a < c, b < d {
            let lastOld = before.index(before: c)
            let lastNew = after.index(before: d)
            guard before[lastOld] == after[lastNew] else { break }
            c = lastOld
            d = lastNew
        }
        while a < c, b < d, before[a] == after[b] {
            before.formIndex(after: &a)
            after.formIndex(after: &b)
        }
        let start = old.utf8.distance(from: old.startIndex, to: a)
        let end = old.utf8.distance(from: old.startIndex, to: c)
        return (start..<end, String(after[b..<d]))
    }
}
