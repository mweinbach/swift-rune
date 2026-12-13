import RuneMotion

/// Grapheme extents from Rune's shaped lines. Fully clipped cells retain their line and offsets.
internal struct AccessibilityTextCell {
    let start, end, line: Int32
    let x, y, width, height: Double
    let hitMidpoint: Double
    let rtl: Bool
}

internal enum AccessibilityTextGeometry {
    enum OffsetUnit {
        case utf16, unicodeScalars
    }
    static let byteLimit = 64 * 1024

    static let maxDrawnLines = 512

    static func needsLineWindow(_ text: String, _ shaped: ShapedText) -> Bool {
        text.utf8.count > byteLimit || shaped.paragraphSpans.contains { !$0.shaped && !$0.isBlank }
    }

    /// Keep the entire field addressable, but only materialize a bounded
    /// window of lines when the layout is lazy or exceeds the run budget.
    /// Offsets are absolute positions in the exposed value, even if the first
    /// published line is thousands of characters into the document.
    static func visibleLineIndices(in shaped: ShapedText, origin: Vec2, scale: Vec2, clip: MotionRect,
                                   caret: Int?, upstream: Bool) -> [Int] {
        let lines = shaped.portableLines
        var selected: [Int] = []
        var caretLine: Int?, paragraph = 0
        for (i, line) in lines.enumerated() {
            if selected.count >= maxDrawnLines && caret == nil { break }
            while paragraph < shaped.paragraphSpans.count,
                  i >= shaped.paragraphSpans[paragraph].firstLine + shaped.paragraphSpans[paragraph].lineCount {
                paragraph += 1
            }
            if paragraph < shaped.paragraphSpans.count {
                let span = shaped.paragraphSpans[paragraph]
                if !span.shaped && !span.isBlank && i >= span.firstLine { continue }
            }
            let y = origin.y + line.originY * scale.y
            if selected.count < maxDrawnLines, clip.bottom > clip.top,
               y < clip.bottom, y + shaped.lineBoxHeightPt(i) * scale.y > clip.top {
                selected.append(i)
            }
            if let caret, caret >= line.utf8Start && caret <= line.utf8Start + line.text.utf8.count,
               !upstream || caretLine == nil { caretLine = i }
        }
        if let caretLine, !selected.contains(caretLine) {
            if selected.count == maxDrawnLines { selected.removeLast() }
            selected.append(caretLine)
            selected.sort()
        }
        return selected
    }

    static func cells(for text: String, shaped: ShapedText, origin: Vec2, scale: Vec2,
                      pixelScale: Float, clip: MotionRect, unit: OffsetUnit = .utf16,
                      caret: Int? = nil, upstream: Bool = false) -> [AccessibilityTextCell]? {
        guard !shaped.wasTruncated, shaped.elided == nil, !shaped.portableLines.isEmpty,
              origin.x.isFinite, origin.y.isFinite, scale.x.isFinite, scale.y.isFinite,
              scale.x > 0, scale.y > 0, pixelScale.isFinite, pixelScale > 0 else { return nil }
        let windowed = needsLineWindow(text, shaped)
        let lines = shaped.portableLines
        guard windowed || lines[0].utf8Start == 0 else { return nil }
        let bytes = text.utf8
        guard bytes.count <= Int32.max else { return nil }
        let selected = windowed ? visibleLineIndices(in: shaped, origin: origin, scale: scale,
                                                       clip: clip, caret: caret, upstream: upstream) : []
        var cells = [AccessibilityTextCell]()
        var units: [Int32] = []
        var prior = bytes.startIndex
        var priorOffset = 0
        // Scan any gap only once. In particular, do not copy the entire editor
        // buffer or allocate a byte-position table proportional to its length.
        for position in (windowed ? selected.indices : lines.indices) {
            let index = windowed ? selected[position] : position
            let line = lines[index]
            let start = line.utf8Start
            let next = index + 1 < lines.count ? lines[index + 1].utf8Start : bytes.count
            guard start >= 0, next >= start, next <= bytes.count,
                  line.text.utf8.count <= next - start else { return nil }
            let end = start + line.text.utf8.count
            let first = bytes.index(bytes.startIndex, offsetBy: start)
            let last = bytes.index(first, offsetBy: end - start)
            guard prior <= first, first.samePosition(in: text) != nil, last.samePosition(in: text) != nil,
                  bytes[first..<last].elementsEqual(line.text.utf8) else { return nil }
            let gap = text[prior..<first]
            priorOffset += unit == .utf16 ? gap.utf16.count : gap.unicodeScalars.count
            units.removeAll(keepingCapacity: true)
            units.append(contentsOf: repeatElement(-1, count: end - start + 1))
            units[0] = Int32(priorOffset)
            var byte = 0
            for ch in line.text {
                byte += ch.utf8.count
                priorOffset += unit == .utf16 ? ch.utf16.count : ch.unicodeScalars.count
                units[byte] = Int32(priorOffset)
            }
            prior = last
            let visual = shaped.visualCells(on: index)
            guard visual.count == line.text.count else { return nil }
            let h = shaped.lineBoxHeightPt(index)
            func cell(_ lo: Int, _ hi: Int, x: Float, width: Float, rtl: Bool) -> AccessibilityTextCell {
                let left = origin.x + (line.originX + x) * scale.x
                let top = origin.y + line.originY * scale.y
                let right = left + width * scale.x
                let bottom = top + h * scale.y
                let x0 = max(clip.left, left), y0 = max(clip.top, top)
                let w = min(clip.right, right) - x0, clippedH = min(clip.bottom, bottom) - y0
                // A visible insertion edge has zero width and positive height. A hidden glyph has neither.
                let visibleEdge = width == 0 && clip.width > 0 && left >= clip.left && left <= clip.right
                let visible = clippedH > 0 && (w > 0 || visibleEdge)
                return AccessibilityTextCell(start: units[lo - start], end: units[hi - start], line: Int32(index),
                                           x: Double(x0 * pixelScale), y: Double(y0 * pixelScale),
                                           width: visible ? Double(max(0, w) * pixelScale) : 0,
                                           height: visible ? Double(clippedH * pixelScale) : 0,
                                           hitMidpoint: Double((left + width * scale.x / 2) * pixelScale), rtl: rtl)
            }
            for item in visual {
                let range = item.range
                guard range.lowerBound >= start, range.upperBound <= end, !range.isEmpty,
                      units[range.lowerBound - start] >= 0, units[range.upperBound - start] >= 0 else { return nil }
                cells.append(cell(range.lowerBound, range.upperBound, x: item.left, width: item.width, rtl: item.rtl))
            }
            let rtl = shaped.lineIsRTL.indices.contains(index) && shaped.lineIsRTL[index]
            if end < next {
                // The layout omits paragraph separators from its line text. They occupy document
                // positions but have no ink; use the last logical character's trailing edge.
                // A waiting paragraph can leave an arbitrarily large gap. Do
                // not attribute that unshaped text to the preceding line.
                guard next - end <= 4, let separatorEnd = bytes.index(last, offsetBy: next - end).samePosition(in: text),
                      let separator = text[last..<separatorEnd].first, separator.isNewline,
                      separator.utf8.count == next - end else {
                    if windowed { continue }
                    return nil
                }
                units.append(contentsOf: repeatElement(-1, count: next - end))
                priorOffset += unit == .utf16 ? separator.utf16.count : separator.unicodeScalars.count
                units[next - start] = Int32(priorOffset)
                prior = separatorEnd
                let trailing = visual.first { $0.range.upperBound == end }?.trailingX ?? 0
                cells.append(cell(end, next, x: trailing, width: 0, rtl: rtl))
            } else if line.text.isEmpty {
                cells.append(cell(start, start, x: 0, width: 0, rtl: rtl))
            }
        }
        return cells
    }
}

