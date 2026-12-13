import RuneMotion

extension AccessibilityShapedRuns {
    private struct Span {
        var bytes: Range<Int>
        var left, right: Float
    }

    /// A custom measurer can report visual order or multiple overlapping
    /// clusters for one source interval. Emit their union at the first scalar
    /// and retain zero-advance entries for all remaining scalar boundaries.
    private static func measuredSpans(_ line: MeasuredLine) -> [Span] {
        var spans: [Span] = []
        spans.reserveCapacity(line.clusters.count)
        var ordered = true
        for c in line.clusters where !c.bytes.isEmpty {
            let x = c.x.lowerBound.isFinite ? c.x.lowerBound : 0
            let y = c.x.upperBound.isFinite ? c.x.upperBound : 0
            if let last = spans.last, c.bytes.lowerBound < last.bytes.upperBound { ordered = false }
            spans.append(Span(bytes: c.bytes, left: min(x, y), right: max(x, y)))
        }
        guard !ordered else { return spans }
        spans.sort { $0.bytes.lowerBound < $1.bytes.lowerBound }
        var count = 0
        for i in spans.indices {
            let span = spans[i]
            if count > 0, spans[count - 1].bytes.upperBound > span.bytes.lowerBound {
                let old = spans[count - 1]
                spans[count - 1] = Span(
                    bytes: old.bytes.lowerBound..<max(old.bytes.upperBound, span.bytes.upperBound),
                    left: min(old.left, span.left), right: max(old.right, span.right))
            } else {
                spans[count] = span
                count += 1
            }
        }
        spans.removeSubrange(count...)
        return spans
    }

    private static func isRTL(_ line: MeasuredLine) -> Bool {
        var first: Span?, last: Span?
        for c in line.clusters where !c.bytes.isEmpty {
            let x = c.x.lowerBound.isFinite ? c.x.lowerBound : 0
            let y = c.x.upperBound.isFinite ? c.x.upperBound : 0
            let s = Span(bytes: c.bytes, left: min(x, y), right: max(x, y))
            if let old = first, old.bytes.lowerBound == c.bytes.lowerBound {
                first = Span(bytes: old.bytes, left: min(old.left, s.left), right: max(old.right, s.right))
            } else if first == nil || c.bytes.lowerBound < first!.bytes.lowerBound { first = s }
            if let old = last, old.bytes.lowerBound == c.bytes.lowerBound {
                last = Span(bytes: old.bytes, left: min(old.left, s.left), right: max(old.right, s.right))
            } else if last == nil || c.bytes.lowerBound > last!.bytes.lowerBound { last = s }
        }
        if let first, let last, first.bytes.lowerBound < last.bytes.lowerBound {
            let diff = (last.left + last.right - first.left - first.right) * 0.5
            if abs(diff) > 1e-4 { return diff < 0 }
        }
        func stop(_ byte: Int) -> Float? {
            let chosen = line.carets.first { $0.byte == byte && $0.side == .downstream }
                ?? line.carets.first { $0.byte == byte }
            return chosen.map { $0.x.isFinite ? $0.x : 0 }
        }
        if !line.bytes.isEmpty, let start = stop(line.bytes.lowerBound), let end = stop(line.bytes.upperBound) {
            return end + 1e-4 < start
        }
        return false
    }

    static func lineBreakLength(_ text: String, at end: Int, upTo limit: Int,
                                hardBreak: Bool) -> Int {
        guard end >= 0, end < limit, limit <= text.utf8.count else { return 0 }
        let bytes = text.utf8
        let i = bytes.index(bytes.startIndex, offsetBy: end)
        if bytes[i] == 10 { return 1 }
        if bytes[i] == 13 {
            if end + 1 < limit && bytes[bytes.index(after: i)] == 10 { return 2 }
            if hardBreak { return 1 }
        }
        return 0
    }

