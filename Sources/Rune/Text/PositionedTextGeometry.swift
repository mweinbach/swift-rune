import Foundation
#if canImport(simd)
import simd
#endif

/// Keep a single line pending until its neighbour is known. The common
/// one-box case uses no temporary arrays. Documents may order lines either
/// way, so the vertical intersection is split in visual order.
private struct PositionedLineBoxes {
    private var first: SIMD4<Float>?
    private var rest: [SIMD4<Float>] = []
    var count: Int { first == nil ? 0 : rest.count + 1 }
    subscript(_ i: Int) -> SIMD4<Float> {
        get { i == 0 ? first! : rest[i - 1] }
        set {
            if i == 0 { first = newValue } else { rest[i - 1] = newValue }
        }
    }

    mutating func append(_ edges: SIMD4<Float>) {
        if first == nil { first = edges } else { rest.append(edges) }
    }

    mutating func clamp(to other: inout Self) {
        for i in 0..<count {
            var p = self[i]
            for j in 0..<other.count {
                var q = other[j]
                guard p.x < q.z, p.z > q.x, p.w > p.y, q.w > q.y else { continue }
                if p.y < q.y && p.w > q.y {
                    let split = (min(p.w, q.w) + q.y) * 0.5
                    p.w = split
                    q.y = split
                } else if q.y < p.y && q.w > p.y {
                    let split = (min(p.w, q.w) + p.y) * 0.5
                    q.w = split
                    p.y = split
                }
                other[j] = q
            }
            self[i] = p
        }
    }

    mutating func drain(_ visit: ([Float]) -> Void) {
        for i in 0..<count {
            let q = self[i]
            if q.z > q.x && q.w > q.y { visit([q.x, q.y, q.z - q.x, q.w - q.y]) }
        }
        first = nil
        rest.removeAll(keepingCapacity: true)
    }
}

// MARK: - PositionedText Immutable Geometry & Spatial Hit-Test Index (crates/rune-text/src/positioned.rs)

/// One AccessKit-sized (`<= 255` characters) chunk of a `PositionedText` line in source coordinates
/// (`rune_text::PositionedA11yChunk`).
public struct PositionedA11yChunk: Sendable, Equatable {
    public var lineIdx: Int
    public var range: Range<Int>
    /// Chunk bounding box `[x, y, w, h]` in source coordinates.
    public var rect: [Float]
    /// UTF-8 byte length of each AccessKit character (trailing `"\r\n"` is one 2-byte character).
    public var lengths: [UInt8]
    /// Left offset of each character relative to `rect[0]` in source coordinates.
    public var positions: [Float]
    /// Width of each character in source coordinates.
    public var widths: [Float]
    /// True when this chunk continues the same `'\n'`-delimited line as the previous chunk.
    public var continuesLine: Bool

    public init(
        lineIdx: Int,
        range: Range<Int>,
        rect: [Float],
        lengths: [UInt8],
        positions: [Float],
        widths: [Float],
        continuesLine: Bool
    ) {
        self.lineIdx = lineIdx
        self.range = range
        self.rect = rect
        self.lengths = lengths
        self.positions = positions
        self.widths = widths
        self.continuesLine = continuesLine
    }
}

/// Immutable text plus one `[x, y, w, h]` character box per Unicode scalar value, with an
/// O(log L + k) spatial y-order index for hit-testing, range highlight merging, caret geometry,
/// line motion, and AccessKit chunking (`rune_text::PositionedText`).
public final class PositionedTextGeometry: @unchecked Sendable {
    /// Maximum AccessKit characters per `Role::TextRun` chunk (`word_starts` stores `u8` indices).
    public static let a11yMaxChars = 255

    private struct Line {
        var byteStart: UInt32
        var byteEnd: UInt32
        var visByteEnd: UInt32
        var charStart: UInt32
        var visCharEnd: UInt32
        var x0: Float = 0
        var y0: Float = 0
        var x1: Float = 0
        var y1: Float = 0
        var visualCount: UInt32 = 0
        var firstVisual: UInt32 = 0
        var lastVisual: UInt32 = 0
    }

    private struct YLineEntry {
        var lineIdx: UInt32
        var y0: Float
        var y1: Float
        var maxY1: Float
    }

    private final class IdCounter: @unchecked Sendable {
        let lock = NSLock()
        var nextId: UInt64 = 1

        func allocate() -> UInt64 {
            lock.lock()
            defer { lock.unlock() }
            let v = nextId
            nextId &+= 1
            return v
        }
    }

    private static let idCounter = IdCounter()

    private static func allocateId() -> UInt64 {
        idCounter.allocate()
    }

