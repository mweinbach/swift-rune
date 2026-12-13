import Foundation

public extension RichLayoutOptions {
    func lineHeightMode(_ mode: LineHeightMode) -> Self {
        var copy = self
        copy.lineHeightMode = mode
        return copy
    }

    func monoTabColumns(_ columns: Int) -> Self {
        var copy = self
        copy.monoTabColumns = columns
        return copy
    }

    func flow(_ direction: TextFlow?) -> Self {
        switch direction {
        case .ltr?: return directed(.ltr)
        case .rtl?: return directed(.rtl)
        case nil: return directed(.auto)
        }
    }

    internal func applying(to style: TextStyle, wrapping: Bool) -> TextStyle {
        var effective = style
        effective.align = align
        if wrapping && effective.wrap == .noWrap { effective.wrap = .wrap }
        if wrapAnywhere { effective.wrapAnywhere = true }
        switch direction {
        case .ltr: effective.direction = .ltr
        case .rtl: effective.direction = .rtl
        case .auto: break
        }
        if byteOrder { effective = effective.byteOrder(true) }
        if monoTabColumns != defaultMonoTabColumns { effective.monoTabColumns = monoTabColumns }
        if lineHeightMode != .relative { effective.lineHeightMode = lineHeightMode }
        return effective
    }
}

public extension TextSystem {
    /// Layout of authored UTF-8 ranges, retaining the shaped result for queries and reflow.
    func layoutRich(_ text: String, spans: [RichSpan] = [], style: TextStyle,
                    scale: Float = 1, maxWidth: Float? = nil) -> TextLayoutBox {
        layoutRichWith(text, spans: spans, style: style, scale: scale, maxWidth: maxWidth, options: .init())
    }

    func layoutAligned(_ text: String, spans: [RichSpan] = [], style: TextStyle,
                       scale: Float = 1, maxWidth: Float? = nil, align: TextAlign) -> TextLayoutBox {
        layoutRichWith(text, spans: spans, style: style, scale: scale, maxWidth: maxWidth, options: .init(align: align))
    }

    func layoutRichWith(_ text: String, spans: [RichSpan] = [], style: TextStyle,
                        scale: Float = 1, maxWidth: Float? = nil, options: RichLayoutOptions) -> TextLayoutBox {
        layoutRichStyled(text, spans: spans, spanStyles: [], style: style, scale: scale, maxWidth: maxWidth, options: options)
    }

    func layoutRichStyled(_ text: String, spans: [RichSpan] = [], spanStyles: [SpanStyle], style: TextStyle,
                          scale: Float = 1, maxWidth: Float? = nil, options: RichLayoutOptions = .init()) -> TextLayoutBox {
        var effective = options.applying(to: style, wrapping: maxWidth != nil)
        if !spanStyles.isEmpty { effective.spanStyles.append(contentsOf: spanStyles) }
        let flattened = spans.isEmpty ? nil : RichSpanFlattener.flatten(spans, in: text, base: effective)
        return layoutKeyed(text: text, spans: flattened, style: effective, maxWidth: maxWidth, pixelScale: scale,
                           emitGlyphs: false, pretty: effective.pretty ?? false)
    }

    /// Inline paint geometry follows shifted baselines. Selection and carets stay on their
    /// common visual line even where superscripts split a decorated run.
    func inlineRangeBoxes(in shaped: ShapedText, utf8Range: Range<Int>, pixelScale: Float) -> [SIMD4<Float>] {
        let scale = pixelScale.isFinite && pixelScale > 0 ? pixelScale : 1
        var boxes: [SIMD4<Float>] = []
        for part in RunBaseline.fragments(utf8Range, in: shaped.runBaselines) {
            for var box in selectionRects(in: shaped, utf8Range: part.range, pixelScale: scale) {
                box.y += part.deltaPx / scale
                boxes.append(box)
            }
        }
        return boxes
    }
}

public extension TextMeasure {
    static func measureStyled(_ text: String, spans: [TextSpan] = [], spanStyles: [SpanStyle],
                              style: TextStyle, maxWidth: Float? = nil, options: RichLayoutOptions = .init()) -> Vec2 {
        var effective = style
        effective.spanStyles.append(contentsOf: spanStyles)
        return measureWith(text, spans: spans, style: effective, maxWidth: maxWidth, options: options)
    }

    static func measureLinesWith(_ text: String, style: TextStyle, maxWidth: Float? = nil,
                                 options: RichLayoutOptions) -> [(Range<Int>, Float)] {
        measureLines(text, style: options.applying(to: style, wrapping: maxWidth != nil), maxWidth: maxWidth)
    }

    static func measureInlineWith(_ text: String, spans: [TextSpan] = [], inlineBoxes: [InlineBoxRun],
                                  style: TextStyle, maxWidth: Float? = nil, options: RichLayoutOptions)
        -> (size: Vec2, boxes: [PlacedInlineBox]) {
        measureInline(text, spans: spans, inlineBoxes: inlineBoxes,
                      style: options.applying(to: style, wrapping: maxWidth != nil), maxWidth: maxWidth)
    }

    static func contentWidthsWith(_ text: String, spans: [TextSpan] = [], style: TextStyle,
                                  options: RichLayoutOptions) -> (min: Float, max: Float) {
        contentWidthsStyled(text, spans: spans, spanStyles: [], style: style, options: options)
    }

    static func contentWidthsStyled(_ text: String, spans: [TextSpan] = [], spanStyles: [SpanStyle],
                                    style: TextStyle, options: RichLayoutOptions = .init()) -> (min: Float, max: Float) {
        var effective = options.applying(to: style, wrapping: true)
        if !spanStyles.isEmpty { effective.spanStyles.append(contentsOf: spanStyles) }
        return ThreadTextMeasurer.current.withSystem { system in
            system.measureContentWidths(text, spans: spans, style: effective)
        }
    }
}