    static func measured(_ layout: CustomTextLayout, text: String, origin: Vec2, scale: Vec2,
                         pixelScale: Float, window: MotionRect?, caret: Int?, upstream: Bool) -> [PositionedA11yRun]? {
        let lines = layout.measured.lines
        let factor = pixelScale.isFinite && pixelScale > 0 ? layout.scale / pixelScale : 1
        let xScale = factor * scale.x, yScale = factor * scale.y
        let count = text.utf8.count
        var results: [PositionedA11yRun] = []
        var next = 0
        let focused = caret.flatMap { layout.lineIndex($0, upstream ? .upstream : .downstream) }
        for i in lines.indices {
            let line = lines[i]
            let top = origin.y + (line.top.isFinite ? line.top : 0) * yScale
            let height = (line.height.isFinite ? max(0, line.height) : 0) * yScale
            if let window {
                if focused != i && (top >= window.bottom || top + height <= window.top || window.height <= 0) { continue }
                // A field may show more lines than the reader can consume. A
                // focused caret below this viewport still needs one line of its
                // own, including the upstream side of a soft wrap.
                if results.count >= AccessibilityTextGeometry.maxDrawnLines { break }
                if let focused, focused > i,
                   results.count == AccessibilityTextGeometry.maxDrawnLines - 1 { continue }
            } else if results.count >= Int(A11yPositionedText.linkBase) - 2 || line.bytes.lowerBound != next {
                return nil
            }
            guard line.bytes.lowerBound >= 0, line.bytes.upperBound <= count,
                  SelectionMath.floorCharBoundary(in: text, offset: line.bytes.lowerBound) == line.bytes.lowerBound,
                  SelectionMath.floorCharBoundary(in: text, offset: line.bytes.upperBound) == line.bytes.upperBound else { return nil }
            let part = String(decoding: text.utf8.dropFirst(line.bytes.lowerBound).prefix(line.bytes.count), as: UTF8.self)
            var lengths = part.unicodeScalars.map { UInt8($0.utf8.count) }
            var positions = [Float](), widths = [Float]()
            positions.reserveCapacity(lengths.count)
            widths.reserveCapacity(lengths.count)
            let spans = measuredSpans(line)
            let (left, right) = line.xSpan
            let w = max(right - left, line.fullAdvance.isFinite ? line.fullAdvance : 0,
                        line.advance.isFinite ? line.advance : 0, 0)
            let rtl = isRTL(line)
            var cursor = line.bytes.lowerBound, index = 0, emitted = -1
            for length in lengths {
                while index < spans.count && spans[index].bytes.upperBound <= cursor { index += 1 }
                if index < spans.count, spans[index].bytes.contains(cursor) {
                    let cluster = spans[index]
                    let x = rtl && window == nil ? left + w - cluster.right : cluster.left - left
                    positions.append(max(0, x) * xScale)
                    widths.append(emitted == index ? 0 : max(0, cluster.right - cluster.left) * xScale)
                    emitted = index
                } else {
                    positions.append(0)
                    widths.append(0)
                }
                cursor += Int(length)
            }
            var words: [UInt8] = window == nil ? TextSegmenter.wordStartsForLengths(part, lengths: lengths) : []
            if window == nil, !results.isEmpty, part.unicodeScalars.first?.properties.isWhitespace == false,
               words.first != 0 { words.insert(0, at: 0) }
            let upper = i + 1 < lines.count ? lines[i + 1].bytes.lowerBound :
                (line.end == .hardBreak ? count : line.bytes.upperBound)
            let br = lineBreakLength(text, at: cursor, upTo: min(count, upper), hardBreak: line.end == .hardBreak)
            if br > 0 {
                lengths.append(UInt8(br))
                positions.append(rtl && window != nil ? 0 : w * xScale)
                widths.append(0)
            }
            next = cursor + br
            results.append(PositionedA11yRun(
                range: line.bytes.lowerBound..<next,
                rect: [origin.x + left * xScale, top, w * xScale, height],
                lengths: lengths, positions: positions, widths: widths,
                wordStarts: words, continuesLine: false, rtl: rtl))
        }
        return window == nil && next != count ? nil : results
    }
}