    public let id: UInt64
    public let text: String
    /// UTF-8 byte offset of each Unicode scalar, plus a sentinel `text.utf8.count` at the end.
    private let charBytes: [UInt32]
    /// Sanitized (and ligature-subdivided) `[x, y, w, h]` rects, one per scalar (`[0,0,0,0]` = empty).
    private let rects: [SIMD4<Float>]
    /// Logical lines split strictly on `'\n'`, in reading order.
    private let lines: [Line]
    /// Visual lines sorted by `(y0, x0, lineIdx)` with monotonic running prefix `maxY1`.
    private let yOrder: [YLineEntry]
    /// Tight visual ink bounds `[x, y, w, h]` across the whole page (`[0,0,0,0]` when empty).
    public let bounds: [Float]

    public var len: Int { text.utf8.count }
    public var isEmpty: Bool { text.isEmpty }
    public var charCount: Int { rects.count }
    public var lineCount: Int { lines.count }

    /// Exact resident memory footprint in bytes of this immutable backing store.
    public var byteSize: Int {
        MemoryLayout<PositionedTextGeometry>.size
            + text.utf8.count
            + charBytes.count * MemoryLayout<UInt32>.stride
            + rects.count * MemoryLayout<SIMD4<Float>>.stride
            + lines.count * MemoryLayout<Line>.stride
            + yOrder.count * MemoryLayout<YLineEntry>.stride
    }

    public init(text rawText: String, rects rawRects: [[Float]]) {
        self.id = Self.allocateId()
        self.text = rawText

        var cBytes: [UInt32] = []
        cBytes.reserveCapacity(rawText.unicodeScalars.count + 1)
        var bytePos: UInt32 = 0
        for sc in rawText.unicodeScalars {
            cBytes.append(bytePos)
            bytePos &+= UInt32(sc.utf8.count)
        }
        let charCount = cBytes.count
        cBytes.append(bytePos)
        self.charBytes = cBytes

        var sanitized: [SIMD4<Float>] = []
        sanitized.reserveCapacity(charCount)
        for i in 0..<charCount {
            if i < rawRects.count, rawRects[i].count >= 4 {
                sanitized.append(Self.sanitizeRect(rawRects[i]))
            } else {
                sanitized.append(.zero)
            }
        }

        // Split lines strictly on '\n', treating "\r\n" as one trailing break excluded from visual chars.
        let bytes = Array(rawText.utf8)
        var builtLines: [Line] = []
        var lbs = 0
        var lcs = 0
        for ci in 0..<charCount {
            let b = Int(cBytes[ci])
            if bytes[b] == 0x0A {
                let hasCR = ci > lcs && b > lbs && bytes[b - 1] == 0x0D
                let vbe = hasCR ? (b - 1) : b
                let vce = hasCR ? (ci - 1) : ci
                sanitized[ci] = .zero
                if hasCR { sanitized[ci - 1] = .zero }
                builtLines.append(Line(
                    byteStart: UInt32(lbs),
                    byteEnd: UInt32(b + 1),
                    visByteEnd: UInt32(vbe),
                    charStart: UInt32(lcs),
                    visCharEnd: UInt32(vce)
                ))
                lbs = b + 1
                lcs = ci + 1
            }
        }
        if lbs < bytes.count {
            builtLines.append(Line(
                byteStart: UInt32(lbs),
                byteEnd: UInt32(bytes.count),
                visByteEnd: UInt32(bytes.count),
                charStart: UInt32(lcs),
                visCharEnd: UInt32(charCount)
            ))
        }

        var px0 = Float.infinity
        var py0 = Float.infinity
        var px1 = -Float.infinity
        var py1 = -Float.infinity
        var builtYOrder: [YLineEntry] = []
        builtYOrder.reserveCapacity(builtLines.count)

        for li in builtLines.indices {
            let cs = Int(builtLines[li].charStart)
            let ve = Int(builtLines[li].visCharEnd)
            Self.subdivideLigatures(&sanitized, start: cs, end: ve)
            var lx0 = Float.infinity
            var ly0 = Float.infinity
            var lx1 = -Float.infinity
            var ly1 = -Float.infinity
            var count: UInt32 = 0
            var first: UInt32 = 0
            var last: UInt32 = 0
            for ci in cs..<ve {
                let r = sanitized[ci]
                if Self.isVisual(r) {
                    if count == 0 { first = UInt32(ci) }
                    last = UInt32(ci)
                    count += 1
                    lx0 = min(lx0, r.x)
                    ly0 = min(ly0, r.y)
                    lx1 = max(lx1, r.x + r.z)
                    ly1 = max(ly1, r.y + r.w)
                }
            }
            if count > 0 {
                builtLines[li].x0 = lx0
                builtLines[li].y0 = ly0
                builtLines[li].x1 = lx1
                builtLines[li].y1 = ly1
                builtLines[li].visualCount = count
                builtLines[li].firstVisual = first
                builtLines[li].lastVisual = last
                px0 = min(px0, lx0)
                py0 = min(py0, ly0)
                px1 = max(px1, lx1)
                py1 = max(py1, ly1)
                builtYOrder.append(YLineEntry(lineIdx: UInt32(li), y0: ly0, y1: ly1, maxY1: 0))
            }
        }

        builtYOrder.sort { a, b in
            if a.y0 != b.y0 { return a.y0 < b.y0 }
            let ax0 = builtLines[Int(a.lineIdx)].x0
            let bx0 = builtLines[Int(b.lineIdx)].x0
            if ax0 != bx0 { return ax0 < bx0 }
            return a.lineIdx < b.lineIdx
        }
        var runMax = -Float.infinity
        for i in builtYOrder.indices {
            runMax = max(runMax, builtYOrder[i].y1)
            builtYOrder[i].maxY1 = runMax
        }

        self.rects = sanitized
        self.lines = builtLines
        self.yOrder = builtYOrder
        if px0.isFinite {
            self.bounds = [px0, py0, max(0, px1 - px0), max(0, py1 - py0)]
        } else {
            self.bounds = [0, 0, 0, 0]
        }
    }

