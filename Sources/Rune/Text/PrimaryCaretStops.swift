import Foundation

/// One insertion point per UTF-8 boundary, in visual order. Primary-caret
/// movement uses the enclosing run at a bidi transition. The two independent
/// insertion affinities remain available to native editing and hit testing.
private struct PrimaryCaretStops {
    var line: CaretVisualStepper.VisualLine
    let row: Int
    let position: Int
    let stops: [(byte: Int, x: Float)]

    init?(_ shaped: ShapedText, at byte: Int, side: TextAffinity) {
        guard shaped.custom == nil, shaped.cursorLineCount > 0,
              var line = CaretVisualStepper.visualLine(in: shaped, at: byte, side: side)
        else { return nil }
        let row = shaped.lineIndex(forUTF8Offset: byte, affinity: side)
        if let last = line.text.last, last.isNewline {
            let breakStart = line.utf8Start + line.text.utf8.count - last.utf8.count
            line.cells.removeAll { $0.range.lowerBound >= breakStart }
        }
        let stops = line.cells.primaryStops(baseRTL: line.flow == .rtl)
        guard !stops.isEmpty else { return nil }
        let snapped = line.cells.first { $0.range.contains(byte) }?.range.lowerBound ?? byte
        let pos = stops.firstIndex { $0.byte == snapped } ?? stops.indices.min {
            abs(stops[$0].x - line.caretX) < abs(stops[$1].x - line.caretX)
        }
        guard let pos else { return nil }
        self.line = line
        self.row = row
        self.position = pos
        self.stops = stops
    }

    /// Word boundaries are marked on the logical leading edge of a cluster.
    /// Looking at both visual neighbors matters when one of them is RTL.
    func destination(_ shaped: ShapedText, right: Bool, word: Bool) -> TextCursorMove? {
        let delta = right ? 1 : -1
        var i = position + delta
        guard stops.indices.contains(i) else { return nil }
        let cells = line.cells
        if word && cells.count + 1 == stops.count && i > 0 && i < cells.count {
            let breaks = line.wordBreaks
            while i > 0 && i < cells.count {
                let left = cells[i - 1], next = cells[i]
                let leftBoundary = breaks.contains(left.range.lowerBound - line.utf8Start)
                let nextBoundary = breaks.contains(next.range.lowerBound - line.utf8Start)
                let hit: Bool
                if right {
                    hit = !left.space && (left.rtl ? leftBoundary : nextBoundary)
                } else if left.rtl {
                    hit = leftBoundary && (left.space || (nextBoundary && !next.space))
                } else {
                    hit = nextBoundary && !next.space
                }
                if hit { break }
                i += delta
            }
        }
        let byte = stops[i].byte
        return TextCursorMove(utf8Offset: byte, affinity: shaped.isSoftEnd(byte, on: row) ? .upstream : .downstream)
    }

    func spaceAhead(right: Bool) -> Bool {
        let index: Int
        if stops.count == line.cells.count + 1 {
            index = right ? position : position - 1
        } else {
            guard let neighbor = line.neighbor(right: right) else { return false }
            index = neighbor
        }
        guard line.cells.indices.contains(index) else { return false }
        return line.cells[index].space && line.cells[index].rtl != right
    }
}

extension CaretVisualStepper {
    static func primaryIn(_ shaped: ShapedText, at byte: Int, side: TextAffinity,
                          arrow: CaretArrow, hidden: Bool) -> (CaretLanding, TextFlow)? {
        guard CaretMotion.of(shaped, hidden: hidden) == .visual,
              let line = PrimaryCaretStops(shaped, at: byte, side: side) else { return nil }
        let right = arrow == .right || arrow == .wordRight
        let word = arrow == .wordLeft || arrow == .wordRight
        guard let moved = line.destination(shaped, right: right, word: word) else {
            return (.edge, line.line.flow)
        }
        return (.at(moved.utf8Offset, moved.affinity), line.line.flow)
    }

    static func primarySpaceAhead(_ shaped: ShapedText, at byte: Int, side: TextAffinity, right: Bool) -> Bool {
        PrimaryCaretStops(shaped, at: byte, side: side)?.spaceAhead(right: right) ?? false
    }
}

extension TextSystem {
    /// Move by one cluster or one word in the visual direction. Returns nil
    /// at the edge of the current line. Affinity disambiguates soft wraps.
    public func visualStep(in shaped: ShapedText, at byte: Int, side: TextAffinity = .downstream,
                           right: Bool, word: Bool = false) -> TextCursorMove? {
        PrimaryCaretStops(shaped, at: byte, side: side)?.destination(shaped, right: right, word: word)
    }

    /// Whether a space or a nonbreaking space runs in the direction of motion.
    public func spaceAhead(in shaped: ShapedText, at byte: Int, side: TextAffinity = .downstream,
                           right: Bool) -> Bool {
        CaretVisualStepper.primarySpaceAhead(shaped, at: byte, side: side, right: right)
    }

    /// Position used by primary-caret movement. The rect is in local points.
    public func primaryCaretRect(in shaped: ShapedText, at byte: Int, side: TextAffinity = .downstream,
                                 pixelScale: Float) -> SIMD4<Float> {
        var rect = caretRect(in: shaped, utf8Offset: byte, affinity: side, pixelScale: pixelScale)
        guard let line = PrimaryCaretStops(shaped, at: byte, side: side) else { return rect }
        let x = line.stops[line.position].x
        #if canImport(CoreText) && canImport(CoreGraphics)
        if shaped.lineStrings.indices.contains(line.row) {
            let scale = pixelScale > 0 ? max(pixelScale, 0.0625) : 1
            rect.x = shaped.lineStrings[line.row].originX + x / scale
            return rect
        }
        #endif
        rect.x = shaped.portableLines[line.row].originX + x
        return rect
    }
}
