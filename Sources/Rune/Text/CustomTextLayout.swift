// Custom text measurement and geometry from rune-text/src/measurer.
// Providers supply UTF-8 ranges and logical points. CustomTextLayout projects
// to device pixels for paint, hit testing and cursor geometry.
import Foundation

public enum TextWidth: Sendable, Equatable {
    case minContent
    case maxContent
    case atMost(Float)
}

public enum PlainWrap: Sendable, Equatable { case noWrap, word, anywhere }
public enum PlainAlign: Sendable, Equatable { case start, center, end }
public typealias CaretSide = TextAffinity
public enum LineEnd: Sendable, Equatable { case softWrap, hardBreak, endOfText }

public struct TextMeasureRequest: Sendable {
    public var display: String
    public var style: TextStyle
    public var width: TextWidth
    public var wrap: PlainWrap
    public var align: PlainAlign
    public var lineHeightMode: LineHeightMode
    public var exactLines: Bool
    public var tabColumns: Int
    public var scale: Float

    public init(display: String, style: TextStyle, width: TextWidth = .maxContent,
                wrap: PlainWrap = .noWrap, align: PlainAlign = .start,
                lineHeightMode: LineHeightMode? = nil, exactLines: Bool? = nil,
                tabColumns: Int? = nil, scale: Float = 1) {
        self.display = display
        self.style = style
        self.width = width
        self.wrap = wrap
        self.align = align
        self.lineHeightMode = lineHeightMode ?? style.lineHeightMode
        self.exactLines = exactLines ?? style.exactLines
        self.tabColumns = min(255, max(1, tabColumns ?? style.monoTabColumns))
        self.scale = scale.isFinite && scale > 0 ? scale : 1
    }
}

/// Return nil to let Rune shape a leaf with its usual font backend. Accepted
/// layouts own the complete visual geometry and skip glyph-atlas drawing.
public protocol TextMeasurer: Sendable {
    func layout(_ request: TextMeasureRequest) -> MeasuredText?
}

public struct VisualCluster: Sendable, Equatable {
    public var bytes: Range<Int>
    public var x: Range<Float>

    public init(bytes: Range<Int>, x: Range<Float>) {
        self.bytes = bytes
        self.x = x
    }
}

public struct CaretStop: Sendable, Equatable {
    public var byte: Int
    public var side: CaretSide
    public var x: Float

    public init(byte: Int, side: CaretSide = .downstream, x: Float) {
        self.byte = byte
        self.side = side
        self.x = x
    }
}

public struct MeasuredLine: Sendable, Equatable {
    public var bytes: Range<Int>
    public var end: LineEnd
    public var top: Float
    public var height: Float
    public var baseline: Float
    public var advance: Float
    public var fullAdvance: Float
    public var clusters: [VisualCluster]
    public var carets: [CaretStop]

    public init(bytes: Range<Int>, end: LineEnd = .endOfText, top: Float, height: Float, baseline: Float,
                advance: Float, fullAdvance: Float? = nil, clusters: [VisualCluster] = [], carets: [CaretStop] = []) {
        self.bytes = bytes
        self.end = end
        self.top = top
        self.height = height
        self.baseline = baseline
        self.advance = advance
        self.fullAdvance = fullAdvance ?? advance
        self.clusters = clusters
        self.carets = carets
    }
}

private func finitePoint(_ x: Float) -> Float { x.isFinite ? x : 0 }
private func length(_ x: Float) -> Float { max(0, finitePoint(x)) }

public struct MeasuredText: Sendable, Equatable {
    public var lines: [MeasuredLine]

    public init(lines: [MeasuredLine]) { self.lines = lines }

    public var isEmpty: Bool { lines.isEmpty }
    public var width: Float { lines.reduce(0) { max($0, length($1.advance)) } }
    public var fullWidth: Float { lines.reduce(0) { max($0, length($1.advance), length($1.fullAdvance)) } }
    public var height: Float { lines.reduce(0) { max($0, length(finitePoint($1.top) + length($1.height))) } }

    func specHeightPx(style: TextStyle, scale: Float, exact: Bool) -> Float {
        let raw = height * scale
        let h = !lines.isEmpty && raw > 0 ? raw : max(raw, style.resolvedLineHeight * scale)
        return exact ? (h * 64).rounded() / 64 : h.rounded(.up)
    }
}

public struct TextHit: Sendable, Equatable {
    public var index: Int
    public var side: CaretSide
    public var before: Int?

