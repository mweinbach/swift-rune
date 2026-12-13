extension Runtime {
    /// All entry points, including field menus and keyboard shortcuts on
    /// virtualized rows, use the same hook and re-read its editor afterwards.
    /// The hook can change the selection, replace the model or unmount it.
    @discardableResult
    internal func copyOrCutInput(_ el: El<State>, at index: Int?, cut: Bool, now: Double,
                                 physicalKey: PhysicalKeyCode? = nil, isRepeat: Bool = false) -> Bool {
        guard !el.isSecure, !el.isA11yEffectivelyDisabled, index.map(isNodeDisabled) != true,
              !cut || !(index.map(isNodeReadOnly) ?? isReadOnlyField(el)) else { return true }
        var ancestor = index
        while let i = ancestor, flatNodes.indices.contains(i) {
            if flatNodes[i].el.isSecure { return true }
            ancestor = flatNodes[i].parentIndex
        }
        guard let access = el.handlers.activeEditLens(in: state) else { return false }
        let before = access.get(state)
        guard !before.isSecure else { return true }
        guard before.hasAnySelection else { return false }

        var custom: ClipboardContent?
        if let hook = el.handlers.onInputCopy {
            var tx = makeTx(at: now, physicalKey: physicalKey, isRepeat: isRepeat, source: index, sourcePath: focusedPath)
            custom = el.handlers.withEditOverrides(in: &turnState) { hook(&$0, cut, &tx) }
            applyTx(tx, at: now, markDirtyIfNotLiveOnly: !tx.liveOnlyRequested)
        }
        if let custom { recordCopy(custom) }
        guard let lens = el.handlers.activeEditLens(in: state) else { return true }
        let current = lens.get(state)
        guard !current.isSecure, current.hasAnySelection else { return true }
        if custom == nil {
            if current.hasExtraCarets {
                recordCopy(ClipboardContent(current.selectedAll()))
            } else {
                let plain = el._cold?.pillCopyTextLookup.map { current.selectedWithPills($0) } ?? current.selectedText
                let html = current.isRichEnabled ? current.selectedHTML() : ""
                recordCopy(ClipboardContent(plain, html: html.isEmpty ? nil : html))
            }
        }
        if cut {
            var next = current
            next.insert("")
            selectionState.pendingFollowCaret = true
            caretBlinkMachine.activity()
            deliverInputEdit(el: el, previousEdit: current, newEdit: next, editLens: lens, at: now)
        }
        return true
    }
}
