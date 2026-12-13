import Foundation
#if canImport(CoreText) && canImport(CoreGraphics)
import CoreText
import CoreGraphics
#endif

/// A selection can cover more than its line box when the font has negative
/// leading or a replaced inline object is taller than the surrounding text.
/// Only interior seams of the selected rows may be shortened.
struct SelectionLineClamp {
    private var previous = 0..<0
    private var previousLine = -1

    mutating func append<Element>(
        _ boxes: inout [Element], from start: Int, to end: Int? = nil, line: Int, shaped: ShapedText,
        read: (Element) -> SIMD4<Float>, write: (inout Element, SIMD4<Float>) -> Void
    ) {
        let current = start..<(end ?? boxes.count)
        guard !current.isEmpty else { return }
        defer { previous = current; previousLine = line }
        guard !previous.isEmpty, previousLine < line else { return }
        if let columns = shaped.columns,
           columns.columnForLine(previousLine)?.lines != columns.columnForLine(line)?.lines { return }
        var top = Float.infinity, bottom = -Float.infinity
        for i in previous {
            let r = read(boxes[i])
            top = min(top, r.y)
            bottom = max(bottom, r.y + r.w)
        }
        var nextTop = Float.infinity, nextBottom = -Float.infinity
        for i in current {
            let r = read(boxes[i])
            nextTop = min(nextTop, r.y)
            nextBottom = max(nextBottom, r.y + r.w)
        }
        guard bottom > nextTop else { return }
        let edge = shaped.lineTopPt(line)
        let split = edge.isFinite && edge > top && edge < nextBottom ? edge : (bottom + nextTop) * 0.5
        for i in previous {
            var r = read(boxes[i])
            if r.y + r.w > split {
                r.w = max(0, split - r.y)
                write(&boxes[i], r)
            }
        }
        for i in current {
            var r = read(boxes[i])
            if r.y < split {
                let end = r.y + r.w
                r.y = min(split, end)
                r.w = end - r.y
                write(&boxes[i], r)
            }
        }
    }

    mutating func append(
        _ rects: inout [SIMD4<Float>], from start: Int, to end: Int? = nil, line: Int, shaped: ShapedText
    ) {
        append(&rects, from: start, to: end, line: line, shaped: shaped, read: { $0 }, write: { $0 = $1 })
    }
}

/// Immutable data shared by range queries on the same shaped text. The line
/// search is logarithmic. Inline replacements are indexed once per batch.
struct TextRangeGeometry {
    typealias Box = (rect: SIMD4<Float>, line: Int)
    typealias Replacement = (range: Range<Int>, rect: SIMD4<Float>)
    let shaped: ShapedText
    let system: TextSystem
    let scale: Float
    private(set) var replacements: [Int: [Replacement]] = [:]

    init(_ shaped: ShapedText, system: TextSystem, scale: Float) {
        self.shaped = shaped
        self.system = system
        self.scale = scale.isFinite && scale > 0 ? max(0.0625, scale) : 1
        for icon in shaped.inlineIcons where icon.pill.inlineImage != nil && icon.rect.z > 0 {
            let bytes = icon.pill.range
            let row = shaped.lineIndex(forUTF8Offset: bytes.lowerBound)
            replacements[row, default: []].append((bytes, icon.rect))
        }
        for row in replacements.keys where replacements[row]!.count > 1 {
            replacements[row]!.sort { $0.range.lowerBound < $1.range.lowerBound }
        }
    }

    func lineOrigin(_ line: Int) -> Vec2 {
        #if canImport(CoreText) && canImport(CoreGraphics)
        if shaped.lineStrings.indices.contains(line) {
            let rec = shaped.lineStrings[line]
            return Vec2(rec.originX, rec.originY)
        }
        #endif
        let rec = shaped.portableLines[line]
        return Vec2(rec.originX, rec.originY)
    }

