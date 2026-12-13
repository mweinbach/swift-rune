#if !RuneKitCoreOnly || RuneKitCodeEditor
import Foundation
import Rune

// Element tree construction and handler wiring for `CodeEditor`
// (`crates/rune-kit-core/src/code_editor/view.rs`).

extension CodeEditor {
    /// Builds the code editor element tree using tokens from `k`. Pass `cx` so the boxed field
    /// shell can draw its focused state (Rust reads `TextEdit::focused`).
    public func build(_ k: Kit, cx: Cx<State>? = nil) -> El<State> {
        let c = k.c
        let inputKey = CodeEditorLayout.inputKey
        let disabled = visualState == .disabled
        let style = surface.styleValue ?? k.ty.mono
        let linePx = style.resolvedLineHeight
        let red = isInvalid && !disabled && (k.invalidText || surface.isPlain)
        let ink = red ? c.danger.fg : c.textBase
        let hint = red ? c.danger.fg : k.fieldPlaceholderColor()

        let edit = self.edit
        let active = highlightsActiveLine && !disabled
        let highlightLine = surface.showsLineNumbers || active ? edit.ceLineOfByte(edit.cursor) : nil
        let plan = surface.plan(source: edit.text, style: style, edit: edit, activeLine: highlightLine)
        let spans = surface.spans(k, source: edit.text)
        let minInner = surface.minimumHeight(linePx)
        let access: OptionalEditAccessor<State>
        if let lens {
            access = editAccessOpt(get: lens.get, set: lens.set)
        } else {
            access = editAccessOpt(get: { _ in edit }, set: { _, _ in })
        }
        var field: El<State> = Rune.textInput(key: inputKey, access)
            .dir(.ltr).font(style)
            .color(ink)
            .richStyle(kitRichStyle(k))
            .placeholder(placeholderText, color: hint)
            .caret(ink, selection: k.selection())
            .wFull()
            .minH(minInner)
            .lineHomeEnd(usesLineHomeEnd)
            .revealCaretOnFocus(revealsCaretOnFocus)
            .spellcheck(isSpellcheck).textSubstitutions(.none)
            .trailingSpaceOnDoubleClick(doubleClickSpace)
            .invalid(isInvalid)
            .readOnly(isReadOnly)
            .focusRing(0, offset: 0, .transparent)
        // `name_field`: the label, else the placeholder, names the editor.
        if let labelText = surface.labelText, !labelText.isEmpty {
            field = field.label(labelText)
        } else if !placeholderText.isEmpty {
            field = field.label(placeholderText)
        }
        field = field.description(surface.descriptionText ?? "").disabled(disabled)
        if disabled || lens == nil {
            field = field.withoutEditAccess()
        }
        if !surface.wraps {
            field = field.nowrap()
        } else if surface.wrapAnywhere {
            field = field.wrapAnywhere()
        }
        field = surface.observeLayout(field, plan: plan)
        if !spans.isEmpty { field = field.spans(spans) }
        if !plan.concealed.isEmpty { field = field.conceal(plan.concealed) }
        if !surface.lineFillsList.isEmpty { field = field.lineFills(surface.lineFillsList) }
        if let caretStyleValue { field = field.caretStyle(caretStyleValue) }
        if fieldMenuDisabled { field = field.withoutFieldMenu() }
        if let caretColorValue {
            field = field.caretColor(caretColorValue)
        }
        if let caretBlinkValue {
            field = field.caretBlink(caretBlinkValue)
        }
        if let selectionColorValue = surface.selectionColorValue {
            field = field.selectionColor(selectionColorValue)
        }
        if let selectionStyleValue = surface.selectionStyleValue {
            field = field.selectionStyle(selectionStyleValue)
        }

        // Keep user paint order and overlay the matching pair without reshaping.
        var highlights = surface.textHighlights
        if highlightsMatchingBrackets && !disabled && !edit.ceIsComposing && edit.anchor == edit.cursor,
           let pair = CodeEditorBrackets.findMatchingBracket(Array(edit.text.utf8), edit.cursor) {
            let open: Int = pair.0
            let close: Int = pair.1
            let bg = c.borderFocus.alpha(k.dark ? 0.24 : 0.16)
            let ring = c.borderFocus.alpha(k.dark ? 0.55 : 0.45)
            highlights.append(contentsOf: [
                TextHighlight(open..<(open + 1), bg: bg).ring(ring, width: 1.0).pad(0.5).radius(min(kitNonNeg(k.radius.xs), 2)).vpad(0.0),
                TextHighlight(close..<(close + 1), bg: bg).ring(ring, width: 1.0).pad(0.5).radius(min(kitNonNeg(k.radius.xs), 2)).vpad(0.0),
            ])
        }

        if !highlights.isEmpty { field = field.textHighlights(highlights) }

        // Attach interactive handlers when enabled.
        if !disabled {
            field = attachHandlers(field)
        }

        let content = surface.content(
            k, code: field, plan: plan, style: style, active: active, stretch: false, disabled: disabled
        )
        var root: El<State> = col().role(.textInput).dir(.ltr).child(content)
        if !surface.isPlain && surface.internalScroll { root = root.clipRounded(k.fieldMetrics().radius) }
        if let width = surface.widthValue { root = root.w(width) } else { root = root.wFull() }
        let focused = (cx?.isFocused(inputKey) ?? false) && !disabled
        return applyFieldShell(k, root, plain: surface.isPlain, state: visualState, invalid: isInvalid, focused: focused)
    }

