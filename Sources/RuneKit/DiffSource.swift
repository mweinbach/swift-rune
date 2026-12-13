import Foundation

/// A contiguous source and a line index, shared by value across diff snapshots.
/// Unchanged lines outside the patch need no independently allocated strings.
struct DiffSourceLines: RandomAccessCollection, Sendable, Equatable {
    let text: String
    private let spans: [Range<Int>]

    init(_ source: String) {
        var string = source
        string.makeContiguousUTF8()
        let offsets = string.withUTF8 { bytes -> [Range<Int>] in
            var lines: [Range<Int>] = []
            var start = 0
            for i in bytes.indices where bytes[i] == 10 {
                let end = i > start && bytes[i - 1] == 13 ? i - 1 : i
                lines.append(start..<end)
                start = i + 1
            }
            if start < bytes.count {
                let end = bytes.last == 13 ? bytes.count - 1 : bytes.count
                lines.append(start..<end)
            }
            return lines
        }
        text = string
        spans = offsets
    }

    /// The original Swift initializer accepts already split lines, including
    /// empty final entries. Preserve their exact boundaries on round trips.
    init(lines: [String]) {
        text = lines.joined(separator: "\n")
        var position = 0
        spans = lines.map { line in
            let end = position + line.utf8.count
            defer { position = end + 1 }
            return position..<end
        }
    }

    var startIndex: Int { spans.startIndex }
    var endIndex: Int { spans.endIndex }
    var estimatedBytes: Int { text.utf8.count + spans.capacity * MemoryLayout<Range<Int>>.stride }

    subscript(_ index: Int) -> String {
        let span = spans[index]
        let bytes = text.utf8
        let lo = bytes.index(bytes.startIndex, offsetBy: span.lowerBound)
        let hi = bytes.index(lo, offsetBy: span.count)
        return String(decoding: bytes[lo..<hi], as: UTF8.self)
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.spans == rhs.spans && lhs.text.utf8.elementsEqual(rhs.text.utf8)
    }
}

/// Both original files for a source-backed diff. Use the subscript for direct
/// whole-source access with line endings preserved.
public struct DiffSource: Sendable, Equatable {
    var old: DiffSourceLines
    var new: DiffSourceLines

    public var oldLines: [String] {
        get { Array(old) }
        set { old = DiffSourceLines(lines: newValue) }
    }
    public var newLines: [String] {
        get { Array(new) }
        set { new = DiffSourceLines(lines: newValue) }
    }

    public init(oldLines: [String], newLines: [String]) {
        old = DiffSourceLines(lines: oldLines)
        new = DiffSourceLines(lines: newLines)
    }

    public init(old: String, new: String) {
        self.old = DiffSourceLines(old)
        self.new = DiffSourceLines(new)
    }

    public subscript(_ side: DiffSide) -> String { lines(side).text }

    func lines(_ side: DiffSide) -> DiffSourceLines { side == .old ? old : new }

    static func splitLines(_ text: String) -> [String] { Array(DiffSourceLines(text)) }

    func slice(_ side: DiffSide, range: Range<Int>) -> [String] {
        let source = lines(side)
        return Array(source[range.clamped(to: source.indices)])
    }
}

/// Whether the patch retains original sources for context expansion.
public enum DiffBacking: String, Sendable, Codable {
    case patchOnly = "PatchOnly"
    case sourceBacked = "SourceBacked"
}

public extension DiffOptions {
    var contextLines: UInt32 { UInt32(clamping: context) }
    var ignoresEdgeWhitespace: Bool { ignoreEdgeWhitespace }
}

public extension DiffLine {
    func number(_ side: DiffSide) -> UInt32? { lineNumber(for: side) }
}

public extension DiffHunk {
    /// Generate the header from the current ranges after an application edit.
    var unifiedHeader: String {
        var text = ""
        text.reserveCapacity(52 + (section?.utf8.count ?? 0))
        appendUnifiedHeader(to: &text)
        return text
    }

    internal func appendUnifiedHeader(to text: inout String) {
        func field(_ start: Int, _ count: Int) {
            text.write(String(start))
            if count != 1 {
                text.append(",")
                text.write(String(count))
            }
        }
        text.append("@@ -")
        field(oldStart, oldCount)
        text.append(" +")
        field(newStart, newCount)
        text.append(" @@")
        if let section, !section.isEmpty {
            text.append(" ")
            text.append(section)
        }
    }
}

public extension FileDiff {
    var additions: Int { additionsCount }
    var deletions: Int { deletionsCount }
    var backing: DiffBacking { expandable ? .sourceBacked : .patchOnly }
    var sourceBytes: Int {
        guard let source else { return 0 }
        return source.old.estimatedBytes + source.new.estimatedBytes
    }

    /// Remove the original files while retaining the patch and all metadata.
    mutating func stripSources() { source = nil }

    func intoPatchOnly() -> Self {
        var patch = self
        patch.stripSources()
        return patch
    }

    /// The original file, including line endings. A parsed patch has no whole
    /// source until supplied or folded from a full-context hunk. The existing
    /// text(side:) API remains available for reconstructing plain patch text.
    func text(_ side: DiffSide) -> String? { source?[side] }

    func lineText(_ at: DiffLineRef) -> String? {
        guard at.line > 0 else { return nil }
        if let line = sideTextLine(side: at.side, line: at.line) { return line }
        for hunk in hunks {
            if let line = hunk.lines.first(where: { $0.number(at.side) == at.line }) { return line.text }
        }
        return nil
    }

    func newLen() -> UInt32? { source.map { UInt32(clamping: $0.new.count) } }

    var lastLine: UInt32 { max(lastLine(side: .old), lastLine(side: .new)) }

    func forEachLine(includeZeroHunk: Bool = false, _ body: (String) throws -> Void) rethrows {
        guard includeZeroHunk || !hunks.isEmpty else { return }
        for hunk in hunks {
            for line in hunk.lines { try body(line.text) }
        }
        guard let source else { return }
        try source.old.forEach(body)
        try source.new.forEach(body)
    }

    static func between(
        oldPath: String?, newPath: String?, old: String, new: String, context: Int = 3
    ) -> Self {
        betweenWith(oldPath: oldPath, newPath: newPath, old: old, new: new,
                    options: DiffOptions(context: context))
    }

    static func fromTextsWithContext(path: String, old: String, new: String, context: Int) -> Self {
        fromTexts(path: path, old: old, new: new, options: DiffOptions(context: context))
    }
}

/// Swift strings compare by canonical equivalence. Patches distinguish actual
/// UTF-8 bytes, including changes made solely to Unicode normalization.
struct DiffByteKey: Hashable {
    let text: Substring

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.text.utf8.elementsEqual(rhs.text.utf8) }
    func hash(into hasher: inout Hasher) {
        if text.utf8.withContiguousStorageIfAvailable({ bytes in
            hasher.combine(bytes: UnsafeRawBufferPointer(bytes))
        }) == nil {
            Array(text.utf8).withUnsafeBytes { hasher.combine(bytes: $0) }
        }
    }
}