    /// The trailing newline has its own width. Keep it on the line it ends,
    /// including when that line is empty or in a right-to-left paragraph.
    private func newlineBox(_ line: Int, _ bytes: Range<Int>) -> SIMD4<Float>? {
        guard line + 1 < shaped.cursorLineCount,
              bytes.upperBound > shaped.endBeforeNewline(on: line) else { return nil }
        let next = shaped.lineUTF8Range(at: line + 1).lowerBound
        guard next > shaped.endBeforeNewline(on: line), bytes.contains(next - 1) else { return nil }
        let origin = lineOrigin(line)
        let w = shaped.paragraphNewlinePt > 0 ? shaped.paragraphNewlinePt : 4
        let rtl = shaped.forcedDirection.map { $0 == .rtl } ?? shaped.lineIsRTL(at: line)
        let x: Float
        if rtl {
            x = origin.x - w
        } else if shaped.lineAdvancesPx.indices.contains(line) {
            x = origin.x + shaped.lineAdvancesPx[line].widthPx / scale
        } else {
            x = system.caretRect(in: shaped, utf8Offset: shaped.endBeforeNewline(on: line),
                                 affinity: .upstream, pixelScale: scale).x
        }
        return SIMD4(x, origin.y, w, shaped.lineBoxHeightPt(line))
    }

    private func appendCells(_ cells: [PortableCaretCell], row: Int, bytes: Range<Int>, pillBoxes: Bool,
                             toPoints: Float, into intervals: inout [SIMD4<Float>]) {
        let origin = lineOrigin(row)
        let replaced = replacements[row]
        let height = shaped.lineBoxHeightPt(row)
        for cell in cells where cell.width > 0 {
            if cell.pillEdge != nil {
                guard pillBoxes && cell.isSelected(by: bytes) else { continue }
            } else {
                guard bytes.contains(cell.range.lowerBound) else { continue }
            }
            if let replaced {
                let index = partitionPoint(replaced) { $0.range.upperBound <= cell.range.lowerBound }
                if index < replaced.count && replaced[index].range.contains(cell.range.lowerBound) { continue }
            }
            intervals.append(SIMD4(origin.x + cell.left * toPoints, origin.y, cell.width * toPoints, height))
        }
    }

    private func appendText(row: Int, bytes: Range<Int>, pillBoxes: Bool, into intervals: inout [SIMD4<Float>]) {
        guard !bytes.isEmpty else { return }
        #if canImport(CoreText) && canImport(CoreGraphics)
        if shaped.lineStrings.indices.contains(row), let ct = shaped.lineStrings[row].ctLine,
           ct.hasMixedRunDirections || !shaped.markerMap.entries.isEmpty {
            appendCells(shaped.coreTextVisualCells(on: row, in: ct), row: row, bytes: bytes, pillBoxes: pillBoxes,
                        toPoints: 1 / scale, into: &intervals)
            return
        }
        #endif
        if let cells = shaped.portableBidiCells[row] {
            appendCells(cells, row: row, bytes: bytes, pillBoxes: pillBoxes, toPoints: 1, into: &intervals)
        } else if shaped.portableLines.indices.contains(row) {
            let rec = shaped.portableLines[row]
            let lo = bytes.lowerBound - rec.utf8Start
            let hi = bytes.upperBound - rec.utf8Start
            guard rec.charOffsets.indices.contains(lo), rec.charOffsets.indices.contains(hi) else { return }
            let x0 = rec.charOffsets[lo], x1 = rec.charOffsets[hi]
            if x0 != x1 {
                intervals.append(SIMD4(rec.originX + min(x0, x1), rec.originY, abs(x1 - x0), shaped.lineBoxHeightPt(row)))
            }
        } else {
            intervals.append(contentsOf: system.selectionRects(in: shaped, lines: row..<(row + 1),
                                                               utf8Range: bytes, pixelScale: scale))
        }
    }

