import Foundation
import Rune

// Element tree construction and handler wiring for `CodeEditor`
// (`crates/rune-kit/src/code_editor/view.rs`, upstream `9c9667f5c`).

extension CodeEditor {
    /// Builds the code editor element tree using tokens from `k`. Pass `cx` so the boxed field
    /// shell can draw its focused state (Rust reads `TextEdit::focused`).
    public func build(_ k: Kit, cx: Cx<State>? = nil) -> El<State> {
        let c = k.c
        let padY = CodeEditorLayout.padY
        let padX = CodeEditorLayout.padX
        let inputKey = CodeEditorLayout.inputKey
        let disabled = visualState == .disabled
        let style = styleValue ?? k.ty.mono
        let linePx = style.resolvedLineHeight
        let red = isInvalid && !disabled && (k.invalidText || isPlain)
        let ink = red ? c.danger.fg : c.textBase
        let hint = red ? c.danger.fg : c.textFaint

        // Active line and display text for gutter alignment.
        let edit = self.edit
        let displayText = edit.displayString
        let activeLine = edit.ceLineOfByte(edit.cursor)

        // Compute wrap width for soft-wrap gutter alignment when wrapping is enabled.
        let siteKey = "\(site)|\(labelText ?? "")|\(languageName ?? "")"
        let estimatedGutter: Float = showsLineNumbers
            ? CodeEditorGutterPlan.build(displayText, style, activeLine, nil).gutterWidth
            : 0.0
        var runtimeId: UInt64 = 0
        if let rid = currentRuntimeId() { runtimeId = rid }
        let wrapWidth: Float? = wraps
            ? (CodeEditorGutter.cachedWrapWidth(runtimeId, siteKey)
                ?? widthValue.map { max($0 - estimatedGutter - 2.0 * padX, 1.0) })
            : nil
        let plan = CodeEditorGutterPlan.build(displayText, style, activeLine, wrapWidth)

        // Syntax highlighting spans (cached per revision) + user spans.
        let theme = syntaxThemeValue ?? SyntaxTheme.fromKit(k)
        let syntaxSpans = CodeEditorHighlight.resolveSpans(highlightSource, languageName, theme, edit.text)
        var spans: [RichSpan] = []
        spans.reserveCapacity(syntaxSpans.count + extraSpans.count)
        spans.append(contentsOf: syntaxSpans)
        spans.append(contentsOf: extraSpans)

        // Inner text_input setup.
        let minInner: Float
        if let h = heightValue {
            minInner = max(h - 2.0 * padY, linePx)
        } else if let h = maxHeightValue {
            minInner = min(Float(rowCount) * linePx, max(h - 2.0 * padY, linePx))
        } else {
            minInner = Float(rowCount) * linePx
        }

        let snapshot = edit
        let access: EditAccessor<State>
        if let lens {
            access = editAccess(get: lens.get, set: lens.set)
        } else {
            access = editAccess(get: { _ in snapshot }, set: { _, _ in })
        }
        var field: El<State> = Rune.textInput(key: inputKey, access)
            .font(style)
            .color(ink)
            .richStyle(kitRichStyle(k))
            .placeholder(placeholderText, color: hint)
            .caret(ink, selection: k.selection())
            .wFull()
            .minH(minInner)
            .lineHomeEnd(usesLineHomeEnd)
            .revealCaretOnFocus(revealsCaretOnFocus)
            .spellcheck(isSpellcheck)
            .invalid(isInvalid)
            .readOnly(isReadOnly)
            .focusRing(0, offset: 0, .transparent)
        // `name_field`: the label, else the placeholder, names the editor.
        if let labelText, !labelText.isEmpty {
            field = field.label(labelText)
        } else if !placeholderText.isEmpty {
            field = field.label(placeholderText)
        }
        field = field.description(descriptionText ?? "").disabled(disabled)
        if disabled || lens == nil {
            field = field.withoutEditAccess()
        }
        if !wraps {
            field = field.nowrap()
        } else {
            field = field.onLayoutAny { rect, tx in
                if rect.count < 3 || !CodeEditorGutter.updateWrapWidth(runtimeId, siteKey, rect[2]) {
                    tx.liveOnly()
                }
            }
        }
        if !spans.isEmpty {
            field = field.spans(spans)
        }
        if !lineFillsList.isEmpty {
            field = field.lineFills(lineFillsList)
        }
        if let caretColorValue {
            field = field.caretColor(caretColorValue)
        }
        if let caretBlinkValue {
            field = field.caretBlink(caretBlinkValue)
        }
        if let selectionColorValue {
            field = field.selectionColor(selectionColorValue)
        }
        if let selectionStyleValue {
            field = field.selectionStyle(selectionStyleValue)
        }

        // Paint-only matching bracket highlights (zero text reshaping).
        if highlightsMatchingBrackets && !disabled && !edit.ceIsComposing && edit.anchor == edit.cursor,
           let pair = CodeEditorBrackets.findMatchingBracket(Array(edit.text.utf8), edit.cursor) {
            let open: Int = pair.0
            let close: Int = pair.1
            let bg = c.borderFocus.alpha(k.dark ? 0.24 : 0.16)
            let ring = c.borderFocus.alpha(k.dark ? 0.55 : 0.45)
            field = field.textHighlights([
                TextHighlight(open..<(open + 1), bg: bg).ring(ring, width: 1.0).pad(0.5).radius(2.0).vpad(0.0),
                TextHighlight(close..<(close + 1), bg: bg).ring(ring, width: 1.0).pad(0.5).radius(2.0).vpad(0.0),
            ])
        }

        // Attach interactive handlers when enabled.
        if !disabled {
            field = attachHandlers(field)
        }

        // Active-line highlight colour (subtle layer tint that works in light & dark themes).
        let activeBg: Color? = (highlightsActiveLine && !disabled)
            ? c.hover.alpha(k.dark
                ? min(max(c.hover.a * 1.1, 0.05), 0.14)
                : min(max(c.hover.a * 1.1, 0.04), 0.10))
            : nil

        var codePane: El<State> = col()
            .key("code-pane")
            .py(padY)
            .px(padX)
        if !wraps {
            codePane = codePane.wFull()
        }
        if let bg = activeBg {
            codePane = codePane.child(
                el()
                    .key("active-line")
                    .pin(top: padY + plan.activeY, right: 0.0, left: 0.0)
                    .h(plan.activeH)
                    .bg(bg)
                    .motion(Spring.none)
                    .motionIntent(.step)
            )
        }
        codePane = codePane.child(field)

        let barStyle: KitScrollBarStyle?
        switch scrollBarMode {
        case .none: barStyle = nil
        case .kit: barStyle = KitScrollBarStyle.fromKit(k)
        case .styled(let s): barStyle = s
        }

        let codeSlot: El<State>
        if wraps {
            codeSlot = codePane.grow(1.0).shrink(1.0).minW(0.0)
        } else {
            let xVp: El<State> = col()
                .key("scroll-x")
                .grow(1.0)
                .shrink(1.0)
                .minW(0.0)
                .scrollX()
                .child(codePane)
            if let s = barStyle {
                codeSlot = xVp.scrollBarStyled(s.horizontal(), viewportKey: "scroll-x")
            } else {
                codeSlot = xVp
            }
        }

        var body: El<State> = row().key("body").wFull().itemsStart()
        if showsLineNumbers {
            let gutter: El<State> = CodeEditorGutter.buildGutter(k, plan, style, padY, minInner, activeBg)
            body = body.child(gutter)
        }
        body = body.child(codeSlot)

        let content: El<State>
        if let h = heightValue {
            let vpH = max(h, linePx + 2.0 * padY)
            let vp: El<State> = col()
                .key("scroll")
                .wFull()
                .h(vpH)
                .scroll(ScrollSpec(stickBottom: false))
                .child(body)
            if let s = barStyle { content = vp.scrollBarStyled(s) } else { content = vp }
        } else if let h = maxHeightValue {
            let maxH = max(h, linePx + 2.0 * padY)
            let minH = min(minInner + 2.0 * padY, maxH)
            let vp: El<State> = col()
                .key("scroll")
                .wFull()
                .shrink(1.0)
                .minH(minH)
                .maxH(maxH)
                .scroll(ScrollSpec(stickBottom: false))
                .child(body)
            if let s = barStyle { content = vp.scrollBarStyled(s) } else { content = vp }
        } else {
            content = body.minH(minInner + 2.0 * padY)
        }

        var root: El<State> = col().role(.textInput).child(content)
        if !isPlain {
            root = root.clipRounded(k.fieldMetrics().radius)
        }
        if let w = widthValue {
            root = root.w(w)
        } else {
            root = root.wFull()
        }
        let focused = (cx?.isFocused(inputKey) ?? false) && !disabled
        return applyFieldShell(k, root, plain: isPlain, state: visualState, invalid: isInvalid, focused: focused)
    }

