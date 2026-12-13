import RuneMotion

extension TextEdit {
    /// Compare all model carets after callbacks, excluding navigation-only
    /// state such as affinity or the preferred column for a vertical move.
    internal func selectionDiffers(from other: borrowing TextEdit) -> Bool {
        guard anchor == other.anchor && cursor == other.cursor else { return true }
        return !secondaryCaretsStorage.elementsEqual(other.secondaryCaretsStorage) {
            $0.anchor == $1.anchor && $0.focus == $1.focus
        }
    }
}

extension Runtime {
    internal func notifyInputSelectionChange(_ el: borrowing El<State>, at now: Double) {
        guard let handler = el.handlers.onInputSelection else { return }
        var tx = makeTx(at: now, sourcePath: focusedPath)
        invokeInputHandler(&tx, handler)
        applyTx(tx, at: now, markDirtyIfNotLiveOnly: !tx.liveOnlyRequested)
    }

    /// Resolve the event before focus, scroll-to-caret, hover and held-press
    /// bookkeeping have a chance to mutate the field.
    internal func interceptInputPress(
        node: FlatNode, point: Vec2, rawLocal: Vec2, mods: Mods, at now: Double, touch: Bool
    ) -> Bool {
        guard node.el.hasEditLens else { return false }
        guard !node.effectiveInert, !node.el.a11yDisabled,
              let lens = node.el.handlers.activeEditLens(in: state) else { return true }
        let handlers = node.el.handlers
        guard handlers.onPillPress != nil || handlers.onInputPress != nil else { return false }
        let scale = presentedScales[node.path] ?? Vec2(1, 1)
        let local = Vec2(rawLocal.x / (abs(scale.x) > 1e-6 ? scale.x : 1),
                         rawLocal.y / (abs(scale.y) > 1e-6 ? scale.y : 1))
        let size = Vec2(node.targetRect.width, node.targetRect.height)
        let press = PointerPress(window: point, local: local, elementSize: size, mods: mods, clicks: clickCount)
            .withTelemetry(currentPointerTelemetry.withTouch(touch))
        if !mods.shift, let pill = handlers.onPillPress, let id = inputPillAt(node.index, x: point.x, y: point.y) {
            var tx = makePressTx(at: now, button: .primary, mods: mods, source: node.index)
            let handled = Tx.took(invokeInputHandler(&tx, element: node.path, onFailure: true) { state, tx in pill(&state, id, press, &tx) }, &tx)
            applyTx(tx, at: now, markDirtyIfNotLiveOnly: handled && !tx.liveOnlyRequested)
            if handled || handlers.editIsAvailable?(state) == false { return true }
        }
        guard let callback = handlers.onInputPress else { return false }
        let edit = lens.get(state)
        guard edit.preedit == nil else { return false }
        let pointer = press.event(pressing: true)
        let hit = node.el.isSecure || edit.isSecure || !point.x.isFinite || !point.y.isFinite
            ? nil : inputHit(node: node, windowPos: point, edit: edit, glyph: true)
        let input = InputPress(point: press, pointer: pointer, offset: hit?.hit.utf8Offset, glyphOffset: hit?.glyph)
        var tx = makePressTx(at: now, button: .primary, mods: mods, source: node.index)
        let handled = Tx.took(invokeInputHandler(&tx, element: node.path, onFailure: true) { state, tx in callback(&state, input, &tx) }, &tx)
        applyTx(tx, at: now, markDirtyIfNotLiveOnly: handled && !tx.liveOnlyRequested)
        return handled || handlers.editIsAvailable?(state) == false
    }

    /// The nearest caret can sit on the trailing edge of a grapheme, including
    /// at a replacement boundary. Require the actual range box to contain the
    /// point before reporting a glyph and return its leading model byte.
    internal func inputGlyphHit(
        in shaped: ShapedText, display: String, line: Int, nearest: Int, x: Float, y: Float
    ) -> Int? {
        guard !display.isEmpty, line >= 0, line < shaped.cursorLineCount else { return nil }
        let bytes = display.utf8
        let index = bytes.index(bytes.startIndex, offsetBy: min(max(0, nearest), bytes.count))
        guard let at = index.samePosition(in: display) else { return nil }
        func contains(_ start: String.Index) -> Int? {
            guard start != display.endIndex, !display[start].isNewline else { return nil }
            let lo = bytes.distance(from: bytes.startIndex, to: start)
            let hi = lo + display[start].utf8.count
            let boxes = textSystem.selectionRects(in: shaped, lines: line..<(line + 1),
                                                  utf8Range: lo..<hi, pixelScale: pixelScale)
            return boxes.contains { box in
                x >= box.x && x <= box.x + box.z && y >= box.y && y <= box.y + box.w
            } ? lo : nil
        }
        if let hit = contains(at) { return hit }
        return at > display.startIndex ? contains(display.index(before: at)) : nil
    }

    internal func trailingSpaceOnDoubleClickFor(_ index: Int) -> Bool {
        var next: Int? = index
        while let i = next, flatNodes.indices.contains(i) {
            if let enabled = flatNodes[i].el._cold?.trailingSpaceOnDoubleClick { return enabled }
            next = flatNodes[i].parentIndex
        }
        return true
    }

    /// The word under a painted cluster. A context-menu hold or a held drag
    /// selects just this unit, regardless of the double-click policy.
    internal func inputWordUnit(_ edit: TextEdit, model: Int, display: Int) -> (Int, Int) {
        if let pill = edit.pills.first(where: { $0.range.contains(model) }) {
            return (pill.range.lowerBound, pill.range.upperBound)
        }
        if let range = edit.replacementAtDisplay(display) {
            return (range.lowerBound, range.upperBound)
        }
        let range = edit.hasDisplayTransforms
            ? edit.displayTransformUnit(atDisplay: display, paragraph: false)
            : SelectionMath.unitRange(in: edit.text, at: model, unit: .word)
        return edit.coverPills(range.0, range.1)
    }

    internal func inputWordRange(_ edit: TextEdit, model: Int, display: Int, nodeIndex: Int) -> (Int, Int) {
        let expanded = inputWordUnit(edit, model: model, display: display)
        if edit.pills.contains(where: { $0.range == expanded.0..<expanded.1 })
            || edit.replacementAtDisplay(display) != nil { return expanded }
        return SelectionMath.withTrailingSpace(in: edit.text, range: expanded,
                                                enabled: trailingSpaceOnDoubleClickFor(nodeIndex))
    }
}

extension SelectionMath {
    /// Windows takes following ASCII spaces and tabs with a word on double
    /// click. Newlines, whitespace-only units and drag targets stay unchanged.
    static func withTrailingSpace(in text: String, range: (Int, Int), enabled: Bool) -> (Int, Int) {
        #if os(Windows)
        withTrailingSpaceIf(in: text, range: range, enabled: enabled)
        #else
        range
        #endif
    }

    static func withTrailingSpaceIf(in text: String, range: (Int, Int), enabled: Bool) -> (Int, Int) {
        let bytes = text.utf8
        guard enabled, range.0 >= 0, range.1 > range.0, range.1 < bytes.count else { return range }
        let start = bytes.index(bytes.startIndex, offsetBy: range.0)
        var end = bytes.index(bytes.startIndex, offsetBy: range.1)
        guard !text[start..<end].allSatisfy({ $0.isWhitespace }) else { return range }
        while end < bytes.endIndex, bytes[end] == 32 || bytes[end] == 9 { bytes.formIndex(after: &end) }
        return (range.0, bytes.distance(from: bytes.startIndex, to: end))
    }
}
