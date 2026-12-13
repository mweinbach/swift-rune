import Rune

public extension MarkdownTaskBoxState {
    init() { self = .open }
    var isDone: Bool { self == .done }

    static func parseMarker(_ marker: String) -> Self? {
        switch marker {
        case "[ ]": .open
        case "[~]": .active
        case "[x]", "[X]": .done
        default: nil
        }
    }

    func toggle() -> Self { self == .done ? .open : .done }

    func cycle() -> Self {
        switch self {
        case .open: .active
        case .active: .done
        case .done: .open
        }
    }
}

public extension Headless {
    enum MarkdownAlignment: String, Sendable, Codable, Hashable {
        case none = "None", left = "Left", center = "Center", right = "Right"
        public init() { self = .none }
    }

    typealias MarkdownTaskState = MarkdownTaskBoxState

    /// The source index names the opening bracket, in UTF-8 bytes. Reject
    /// stale offsets before replacing the complete three-byte marker.
    static func applyTaskToggle(_ source: String, byteOffset: Int, next: MarkdownTaskState) -> String? {
        guard byteOffset >= 0, byteOffset <= source.utf8.count - 3 else { return nil }
        let bytes = source.utf8
        let start = bytes.index(bytes.startIndex, offsetBy: byteOffset)
        let end = bytes.index(start, offsetBy: 3)
        let marker = String(decoding: bytes[start..<end], as: UTF8.self)
        guard MarkdownTaskState.parseMarker(marker) != nil else { return nil }
        var output = source
        output.replaceSubrange(start..<end, with: next.marker)
        return output
    }

    /// A caller-supplied Markdown tree with source coordinates. Styled RuneKit
    /// documents use a separate packed representation optimized for parsing.
    enum MarkdownInline: Sendable, Equatable {
        case text(text: String, source: Range<Int>)
        case code(text: String, source: Range<Int>)
        case emphasis([Self])
        case strong([Self])
        case strikethrough([Self])
        case link(url: String, title: String? = nil, children: [Self], source: Range<Int>)
        case image(url: String, alt: String, title: String? = nil, source: Range<Int>)
        case inlineMath(tex: String, source: Range<Int>)
        case softBreak
        case hardBreak

        public static func plainText(_ inlines: [Self]) -> String {
            var text = ""
            var stack = Array(inlines.reversed())
            while let node = stack.popLast() {
                switch node {
                case let .text(value, _), let .code(value, _), let .inlineMath(value, _),
                     let .image(_, value, _, _):
                    text.append(value)
                case let .emphasis(children), let .strong(children), let .strikethrough(children),
                     let .link(_, _, children, _):
                    stack.append(contentsOf: children.reversed())
                case .softBreak: text.append(" ")
                case .hardBreak: text.append("\n")
                }
            }
            return text
        }
    }

    struct MarkdownListItem: Sendable, Equatable {
        public var task: (state: MarkdownTaskState, byteOffset: Int)?
        public var blocks: [MarkdownBlock]
        public var source: Range<Int>

        public init(task: (MarkdownTaskState, Int)? = nil, blocks: [MarkdownBlock], source: Range<Int>) {
            self.task = task
            self.blocks = blocks
            self.source = source
        }