    public init(index: Int, side: CaretSide = .downstream, before: Int? = nil) {
        self.index = index
        self.side = side
        self.before = before
    }
}

public struct BlockLine: Sendable, Equatable {
    public var top: Float
    public var bottom: Float
    public var baseline: Float
    public var last: Bool

    public init(top: Float, bottom: Float, baseline: Float, last: Bool) {
        self.top = top
        self.bottom = bottom
        self.baseline = baseline
        self.last = last
    }
}

extension MeasuredLine {
    private var flowsRightToLeft: Bool {
        if clusters.count >= 2,
           let first = clusters.min(by: { $0.bytes.lowerBound < $1.bytes.lowerBound }),
           let last = clusters.max(by: { $0.bytes.lowerBound < $1.bytes.lowerBound }),
           first.bytes.lowerBound < last.bytes.lowerBound {
            func midpoint(_ cluster: VisualCluster) -> Float {
                (finitePoint(cluster.x.lowerBound) + finitePoint(cluster.x.upperBound)) / 2
            }
            let dx = midpoint(last) - midpoint(first)
            if abs(dx) > 0.0001 { return dx < 0 }
        }
        if !bytes.isEmpty, !carets.isEmpty {
            let dx = caretX(bytes.upperBound, .downstream) - caretX(bytes.lowerBound, .downstream)
            return dx < -0.0001
        }
        return false
    }

    fileprivate func hardBreakSpan(scale: Float) -> (Float, Float) {
        let (low, high) = xSpan
        let end = caretX(bytes.upperBound, .downstream)
        let width = max(length(advance), length(fullAdvance))
        let newline: Float
        if length(height) > 0 {
            newline = height * 0.25
        } else if let cell = clusters.lazy.map({ abs(finitePoint($0.x.upperBound) - finitePoint($0.x.lowerBound)) })
                    .first(where: { $0 > 0 }) {
            newline = cell * 0.5
        } else {
            newline = 1 / scale
        }
        if flowsRightToLeft {
            let x = min(low, end, high - width)
            return (x - newline, x)
        }
        let x = max(high, end, low + width)
        return (x, x + newline)
    }

    var xSpan: (Float, Float) {
        var low = Float.infinity, high = -Float.infinity
        for c in clusters {
            let a = finitePoint(c.x.lowerBound), b = finitePoint(c.x.upperBound)
            low = min(low, a, b)
            high = max(high, a, b)
        }
        if low <= high { return (low, high) }
        for stop in carets {
            low = min(low, finitePoint(stop.x))
            high = max(high, finitePoint(stop.x))
        }
        if low <= high { return (low, max(high, low + length(advance))) }
        return (0, length(advance))
    }

    func caretX(_ at: Int, _ side: CaretSide) -> Float {
        if var best = carets.first {
            if let c = carets.first(where: { $0.byte == at && $0.side == side }) { return finitePoint(c.x) }
            if let c = carets.first(where: { $0.byte == at }) { return finitePoint(c.x) }
            func distance(_ byte: Int) -> UInt {
                byte >= at ? UInt(bitPattern: byte &- at) : UInt(bitPattern: at &- byte)
            }
            for c in carets.dropFirst() {
                let d = distance(c.byte), current = distance(best.byte)
                if d < current || (d == current && (side == .upstream ? c.byte < best.byte : c.byte > best.byte)) {
                    best = c
                }
            }
            return finitePoint(best.x)
        }
        guard let first = clusters.first, let last = clusters.last else {
            return at <= bytes.lowerBound ? 0 : length(advance)
        }
        if let c = clusters.first(where: { $0.bytes.lowerBound == at }) { return finitePoint(c.x.lowerBound) }
        if let c = clusters.last(where: { $0.bytes.upperBound == at }) { return finitePoint(c.x.upperBound) }
        if let c = clusters.first(where: { $0.bytes.contains(at) }) {
            return finitePoint(side == .upstream ? c.x.upperBound : c.x.lowerBound)
        }
        return finitePoint(at < first.bytes.lowerBound ? first.x.lowerBound : last.x.upperBound)
    }

