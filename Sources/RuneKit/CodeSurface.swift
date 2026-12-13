#if !RuneKitCoreOnly || RuneKitCodeEditor
import Rune

/// Shared geometry and presentation for the editable and read-only code surfaces.
internal struct CodeSurface<State> {
    let site: String
    var rowCount: Int
    var labelText: String?
    var descriptionText: String?
    var languageName: String?
    var highlightSource: CodeEditorHighlightSource?
    var highlightKeys: [String] = []
    var syntaxThemeValue: SyntaxTheme?
    var styleValue: TextStyle?
    var widthValue: Float?
    var heightValue: Float?
    var maxHeightValue: Float?
    var isPlain = false
    var scrollBarMode: CodeEditorScrollBar = .none
    var showsLineNumbers = true
    var firstLine = 1
    var gutterDigits: Int?
    var gutterWidth: Float?
    var internalScroll = true
    var explicitWrapWidth: Float?
    var textHighlights: [TextHighlight] = []
    var wraps = false
    var wrapAnywhere = false
    var padX = CodeEditorLayout.padX
    var padY = CodeEditorLayout.padY
    var extraSpans: [RichSpan] = []
    var lineFillsList: [LineFill] = []
    var selectionColorValue: Color?
    var selectionStyleValue: SelectionStyle?
    var folds: [FoldRange] = []
    var foldLabelProvider: ((FoldLabel) -> String?)?
    var toggleFold: ((inout State, Int, inout Tx) -> Void)?
    var handle: CodeLayoutHandle?

    init(site: String, rows: Int) {
        self.site = site
        self.rowCount = rows
    }

    func spans(_ kit: Kit, source: String) -> SharedSpans {
        guard highlightSource != nil || languageName != nil else { return .fromVec(extraSpans) }
        let keyed = highlightKeys.reduce(highlightSource ?? .syntax(.builtin)) { $0.withKey($1) }
        let theme = syntaxThemeValue ?? SyntaxTheme.fromKit(kit)
        let syntax = CodeEditorHighlight.resolveSpans(keyed, languageName, theme, source)
        return extraSpans.isEmpty ? .fromShared(syntax) : .fromVec(syntax + extraSpans)
    }

    private var siteKey: String {
        let label = labelText ?? ""
        let lang = languageName ?? ""
        // A fixed width and its flex replacement may produce the exact same
        // rectangle. Swift's layout callback only fires for geometry changes.
        return "\(site)|\(label.utf8.count):\(label)|\(lang.utf8.count):\(lang)"
    }

    func minimumHeight(_ px: Float) -> Float {
        if let heightValue { return max(heightValue - 2 * padY, px) }
        let rows = Float(rowCount) * px
        if let maxHeightValue { return min(rows, max(maxHeightValue - 2 * padY, px)) }
        return rows
    }

    struct Plan {
        let gutter: CodeEditorGutterPlan
        let concealed: [Range<Int>]
        let widths: CodeEditorGutter.Caches?
    }

    func plan(
        source: String, style: TextStyle, edit: TextEdit? = nil, activeLine: Int? = nil,
        lineStarts: [Int]? = nil
    ) -> Plan {
        let starts = lineStarts.flatMap { $0.isEmpty ? nil : $0 }
        let needLines = showsLineNumbers || activeLine != nil || !folds.isEmpty || handle != nil
        let count = needLines ? (starts?.count ?? CodeEditorGutter.lineCount(source)) : 0
        let foldMap = FoldMap(count, edit?.isSecure == true ? [] : folds)
        let resolved = foldMap.hasCollapsed || handle != nil ? CodeSource.lineStarts(source, starts) : []
        var concealed = foldMap.concealedByteRanges(source, resolved: resolved)
        var display = source
        var active = activeLine
        if var edit {
            if !concealed.isEmpty {
                if edit.hasConcealed { concealed = edit.concealed + concealed }
                edit.setConcealed(concealed)
            }
            let rendered = edit.display()
            display = rendered.text
            if !foldMap.hasFolds && activeLine != nil {
                let caret: Int
                if let pre = rendered.preedit {
                    let relative = max(0, min(pre.count, edit.preedit?.cursor?.upperBound ?? pre.count))
                    caret = pre.lowerBound + relative
                } else {
                    caret = edit.displayIndex(forUTF8Offset: edit.cursor)
                }
                active = byteToLineCol(display, byte: caret).line
            }
        } else if !concealed.isEmpty {
            display = CodeSource.strip(source, concealed)
        }
        let widths = wraps && explicitWrapWidth == nil ? CodeEditorGutter.caches : nil
        let cached = widths?.width(siteKey)
        var wrapWidth: Float?
        if wraps && (showsLineNumbers || active != nil || handle != nil) {
            wrapWidth = explicitWrapWidth ?? cached
            if wrapWidth == nil, let widthValue {
                let gutter = showsLineNumbers ? CodeEditorGutterPlan.width(
                    style, firstLine: firstLine, lineCount: count, minDigits: gutterDigits,
                    explicitWidth: gutterWidth, hasFolds: foldMap.hasFolds
                ) : 0
                wrapWidth = max(1, widthValue - gutter - 2 * padX)
            }
        }
        let plan = CodeEditorGutterPlan.build(
            display, style, active, wrapWidth, source: source, firstLine: firstLine,
            minDigits: gutterDigits, explicitWidth: gutterWidth, wrapAnywhere: wrapAnywhere,
            lineStarts: starts, formatNumbers: showsLineNumbers, folds: foldMap
        )
        if let handle {
            let options = CodeLayoutOptions(
                style: style, firstLine: firstLine, padY: padY, wrapWidth: wrapWidth,
                wrapAnywhere: wrapAnywhere, lineStarts: starts
            )
            let snapshot = CodeLayoutSnapshot.build(source, starts: resolved, folds: foldMap, options: options)
            handle.publishSnapshot(snapshot, wrapSettled: !wraps || explicitWrapWidth != nil || cached != nil)
        }
        return Plan(gutter: plan, concealed: concealed, widths: widths)
    }