    public func scaleFor(contentW: Float, contentH: Float, viewBox: Vec2?) -> [Float] {
        guard let vb = viewBox, vb.x > 0, vb.y > 0 else { return [1, 1] }
        let sx = (contentW.isFinite && contentW > 0) ? (contentW / vb.x) : 0
        let sy = (contentH.isFinite && contentH > 0) ? (contentH / vb.y) : 0
        return [sx, sy]
    }

    /// Hit-tests source point `(x, y)` to `(caretByte, clusterByte)` (`PositionedText::hit`).
    public func hit(x: Float, y: Float) -> (caretByte: Int, clusterByte: Int?) {
        guard !yOrder.isEmpty, x.isFinite, y.isFinite else { return (0, nil) }

        let hi = partitionYOrder { $0.y0 <= y }
        let lo = partitionYOrder(end: hi) { $0.maxY1 < y }

        // 1. Exact character rect containment.
        var exactChar: (dy: Float, dx: Float, li: Int, ci: Int)? = nil
        for idx in lo..<hi {
            let e = yOrder[idx]
            if e.y1 < y { continue }
            let li = Int(e.lineIdx)
            let l = lines[li]
            if x < l.x0 || x > l.x1 { continue }
            for ci in Int(l.firstVisual)...Int(l.lastVisual) {
                let r = rects[ci]
                if !Self.isVisual(r) || !Self.rectContains(r, x: x, y: y) { continue }
                let cand = (abs(y - (r.y + r.w * 0.5)), abs(x - (r.x + r.z * 0.5)), li, ci)
                if exactChar == nil || Self.isBetter4(cand, exactChar!) {
                    exactChar = cand
                }
            }
        }
        if let hit = exactChar {
            let r = rects[hit.ci]
            let start = Int(charBytes[hit.ci])
            let end = Int(charBytes[hit.ci + 1])
            return (x <= r.x + r.z * 0.5 ? start : end, start)
        }

        // 2. Exact line bounding-box containment + closest y-band tracking.
        var exactLine: (d2: Float, li: Int)? = nil
        var bestBand: (dx: Float, dy: Float, li: Int)? = nil
        for idx in lo..<hi {
            let e = yOrder[idx]
            if e.y1 < y { continue }
            let li = Int(e.lineIdx)
            let l = lines[li]
            if x >= l.x0 && x <= l.x1 {
                let d2 = minCharDistSq(lineIdx: li, x: x, y: y)
                if exactLine == nil || d2 < exactLine!.d2 || (d2 == exactLine!.d2 && li < exactLine!.li) {
                    exactLine = (d2, li)
                }
            } else {
                let cand = (Self.horizDist(l.x0, l.x1, x), abs(y - (l.y0 + l.y1) * 0.5), li)
                if bestBand == nil || Self.isBetter3(cand, bestBand!) {
                    bestBand = cand
                }
            }
        }
        if let el = exactLine {
            return hitOnLine(el.li, x: x, y: y)
        }

        // 3. Y-band match: distinguish a two-column paragraph gap from clicking right of a short line.
        if let bb = bestBand {
            let band = lines[bb.li]
            let refH = min(max(band.y1 - band.y0, 10.0), 32.0)
            let searchY = max(refH * 4.0, 48.0)
            let sHi = partitionYOrder { $0.y0 <= y + searchY }
            let sLo = partitionYOrder(end: sHi) { $0.maxY1 < y - searchY }

            var colCand: (dy: Float, dx: Float, li: Int)? = nil
            for idx in sLo..<sHi {
                let e = yOrder[idx]
                if e.y1 < y - searchY { continue }
                let ci = Int(e.lineIdx)
                let c = lines[ci]
                if x < c.x0 || x > c.x1 || (c.x0 < band.x1 && band.x0 < c.x1) { continue }
                let dy = Self.vertDist(c.y0, c.y1, y)
                if dy > searchY || (dy > bb.dx && dy > refH * 2.5) { continue }
                let cand = (dy, abs(x - (c.x0 + c.x1) * 0.5), ci)
                if colCand == nil || Self.isBetter3(cand, colCand!) {
                    colCand = cand
                }
            }
            if let cc = colCand {
                let col = lines[cc.li]
                var sameCol: (dx: Float, li: Int)? = nil
                for idx in lo..<hi {
                    let e = yOrder[idx]
                    if e.y1 < y { continue }
                    let bi = Int(e.lineIdx)
                    let b = lines[bi]
                    if b.x0 < col.x1 && col.x0 < b.x1 {
                        let dx = Self.horizDist(b.x0, b.x1, x)
                        if sameCol == nil || dx < sameCol!.dx || (dx == sameCol!.dx && bi < sameCol!.li) {
                            sameCol = (dx, bi)
                        }
                    }
                }
                return hitOnLine(sameCol?.li ?? cc.li, x: x, y: y)
            }
            return hitOnLine(bb.li, x: x, y: y)
        }

        // 4. Nearest visual line fallback via exact branch-and-bound on yOrder.
        var best = (d2: Float.infinity, dy: Float.infinity, dx: Float.infinity, li: Int(yOrder[0].lineIdx))
        func consider(_ li: Int, dy: Float) {
            let l = lines[li]
            let dx = Self.horizDist(l.x0, l.x1, x)
            let d2 = dx * dx + dy * dy
            let better: Bool
            if d2 != best.d2 { better = d2 < best.d2 }
            else if dy != best.dy { better = dy < best.dy }
            else if dx != best.dx { better = dx < best.dx }
            else { better = li < best.li }
            if better { best = (d2, dy, dx, li) }
        }
        for idx in hi..<yOrder.count {
            let e = yOrder[idx]
            let dy = max(e.y0 - y, 0)
            if dy * dy > best.d2 { break }
            consider(Int(e.lineIdx), dy: dy)
        }
        for idx in stride(from: hi - 1, through: 0, by: -1) {
            let e = yOrder[idx]
            let minDy = max(y - e.maxY1, 0)
            if minDy * minDy > best.d2 { break }
            let dy = max(y - e.y1, 0)
            if dy * dy <= best.d2 {
                consider(Int(e.lineIdx), dy: dy)
            }
        }
        return hitOnLine(best.li, x: x, y: y)
    }