    func hit(_ raw: Float) -> TextHit {
        let x = finitePoint(raw)
        let owner = clusters.first(where: { $0.x.contains(x) })?.bytes.lowerBound
        if var best = carets.first {
            func softEnd(_ c: CaretStop) -> Bool {
                end == .softWrap && c.byte == bytes.upperBound && c.side == .upstream
            }
            var nearest = abs(finitePoint(best.x) - x)
            for c in carets.dropFirst() {
                let d = abs(finitePoint(c.x) - x)
                let better = abs(d - nearest) <= 0.00001 ? softEnd(c) && !softEnd(best) : d < nearest
                if better { best = c; nearest = d }
            }
            let before = owner ?? (best.side == .upstream
                ? clusters.last(where: { $0.bytes.upperBound == best.byte })?.bytes.lowerBound : nil)
            return TextHit(index: best.byte, side: best.side, before: before)
        }
        guard let first = clusters.first, let last = clusters.last else { return TextHit(index: bytes.lowerBound) }
        if x <= finitePoint(first.x.lowerBound) { return TextHit(index: first.bytes.lowerBound, before: owner) }
        func trailing(_ c: VisualCluster, _ inside: Bool) -> TextHit {
            let soft = end == .softWrap && c.bytes.upperBound == bytes.upperBound
            return TextHit(index: c.bytes.upperBound, side: soft ? .upstream : .downstream,
                           before: owner ?? (soft || inside ? c.bytes.lowerBound : nil))
        }
        for c in clusters {
            let a = finitePoint(c.x.lowerBound), b = finitePoint(c.x.upperBound)
            if x < (a + b) * 0.5 { return TextHit(index: c.bytes.lowerBound, before: owner) }
            if x <= b { return trailing(c, true) }
        }
        return trailing(last, false)
    }
}

/// Coordinates returned by this layout are in device pixels. Rectangles use
/// Rune's (x, y, width, height) convention.
public final class CustomTextLayout: Sendable {
    public let measured: MeasuredText
    public let scale: Float
    public let width: Float
    public let fullWidth: Float
    public let height: Float

    public init(_ measured: MeasuredText, scale: Float) {
        self.measured = measured
        self.scale = scale.isFinite && scale > 0 ? scale : 1
        self.width = measured.width * self.scale
        self.fullWidth = measured.fullWidth * self.scale
        self.height = measured.height * self.scale
    }

    public var firstBaseline: Float? {
        guard let baseline = measured.lines.first?.baseline else { return nil }
        let px = baseline * scale
        return px.isFinite ? px : nil
    }

    public func clampedHeight(maxLines: Int, style: TextStyle, exact: Bool) -> Float {
        let full = measured.specHeightPx(style: style, scale: scale, exact: exact)
        guard maxLines > 0, measured.lines.count > maxLines else { return full }
        let last = measured.lines[maxLines - 1]
        let clamped = (finitePoint(last.top) + length(last.height)) * scale
        return max(0, min(full, exact ? (clamped * 64).rounded() / 64 : clamped.rounded(.up)))
    }

    func lineIndex(_ at: Int, _ side: CaretSide) -> Int? {
        let lines = measured.lines
        guard let first = lines.first else { return nil }
        if let i = lines.firstIndex(where: { $0.carets.contains { $0.byte == at && $0.side == side } }) { return i }
        if side == .upstream {
            if let i = lines.firstIndex(where: { $0.end == .softWrap && $0.bytes.upperBound == at }) { return i }
        } else if let i = lines.firstIndex(where: { $0.bytes.lowerBound == at }) { return i }
        if let i = lines.firstIndex(where: { $0.bytes.contains(at) }) { return i }
        if let i = lines.firstIndex(where: { $0.bytes.upperBound == at }) { return i }
        if at < first.bytes.lowerBound { return 0 }
        return lines.lastIndex(where: { $0.bytes.lowerBound <= at }) ?? (lines.count - 1)
    }

    func lineIndex(y raw: Float) -> Int? {
        guard let first = measured.lines.first else { return nil }
        let y = finitePoint(raw)
        if y < finitePoint(first.top) { return 0 }
        var best = 0, distance = Float.infinity
        for (i, line) in measured.lines.enumerated() {
            let a = finitePoint(line.top), b = a + length(line.height)
            if y >= a && y < b { return i }
            let d = max(0, a - y, y - b)
            if d < distance { distance = d; best = i }
        }
        return best
    }

    public func caret(at: Int, side: CaretSide = .downstream, size: Float = 1) -> SIMD4<Float> {
        guard let i = lineIndex(at, side) else { return SIMD4(0, 0, size, 0) }
        let l = measured.lines[i]
        return SIMD4(l.caretX(at, side) * scale, finitePoint(l.top) * scale, size, length(l.height) * scale)
    }

