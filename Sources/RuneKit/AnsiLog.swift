#if !RuneKitCoreOnly || RuneKitAnsiLog
import Rune

public struct AnsiRun: Sendable, Hashable {
    public var start: Int
    public var end: Int
    public var style: AnsiStyle
    public init(start: Int, end: Int, style: AnsiStyle) {
        self.start = start
        self.end = end
        self.style = style
    }
}

public struct AnsiMatch: Sendable, Hashable {
    public var line: Int
    public var range: Range<Int>
    public init(line: Int, range: Range<Int>) { self.line = line; self.range = range }
}

public struct AnsiLine: Sendable, Equatable {
    /// Zero-based identity that stays fixed as earlier rows are evicted.
    public let seq: UInt64
    public var lineNumber: UInt64 { seq == .max ? .max : seq + 1 }
    public private(set) var revision: UInt64 = 0
    public private(set) var text = ""
    public private(set) var runs: [AnsiRun] = []
    public var isEmpty: Bool { text.isEmpty }
    public var isPlain: Bool { runs.isEmpty }
    var rowKey: String { "l-\(seq)" }

    fileprivate init(seq: UInt64) { self.seq = seq }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.seq == rhs.seq && lhs.revision == rhs.revision && lhs.text.utf8.elementsEqual(rhs.text.utf8) && lhs.runs == rhs.runs
    }

    public func resolve(_ palette: AnsiPalette) -> AnsiResolved {
        resolveWithBold(palette, boldWeight: AnsiPalette.defaultBoldWeight)
    }
    public func resolveSpans(_ palette: AnsiPalette) -> [RichSpan] { resolve(palette).spans }
    public func resolveWithBold(_ palette: AnsiPalette, boldWeight: Float) -> AnsiResolved {
        var resolved = AnsiResolved()
        resolved.spans.reserveCapacity(runs.count)
        for run in runs { palette.append(run, offset: 0, weight: boldWeight, to: &resolved) }
        return resolved
    }

    fileprivate mutating func append(_ slice: String, style: AnsiStyle) {
        let start = text.utf8.count
        text.append(slice)
        let end = text.utf8.count
        if !style.isDefault, start < end {
            if let last = runs.last, last.end == start, last.style == style {
                runs[runs.count - 1].end = end
            } else {
                runs.append(.init(start: start, end: end, style: style))
            }
        }
        revision &+= 1
    }

    fileprivate mutating func clearContents() {
        guard !text.isEmpty || !runs.isEmpty else { return }
        text.removeAll(keepingCapacity: true)
        runs.removeAll(keepingCapacity: true)
        revision &+= 1
    }
}

private func advancedSequence(_ value: UInt64, by count: UInt64 = 1) -> UInt64 {
    min(value, UInt64.max - count) + count
}

/// The oldest slot is reused in place when a bounded buffer fills. An append
/// that does not displace any rows leaves the virtual-list structure intact.
struct AnsiLogBuffer: Sendable {
    private var rows: [AnsiLine] = []
    private var first = 0
    private var lineOpen = false
    private(set) var maxLines: Int?
    private(set) var total: UInt64 = 0
    private(set) var evicted: UInt64 = 0
    private(set) var trailingNewline = false
    private(set) var structureVersion: UInt64 = 0
    private(set) var revision: UInt64 = 0

    init(maxLines: Int?) { self.maxLines = maxLines.map { max(0, $0) } }
    var count: Int { rows.count }
    subscript(index: Int) -> AnsiLine {
        precondition(index >= 0 && index < count)
        let p = first + index
        return rows[p >= count ? p - count : p]
    }
    private var last: Int { first == 0 ? rows.count - 1 : first - 1 }

    private mutating func pushNewLine() {
        let seq = total
        total = advancedSequence(total)
        if let maxLines, count == maxLines {
            evicted = advancedSequence(evicted)
            guard maxLines > 0 else { return }
            rows[first] = AnsiLine(seq: seq)
            first = first + 1 == count ? 0 : first + 1
            structureVersion &+= 1
        } else {
            rows.append(AnsiLine(seq: seq))
        }
    }

