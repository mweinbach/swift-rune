// View-only display transforms on a `textInput`: concealed byte ranges (`El::conceal`, upstream
// 226090a5e, `el/text/spans.rs`) and range replacement text (`El::replace_range` /
// `El::replace_ranges`, upstream 17b7cc5ac), plus the runtime side of `el/input.rs`'s
// `concealed_override` / `replacements_override` / `byte_order_override`: the field's El carries
// the ranges and every place the runtime turns the bound `TextEdit` into what the field shows,
// edits, hit-tests or exposes to accessibility applies them, then hands the app back its own
// `TextEdit` with its own transforms (`runtime/input/keys.rs` save/restore around edits).
//
// The transform model itself (`DisplayMap`, `TextEdit.setConcealed`/`setReplacements`/
// `setByteOrder`, offset mapping, caret stops) is rune-edit's (S2, `Edit/DisplayMap*.swift`);
// byte-order shaping and `El.textByteOrder(_:)` are rune-text's (S2, `Text/TextByteOrder.swift`).

/// What `El.replaceRange(_:_:)` / `El.replaceRanges(_:)` asked for: `replace_range` appends to the
/// edit's own replacements (`inp.edit.replacements().to_vec(); list.push(..)`), `replace_ranges`
/// replaces them.
internal struct EditReplacementOverride: Sendable, Equatable {
    /// Keep the bound edit's own replacements ahead of `list` (`replace_range` only).
    var keepsEditReplacements: Bool
    var list: [TextReplacement]
}

/// The bound edit's transforms before the field's El overrides were applied, to restore after an
/// edit (`saved_concealed` / `saved_replacements` / `saved_byte_order`, `runtime/input/keys.rs`).
internal struct EditDisplayTransformSave: Sendable {
    var concealed: [Range<Int>]?
    var replacements: [TextReplacement]?
    var byteOrder: Bool?
}

internal enum EditDisplayTransformKey {
    static let cases = "text.rangeCases"
    static let concealed = "editTransforms.concealed"
    static let replacements = "editTransforms.replacements"
}

extension El {
    /// Hide UTF-8 ranges while retaining authored text for copy. On static text selection,
    /// links and paint use displayed byte positions. Inputs also step the caret across
    /// hidden bytes and expose only their displayed value to accessibility.
    public func conceal(_ ranges: [Range<Int>]) -> El<State> {
        guard !isSecure else { return self }
        var copy = self
        if hasEditLens {
            copy.ensureCold().runtimeExtras[EditDisplayTransformKey.concealed] = ranges
        } else if let source = staticProjectionSource {
            let normalized = DisplayTransforms.canonicalizeConcealed(source, ranges)
            if !normalized.isEmpty {
                copy.runtimeExtras[EditDisplayTransformKey.concealed] = normalized
            } else if concealedOverride != nil {
                copy.runtimeExtras.removeValue(forKey: EditDisplayTransformKey.concealed)
            }
        }
        return copy
    }

    /// `conceal(_:)` over any sequence of byte ranges.
    public func conceal<S: Sequence>(_ ranges: S) -> El<State> where S.Element == Range<Int> {
        conceal(Array(ranges))
    }

    /// Draw `replacement` at model byte `range` in a field or static label.
    /// Appends to any existing replacements and keeps the authored text intact.
    public func replaceRange(_ range: Range<Int>, _ replacement: String) -> El<State> {
        guard !isSecure else { return self }
        if !hasEditLens {
            guard staticProjectionSource != nil else { return self }
            return replaceRanges((replacementsOverride?.list ?? []) + [TextReplacement(range, replacement)])
        }
        var next = replacementsOverride ?? EditReplacementOverride(keepsEditReplacements: true, list: [])
        next.list.append(TextReplacement(range, replacement))
        var copy = self
        copy.ensureCold().runtimeExtras[EditDisplayTransformKey.replacements] = next
        return copy
    }