    /// Merged highlight rectangles `[x, y, w, h]` in source coordinates covering byte range `a..<b`.
    public func rangeBoxes(_ range: Range<Int>) -> [[Float]] {
        var out: [[Float]] = []
        forEachRangeBox(range) { out.append($0) }
        return out
    }

    /// Streaming visitor for `rangeBoxes(_:)`.
    public func forEachRangeBox(_ range: Range<Int>, _ visit: ([Float]) -> Void) {
        let total = len
        let a = floorScalarBoundary(min(max(0, range.lowerBound), total))
        let b = ceilScalarBoundary(min(max(a, range.upperBound), total))
        guard a < b, !lines.isEmpty else { return }

        let firstLine = partitionLines { Int($0.byteEnd) <= a }
        var previous = PositionedLineBoxes(), current = PositionedLineBoxes()
        for li in firstLine..<lines.count {
            let line = lines[li]
            let ls = Int(line.byteStart)
            if ls >= b { break }
            let lve = Int(line.visByteEnd)
            if line.visualCount == 0 || a >= lve || b <= ls { continue }
            let fv = Int(line.firstVisual)
            let lv = Int(line.lastVisual)
            let cStart = a <= ls ? fv : min(max(charAtByte(a), fv), lv + 1)
            let cEnd = b >= lve ? (lv + 1) : min(charAtByte(b), lv + 1)
            guard cStart < cEnd else { continue }
            var cur: SIMD4<Float>? = nil
            for ci in cStart..<cEnd {
                let cs = Int(charBytes[ci])
                let ce = Int(charBytes[ci + 1])
                let r = rects[ci]
                if ce <= a || cs >= b || !Self.isVisual(r) { continue }
                let rx0 = r.x, ry0 = r.y, rx1 = r.x + r.z, ry1 = r.y + r.w
                if let c = cur {
                    let vOverlap = min(c.w, ry1) > max(c.y, ry0)
                    let hGap = max(rx0 - c.z, c.x - rx1)
                    let maxH = max(c.w - c.y, ry1 - ry0)
                    if vOverlap && hGap <= maxH * 2.0 {
                        cur = SIMD4(min(c.x, rx0), min(c.y, ry0), max(c.z, rx1), max(c.w, ry1))
                    } else {
                        current.append(c)
                        cur = SIMD4(rx0, ry0, rx1, ry1)
                    }
                } else {
                    cur = SIMD4(rx0, ry0, rx1, ry1)
                }
            }
            if let c = cur { current.append(c) }
            guard current.count > 0 else { continue }
            if previous.count > 0 {
                previous.clamp(to: &current)
                previous.drain(visit)
            }
            swap(&previous, &current)
        }
        previous.drain(visit)
    }