    /// Wires the app handlers onto the inner `textInput` (`view.rs` handler block + `bind.rs`).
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
        let lensGet: ((State) -> TextEdit)? = lens?.get
        let lensSet: ((inout State, TextEdit) -> Void)? = lens?.set
        let userKey = onKeyHandler
        let submitForKey = onSubmitHandler
        let changeForKey = onChangeHandler
        let selForKey = onSelectionHandler

        if let f = onSubmitHandler {
            field = field.onSubmit { s, _, tx in f(&s, &tx) }
        }
        if userKey != nil || submitForKey != nil || (!readOnly && lensGet != nil) {
            field = field.onInputKey { s, ev, tx in
                if let hook = userKey, hook(&s, ev, &tx) {
                    return true
                }
                // TODO(core API): upstream's runtime submits a multi-line field on Cmd/Ctrl+Enter
                // (`El::on_submit`); Swift `TextEdit.handleKey` ignores primary-command Enter, so
                // the editor submits here until the core text input does.
                if let submit = submitForKey, ev.key == .enter, ev.mods.primaryCommand,
                   !ev.mods.shift, !ev.mods.alt {
                    submit(&s, &tx)
                    return true
                }
                if readOnly {
                    return false
                }
                guard let get = lensGet, let set = lensSet else { return false }
                let before = get(s)
                var e = before
                let handled = codeEditorHandleKey(&e, ev, editOpts)
                if !handled {
                    return false
                }
                set(&s, e)
                let after = get(s)
                let textChanged = after.text != before.text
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
        if let f = onPasteHandler {
            field = field.onInputPaste(f)
        }
        if let f = onCopyHandler {
            field = field.onInputCopy(f)
        }
        if let f = onSecondaryHandler {
            field = field.onSecondaryClick(f)
        }
        if let cfg = fieldMenuConfig {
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
