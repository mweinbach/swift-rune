import RuneMotion

/// Build logical runs from the caret cells used by hit testing. A mixed
/// direction line can have several visual origins, ordered by source byte.
enum AccessibilityShapedRuns {
    private static func words(in text: String, range: Range<Int>, lengths: [UInt8],
                              lineStart: Bool) -> [UInt8] {
        let raw = text.utf8.dropFirst(range.lowerBound).prefix(range.count)
        let (visible, cells) = A11yPositionedText.stripTrailingBreak(String(decoding: raw, as: UTF8.self), lengths)
        var starts = TextSegmenter.wordStartsForLengths(visible, lengths: cells)
        if lineStart, range.lowerBound > 0, !cells.isEmpty, visible.first?.isWhitespace == false, starts.first != 0 {
            starts.insert(0, at: 0)
        }
        return starts
    }

    /// Input geometry uses Unicode scalars and coordinates measured from
    /// the field's border box, independently of the font or display scale.
    static func custom(_ lines: [TextGeometryLine], text: String, rect: MotionRect,
                       scale: Vec2) -> [PositionedA11yRun]? {
        guard !lines.isEmpty, lines.count <= Int(A11yPositionedText.linkBase) - 2 else { return nil }
        var result: [PositionedA11yRun] = []
        var byte = 0
        for line in lines {
            guard line.range.lowerBound == byte, line.range.upperBound <= text.utf8.count, line.rect.count >= 4,
                  let last = line.carets.last, line.carets.allSatisfy(\.isFinite), line.rect.allSatisfy(\.isFinite),
                  SelectionMath.floorCharBoundary(in: text, offset: line.range.upperBound) == line.range.upperBound else { return nil }
            let part = String(decoding: text.utf8.dropFirst(byte).prefix(line.range.count), as: UTF8.self)
            let lengths = part.unicodeScalars.map { UInt8($0.utf8.count) }
            func at(_ index: Int) -> Float { index < line.carets.count ? line.carets[index] : last }
            let positions = lengths.indices.map { (at($0) - line.rect[0]) * scale.x }
            let widths = lengths.indices.map { (at($0 + 1) - at($0)) * scale.x }
            let run = PositionedA11yRun(range: line.range,
                rect: [rect.x + line.rect[0] * scale.x, rect.y + line.rect[1] * scale.y,
                       line.rect[2] * scale.x, line.rect[3] * scale.y],
                lengths: lengths, positions: positions, widths: widths,
                wordStarts: words(in: text, range: line.range, lengths: lengths, lineStart: true),
                continuesLine: false)
            run.forEachChunk(value: part) { chunk, _, _, _ in result.append(chunk) }
            guard result.count <= PositionedA11yRun.maxRuns else { return nil }
            byte = line.range.upperBound
        }
        return byte == text.utf8.count ? result : nil
    }

