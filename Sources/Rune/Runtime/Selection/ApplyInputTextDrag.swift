import RuneMotion

extension Runtime {
    /// Resolve the active lens again after focus and callback effects. This
    /// matters for optional editors and fields mounted in recycled rows.
    @discardableResult
    func mutateDropInput(_ path: String, at now: Double, _ body: (inout TextEdit) -> Bool) -> Bool {
        guard let i = currentNodeIndex(path), canDropTextIntoInput(i) else { return false }
        let el = flatNodes[i].el
        guard let lens = el.handlers.activeEditLens(in: state) else { return false }
        let before = lens.get(state)
        var edit = before
        if el.isSecure || el.inheritsSecureText { edit.isSecure = true }
        if let revealed = el.revealedOverride { edit.isRevealed = revealed }
        let changed = body(&edit)
        guard changed else { return false }
        edit.isRevealed = before.isRevealed
        writeEdit(edit, through: lens, source: i)
        pendingCaretFollow = true
        caretBlinkMachine.activity()
        var tx = makeTx(at: now, source: i)
        if !el.animateEditLayoutEnabled { tx.instant() }
        if !before.text.utf8.elementsEqual(edit.text.utf8) {
            if let change = el.handlers.onInputChange {
                let rejected = invokeInputHandler(&tx, onFailure: true) { state, tx in
                    change(&state, edit.text, &tx)
                }
                if rejected {
                    if !tx.discardedForPanic, el.handlers.editIsAvailable?(state) != false {
                        writeEdit(before, through: lens, source: i)
                    }
                    applyTx(tx, at: now)
                    return false
                }
            }
            if let onChange = el.handlers.onTextChange, el.handlers.editIsAvailable?(state) != false {
                let value = lens.get(state).text
                invokeInputHandler(&tx) { state, tx in onChange(&state, value, &tx) }
            }
        }
        if let changed = el.handlers.onInputSelection, el.handlers.editIsAvailable?(state) != false,
           lens.get(state).selectionDiffers(from: before) {
            invokeInputHandler(&tx, changed)
        }
        if isNodeLocalOnly(i) { tx.localOnly() }
        applyTx(tx, at: now)
        dirtyCommit(at: now, why: CommitWhy.input)
        guard !isPanicked, !tx.discardedForPanic, el.handlers.editIsAvailable?(state) != false else { return false }
        // Swift formatters may amend the model back to its pre-insertion text.
        // Never remove source bytes when the destination rejected the edit.
        return before.text.utf8.elementsEqual(edit.text.utf8)
            || !lens.get(state).text.utf8.elementsEqual(before.text.utf8)
    }

    func applyInputTextDrag(_ drag: InputTextDrag, to target: InputDropCaret, copy: Bool, at now: Double) {
        guard let source = currentNodeIndex(drag.source), let destination = currentNodeIndex(target.path),
              canDropTextIntoInput(destination) else { return }
        if target.path == drag.source {
            guard !drag.readOnly else { return }
            mutateDropInput(target.path, at: now) { edit in
                guard !edit.isSecure, edit.selectedUTF8Range == drag.selection else { return false }
                return edit.dragSelectionTo(target.byte, copy: copy)
            }
            return
        }
        let src = flatNodes[source].el
        let dest = flatNodes[destination].el
        guard !src.isSecure && !src.inheritsSecureText, let edit = src.handlers.activeEditLens(in: state)?.get(state),
              edit.selectedUTF8Range == drag.selection, let slice = edit.extractDragSlice(),
              let targetEdit = dest.handlers.activeEditLens(in: state)?.get(state) else { return }
        let move = !copy && !drag.readOnly
        if move && !targetEdit.canInsertFullDragSliceWith(
            target.byte, slice, singleLine: !targetEdit.multiline,
            secure: targetEdit.isSecure || dest.isSecure || dest.inheritsSecureText,
            revealedOverride: dest.revealedOverride
        ) { return }
        setFocus(path: target.path, keyboard: false, at: now)
        finishPreeditIfNeeded(forPath: target.path, at: now)
        let inserted = mutateDropInput(target.path, at: now) { edit in
            if move && !edit.canInsertFullDragSliceAt(target.byte, slice) { return false }
            return edit.insertDragSliceAt(target.byte, slice) != nil
        }
        if move && inserted {
            mutateDropInput(drag.source, at: now) { source in
                guard let current = source.extractDragSlice(),
                      current.plain.utf8.elementsEqual(slice.plain.utf8) else { return false }
                return source.deleteDragSource(drag.selection)
            }
        }
    }

    @discardableResult
    func insertExternalText(_ text: String, at caret: InputDropCaret, now: Double) -> Bool {
        guard !text.isEmpty, let i = currentNodeIndex(caret.path), canDropTextIntoInput(i) else { return false }
        setFocus(path: caret.path, keyboard: false, at: now)
        finishPreeditIfNeeded(forPath: caret.path, at: now)
        return mutateDropInput(caret.path, at: now) { $0.insertTextAt(caret.byte, text) }
    }
}
