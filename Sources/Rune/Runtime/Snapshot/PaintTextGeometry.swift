import Foundation
#if canImport(CoreText)
import CoreText
#endif

/// A visual line with cluster positions in logical layout points relative
/// to the label. Conversion to window points happens once, at emission.
internal struct SnapshotTextLine {
    struct Cell {
        var bytes: Range<Int>
        var x: Float
        var width: Float
        var rtl: Bool
    }
    var index: Int
    var bytes: Range<Int>
    var x: Float
    var top: Float
    var height: Float
    var baseline: Float
    var width: Float
    var cells: [Cell]
}

extension ShapedText {
    /// Use the same visual carets and per-line baselines as hit testing.
    /// A custom measurer may omit all clusters. Its line still has a run.
    internal func snapshotLines(in system: TextSystem, display: String, scale: Float, maxLines: Int)
        -> [SnapshotTextLine] {
        let bytes = display.utf8
        let n = bytes.count
        let inv = 1 / max(scale, 0.0001)
        var result = [SnapshotTextLine]()
        let count = maxLines > 0 ? min(maxLines, lineCount) : lineCount
        result.reserveCapacity(count)
        if let custom {
            let source = Array(bytes)
            func valid(_ range: Range<Int>) -> Bool {
                guard !range.isEmpty, range.lowerBound >= 0, range.upperBound <= n else { return false }
                return source[range.lowerBound] & 0xc0 != 0x80
                    && (range.upperBound == n || source[range.upperBound] & 0xc0 != 0x80)
            }
            for (i, line) in custom.measured.lines.prefix(count).enumerated() {
                guard valid(line.bytes), line.top.isFinite, line.baseline.isFinite, line.height.isFinite,
                      line.fullAdvance.isFinite else { continue }
                let cells = line.clusters.compactMap { entry -> SnapshotTextLine.Cell? in
                    guard valid(entry.bytes), entry.bytes.clamped(to: line.bytes) == entry.bytes,
                          entry.x.lowerBound.isFinite, entry.x.upperBound.isFinite else { return nil }
                    return .init(bytes: entry.bytes, x: entry.x.lowerBound,
                                 width: max(0, entry.x.upperBound - entry.x.lowerBound), rtl: false)
                }
                let origin = cells.first?.x ?? line.carets.first?.x ?? 0
                result.append(SnapshotTextLine(index: i, bytes: line.bytes, x: origin,
                    top: line.top, height: line.height, baseline: line.baseline,
                    width: max(0, line.fullAdvance), cells: cells))
            }
            return result
        }
        let lines = system.visualLines(in: self)
        let byteArray = Array(bytes)
        var cursor = 0
        for (i, line) in lines.prefix(count).enumerated() {
            let text: String
            #if canImport(CoreText) && canImport(CoreGraphics)
            if lineStrings.indices.contains(i) { text = lineStrings[i].text }
            else { text = portableLines[i].text }
            #else
            text = portableLines[i].text
            #endif
            let start = min(n, max(cursor, line.utf8Start))
            var end = min(n, start + text.utf8.count)
            while end > start && end < n && (byteArray[end] & 0xc0) == 0x80 { end -= 1 }
            cursor = end
            guard end > start, byteArray[start] & 0xc0 != 0x80 else { continue }
            let h = lineBoxHeightPt(i)
            let baseline = lineBaselinesPx.indices.contains(i) ? lineBaselinesPx[i] * inv : line.originY + 0.8 * h
            let rtl = lineIsRTL.indices.contains(i) ? lineIsRTL[i] : primaryIsRTL
            var cells = [SnapshotTextLine.Cell]()
            if let visual = portableBidiCells[i] {
                for entry in visual where entry.pillEdge == nil && !entry.range.isEmpty {
                    guard entry.range.lowerBound >= start, entry.range.upperBound <= end else { continue }
                    cells.append(.init(bytes: entry.range, x: line.originX + entry.left,
                                       width: entry.width, rtl: entry.rtl))
                }
            } else {
                let positions = portableLines.indices.contains(i) ? portableLines[i].charOffsets : []
                var offset = 0
                for ch in text {
                    let tail = offset + ch.utf8.count
                    guard start + tail <= end else { break }
                    let x0: Float
                    let x1: Float
                    if positions.indices.contains(tail) {
                        x0 = line.originX + positions[offset]
                        x1 = line.originX + positions[tail]
                    } else {
                        x0 = system.caretRect(in: self, utf8Offset: start + offset, upstream: false, pixelScale: scale).x
                        x1 = system.caretRect(in: self, utf8Offset: start + tail, upstream: true, pixelScale: scale).x
                    }
                    cells.append(.init(bytes: (start + offset)..<(start + tail), x: min(x0, x1),
                                       width: abs(x1 - x0), rtl: x0 == x1 ? rtl : x0 > x1))
                    offset = tail
                }
                if cells.contains(where: { $0.rtl }) {
                    cells.sort { ($0.x, $0.bytes.lowerBound) < ($1.x, $1.bytes.lowerBound) }
                }
            }
            let right = cells.last.map { $0.x + $0.width } ?? line.originX
            result.append(SnapshotTextLine(index: i, bytes: start..<end, x: line.originX, top: line.originY,
                height: h, baseline: baseline, width: max(0, right - line.originX), cells: cells))
        }
        return result
    }
}

