#if !RuneKitCoreOnly || RuneKitAnsiLog
import Rune

/// A static log pane. The unwrapped form uses a single selectable string and
/// a separate gutter so line numbers never become part of copied output.
public typealias AnsiLogView<State> = AnsiLogPane<State, AnsiLog>

/// A virtualized pane backed by a log in application state.
public typealias LogView<State> = AnsiLogPane<State, (State) -> AnsiLog>

/// The static and virtual panes share text, gutter, scrolling and selection
/// options. Only the virtual form takes a getter and reads rows on demand.
public struct AnsiLogPane<State, Source> {
    private enum Bar { case none, kit, styled(KitScrollBarStyle) }

    private let source: Source
    private var font: TextStyle?
    private var colors: AnsiPalette?
    private var wraps = false
    private var breaksWords = false
    private var isSelectable = true
    private var selection: Color?
    private var selectionLook: SelectionStyle?
    private var numbers = false
    private var first: UInt64?
    private var digits: Int?
    private var gutter: Float?
    private var query: String?
    private var caseSensitive = false
    private var highlights: FindHighlightColors?
    private var stick = false
    private var bar: Bar = .none
    private var isPlain = false
    private var px: Float = 10
    private var py: Float = 8
    private var w: Float?
    private var h: Float?
    private var maxH: Float?
    private var minRows: Int?
    private var title: String?
    private var detail: String?
    private var perLine = true
    private var extra: [TextHighlight] = []
    private var active: Int?
    private var position: (line: Int, byte: Int)?
    private var lineMarks: ((State, Int) -> [TextHighlight])?
    private var marksRevision: AnyHashable?
    private var reportPinned: ((inout State, Bool) -> Void)?

    private init(source: Source) { self.source = source }

    public func style(_ value: TextStyle) -> Self { var c = self; c.font = value; return c }
    public func palette(_ value: AnsiPalette) -> Self { var c = self; c.colors = value; return c }
    public func wrap(_ on: Bool = true) -> Self { var c = self; c.wraps = on; return c }
    public func wrapAnywhere(_ on: Bool = true) -> Self {
        var c = self
        c.wraps = on || c.wraps
        c.breaksWords = on
        return c
    }
    public func selectable(_ on: Bool = true) -> Self { var c = self; c.isSelectable = on; return c }
    public func selectionColor(_ value: Color) -> Self { var c = self; c.selection = value; return c }
    public func selectionStyle(_ value: SelectionStyle) -> Self { var c = self; c.selectionLook = value; return c }
    public func lineNumbers(_ on: Bool = true) -> Self { var c = self; c.numbers = on; return c }
    public func firstLine(_ base: UInt64) -> Self { var c = self; c.first = max(1, base); return c }
    public func gutterDigits(_ value: Int) -> Self { var c = self; c.digits = max(1, value); return c }
    public func gutterWidth(_ value: Float) -> Self {
        guard value.isFinite, value > 0 else { return self }
        var c = self; c.gutter = value; return c
    }
    public func searchQuery(_ value: String) -> Self { var c = self; c.query = value.isEmpty ? nil : value; return c }
    public func searchCaseSensitive(_ on: Bool = true) -> Self { var c = self; c.caseSensitive = on; return c }
    public func highlightColors(_ value: FindHighlightColors) -> Self { var c = self; c.highlights = value; return c }
    public func stickBottom(_ on: Bool = true) -> Self { var c = self; c.stick = on; return c }
    public func scrollBar() -> Self { var c = self; c.bar = .kit; return c }
    public func scrollBarStyled(_ style: KitScrollBarStyle) -> Self { var c = self; c.bar = .styled(style); return c }
    public func plain() -> Self { var c = self; c.isPlain = true; return c }
    public func padX(_ value: Float) -> Self {
        guard value.isFinite else { return self }
        var c = self; c.px = max(0, value); return c
    }
    public func padY(_ value: Float) -> Self {
        guard value.isFinite else { return self }
        var c = self; c.py = max(0, value); return c
    }
    public func width(_ value: Float) -> Self {
        guard value.isFinite, value > 0 else { return self }
        var c = self; c.w = value; return c
    }
    public func height(_ value: Float) -> Self {
        guard value.isFinite, value > 0 else { return self }
        var c = self; c.h = value; return c
    }
    public func maxHeight(_ value: Float) -> Self {
        guard value.isFinite, value > 0 else { return self }
        var c = self; c.maxH = value; return c
    }
    public func rows(_ value: Int) -> Self { var c = self; c.minRows = max(1, value); return c }
    public func label(_ value: String) -> Self { var c = self; c.title = value; return c }
    public func description(_ value: String) -> Self { var c = self; c.detail = value; return c }

