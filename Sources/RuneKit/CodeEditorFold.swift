#if !RuneKitCoreOnly || RuneKitCodeEditor
import Rune

/// Width reserved in the gutter for disclosure buttons.
public let foldLaneWidth: Float = 16

/// UTF-8 byte starts of logical source lines, including the empty line after a final LF.
public func sourceLineStarts(_ source: String) -> [Int] {
    var starts = [0]
    for (index, byte) in source.utf8.enumerated() where byte == 0x0A { starts.append(index + 1) }
    return starts
}

internal enum CodeSource {
    static func floorByte(_ source: String, _ byte: Int) -> Int {
        let bytes = source.utf8
        var offset = min(max(0, byte), bytes.count)
        if offset == bytes.count { return offset }
        while offset > 0 && bytes[bytes.index(bytes.startIndex, offsetBy: offset)] & 0xC0 == 0x80 {
            offset -= 1
        }
        return offset
    }

    /// Offset tables can come from a viewport slice of a larger document.
    static func lineStarts(_ source: String, _ explicit: [Int]?) -> [Int] {
        guard let explicit, let base = explicit.first else { return sourceLineStarts(source) }
        var previous = 0
        return explicit.map { offset in
            let (local, overflow) = offset.subtractingReportingOverflow(base)
            let clamped = overflow ? (offset > base ? Int.max : 0) : max(0, local)
            previous = max(previous, floorByte(source, clamped))
            return previous
        }
    }

    static func lineEnd(_ source: String, _ starts: [Int], _ line: Int) -> Int {
        if starts.isEmpty { return 0 }
        let index = min(max(0, line), starts.count - 1)
        let bytes = source.utf8
        let start = min(starts[index], bytes.count)
        var end = index + 1 < starts.count ? min(starts[index + 1], bytes.count) : bytes.count
        if end > start && bytes[bytes.index(bytes.startIndex, offsetBy: end - 1)] == 0x0A {
            end -= 1
            if end > start && bytes[bytes.index(bytes.startIndex, offsetBy: end - 1)] == 0x0D {
                end -= 1
            }
        }
        return floorByte(source, end)
    }

    static func strip(_ source: String, _ concealed: [Range<Int>]) -> String {
        guard !concealed.isEmpty else { return source }
        let bytes = source.utf8
        var stripped: [UInt8] = []
        stripped.reserveCapacity(max(0, bytes.count - concealed.reduce(0) { $0 + $1.count }))
        var cursor = bytes.startIndex
        for range in concealed {
            let start = bytes.index(bytes.startIndex, offsetBy: floorByte(source, range.lowerBound))
            let end = bytes.index(bytes.startIndex, offsetBy: floorByte(source, range.upperBound))
            if cursor < start { stripped.append(contentsOf: bytes[cursor..<start]) }
            cursor = max(cursor, end)
        }
        stripped.append(contentsOf: bytes[cursor...])
        return String(decoding: stripped, as: UTF8.self)
    }

