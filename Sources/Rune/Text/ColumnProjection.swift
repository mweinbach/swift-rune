extension ColumnLayout {
    /// Each column gets the same rounding tolerance as a single label.
    /// Gutters and the track used for hit testing never include this slack.
    static func breakWidth(_ width: Float?, config: TextColumns, scale: Float) -> Float? {
        let available = width.map { $0 <= 0 ? 0 : $0 + Float(config.count) * TextBoxGeometry.fitSlack }
        return columnWidthFor(available, config: config, scale: scale).map { $0 / scale }
    }

    /// Line breaking excludes trailing whitespace from the fitted width.
    /// Keep its selection and link geometry out of the inter-column gap.
    func constrainSelection(_ rects: inout [SIMD4<Float>], from start: Int, line: Int) {
        guard start < rects.count, columns.count > 1, let col = columnForLine(line) else { return }
        let x0 = col.x / scale
        let x1 = (col.x + col.colWidth) / scale
        let last = isRTL ? columns.first : columns.last
        let first = isRTL ? columns.last : columns.first
        for i in start..<rects.count {
            let r = rects[i]
            let left = col.x == first?.x ? r.x : max(x0, r.x)
            let right = col.x == last?.x ? r.x + r.z : min(x1, r.x + r.z)
            rects[i] = SIMD4(left, r.y, max(0, right - left), r.w)
        }
    }

    /// Place the wrapped layout's lines without reordering the source or
    /// reshaping each column. The underlying layout remains reusable for
    /// further width and height probes during measurement.
    public func projected() -> ShapedText {
        var out = layout
        out.columns = self
        out.size = Vec2(width / scale, height / scale)
        guard let last = columns.last else { return out }
        let visible = last.lines.upperBound
        let count = layout.lineCount
        let offsets = columns.flatMap { col in
            repeatElement(Vec2(col.x / scale, col.yOffset / scale), count: col.lines.count)
        }
        out.lineCount = visible
        out.grownLineTopsPt = (0..<visible).map { layout.lineTopPt($0) + offsets[$0].y }
        out.grownLineHeightsPt = (0..<visible).map { layout.lineBoxHeightPt($0) }
        out.grownLineMetricHeightsPt = (0..<visible).map { layout.lineMetricHeightPt($0) }
        out.lineBaselinesPx = layout.lineBaselinesPx.prefix(visible).enumerated().map {
            $0.element + offsets[$0.offset].y * scale
        }
        out.lineAdvancesPx = Array(layout.lineAdvancesPx.prefix(visible))
        out.lineIsRTL = Array(layout.lineIsRTL.prefix(visible))
        out.portableLines = Array(layout.portableLines.prefix(visible))
        for i in out.portableLines.indices {
            out.portableLines[i].originX += offsets[i].x
            out.portableLines[i].originY += offsets[i].y
        }
        #if canImport(CoreText) && canImport(CoreGraphics)
        out.lineStrings = Array(layout.lineStrings.prefix(visible))
        for i in out.lineStrings.indices {
            out.lineStrings[i].originX += offsets[i].x
            out.lineStrings[i].originY += offsets[i].y
        }
        #elseif canImport(CRuneDesktopText)
        out.desktopRestingText = layout.desktopRestingText?.placingColumns(offsets)
        #endif
        if let metrics = out.lineAdvancesPx.last {
            out.lastLineWidthPx = metrics.widthPx
            out.lastLineTrailingWsPx = metrics.trailingWsPx
            out.lastLineAdvancePx = metrics.widthPx
            out.hangingAdvancePx = metrics.trailingWsPx
        }

        func line(_ rect: SIMD4<Float>) -> Int {
            layout.lineIndex(atLocalY: rect.y + rect.w * 0.5, lineCount: count)
        }
        func moved(_ r: SIMD4<Float>, _ offset: Vec2) -> SIMD4<Float> {
            SIMD4(r.x + offset.x, r.y + offset.y, r.z, r.w)
        }
        func projectedRect(_ r: SIMD4<Float>) -> SIMD4<Float>? {
            let i = line(r)
            return i < visible ? moved(r, offsets[i]) : nil
        }
        if layout.lineGlyphRanges.count == count {
            out.lineGlyphRanges = Array(layout.lineGlyphRanges.prefix(visible))
            let end = min(out.glyphs.count, out.lineGlyphRanges.last?.upperBound ?? 0)
            if end < out.glyphs.count { out.glyphs.removeLast(out.glyphs.count - end) }
            #if canImport(CoreText) && canImport(CoreGraphics)
            if end < out.glyphPens.count { out.glyphPens.removeLast(out.glyphPens.count - end) }
            #endif
            for (i, range) in out.lineGlyphRanges.enumerated() where offsets[i] != .zero {
                let offset = offsets[i]
                for g in range where g < end {
                    out.glyphs[g].rect = moved(out.glyphs[g].rect, offset)
                    #if canImport(CoreText) && canImport(CoreGraphics)
                    if g < out.glyphPens.count { out.glyphPens[g].xPx += offset.x * scale }
                    #endif
                }
            }
        } else if !out.glyphs.isEmpty {
            out.glyphs = layout.glyphs.compactMap { glyph in
                guard let rect = projectedRect(glyph.rect) else { return nil }
                var copy = glyph
                copy.rect = rect
                return copy
            }
        }
        out.underlines.removeAll(keepingCapacity: true)
        out.underlineColors.removeAll(keepingCapacity: true)
        out.underlineLineEndsPt.removeAll(keepingCapacity: true)
        for (index, underline) in layout.underlines.enumerated() {
            let i = line(underline)
            guard i < visible else { continue }
            out.underlines.append(moved(underline, offsets[i]))
            if index < layout.underlineColors.count { out.underlineColors.append(layout.underlineColors[index]) }
            if index < layout.underlineLineEndsPt.count {
                out.underlineLineEndsPt.append(layout.underlineLineEndsPt[index] + offsets[i].x)
            }
        }
        out.strikethroughs = layout.strikethroughs.compactMap(projectedRect)
        out.backgrounds = layout.backgrounds.compactMap { rect, color in
            projectedRect(rect).map { ($0, color) }
        }
        out.pillChips = layout.pillChips.compactMap { chip in
            let i = line(chip.rect)
            guard i < visible else { return nil }
            var next = chip
            next.rect = moved(chip.rect, offsets[i])
            next.iconRect = chip.iconRect.map { moved($0, offsets[i]) }
            return next
        }
        out.inlineIcons = layout.inlineIcons.compactMap { icon in
            guard let rect = projectedRect(icon.rect) else { return nil }
            var next = icon
            next.rect = rect
            return next
        }
        return out
    }
}