    public func lineBounds(at: Int, side: CaretSide = .downstream) -> (Float, Float) {
        guard let i = lineIndex(at, side) else { return (0, 0) }
        let line = measured.lines[i]
        let top = finitePoint(line.top) * scale
        return (top, top + length(line.height) * scale)
    }

    public func lineXBounds(at: Int, side: CaretSide = .downstream) -> (Float, Float)? {
        guard let i = lineIndex(at, side) else { return nil }
        let span = measured.lines[i].xSpan
        return (span.0 * scale, span.1 * scale)
    }

    public func hit(x: Float, y: Float) -> TextHit {
        guard let i = lineIndex(y: y / scale) else { return TextHit(index: 0) }
        return measured.lines[i].hit(x / scale)
    }

    public func lineEdge(at: Int, end: Bool) -> Int {
        lineEdgeWithAffinity(at: at, side: .downstream, end: end).index
    }

    public func lineEdgeWithAffinity(at: Int, side: CaretSide, end: Bool) -> (index: Int, side: CaretSide) {
        guard let i = lineIndex(at, side) else { return (0, .downstream) }
        let line = measured.lines[i]
        if !end {
            guard let first = line.carets.min(by: { lhs, rhs in
                lhs.byte < rhs.byte || (lhs.byte == rhs.byte && lhs.side == .downstream && rhs.side == .upstream)
            }) else { return (line.bytes.lowerBound, .downstream) }
            return (first.byte, first.side)
        }
        if line.end == .softWrap {
            let last = line.carets.last { $0.byte == line.bytes.upperBound }
            return (line.bytes.upperBound, last?.side ?? .upstream)
        }
        if let last = line.carets.reversed().max(by: { $0.byte < $1.byte }) { return (last.byte, last.side) }
        if line.end == .hardBreak, let last = line.clusters.last { return (last.bytes.upperBound, .downstream) }
        return (line.bytes.upperBound, .downstream)
    }

    public func visualLine(at: Int, side: CaretSide = .downstream) -> (index: Int, count: Int) {
        let lines = measured.lines
        guard let last = lines.last else { return (0, 1) }
        let trailing = last.end == .hardBreak && !last.bytes.isEmpty
        let count = lines.count + (trailing ? 1 : 0)
        if trailing && at >= last.bytes.upperBound { return (lines.count, count) }
        return (lineIndex(at, side) ?? 0, count)
    }

    public func atVisualEdge(at: Int, side: CaretSide = .downstream, top: Bool) -> Bool {
        let pos = visualLine(at: at, side: side)
        return top ? pos.index == 0 : pos.index + 1 >= pos.count
    }

    public func moveLineStrict(at: Int, side: CaretSide, down: Bool, goal: Float? = nil)
        -> (index: Int, side: CaretSide, goal: Float)? {
        move(at, side, down, goal, strict: true)
    }

    public func moveLine(at: Int, down: Bool, goal: Float? = nil) -> (index: Int, goal: Float)? {
        move(at, .downstream, down, goal, strict: false).map { ($0.index, $0.goal) }
    }

    private func move(_ at: Int, _ side: CaretSide, _ down: Bool, _ goal: Float?, strict: Bool)
        -> (index: Int, side: CaretSide, goal: Float)? {
        guard let i = lineIndex(at, side) else {
            return down || strict ? nil : (0, .downstream, goal ?? 0)
        }
        let gx = goal ?? measured.lines[i].caretX(at, side) * scale
        let next = down ? i + 1 : i - 1
        if next < 0 { return strict ? nil : (0, .downstream, gx) }
        guard next < measured.lines.count else { return nil }
        let hit = measured.lines[next].hit(gx / scale)
        return (hit.index, hit.side, gx)
    }

    public func edgeLineHit(x: Float, first: Bool) -> (index: Int, side: CaretSide) {
        guard let line = first ? measured.lines.first : measured.lines.last else { return (0, .downstream) }
        let result = line.hit(x / scale)
        return (result.index, result.side)
    }

