#if !RuneKitCoreOnly || RuneKitCodeEditor
import Foundation
import Rune

/// Resolve a UTF-8 byte position to a zero-based line and a byte column.
public func byteToLineCol(_ source: String, byte: Int) -> (line: Int, col: Int) {
    let offset = CodeSource.floorByte(source, byte)
    var line = 0
    var start = 0
    for (index, byte) in source.utf8.prefix(offset).enumerated() where byte == 0x0A {
        line += 1
        start = index + 1
    }
    return (line, offset - start)
}

public func lineColToByte(_ source: String, line: Int, col: Int) -> Int {
    let starts = sourceLineStarts(source)
    let index = min(max(0, line), starts.count - 1)
    let start = starts[index]
    var end = CodeSource.lineEnd(source, starts, index)
    if end > start && end == source.utf8.count && source.utf8.last == 0x0D { end -= 1 }
    return CodeSource.floorByte(source, start + min(max(0, col), end - start))
}

/// A stable logical line and byte column, plus the visual offset within its wrapped row.
public struct SourceAnchor: Equatable, Sendable {
    public var line: Int
    public var col: Int
    public var byte: Int
    public var pixelOffset: Float

    public init(line: Int, col: Int = 0, byte: Int = 0, pixelOffset: Float = 0) {
        self.line = line
        self.col = col
        self.byte = byte
        self.pixelOffset = pixelOffset
    }
    public static func atLine(_ line: Int) -> Self { Self(line: line) }
    public static func atLineCol(_ line: Int, _ col: Int, pixelOffset: Float = 0) -> Self {
        Self(line: line, col: col, pixelOffset: pixelOffset)
    }
}

public struct VisualRow: Equatable, Sendable {
    public let visualRow: Int
    public let sourceLine: Int
    public let subRow: Int
    public let byteStart: Int
    public let byteEnd: Int
    public let y: Float
    public let height: Float
}

public struct VisibleLineMetrics: Equatable, Sendable {
    public let sourceLine: Int
    public let lineNumber: Int
    public let firstVisualRow: Int
    public let visualRowCount: Int
    public let byteStart: Int
    public let y: Float
    public let height: Float
    public let fold: FoldRange?
}

public struct CodeLayoutOptions: Sendable, Equatable {
    public var style: TextStyle
    public var firstLine: Int
    public var padY: Float
    public var wrapWidth: Float?
    public var wrapAnywhere: Bool
    public var lineStarts: [Int]?

    public init(
        style: TextStyle, firstLine: Int = 1, padY: Float = 0, wrapWidth: Float? = nil,
        wrapAnywhere: Bool = false, lineStarts: [Int]? = nil
    ) {
        self.style = style
        self.firstLine = firstLine
        self.padY = padY
        self.wrapWidth = wrapWidth
        self.wrapAnywhere = wrapAnywhere
        self.lineStarts = lineStarts
    }
}

/// The originating text provider can outlive the window's measurement scope.
/// Compare reference identity so distinct shapers never produce equal snapshots.
private final class SnapshotMeasurer: Equatable, Sendable {
    let provider: (any TextMeasurer)?

    init(_ provider: (any TextMeasurer)?) { self.provider = provider }

    static func == (lhs: SnapshotMeasurer, rhs: SnapshotMeasurer) -> Bool {
        if lhs === rhs { return true }
        switch (lhs.provider, rhs.provider) {
        case (nil, nil): return true
        case let (.some(a), .some(b)): return a as AnyObject === b as AnyObject
        default: return false
        }
    }
}

/// Immutable geometry, fold mapping and visible text for out-of-scope position queries.
public struct CodeLayoutSnapshot: Equatable, Sendable {
    public let sourceLen: Int
    public let firstLine: Int
    public let padY: Float
    public let lineHeight: Float
    public let wrapWidth: Float?
    public let wrapAnywhere: Bool
    public let folds: FoldMap
    public let visibleLines: [VisibleLineMetrics]
    public let visualRows: [VisualRow]
    public let totalHeight: Float
    public var lineCount: Int { lineStarts.count }
    public var visibleLineCount: Int { visibleLines.count }
    public var visualRowCount: Int { visualRows.count }

    private let lineStarts: [Int]
    private let lineEnds: [Int]
    private let concealed: FoldByteMap
    private let display: String
    private let style: TextStyle
    private let measurer: SnapshotMeasurer