    /// Wires the app handlers onto the inner `textInput` (`view.rs` handler block).
    private func attachHandlers(_ input: El<State>) -> El<State> {
        var field = input
        let editOpts = CodeEditorEditOptions(
            indent: indentStyle,
            indentWithTab: indentsWithTab,
            autoIndent: autoIndents,
            autoClosePairs: autoClosesPairs
        )
        let readOnly = isReadOnly
        // Split the optional closure tuple into separate optionals: capturing the tuple itself in
        // the key closure trips an IRGen "Invalid bitcast" verifier failure in Swift 6.4.
        let lensGet = lens?.get
        let lensSet: ((inout State, TextEdit) -> Void)? = lens?.set
        let userKey = onKeyHandler
        let changeForKey = onChangeHandler
        let selForKey = onSelectionHandler

        if let f = onSubmitHandler {
            field = field.onSubmit { s, _, tx in f(&s, &tx) }
        }
        if userKey != nil || (!readOnly && lensGet != nil) {
            field = field.onInputKey { s, ev, tx in
                if let hook = userKey, hook(&s, ev, &tx) {
                    return true
                }
                if readOnly {
                    return false
                }
                guard let get = lensGet, let set = lensSet else { return false }
                guard let before = get(s) else { return false }
                var e = before
                let handled = codeEditorHandleKey(&e, ev, editOpts)
                if !handled {
                    return false
                }
                set(&s, e)
                guard let after = get(s) else { return true }
                let textChanged = !after.text.utf8.elementsEqual(before.text.utf8)
                let selChanged = after.anchor != before.anchor || after.cursor != before.cursor
                if textChanged, let f = changeForKey {
                    f(&s, &tx)
                }
                if selChanged, let f = selForKey {
                    f(&s, &tx)
                }
                return true
            }
        }
        if let f = onChangeHandler {
            field = field.onInputChange(f)
        }
        if let f = onSelectionHandler {
            field = field.onInputSelection(f)
        }
        if let f = inputPressHandler { field = field.onInputPress(f) }
        if let f = onPasteHandler {
            field = field.onInputPaste(f)
        }
        if let f = onCopyHandler {
            field = field.onInputCopy(f)
        }
        if let f = onSecondaryHandler {
            field = field.onSecondaryClick(f)
        }
        if !fieldMenuDisabled, let cfg = fieldMenuConfig {
            let build = cfg.0
            let onPick = cfg.1
            field = field.fieldMenu(build, onPick: onPick)
        }
        if let f = onBlurHandler {
            field = field.onFocusLost(f)
        }
        if let f = onFocusChangeHandler {
            field = field.onFocusChange(f)
        }
        return field
    }
}
#endif