    static func shaped(_ shape: ShapedText, text: String, origin: Vec2, scale: Vec2,
                       pixelScale: Float = 1, window: MotionRect? = nil, caret: Int? = nil,
                       upstream: Bool = false) -> [PositionedA11yRun]? {
        if let custom = shape.custom {
            return measured(custom, text: text, origin: origin, scale: scale, pixelScale: pixelScale,
                            window: window, caret: caret, upstream: upstream)
        }
        let lines = shape.portableLines
        guard !lines.isEmpty else { return nil }
        if window == nil {
            guard !shape.wasTruncated, shape.elided == nil, lines.first?.utf8Start == 0,
                  lines.count <= Int(A11yPositionedText.linkBase) - 2,
                  !AccessibilityTextGeometry.needsLineWindow(text, shape) else { return nil }
        }
        let selected = window.map { AccessibilityTextGeometry.visibleLineIndices(
            in: shape, origin: origin, scale: scale, clip: $0, caret: caret, upstream: upstream)
        }
        var result: [PositionedA11yRun] = []
        let bytes = text.utf8
        for j in (selected?.indices ?? lines.indices) {
            let i = selected?[j] ?? j
            let line = lines[i]
            let start = line.utf8Start
            var end = i + 1 < lines.count ? lines[i + 1].utf8Start : bytes.count
            if window != nil {
                guard start >= 0, start <= bytes.count, line.text.utf8.count <= bytes.count - start else { continue }
                let stop = start + line.text.utf8.count
                end = stop + lineBreakLength(text, at: stop, upTo: min(end, bytes.count), hardBreak: true)
            }
            guard start >= 0, end >= start, end <= bytes.count,
                  line.text.utf8.count <= end - start,
                  bytes.dropFirst(start).prefix(line.text.utf8.count).elementsEqual(line.text.utf8),
                  SelectionMath.floorCharBoundary(in: text, offset: end) == end else { return nil }
            let cells = shape.visualCells(on: i).sorted { $0.range.lowerBound < $1.range.lowerBound }
            let y = origin.y + line.originY * scale.y
            let height = shape.lineBoxHeightPt(i) * scale.y
            var index = 0, cursor = start
            repeat {
                guard result.count < Int(A11yPositionedText.linkBase) - 2 else { return nil }
                let rtl = index < cells.count ? cells[index].rtl : (shape.lineIsRTL.indices.contains(i) && shape.lineIsRTL[i])
                let first = index
                var minX = Float.infinity, maxX = -Float.infinity
                while index < cells.count && cells[index].rtl == rtl {
                    let cell = cells[index]
                    guard cell.left.isFinite, cell.width.isFinite else { return nil }
                    minX = min(minX, cell.left)
                    maxX = max(maxX, cell.left + max(0, cell.width))
                    index += 1
                }
                if first == index { minX = 0; maxX = 0 }
                let runStart = cursor
                var lengths = [UInt8](), positions = [Float](), widths = [Float]()
                // A grapheme can exceed the UInt8 byte-count field. Split it
                // only at scalar boundaries and attach its width just once.
                func push(until stop: Int, x: Float, width: Float) {
                    var advanced: Float = 0
                    while cursor < stop {
                        let next = stop - cursor <= 255 ? stop : SelectionMath.floorCharBoundary(in: text, offset: cursor + 255)
                        lengths.append(UInt8(next - cursor))
                        positions.append((x + advanced) * scale.x)
                        widths.append((width - advanced) * scale.x)
                        cursor = next
                        advanced = width
                    }
                }
                var trailing: Float = 0
                for cell in cells[first..<index] {
                    let r = cell.range
                    guard r.lowerBound >= start, r.upperBound <= end else { return nil }
                    if r.upperBound <= cursor { continue }
                    push(until: r.lowerBound, x: trailing, width: 0)
                    let width = max(0, cell.width)
                    let left = max(0, rtl && window == nil ? maxX - cell.left - width : cell.left - minX)
                    push(until: r.upperBound, x: left, width: width)
                    trailing = left + width
                }
                if index == cells.count { push(until: end, x: trailing, width: 0) }
                let range = runStart..<cursor
                result.append(PositionedA11yRun(range: range,
                    rect: [origin.x + (line.originX + minX) * scale.x, y, (maxX - minX) * scale.x, height],
                    lengths: lengths, positions: positions, widths: widths,
                    wordStarts: window == nil ? words(in: text, range: range, lengths: lengths, lineStart: first == 0) : [],
                    continuesLine: first != 0, rtl: rtl))
            } while index < cells.count
        }
        return result
    }
}