/// Geometry uses the same retained text layout and transforms as paint. Rectangles
/// are window-relative. The destination selects logical coordinates or physical pixels.
internal struct AccessibilityFieldTextLayout {
    let text: String
    let box: TextLayoutBox
    let origin, scale: Vec2
    let clip: MotionRect
    let usesPlaceholder: Bool
    var caret: Int? = nil
    var upstream = false

    func cells(unit: AccessibilityTextGeometry.OffsetUnit, pixelScale: Float) -> [AccessibilityTextCell]? {
        var shaped = box.shaped
        if usesPlaceholder {
            guard !shaped.portableLines.isEmpty else { return nil }
            // The empty field's caret is painted at the placeholder's first insertion position.
            let caret = shaped.portableCaret(on: 0, at: 0)
            shaped = ShapedText(size: Vec2(0, caret.w), lineCount: 1, lineHeight: caret.w,
                                glyphs: [], underlines: [], backgrounds: [],
                                portableLines: [(0, "", caret.y, caret.x, [0])])
        }
        return AccessibilityTextGeometry.cells(for: text, shaped: shaped, origin: origin, scale: scale,
                                               pixelScale: pixelScale, clip: clip, unit: unit, caret: caret, upstream: upstream)
    }
}

extension Runtime {
    internal func accessibilityTextLayout(target: String, clip: MotionRect) -> AccessibilityFieldTextLayout? {
        guard let index = a11yTargetIndex(target) else { return nil }
        let node = flatNodes[index]
        guard !node.el.isSecure, !node.el.inheritsSecureText,
              let edit = node.el.handlers.editLens?.get(state), !edit.isSecure,
              let box = nodeTextLayouts[node.nodeId]?.box, hitGeometryByPath[node.path]?.turn == nil else { return nil }
        let rect = presentedRectByPath[node.path] ?? node.targetRect
        let scale = presentedScales[node.path] ?? Vec2(1, 1)
        let scroll = edit.multiline ? 0 : (inputScroll[node.path] ?? 0)
        let origin = Vec2(rect.x + (node.el.layout.padding.left - scroll) * scale.x,
                          rect.y + node.el.layout.padding.top * scale.y)
        let parent = hitGeometryByPath[node.path]?.parentScreenClip ?? clip
        let visible = intersectRects(intersectRects(clip, rect), parent)
        let placeholder = edit.text.isEmpty && node.el.placeholder?.isEmpty == false && box.authText.utf8.elementsEqual((node.el.placeholder ?? "").utf8)
        // Concealed/replaced ranges: the geometry is of the visible text the field exposes
        // (`a11y/text/long_field.rs` `display_plain()`, 226090a5e/17b7cc5ac).
        let display = node.el.withEditDisplayOverrides(edit)
        let exposed = display.a11yExposedText
        guard placeholder || TextUTF8Key.equalBytes(box.authText, exposed) else { return nil }
        return AccessibilityFieldTextLayout(text: exposed, box: box, origin: origin, scale: scale, clip: visible,
                                            usesPlaceholder: placeholder,
                                            caret: focusedPath == node.path ? display.displayIndex(forUTF8Offset: edit.cursor) : nil,
                                            upstream: edit.anchor == edit.cursor && edit.caretAffinity == .upstream)
    }
}
