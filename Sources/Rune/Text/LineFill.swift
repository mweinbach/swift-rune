// Full-width visual bands are paint decorations. They never feed glyph
// measurement or alter the authored bytes used by selection and accessibility.
import RuneMotion

extension LineFill {
    internal func withRange(_ range: Range<Int>) -> Self {
        var result = self
        result.start = range.lowerBound
        result.end = range.upperBound
        return result
    }
}

extension El {
    internal func projectFieldLineFills(_ fills: [LineFill], _ editor: TextEdit?) -> [LineFill]? {
        guard !isSecure, var edit = editor, !edit.isSecure else { return nil }
        _ = applyEditDisplayOverrides(to: &edit)
        let map = edit.displayMapCow()
        let projected = fills.compactMap { item -> LineFill? in
            guard item.isVisible else { return nil }
            var first: Int?, last = 0
            edit.forEachDisplayRange(in: map, item.start, item.end) { start, end in
                if first == nil { first = start }
                last = end
            }
            guard let first, first < last else { return nil }
            // A preedit wholly inside one band still paints a single
            // contiguous block, including all intervening visual lines.
            var fill = item
            fill.start = first
            fill.end = last
            return fill
        }
        return projected.isEmpty ? nil : projected
    }
}

extension ShapedText {
    // Passing the bounds explicitly avoids capturing them in a local function
    // with a borrowing argument (Swift 6.4's optimized SIL box promotion).
    private func includeLines(_ lines: Range<Int>, intersecting bytes: Range<Int>, offset: Float = 0,
                              all: Bool = false, top: inout Float, bottom: inout Float) {
        for i in lines {
            if !all {
                let range = lineUTF8Range(at: i)
                guard range.lowerBound < bytes.upperBound, bytes.lowerBound < range.upperBound else { continue }
            }
            let y = lineTopPt(i) + offset
            let h = lineBoxHeightPt(i)
            top = min(top, y)
            bottom = max(bottom, y + (h > 0 ? h : lineHeight))
        }
    }

    /// Vertical extent in logical points of the visual lines intersecting
    /// a display-byte interval, including line-height growth from tall spans.
    internal func lineSpanPoints(_ bytes: Range<Int>) -> (top: Float, bottom: Float)? {
        guard !bytes.isEmpty else { return nil }
        if let custom {
            guard let span = custom.lineSpan(bytes, linePx: lineHeight * custom.scale) else { return nil }
            return (span.0 / custom.scale, span.1 / custom.scale)
        }
        var top = Float.infinity, bottom = -Float.infinity
        if let columns {
            for column in columns.columns {
                columns.layout.includeLines(column.lines, intersecting: bytes, offset: column.yOffset / columns.scale,
                                            top: &top, bottom: &bottom)
            }
        } else if !paragraphSpans.isEmpty {
            // Unshaped and blank paragraphs retain a measured/estimated
            // block. Use it when the requested span crosses that paragraph.
            let first = partitionPoint(paragraphSpans) { p in
                p.end < bytes.lowerBound || (p.end == bytes.lowerBound && p.start < p.end)
            }
            for paragraph in paragraphSpans[first...] {
                if paragraph.start >= bytes.upperBound { break }
                let lines = paragraph.firstLine..<(paragraph.firstLine + paragraph.lineCount)
                includeLines(lines, intersecting: bytes, all: !paragraph.shaped || paragraph.isBlank,
                             top: &top, bottom: &bottom)
            }
        } else {
            includeLines(0..<lineCount, intersecting: bytes, top: &top, bottom: &bottom)
        }
        return top < bottom ? (top, bottom) : nil
    }
}

internal enum LineFillGeometry {
    /// Shared by the GPU, reference and snapshot paths. Origin and width are
    /// already in destination units. For point snapshots, unitScale is the
    /// reciprocal device scale so the bar still snaps to physical pixels.
    static func paint(
        _ fills: [LineFill],
        shaped: borrowing ShapedText,
        caseMap: TextCaseMapping? = nil,
        origin: Vec2, width: Float, scale: Vec2, localScale: Vec2, unitScale: Float = 1,
        clipY: (Float, Float)? = nil,
        emit: (SIMD4<Float>, Float, Color) -> Void
    ) {
        let boxWidth = max(width, shaped.size.x * scale.x)
        guard boxWidth > 0, !fills.isEmpty else { return }
        for fill in fills where fill.isVisible {
            let source = fill.range
            var range = caseMap?.displayedRange(forSourceUTF8Range: source) ?? source
            if let elided = shaped.elided {
                range = elided.mark(range.lowerBound, range.upperBound, isLink: false)
            }
            guard let span = shaped.lineSpanPoints(range) else { continue }
            let ox = fill.outsetX * scale.x
            let oy = fill.outsetY * scale.y
            let x = origin.x - ox
            let y = origin.y + span.top * scale.y - oy
            let bottom = origin.y + span.bottom * scale.y + oy
            if let (lo, hi) = clipY, y >= hi || bottom <= lo { continue }
            let w = boxWidth + 2 * ox
            let h = bottom - y
            guard h > 0, h.isFinite, w.isFinite, x.isFinite, y.isFinite else { continue }
            if let bg = fill.bg {
                let radius = min(fill.radius * scale.x, min(w, h) * 0.5)
                emit(SIMD4(x, y, w, h), radius, bg)
            }
            if let color = fill.leftBarColor, fill.leftBarWidth > 0 {
                let barWidth = localScale.x == 1
                    ? max(unitScale, (fill.leftBarWidth * scale.x / unitScale).rounded() * unitScale)
                    : max(localScale.x * unitScale, fill.leftBarWidth * scale.x)
                let wantedInset = localScale.y == 1
                    ? (2 * scale.y / unitScale).rounded() * unitScale
                    : 2 * scale.y
                let inset = min(wantedInset, h * 0.25)
                let barHeight = min(h, max(unitScale, h - 2 * inset))
                emit(SIMD4(x, y + inset, barWidth, barHeight), barWidth * 0.5, color)
            }
        }
    }
}
