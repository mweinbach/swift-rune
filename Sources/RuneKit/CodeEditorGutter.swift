import Foundation
import Rune

#if !RuneKitCoreOnly || RuneKitAnsiLog || RuneKitCodeEditor
internal let numberGutterPadding: Float = 10

public func gutterWidthForDigits(_ digits: Int, style: TextStyle) -> Float {
    let probe = String(repeating: "8", count: min(20, max(1, digits)))
    return (TextMeasure.measure(probe, style: style).x + numberGutterPadding * 2).rounded(.up)
}
#endif

#if !RuneKitCoreOnly || RuneKitCodeEditor
public func gutterWidthForLines(_ lineCount: Int, style: TextStyle) -> Float {
    gutterWidthForDigits(max(2, CodeEditorGutter.digitCount(lineCount)), style: style)
}

internal struct CodeEditorGutterPlan: Sendable, Equatable {
    struct Marker: Sendable, Equatable {
        let startLine: Int
        let lineNumber: Int
        let collapsed: Bool
        let y: Float
    }

    var gutterWidth: Float = 0
    var gutterText = ""
    var activeNumRange = 0..<0
    var activeY: Float = 0
    var activeH: Float = 0
    var hasFolds = false
    var markers: [Marker] = []

    static func width(
        _ style: TextStyle, firstLine: Int, lineCount: Int, minDigits: Int?, explicitWidth: Float?, hasFolds: Bool
    ) -> Float {
        if let explicitWidth, explicitWidth.isFinite && explicitWidth > 0 { return explicitWidth }
        let last = max(1, firstLine) + min(Int.max - max(1, firstLine), max(1, lineCount) - 1)
        let digits = max(CodeEditorGutter.digitCount(last), minDigits ?? 2)
        return gutterWidthForDigits(digits, style: style) + (hasFolds ? foldLaneWidth : 0)
    }

    static func build(
        _ displayText: String, _ style: TextStyle, _ rawActiveLine: Int?, _ wrapWidth: Float?,
        source: String? = nil, firstLine: Int = 1, minDigits: Int? = nil, explicitWidth: Float? = nil,
        wrapAnywhere: Bool = false, lineStarts: [Int]? = nil, formatNumbers: Bool = true, folds: FoldMap? = nil
    ) -> Self {
        var plan = Self()
        if !formatNumbers && rawActiveLine == nil { return plan }

        let starts = lineStarts.flatMap { $0.isEmpty ? nil : $0 }
        let foldMap = folds.flatMap { $0.hasFolds ? $0 : nil }
        let count = max(1, starts?.count ?? foldMap?.lineCount ?? CodeEditorGutter.lineCount(displayText))
        let visible = foldMap?.visibleSourceLines()
        let visibleCount = max(1, visible?.count ?? count)
        let active = rawActiveLine.map { line in
            let clamped = max(0, min(line, count - 1))
            return min(visibleCount - 1, foldMap?.sourceToVisibleLine(clamped) ?? clamped)
        }
        let first = max(firstLine, 1)
        let px = style.resolvedLineHeight
        var rows: [Int]?
        if let wrapWidth, wrapWidth.isFinite && wrapWidth > 0 {
            var measureStarts = starts
            if let foldMap, foldMap.hasCollapsed, let source, let starts, let visible {
                let resolved = CodeSource.lineStarts(source, starts)
                let projection = FoldByteMap.fromConcealed(source, foldMap.concealedByteRanges(source, resolved: resolved))
                measureStarts = visible.map { projection.sourceToDisplayByte(resolved[$0]) }
            }
            rows = CodeEditorGutter.visualRowsPerLogicalLine(
                displayText, visibleCount, style, wrapWidth, wrapAnywhere: wrapAnywhere, lineStarts: measureStarts
            )
        }
        plan.hasFolds = foldMap != nil
        if !formatNumbers {
            if let active {
                plan.activeY = Float(rows?.prefix(active).reduce(0, +) ?? active) * px
                plan.activeH = Float(rows?[active] ?? 1) * px
            }
            return plan
        }
        plan.gutterWidth = width(
            style, firstLine: first, lineCount: count, minDigits: minDigits,
            explicitWidth: explicitWidth, hasFolds: plan.hasFolds
        )
        plan.activeH = px
        var visualRow = 0
        for i in 0..<visibleCount {
            let sourceLine = visible?[i] ?? i
            let lineNumber = first + min(Int.max - first, sourceLine)
            let height = rows?[i] ?? 1
            let start = plan.gutterText.utf8.count
            plan.gutterText.append(String(lineNumber))
            if i == active {
                plan.activeNumRange = start..<plan.gutterText.utf8.count
                plan.activeY = Float(visualRow) * px
                plan.activeH = Float(height) * px
            }
            if let fold = foldMap?.foldAt(sourceLine) {
                plan.markers.append(.init(
                    startLine: sourceLine, lineNumber: lineNumber, collapsed: fold.collapsed, y: Float(visualRow) * px
                ))
            }
            for _ in 1..<height { plan.gutterText.append("\n") }
            if i + 1 < visibleCount { plan.gutterText.append("\n") }
            visualRow += height
        }
        return plan
    }
}

