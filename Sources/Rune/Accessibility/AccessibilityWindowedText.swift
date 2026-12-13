import RuneMotion

extension TextElision {
    internal func accessibilityContentRange(_ drawn: Range<Int>) -> Range<Int> {
        let a = drawn.lowerBound, b = drawn.upperBound
        let start = a < head ? a : (a < afterEllipsis ? head : tail + (a - afterEllipsis))
        let end = b <= head ? b : (b <= afterEllipsis ? tail : tail + (b - afterEllipsis))
        return start..<max(start, end)
    }

    /// Return only spans with actual characters. The marker never inherits
    /// a spelling error from either end of a cut.
    internal func visibleSpellingParts(_ original: Range<Int>) -> [Range<Int>] {
        var pieces = [Range<Int>]()
        if original.lowerBound < head {
            pieces.append(original.lowerBound..<min(original.upperBound, head))
        }
        if original.upperBound > tail {
            let start = afterEllipsis + (max(original.lowerBound, tail) - tail)
            pieces.append(start..<(afterEllipsis + (original.upperBound - tail)))
        }
        return pieces
    }
}

extension PositionedA11yRun {
    /// Fold the transient IME span into the public document's selected
    /// interval, or expose a single zero-byte stop on the caret line.
    mutating func foldComposition(model: String, selection: Range<Int>, composed: Range<Int>, caret: Int) {
        guard range.overlaps(composed) else { return }
        var left = Float.infinity, right = -Float.infinity, caretX: Float?
        var nextLengths = [UInt8](), nextPositions = [Float](), nextWidths = [Float]()
        var folded = false
        func append(_ count: UInt8, _ x: Float, _ width: Float) {
            nextLengths.append(count)
            nextPositions.append(x)
            nextWidths.append(width)
        }
        func flush(at start: Int, end: Int, fallback: Float) {
            if folded { return }
            folded = true
            let x = left.isFinite ? left : fallback
            let width = right.isFinite ? max(0, right - x) : 0
            if start <= composed.lowerBound, !selection.isEmpty {
                var index = selection.lowerBound
                while index < selection.upperBound {
                    let stop = SelectionMath.floorCharBoundary(in: model, offset: min(index + 255, selection.upperBound))
                    guard stop > index else { break }
                    append(UInt8(stop - index), x, index == selection.lowerBound ? width : 0)
                    index = stop
                }
            } else if (start <= caret && caret <= end) || start <= composed.lowerBound {
                append(0, caretX ?? (rtl ? x : x + width), 0)
            }
        }
        var at = range.lowerBound
        let fallback = rtl ? rect[2] : 0
        for k in lengths.indices {
            let x = positions[k], width = widths[k], next = at + Int(lengths[k])
            if next <= composed.lowerBound {
                append(lengths[k], x, width)
            } else if at >= composed.upperBound {
                flush(at: range.lowerBound, end: range.upperBound, fallback: fallback)
                append(lengths[k], x, width)
            } else {
                left = min(left, x)
                right = max(right, x + max(0, width))
                if caret <= at, caretX == nil { caretX = rtl ? x + width : x }
                else if caret >= next { caretX = rtl ? x : x + width }
                else if caret > at { caretX = x + width * 0.5 }
            }
            at = next
        }
        flush(at: range.lowerBound, end: range.upperBound, fallback: fallback)
        lengths = nextLengths
        positions = nextPositions
        widths = nextWidths
    }
}

extension Runtime {
    /// Publish only measured visible bands and the focused caret's line.
    /// The editor value stays whole and character indices live in that value.
    internal func accessibilityDrawnLines(
        _ node: FlatNode, field: TextEdit, source: String, shape: ShapedText, origin: Vec2,
        scale: Vec2, pixelScale: Float, rect: MotionRect, readOnly: Bool
    ) -> [PositionedA11yRun] {
        let model = field.a11yExposedText
        let elision = shape.elided
        let parent = hitGeometryByPath[node.path]?.parentScreenClip ?? node.clipRect
        let viewport = MotionRect.fromXYWH(0, 0, self.viewport.x, self.viewport.y)
        let clip = intersectRects(intersectRects(viewport, rect), parent)
        let content = elision?.drawnString(from: source) ?? source
        let start = field.displayPreeditStart()
        let selection = field.selectedUTF8Range
        let end = field.displayIndex(forUTF8Offset: selection.upperBound)
        let length = field.preedit?.text.utf8.count ?? 0
        let caret = field.preedit == nil
            ? field.displayIndex(forUTF8Offset: field.cursor)
            : start + min(field.preedit?.cursor?.upperBound ?? length, length)
        let drawnCaret = elision?.drawnOffset(forContent: caret, end: false) ?? caret
        guard var lines = AccessibilityShapedRuns.shaped(
            shape, text: content, origin: origin, scale: scale, pixelScale: pixelScale, window: clip,
            caret: field.focused ? drawnCaret : nil,
            upstream: field.anchor == field.cursor && field.caretAffinity == .upstream
        ), !lines.isEmpty else { return [] }
        if field.preedit == nil, field.spellcheckEnabled || node.el.spellcheck {
            var bands = [Range<Int>]()
            func append(_ band: Range<Int>) {
                guard !band.isEmpty else { return }
                if let last = bands.last, band.lowerBound <= last.upperBound + 256 {
                    bands[bands.count - 1] = last.lowerBound..<max(last.upperBound, band.upperBound)
                } else {
                    bands.append(band)
                }
            }
            for line in lines where !line.range.isEmpty {
                if let cut = elision {
                    let a = line.range.lowerBound, b = line.range.upperBound
                    if a < cut.head { append(a..<min(b, cut.head)) }
                    if b > cut.afterEllipsis {
                        let lower = cut.tail + max(0, a - cut.afterEllipsis)
                        append(lower..<(cut.tail + b - cut.afterEllipsis))
                    }
                } else {
                    append(line.range)
                }
            }
            var marks = accessibilitySpellingRanges(node, field: field, content: model, readOnly: readOnly, bands: bands)
            if let cut = elision {
                marks = AccessibilitySpelling.merged(marks.flatMap { cut.visibleSpellingParts($0) })
            }
            lines = AccessibilitySpelling.split(lines, content: nil, misspelled: marks)
        }
        let modelLen = model.utf8.count
        func modelByte(_ byte: Int, isEnd: Bool) -> Int {
            if field.preedit == nil || byte < start || (byte == start && !isEnd) {
                return min(byte, modelLen)
            }
            return min(modelLen, end + max(0, byte - start - length))
        }
        for i in lines.indices {
            let span = elision?.accessibilityContentRange(lines[i].range) ?? lines[i].range
            if field.preedit != nil, elision == nil {
                lines[i].foldComposition(model: model, selection: min(start, end)..<end,
                                         composed: start..<(start + length), caret: caret)
            }
            let a = modelByte(span.lowerBound, isEnd: false)
            let b = modelByte(span.upperBound, isEnd: true)
            lines[i].range = a..<max(a, b)
        }
        return lines
    }
}