    public static func build(_ source: String, folds: [FoldRange] = [], options: CodeLayoutOptions) -> Self {
        let starts = CodeSource.lineStarts(source, options.lineStarts)
        return build(source, starts: starts, folds: FoldMap(starts.count, folds), options: options)
    }

    static func build(_ source: String, starts: [Int], folds: FoldMap, options: CodeLayoutOptions) -> Self {
        let first = max(1, options.firstLine)
        let padding = options.padY.isFinite ? max(0, options.padY) : 0
        let px = options.style.resolvedLineHeight
        let lineHeight = px.isFinite && px > 0 ? px : 1
        let width = options.wrapWidth.flatMap { $0 > 0 && $0.isFinite ? $0 : nil }
        let ends = starts.indices.map { CodeSource.lineEnd(source, starts, $0) }
        let concealed = FoldByteMap.fromConcealed(source, folds.concealedByteRanges(source, resolved: starts))
        let visible = folds.visibleSourceLines()
        var metrics: [VisibleLineMetrics] = []
        var rows: [VisualRow] = []
        metrics.reserveCapacity(visible.count)
        rows.reserveCapacity(visible.count)

        let display = concealed.displayText(source)
        let measurer = SnapshotMeasurer(TextMeasure.activeMeasurer())
        var fragments = Array(repeating: [MeasuredLineMetrics](), count: visible.count)
        if !display.isEmpty && !visible.isEmpty {
            let displayStarts = visible.map { concealed.sourceToDisplayByte(starts[$0]) }
            let layout = RichLayoutOptions(wrapAnywhere: width != nil && options.wrapAnywhere, direction: .ltr)
            let measured = TextMeasure.measureLineMetricsWith(
                display, style: options.style, maxWidth: width, options: layout
            )
            let length = display.utf8.count
            let trailing = display.utf8.last == 10 && displayStarts[visible.count - 1] < length
            var index = 0
            for line in measured {
                let start = min(line.range.lowerBound, length)
                let end = max(start, min(line.range.upperBound, length))
                if trailing && start == length && line.range.isEmpty { continue }
                while index + 1 < displayStarts.count && displayStarts[index + 1] <= start { index += 1 }
                let lo = CodeSource.floorByte(source, concealed.displayToSourceByte(start))
                let hi = CodeSource.floorByte(source, concealed.displayToSourceByte(end))
                fragments[index].append(.init(
                    range: lo..<max(lo, hi), baseline: line.baseline,
                    blockMin: line.blockMin, blockMax: line.blockMax
                ))
            }
        }

        var previous: Float = 0
        var bottom: Float = 0
        for (index, line) in visible.enumerated() {
            let base = rows.count
            let measured = fragments[index]
            let count = max(1, measured.count)
            for sub in 0..<count {
                let fragment = measured.isEmpty ? nil : measured[sub]
                let range = fragment?.range ?? starts[line]..<ends[line]
                let minY = fragment?.blockMin ?? bottom
                let rawY = minY.isFinite ? max(minY, 0) : bottom
                let y = max(previous, rawY)
                let h = (fragment?.blockMax ?? .nan) - rawY
                let height = h.isFinite && h > 0 ? h : lineHeight
                rows.append(.init(
                    visualRow: rows.count, sourceLine: line, subRow: sub,
                    byteStart: range.lowerBound, byteEnd: range.upperBound, y: y, height: height
                ))
                previous = y
                bottom = max(bottom, y + height)
            }
            let head = rows[base], tail = rows[rows.count - 1]
            metrics.append(.init(
                sourceLine: line, lineNumber: min(Int.max - line, first) + line,
                firstVisualRow: base, visualRowCount: count, byteStart: starts[line],
                y: head.y, height: max(0, tail.y + tail.height - head.y), fold: folds.foldAt(line)
            ))
        }
        return Self(
            sourceLen: source.utf8.count, firstLine: first, padY: padding, lineHeight: lineHeight,
            wrapWidth: width, wrapAnywhere: options.wrapAnywhere, folds: folds,
            visibleLines: metrics, visualRows: rows, totalHeight: bottom,
            lineStarts: starts, lineEnds: ends, concealed: concealed, display: display,
            style: options.style, measurer: measurer
        )
    }

    public func visibleLine(_ index: Int) -> VisibleLineMetrics? {
        visibleLines.indices.contains(index) ? visibleLines[index] : nil
    }
    public func visibleLineForSource(_ sourceLine: Int) -> VisibleLineMetrics? {
        visibleLine(folds.sourceToVisibleLine(sourceLine))
    }