internal enum CodeEditorGutter {
    static let padX = numberGutterPadding
    static let maxWrapWidths = 64
    static let wrapRowsBudget = 512 * 1024

    final class Caches {
        private var widths: [KitSourceKey: Float] = [:]
        let rows = BudgetCache<RowsKey, [WrapDocument]>(
            limitBytes: wrapRowsBudget, entryLimit: .max, frameGeneration: Rune.runtimeCommitGeneration,
            perRuntime: true, strictLimit: true
        )
        var measuredLines = 0
        func takeMeasuredLines() -> Int {
            defer { measuredLines = 0 }
            return measuredLines
        }
        func rest(_ generation: UInt64) {
            widths = [:]
            rows.rest(at: generation)
        }
        func width(_ site: String) -> Float? { widths[KitSourceKey(site)] }
        func update(_ site: String, _ width: Float) -> Bool {
            guard width.isFinite && width > 0 else { return false }
            let key = KitSourceKey(site)
            if let prior = widths[key] {
                if prior.bitPattern == width.bitPattern { return false }
            } else if widths.count >= maxWrapWidths {
                widths.removeAll(keepingCapacity: true)
            }
            widths[key] = width
            return true
        }
    }

    static var caches: Caches {
        runtimeSlotWithTrim(
            Caches.init,
            rest: { cache, generation in cache.rest(generation) },
            trim: { cache, generation in cache.rows.trimUnused(at: generation) }
        ).value
    }

    static func digitCount(_ n: Int) -> Int { n < 10 ? 1 : String(n).count }
    static func lineCount(_ text: String) -> Int { text.utf8.reduce(1) { $0 + ($1 == 0x0A ? 1 : 0) } }
    static func activeLineBackground(_ kit: Kit) -> Color {
        let hover = kit.c.hover
        return hover.alpha(kit.dark ? min(0.14, max(0.05, hover.a * 1.1)) : min(0.10, max(0.04, hover.a * 1.1)))
    }

    static func buildGutter<State>(
        _ k: Kit, _ plan: CodeEditorGutterPlan, _ style: TextStyle,
        _ padY: Float, _ minInnerH: Float, _ activeBg: Color?,
        onFoldToggle: ((inout State, Int, inout Tx) -> Void)? = nil,
        foldLabels: ((FoldLabel) -> String?)? = nil, disabled: Bool = false
    ) -> El<State> {
        var numbers: El<State> = text(plan.gutterText).key("gutter-numbers").dir(.ltr)
            .font(style).textAlign(.trailing).color(k.c.textFaint).wFull()
        if activeBg != nil && !plan.activeNumRange.isEmpty {
            numbers = numbers.spans([RichSpan(plan.activeNumRange).color(k.c.textBase)])
        }
        var gutter: El<State> = col().key("gutter").dir(.ltr)
            .w(plan.gutterWidth).minW(plan.gutterWidth).minH(minInnerH + 2 * padY)
            .py(padY).bg(k.c.layer01).borderSides(top: 0, right: 1, bottom: 0, left: 0, color: k.c.borderMuted)
        if plan.hasFolds {
            let available = max(0, plan.gutterWidth - 4)
            let right = min(foldLaneWidth + 4, available)
            gutter = gutter.pl(min(padX, available - right)).pr(right)
            numbers = numbers.a11yHidden()
        } else {
            gutter = gutter.px(padX).a11yHidden()
        }
        if let activeBg {
            var band: El<State> = el().key("gutter-active-line")
                .pin(top: padY + plan.activeY, right: 0, left: 0)
                .h(plan.activeH).bg(activeBg).motion(Spring.none).motionIntent(.step)
            if plan.hasFolds { band = band.a11yHidden() }
            gutter = gutter.child(band)
        }
        gutter = gutter.child(numbers)
        let size = min(12, max(8, style.size * 0.65))
        for marker in plan.markers {
            let glyph = marker.collapsed ? k.glyph.triangleRight : k.glyph.triangleDown
            let ink = marker.collapsed ? k.c.textBase : k.c.iconWeaker
            let action: FoldLabel = marker.collapsed ? .expand(marker.lineNumber) : .collapse(marker.lineNumber)
            var button: El<State> = el().key("fold-\(marker.startLine)").role(.button)
                .label(action.resolve(foldLabels)).expanded(!marker.collapsed)
                .focusable(!disabled && onFoldToggle != nil).disabled(disabled)
                .pin(top: padY + marker.y, right: 4).size(foldLaneWidth, style.resolvedLineHeight)
                .center().rounded(min(kitNonNeg(k.radius.xs), 2)).child(
                    Rune.icon(glyph, size: size).color(ink).a11yHidden()
                )
            if !disabled, let onFoldToggle {
                button = k.focusRing(button, 2, -2).pressOnReturn().cursor(.pointer).hoverFill(k.c.hover)
                    .onPress { state, tx in onFoldToggle(&state, marker.startLine, &tx) }
            }
            gutter = gutter.child(button)
        }
        return gutter
    }
}

