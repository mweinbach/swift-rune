import Foundation

extension TextMeasure {
    /// Visual lines of `text` laid out in `style` at `maxWidth` points: each line's UTF-8 byte
    /// range (without trailing line-break characters) and its baseline offset from the top in
    /// points (`rune::text::measure_lines`). Empty text has no lines. Wraps when `maxWidth` is set.
    public static func measureLines(_ text: String, style: TextStyle, maxWidth: Float?) -> [(Range<Int>, Float)] {
        guard !text.isEmpty else { return [] }
        var effective = style
        if maxWidth != nil && effective.wrap == .noWrap { effective.wrap = .wrap }
        return ThreadTextMeasurer.current.withSystem { system in
            let shaped = system.shape(text: text, style: effective, maxWidth: maxWidth, pixelScale: 1.0, emitGlyphs: false)
            let lines = system.visualLines(in: shaped)
            let bytes = Array(text.utf8)
            var out: [(Range<Int>, Float)] = []
            out.reserveCapacity(lines.count)
            for (i, line) in lines.enumerated() {
                let start = min(max(0, line.utf8Start), bytes.count)
                var end = min(max(start, line.utf8End), bytes.count)
                while end > start, bytes[end - 1] == 0x0A || bytes[end - 1] == 0x0D { end -= 1 }
                let baseline: Float
                if i < shaped.lineBaselinesPx.count {
                    baseline = shaped.lineBaselinesPx[i]
                } else {
                    baseline = shaped.lineTopPt(i) + style.size * 0.8
                }
                out.append((start..<end, baseline))
            }
            return out
        }
    }
}
