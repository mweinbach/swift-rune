import RuneMotion

/// A directional visual run from an input's current layout. Positions are in
/// window points. Ranges index the UTF-16 document exposed to UIKit, including
/// any active composition. Each grapheme has one hit target.
internal struct FieldLine: Equatable {
    struct Cell: Equatable {
        var range: Range<Int>
        var left: Float
        var right: Float
        var lineBreak: Bool
    }

    var range: Range<Int>
    var rect: MotionRect
    var cells: [Cell]
    var rtl: Bool
    var continuesLine: Bool

    var leadingX: Float {
        guard let first = cells.first else { return rect.left }
        return rtl ? first.right : first.left
    }
    var trailingX: Float {
        guard let last = cells.last else { return rect.left }
        return rtl ? last.left : last.right
    }
}

/// Maps graphemes from the layout back to the text document in a single pass.
/// Adjacent glyphs belonging to one replacement label share one source range.
private struct FieldDocumentOffsets {
    private let map: DisplayMap
    private let selection: Range<Int>
    private let marked: Range<Int>?
    private let document: String
    private var iterator: String.UnicodeScalarView.Iterator
    private var byte = 0
    private var offset = 0
    private var previous: (Range<Int>, Range<Int>)?

    init(edit: TextEdit, document: String, marked: Range<Int>?) {
        map = edit.displayMap()
        selection = edit.selectedUTF8Range
        self.marked = marked
        self.document = document
        iterator = document.unicodeScalars.makeIterator()
    }

    private func documentByte(_ at: Int, end: Bool) -> Int {
        if let marked, at >= marked.lowerBound && at <= marked.upperBound {
            return selection.lowerBound + at - marked.lowerBound
        }
        let value = end ? map.displayToModel(at) : map.displayToModelStart(at)
        if let marked, at > marked.upperBound { return value + marked.count - selection.count }
        return value
    }

    private mutating func utf16(_ target: Int) -> Int {
        if target < byte {
            return ImeUTF16Bridge.utf16Offset(in: document, fromUTF8Offset: target)
        }
        while byte < target, let scalar = iterator.next() {
            byte += scalar.utf8.count
            offset += scalar.utf16.count
        }
        return offset
    }

    mutating func units(_ drawn: Range<Int>) -> Range<Int> {
        let lower = documentByte(drawn.lowerBound, end: false)
        let upper = max(lower, documentByte(drawn.upperBound, end: !drawn.isEmpty))
        let raw = lower..<upper
        if let previous, previous.0 == raw { return previous.1 }
        let lo = utf16(lower)
        let hi = max(lo, utf16(upper))
        previous = (raw, lo..<hi)
        return lo..<hi
    }
}

private struct FieldLineBuilder {
    var offsets: FieldDocumentOffsets
    var lines: [FieldLine] = []

    mutating func addRow(
        _ cells: [PortableCaretCell], start: Int, separator: Range<Int>?,
        origin: Vec2, height: Float, scale: Float, width: Float
    ) {
        let count = lines.count
        var row = [FieldLine.Cell]()
        var rtl = false
        var left = Float.infinity
        var right = -Float.infinity
        func push() {
            guard let first = row.first, let last = row.last else { return }
            lines.append(FieldLine(
                range: first.range.lowerBound..<last.range.upperBound,
                rect: .fromXYWH(left, origin.y, max(0, right - left), height),
                cells: row, rtl: rtl, continuesLine: lines.count > count
            ))
            row = []
            left = .infinity
            right = -.infinity
        }
        for cell in cells.sorted(by: { $0.range.lowerBound < $1.range.lowerBound }) {
            let range = offsets.units(cell.range)
            let x = origin.x + cell.left * scale
            let end = x + max(0, cell.width * scale)
            if let last = row.indices.last, row[last].range == range {
                row[last].left = min(row[last].left, x)
                row[last].right = max(row[last].right, end)
            } else {
                if !row.isEmpty && cell.rtl != rtl { push() }
                rtl = cell.rtl
                row.append(FieldLine.Cell(range: range, left: x, right: end, lineBreak: false))
            }
            left = min(left, x)
            right = max(right, end)
        }
        if let separator, !separator.isEmpty {
            let x = row.last.map { rtl ? $0.left : $0.right } ?? origin.x
            row.append(FieldLine.Cell(range: offsets.units(separator), left: x, right: x, lineBreak: true))
            left = min(left, x)
            right = max(right, x)
        }
        push()
        if lines.count == count {
            lines.append(FieldLine(
                range: offsets.units(start..<start),
                rect: .fromXYWH(origin.x, origin.y, max(0, width), height),
                cells: [], rtl: false, continuesLine: false
            ))
        }
    }