    private func barStyle(_ kit: Kit) -> KitScrollBarStyle? {
        switch bar {
        case .none: nil
        case .kit: .fromKit(kit)
        case .styled(let style): style
        }
    }

    private func resolved(_ log: AnsiLog, _ kit: Kit) -> AnsiRowLook {
        let style = font ?? kit.ty.mono
        let gutterWidth: Float
        if !numbers {
            gutterWidth = 0
        } else if let gutter {
            gutterWidth = gutter
        } else {
            let last = first.map { displayLine($0, max(0, log.lineCount - 1)) } ?? log.last?.lineNumber ?? 1
            gutterWidth = gutterWidthForDigits(max(2, digits ?? 2, String(last).count), style: style)
        }
        return AnsiRowLook(
            font: style, palette: colors ?? .fromKit(kit), wraps: wraps, breaksWords: breaksWords,
            selectable: isSelectable, selection: selection ?? kit.selection(), selectionStyle: selectionLook,
            first: first, gutterWidth: gutterWidth, gutterBG: kit.c.layer01, gutterEdge: kit.c.borderMuted,
            gutterFG: kit.c.textFaint, pad: px, query: query, caseSensitive: caseSensitive,
            highlights: highlights ?? kit.findHighlightColors()
        )
    }

    private func viewport(_ line: Float, virtual: Bool) -> El<State>? {
        var scroll: El<State> = col().key("scroll").wFull()
        let minimum = line + 2 * py
        if let h {
            scroll = scroll.h(max(h, minimum))
        } else if let maxH {
            let maximum = max(maxH, minimum)
            let height = min(maximum, Float(minRows ?? 1) * line + 2 * py)
            scroll = scroll.shrink().minH(height).maxH(maximum)
        } else if virtual, let minRows {
            scroll = scroll.h(Float(minRows) * line + 2 * py)
        } else if virtual || stick {
            scroll = scroll.grow().shrink().minH(0)
        } else { return nil }
        return scroll.scroll(stickBottom: stick)
    }

    private func finish(_ content: El<State>, _ kit: Kit, grow: Bool = false) -> El<State> {
        var root: El<State> = col().role("log").child(content)
        if grow { root = root.grow().shrink().minH(0) }
        if let title, !title.isEmpty { root = root.label(title) }
        if let detail, !detail.isEmpty { root = root.description(detail) }
        if !isPlain {
            let radius = kit.fieldMetrics().radius
            root = root.rounded(radius).clipRounded(radius).bg(kit.c.bgBase)
            root = kit.forced != nil ? root.border(1, kit.c.textBase) : kit.elevate(root, kit.elevation.effectiveInput())
        }
        if let w { return root.w(w) }
        return root.wFull()
    }
}

private func displayLine(_ first: UInt64, _ index: Int) -> UInt64 {
    let offset = UInt64(index)
    return min(first, UInt64.max - offset) + offset
}

private struct AnsiRowLook: Hashable {
    let font: TextStyle
    let palette: AnsiPalette
    let wraps: Bool
    let breaksWords: Bool
    let selectable: Bool
    let selection: Color
    let selectionStyle: SelectionStyle?
    let first: UInt64?
    let gutterWidth: Float
    let gutterBG, gutterEdge, gutterFG: Color
    let pad: Float
    let query: String?
    let caseSensitive: Bool
    let highlights: FindHighlightColors

    var lineHeight: Float { font.resolvedLineHeight }
    var bold: Float { max(AnsiPalette.defaultBoldWeight, font.weight) }