internal struct SnapshotText {
    var item: SnapshotNode
    var display: String
    var origin: Vec2
    var style: TextStyle
    var labelWidth: Float
    var redacted = false
    var placeholder = false
    var marker = false
    var inheritedLink: String?
    var links: [TextLink] = []
    var spans: [TextSpan] = []
    var highlights: [TextHighlight] = []
    var decorations: [TextDecoration] = []
    var selection: [Range<Int>] = []
    var selectedInk: Color?
    var selectedFill: Color?
    var spelling: [Range<Int>] = []
    var lineFills: [LineFill] = []
    var lineFillOrigin: Vec2?
    var lineFillCaseMap: TextCaseMapping?
    var pills: [PillChip] = []
    var reveal: WordRevealFade?
    var revealTime: Double = 0

    /// Preserve every editing cell for hit testing, but assign all slices of
    /// a native ligature the leading logical byte's paint, even in RTL text.
    func clusterOwners(for lines: [SnapshotTextLine], shaped: ShapedText, engine: TextSystem,
                       scale: Float) -> [Int: Int] {
        guard !redacted, shaped.custom == nil,
              !spans.isEmpty || !highlights.isEmpty || !links.isEmpty || !decorations.isEmpty ||
              !selection.isEmpty || !style.spanStyles.isEmpty || reveal != nil else { return [:] }
        var owners: [Int: Int] = [:]
        #if canImport(CRuneDesktopText) && !canImport(CoreText)
        guard let paragraph = shaped.desktopParagraph ?? engine.snapshotParagraph(
            text: display, spans: spans, pills: pills, style: style,
            maxWidth: style.layoutWrapWidth(labelWidth, scale: scale), scale: scale
        ) else { return [:] }
        let starts = paragraph.linesByStart.keys.sorted()
        for line in lines {
            let i = line.index
            // Wrapped measurement can defer creating a fragment. Use its
            // paragraph in that case, never a fragment from a different width.
            let sameBreak = paragraph.ranges.indices.contains(i) && paragraph.ranges[i] == line.bytes
            let fragment = sameBreak && paragraph.fragments.indices.contains(i) ? paragraph.fragments[i] : nil
            let start = partitionPoint(starts) { $0 <= line.bytes.lowerBound }
            guard let native = fragment ?? (start > 0 ? paragraph.linesByStart[starts[start - 1]] : nil) else { continue }
            for cell in line.cells {
                let byte = cell.bytes.lowerBound
                guard let nativeCell = native.cells[byte] else { continue }
                let owner = native.clusterByte(for: nativeCell)
                if owner < byte && line.bytes.contains(owner) { owners[byte] = owner }
            }
        }
        #elseif canImport(CoreText) && canImport(CoreGraphics)
        for line in lines {
            let i = line.index
            guard shaped.lineStrings.indices.contains(i), let native = shaped.lineStrings[i].ctLine,
                  shaped.markerMap.lines.indices.contains(i) else { continue }
            var starts = Set<Int>()
            for run in CTLineGetGlyphRuns(native) as? [CTRun] ?? [] {
                let count = CTRunGetGlyphCount(run)
                guard count > 0 else { continue }
                let range = CTRunGetStringRange(run)
                starts.insert(shaped.markerMap.authU16(forShapedU16: range.location))
                var indices = [CFIndex](repeating: 0, count: count)
                CTRunGetStringIndices(run, CFRange(), &indices)
                for index in indices { starts.insert(shaped.markerMap.authU16(forShapedU16: index)) }
            }
            guard !starts.isEmpty else { continue }
            var index = shaped.markerMap.lines[i].authU16Start
            var byte = line.bytes.lowerBound
            var owner = byte
            for ch in shaped.lineStrings[i].text {
                if starts.contains(index) || ch.isWhitespace { owner = byte }
                else if owner < byte { owners[byte] = owner }
                index += ch.utf16.count
                byte += ch.utf8.count
            }
        }
        #endif
        return owners
    }

    func rect(_ box: SIMD4<Float>) -> SIMD4<Float> {
        SIMD4(origin.x + box.x * item.scale.x, origin.y + box.y * item.scale.y,
              box.z * item.scale.x, box.w * item.scale.y)
    }

    func point(_ x: Float, _ y: Float) -> Vec2 {
        Vec2(origin.x + x * item.scale.x, origin.y + y * item.scale.y)
    }
}
