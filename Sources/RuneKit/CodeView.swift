#if !RuneKitCoreOnly || RuneKitCodeEditor
import Foundation
import Rune

/// Read-only, selectable source with optional syntax highlighting, folds and line numbers.
/// To embed consecutive virtual chunks, set the first line and pass the chunk's byte starts.
/// Explicit wrap width avoids waiting for a layout callback.
public struct CodeView<State> {
    private let source: String
    private var surface: CodeSurface<State>
    private var starts: [Int]?
    private var active: Int?
    private var isSelectable = true
    private var perLine = false

    public init(_ source: String, file: String = #fileID, line: UInt = #line, column: UInt = #column) {
        self.source = source
        surface = .init(site: "\(file):\(line):\(column)", rows: 1)
    }

    public func language(_ lang: String) -> Self {
        var copy = self
        copy.surface.languageName = lang.trimmingCharacters(in: .whitespaces).isEmpty ? nil : lang
        return copy
    }
    public func languageOpt(_ lang: String?) -> Self {
        var copy = self
        copy.surface.languageName = lang.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
        return copy
    }
    public func highlighter(_ highlighter: SyntaxHighlighter) -> Self {
        var copy = self
        copy.surface.highlightSource = .syntax(highlighter)
        return copy
    }
    public func highlightWith(
        file: StaticString = #fileID, line: UInt = #line, column: UInt = #column,
        _ f: @escaping @Sendable (String?, String) -> [SyntaxHighlight]
    ) -> Self {
        highlighter(SyntaxHighlighter(file: file, line: line, column: column, f))
    }
    public func highlightSpans(
        file: String = #fileID, line: UInt = #line, column: UInt = #column,
        _ f: @escaping HighlightSpanFn
    ) -> Self {
        var copy = self
        copy.surface.highlightSource = .customSpans(f, site: "\(file):\(line):\(column)")
        return copy
    }
    public func highlightKey<K: Hashable>(_ key: K) -> Self {
        var copy = self
        copy.surface.highlightKeys.append("\(String(reflecting: K.self)):\(key.hashValue)")
        return copy
    }
    public func syntaxTheme(_ theme: SyntaxTheme) -> Self {
        var copy = self; copy.surface.syntaxThemeValue = theme; return copy
    }
    public func style(_ style: TextStyle) -> Self {
        var copy = self; copy.surface.styleValue = style; return copy
    }
    public func lineNumbers(_ on: Bool) -> Self {
        var copy = self; copy.surface.showsLineNumbers = on; return copy
    }
    public func firstLine(_ line: Int) -> Self { var c = self; c.surface.firstLine = max(1, line); return c }
    public func gutterDigits(_ digits: Int) -> Self { var c = self; c.surface.gutterDigits = max(1, digits); return c }
    public func gutterWidth(_ width: Float) -> Self {
        var c = self; c.surface.gutterWidth = width.isFinite && width > 0 ? width : nil; return c
    }
    public func wrap(_ on: Bool) -> Self {
        var copy = self
        copy.surface.wraps = on
        if !on { copy.surface.wrapAnywhere = false }
        return copy
    }
    public func wrapAnywhere(_ on: Bool = true) -> Self {
        var copy = self
        copy.surface.wrapAnywhere = on
        if on { copy.surface.wraps = true }
        return copy
    }
    public func label(_ l: String) -> Self {
        var copy = self; copy.surface.labelText = l; return copy
    }
    public func description(_ d: String) -> Self {
        var copy = self; copy.surface.descriptionText = d; return copy
    }
    public func width(_ w: Float?) -> Self {
        var copy = self; copy.surface.widthValue = w; return copy
    }
    public func rows(_ r: Int) -> Self {
        var copy = self; copy.surface.rowCount = max(r, 1); return copy
    }
    public func height(_ h: Float) -> Self {
        var copy = self; copy.surface.heightValue = h; return copy
    }
    public func maxHeight(_ h: Float) -> Self {
        var copy = self; copy.surface.maxHeightValue = h; return copy
    }
    public func plain(_ on: Bool = true) -> Self {
        var copy = self; copy.surface.isPlain = on; return copy
    }
    public func scrollBar(_ on: Bool) -> Self {
        var copy = self; copy.surface.scrollBarMode = on ? .kit : .none; return copy
    }
    public func scrollBarStyled(_ style: KitScrollBarStyle) -> Self {
        var copy = self; copy.surface.scrollBarMode = .styled(style); return copy
    }
    public func spans(_ spans: [RichSpan]) -> Self {
        var copy = self; copy.surface.extraSpans.append(contentsOf: spans); return copy
    }
    public func lineFill(_ fill: LineFill) -> Self {
        var copy = self; copy.surface.lineFillsList.append(fill); return copy
    }
    public func lineFills<S: Sequence>(_ fills: S) -> Self where S.Element == LineFill {
        var copy = self; copy.surface.lineFillsList.append(contentsOf: fills); return copy
    }
    public func selectionColor(_ color: Color) -> Self {
        var copy = self; copy.surface.selectionColorValue = color; return copy
    }
    public func selectionStyle(_ style: SelectionStyle) -> Self {
        var copy = self; copy.surface.selectionStyleValue = style; return copy
    }
    public func folds(_ ranges: [FoldRange]) -> Self { var c = self; c.surface.folds = ranges; return c }
    public func fold(_ range: FoldRange) -> Self { var c = self; c.surface.folds.append(range); return c }
    /// Supply localized fold actions. Nil and blank values use the process label provider.
    public func foldLabels(_ labels: @escaping (FoldLabel) -> String?) -> Self {
        var c = self; c.surface.foldLabelProvider = labels; return c
    }
    public func onFoldToggle(_ f: @escaping (inout State, Int, inout Tx) -> Void) -> Self {
        var c = self; c.surface.toggleFold = f; return c
    }
    public func layoutHandle(_ handle: CodeLayoutHandle) -> Self { var c = self; c.surface.handle = handle; return c }