    func content<State>(_ string: String, _ resolved: AnsiResolved, key: String,
                        minHeight: Float, marks: [TextHighlight]) -> El<State> {
        var value: El<State> = text(string).key(key).font(font).color(palette.defaultFG).minH(minHeight)
        if !resolved.spans.isEmpty { value = value.spans(resolved.spans).spanRadius(0) }
        if !resolved.strikes.isEmpty {
            value = value.strikes(resolved.strikes.map { ($0.start..<$0.end, $0.color) })
        }
        if !resolved.overlines.isEmpty {
            value = value.overlines(resolved.overlines.map { ($0.start..<$0.end, $0.color) })
        }
        if !resolved.doubleUnderlines.isEmpty {
            value = value.doubleUnderlines(resolved.doubleUnderlines.map { ($0.start..<$0.end, $0.color) })
        }
        if wraps { value = value.wFull().wrap(.wrap).wrapAnywhere(breaksWords).wrapGreedy() }
        else { value = value.nowrap() }
        if selectable {
            value = value.selectable().selectionColor(selection)
            if let selectionStyle { value = value.selectionStyle(selectionStyle) }
        }
        if !marks.isEmpty { value = value.textHighlights(marks) }
        return value
    }

    func lineNumber(_ line: AnsiLine, _ index: Int) -> UInt64 {
        first.map { displayLine($0, index) } ?? line.lineNumber
    }

    func buildRow<State>(_ line: AnsiLine, index: Int, active: Int?, extra: [TextHighlight]) -> El<State> {
        var marks: [TextHighlight] = []
        if let query {
            let ranges = AnsiLog.findInLine(line.text, query, caseSensitive: caseSensitive, fold: SearchFold())
            marks = ranges.map { highlights.highlight($0, current: $0.lowerBound == active) }
        }
        marks += extra
        let resolved = line.resolveWithBold(palette, boldWeight: bold)
        let value: El<State> = content(line.text, resolved, key: "text", minHeight: lineHeight, marks: marks)
        let cell = col().key("cell").grow().minW(0).px(pad).child(value)
        var body: El<State> = row().wFull().minH(lineHeight).itemsStart()
        if gutterWidth > 0 {
            var gutter: El<State> = row().key("gutter").w(gutterWidth).minW(gutterWidth).minH(lineHeight)
                .alignSelf(.stretch).px(numberGutterPadding).justifyEnd().itemsStart().bg(gutterBG)
                .borderSides(right: 1, color: gutterEdge).a11yHidden()
                .child(text(String(lineNumber(line, index))).font(font).color(gutterFG))
            if !wraps { gutter = gutter.stickyLeft() }
            body = body.child(gutter)
        }
        return body.child(cell)
    }

    func staticGutter<State>(_ log: AnsiLog, pad: Float, minHeight: Float) -> El<State> {
        var numbers = ""
        if log.isEmpty { numbers = String(first ?? 1) }
        for (i, line) in log.enumerated() {
            if i > 0 { numbers.append("\n") }
            numbers.append(String(lineNumber(line, i)))
        }
        return col().key("gutter").w(gutterWidth).minW(gutterWidth).minH(minHeight + 2 * pad)
            .py(pad).px(numberGutterPadding).bg(gutterBG).borderSides(right: 1, color: gutterEdge).a11yHidden()
            .child(text(numbers).key("gutter-numbers").font(font).textAlign(.trailing).color(gutterFG).wFull())
    }
}

public extension AnsiLogPane where Source == AnsiLog {
    init(_ log: AnsiLog) { self.init(source: log) }
    func byLine(_ on: Bool = true) -> Self { var c = self; c.perLine = on; return c }
    func textHighlights(_ value: some Sequence<TextHighlight>) -> Self {
        var c = self; c.extra.append(contentsOf: value); return c
    }
    /// A zero-based index into the ordered query matches.
    func activeMatch(_ index: Int?) -> Self { var c = self; c.active = index; return c }