/// A stand-alone gutter for source viewers, virtual chunks and custom editors. Active lines,
/// explicit starts and folds are local to the supplied source. Display numbering is independent.
public struct LineNumberGutter<State> {
    private let source: String
    private var textStyle: TextStyle?
    private var first = 1
    private var minDigits: Int?
    private var explicitWidth: Float?
    private var starts: [Int]?
    private var wrap: Float?
    private var anywhere = false
    private var active: Int?
    private var padding: Float = 0
    private var minInner: Float = 0
    private var foldRanges: [FoldRange] = []
    private var foldLabelProvider: ((FoldLabel) -> String?)?
    private var toggle: ((inout State, Int, inout Tx) -> Void)?

    public init(_ source: String) { self.source = source }
    public func style(_ style: TextStyle) -> Self { var c = self; c.textStyle = style; return c }
    public func firstLine(_ n: Int) -> Self { var c = self; c.first = max(1, n); return c }
    public func digits(_ n: Int) -> Self { var c = self; c.minDigits = max(1, n); return c }
    public func width(_ width: Float) -> Self {
        var c = self; c.explicitWidth = width.isFinite && width > 0 ? width : nil; return c
    }
    public func lineStarts(_ starts: [Int]) -> Self { var c = self; c.starts = starts; return c }
    public func wrapWidth(_ width: Float?) -> Self {
        var c = self; c.wrap = width.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }; return c
    }
    public func wrapAnywhere(_ on: Bool = true) -> Self { var c = self; c.anywhere = on; return c }
    public func activeLine(_ line: Int?) -> Self { var c = self; c.active = line; return c }
    public func padY(_ points: Float) -> Self { var c = self; c.padding = points.isFinite ? max(0, points) : 0; return c }
    public func minInnerHeight(_ height: Float) -> Self {
        var c = self; c.minInner = height.isFinite ? max(0, height) : 0; return c
    }
    public func folds(_ ranges: [FoldRange]) -> Self { var c = self; c.foldRanges = ranges; return c }
    public func fold(_ range: FoldRange) -> Self { var c = self; c.foldRanges.append(range); return c }
    /// Supply localized fold actions. Nil and blank values use the process label provider.
    public func foldLabels(_ labels: @escaping (FoldLabel) -> String?) -> Self {
        var c = self; c.foldLabelProvider = labels; return c
    }
    public func onFoldToggle(_ f: @escaping (inout State, Int, inout Tx) -> Void) -> Self {
        var c = self; c.toggle = f; return c
    }

    public func build(_ k: Kit) -> El<State> {
        let style = textStyle ?? k.ty.mono
        let count = starts.flatMap { $0.isEmpty ? nil : $0.count } ?? CodeEditorGutter.lineCount(source)
        let folds = FoldMap(count, foldRanges)
        let display = folds.displayText(source, lineStarts: starts)
        let plan = CodeEditorGutterPlan.build(
            display, style, active, wrap, source: source, firstLine: first, minDigits: minDigits,
            explicitWidth: explicitWidth, wrapAnywhere: anywhere, lineStarts: starts, folds: folds
        )
        let bg = active.map { _ in CodeEditorGutter.activeLineBackground(k) }
        return CodeEditorGutter.buildGutter(k, plan, style, padding, minInner, bg, onFoldToggle: toggle, foldLabels: foldLabelProvider)
    }
}
#endif