    public func lineStarts(_ offsets: [Int]) -> Self { var c = self; c.starts = offsets; return c }
    public func activeLine(_ line: Int?) -> Self { var c = self; c.active = line; return c }
    /// Let an outer scroll view own both axes, including unwrapped overflow.
    public func internalScroll(_ on: Bool) -> Self {
        var c = self
        c.surface.internalScroll = on
        return c
    }
    /// Set the text column's available width after padding and the gutter. This makes
    /// wrapped row counts available on the first frame, before observing layout.
    public func wrapWidth(_ width: Float?) -> Self {
        var c = self
        c.surface.explicitWrapWidth = width.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        return c
    }
    public func selectable(_ on: Bool = true) -> Self { var c = self; c.isSelectable = on; return c }
    public func byLine(_ on: Bool = true) -> Self { var c = self; c.perLine = on; return c }
    public func padding(_ x: Float, _ y: Float) -> Self {
        var c = self
        c.surface.padX = x.isFinite ? max(0, x) : 0
        c.surface.padY = y.isFinite ? max(0, y) : 0
        return c
    }
    public func padY(_ y: Float) -> Self { padding(surface.padX, y) }
    public func textHighlight(_ highlight: TextHighlight) -> Self {
        var c = self; c.surface.textHighlights.append(highlight); return c
    }
    public func textHighlights(_ highlights: some Sequence<TextHighlight>) -> Self {
        var c = self; c.surface.textHighlights.append(contentsOf: highlights); return c
    }

    public func build(_ k: Kit) -> El<State> {
        let style = surface.styleValue ?? k.ty.mono
        let plan = surface.plan(
            source: source, style: style, activeLine: active, lineStarts: starts
        )
        let spans = surface.spans(k, source: source)
        var code: El<State> = text(source).key("code").dir(.ltr).font(style).color(k.c.textBase).wFull()
            .minH(surface.minimumHeight(style.resolvedLineHeight))
        if !spans.isEmpty { code = code.spans(spans) }
        if isSelectable {
            code = code.selectable().selectionColor(surface.selectionColorValue ?? k.selection())
            if let selectionStyle = surface.selectionStyleValue { code = code.selectionStyle(selectionStyle) }
        }
        if surface.wraps {
            code = code.wrap(.wrap).wrapAnywhere(surface.wrapAnywhere).wrapGreedy()
            if perLine { code = code.byLine() }
        } else {
            code = code.nowrap()
        }
        code = surface.observeLayout(code, plan: plan)
        if !surface.lineFillsList.isEmpty { code = code.lineFills(surface.lineFillsList) }
        if !surface.textHighlights.isEmpty { code = code.textHighlights(surface.textHighlights) }
        if !plan.concealed.isEmpty { code = code.conceal(plan.concealed) }
        let content = surface.content(k, code: code, plan: plan, style: style, active: active != nil, stretch: true)
        var root: El<State> = col().role(.code).dir(.ltr).child(content)
        if let label = surface.labelText, !label.isEmpty { root = root.label(label) }
        if let description = surface.descriptionText, !description.isEmpty { root = root.description(description) }
        if !surface.isPlain {
            let radius = k.fieldMetrics().radius
            root = root.rounded(radius).bg(k.c.bgBase)
            if surface.internalScroll { root = root.clipRounded(radius) }
            root = k.forced != nil ? root.border(1, k.c.textBase) : k.elevate(root, k.elevation.effectiveInput())
        }
        if let width = surface.widthValue { return root.w(width) }
        return root.wFull()
    }
}
#endif