    /// Caret vertical bar `[x, y, 0, h]` in source coordinates at UTF-8 byte offset `byte`.
    public func caret(at rawByte: Int) -> [Float]? {
        guard !yOrder.isEmpty, !lines.isEmpty else { return nil }
        let byte = floorScalarBoundary(min(max(0, rawByte), len))
        let li = lineIndexForByte(byte)
        let line = lines[li]
        if line.visualCount == 0 { return blankLineRect(li) }
        let ci = charAtByte(byte)
        let first = Int(line.firstVisual)
        let last = Int(line.lastVisual)
        if ci <= first {
            let r = rects[first]; return [r.x, r.y, 0, r.w]
        }
        if ci > last {
            let r = rects[last]; return [r.x + r.z, r.y, 0, r.w]
        }
        if Self.isVisual(rects[ci]) {
            let r = rects[ci]; return [r.x, r.y, 0, r.w]
        }
        for k in stride(from: ci - 1, through: first, by: -1) {
            if Self.isVisual(rects[k]) {
                let r = rects[k]; return [r.x + r.z, r.y, 0, r.w]
            }
        }
        let r = rects[first]
        return [r.x, r.y, 0, r.w]
    }

    /// First (`!end`) or last visual (`end`) byte offset on the `'\n'`-delimited line holding `byte`.
    public func lineEdge(at rawByte: Int, end: Bool) -> Int {
        guard !lines.isEmpty else { return 0 }
        let byte = floorScalarBoundary(min(max(0, rawByte), len))
        let line = lines[lineIndexForByte(byte)]
        return end ? Int(line.visByteEnd) : Int(line.byteStart)
    }

    /// Moves one `'\n'`-delimited line down (`down`) or up (`!down`) in reading order, preserving `goalX`.
    public func moveLineStrict(from rawByte: Int, down: Bool, goalX: Float?) -> (byte: Int, goalX: Float)? {
        guard !lines.isEmpty else { return nil }
        let byte = floorScalarBoundary(min(max(0, rawByte), len))
        let li = lineIndexForByte(byte)
        let targetLi: Int
        if down {
            guard li + 1 < lines.count else { return nil }
            targetLi = li + 1
        } else {
            guard li > 0 else { return nil }
            targetLi = li - 1
        }
        let x: Float = (goalX.flatMap { $0.isFinite ? $0 : nil }) ?? caret(at: byte)?[0] ?? 0
        let target = lines[targetLi]
        if target.visualCount == 0 {
            return (Int(target.byteStart), x)
        }
        return (hitOnLine(targetLi, x: x, y: (target.y0 + target.y1) * 0.5).caretByte, x)
    }

    /// Hit-tests source `x` on the first (`first`) or last (`!first`) line.
    public func edgeLineHit(x: Float, first: Bool) -> Int {
        guard !lines.isEmpty else { return 0 }
        let li = first ? 0 : (lines.count - 1)
        let line = lines[li]
        if line.visualCount == 0 || !x.isFinite {
            return Int(line.byteStart)
        }
        return hitOnLine(li, x: x, y: (line.y0 + line.y1) * 0.5).caretByte
    }