    /// Draw arbitrary replacement strings in place of model byte ranges on a `textInput` without
    /// mutating `TextEdit.text`.
    ///
    /// Each replacement is measured at its own width and treated visually as an atomic unit for
    /// caret stepping, pointer hit-testing, selection, Backspace/Delete, and accessibility, while
    /// Copy, Cut, find, and undo operate on the original model bytes. Ranges compose with
    /// `El.conceal`, `El.spans`, and IME preedits. Ignored on `El.secure` fields
    /// (`El::replace_ranges`, upstream 17b7cc5ac).
    public func replaceRanges(_ replacements: [(Range<Int>, String)]) -> El<State> {
        replaceRanges(replacements.map { TextReplacement($0.0, $0.1) })
    }

    /// `replaceRanges(_:)` taking `TextReplacement` values.
    public func replaceRanges(_ replacements: [TextReplacement]) -> El<State> {
        guard !isSecure else { return self }
        var copy = self
        if !hasEditLens {
            guard let source = staticProjectionSource else { return self }
            let normalized = DisplayTransforms.canonicalizeReplacements(source, replacements)
            if !normalized.isEmpty {
                copy.runtimeExtras[EditDisplayTransformKey.replacements] =
                    EditReplacementOverride(keepsEditReplacements: false, list: normalized)
            } else if replacementsOverride != nil {
                copy.runtimeExtras.removeValue(forKey: EditDisplayTransformKey.replacements)
            }
            return copy
        }
        copy.ensureCold().runtimeExtras[EditDisplayTransformKey.replacements] =
            EditReplacementOverride(keepsEditReplacements: false, list: replacements)
        return copy
    }

    /// Ranges set by `conceal(_:)`, applied over the bound edit's own (`concealed_override`).
    internal var concealedOverride: [Range<Int>]? {
        _cold?.runtimeExtras[EditDisplayTransformKey.concealed] as? [Range<Int>]
    }

    /// Replacements set by `replaceRange` / `replaceRanges` (`replacements_override`).
    internal var replacementsOverride: EditReplacementOverride? {
        _cold?.runtimeExtras[EditDisplayTransformKey.replacements] as? EditReplacementOverride
    }

    /// `El.textByteOrder(true)` on a field: its edit steps in byte order too (`byte_order_override`).
    internal var byteOrderOverride: Bool? {
        textStyle.isByteOrder ? true : nil
    }

    /// Whether this field's El carries any view-only display transform for its edit.
    internal var hasEditDisplayOverrides: Bool {
        guard hasEditLens, let cold = _cold, !cold.runtimeExtras.isEmpty || textStyle.isByteOrder else { return false }
        return concealedOverride != nil || replacementsOverride != nil || byteOrderOverride != nil
    }

    /// Applies this field's view-only transforms to `edit` and returns what they replaced, or nil
    /// when the El carries none. Secure fields ignore concealment and replacements (the
    /// `TextEdit` setters drop them), as `El::secure` clears both overrides.
    @discardableResult
    internal func applyEditDisplayOverrides(to edit: inout TextEdit) -> EditDisplayTransformSave? {
        guard hasEditDisplayOverrides else { return nil }
        var save = EditDisplayTransformSave()
        let secure = isSecure || edit.isSecure
        if let ranges = concealedOverride, !secure {
            save.concealed = edit.concealed
            edit.setConcealed(ranges)
        }
        if let reps = replacementsOverride, !secure {
            save.replacements = edit.replacements
            edit.setReplacements(reps.keepsEditReplacements ? edit.replacements + reps.list : reps.list)
        }
        if let byteOrder = byteOrderOverride {
            save.byteOrder = edit.isByteOrder
            edit.setByteOrder(byteOrder)
        }
        return save
    }

    /// `edit` as this field shows it: with its El's view-only transforms applied.
    internal func withEditDisplayOverrides(_ edit: TextEdit) -> TextEdit {
        guard hasEditDisplayOverrides else { return edit }
        var copy = edit
        applyEditDisplayOverrides(to: &copy)
        return copy
    }