    public func rangeBoxesWithLines(_ bytes: Range<Int>) -> [(rect: SIMD4<Float>, baseline: Float, line: Int)] {
        guard !bytes.isEmpty else { return [] }
        var result: [(SIMD4<Float>, Float, Int)] = []
        var intervals = [(Float, Float)]()
        for (i, line) in measured.lines.enumerated() {
            let overlaps = bytes.overlaps(line.bytes)
            let crossesBreak = line.end == .hardBreak && bytes.contains(line.bytes.upperBound)
            if !overlaps && !crossesBreak { continue }
            intervals.removeAll(keepingCapacity: true)
            func include(_ x: Float, _ y: Float) {
                let a = finitePoint(x), b = finitePoint(y)
                if a != b { intervals.append((min(a, b) * scale, max(a, b) * scale)) }
            }
            var matched = false
            for cluster in line.clusters where cluster.bytes.overlaps(bytes) {
                matched = true
                include(cluster.x.lowerBound, cluster.x.upperBound)
            }
            if !matched && overlaps {
                include(line.caretX(max(bytes.lowerBound, line.bytes.lowerBound), .downstream),
                        line.caretX(min(bytes.upperBound, line.bytes.upperBound), .upstream))
            }
            if crossesBreak {
                let (a, b) = line.hardBreakSpan(scale: scale)
                include(a, b)
            }
            guard !intervals.isEmpty else { continue }
            intervals.sort { $0.0 < $1.0 }
            let top = finitePoint(line.top) * scale
            let bottom = (finitePoint(line.top) + length(line.height)) * scale
            let baseline = finitePoint(line.baseline) * scale
            // Reversed logical runs can select several islands of the same line.
            // Fill rounding gaps only when they contain no unselected cluster.
            var (low, high) = intervals[0]
            for (a, b) in intervals.dropFirst() {
                let touches = a <= high + 0.001 || (a <= high + 0.5 && !line.clusters.contains { cluster in
                    guard !cluster.bytes.overlaps(bytes) else { return false }
                    let x = finitePoint(cluster.x.lowerBound) * scale
                    let y = finitePoint(cluster.x.upperBound) * scale
                    return x != y && max(x, y) > high + 0.0001 && min(x, y) < a - 0.0001
                })
                if touches {
                    high = max(high, b)
                } else {
                    result.append((SIMD4(low, top, high - low, bottom - top), baseline, i))
                    (low, high) = (a, b)
                }
            }
            result.append((SIMD4(low, top, high - low, bottom - top), baseline, i))
        }
        return result
    }

    public func rangeBoxes(_ bytes: Range<Int>) -> [(rect: SIMD4<Float>, baseline: Float)] {
        rangeBoxesWithLines(bytes).map { ($0.rect, $0.baseline) }
    }

    public func inlineRangeBoxes(_ bytes: Range<Int>) -> [SIMD4<Float>] {
        rangeBoxesWithLines(bytes).map(\.rect)
    }

    public var extent: (Float, Float)? {
        guard !measured.lines.isEmpty else { return nil }
        var low = Float.infinity, high = -Float.infinity
        for line in measured.lines {
            let x = line.xSpan
            low = min(low, x.0)
            high = max(high, x.1)
        }
        return (low * scale, high * scale)
    }

    public func lineSpan(_ bytes: Range<Int>, linePx: Float) -> (Float, Float)? {
        guard !bytes.isEmpty else { return nil }
        var low = Float.infinity, high = -Float.infinity
        for line in measured.lines where line.bytes.overlaps(bytes) {
            let top = finitePoint(line.top) * scale, h = length(line.height) * scale
            low = min(low, top)
            high = max(high, top + (h > 0 ? h : linePx))
        }
        return low <= high ? (low, high) : nil
    }

    public func blockLines(linePx: Float) -> [BlockLine] {
        measured.lines.map { line in
            let top = finitePoint(line.top) * scale, h = length(line.height) * scale
            return BlockLine(top: top, bottom: top + (h > 0 ? h : linePx),
                             baseline: finitePoint(line.baseline) * scale, last: line.end != .softWrap)
        }
    }

    public func visibleByteRange(top: Float, bottom: Float) -> Range<Int>? {
        var low = Int.max, high = Int.min
        for line in measured.lines {
            let a = finitePoint(line.top) * scale, b = a + length(line.height) * scale
            guard b >= top, a <= bottom else { continue }
            low = min(low, line.bytes.lowerBound)
            high = max(high, min(Int.max - 1, line.bytes.upperBound) + 1)
        }
        return low <= high ? low..<high : nil
    }

    public func endByte(in content: String) -> Int? {
        if content.isEmpty { return 0 }
        guard let last = measured.lines.last else { return nil }
        let end = last.bytes.upperBound
        guard end >= 0 && end <= content.utf8.count else { return nil }
        guard last.end == .hardBreak, end < content.utf8.count else { return end }
        let bytes = content.utf8.dropFirst(end)
        if bytes.first == 13 { return end + (bytes.dropFirst().first == 10 ? 2 : 1) }
        return end + (bytes.first == 10 ? 1 : 0)
    }
}
