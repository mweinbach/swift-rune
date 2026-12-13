extension ShapedText {
    /// Check all lines for head and middle clamps. An unbreakable prefix can
    /// overflow the first line even when the final visible line fits.
    internal func elisionFits(
        style: TextStyle, scale: Float, maxWidth: Float, lines: Int?,
        checkAllLines: Bool
    ) -> Bool {
        let room = maxWidth + 0.5
        if let custom {
            let rows = custom.measured.lines
            func fits(_ row: MeasuredLine) -> Bool {
                !row.advance.isFinite || max(0, row.advance) * custom.scale <= room
            }
            guard let limit = lines else { return rows.first.map(fits) ?? true }
            guard rows.count <= limit else { return false }
            return checkAllLines ? rows.allSatisfy(fits) : rows.last.map(fits) ?? true
        }
        guard let limit = lines else {
            let first = lineAdvancesPx.first?.widthPx ?? lastLineAdvancePx
            return first + style.lineIndentPx(0, continuation: false, scale: scale) <= room
        }
        guard lineCount <= limit else { return false }
        guard lineCount > 0 else { return true }
        if style.lineLayouts.isEmpty && style.paragraphBlocks.isEmpty && style.placeholderIndent == 0 {
            let start = checkAllLines ? 0 : lineCount - 1
            for i in start..<lineCount {
                let indent: Float = i == 0 ? style.lineIndentPx(0, continuation: false, scale: scale) : 0
                if lineAdvancePx(at: i) + indent > room { return false }
            }
            return true
        }
        var paragraph = 0
        for i in 0..<lineCount {
            let wrapped = i > 0 && lineUTF8Range(at: i).lowerBound == lineUTF8Range(at: i - 1).upperBound
            if i > 0 && !wrapped { paragraph += 1 }
            guard checkAllLines || i == lineCount - 1 else { continue }
            let insets = style.paragraphInsetsPx(at: paragraph, scale: scale, rtl: lineIsRTL(at: i))
            let indent = style.lineIndentPx(paragraph, continuation: wrapped, scale: scale)
            if insets.x + insets.y + indent + lineAdvancePx(at: i) > room { return false }
        }
        return true
    }
}

extension TextElision {
    /// Binary-search *shaped* candidates, including the styled marker and
    /// projected inline content. Pills participate as whole graphemes.
    /// nil requests the cheaper bounded end-clamp search for wrapped text,
    /// or clips a single grapheme in place for a one-line end truncation.
    internal static func search(
        text: String, pills: [PillChip], style: TextStyle, scale: Float,
        maxWidth: Float, lines: Int?, options: MiddleTruncate?,
        measure: (TextElision) -> ShapedText
    ) -> (ShapedText, TextElision)? {
        let length = text.utf8.count
        if lines != nil && (style.elide == .end || options?.tailGraphemes == 0) { return nil }
        var size = BoundedElision.budget(length: length, lines: lines ?? 0,
                                         font: max(1, style.size * scale), width: maxWidth)
        var fixedStart: Int?
        if size < length, let fixed = options?.tailGraphemes {
            guard let start = BoundedElision.tailOffset(text, count: fixed, style: style, pills: pills) else {
                return nil
            }
            fixedStart = start
        }
        while true {
            let window = BoundedElision.window(text: text, style: style, pills: pills, lines: lines ?? 0,
                                               size: size, fixedStart: fixedStart)
            var reachedEdge = false
            let answer = search(window: window, text: text, pills: pills, style: style, scale: scale,
                                maxWidth: maxWidth, lines: lines, options: options,
                                reachedEdge: &reachedEdge, measure: measure)
            guard reachedEdge, window.gap != nil, !window.hitLineLimit else { return answer }
            size = BoundedElision.grow(size, to: length)
        }
    }

    private static func search(
        window: BoundedElision.Window, text: String, pills: [PillChip], style: TextStyle, scale: Float,
        maxWidth: Float, lines: Int?, options: MiddleTruncate?, reachedEdge: inout Bool,
        measure: (TextElision) -> ShapedText
    ) -> (ShapedText, TextElision)? {
        var mode = style.elide
        let marker = options?.ellipsis ?? ellipsis
        var tailCount = options?.tailGraphemes
        if let tailCount, tailCount <= 0 { mode = .end }
        let length = text.utf8.count
        let bounds = window.cuts
        let n = max(0, bounds.count - 1)

        func blank(_ index: Int) -> Bool {
            index != window.gap && !hasPillOverlap(pills, bounds[index], bounds[index + 1])
                && isBlankSlice(in: text, byteRange: bounds[index]..<bounds[index + 1])
        }
        func fits(_ candidate: ShapedText) -> Bool {
            candidate.elisionFits(style: style, scale: scale, maxWidth: maxWidth, lines: lines, checkAllLines: true)
        }
        var best: (ShapedText, TextElision)?
        if let tailCount, mode != .end {
            if tailCount >= n {
                mode = .end
            } else {
                let initial = TextElision(head: 0, tail: bounds[n - tailCount], ellipsis: marker)
                let suffix = measure(initial)
                if fits(suffix) { best = (suffix, initial) }
                else { mode = .end }
            }
        }
        if mode == .end {
            guard lines == nil, n > 1 || maxWidth <= 0 else { return nil }
            tailCount = nil
        }

        // Fixed suffixes retain their whitespace. All other edges are
        // trimmed without breaking graphemes, including CRLF.
        func cut(_ k: Int) -> TextElision {
            var head = k
            var tail = n
            if let tailCount {
                tail -= tailCount
            } else if mode == .middle {
                head -= k / 2
                tail -= k / 2
            } else if mode == .head {
                head = 0
                tail -= k
            }
            while head > 0 && blank(head - 1) { head -= 1 }
            if tailCount == nil {
                while tail < n && blank(tail) { tail += 1 }
            }
            return TextElision(head: bounds[head], tail: bounds[tail], ellipsis: marker)
        }

        let upper = min(window.maxKept, mode == .end || tailCount != nil || lines != nil
                        ? max(0, n - (tailCount ?? 0) - 1) : n)
        var kept = 0
        func tryKeeping(_ count: Int) -> Bool {
            let candidate = cut(count)
            let layout = measure(candidate)
            guard fits(layout) else { return false }
            kept = count
            best = (layout, candidate)
            return true
        }
        func refine() {
            var hi = upper
            while kept < hi {
                let mid = kept + (hi - kept + 1) / 2
                if !tryKeeping(mid) { hi = mid - 1 }
            }
        }
        refine()

        // Elision may join two partial words into a single oversized run.
        // Keeping a little more text can restore a break opportunity. Probe
        // beyond the outermost whitespace before accepting a short result.
        if let lines, lines > 1, n > 1, (best?.0.lineCount ?? 0) < lines {
            func probe(_ count: Int) {
                if count > kept && count <= upper && tryKeeping(count) { refine() }
            }
            if mode == .middle, let gap = (1..<(n - (tailCount ?? 0))).first(where: { blank($0) && !blank($0 - 1) }) {
                probe(tailCount == nil ? (gap + 2) * 2 - 1 : gap + 2)
            }
            if tailCount == nil, let gap = (0..<(n - 1)).last(where: { blank($0) && !blank($0 + 1) }) {
                probe((n - gap + 1) * (mode == .middle ? 2 : 1))
            }
        }

        reachedEdge = kept == upper
        if let best { return best }
        let fallback = mode == .end && maxWidth > 0
            ? TextElision(head: bounds[1], tail: length, ellipsis: marker)
            : cut(0)
        return (measure(fallback), fallback)
    }
}