        public static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.task?.state == rhs.task?.state && lhs.task?.byteOffset == rhs.task?.byteOffset &&
                lhs.source == rhs.source && lhs.blocks == rhs.blocks
        }
    }

    enum MarkdownBlock: Sendable, Equatable {
        case heading(level: Int, inlines: [MarkdownInline], id: String? = nil, source: Range<Int>)
        case paragraph(inlines: [MarkdownInline], source: Range<Int>)
        case codeBlock(language: String? = nil, code: String, source: Range<Int>)
        case diagramBlock(kind: String, code: String, source: Range<Int>)
        case mathBlock(tex: String, source: Range<Int>)
        case blockQuote(blocks: [Self], source: Range<Int>)
        case list(orderedStart: UInt64? = nil, items: [MarkdownListItem], source: Range<Int>)
        case table(alignments: [MarkdownAlignment], head: [[MarkdownInline]],
                   rows: [[[MarkdownInline]]], source: Range<Int>)
        case thematicBreak(source: Range<Int>)

        public var source: Range<Int> {
            switch self {
            case let .heading(_, _, _, source), let .paragraph(_, source), let .codeBlock(_, _, source),
                 let .diagramBlock(_, _, source), let .mathBlock(_, source), let .blockQuote(_, source),
                 let .list(_, _, source), let .table(_, _, _, source), let .thematicBreak(source): source
            }
        }
    }

    struct MarkdownDocument: Sendable, Equatable, Codable {
        public var blocks: [MarkdownBlock]
        public init(blocks: [MarkdownBlock] = []) { self.blocks = blocks }
        public init(_ blocks: [MarkdownBlock]) { self.blocks = blocks }
    }

    struct MarkdownHighlight: Sendable, Equatable {
        public var key: String
        public var matchIndex: Int
        public var ranges: [Range<Int>]
        public var active: Bool

        public init(key: String, matchIndex: Int, ranges: [Range<Int>], active: Bool) {
            self.key = key
            self.matchIndex = matchIndex
            self.ranges = ranges
            self.active = active
        }
    }

    static func markdownHighlightKey(_ prefix: String, _ matchIndex: Int) -> String {
        "\(prefix)-match-\(matchIndex)"
    }

    /// A match may span several runs or blocks. Clipping preserves the
    /// original document coordinates and the identity of every match.
    struct MarkdownHighlightState: Sendable, Equatable {
        public private(set) var matches: [[Range<Int>]] = []
        public private(set) var activeIndex: Int?
        public init() {}
        public init(matches: [[Range<Int>]]) { setMatches(matches) }

        public mutating func setMatches(_ matches: [[Range<Int>]]) {
            self.matches = matches
            activeIndex = matches.isEmpty ? nil : 0
        }
        public mutating func clear() {
            matches.removeAll(keepingCapacity: true)
            activeIndex = nil
        }
        public var len: Int { matches.count }
        public var count: Int { matches.count }
        public var isEmpty: Bool { matches.isEmpty }
        public mutating func setActive(_ index: Int?) {
            activeIndex = index.flatMap { matches.indices.contains($0) ? $0 : nil }
        }
        @discardableResult
        public mutating func nextMatch() -> Int? {
            activeIndex = isEmpty ? nil : ((activeIndex ?? -1) + 1) % count
            return activeIndex
        }
        @discardableResult
        public mutating func prevMatch() -> Int? {
            guard !isEmpty else { activeIndex = nil; return nil }
            let current = activeIndex ?? 0
            activeIndex = current > 0 ? current - 1 : count - 1
            return activeIndex
        }
        public func activeKey(_ prefix: String) -> String? {
            activeIndex.map { Headless.markdownHighlightKey(prefix, $0) }
        }
        public func blockHighlights(_ prefix: String, _ blockSource: Range<Int>) -> [MarkdownHighlight] {
            guard !blockSource.isEmpty else { return [] }
            var result: [MarkdownHighlight] = []
            for (index, group) in matches.enumerated() {
                let ranges = group.compactMap { range -> Range<Int>? in
                    let start = max(range.lowerBound, blockSource.lowerBound)
                    let end = min(range.upperBound, blockSource.upperBound)
                    return start < end ? start..<end : nil
                }
                guard !ranges.isEmpty else { continue }
                result.append(MarkdownHighlight(
                    key: Headless.markdownHighlightKey(prefix, index), matchIndex: index,
                    ranges: ranges, active: index == activeIndex
                ))
            }
            return result
        }
        @discardableResult
        public func scrollActiveIntoView(_ tx: inout Tx, scope: String, row: String, prefix: String) -> Bool {
            guard let key = activeKey(prefix) else { return false }
            tx.scrollCenterHighlightIn(scope, row, key)
            return true
        }
    }

    /// Exact, non-overlapping UTF-8 ranges. Case-insensitive search lowers
    /// each scalar separately and carries its authored start and end through
    /// expansions such as U+0130. The ring retains only one needle's history.
    static func findSourceRanges(_ haystack: String, _ query: String, caseSensitive: Bool = false) -> [Range<Int>] {
        guard !haystack.isEmpty, !query.isEmpty else { return [] }
        func visit(_ text: String, body: (Unicode.Scalar, Int, Int) -> Void) {
            var byte = 0
            for scalar in text.unicodeScalars {
                let end = byte + scalar.utf8.count
                if caseSensitive {
                    body(scalar, byte, end)
                } else if scalar.isASCII {
                    let code = UInt8(scalar.value)
                    body(Unicode.Scalar((65...90).contains(code) ? code + 32 : code), byte, end)
                } else {
                    for folded in scalar.properties.lowercaseMapping.unicodeScalars {
                        body(folded, byte, end)
                    }
                }
                byte = end
            }
        }
        var needle: [Unicode.Scalar] = []
        visit(query) { scalar, _, _ in needle.append(scalar) }
        guard !needle.isEmpty else { return [] }
        var fallback = Array(repeating: 0, count: needle.count)
        for i in 1..<needle.count {
            var j = fallback[i - 1]
            while j > 0, needle[i] != needle[j] { j = fallback[j - 1] }
            if needle[i] == needle[j] { j += 1 }
            fallback[i] = j
        }
        var starts = Array(repeating: 0, count: needle.count)
        var slot = 0
        var matched = 0
        var result: [Range<Int>] = []
        visit(haystack) { scalar, start, end in
            starts[slot] = start
            slot = (slot + 1) % starts.count
            while matched > 0, scalar != needle[matched] { matched = fallback[matched - 1] }
            if scalar == needle[matched] { matched += 1 }
            if matched == needle.count {
                result.append(starts[slot]..<end)
                matched = 0
            }
        }
        return result
    }
}
