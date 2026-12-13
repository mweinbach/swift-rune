/// A glyph run or visual cell on one line in local device coordinates.
/// The source unit is UTF-8 for shaped Swift geometry and UTF-16 for Core Text.
struct TextEdgeRun {
    var range: Range<Int>
    var left: Float
    var right: Float
    var rtl: Bool
}

/// Background continuation edges must meet the line break without growing
/// over adjacent punctuation. Only the first and last fragments can have
/// one open edge, so unwrapped and interior lines never need the run scan.
enum WrappedTextEdges {
    static func pads(_ pad: Float, for span: Range<Int>, line: Range<Int>,
                     rtl: Bool, runs: () -> [TextEdgeRun]) -> SIMD2<Float> {
        guard pad > 0, !span.isEmpty else { return SIMD2(repeating: pad) }
        let starts = span.lowerBound >= line.lowerBound
        let ends = span.upperBound <= line.upperBound
        if starts && ends { return SIMD2(repeating: pad) }
        if !starts && !ends { return .zero }
        let items = runs()
        var x0 = Float.infinity, x1 = -Float.infinity
        var direction: Bool?
        for item in items where item.range.overlaps(span) && item.right > item.left {
            x0 = min(x0, item.left)
            x1 = max(x1, item.right)
            if direction == nil || (starts && item.range.lowerBound <= span.lowerBound)
                || (ends && item.range.upperBound >= span.upperBound) { direction = item.rtl }
        }
        // A directional isolate may have its own physical padding spaces.
        // Follow the nearest outside run touching either visual edge.
        var onLeft = starts != (direction ?? rtl)
        var distance = Int.max
        for item in items where item.right > item.left {
            let delta = starts ? span.lowerBound - item.range.upperBound : item.range.lowerBound - span.upperBound
            if delta < 0 || delta > distance { continue }
            if abs(item.right - x0) < 1.5 {
                distance = delta
                onLeft = true
            } else if abs(item.left - x1) < 1.5 {
                distance = delta
                onLeft = false
            }
        }
        return onLeft ? SIMD2(pad, 0) : SIMD2(0, pad)
    }
}

extension TextRangeGeometry {
    func wrappedPads(_ pad: Float, for span: Range<Int>, row: Int) -> SIMD2<Float> {
        let line = shaped.lineUTF8Range(at: row)
        let rtl = shaped.lineIsRTL(at: row)
        return WrappedTextEdges.pads(pad, for: span, line: line, rtl: rtl) {
            #if canImport(CoreText) && canImport(CoreGraphics)
            if shaped.lineStrings.indices.contains(row), let ct = shaped.lineStrings[row].ctLine {
                return shaped.coreTextVisualCells(on: row, in: ct).map {
                    TextEdgeRun(range: $0.range, left: $0.left, right: $0.left + $0.width, rtl: $0.rtl)
                }
            }
            #endif
            if let custom = shaped.custom, custom.measured.lines.indices.contains(row) {
                return custom.measured.lines[row].clusters.map {
                    TextEdgeRun(range: $0.bytes, left: $0.x.lowerBound * scale,
                                right: $0.x.upperBound * scale, rtl: rtl)
                }
            }
            guard let cells = shaped.portableBidiCells[row] else { return [] }
            return cells.map {
                TextEdgeRun(range: $0.range, left: $0.left * scale,
                            right: ($0.left + $0.width) * scale, rtl: $0.rtl)
            }
        }
    }
}