    mutating func appendText(_ text: String, style: AnsiStyle) {
        trailingNewline = false
        if !lineOpen { lineOpen = true; pushNewLine() }
        if !rows.isEmpty { rows[last].append(text, style: style) }
        revision &+= 1
    }
    mutating func newline() {
        if lineOpen { lineOpen = false }
        else { pushNewLine() }
        trailingNewline = true
        revision &+= 1
    }
    mutating func clearOpenLine() {
        guard lineOpen, !rows.isEmpty else { return }
        rows[last].clearContents()
        revision &+= 1
    }
    mutating func setMaxLines(_ cap: Int?) {
        let cap = cap.map { max(0, $0) }
        guard cap != maxLines else { return }
        let dropped = max(0, count - (cap ?? count))
        if first != 0 || dropped > 0 {
            rows = (dropped..<count).map { self[$0] }
            first = 0
        }
        maxLines = cap
        if dropped > 0 {
            evicted = advancedSequence(evicted, by: UInt64(dropped))
            structureVersion &+= 1
            revision &+= 1
        }
    }
    mutating func clear() {
        guard !rows.isEmpty || lineOpen || trailingNewline || evicted != 0 || total != 0 else { return }
        rows.removeAll(keepingCapacity: true)
        first = 0
        total = 0
        evicted = 0
        lineOpen = false
        trailingNewline = false
        structureVersion &+= 1
        revision &+= 1
    }
}

/// A streaming log, independent of terminal dimensions. The line collection
/// supports random access and copy-on-write snapshots for virtualized views.
public struct AnsiLog: RandomAccessCollection, Sendable {
    public static let defaultMaxEscapeBytes = 4_096
    private var buffer: AnsiLogBuffer
    private var parser = AnsiStreamParser()

    public init(maxLines: Int? = nil) { buffer = AnsiLogBuffer(maxLines: maxLines) }
    public init(_ input: String) { self.init(); push(input); finish() }
    public static func withMaxLines(_ cap: Int) -> Self { .init(maxLines: cap) }
    public static func parse(_ input: String) -> Self { .init(input) }
    public static func parseBytes<Bytes: Collection>(_ bytes: Bytes) -> Self where Bytes.Element == UInt8 {
        var log = Self()
        log.pushBytes(bytes)
        log.finish()
        return log
    }

    public func overwriteCR(_ enabled: Bool) -> Self {
        var log = self
        log.setOverwriteCR(enabled)
        return log
    }
    public mutating func setOverwriteCR(_ enabled: Bool) { parser.overwriteCR = enabled }
    public func maxEscapeBytes(_ maximum: Int) -> Self {
        var log = self
        log.parser.maximum = Swift.max(2, maximum)
        return log
    }
    public mutating func setMaxLines(_ cap: Int?) { buffer.setMaxLines(cap) }
    public var maxLines: Int? { buffer.maxLines }

    public mutating func push(_ chunk: String) {
        if !chunk.isEmpty { parser.push(chunk, buffer: &buffer) }
    }
    public mutating func pushBytes<Bytes: Collection>(_ bytes: Bytes) where Bytes.Element == UInt8 {
        guard !bytes.isEmpty else { return }
        if bytes.withContiguousStorageIfAvailable({ bytes in
            parser.pushBytes(bytes, buffer: &buffer)
        }) == nil {
            Array(bytes).withUnsafeBufferPointer { parser.pushBytes($0, buffer: &buffer) }
        }
    }
    public mutating func finish() { parser.finish(buffer: &buffer) }
    public mutating func clear() { buffer.clear(); parser.reset() }
    public mutating func resetStyle() { parser.style = AnsiStyle() }
    public var activeStyle: AnsiStyle { parser.style }
    public var hasPendingEscape: Bool { parser.hasPending }
    public var pendingEscapeBytes: Int { parser.pendingCount }
    public var lineCount: Int { buffer.count }
    public var evictedLines: UInt64 { buffer.evicted }
    public var totalLines: UInt64 { buffer.total }
    public var hasTrailingNewline: Bool { buffer.trailingNewline }
    public var structureVersion: UInt64 { buffer.structureVersion }
    public var revision: UInt64 { buffer.revision }
    public var lines: Self { self }
    public var startIndex: Int { 0 }
    public var endIndex: Int { lineCount }
    public subscript(index: Int) -> AnsiLine { buffer[index] }
    public func line(_ index: Int) -> AnsiLine? { indices.contains(index) ? self[index] : nil }
    public func rowKey(_ index: Int) -> String? { line(index)?.rowKey }