    /// A byte-order field or text lays out left to right whatever its ancestors' direction or a
    /// Ctrl+Shift forced direction (`DirEvent::of` byte-order arm, upstream 17b7cc5ac).
    internal func locksByteOrderLTR(state: State?) -> Bool {
        if textStyle.isByteOrder { return true }
        guard hasEditLens, let state, let edit = handlers.editLens?.get(state) else { return false }
        return edit.isByteOrder
    }
}

extension TextEdit {
    /// Hands the app back its own transforms after an edit made under a field's El overrides
    /// (`set_concealed(prev)` / `set_replacements(prev)` / `set_byte_order(prev)`).
    internal mutating func restoreDisplayTransforms(_ save: EditDisplayTransformSave?) {
        guard let save else { return }
        if let prev = save.concealed { setConcealed(prev) }
        if let prev = save.replacements { setReplacements(prev) }
        if let prev = save.byteOrder { setByteOrder(prev) }
    }

    /// The caret's display byte in the field's drawn text when display transforms are active,
    /// inside any IME preedit (`commit/text_layout.rs::caret_index`, 226090a5e).
    internal func transformedCaretDisplayIndex(contentLength: Int) -> Int {
        if let pre = preedit {
            let c = min(pre.cursor?.upperBound ?? pre.text.utf8.count, pre.text.utf8.count)
            return min(displayPreeditStart() + c, contentLength)
        }
        return min(displayIndex(forUTF8Offset: cursor), contentLength)
    }

    /// The word (or hard-line paragraph) unit under display byte `d` of a transformed field, as
    /// model bytes (`selection/click.rs::unit_at` display-transform branch, 226090a5e/17b7cc5ac):
    /// a double-click on a replacement selects it whole; otherwise the unit is found in the
    /// visible text and mapped back so it never starts or ends inside hidden bytes.
    internal func displayTransformUnit(atDisplay d: Int, paragraph: Bool) -> (Int, Int) {
        if !paragraph, let rep = replacementAtDisplay(d) {
            return (rep.lowerBound, rep.upperBound)
        }
        let disp = displayPlain()
        let probe = TextEdit(disp, multiline: true)
        let at = min(max(0, d), disp.utf8.count)
        let (da, db) = paragraph ? probe.hardLineParagraphRange(atUTF8Offset: at) : probe.wordUnitRange(atUTF8Offset: at)
        let (ma, mb) = (modelIndexStart(da), modelIndex(db))
        return ma < mb ? (ma, mb) : (modelIndex(da), modelIndexStart(db))
    }

    /// Model bytes for a reader's selection over display bytes of the field's exposed value
    /// (`a11y/actions.rs` SetTextSelection display-transform branch + `A11yAct::Select`).
    internal func modelSelection(forDisplay range: Range<Int>) -> (anchor: Int, focus: Int) {
        modelSelection(forDisplayAnchor: range.lowerBound, focus: range.upperBound)
    }

    /// The active end may precede the anchor. Keep both endpoints in display
    /// space until they have independently crossed any concealed ranges.
    internal func modelSelection(forDisplayAnchor anchor: Int, focus: Int) -> (anchor: Int, focus: Int) {
        guard hasDisplayTransforms else {
            return (clampScalarBoundary(anchor), clampScalarBoundary(focus))
        }
        let disp = displayPlain()
        func at(_ b: Int) -> Int {
            modelIndex(DisplayTransforms.floorCharBoundary(disp, min(max(0, b), disp.utf8.count)))
        }
        return (at(anchor), at(focus))
    }

    /// The value a field exposes to accessibility: only the visible text when display transforms
    /// are active (`a11y/text.rs` `set_value(display_plain())`, 226090a5e/17b7cc5ac).
    internal var a11yExposedText: String {
        hasDisplayTransforms ? displayPlain() : text
    }

    /// The field's selection over `a11yExposedText` as `[node, anchor, node, focus]`
    /// (`a11y/text.rs`: `display_index(anchor)` / `display_index(focus)`, 226090a5e).
    internal var a11yExposedSelection: [Int] {
        [0, displayIndex(forUTF8Offset: anchor), 0, displayIndex(forUTF8Offset: cursor)]
    }
}
