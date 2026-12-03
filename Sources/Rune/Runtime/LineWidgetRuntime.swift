// Runtime side of `El::line_widget` (upstream 8f48c9eb7): pointer routing into widget gaps
// (`input/hit.rs::is_line_widget_child`) and nearest-line hit-testing across gaps
// (`layout/cursor.rs::line_for_offset`). Gap placement in the layout is
// `Layout/RuntimeLayout.swift` (`place_line_widgets`); the gapped text layout is
// `ShapedText.withLineWidgetGaps` (rune-text side, S2).

extension Runtime {
    /// Whether `node` is a direct `El.lineWidget` child of a text field: presses in the widget gap
    /// belong to the widget (or its interactive descendants), never falling through to the
    /// enclosing field's caret (`is_line_widget_child`).
    internal func isLineWidgetChild(_ node: FlatNode) -> Bool {
        guard let parent = node.parentIndex, parent < flatNodes.count else { return false }
        let parentEl = flatNodes[parent].el
        return parentEl.hasEditLens && parentEl.hasLineWidgets
    }

    /// The visual line a press at text-local `localY` (points) lands on in a gapped field layout:
    /// inside a line that line; in a widget gap the nearer line, ties going up; below the last
    /// line the last line (`TextFlow::line_for_offset` + caret fallback).
    internal static func lineWidgetHitLine(_ shaped: ShapedText, localY: Float) -> Int {
        let n = shaped.cursorLineCount
        guard n > 0 else { return 0 }
        let tops = (0..<n).map { shaped.lineTopPt($0) }
        let bottoms = (0..<n).map { shaped.lineTopPt($0) + shaped.lineBoxHeightPt($0) }
        return LineWidgetLayout.lineForOffset(localY, tops: tops, bottoms: bottoms) ?? (n - 1)
    }
}