    /// Logical bytes that contributed to one visual interval. Infer the
    /// direction from the two outer clusters, since an RTL run may contain
    /// an embedded LTR number or sit in a paragraph of the opposite direction.
    func spanFragment(_ bytes: Range<Int>, row: Int, minX: Float, maxX: Float) -> (Range<Int>, Bool) {
        let fallback = shaped.lineIsRTL.indices.contains(row)
            ? shaped.lineIsRTL[row] : shaped.forcedDirection == .rtl || shaped.primaryIsRTL
        let cells: [PortableCaretCell]
        let unit: Float
        #if canImport(CoreText) && canImport(CoreGraphics)
        if shaped.lineStrings.indices.contains(row), let line = shaped.lineStrings[row].ctLine {
            cells = shaped.coreTextVisualCells(on: row, in: line)
            unit = 1
        } else {
            cells = shaped.portableBidiCells[row] ?? []
            unit = scale
        }
        #else
        cells = shaped.portableBidiCells[row] ?? []
        unit = scale
        #endif
        guard !cells.isEmpty else { return (bytes, fallback) }
        let origin = lineOrigin(row).x * scale
        var start = Int.max, end = 0
        var left: (x: Float, byte: Int, rtl: Bool)?
        var right: (x: Float, byte: Int)?
        for cell in cells where cell.pillEdge == nil && cell.range.overlaps(bytes) {
            let x0 = origin + cell.left * unit, x1 = x0 + cell.width * unit
            let hit = cell.width > 0 ? (x1 > minX + 0.001 && x0 < maxX - 0.001)
                                     : (x0 >= minX - 0.25 && x0 <= maxX + 0.25)
            guard hit else { continue }
            let byte = max(bytes.lowerBound, cell.range.lowerBound)
            start = min(start, byte)
            end = max(end, min(bytes.upperBound, cell.range.upperBound))
            if cell.width > 0 {
                if x0 < (left?.x ?? .infinity) { left = (x0, byte, cell.rtl) }
                if x1 >= (right?.x ?? -.infinity) { right = (x1, byte) }
            }
        }
        let range = start < end ? start..<end : bytes
        if let left, let right {
            return (range, left.byte == right.byte ? left.rtl : left.byte > right.byte)
        }
        return (range, fallback)
    }

    func boxes(_ bytes: Range<Int>, pillBoxes: Bool) -> [Box] {
        guard !bytes.isEmpty, shaped.cursorLineCount > 0 else { return [] }
        if let custom = shaped.custom {
            return custom.rangeBoxesWithLines(bytes).map { ($0.rect / custom.scale, $0.line) }
        }
        let first = shaped.lineIndex(forUTF8Offset: bytes.lowerBound)
        var out: [Box] = []
        var intervals: [SIMD4<Float>] = []
        var seams = SelectionLineClamp()
        for row in first..<shaped.cursorLineCount {
            let start = shaped.lineUTF8Range(at: row).lowerBound
            if start >= bytes.upperBound { break }
            intervals.removeAll(keepingCapacity: true)
            let content = start..<max(start, shaped.endBeforeNewline(on: row))
            let text = bytes.clamped(to: content)
            appendText(row: row, bytes: text, pillBoxes: pillBoxes, into: &intervals)
            if let replaced = replacements[row] {
                for item in replaced where item.range.overlaps(bytes) {
                    var rect = item.rect
                    if pillBoxes {
                        let top = lineOrigin(row).y
                        let bottom = max(top + shaped.lineBoxHeightPt(row), rect.y + rect.w)
                        rect.y = min(top, rect.y)
                        rect.w = bottom - rect.y
                    }
                    intervals.append(rect)
                }
            }
            if let end = newlineBox(row, bytes) { intervals.append(end) }
            guard !intervals.isEmpty else { continue }
            shaped.columns?.constrainSelection(&intervals, from: 0, line: row)
            if intervals.count > 1 { intervals.sort { $0.x < $1.x } }
            let tolerance = 0.5 / scale
            let rowStart = out.count
            for r in intervals where r.z > 0 {
                if let last = out.last, last.line == row, r.x <= last.rect.x + last.rect.z + tolerance {
                    let x = last.rect.x, y = min(last.rect.y, r.y)
                    out[out.count - 1].rect = SIMD4(x, y, max(last.rect.z, r.x + r.z - x),
                                                     max(last.rect.y + last.rect.w, r.y + r.w) - y)
                } else {
                    out.append((r, row))
                }
            }
            seams.append(&out, from: rowStart, line: row, shaped: shaped,
                         read: { $0.rect }, write: { $0.rect = $1 })
        }
        return out
    }
}

extension TextSystem {
    /// Range rectangles and visual line indices, in local points. Highlight
    /// ranges skip optional chip padding. Selection ranges include it.
    public func rangeBoxes(in shaped: ShapedText, utf8Range: Range<Int>, pixelScale: Float,
                           pillBoxes: Bool = false) -> [(rect: SIMD4<Float>, line: Int)] {
        TextRangeGeometry(shaped, system: self, scale: pixelScale).boxes(utf8Range, pillBoxes: pillBoxes)
    }
}