    public func byteToLineCol(_ byte: Int) -> (line: Int, col: Int) {
        if lineStarts.isEmpty { return (0, 0) }
        let offset = min(sourceLen, max(0, byte))
        let line = max(0, CodeSource.partition(lineStarts.count) { lineStarts[$0] <= offset } - 1)
        return (line, max(0, offset - lineStarts[line]))
    }
    public func lineColToByte(_ line: Int, _ col: Int) -> Int {
        if lineStarts.isEmpty { return 0 }
        let index = min(max(0, line), lineStarts.count - 1)
        let start = lineStarts[index]
        return start + min(max(0, col), lineEnds[index] - start)
    }
    public func sourceByteToDisplay(_ byte: Int) -> Int { concealed.sourceToDisplayByte(byte) }
    public func displayByteToSource(_ byte: Int) -> Int { concealed.displayToSourceByte(byte) }

    public func visualRowAtY(_ textY: Float) -> VisualRow? {
        guard let first = visualRows.first, textY.isFinite, textY > first.y else { return visualRows.first }
        let next = CodeSource.partition(visualRows.count) { visualRows[$0].y <= textY }
        return visualRows[max(0, next - 1)]
    }
    public func visualRowForByte(_ byte: Int) -> VisualRow? {
        let sourceLine = byteToLineCol(byte).line
        guard let metrics = visibleLineForSource(sourceLine) else { return nil }
        let start = metrics.firstVisualRow
        if folds.isLineHidden(sourceLine) { return visualRows[start] }
        let next = CodeSource.partition(metrics.visualRowCount) { visualRows[start + $0].byteStart <= byte }
        return visualRows[start + max(0, next - 1)]
    }
    public func visualRowForLineCol(_ line: Int, _ col: Int) -> VisualRow? {
        visualRowForByte(lineColToByte(line, col))
    }
    /// Text-local position at the start of a UTF-8 scalar. Hidden lines resolve
    /// to the left edge of the folded header, and wrapped lines restart at x = 0.
    public func positionForByte(_ byte: Int) -> Vec2 {
        let offset = min(sourceLen, max(0, byte))
        guard let row = visualRowForByte(offset) else { return .zero }
        guard !folds.isLineHidden(byteToLineCol(offset).line) else { return Vec2(0, row.y) }
        let start = CodeSource.floorByte(display, sourceByteToDisplay(row.byteStart))
        let end = max(start, CodeSource.floorByte(display, sourceByteToDisplay(row.byteEnd)))
        let target = sourceByteToDisplay(min(row.byteEnd, max(row.byteStart, offset)))
        let scalar = max(start, CodeSource.floorByte(display, min(end, target)))
        guard scalar > start else { return Vec2(0, row.y) }
        let bytes = display.utf8
        let lo = bytes.index(bytes.startIndex, offsetBy: start)
        let hi = bytes.index(bytes.startIndex, offsetBy: end)
        let text = String(decoding: bytes[lo..<hi], as: UTF8.self)
        let x = TextMeasure.measureByteXWithMeasurer(
            text, byte: scalar - start, style: style, options: .init(direction: .ltr),
            measurer: measurer.provider
        )
        return Vec2(x.isFinite ? max(0, x) : 0, row.y)
    }
    public func positionForLineCol(_ line: Int, _ col: Int) -> Vec2 {
        positionForByte(lineColToByte(line, col))
    }
    public func xForByte(_ byte: Int) -> Float { positionForByte(byte).x }
    public func xForLineCol(_ line: Int, _ col: Int) -> Float { positionForLineCol(line, col).x }
    public func yForByte(_ byte: Int) -> Float { visualRowForByte(byte)?.y ?? 0 }
    public func yForLineCol(_ line: Int, _ col: Int) -> Float { visualRowForLineCol(line, col)?.y ?? 0 }