    /// Returns `<= 255`-character AccessKit chunks covering every line in reading order.
    public func a11yLines() -> [PositionedA11yChunk] {
        var out: [PositionedA11yChunk] = []
        for (li, line) in lines.enumerated() {
            var charCursor = Int(line.charStart)
            let visEnd = Int(line.visCharEnd)
            let breakBytes = Int(line.byteEnd - line.visByteEnd)
            let hasBreak = breakBytes > 0
            var emitted = false

            while true {
                let remVis = max(0, visEnd - charCursor)
                let takeVis: Int
                if remVis + (hasBreak ? 1 : 0) <= Self.a11yMaxChars {
                    takeVis = remVis
                } else if remVis == Self.a11yMaxChars && hasBreak {
                    takeVis = Self.a11yMaxChars - 1
                } else {
                    takeVis = Self.a11yMaxChars
                }
                let chunkVisEnd = charCursor + takeVis
                let includeBreak = hasBreak && chunkVisEnd == visEnd
                let byteStart = Int(charBytes[charCursor])
                let byteEnd = includeBreak ? Int(line.byteEnd) : Int(charBytes[chunkVisEnd])

                var cx0 = Float.infinity, cy0 = Float.infinity
                var cx1 = -Float.infinity, cy1 = -Float.infinity
                for ci in charCursor..<chunkVisEnd {
                    let r = rects[ci]
                    if Self.isVisual(r) {
                        cx0 = min(cx0, r.x)
                        cy0 = min(cy0, r.y)
                        cx1 = max(cx1, r.x + r.z)
                        cy1 = max(cy1, r.y + r.w)
                    }
                }
                let rect: [Float] = cx0.isFinite
                    ? [cx0, cy0, max(0, cx1 - cx0), max(0, cy1 - cy0)]
                    : (blankLineRect(li) ?? [0, 0, 0, 0])

                let cap = takeVis + (includeBreak ? 1 : 0)
                var lengths: [UInt8] = []; lengths.reserveCapacity(cap)
                var positions: [Float] = []; positions.reserveCapacity(cap)
                var widths: [Float] = []; widths.reserveCapacity(cap)

                var lastEnd: Float = 0
                for ci in charCursor..<chunkVisEnd {
                    lengths.append(UInt8(charBytes[ci + 1] - charBytes[ci]))
                    let r = rects[ci]
                    if Self.isVisual(r) {
                        let pos = max(0, r.x - rect[0])
                        positions.append(pos)
                        widths.append(r.z)
                        lastEnd = max(lastEnd, pos + r.z)
                    } else {
                        positions.append(lastEnd)
                        widths.append(0)
                    }
                }
                if includeBreak {
                    lengths.append(UInt8(breakBytes))
                    positions.append(rect[2])
                    widths.append(0)
                }

                out.append(PositionedA11yChunk(
                    lineIdx: li,
                    range: byteStart..<byteEnd,
                    rect: rect,
                    lengths: lengths,
                    positions: positions,
                    widths: widths,
                    continuesLine: emitted
                ))

                if chunkVisEnd < visEnd {
                    charCursor = chunkVisEnd
                    emitted = true
                } else {
                    break
                }
            }
        }
        return out
    }

    // MARK: - Internal Helpers

    private static func sanitizeRect(_ r: [Float]) -> SIMD4<Float> {
        let x = r[0], y = r[1], w = r[2], h = r[3]
        let ok = x.isFinite && y.isFinite && w.isFinite && h.isFinite
            && w > 0 && h > 0 && (x + w).isFinite && (y + h).isFinite
        return ok ? SIMD4(x, y, w, h) : .zero
    }

    private static func isVisual(_ r: SIMD4<Float>) -> Bool { r.z > 0 && r.w > 0 }
    private static func horizDist(_ x0: Float, _ x1: Float, _ x: Float) -> Float { max(max(x0 - x, x - x1), 0) }
    private static func vertDist(_ y0: Float, _ y1: Float, _ y: Float) -> Float { max(max(y0 - y, y - y1), 0) }
    private static func rectContains(_ r: SIMD4<Float>, x: Float, y: Float) -> Bool {
        x >= r.x && x <= r.x + r.z && y >= r.y && y <= r.y + r.w
    }
    private static func rectDistSq(_ r: SIMD4<Float>, x: Float, y: Float) -> Float {
        let dx = horizDist(r.x, r.x + r.z, x)
        let dy = vertDist(r.y, r.y + r.w, y)
        return dx * dx + dy * dy
    }

    private static func isBetter3(_ a: (Float, Float, Int), _ b: (Float, Float, Int)) -> Bool {
        if a.0 != b.0 { return a.0 < b.0 }
        if a.1 != b.1 { return a.1 < b.1 }
        return a.2 < b.2
    }