    func observeLayout(_ node: El<State>, plan: Plan) -> El<State> {
        let handle = self.handle
        if let widths = plan.widths {
            let key = siteKey
            return node.onLayoutAnyExact { rect, tx in
                let changed = rect.count >= 3 && widths.update(key, rect[2])
                handle?.recordTextRect(rect, wrapSettled: !changed)
                if !changed { tx.liveOnly() }
            }
        }
        if let handle {
            return node.onLayoutAny { rect, tx in
                handle.recordTextRect(rect, wrapSettled: true)
                tx.liveOnly()
            }
        }
        return node
    }

    func content(
        _ k: Kit, code: El<State>, plan: Plan, style: TextStyle, active: Bool,
        stretch: Bool, disabled: Bool = false
    ) -> El<State> {
        let linePx = style.resolvedLineHeight
        let minInner = minimumHeight(linePx)
        let activeBg = active ? CodeEditorGutter.activeLineBackground(k) : nil
        var pane: El<State> = col().key("code-pane").dir(.ltr).py(padY).px(padX)
        if !wraps && internalScroll { pane = pane.wFull() }
        if let activeBg {
            pane = pane.child(
                el().key("active-line")
                    .pin(top: padY + plan.gutter.activeY, right: 0, left: 0)
                    .h(plan.gutter.activeH).bg(activeBg).motion(Spring.none).motionIntent(.step)
            )
        }
        pane = pane.child(code)
        let barStyle: KitScrollBarStyle?
        switch scrollBarMode {
        case .none: barStyle = nil
        case .kit: barStyle = .fromKit(k)
        case .styled(let style): barStyle = style
        }
        let slot: El<State>
        if wraps {
            slot = pane.grow(1).shrink(1).minW(0)
        } else if !internalScroll {
            slot = pane.grow(1).shrink(0)
        } else {
            let x: El<State> = col().key("scroll-x").dir(.ltr).grow(1).shrink(1).minW(0).scrollX().child(pane)
            slot = barStyle.map { x.scrollBarStyled($0.horizontal(), viewportKey: "scroll-x") } ?? x
        }
        var body: El<State> = row().key("body").dir(.ltr).wFull()
        body = stretch ? body.itemsStretch() : body.itemsStart()
        if showsLineNumbers {
            let gutter = CodeEditorGutter.buildGutter(
                k, plan.gutter, style, padY, minInner, activeBg, onFoldToggle: toggleFold,
                foldLabels: foldLabelProvider, disabled: disabled
            )
            body = body.child(gutter)
        }
        body = body.child(slot)

        guard internalScroll else { return body.minH(minInner + 2 * padY) }
        var viewport: El<State> = col().key("scroll").dir(.ltr).wFull()
        if let heightValue {
            viewport = viewport.h(max(heightValue, linePx + 2 * padY))
        } else if let maxHeightValue {
            let maxH = max(maxHeightValue, linePx + 2 * padY)
            viewport = viewport.shrink(1).minH(min(minInner + 2 * padY, maxH)).maxH(maxH)
        } else {
            return body.minH(minInner + 2 * padY)
        }
        viewport = viewport.scroll(ScrollSpec(stickBottom: false)).child(body)
        if let handle { viewport = viewport.chainScrollOffset { handle.setScrollOffset($0.offset) } }
        return barStyle.map { viewport.scrollBarStyled($0) } ?? viewport
    }
}
#endif
