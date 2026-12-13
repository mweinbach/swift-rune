// `El::line_widget` full-width block widgets in a multi-line `textInput` (upstream 8f48c9eb7,
// `el/pills.rs`, `el/input.rs` `line_widgets`, `el/text/pills.rs` display mapping). The El
// records `LineWidgetRun`s anchored at model bytes and appends each widget as a child; the
// runtime maps the anchors to display bytes (`TextEdit.displayLineWidgets`), opens the gaps in
// the field's text layout (`ShapedText.withLineWidgetGaps`, rune-text side, S2), places the
// children in them (`commit/inline.rs::place_line_widgets`) and routes presses there to the
// child (`input/hit.rs::is_line_widget_child`).

internal enum LineWidgetExtrasKey {
    static let runs = "lineWidget.runs"
}

extension El {
    /// Reserves a full-width vertical gap of `height` logical points immediately below the visual
    /// line holding UTF-8 byte offset `at` of a multi-line `textInput`, and lays `child` out
    /// inside that gap (block widgets such as rendered images, diagrams, or tables in a Markdown
    /// editor).
    ///
    /// The gap is display-only: the field's text, selection, copy, undo, IME composition, and
    /// accessible value are unchanged. Subsequent lines, carets, selection rectangles, and pointer
    /// hit-tests shift down by the cumulative height of preceding widgets, and Up/Down arrow
    /// navigation skips cleanly across the gap. Presses, hover, and focus inside the gap reach
    /// `child` (and its interactive descendants) directly instead of moving the field's caret, and
    /// `child` scrolls and reflows in lockstep with the text.
    ///
    /// `at` is a UTF-8 byte offset in the field's `TextEdit.text` (`0...text.utf8.count` on a
    /// scalar boundary) and shifts automatically across concealed ranges and any active IME
    /// preedit. Multiple widgets on the same line stack top-to-bottom in call order. On a
    /// non-`textInput`, `El.singleLine`, `El.secure`, or non-positive or non-finite `height`,
    /// this is a no-op. The El holds no text, so an out-of-range / mid-scalar `at` is checked
    /// against the bound edit at layout: such a widget is not placed (`El::line_widget`).
    public func lineWidget(at: Int, height: Float, child: El<State>) -> El<State> {
        lineWidgetWithHeight(at: at, height: .fixed(height), child: child)
    }

    /// Measure a full-width child at the field's current content width and
    /// reserve that height below the line containing this model byte.
    public func lineWidgetAuto(at: Int, child: El<State>) -> El<State> {
        lineWidgetWithHeight(at: at, height: .auto, child: child)
    }

    /// Attach a block to a multiline input with a fixed or measured height.
    /// As for `lineWidget`, the anchor must be a UTF-8 scalar boundary.
    public func lineWidgetWithHeight(at: Int, height: LineWidgetHeight, child: El<State>) -> El<State> {
        guard at >= 0, hasEditLens, !isSingleLineInput, !isSecure else { return self }
        var copy = self
        let ord = copy.children.count
        var runs = copy.lineWidgetRuns
        switch height {
        case .fixed(let points):
            guard points.isFinite && points > 0 else { return self }
            copy.children.append(child.wFull().h(points))
            runs.append(LineWidgetRun(at: at, height: points, child: ord))
        case .auto:
            copy.children.append(child.wFull())
            runs.append(LineWidgetRun(at: at, height: 0, child: ord, auto: true))
        }
        copy.ensureCold().runtimeExtras[LineWidgetExtrasKey.runs] = runs
        return copy
    }

    /// Model-byte widget slots recorded by `lineWidget(at:height:child:)`, in call order.
    internal var lineWidgetRuns: [LineWidgetRun] {
        _cold?.runtimeExtras[LineWidgetExtrasKey.runs] as? [LineWidgetRun] ?? []
    }

    /// Whether this field reserves any line-widget gaps.
    internal var hasLineWidgets: Bool {
        guard let cold = _cold, !cold.runtimeExtras.isEmpty else { return false }
        return !lineWidgetRuns.isEmpty
    }

    internal var hasAutoLineWidgets: Bool {
        hasEditLens && lineWidgetRuns.contains { $0.auto }
    }

    /// The authored element stays independent of the layout pass. Publish
    /// resolved gaps on the flattened copy so every text geometry consumer
    /// uses the exact same heights as placement, including snapshots and IME.
    internal mutating func applyMeasuredLineWidgets(_ children: [LayoutEngine.ResultNode]) {
        var runs = lineWidgetRuns
        for i in runs.indices where runs[i].auto {
            let ord = runs[i].child
            let height = children.indices.contains(ord) ? children[ord].layout.localSize.y : 0
            runs[i].height = height.isFinite && height > 0 ? height : 0
        }
        ensureCold().runtimeExtras[LineWidgetExtrasKey.runs] = runs
    }

    /// Whether direct child `ord` is a line widget's child (`is_line_widget_child`).
    internal func isLineWidgetChild(_ ord: Int) -> Bool {
        lineWidgetRuns.contains { $0.child == ord }
    }

    /// `El.singleLine` / `El.secure` after `lineWidget`: the widgets and their children go
    /// (`drop_widget_children`).
    internal mutating func dropLineWidgetChildren() {
        let runs = lineWidgetRuns
        guard !runs.isEmpty else { return }
        let ords = Set(runs.map(\.child))
        children = children.enumerated().filter { !ords.contains($0.offset) }.map(\.element)
        ensureCold().runtimeExtras[LineWidgetExtrasKey.runs] = nil
    }

    /// The widget slots the field lays out now, as display bytes of `displayText`: none on a
    /// single-line or secure field, and none whose model anchor is past the text or inside a
    /// scalar (`line_widget` validity, checked here since the El carries no text).
    internal func displayLineWidgetRuns(edit: TextEdit, displayText: String) -> [LineWidgetRun] {
        let runs = lineWidgetRuns
        guard !runs.isEmpty, edit.multiline, !edit.isSecure, !isSecure else { return [] }
        let utf8 = edit.text.utf8
        let valid = runs.filter { w in
            guard w.at <= utf8.count else { return false }
            let idx = utf8.index(utf8.startIndex, offsetBy: w.at)
            return idx.samePosition(in: edit.text.unicodeScalars) != nil
        }
        // The drawn text is the model text (no transforms, no inline preedit): anchors stay put.
        if displayText.utf8.elementsEqual(utf8) { return valid }
        return edit.displayLineWidgets(valid, displayText: displayText)
    }
}