    /// Find the first element that fails a monotonically decreasing predicate.
    static func partition(_ count: Int, _ before: (Int) -> Bool) -> Int {
        var lo = 0, hi = count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if before(mid) { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

}

/// A zero-based inclusive line interval. A collapsed fold keeps only its header visible.
public struct FoldRange: Hashable, Sendable {
    public var startLine: Int
    public var endLine: Int
    public var collapsed: Bool

    public init(startLine: Int, endLine: Int, collapsed: Bool = false) {
        self.startLine = startLine
        self.endLine = endLine
        self.collapsed = collapsed
    }
    public init(_ startLine: Int, _ endLine: Int, collapsed: Bool = false) {
        self.init(startLine: startLine, endLine: endLine, collapsed: collapsed)
    }
    public static func expanded(_ start: Int, _ end: Int) -> Self { .init(start, end) }
    public static func collapsed(_ start: Int, _ end: Int) -> Self { .init(start, end, collapsed: true) }
    public var hiddenLineCount: Int { collapsed ? max(0, max(0, endLine) - max(0, startLine)) : 0 }
    public func containsBodyLine(_ line: Int) -> Bool { line > startLine && line <= endLine }
    public func toggled() -> Self { Self(startLine, endLine, collapsed: !collapsed) }
}

@discardableResult
public func toggleFold(_ ranges: inout [FoldRange], startLine: Int) -> Bool {
    var changed = false
    for index in ranges.indices where ranges[index].startLine == startLine {
        ranges[index].collapsed.toggle()
        changed = true
    }
    return changed
}

/// A normalized fold index. Nested fold states survive an enclosing collapse and expansion.
/// Multiple headers on one line resolve to the longest interval, with a collapsed tie winning.
public struct FoldMap: Equatable, Sendable {
    public let lineCount: Int
    public private(set) var ranges: [FoldRange]
    public private(set) var hiddenIntervals: [Range<Int>] = []
    private var removed: [Int] = []

    public init(lineCount: Int, ranges raw: [FoldRange] = []) {
        self.lineCount = max(0, lineCount)
        let last = self.lineCount - 1
        var sorted: [FoldRange] = []
        for var item in raw where item.startLine >= 0 && item.startLine < last && item.endLine > item.startLine {
            item.endLine = min(item.endLine, last)
            sorted.append(item)
        }
        sorted.sort {
            if $0.startLine != $1.startLine { return $0.startLine < $1.startLine }
            if $0.endLine != $1.endLine { return $0.endLine > $1.endLine }
            return $0.collapsed && !$1.collapsed
        }
        ranges = []
        for range in sorted where ranges.last?.startLine != range.startLine { ranges.append(range) }
        rebuildHidden()
    }
    public init(_ lineCount: Int, _ ranges: [FoldRange]) { self.init(lineCount: lineCount, ranges: ranges) }
    public static func empty(_ lineCount: Int) -> Self { .init(lineCount: lineCount) }
    public var hasFolds: Bool { !ranges.isEmpty }
    public var hasCollapsed: Bool { !hiddenIntervals.isEmpty }
    public var hiddenLineCount: Int { removed.last ?? 0 }
    public var visibleLineCount: Int { lineCount - hiddenLineCount }

    private mutating func rebuildHidden() {
        hiddenIntervals.removeAll(keepingCapacity: true)
        for item in ranges where item.collapsed {
            let start = item.startLine + 1
            let end = item.endLine + 1
            if let last = hiddenIntervals.last, start <= last.upperBound {
                if end > last.upperBound { hiddenIntervals[hiddenIntervals.count - 1] = last.lowerBound..<end }
            } else {
                hiddenIntervals.append(start..<end)
            }
        }
        var count = 0
        removed = hiddenIntervals.map { count += $0.count; return count }
    }

    private func index(of line: Int) -> Int? {
        let i = CodeSource.partition(ranges.count) { ranges[$0].startLine < line }
        return i < ranges.count && ranges[i].startLine == line ? i : nil
    }
    public func foldAt(_ startLine: Int) -> FoldRange? { index(of: startLine).map { ranges[$0] } }
    public func isCollapsed(_ startLine: Int) -> Bool { foldAt(startLine)?.collapsed == true }
    public func isLineHidden(_ sourceLine: Int) -> Bool {
        let i = CodeSource.partition(hiddenIntervals.count) { hiddenIntervals[$0].upperBound <= sourceLine }
        return i < hiddenIntervals.count && sourceLine >= hiddenIntervals[i].lowerBound
    }
    @discardableResult
    public mutating func toggle(_ startLine: Int) -> Bool { setCollapsed(startLine, !isCollapsed(startLine)) }
    @discardableResult
    public mutating func setCollapsed(_ startLine: Int, _ collapsed: Bool) -> Bool {
        guard let i = index(of: startLine), ranges[i].collapsed != collapsed else { return false }
        ranges[i].collapsed = collapsed
        rebuildHidden()
        return true
    }
    public mutating func collapseAll() { setAll(true) }
    public mutating func expandAll() { setAll(false) }
    private mutating func setAll(_ collapsed: Bool) {
        for i in ranges.indices { ranges[i].collapsed = collapsed }
        rebuildHidden()
    }

    public func sourceToVisibleLine(_ sourceLine: Int) -> Int {
        let line = max(0, min(sourceLine, lineCount - 1))
        let i = CodeSource.partition(hiddenIntervals.count) { hiddenIntervals[$0].upperBound <= line }
        let header = i < hiddenIntervals.count ? min(line, hiddenIntervals[i].lowerBound - 1) : line
        return header - (i == 0 ? 0 : removed[i - 1])
    }

    public func visibleToSourceLine(_ visibleLine: Int) -> Int {
        let line = max(0, min(visibleLine, visibleLineCount - 1))
        let i = CodeSource.partition(hiddenIntervals.count) { idx in
            hiddenIntervals[idx].lowerBound - (idx == 0 ? 0 : removed[idx - 1]) <= line
        }
        return line + (i == 0 ? 0 : removed[i - 1])
    }

    public func visibleSourceLines() -> [Int] {
        var lines: [Int] = []
        lines.reserveCapacity(visibleLineCount)
        var cursor = 0
        for interval in hiddenIntervals {
            lines.append(contentsOf: cursor..<interval.lowerBound)
            cursor = interval.upperBound
        }
        lines.append(contentsOf: cursor..<lineCount)
        return lines
    }

    public func concealedByteRanges(_ source: String, lineStarts: [Int]? = nil) -> [Range<Int>] {
        guard hasCollapsed && !source.isEmpty else { return [] }
        return concealedByteRanges(source, resolved: CodeSource.lineStarts(source, lineStarts))
    }

    internal func concealedByteRanges(_ source: String, resolved starts: [Int]) -> [Range<Int>] {
        hiddenIntervals.compactMap { range in
            guard range.lowerBound > 0 && range.lowerBound < starts.count else { return nil }
            let start = CodeSource.lineEnd(source, starts, range.lowerBound - 1)
            let end = CodeSource.lineEnd(source, starts, min(range.upperBound, starts.count) - 1)
            return start < end ? start..<end : nil
        }
    }

    public func byteMap(_ source: String, lineStarts: [Int]? = nil) -> FoldByteMap {
        .fromConcealed(source, concealedByteRanges(source, lineStarts: lineStarts))
    }

    public func displayText(_ source: String, lineStarts: [Int]? = nil) -> String {
        guard hasCollapsed else { return source }
        return byteMap(source, lineStarts: lineStarts).displayText(source)
    }
    public func sourceToDisplayByte(_ source: String, lineStarts: [Int]? = nil, byte: Int) -> Int {
        let clamped = CodeSource.floorByte(source, byte)
        guard hasCollapsed else { return clamped }
        return mapSourceToDisplayByte(concealedByteRanges(source, lineStarts: lineStarts), clamped)
    }
    public func displayToSourceByte(_ source: String, lineStarts: [Int]? = nil, displayByte: Int) -> Int {
        guard hasCollapsed else { return CodeSource.floorByte(source, displayByte) }
        let ranges = concealedByteRanges(source, lineStarts: lineStarts)
        return CodeSource.floorByte(source, mapDisplayToSourceByte(ranges, displayByte, source.utf8.count))
    }
}
#endif
