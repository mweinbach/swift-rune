public extension InputMode {
    func asHTML() -> String { htmlValue }
}

public extension Autofill {
    func asHTML() -> String { htmlValue }
}

/// The published edit can be a copy with field options already applied.
/// Compare against the app's source edit before writing a tracked model.
internal struct InputModelFlags: Equatable {
    let focused: Bool
    let composing: Bool
    let singleLine: Bool
    let secure: Bool
    let revealed: Bool
    let lineHomeEnd: Bool

    init(_ edit: TextEdit) {
        focused = edit.focused
        composing = edit.isComposing
        singleLine = !edit.multiline
        secure = edit.isSecure
        revealed = edit.isRevealed
        lineHomeEnd = edit.lineHomeEnd
    }

    func needsOverride<State>(_ el: borrowing El<State>, singleLine displayMode: Bool) -> Bool {
        if el.isSecure && !secure { return true }
        if let value = el.revealedOverride, value != revealed { return true }
        if let value = el._cold?.lineHomeEnd, value != lineHomeEnd { return true }
        return (focused || secure) && singleLine != displayMode
    }
}

extension Runtime {
    /// Apply an override through the original lens only on an actual change.
    /// Omitted reveal and line-mode builders defer to the app's editor.
    @discardableResult
    internal func syncFieldOverrides(_ index: Int) -> Bool {
        let el = flatNodes[index].el
        let handlers = el.handlers
        guard let lens = handlers.modelEditLens, handlers.editIsAvailable?(state) != false else { return false }
        var edit = lens.get(state)
        let old = InputModelFlags(edit)
        edit.applyFieldLineMode(singleLine: el.fieldSingleLine)
        guard old.needsOverride(el, singleLine: !edit.multiline) else { return false }
        if el.isSecure { edit.isSecure = true }
        if let reveal = el.revealedOverride { edit.isRevealed = reveal }
        if let ends = el._cold?.lineHomeEnd { edit.lineHomeEnd = ends }
        guard InputModelFlags(edit) != old else { return false }
        writeEdit(edit, through: lens, source: index)
        return true
    }
}