    mutating func addGeometry(
        _ geometry: [TextGeometryLine], text: String, origin: Vec2, scale: Vec2
    ) -> Bool {
        let bytes = text.utf8
        var previous = 0
        for line in geometry {
            let span = line.range
            guard span.lowerBound == previous, span.upperBound <= bytes.count,
                  line.rect.count >= 4, line.rect.allSatisfy(\.isFinite),
                  line.carets.allSatisfy(\.isFinite) else { return false }
            previous = span.upperBound
            let first = bytes.index(bytes.startIndex, offsetBy: span.lowerBound)
            let last = bytes.index(bytes.startIndex, offsetBy: span.upperBound)
            let slice = String(decoding: bytes[first..<last], as: UTF8.self)
            guard slice.utf8.count == span.count, line.carets.count > slice.unicodeScalars.count else { return false }
            var scalar = 0
            var start = span.lowerBound
            var cells: [PortableCaretCell] = []
            var separator: Range<Int>?
            for char in slice {
                let end = start + char.utf8.count
                if char.isNewline {
                    separator = start..<end
                } else {
                    let x = line.carets[scalar]
                    scalar += char.unicodeScalars.count
                    let next = line.carets[scalar]
                    cells.append(PortableCaretCell(range: start..<end, left: min(x, next) - line.rect[0],
                                                   width: abs(next - x), rtl: x > next, space: char.isWhitespace))
                }
                start = end
            }
            addRow(cells, start: span.lowerBound, separator: separator,
                   origin: Vec2(origin.x + line.rect[0] * scale.x, origin.y + line.rect[1] * scale.y),
                   height: line.rect[3] * scale.y, scale: scale.x, width: line.rect[2] * scale.x)
        }
        return previous == bytes.count
    }
}

extension Runtime {
    /// The same glyph positions used by paint, including scrolling and zoom.
    /// Never return character information from a secure or unavailable field.
    internal func focusedFieldLines() -> [FieldLine]? {
        guard let path = focusedPath, let index = currentNodeIndex(path),
              !subtreeExiting(index), !isNodeDisabled(index), !flatNodes[index].effectiveInert,
              !isInSecureTextQuerySubtree(index),
              let snapshot = IOSTextInputBridge.snapshot(of: self), !snapshot.isSecure else { return nil }
        syncRetainedHitsForInput()
        let node = flatNodes[index]
        guard let lens = node.el.handlers.activeEditLens(in: state) else { return nil }
        let edit = node.el.withEditDisplayOverrides(lens.get(state))
        guard !edit.isSecure else { return nil }
        let shown = edit.display()
        let rect = presentedRectByPath[path] ?? node.targetRect
        let zoom = zoom()
        let pose = presentedScales[path] ?? Vec2(1, 1)
        let scale = Vec2(pose.x * zoom, pose.y * zoom)
        let origin = Vec2(rect.x * zoom, rect.y * zoom)
        var builder = FieldLineBuilder(offsets: FieldDocumentOffsets(
            edit: edit, document: snapshot.displayText, marked: shown.preedit
        ))
        if let geometry = node.el.textGeometryLines {
            guard builder.addGeometry(geometry, text: shown.text, origin: origin, scale: scale) else { return nil }
            return builder.lines
        }
        guard let record = nodeTextLayouts[node.nodeId], record.isInput else { return nil }
        let inset = textInsets(node)
        let inner = max(0, node.localSize.x - inset.left - inset.right)
        let shape: ShapedText
        if node.el.hasLineWidgets {
            shape = inputCaretLayout(node, edit: edit, innerWidth: inner).0
        } else {
            guard shown.text.isEmpty || record.box.authText.utf8.elementsEqual(shown.text.utf8) else { return nil }
            shape = record.box.shaped
        }
        let scroll = edit.multiline ? 0 : (inputScroll[path] ?? 0)
        let align = TextBoxGeometry.inlineOffset(
            align: node.el.textStyle.align, wrap: edit.multiline ? node.el.textStyle.wrap : .noWrap,
            shaped: shape, innerWidth: inner, pixelScale: pixelScale
        )
        let textOrigin = Vec2(origin.x + (inset.left + align - scroll) * scale.x, origin.y + inset.top * scale.y)
        let length = shown.text.utf8.count
        let count = length == 0 ? 0 : shape.cursorLineCount
        for i in 0..<count {
            let range = shape.lineUTF8Range(at: i)
            guard range.lowerBound >= 0, range.upperBound <= length else { continue }
            let next = i + 1 < count ? shape.lineUTF8Range(at: i + 1).lowerBound : length
            let separator = next > range.upperBound && next <= length ? range.upperBound..<next : nil
            let start = Vec2(shape.lineOriginXPt(at: i) * scale.x, shape.lineTopPt(i) * scale.y)
            let cells: [PortableCaretCell]
            let factor: Float
            #if canImport(CoreText) && canImport(CoreGraphics)
            if shape.lineStrings.indices.contains(i), let line = shape.lineStrings[i].ctLine {
                cells = shape.coreTextVisualCells(on: i, in: line)
                factor = scale.x / max(1e-4, record.box.pixelScale)
            } else if shape.portableLines.indices.contains(i) {
                cells = shape.visualCells(on: i)
                factor = scale.x
            } else { continue }
            #else
            cells = shape.visualCells(on: i)
            factor = scale.x
            #endif
            builder.addRow(cells, start: range.lowerBound, separator: separator,
                           origin: Vec2(textOrigin.x + start.x, textOrigin.y + start.y), height: shape.lineBoxHeightPt(i) * scale.y,
                           scale: factor, width: 0)
        }
        if length == 0 || (shown.text.last?.isNewline == true && builder.lines.last?.range.isEmpty != true) {
            let caret = textSystem.caretRect(in: shape, utf8Offset: length, upstream: false, pixelScale: pixelScale)
            let height = caret.w > 0 ? caret.w : node.el.textStyle.resolvedLineHeight
            builder.addRow([], start: length, separator: nil,
                           origin: Vec2(textOrigin.x + caret.x * scale.x, textOrigin.y + caret.y * scale.y),
                           height: height * scale.y, scale: scale.x, width: 0)
        }
        return builder.lines
    }
}