    private static func isBetter4(_ a: (Float, Float, Int, Int), _ b: (Float, Float, Int, Int)) -> Bool {
        if a.0 != b.0 { return a.0 < b.0 }
        if a.1 != b.1 { return a.1 < b.1 }
        if a.2 != b.2 { return a.2 < b.2 }
        return a.3 < b.3
    }

    private static func subdivideLigatures(_ rects: inout [SIMD4<Float>], start: Int, end: Int) {
        var i = start
        while i < end {
            if !isVisual(rects[i]) { i += 1; continue }
            let r0 = rects[i]
            var gx0 = r0.x, gy0 = r0.y, gx1 = r0.x + r0.z, gy1 = r0.y + r0.w
            var j = i + 1
            while j < end && isVisual(rects[j]) {
                let c = rects[j]
                let cx0 = c.x, cy0 = c.y, cx1 = c.x + c.z, cy1 = c.y + c.w
                if min(gy1, cy1) <= max(gy0, cy0) { break }
                let hOverlap = min(gx1, cx1) - max(gx0, cx0)
                let minW = min(gx1 - gx0, c.z)
                let sameSpan = abs(cx0 - gx0) <= 0.01 && abs(cx1 - gx1) <= 0.01
                if !(sameSpan || hOverlap > 0.6 * minW) { break }
                gx0 = min(gx0, cx0); gy0 = min(gy0, cy0)
                gx1 = max(gx1, cx1); gy1 = max(gy1, cy1)
                j += 1
            }
            let count = j - i
            if count > 1 {
                let gh = gy1 - gy0
                let step = (gx1 - gx0) / Float(count)
                for m in 0..<count {
                    let sx0 = gx0 + Float(m) * step
                    let sx1 = (m + 1 == count) ? gx1 : (gx0 + Float(m + 1) * step)
                    rects[i + m] = SIMD4(sx0, gy0, max(sx1 - sx0, Float.leastNormalMagnitude), gh)
                }
            }
            i = j
        }
    }