public extension TextSystem {
    /// Lay out rich text using device-pixel width and height constraints.
    func layoutColumns(
        _ text: String, spans: [RichSpan] = [], style: TextStyle,
        scale: Float = 1, maxWidth: Float? = nil, maxHeight: Float? = nil,
        columns: TextColumns, options: RichLayoutOptions = .init()
    ) -> ColumnLayout {
        let effective = options.applying(to: style, wrapping: true)
        let flattened = spans.isEmpty ? nil : RichSpanFlattener.flatten(spans, in: text, base: effective)
        return layoutTextColumns(text, spans: flattened, style: effective, columns: columns, scale: scale,
                                 breakWidth: maxWidth, trackWidth: maxWidth, maxHeight: maxHeight)
    }

    /// The width used to break lines can include fit slack. Track placement
    /// always uses the actual container width, independent of that tolerance.
    func layoutTextColumns(
        _ text: String, spans: [TextSpan]? = nil, pills: [PillChip] = [], style: TextStyle,
        columns: TextColumns, scale: Float = 1, breakWidth: Float?, trackWidth: Float?,
        maxHeight: Float? = nil, maxLines: Int = 0, emitGlyphs: Bool = false
    ) -> ColumnLayout {
        let s = scale.isFinite && scale > 0 ? scale : 1
        let track = ColumnLayout.columnWidthFor(breakWidth, config: columns, scale: s)
        let box = layoutKeyed(text: text, spans: spans, pills: pills, style: style.singleColumnStyle,
                              maxWidth: track.map { $0 / s }, pixelScale: s, emitGlyphs: emitGlyphs)
        return ColumnLayout(layout: box.shaped, config: columns, scale: s,
                            maxWidth: trackWidth, maxHeight: maxHeight, maxLines: maxLines)
    }
}

extension TextStyle {
    var usesColumns: Bool { wrap == .wrap && textColumns.isActive }

    /// Column layout applies fit slack to each line-breaking track only.
    func layoutWrapWidth(_ width: Float?, scale: Float) -> Float? {
        usesColumns ? width : TextBoxGeometry.wrapWidth(width, scale: scale)
    }

    /// Keep line limits while shaping the common stack so that any
    /// ellipsis is measured at one track's wrap width.
    var columnStackStyle: TextStyle {
        var style = singleColumnStyle
        style.maxLines = maxLines
        return style
    }

    /// The public column primitive also accepts a separate visible-line limit.
    var singleColumnStyle: TextStyle {
        var style = self
        style.textColumns = .single
        style.columnHeight = nil
        style.maxLines = 0
        style.wrap = .wrap
        return style
    }
}
