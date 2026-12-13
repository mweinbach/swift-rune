import Rune

enum MarkdownTailScope: Equatable { case paragraph, line, cell }

enum MarkdownParseTail: Equatable {
    case none, code
    case inline(Int, MarkdownTailScope)
}

/// The block parser can visit the source without building its inline trees.
/// Beyond the depth where layout falls back to flattened blocks it instead
/// returns a fully parsed document, which the streaming branch can reuse.
struct MarkdownTailProbe {
    typealias Parsed = (MarkdownParsedDoc, MarkdownParseTail, Bool)
    typealias Parse = (String, MarkdownDialect) -> Parsed

    let tail: MarkdownParseTail
    let hasReferences: Bool
    let columns: Int
    let prepared: MarkdownParsedDoc?

    init(_ parsed: Parsed) {
        let (doc, tail, references) = parsed
        self.tail = tail
        hasReferences = references
        columns = MarkdownTailStream.tableColumns(in: doc)
        prepared = doc
    }

    init(_ tail: MarkdownParseTail, hasReferences: Bool, columns: Int) {
        self.tail = tail
        self.hasReferences = hasReferences
        self.columns = columns
        prepared = nil
    }

    static func mayNeedPatch(_ source: String) -> Bool {
        let bytes = source.utf8
        var end = bytes.endIndex
        if bytes.last == 10 { end = bytes.index(before: end) }
        let line = bytes[..<end].lastIndex(of: 10).map { bytes.index(after: $0) } ?? bytes.startIndex
        if line < end, source[line..<end].drop(while: \.isWhitespace).first == "|" { return true }
        return bytes.contains {
            switch $0 {
            case 96, 33, 91, 42, 95, 126: true
            default: false
            }
        }
    }

    /// Count the pending header without allocating cells, maps or styles.
    /// A pipe escaped with a backslash never starts a new column.
    static func pendingTableColumns(_ source: Substring) -> Int {
        var body = source
        while let last = body.last, last.isWhitespace { body.removeLast() }
        guard !body.isEmpty else { return 0 }
        let lines = body.split(maxSplits: 2, omittingEmptySubsequences: false) { $0 == "\n" || $0 == "\r\n" }
        guard lines.count <= 2, let first = lines.first else { return 0 }
        let head = first.drop(while: \.isWhitespace)
        guard head.first == "|" else { return 0 }
        if lines.count == 2 {
            let delim = lines[1].drop(while: \.isWhitespace)
            guard delim.first == "|", delim.utf8.allSatisfy({ $0 == 124 || $0 == 58 || $0 == 45 || $0 == 32 }) else {
                return 0
            }
        }
        let limit = MarkdownParser.maxTableColumns
        var count = 1
        var afterPipe = false
        var escaped = false
        for c in head.dropFirst().unicodeScalars {
            if c == "|" && !escaped {
                guard count <= limit else { break }
                count += 1
                afterPipe = true
            } else if !c.properties.isWhitespace {
                afterPipe = false
            }
            escaped = c == "\\"
        }
        if afterPipe { count -= 1 }
        return count < 2 ? 0 : min(limit, count)
    }
}

/// Reuse one contiguous join buffer for small synthetic closures. Nested
/// parses and oversized inputs use independent, short-lived storage.
final class MarkdownStreamScratch {
    static let limit = 64 * 1024
    static var shared: MarkdownStreamScratch {
        runeExecutionLocal(forKey: "rune.kit.markdown.streamScratch", create: MarkdownStreamScratch.init)
    }

    private var text = ""
    private var busy = false
    private(set) var reserved = 0

    func withJoined<R>(_ a: String, _ b: String, _ body: (String) -> R) -> R {
        let bytes = a.utf8.count + b.utf8.count
        guard !busy && bytes <= Self.limit else { return body(a + b) }
        busy = true
        defer {
            text.removeAll(keepingCapacity: true)
            busy = false
        }
        if bytes > reserved {
            reserved = min(Self.limit, max(bytes, reserved * 2))
            text.reserveCapacity(reserved)
        }
        text.append(a)
        text.append(b)
        return body(text)
    }
}