    private var estimatedBytes: Int { reduce(count) { $0 + $1.text.utf8.count } }
    public func plainText() -> String {
        var text = ""
        text.reserveCapacity(estimatedBytes)
        for (index, line) in enumerated() {
            if index > 0 { text.append("\n") }
            text.append(line.text)
        }
        if hasTrailingNewline && !isEmpty { text.append("\n") }
        return text
    }
    public func resolve(_ palette: AnsiPalette) -> (String, AnsiResolved) {
        resolveWithBold(palette, boldWeight: AnsiPalette.defaultBoldWeight)
    }
    public func resolveWithBold(_ palette: AnsiPalette, boldWeight: Float) -> (String, AnsiResolved) {
        var text = ""
        var result = AnsiResolved()
        text.reserveCapacity(estimatedBytes)
        for (index, line) in enumerated() {
            if index > 0 { text.append("\n") }
            let offset = text.utf8.count
            text.append(line.text)
            for run in line.runs { palette.append(run, offset: offset, weight: boldWeight, to: &result) }
        }
        if hasTrailingNewline && !isEmpty { text.append("\n") }
        return (text, result)
    }

    /// Endpoints inside a UTF-8 scalar round down. The virtual selection
    /// includes all intervening lines, even those that have never mounted.
    public func sliceLines(startLine: Int, startByte: Int, endLine: Int, endByte: Int) -> String? {
        guard startLine >= 0, startLine <= endLine, endLine < lineCount, startByte >= 0, endByte >= 0 else { return nil }
        func boundary(_ offset: Int, in text: String) -> Int {
            let bytes = text.utf8
            guard offset < bytes.count else { return bytes.count }
            var i = offset
            while i > 0 && bytes[bytes.index(bytes.startIndex, offsetBy: i)] & 0xC0 == 0x80 { i -= 1 }
            return i
        }
        let first = self[startLine].text, last = self[endLine].text
        let a = boundary(startByte, in: first), b = boundary(endByte, in: last)
        if startLine == endLine {
            guard a <= b else { return nil }
            return String(decoding: first.utf8.dropFirst(a).prefix(b - a), as: UTF8.self)
        }
        var result = String(decoding: first.utf8.dropFirst(a), as: UTF8.self)
        for i in (startLine + 1)..<endLine {
            result.append("\n")
            result.append(self[i].text)
        }
        result.append("\n")
        result.append(String(decoding: last.utf8.prefix(b), as: UTF8.self))
        return result
    }
    public func copyVirtualRange(_ range: VirtualDocumentCopyRange) -> String? {
        sliceLines(startLine: range.start.rowIndex, startByte: range.start.byteOffset,
                   endLine: range.end.rowIndex, endByte: range.end.byteOffset)
    }
    public func findMatches(_ query: String, caseSensitive: Bool = false) -> [AnsiMatch] {
        guard !query.isEmpty else { return [] }
        let fold = SearchFold()
        var matches: [AnsiMatch] = []
        for (lineIndex, line) in enumerated() {
            for range in Self.findInLine(line.text, query, caseSensitive: caseSensitive, fold: fold) {
                matches.append(.init(line: lineIndex, range: range))
            }
        }
        return matches
    }
    static func findInLine(_ text: String, _ query: String, caseSensitive: Bool, fold: SearchFold) -> [Range<Int>] {
        if caseSensitive { return Headless.findSourceRanges(text, query, caseSensitive: true) }
        return fold.findByteRanges(text, query: query)
    }
}
#endif
