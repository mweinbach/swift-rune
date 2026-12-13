public extension El {
    /// Select the whole editor on a keyboard, autofocus or programmatic
    /// focus move. Pointer placement and an active IME composition win.
    func selectAllOnFocus(_ enabled: Bool = true) -> Self {
        guard hasEditLens else { return self }
        var copy = self
        copy.runtimeExtras["input.selectAllOnFocus"] = enabled ? true : nil
        return copy
    }

    var selectsAllOnFocus: Bool { runtimeExtra("input.selectAllOnFocus") as? Bool == true }
}

extension Runtime {
    /// Run before notifying a newly focused editor so focus callbacks can
    /// inspect or replace the resulting selection. A repeat request is inert.
    internal func selectAllForMovedFocus(_ path: String?) {
        guard let path, focusedPath != path, let el = focusedInputElement(at: path),
              el.selectsAllOnFocus, el.hasEditAccess, !el.a11yDisabled,
              let lens = el.handlers.activeEditLens(in: state) else { return }
        var edit = lens.get(state)
        guard !edit.isComposing,
              edit.anchor != 0 || edit.cursor != edit.text.utf8.count || !edit.secondaryCaretsStorage.isEmpty else { return }
        edit.selectAll()
        writeEdit(edit, through: lens, path: path)
        accessibilityProjectionCache = nil
        needsCommit = true
    }
}