    public func anchorForByte(_ byte: Int, pixelOffset: Float = 0) -> SourceAnchor {
        let offset = min(sourceLen, max(0, byte))
        let (line, col) = byteToLineCol(offset)
        return .init(line: line, col: col, byte: offset, pixelOffset: pixelOffset.isFinite ? pixelOffset : 0)
    }
    public func anchorForLineCol(_ line: Int, _ col: Int, pixelOffset: Float = 0) -> SourceAnchor {
        anchorForByte(lineColToByte(line, col), pixelOffset: pixelOffset)
    }
    public func anchorAtScrollY(_ scrollY: Float) -> SourceAnchor {
        let y = scrollY.isFinite ? max(0, scrollY) : 0
        guard let row = visualRowAtY(y - padY) else { return .init(line: 0, pixelOffset: padY - y) }
        let offset = max(padY + row.y - y, -row.height * 0.999)
        let col = max(0, row.byteStart - lineStarts[row.sourceLine])
        return .init(line: row.sourceLine, col: col, byte: row.byteStart, pixelOffset: offset)
    }
    public func anchorAtTextY(_ textY: Float) -> SourceAnchor {
        anchorAtScrollY((textY.isFinite ? max(0, textY) : 0) + padY)
    }
    private func y(for anchor: SourceAnchor, padding: Float) -> Float {
        guard let row = visualRowForLineCol(anchor.line, anchor.col) else { return 0 }
        let offset = anchor.pixelOffset.isFinite ? max(-row.height * 0.999, anchor.pixelOffset) : 0
        return max(0, padding + row.y - offset)
    }
    public func scrollYForAnchor(_ anchor: SourceAnchor) -> Float { y(for: anchor, padding: padY) }
    public func textYForAnchor(_ anchor: SourceAnchor) -> Float { y(for: anchor, padding: 0) }
}

/// Share a handle between a code surface and its scroll controls. Wrapping starts with an
/// estimated width and settles after the text node reports its measured bounds.
public final class CodeLayoutHandle {
    public private(set) var snapshot: CodeLayoutSnapshot?
    public private(set) var isWrapSettled = false
    public private(set) var textRect: [Float]?
    public private(set) var scrollOffset = Vec2.zero
    public init() {}

    func publishSnapshot(_ snapshot: CodeLayoutSnapshot, wrapSettled: Bool) {
        self.snapshot = snapshot
        isWrapSettled = wrapSettled
    }
    func recordTextRect(_ rect: [Float], wrapSettled: Bool) {
        textRect = rect
        isWrapSettled = wrapSettled
    }
    public func setScrollOffset(_ offset: Vec2) {
        scrollOffset = Vec2(offset.x.isFinite ? max(0, offset.x) : 0, offset.y.isFinite ? max(0, offset.y) : 0)
    }
    public func readAnchor() -> SourceAnchor? { readAnchorAt(scrollOffset.y) }
    public func readAnchorAt(_ scrollY: Float) -> SourceAnchor? { snapshot?.anchorAtScrollY(scrollY) }
    public func scrollYForAnchor(_ anchor: SourceAnchor) -> Float? { snapshot?.scrollYForAnchor(anchor) }
    @discardableResult
    public func scrollToAnchor(_ tx: inout Tx, scrollKey: String, anchor: SourceAnchor) -> Float? {
        guard let y = scrollYForAnchor(anchor) else { return nil }
        tx.scrollToInstant(scrollKey, x: scrollOffset.x, y: y)
        scrollOffset.y = y
        return y
    }
    @discardableResult
    public func glideToAnchor(_ tx: inout Tx, scrollKey: String, anchor: SourceAnchor) -> Float? {
        guard let y = scrollYForAnchor(anchor) else { return nil }
        tx.scrollToY(scrollKey, y)
        return y
    }
    public func positionForByte(_ byte: Int) -> Vec2? { snapshot?.positionForByte(byte) }
    public func positionForLineCol(_ line: Int, _ col: Int) -> Vec2? { snapshot?.positionForLineCol(line, col) }
    public func xForByte(_ byte: Int) -> Float? { snapshot?.xForByte(byte) }
    public func xForLineCol(_ line: Int, _ col: Int) -> Float? { snapshot?.xForLineCol(line, col) }
    public func yForByte(_ byte: Int) -> Float? { snapshot?.yForByte(byte) }
    public func yForLineCol(_ line: Int, _ col: Int) -> Float? { snapshot?.yForLineCol(line, col) }
    public func visualRowAtY(_ y: Float) -> VisualRow? { snapshot?.visualRowAtY(y) }
    public func visualRowForByte(_ byte: Int) -> VisualRow? { snapshot?.visualRowForByte(byte) }
    public func visualRowForLineCol(_ line: Int, _ col: Int) -> VisualRow? { snapshot?.visualRowForLineCol(line, col) }
}
#endif
