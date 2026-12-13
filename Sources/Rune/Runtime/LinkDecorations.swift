// Text link effects are resolved against this frame's shaped decorations.
// This keeps the cached shape independent of pointer and keyboard state.
struct LinkDecorations {
    typealias Ring = (range: Range<Int>, color: Color, width: Float)
    private typealias Rect = SIMD4<Float>

    struct Effect {
        var range: Range<Int>
        var boxes: [SIMD4<Float>]
        var paint: LinkPaint
        var underline: Color?
    }

    var effects: [Effect] = []
    private(set) var rings: [Int: TextRing] = [:]
    private(set) var usesBackgrounds = false

    #if DEBUG
    private(set) var backgroundVisits = 0
    private(set) var underlineVisits = 0
    private(set) var lineEndReads = 0
    #endif

    /// Resolve the decoration order once for the reference, native and
    /// snapshot painters. All boxes here are local, in logical points.
    mutating func apply(
        to shaped: inout ShapedText,
        spans: [TextSpan]?,
        spanRings: [Ring],
        engine: TextSystem,
        pixelScale: Float
    ) {
        guard !effects.isEmpty || (!spanRings.isEmpty && !shaped.backgrounds.isEmpty) else { return }
        let scale = max(pixelScale, 0.0625)
        let hasBackground = effects.contains { $0.paint.background != nil || $0.paint.ring != nil }
        if !spanRings.isEmpty || hasBackground {
            let sources = backgroundSources(spans ?? [], elided: shaped.elided)
            if !spanRings.isEmpty, !sources.isEmpty, !shaped.backgrounds.isEmpty {
                restingRings(spanRings, sources: sources, shaped: &shaped, engine: engine, scale: scale)
            }
            if hasBackground { activeBackgrounds(sources: sources, shaped: &shaped, scale: scale) }
            usesBackgrounds = !rings.isEmpty || hasBackground
        }
        if effects.contains(where: { $0.underline != nil }) {
            activeUnderlines(shaped: &shaped, scale: scale)
        }
    }

    private struct Source {
        var bytes: Range<Int>
        var color: Color
        var pad: Float
    }

    private func backgroundSources(_ spans: [TextSpan], elided: TextElision?) -> [Source] {
        var runs: [Source] = []
        var start = 0
        for span in spans {
            let end = start + span.text.utf8.count
            defer { start = end }
            guard let color = span.background, start < end else { continue }
            let bytes = elided?.mark(start, end, isLink: false) ?? start..<end
            if !bytes.isEmpty {
                runs.append(Source(bytes: bytes, color: color, pad: span.pad.isFinite ? max(0, span.pad) : 0))
            }
        }
        return runs
    }

    /// A ring covers each overlapping span. The last authored ring wins.
    /// Once assigned, remove that span from the unclaimed list so nested
    /// rings do not require rescanning all earlier ranges.
    private func ringAssignments(_ spanRings: [Ring], sources: [Source], elided: TextElision?) -> [TextRing?] {
        var result = [TextRing?](repeating: nil, count: sources.count)
        var next = Array(0...sources.count)
        func firstUnclaimed(_ start: Int) -> Int {
            var index = start
            while next[index] != index {
                next[index] = next[next[index]]
                index = next[index]
            }
            return index
        }
        for (range, color, width) in spanRings.reversed() where width > 0 && width.isFinite && !range.isEmpty {
            let bytes = elided?.mark(range.lowerBound, range.upperBound, isLink: false) ?? range
            guard !bytes.isEmpty else { continue }
            var index = firstUnclaimed(partitionPoint(sources) { $0.bytes.upperBound <= bytes.lowerBound })
            while index < sources.count && sources[index].bytes.lowerBound < bytes.upperBound {
                result[index] = TextRing(color: color, width: width)
                next[index] = firstUnclaimed(index + 1)
                index = next[index]
            }
        }
        return result
    }