    private func partitionYOrder(end: Int? = nil, _ pred: (YLineEntry) -> Bool) -> Int {
        var lo = 0
        var hi = end ?? yOrder.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if pred(yOrder[mid]) { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    private func partitionLines(_ pred: (Line) -> Bool) -> Int {
        var lo = 0
        var hi = lines.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if pred(lines[mid]) { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    private func charAtByte(_ byte: Int) -> Int {
        var lo = 0
        var hi = charBytes.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if Int(charBytes[mid]) < byte { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    private func lineIndexForByte(_ byte: Int) -> Int {
        min(partitionLines { Int($0.byteEnd) <= byte }, lines.count - 1)
    }

    private func floorScalarBoundary(_ byte: Int) -> Int {
        let clamped = min(max(0, byte), len)
        let ci = charAtByte(clamped)
        if ci < charBytes.count && Int(charBytes[ci]) == clamped { return clamped }
        return ci > 0 ? Int(charBytes[ci - 1]) : 0
    }

    private func ceilScalarBoundary(_ byte: Int) -> Int {
        let clamped = min(max(0, byte), len)
        let ci = charAtByte(clamped)
        return ci < charBytes.count ? Int(charBytes[ci]) : len
    }

    private func minCharDistSq(lineIdx: Int, x: Float, y: Float) -> Float {
        let l = lines[lineIdx]
        var best = Float.infinity
        for ci in Int(l.firstVisual)...Int(l.lastVisual) {
            let r = rects[ci]
            if Self.isVisual(r) { best = min(best, Self.rectDistSq(r, x: x, y: y)) }
        }
        return best
    }

    private func hitOnLine(_ lineIdx: Int, x: Float, y: Float) -> (caretByte: Int, clusterByte: Int?) {
        let l = lines[lineIdx]
        if l.visualCount == 0 { return (Int(l.byteStart), nil) }
        let first = Int(l.firstVisual)
        let last = Int(l.lastVisual)
        if x <= l.x0 { return (Int(l.byteStart), nil) }
        if x >= l.x1 { return (Int(l.visByteEnd), Int(charBytes[last])) }

        var best: (dx: Float, dy: Float, midDx: Float, ci: Int)? = nil
        for ci in first...last {
            let r = rects[ci]
            if !Self.isVisual(r) { continue }
            let cand = (Self.horizDist(r.x, r.x + r.z, x), Self.vertDist(r.y, r.y + r.w, y), abs(x - (r.x + r.z * 0.5)), ci)
            if let b = best {
                let better: Bool
                if cand.0 != b.dx { better = cand.0 < b.dx }
                else if cand.1 != b.dy { better = cand.1 < b.dy }
                else if cand.2 != b.midDx { better = cand.2 < b.midDx }
                else { better = cand.3 < b.ci }
                if better { best = cand }
            } else {
                best = cand
            }
        }
        guard let hit = best else { return (Int(l.byteStart), nil) }
        let r = rects[hit.ci]
        let start = Int(charBytes[hit.ci])
        let end = Int(charBytes[hit.ci + 1])
        return (x <= r.x + r.z * 0.5 ? start : end, start)
    }

    private func blankLineRect(_ lineIdx: Int) -> [Float]? {
        let prev = lines[..<lineIdx].last(where: { $0.visualCount > 0 })
        let next = lines[(lineIdx + 1)...].first(where: { $0.visualCount > 0 })
        switch (prev, next) {
        case let (p?, n?) where n.y0 > p.y1:
            return [p.x0, p.y1, 0, max(min(n.y0 - p.y1, max(p.y1 - p.y0, 1)), 1)]
        case let (p?, _):
            return [p.x0, p.y1, 0, max(p.y1 - p.y0, 1)]
        case let (nil, n?):
            let nh = max(n.y1 - n.y0, 1)
            return [n.x0, max(n.y0 - nh, 0), 0, nh]
        case (nil, nil):
            return nil
        }
    }
}

// MARK: - PositionedText

extension PositionedText {
    /// One character box per Unicode scalar of a page drawn by another
    /// layer. These rectangles supply hit, selection and reader geometry.
    public static func new(_ text: String, rects: [[Float]]) -> PositionedText {
        var overlay = PositionedText()
        overlay.page = PositionedTextGeometry(text: text, rects: rects)
        return overlay
    }

    /// Convenience initializer mirroring `PositionedText.new(_:rects:)`.
    public init(text: String, rects: [[Float]], viewBox: Vec2? = nil) {
        var built = Self.new(text, rects: rects)
        built.viewBox = viewBox
        self = built
    }

    /// Immutable spatial-indexed geometry backing this `PositionedText`.
    public var geometry: PositionedTextGeometry {
        if let page { return page }
        if entries.isEmpty {
            return PositionedTextGeometry(text: "", rects: [])
        }
        // Fallback for manually constructed Wave 1A `PositionedText(entries: [...])`.
        var fullText = ""
        var rects: [[Float]] = []
        for (idx, entry) in entries.enumerated() {
            if idx > 0 {
                fullText.append("\n")
                rects.append([0, 0, 0, 0])
            }
            let h = max(1, entry.style.resolvedLineHeight)
            let charW = max(1, entry.style.size * 0.6)
            var cx = entry.x
            for sc in entry.text.unicodeScalars {
                fullText.unicodeScalars.append(sc)
                if sc == "\n" || sc == "\r" {
                    rects.append([0, 0, 0, 0])
                } else {
                    rects.append([cx, entry.y, charW, h])
                    cx += charW
                }
            }
        }
        return PositionedTextGeometry(text: fullText, rects: rects)
    }

    public var id: UInt64 { geometry.id }
    public var text: String { geometry.text }
    public var len: Int { geometry.len }
    public var charCount: Int { geometry.charCount }
    public var bounds: [Float] { geometry.bounds }
    public var byteSize: Int { geometry.byteSize }
    public var lineCount: Int { geometry.lineCount }
    public var viewBoxSize: [Float]? { viewBox.map { [$0.x, $0.y] } }

    public func scaleFor(contentW: Float, contentH: Float) -> [Float] {
        geometry.scaleFor(contentW: contentW, contentH: contentH, viewBox: viewBox)
    }

    public func hit(x: Float, y: Float) -> (caretByte: Int, clusterByte: Int?) {
        geometry.hit(x: x, y: y)
    }

    public func rangeBoxes(_ range: Range<Int>) -> [[Float]] {
        geometry.rangeBoxes(range)
    }

    public func forEachRangeBox(_ range: Range<Int>, _ visit: ([Float]) -> Void) {
        geometry.forEachRangeBox(range, visit)
    }

    public func caret(at byte: Int) -> [Float]? {
        geometry.caret(at: byte)
    }

    public func lineEdge(at byte: Int, end: Bool) -> Int {
        geometry.lineEdge(at: byte, end: end)
    }

    public func moveLineStrict(from byte: Int, down: Bool, goalX: Float? = nil) -> (byte: Int, goalX: Float)? {
        geometry.moveLineStrict(from: byte, down: down, goalX: goalX)
    }

    public func edgeLineHit(x: Float, first: Bool) -> Int {
        geometry.edgeLineHit(x: x, first: first)
    }

    public func a11yLines() -> [PositionedA11yChunk] {
        geometry.a11yLines()
    }
}