    func build(_ kit: Kit) -> El<State> {
        let look = resolved(source, kit)
        let rowHeight = look.lineHeight
        let minimum: Float
        if let h { minimum = max(rowHeight, h - 2 * py) }
        else if let maxH { minimum = min(Float(minRows ?? 1) * rowHeight, max(rowHeight, maxH - 2 * py)) }
        else { minimum = Float(minRows ?? 1) * rowHeight }
        let style = barStyle(kit)
        var body: El<State>
        if numbers && wraps {
            var selected: AnsiMatch?
            if let query, let active {
                let matches = source.findMatches(query, caseSensitive: caseSensitive)
                if matches.indices.contains(active) { selected = matches[active] }
            }
            body = col().key("rows").wFull().minH(minimum + 2 * py).py(py).selectionGroup(isSelectable)
            for (index, line) in source.enumerated() {
                let column = selected?.line == index ? selected?.range.lowerBound : nil
                body = body.child(look.buildRow(line, index: index, active: column, extra: []).key(line.rowKey))
            }
        } else {
            let (decoded, spans) = source.resolveWithBold(look.palette, boldWeight: look.bold)
            var marks = extra
            if let query {
                let matches = AnsiLog.findInLine(decoded, query, caseSensitive: caseSensitive, fold: SearchFold())
                for (index, range) in matches.enumerated() {
                    marks.append(look.highlights.highlight(range, current: index == active))
                }
            }
            var content: El<State> = look.content(decoded, spans, key: "content", minHeight: minimum, marks: marks)
            content = content.wFull().byLine(perLine)
            var pane: El<State> = col().key("pane").py(py).px(px)
            if !wraps { pane = pane.wFull() }
            pane = pane.child(content)
            var slot: El<State>
            if wraps { slot = pane.grow().shrink().minW(0) }
            else {
                slot = col().key("scroll-x").grow().shrink().minW(0).scrollX().child(pane)
                if let style { slot = slot.scrollBarStyled(style.horizontal(), viewportKey: "scroll-x") }
            }
            body = row().key("body").wFull().itemsStretch()
            if numbers { body = body.child(look.staticGutter(source, pad: py, minHeight: minimum)) }
            body = body.child(slot)
        }
        if let scroll = viewport(rowHeight, virtual: false) {
            body = scroll.child(body)
            if let style { body = body.scrollBarStyled(style) }
        }
        return finish(body, kit)
    }
}

private struct AnsiRowVersion: Equatable {
    let line: AnsiLine
    let look: Int
    let active: Int?
    let displayIndex: Int?
    let marks: AnyHashable?
}

public extension AnsiLogPane where Source == (State) -> AnsiLog {
    init(_ get: @escaping (State) -> AnsiLog) { self.init(source: get) }
    init(_ path: KeyPath<State, AnsiLog>) { self.init(source: { $0[keyPath: path] }) }

    /// The row and UTF-8 byte of the active match, both zero-based.
    func activeMatchAt(_ target: (Int, Int)?) -> Self { var c = self; c.position = target; return c }
    func lineHighlights(_ f: @escaping (State, Int) -> [TextHighlight]) -> Self {
        var c = self; c.lineMarks = f; return c
    }
    /// Without a version the custom highlight callback runs on every row rebuild.
    func highlightsVersion(_ value: some Hashable) -> Self {
        var c = self; c.marksRevision = AnyHashable(value); return c
    }
    func onAtBottom(_ report: @escaping (inout State, Bool) -> Void) -> Self {
        var c = self; c.reportPinned = report; return c
    }

    func build(_ state: State, _ kit: Kit) -> El<State> {
        let get = source
        let log = get(state)
        let look = resolved(log, kit)
        let stamp = look.hashValue
        let target = position, customMarks = lineMarks, version = marksRevision
        let list: El<State> = col().key("rows").wFull().py(py).selectionGroup(isSelectable).growth()
            .virtualRows(log.count, look.lineHeight, key: { st, index in
                get(st).rowKey(index) ?? "l-\(index)"
            }, build: { st, index in
                guard let line = get(st).line(index) else { return row().wFull().minH(look.lineHeight) }
                let column = target?.line == index ? target?.byte : nil
                func buildRow() -> El<State> {
                    look.buildRow(line, index: index, active: column, extra: customMarks?(st, index) ?? [])
                }
                if customMarks != nil && version == nil { return buildRow() }
                let deps = AnsiRowVersion(line: line, look: stamp, active: column,
                                          displayIndex: look.first == nil ? nil : index, marks: version)
                return memo(line.rowKey, deps: deps, build: buildRow)
            })
            .virtualRowsVersion(log.structureVersion)
            .virtualRowsAppendOnly()
        var scroll = viewport(look.lineHeight, virtual: true)!
        if !wraps { scroll = scroll.scrollXY() }
        if let reportPinned { scroll = scroll.onAtBottom(reportPinned) }
        scroll = scroll.child(list)
        if let style = barStyle(kit) {
            scroll = wraps ? scroll.scrollBarStyled(style)
                : scroll.scrollBarsXYStyled(vertical: style, horizontal: style.horizontal())
        }
        return finish(scroll, kit, grow: h == nil && maxH == nil && minRows == nil)
    }
}
#endif