    /// With no decoration changes the shaper can merge adjacent runs of the
    /// same color across bold, italic and code. Keep that exact geometry, and
    /// split it only where the resting ring actually changes.
    private mutating func restingRings(
        _ spanRings: [Ring], sources: [Source], shaped: inout ShapedText, engine: TextSystem, scale: Float
    ) {
        let styles = ringAssignments(spanRings, sources: sources, elided: shaped.elided)
        guard styles.contains(where: { $0 != nil }) else { return }
        var index = RectIndex()
        for (i, background) in shaped.backgrounds.enumerated() { index.insert(background.0, at: i) }
        let epsilon = 1.5 / scale
        struct Piece {
            var start, end: Float
            var ring: TextRing
        }
        var pieces: [Int: [Piece]] = [:]
        var source = 0
        while source < sources.count {
            guard let ring = styles[source] else { source += 1; continue }
            let run = sources[source]
            var end = run.bytes.upperBound
            source += 1
            while source < sources.count, sources[source].bytes.lowerBound == end,
                  styles[source] == ring, sources[source].color == run.color, sources[source].pad == run.pad {
                end = sources[source].bytes.upperBound
                source += 1
            }
            let bytes = run.bytes.lowerBound..<end
            let boxes = engine.selectionRects(in: shaped, utf8Range: bytes, pixelScale: scale)
            for box in joined(boxes, scale: scale) {
                let left = box.x - run.pad, right = box.x + box.z + run.pad
                for i in index.candidates(box) {
                    #if DEBUG
                    backgroundVisits += 1
                    #endif
                    let (b, color) = shaped.backgrounds[i]
                    let mid = b.y + b.w * 0.5
                    guard color == run.color, mid >= box.y - epsilon, mid <= box.y + box.w + epsilon,
                          b.x < box.x + box.z, b.x + b.z > box.x else { continue }
                    let start = left < b.x + epsilon ? b.x : left
                    let finish = right > b.x + b.z - epsilon ? b.x + b.z : right
                    if start < finish {
                        pieces[i, default: []].append(Piece(start: start, end: finish, ring: ring))
                    }
                }
            }
        }
        guard !pieces.isEmpty else { return }
        var output: [(Rect, Color)] = []
        output.reserveCapacity(shaped.backgrounds.count)
        for (i, pair) in shaped.backgrounds.enumerated() {
            guard let spans = pieces[i] else { output.append(pair); continue }
            let (rect, color) = pair
            var left = rect.x
            func emit(_ right: Float, _ ring: TextRing?) {
                guard right > left else { return }
                if let ring, let last = output.last, last.1 == color,
                   rings[output.count - 1] == ring, abs(last.0.x + last.0.z - left) < epsilon,
                   abs(last.0.y - rect.y) < epsilon, abs(last.0.w - rect.w) < epsilon {
                    output[output.count - 1].0.z = right - last.0.x
                } else {
                    if let ring { rings[output.count] = ring }
                    output.append((Rect(left, rect.y, right - left, rect.w), color))
                }
                left = right
            }
            for piece in spans.sorted(by: { $0.start < $1.start }) {
                emit(piece.start, nil)
                emit(piece.end, piece.ring)
            }
            emit(rect.x + rect.z, nil)
        }
        shaped.backgrounds = output
    }

    /// Recolor the resting chip in place when one covers the whole link.
    /// A link containing only a smaller inline-code chip needs its own
    /// backdrop. A ring can divide a single background into several pieces.
    private mutating func activeBackgrounds(sources: [Source], shaped: inout ShapedText, scale: Float) {
        var index = RectIndex()
        for (i, pair) in shaped.backgrounds.enumerated() { index.insert(pair.0, at: i) }
        let epsilon = 1.5 / scale
        for effect in effects where effect.paint.background != nil || effect.paint.ring != nil {
            let p = effect.paint
            let i = partitionPoint(sources) { $0.bytes.upperBound <= effect.range.lowerBound }
            let pad = i < sources.count && sources[i].bytes.lowerBound < effect.range.upperBound
                ? sources[i].pad : 2
            for box in joined(effect.boxes, scale: scale) {
                let rect = box + Rect(-pad, 0, 2 * pad, 0)
                let right = rect.x + rect.z
                var contained: [Int] = []
                var touchesLeft = false, touchesRight = false, hasRing = false
                for j in index.candidates(rect) {
                    #if DEBUG
                    backgroundVisits += 1
                    #endif
                    let b = shaped.backgrounds[j].0
                    guard b.x >= rect.x - epsilon, b.x + b.z <= right + epsilon,
                          b.y < rect.y + rect.w, rect.y < b.y + b.w else { continue }
                    contained.append(j)
                    touchesLeft = touchesLeft || abs(b.x - rect.x) < epsilon
                    touchesRight = touchesRight || abs((b.x + b.z) - right) < epsilon
                    hasRing = hasRing || rings[j] != nil
                }
                let split = hasRing && touchesLeft && touchesRight
                var matched = false
                for j in contained {
                    let b = shaped.backgrounds[j].0
                    if split || (abs(b.x - rect.x) < epsilon && abs(b.z - rect.z) < epsilon) {
                        if let fill = p.background { shaped.backgrounds[j].1 = fill }
                        if let ring = p.ring { rings[j] = ring }
                        matched = true
                    }
                }
                if !matched {
                    let j = shaped.backgrounds.count
                    index.insert(rect, at: j)
                    if let ring = p.ring { rings[j] = ring }
                    shaped.backgrounds.append((rect, p.background ?? .transparent))
                }
            }
        }
    }

