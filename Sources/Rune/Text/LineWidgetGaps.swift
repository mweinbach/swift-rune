// `El::line_widget` gaps in a laid-out field (upstream 8f48c9eb7, rune-text
// `line_break::rebreak_at_y_with_gaps` + `paragraphs/layout.rs` widget placement): opens a
// full-width vertical gap below the visual line holding each widget's display byte, moving every
// later line's glyphs, decorations, chips, line records, baselines and tops down so carets,
// selection rectangles and hit-tests follow, and reports where each widget goes. Pure value
// transform on a copy, so cached layouts keyed without widgets stay untouched.

extension ShapedText {
    /// Each visual line's first display byte, in line order (CoreText or portable line records).
    internal var lineWidgetLineStarts: [Int] {
        #if canImport(CoreText) && canImport(CoreGraphics)
        if !lineStrings.isEmpty { return lineStrings.map(\.utf8Start) }
        #endif
        return portableLines.map(\.utf8Start)
    }

    /// The visual line holding display byte `at`: the last line starting at or before it.
    internal func lineWidgetLine(for at: Int) -> Int {
        let starts = lineWidgetLineStarts
        guard !starts.isEmpty else { return max(0, lineCount - 1) }
        var idx = 0
        for (i, s) in starts.enumerated() where s <= at { idx = i }
        return idx
    }

    /// This layout with `widgets` (display-byte anchors, logical-point heights) opened as gaps
    /// below their visual lines at device `scale`, and the placed widgets in device px relative to
    /// the text origin. Fixed heights retain their device-pixel rounding.
    /// Measured heights preserve the child's exact extent, including zero.
    public func withLineWidgetGaps(_ widgets: [LineWidgetRun], scale: Float) -> (shaped: ShapedText, placed: [PlacedLineWidget]) {
        let s = max(scale, 0.0001)
        let n = max(lineCount, lineWidgetLineStarts.count)
        let valid = widgets.enumerated()
            .filter { $0.element.auto || ($0.element.height.isFinite && $0.element.height > 0) }
            .sorted { ($0.element.at, $0.offset) < ($1.element.at, $1.offset) }
            .map(\.element)
        guard n > 0, !valid.isEmpty else { return (self, []) }

        // Gap (device px) below each line, and placements, from the unshifted tops.
        var gapBelowPx = Array(repeating: Float(0), count: n)
        var perLine = Array(repeating: [LineWidgetRun](), count: n)
        for w in valid {
            perLine[min(lineWidgetLine(for: w.at), n - 1)].append(w)
        }
        var shiftPt = Array(repeating: Float(0), count: n)
        var placed: [PlacedLineWidget] = []
        var accPx: Float = 0
        for i in 0..<n {
            shiftPt[i] = accPx / s
            let bottomPx = ((lineTopPt(i) + lineBoxHeightPt(i)) * s).rounded() + accPx
            var wy = bottomPx
            for w in perLine[i] {
                let scaled = w.height.isFinite && w.height > 0 ? w.height * s : 0
                let gh = w.auto ? scaled : scaled.rounded()
                guard gh > 0 || w.auto else { continue }
                placed.append(PlacedLineWidget(child: w.child, y: wy, height: gh))
                wy += gh
                gapBelowPx[i] += gh
            }
            accPx += gapBelowPx[i]
        }
        guard accPx > 0 else { return (self, placed) }

        var out = self
        let tops = (0..<n).map { lineTopPt($0) }
        let heights = (0..<n).map { lineBoxHeightPt($0) }
        func lineOf(y: Float) -> Int {
            var idx = 0
            for i in 0..<n where y >= tops[i] - 0.001 { idx = i }
            return idx
        }
        func dy(atY y: Float) -> Float { shiftPt[lineOf(y: y)] }
        func shift(_ r: SIMD4<Float>) -> SIMD4<Float> {
            var r = r
            r.y += dy(atY: r.y + r.w * 0.5)
            return r
        }

        // Glyphs: by their line's glyph range when known, else by position.
        if lineGlyphRanges.count == lineCount, !lineGlyphRanges.isEmpty {
            for (i, range) in lineGlyphRanges.enumerated() where i < n && shiftPt[i] != 0 {
                for g in range where g < out.glyphs.count { out.glyphs[g].rect.y += shiftPt[i] }
            }
        } else {
            for g in out.glyphs.indices { out.glyphs[g].rect = shift(out.glyphs[g].rect) }
        }
        out.underlines = underlines.map(shift)
        out.strikethroughs = strikethroughs.map(shift)
        out.backgrounds = backgrounds.map { (shift($0.0), $0.1) }
        out.pillChips = pillChips.map { chip in
            var c = chip
            let d = dy(atY: chip.rect.y + chip.rect.w * 0.5)
            c.rect.y += d
            if var ir = c.iconRect { ir.y += d; c.iconRect = ir }
            return c
        }
        out.inlineIcons = inlineIcons.map { icon in
            var c = icon
            c.rect = shift(icon.rect)
            return c
        }
        #if canImport(CoreText) && canImport(CoreGraphics)
        out.lineStrings = lineStrings.enumerated().map { i, rec in
            var r = rec
            r.originY += i < n ? shiftPt[i] : shiftPt[n - 1]
            return r
        }
        #endif
        out.portableLines = portableLines.enumerated().map { i, rec in
            var r = rec
            r.originY += i < n ? shiftPt[i] : shiftPt[n - 1]
            return r
        }
        out.lineBaselinesPx = lineBaselinesPx.enumerated().map { i, b in
            b + (i < n ? shiftPt[i] : shiftPt[n - 1]) * s
        }
        out.grownLineTopsPt = (0..<n).map { tops[$0] + shiftPt[$0] }
        out.grownLineHeightsPt = heights
        out.grownLineMetricHeightsPt = (0..<n).map { lineMetricHeightPt($0) }
        out.size.y += accPx / s
        return (out, placed)
    }
}
