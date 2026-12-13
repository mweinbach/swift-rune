/// Live host-facing field queries. A menu can outlive the commit which
/// opened it, and an optional edit lens can disappear between two events.
extension Runtime {
    func focusedInputReadOnly() -> Bool {
        guard let path = focusedPath else { return false }
        if let i = currentNodeIndex(path) { return isNodeReadOnly(i) }
        return virtualInputs[path]?.el.a11yReadOnly ?? false
    }

    func focusedInputDisabled() -> Bool {
        guard let path = focusedPath else { return false }
        if let i = currentNodeIndex(path) {
            return flatNodes[i].effectiveInert || flatNodes[i].isHidden || isNodeDisabled(i) || subtreeExiting(i)
        }
        return virtualInputs[path]?.el.isA11yEffectivelyDisabled ?? false
    }

    /// Includes secure ancestors when answering responder, copy and IME
    /// queries. No surrounding text is exposed from those descendants.
    func focusedIsSecure() -> Bool {
        guard let path = focusedPath else { return false }
        if let i = currentNodeIndex(path) { return isInSecureTextQuerySubtree(i) }
        guard let entry = virtualInputs[path] else { return false }
        if entry.secureAncestor { return true }
        let field = entry.el
        return field.isSecure || field.handlers.activeEditLens(in: state)?.get(state).isSecure == true
    }

    func focusedSecureNonempty() -> Bool {
        guard focusedIsSecure(), let path = focusedPath, let el = focusedInputElement(at: path),
              let access = el.handlers.activeEditLens(in: state) else { return false }
        return !access.get(state).text.isEmpty
    }

    /// Keep the last surrounding window stable during native reconversion.
    func focusedImeWindow(previousStart: Int? = nil, maxBytes: Int = TextEdit.imeWindowBytes) -> ImeText? {
        guard isEditableTextFieldFocused(), !focusedIsSecure(),
              let path = focusedPath, let el = focusedInputElement(at: path),
              let access = el.handlers.activeEditLens(in: state) else { return nil }
        return access.get(state).imeTextWindow(previousStart: previousStart, maxBytes: maxBytes)
    }

    /// A secure keyboard can commit text without creating a composition.
    @discardableResult
    func commitSecureText(_ text: String, at now: Double) -> Bool {
        guard !text.isEmpty, isEditableTextFieldFocused(), focusedIsSecure() else { return false }
        return keyDown(KeyEvent(key: .text(text)), at: now)
    }

    func focusedEditContext() -> IOSEditContext {
        var ctx = IOSEditContext()
        ctx.hasPasteHandler = hasAppPasteHandler
        ctx.hasPasteTarget = pasteTarget != nil
        guard let path = focusedPath, let el = focusedInputElement(at: path),
              el.hasEditLens || el.role == .textInput else {
            ctx.hasPageSelection = hasNonemptySelection()
            ctx.canSelectAllText = selectAllTarget() != nil
            return ctx
        }
        ctx.focusedInput = true
        ctx.disabled = focusedInputDisabled()
        ctx.readOnly = focusedInputReadOnly()
        ctx.secure = focusedIsSecure()
        guard let access = el.handlers.activeEditLens(in: state) else { return ctx }
        let edit = access.get(state)
        ctx.hasSelection = edit.hasAnySelection
        ctx.nonEmpty = !edit.text.isEmpty
        if !ctx.secure && !ctx.readOnly && !ctx.disabled {
            let history = edit.historyLen()
            ctx.canUndo = edit.preedit != nil || history.undo > 0
            ctx.canRedo = history.redo > 0
        }
        return ctx
    }

    func canPerformEditAction(_ action: IOSEditAction) -> Bool {
        IOSEditActions.canPerform(action, in: focusedEditContext())
    }

    /// Standard native responders act on the current editor or selection
    /// directly. No synthetic physical key is sent through app shortcuts.
    @discardableResult
    func performEditAction(_ action: IOSEditAction, at now: Double) -> Bool {
        enterWindowTurn()
        defer { leaveWindowTurn() }
        currentTime = now
        let ctx = focusedEditContext()
        guard IOSEditActions.canPerform(action, in: ctx) else { return false }
        if checksPasteOrdering, deferForPaste(action == .paste ? .paste : .edit, at: now, { rt, time in
            _ = rt.performEditAction(action, at: time)
        }) { return true }
        if action == .paste { return pasteClipboardNow(at: now) }
        if !ctx.focusedInput {
            if action == .selectAll { return selectAllKey() }
            guard action == .copy, let content = copySelectionContent() else { return false }
            recordCopy(ClipboardContent(content.text, html: content.html))
            return true
        }
        guard let path = focusedPath, let field = focusedInputElement(at: path),
              let lens = field.handlers.activeEditLens(in: state) else { return false }
        switch action {
        case .copy, .cut:
            return copyOrCutInput(field, at: currentNodeIndex(path), cut: action == .cut, now: now)
        case .selectAll, .undo, .redo:
            let before = lens.get(state)
            var edit = before
            if action == .selectAll {
                edit.selectAll()
                writeEdit(edit, through: lens, path: path)
                pendingCaretFollow = true
                selectionState.pendingFollowCaret = true
                caretBlinkMachine.activity()
                dirtyCommit(at: now, why: CommitWhy.input)
            } else {
                guard action == .undo ? edit.undo() : edit.redo() else { return false }
                if edit.text == before.text && edit.historyLen() == before.historyLen() {
                    // Undo can dismiss the open composition without changing
                    // the model text or firing its text-change callback.
                    writeEdit(edit, through: lens, path: path)
                    dirtyCommit(at: now, why: CommitWhy.input)
                } else {
                    deliverInputEdit(el: field, previousEdit: before, newEdit: edit, editLens: lens, at: now)
                    return true
                }
            }
            if field.handlers.onInputSelection != nil, field.handlers.editIsAvailable?(state) != false,
               lens.get(state).selectionDiffers(from: before) {
                notifyInputSelectionChange(field, at: now)
            }
            return true
        case .paste:
            return false
        }
    }
}