extension Runtime {
    @inline(never)
    func accessibilityReaderRuns(_ node: FlatNode, id: String, rect: MotionRect, field: TextEdit?,
                                 layout: TextLayoutBox?, scale: Vec2, pixelScale: Float,
                                 scrollX: Float, readOnly: Bool, drawn: inout [PositionedA11yRun]?) -> [AccessibilityNode] {
        let el = node.el
        guard !el.isSecure, !el.inheritsSecureText, field?.isSecure != true, el.isSelectable || field != nil,
              el._cold?.positionedTextPayload == nil, scale.x > 0, scale.y > 0 else { return [] }
        func mark(_ runs: [PositionedA11yRun], field: TextEdit, content: String) -> [PositionedA11yRun] {
            let marks = accessibilitySpellingRanges(node, field: field, content: content, readOnly: readOnly)
            return AccessibilitySpelling.split(runs, content: content, misspelled: marks)
        }
        if let lines = el.textGeometryLines, let field {
            let text = field.a11yExposedText
            guard let runs = AccessibilityShapedRuns.custom(lines, text: text, rect: rect, scale: scale) else { return [] }
            return AccessibilityTextProjection(source: text, edits: [])
                .readerNodes(for: mark(runs, field: field, content: text), nodeID: id, field: field)
        }
        guard let box = layout else { return [] }
        let text = box.authText
        let projection: AccessibilityTextProjection
        var windowed = false
        if let field {
            let displayed = field.preedit == nil ? field.a11yExposedText : field.display().text
            guard TextUTF8Key.equalBytes(text, displayed) else { return [] }
            windowed = field.preedit != nil || field.textByteCount > A11yPositionedText.runMaxBytes ||
                box.shaped.elided != nil || box.shaped.wasTruncated || box.paragraphs?.waiting == true ||
                AccessibilityTextGeometry.needsLineWindow(text, box.shaped)
            projection = AccessibilityTextProjection(source: text, edits: [])
        } else {
            guard text.utf8.count <= A11yPositionedText.runMaxBytes, let raw = el.readerTextSource else { return [] }
            let source = AccessibilityTextProjection(raw, element: el)
            if TextUTF8Key.equalBytes(raw, text) {
                projection = source
            } else {
                guard let transform = el.staticTextProjection(raw),
                      TextUTF8Key.equalBytes(transform.displayed, text) else { return [] }
                let edits = source.edits.map { TextReplacement(transform.displayedRange(forSourceUTF8Range: $0.range), $0.text) }
                projection = AccessibilityTextProjection(source: text, edits: AccessibilityTextProjection.normalize(edits))
            }
        }
        let inset = Self.textInsets(node, box: box, pixelScale: pixelScale)
        let innerWidth = max(0, rect.width - (inset.left + inset.right) * scale.x)
        let offset = TextBoxGeometry.inlineOffset(align: box.style.align, wrap: box.style.wrap, shaped: box.shaped,
            innerWidth: innerWidth, textScale: scale.x, pixelScale: pixelScale)
        let scroll = field?.multiline == false ? scrollX : 0
        let origin = Vec2(rect.x + (inset.left - scroll) * scale.x + offset, rect.y + inset.top * scale.y)
        if windowed, let field {
            drawn = accessibilityDrawnLines(node, field: field, source: text, shape: box.shaped, origin: origin,
                                             scale: scale, pixelScale: pixelScale, rect: rect, readOnly: readOnly)
            return []
        }
        guard var runs = AccessibilityShapedRuns.shaped(
            box.shaped, text: text, origin: origin, scale: scale, pixelScale: pixelScale
        ) else { return [] }
        if let field { runs = mark(runs, field: field, content: text) }
        return projection.readerNodes(for: runs, nodeID: id, field: field)
    }
}

/// Retained static text keeps its segmented runs across scroll-only
/// frames. Always shift from the original bounds to avoid rounding drift.
final class AccessibilityRunCache {
    private weak var box: TextLayoutBox?
    private let revision: UInt64
    private let nodeID: String
    private let frame: MotionRect
    private let scale: Vec2
    private let pixelScale: Float
    private let nodes: [AccessibilityNode]

    init(box: TextLayoutBox, nodeID: String, frame: MotionRect, scale: Vec2, pixelScale: Float, nodes: [AccessibilityNode]) {
        self.nodeID = nodeID
        self.box = box
        self.revision = box.shapeRevision
        self.frame = frame
        self.scale = scale
        self.pixelScale = pixelScale
        self.nodes = nodes
    }

    /// The layout box belongs to the text system. Only the projected runs
    /// and their position arrays survive in this cache.
    var estimatedBytes: Int {
        var bytes = PaintKeep.bytes(nodes)
        for run in nodes {
            if let lengths = run.characterLengths { bytes += PaintKeep.bytes(lengths) }
            if let positions = run.characterPositions { bytes += PaintKeep.bytes(positions) }
            if let widths = run.characterWidths { bytes += PaintKeep.bytes(widths) }
            if let starts = run.wordStarts { bytes += PaintKeep.bytes(starts) }
            if let offsets = run.runMap?.rawOffsets { bytes += PaintKeep.bytes(offsets) }
            bytes += PaintKeep.bytes(run.actions)
            if let text = run.value, text.utf8.count >= MemoryLayout<String>.size { bytes += text.utf8.count }
        }
        return bytes
    }

    func translated(box: TextLayoutBox, nodeID: String, to rect: MotionRect, scale: Vec2, pixelScale: Float) -> [AccessibilityNode]? {
        guard self.box === box, revision == box.shapeRevision, self.scale == scale, self.pixelScale == pixelScale,
              TextUTF8Key.equalBytes(self.nodeID, nodeID),
              frame.width == rect.width, frame.height == rect.height else { return nil }
        if frame == rect { return nodes }
        let shift = Vec2(rect.x - frame.x, rect.y - frame.y)
        var result = nodes
        for i in result.indices { result[i].frame = nodes[i].frame.offsetBy(shift) }
        return result
    }
}