    /// Underline edges use the original line ending for pixel rounding.
    /// Cache that ending per visual line, including through many inline
    /// chips or repeated keyboard and pointer effects on the same link.
    private mutating func activeUnderlines(shaped: inout ShapedText, scale: Float) {
        var index = RectIndex()
        for (i, rect) in shaped.underlines.enumerated() { index.insert(rect, at: i) }
        if shaped.underlineColors.count != shaped.underlines.count {
            shaped.underlineColors = Array(repeating: nil, count: shaped.underlines.count)
        }
        if shaped.underlineLineEndsPt.count != shaped.underlines.count {
            shaped.underlineLineEndsPt = shaped.underlines.map { $0.x + $0.z }
        }
        var ends: [Int: Float] = [:]
        let tolerance = 1.5 / scale
        for effect in effects {
            guard let color = effect.underline else { continue }
            for box in effect.boxes where box.z > 0 && box.w > 0 {
                let line = shaped.lineIndex(atLocalY: box.y + box.w / 2, lineCount: shaped.lineCount,
                                           localX: box.x + box.z / 2)
                let end: Float
                if let hit = ends[line] {
                    end = hit
                } else {
                    #if DEBUG
                    lineEndReads += 1
                    #endif
                    let width = shaped.lineInkAdvancePx(at: line, scale: scale) / scale
                    end = shaped.lineOriginXPt(at: line) + (width > 0 ? width : shaped.size.x)
                    ends[line] = end
                }
                let baseline = shaped.lineBaselinesPx.indices.contains(line)
                    ? shaped.lineBaselinesPx[line] / scale : box.y + box.w * 0.8
                let delta = RunBaseline.offset(shaped.runBaselines, at: effect.range.lowerBound) / scale
                let rect = Rect(box.x, baseline + delta + 2, box.z, max(1, scale) / scale)
                var found = false
                for j in index.candidates(rect, outset: tolerance) {
                    #if DEBUG
                    underlineVisits += 1
                    #endif
                    let u = shaped.underlines[j]
                    if abs(u.x - rect.x) < tolerance, abs(u.z - rect.z) < tolerance, abs(u.y - rect.y) < tolerance {
                        shaped.underlineColors[j] = color
                        shaped.underlineLineEndsPt[j] = end
                        found = true
                        break
                    }
                }
                if !found {
                    index.insert(rect, at: shaped.underlines.count)
                    shaped.underlines.append(rect)
                    shaped.underlineColors.append(color)
                    shaped.underlineLineEndsPt.append(end)
                }
            }
        }
    }

    /// Selection can split at inline isolates and font boundaries. Join
    /// touching rectangles on one line, preserving visible gaps and wraps.
    private func joined(_ boxes: [Rect], scale: Float) -> [Rect] {
        guard boxes.count > 1 else { return boxes }
        let epsilon = 1.5 / scale
        var result: [Rect] = []
        for box in boxes where box.z > 0 && box.w > 0 {
            if let last = result.last,
               min(box.y + box.w, last.y + last.w) - max(box.y, last.y) > min(box.w, last.w) / 2,
               box.x <= last.x + last.z + epsilon, last.x <= box.x + box.z + epsilon {
                let x = min(last.x, box.x), y = min(last.y, box.y)
                result[result.count - 1] = Rect(x, y, max(last.x + last.z, box.x + box.z) - x,
                                               max(last.y + last.w, box.y + box.w) - y)
            } else {
                result.append(box)
            }
        }
        return result
    }

    /// Index local decoration boxes both horizontally and vertically. Very
    /// large rects use one overflow entry instead of expanding the grid.
    private struct RectIndex {
        private var cells: [SIMD2<Int>: [Int]] = [:]
        private var overflow: [Int] = []
        private var count = 0

        private func bounds(_ rect: Rect, _ pad: Float) -> SIMD4<Int>? {
            func cell(_ value: Float) -> Int {
                Int(max(-1_000_000_000, min(1_000_000_000, (value / 24).rounded(.down))))
            }
            let x0 = cell(rect.x - pad), y0 = cell(rect.y - pad)
            let x1 = cell(rect.x + rect.z + pad), y1 = cell(rect.y + rect.w + pad)
            guard x0 <= x1, y0 <= y1, x1 - x0 < 128, y1 - y0 < 128,
                  (x1 - x0 + 1) * (y1 - y0 + 1) <= 128 else { return nil }
            return SIMD4(x0, y0, x1, y1)
        }

        mutating func insert(_ rect: Rect, at index: Int) {
            count = max(count, index + 1)
            guard let b = bounds(rect, 0) else { overflow.append(index); return }
            for y in b.y...b.w {
                for x in b.x...b.z { cells[SIMD2(x, y), default: []].append(index) }
            }
        }

        func candidates(_ rect: Rect, outset: Float = 0) -> [Int] {
            guard let b = bounds(rect, outset) else { return Array(0..<count) }
            if b.x == b.z && b.y == b.w && overflow.isEmpty {
                return cells[SIMD2(b.x, b.y)] ?? []
            }
            var seen = Set<Int>()
            var matches = overflow
            for y in b.y...b.w {
                for x in b.x...b.z {
                    if let bucket = cells[SIMD2(x, y)] {
                        for i in bucket where seen.insert(i).inserted { matches.append(i) }
                    }
                }
            }
            return matches
        }
    }
}
