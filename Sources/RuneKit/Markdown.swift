import Foundation
import Rune
import RuneMermaid
import RuneMotion
import RunePerf

// MARK: - Bidirectional Text Direction (`rune_kit::markdown::bidi`)

/// Text direction detected for a Markdown paragraph or document block (`rune_kit::markdown::bidi`).
public enum MarkdownDirection: Sendable, Equatable, Hashable {
    case ltr
    case rtl

    public var textAlign: TextAlign {
        switch self {
        case .ltr: .leading
        case .rtl: .trailing
        }
    }
}

/// Bidirectional paragraph & document direction detection and embedding isolation (`rune_kit::markdown::bidi`).
public enum MarkdownBidi {
    private static let lri = "\u{2066}"
    private static let rli = "\u{2067}"
    private static let pdi = "\u{2069}"

    /// Detects the base paragraph direction from the first strong directional Unicode scalar.
    public static func direction(of text: String) -> MarkdownDirection {
        firstStrongDirection(in: text) ?? .ltr
    }

    /// The first strong character outside Unicode directional isolates in this paragraph.
    public static func firstStrongDirection(in text: String) -> MarkdownDirection? {
        switch Direction.of(text) {
        case .ltr: return .ltr
        case .rtl: return .rtl
        default: return nil
        }
    }

    /// Code chips, addresses and technical tokens keep their own reading order.
    /// An inline containing only those units inherits the surrounding direction.
    public static func inlineDirection(_ inline: MarkdownInline) -> MarkdownDirection? {
        inline.bidi.direction
    }

    public static func blocksDirection(_ blocks: [MarkdownDocBlock]) -> MarkdownDirection? {
        var stack: [MarkdownDocBlock] = []
        stack.reserveCapacity(blocks.count)
        for b in blocks.reversed() { stack.append(b) }
        while let block = stack.popLast() {
            switch block {
            case let .para(inline), let .heading(_, inline):
                if let d = inlineDirection(inline) { return d }
            case let .quote(inner):
                for c in inner.reversed() { stack.append(c) }
            case let .list(_, items):
                for item in items.reversed() {
                    for c in item.reversed() { stack.append(c) }
                }
            case let .table(table):
                if let d = tableDirection(table) { return d }
            case .image, .code, .diff, .mermaid, .rule:
                break
            }
        }
        return nil
    }

    fileprivate static func blockDirection(_ block: MarkdownDocBlock) -> MarkdownDirection? {
        blocksDirection([block])
    }

    /// Detects table base direction from its header cells, then body cells.
    public static func tableDirection(_ table: MarkdownTableAST) -> MarkdownDirection? {
        for cell in table.head {
            if let d = inlineDirection(cell) { return d }
        }
        for row in table.rows {
            for cell in row {
                if let d = inlineDirection(cell) { return d }
            }
        }
        return nil
    }

    /// Isolates strong opposite-direction embedded prose runs outside isolated code spans.
    public static func isolateEmbeddedRuns(_ text: String, base: MarkdownDirection?) -> String {
        guard let base, !text.isEmpty else { return text }
        let opposite: Direction = base == .ltr ? .rtl : .ltr
        let scalars = text.unicodeScalars
        var output = ""
        var copied = scalars.startIndex
        var runStart = copied
        var runDirection: Direction?
        var depth = 0

        func finishRun(at end: String.Index) {
            if runDirection == opposite {
                output.unicodeScalars.append(contentsOf: scalars[copied..<runStart])
                output += opposite == .rtl ? rli : lri
                output.unicodeScalars.append(contentsOf: scalars[runStart..<end])
                output += pdi
                copied = end
            }
            runStart = end
            runDirection = nil
        }

        var index = scalars.startIndex
        while index < scalars.endIndex {
            let scalar = scalars[index]
            let next = scalars.index(after: index)
            switch scalar.value {
            case 0x2066...0x2068:
                if depth == 0 { finishRun(at: index) }
                depth += 1
            case 0x2069 where depth > 0:
                depth -= 1
                if depth == 0 { runStart = next }
            default:
                if depth == 0, let direction = Direction.ofStrongScalar(scalar) {
                    if let runDirection, runDirection != direction { finishRun(at: index) }
                    runDirection = direction
                }
            }
            index = next
        }
        finishRun(at: scalars.endIndex)
        if output.isEmpty { return text }
        output.unicodeScalars.append(contentsOf: scalars[copied...])
        return output
    }
}

/// Derived from one parsed inline, in the same UTF-8 coordinates as its styles and links.
fileprivate struct MarkdownInlineBidi: Sendable {
    let units: [Range<Int>]
    let direction: MarkdownDirection?

    init(_ inline: MarkdownInline) {
        let text = inline.text
        let bytes = text.utf8
        func valid(_ start: Int, _ end: Int) -> Bool {
            start >= 0 && start < end && end <= bytes.count &&
                isUTF8Boundary(text, start) && isUTF8Boundary(text, end)
        }
        func string(_ range: Range<Int>) -> String {
            if range.count == bytes.count { return text }
            let start = bytes.index(bytes.startIndex, offsetBy: range.lowerBound)
            let end = bytes.index(start, offsetBy: range.count)
            return String(decoding: bytes[start..<end], as: UTF8.self)
        }

        var marked: [Range<Int>] = []
        let code = inline.spans.compactMap { span -> Range<Int>? in
            guard span.style == .code || span.style == .codePad || span.style == .math, valid(span.start, span.end) else { return nil }
            return span.start..<span.end
        }.sorted { $0.lowerBound < $1.lowerBound }
        for range in code {
            if let last = marked.last, range.lowerBound <= last.upperBound {
                marked[marked.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
            } else {
                marked.append(range)
            }
        }

        var addresses: [Range<Int>] = []
        var ordered = true
        for link in inline.links where valid(link.start, link.end) {
            let range = link.start..<link.end
            if Self.showsAddress(string(range), url: link.url) {
                if let previous = addresses.last, previous.upperBound > range.lowerBound { ordered = false }
                addresses.append(range)
            }
        }
        if ordered {
            marked = Self.merging(marked, with: addresses)
        } else {
            // Manually constructed inlines can supply overlapping or out-of-order links.
            // The first link wins when no code chip already owns its bytes.
            for range in addresses where !marked.contains(where: { $0.overlaps(range) }) { marked.append(range) }
            marked.sort { $0.lowerBound < $1.lowerBound }
        }
        units = Self.merging(marked, with: TextBidiUnits.ltrUnits(in: text))
        let hasStrongCandidate = bytes.contains { b in
            (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A) || b >= 0x80
        }
        guard hasStrongCandidate else {
            direction = nil
            return
        }
        var at = 0
        for range in units {
            if at < range.lowerBound, let found = MarkdownBidi.firstStrongDirection(in: string(at..<range.lowerBound)) {
                direction = found
                return
            }
            at = range.upperBound
        }
        direction = at < bytes.count ? MarkdownBidi.firstStrongDirection(in: string(at..<bytes.count)) : nil
    }

    /// Both inputs are disjoint and in source order. Explicit code and links win
    /// when a lower-priority lexer token overlaps them.
    private static func merging(_ primary: [Range<Int>], with candidates: [Range<Int>]) -> [Range<Int>] {
        if primary.isEmpty { return candidates }
        if candidates.isEmpty { return primary }
        var combined: [Range<Int>] = []
        combined.reserveCapacity(primary.count + candidates.count)
        var next = 0
        for range in candidates {
            while next < primary.count && primary[next].upperBound <= range.lowerBound {
                combined.append(primary[next])
                next += 1
            }
            if next == primary.count || range.upperBound <= primary[next].lowerBound {
                combined.append(range)
            }
        }
        combined.append(contentsOf: primary[next...])
        return combined
    }

    /// Whether a link over bytes `a..<b` of `inl` shows its own address (`bidi::shows_address`).
    static func showsAddress(_ rawShown: String, url: String) -> Bool {
        let shown = rawShown.trimmingCharacters(in: .whitespacesAndNewlines)
        return shown.utf8.elementsEqual(url.utf8)
            || ["http://", "https://", "www.", "file://", "mailto:"].contains(where: shown.hasPrefix)
    }

    static func showsAddress(in inl: MarkdownInline, start: Int, end: Int, url: String) -> Bool {
        guard let slice = utf8Slice(inl.text, range: start..<end) else { return false }
        return showsAddress(slice, url: url)
    }

    func isolate<State>(_ element: El<State>) -> El<State> {
        guard !units.isEmpty else { return element }
        var result = element
        // The freshly built rich element has precisely this inline's text. Install the
        // validated, ordered ranges together so each unit needn't rejoin the rich spans.
        result.isolatesSpec = units.map { ($0, Direction.ltr) }
        return result
    }
}

extension El {
    mutating func setMarkdownDirection(_ direction: MarkdownDirection?) {
        guard let direction else { return }
        let resolved = direction == .rtl ? Direction.rtl : .ltr
        if explicitDir != resolved { explicitDir = resolved }
    }

    consuming func markdownDirection(_ direction: MarkdownDirection?) -> Self {
        var result = self
        result.setMarkdownDirection(direction)
        return result
    }
}

// MARK: - GFM Autolink Scanner (`rune_kit::markdown::autolink`)

/// GFM 6.9 URL, www-domain, angle-bracketed, and email autolink scanner (`rune_kit::markdown::autolink`).
public enum MarkdownAutolink {
    public struct Match: Sendable, Equatable {
        public var range: Range<String.Index>
        public var url: String
        public var display: String
        public var isEmail: Bool

        public init(range: Range<String.Index>, url: String, display: String, isEmail: Bool) {
            self.range = range
            self.url = url
            self.display = display
            self.isEmail = isEmail
        }
    }

    /// Scans `text` for bare `https://`, `http://`, `www.`, angle-bracketed `<url>`, and email autolinks.
    public static func scan(_ text: String) -> [Match] {
        scan(text, excluding: [], standalone: true)
    }

    /// Markdown parses angle destinations separately. The standalone Swift scanner also
    /// recognizes email addresses, including the original angle-bracketed spelling.
    internal static func scan(
        _ text: String, excluding forbidden: [Range<Int>], standalone: Bool,
        codeSegments: [Range<Int>]? = nil
    ) -> [Match] {
        let code = codeSegments != nil
        if standalone && !text.contains("://") && !text.contains("@") && !text.contains("W") && !text.contains("www.") {
            return []
        }
        let bytes = Array(text.utf8)
        let https = Array("https://".utf8), http = Array("http://".utf8), www = Array("www.".utf8)
        var matches: [Match] = []
        func indices(_ range: Range<Int>) -> Range<String.Index> {
            let start = text.utf8.index(text.startIndex, offsetBy: range.lowerBound)
            return start..<text.utf8.index(start, offsetBy: range.count)
        }
        func asciiPrefix(_ i: Int, _ end: Int, _ prefix: [UInt8], folded: Bool = true) -> Bool {
            guard prefix.count <= end - i else { return false }
            for (j, value) in prefix.enumerated() {
                let byte = bytes[i + j]
                if byte != value && !(folded && 65...90 ~= byte && byte + 32 == value) { return false }
            }
            return true
        }
        func eligible(_ i: Int, www: Bool, start: Int) -> Bool {
            if code { return i == start || (bytes[i - 1] != 95 && !asciiWord(bytes[i - 1])) }
            if i == 0 { return true }
            if i >= 2 && bytes[i - 2] == 93 && bytes[i - 1] == 40 { return false }
            if i >= 3 && bytes[i - 3] == 93 && bytes[i - 2] == 40 && bytes[i - 1] == 60 { return false }
            let b = bytes[i - 1]
            guard !asciiWord(b) else { return false }
            return !www || !(b == 95 || b == 46 || b == 64 || b == 47)
        }
        func scanSegment(_ range: Range<Int>) {
            var i = range.lowerBound
            while i < range.upperBound {
                let first = bytes[i]
                if standalone && first == 60 {
                    var end = i + 1
                    while end < range.upperBound, bytes[end] > 32, bytes[end] != 60, bytes[end] != 62 { end += 1 }
                    if end < range.upperBound, bytes[end] == 62 {
                        let inner = String(decoding: bytes[(i + 1)..<end], as: UTF8.self)
                        let link = asciiPrefix(i + 1, end, https) || asciiPrefix(i + 1, end, http)
                        if (link || isLikelyEmail(inner)) && !inner.contains(where: \.isWhitespace) {
                            let dest = link ? inner : "mailto:" + inner
                            matches.append(Match(range: indices(i..<(end + 1)), url: dest, display: inner, isEmail: !link))
                            i = end + 1
                            continue
                        }
                    }
                }

                let prefix: Int
                switch first {
                case 104, 72:
                    prefix = asciiPrefix(i, range.upperBound, https) ? 8 : (asciiPrefix(i, range.upperBound, http) ? 7 : 0)
                case 119, 87:
                    prefix = !code && asciiPrefix(i, range.upperBound, www, folded: standalone) ? 4 : 0
                default:
                    prefix = 0
                }
                if prefix > 0 {
                    let www = prefix == 4
                    guard eligible(i, www: www, start: range.lowerBound) else { i += prefix; continue }
                    let quoted = code && i > range.lowerBound && bytes[i - 1] == 39
                    var end = i + prefix
                    while end < range.upperBound {
                        let byte = bytes[end]
                        if byte < 128 {
                            if byte <= 32 || byte == 127 || byte == 60 || byte == 62 || byte == 34
                                || (code && byte == 92) || (quoted && byte == 39) { break }
                            end += 1
                        } else {
                            let scalar = text.unicodeScalars[text.utf8.index(text.startIndex, offsetBy: end)]
                            if terminatesURL(scalar) { break }
                            end += scalar.utf8.count
                        }
                    }
                    let rawEnd = end
                    if code, placeholderSuffix(text, bytes: bytes, raw: i..<rawEnd, limit: range.upperBound) {
                        i = rawEnd
                        continue
                    }
                    end = trimEnd(bytes, start: i + prefix, end: end, code: code)
                    if code, bytes[i..<end].contains(where: { $0 == 123 || $0 == 125 || $0 == 36 || $0 == 96 }) {
                        i = rawEnd
                        continue
                    }
                    let domain = String(decoding: bytes[(i + prefix)..<end], as: UTF8.self)
                    if code ? isValidCodeDomain(domain) : isValidDomain(domain, isWWW: www) {
                        let label = String(decoding: bytes[i..<end], as: UTF8.self)
                        let target = www ? "http://" + label : label
                        matches.append(Match(range: indices(i..<end), url: target, display: label, isEmail: false))
                        i = end
                    } else {
                        i = code ? rawEnd : i + prefix
                    }
                    continue
                }
                if standalone && asciiWord(first) && (i == 0 || bytes[i - 1] <= 32 || "(*_~<[".utf8.contains(bytes[i - 1])) {
                    var end = i
                    while end < range.upperBound, bytes[end] > 32, bytes[end] < 128, !"<>)[]\"'".utf8.contains(bytes[end]) {
                        end += 1
                    }
                    while end > i, ".,!?:;".utf8.contains(bytes[end - 1]) { end -= 1 }
                    let candidate = String(decoding: bytes[i..<end], as: UTF8.self)
                    if isLikelyEmail(candidate) {
                        matches.append(Match(range: indices(i..<end), url: "mailto:" + candidate, display: candidate, isEmail: true))
                        i = end
                        continue
                    }
                }
                i += 1
            }
        }

        if let codeSegments {
            for range in codeSegments { scanSegment(range) }
            return matches
        }
        var cursor = 0
        for range in forbidden {
            if cursor < range.lowerBound { scanSegment(cursor..<range.lowerBound) }
            cursor = max(cursor, range.upperBound)
        }
        if cursor < bytes.count { scanSegment(cursor..<bytes.count) }
        return matches
    }

    private static func asciiWord(_ byte: UInt8) -> Bool {
        (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
    }

    private static func terminatesURL(_ scalar: Unicode.Scalar) -> Bool {
        if scalar.properties.isWhitespace || scalar.properties.generalCategory == .control { return true }
        switch scalar.value {
        case 0x3001, 0x3002, 0x3008...0x3011, 0x3014...0x301F,
             0xFF01, 0xFF02, 0xFF07...0xFF09, 0xFF0C, 0xFF0E, 0xFF1A...0xFF1C, 0xFF1E, 0xFF1F,
             0xFF3B, 0xFF3D, 0xFF5B, 0xFF5D...0xFF64, 0xAB, 0xBB,
             0x200B, 0x2014, 0x2018...0x201A, 0x201C...0x201E, 0x2026, 0x2039, 0x203A:
            return true
        default:
            return false
        }
    }

    private static func placeholderSuffix(
        _ text: String, bytes: [UInt8], raw: Range<Int>, limit: Int
    ) -> Bool {
        let end = raw.upperBound
        if end < limit {
            if bytes[end] == 60, end + 1 < limit, bytes[end + 1] != 47 {
                // An attached <placeholder> disqualifies the whole token, while
                // the closing tag of a markup snippet simply ends the link.
                var i = end + 1
                while i < limit {
                    let scalar = text.unicodeScalars[text.utf8.index(text.startIndex, offsetBy: i)]
                    if scalar.properties.isWhitespace { break }
                    if scalar == ">" { return true }
                    i += scalar.utf8.count
                }
            }
            if end + 3 <= limit, bytes[end..<(end + 3)].elementsEqual("…".utf8) { return true }
        }
        var i = end
        while i > raw.lowerBound, ",;:!?'\")]}".utf8.contains(bytes[i - 1]) { i -= 1 }
        return i >= raw.lowerBound + 3 && bytes[(i - 3)..<i].elementsEqual("...".utf8)
    }

    private static func isValidCodeDomain(_ body: String) -> Bool {
        guard body.utf8.first == 91 else { return isValidDomain(body, isWWW: false) }
        let host = body.utf8.prefix { $0 != 47 && $0 != 63 && $0 != 35 }
        guard let close = host.firstIndex(of: 93) else { return false }
        let port = host[host.index(after: close)...]
        if !port.isEmpty {
            guard port.first == 58, port.count > 1, port.dropFirst().allSatisfy({ 48...57 ~= $0 }) else { return false }
        }
        return ValidatedUrl.isIPv6Literal(String(decoding: host[..<close].dropFirst(), as: UTF8.self))
    }

    private static func trimEnd(_ bytes: [UInt8], start: Int, end: Int, code: Bool) -> Int {
        var end = end
        var imbalance: [UInt8: Int] = [:]
        while end > start {
            let last = bytes[end - 1]
            switch last {
            case 58:
                // A colon immediately following an authority is an empty port.
                if code && !bytes[start..<(end - 1)].contains(where: { $0 == 47 || $0 == 63 || $0 == 35 }) {
                    return end
                }
                end -= 1
            case 42, 95, 126:
                if code { return end }
                end -= 1
            case 63, 33, 46, 44, 39, 34:
                end -= 1
            case 41, 93, 125:
                // Strip only surplus ')' ']' '}', including nested punctuation
                // around a path that already contains balanced delimiters.
                let open = last == 41 ? last - 1 : last - 2
                if imbalance[last] == nil {
                    var count = 0
                    for b in bytes[start..<end] {
                        if b == last { count += 1 }
                        if b == open { count -= 1 }
                    }
                    imbalance[last] = count
                }
                guard imbalance[last, default: 0] > 0 else { return end }
                imbalance[last, default: 0] -= 1
                end -= 1
            case 59:
                end -= 1
                if code { continue }
                var cursor = end
                while cursor > start && asciiWord(bytes[cursor - 1]) { cursor -= 1 }
                if cursor < end, cursor > start, bytes[cursor - 1] == 38 { end = cursor - 1 }
            default:
                return end
            }
        }
        return end
    }

    static func isValidDomain(_ afterPrefix: String, isWWW: Bool) -> Bool {
        // A combining mark or joiner in the path can share a grapheme with
        // the slash. The authority always ends at the delimiter scalar.
        let hostEnd = afterPrefix.unicodeScalars.firstIndex { $0 == "/" || $0 == "?" || $0 == "#" }
            ?? afterPrefix.endIndex
        var host = afterPrefix[..<hostEnd]
        if let colon = host.lastIndex(of: ":") {
            let port = host[host.index(after: colon)...]
            if !port.isEmpty && port.allSatisfy({ $0.isASCII && $0.isNumber }) {
                host = host[..<colon]
            }
        }
        guard !host.isEmpty,
              let first = host.first, first.isASCII && (first.isLetter || first.isNumber),
              !host.hasSuffix("."), !host.hasSuffix("-"),
              host.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-" || $0 == "_") }) else {
            return false
        }
        if isWWW && !host.contains(".") {
            return false
        }
        let segments = host.split(separator: ".", omittingEmptySubsequences: false)
        if segments.contains(where: \.isEmpty) { return false }
        if segments.count >= 2 && segments.suffix(2).contains(where: { $0.contains("_") }) {
            return false
        }
        return true
    }

    private static func isLikelyEmail(_ s: String) -> Bool {
        let parts = s.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return false }
        let local = parts[0]
        let domain = parts[1]
        guard !local.isEmpty, !domain.isEmpty, domain.contains("."), !domain.hasPrefix("."), !domain.hasSuffix(".") else {
            return false
        }
        let localOK = local.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._+-".contains($0)) }
        let domainOK = domain.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || ".-".contains($0)) }
        return localOK && domainOK
    }
}

// MARK: - Inline, SpanMap & AST Types (`rune_kit::markdown`)

/// Inline styling tag (`rune_kit::markdown::Style`).
public enum MarkdownInlineStyle: Sendable, Equatable, Hashable {
    case code
    case codePad
    case strong
    case em
    case strike
    case link
    /// Inline math (`$...$`, `\(...\)`, `$$...$$`), its source as written (`Style::Math`).
    case math
}

/// Styled UTF-8 byte span inside `MarkdownInline.text`.
public struct MarkdownStyleSpan: Sendable, Equatable, Hashable {
    // Rust and Swift both retain a twelve-byte entry. Expose native indices
    // while keeping packed UTF-8 offsets in large, densely styled documents.
    private var lower: UInt32
    private var upper: UInt32
    public var start: Int {
        get { Int(lower) }
        set { lower = UInt32(clamping: newValue) }
    }
    public var end: Int {
        get { Int(upper) }
        set { upper = UInt32(clamping: newValue) }
    }
    public var style: MarkdownInlineStyle

    public init(start: Int, end: Int, style: MarkdownInlineStyle) {
        if let a = UInt32(exactly: start), let b = UInt32(exactly: end) {
            lower = a
            upper = b
        } else {
            lower = 0
            upper = 0
        }
        self.style = style
    }
}

/// Link destination attached to a UTF-8 byte range inside `MarkdownInline.text`.
public struct MarkdownLinkSpan: Sendable, Equatable, Hashable {
    public var start: Int
    public var end: Int
    public var url: String

    public init(start: Int, end: Int, url: String) {
        self.start = start
        self.end = end
        self.url = url
    }
}

/// Rich inline text with formatting spans and resolved link URLs (`rune_kit::markdown::Inline`).
public struct MarkdownInline: Sendable, Equatable, Hashable {
    public static let pad = "\u{202f}\u{202f}"
    public static let openPad = "\u{202f}\u{202f}\u{2066}"
    public static let closePad = "\u{2069}\u{202f}\u{202f}"
    /// `openPad`/`closePad` with an outer zero-width break opportunity (`U+200B`) beside CJK/punctuation (`#2566`).
    public static let breakOpenPad = "\u{200b}\u{202f}\u{202f}\u{2066}"
    public static let breakClosePad = "\u{2069}\u{202f}\u{202f}\u{200b}"
    /// Inside a link, inline code keeps its directional isolate without pill padding (`a code { padding: 0 }`).
    public static let linkOpenPad = "\u{2066}"
    public static let linkClosePad = "\u{2069}"

    public var text: String { didSet { preparedBidi = nil } }
    public var spans: [MarkdownStyleSpan] { didSet { preparedBidi = nil } }
    public var links: [MarkdownLinkSpan] { didSet { preparedBidi = nil } }

    /// Rendered ranges of image labels that remained inside the prose.
    /// They are never eligible for generated text links.
    internal var imageRanges: [Range<Int>] = []
    fileprivate var preparedBidi: MarkdownInlineBidi?
    internal var preparedBidiBytes: Int { preparedBidi.map { MarkdownCacheBytes.array($0.units) } ?? 0 }
    fileprivate var bidi: MarkdownInlineBidi { preparedBidi ?? MarkdownInlineBidi(self) }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.text == rhs.text && lhs.spans == rhs.spans && lhs.links == rhs.links
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(text)
        hasher.combine(spans)
        hasher.combine(links)
    }

    public init(text: String = "", spans: [MarkdownStyleSpan] = [], links: [MarkdownLinkSpan] = []) {
        self.text = text
        self.spans = spans
        self.links = links
    }

    public static func unpadded(_ text: String) -> String {
        text.replacingOccurrences(of: breakOpenPad, with: "")
            .replacingOccurrences(of: breakClosePad, with: "")
            .replacingOccurrences(of: openPad, with: "")
            .replacingOccurrences(of: closePad, with: "")
            .replacingOccurrences(of: linkOpenPad, with: "")
            .replacingOccurrences(of: linkClosePad, with: "")
    }

    public var unpaddedText: String {
        Self.unpadded(text)
    }
}

/// Monotonic source-byte -> rendered-byte mapping (`rune_kit::markdown::find::SpanMap`).
public struct MarkdownSpanMap: Sendable, Equatable, Hashable {
    public struct Segment: Sendable, Equatable, Hashable {
        private var srcStart: UInt32
        private var srcEnd: UInt32
        private var outStart: UInt32
        private var outEnd: UInt32
        public var src: Range<Int> {
            get { Int(srcStart)..<Int(srcEnd) }
            set {
                srcStart = UInt32(clamping: newValue.lowerBound)
                srcEnd = UInt32(clamping: newValue.upperBound)
            }
        }
        public var out: Range<Int> {
            get { Int(outStart)..<Int(outEnd) }
            set {
                outStart = UInt32(clamping: newValue.lowerBound)
                outEnd = UInt32(clamping: newValue.upperBound)
            }
        }

        public init(src: Range<Int>, out: Range<Int>) {
            srcStart = UInt32(clamping: src.lowerBound)
            srcEnd = UInt32(clamping: src.upperBound)
            outStart = UInt32(clamping: out.lowerBound)
            outEnd = UInt32(clamping: out.upperBound)
        }

        fileprivate var valid: Bool { srcStart < srcEnd && outStart < outEnd }
    }

    public var segments: [Segment]

    public init(_ segments: [Segment] = []) {
        self.segments = segments.allSatisfy(\.valid) ? segments : segments.filter(\.valid)
    }

    public mutating func push(src: Range<Int>, out: Range<Int>) {
        guard src.lowerBound >= 0, out.lowerBound >= 0, !src.isEmpty, !out.isEmpty,
              UInt32(exactly: src.upperBound) != nil, UInt32(exactly: out.upperBound) != nil else { return }
        if let last = segments.last,
           last.src.upperBound == src.lowerBound,
           last.out.upperBound == out.lowerBound,
           last.src.count == last.out.count,
           src.count == out.count {
            segments[segments.count - 1] = Segment(src: last.src.lowerBound..<src.upperBound, out: last.out.lowerBound..<out.upperBound)
        } else {
            segments.append(Segment(src: src, out: out))
        }
    }

    public mutating func truncateOut(_ limit: Int) {
        var keep = 0
        for index in segments.indices {
            var seg = segments[index]
            guard seg.out.lowerBound < limit else { continue }
            if seg.out.upperBound > limit {
                // An entity or replacement can map multiple output bytes to
                // one source token. Only linear segments can lose source bytes.
                if seg.src.count == seg.out.count {
                    let cut = seg.out.upperBound - limit
                    seg.src = seg.src.lowerBound..<(seg.src.upperBound - cut)
                }
                seg.out = seg.out.lowerBound..<limit
            }
            if seg.valid {
                segments[keep] = seg
                keep += 1
            }
        }
        segments.removeLast(segments.count - keep)
    }

    public mutating func shiftSrc(_ offset: Int) {
        guard offset != 0 else { return }
        var keep = 0
        for index in segments.indices {
            var segment = segments[index]
            let (a, overflowA) = segment.src.lowerBound.addingReportingOverflow(offset)
            let (b, overflowB) = segment.src.upperBound.addingReportingOverflow(offset)
            guard !overflowA && !overflowB, a >= 0, UInt32(exactly: b) != nil else { continue }
            segment.src = a..<b
            segments[keep] = segment
            keep += 1
        }
        segments.removeLast(segments.count - keep)
    }

    public func shiftedSrc(_ offset: Int) -> MarkdownSpanMap {
        var copy = self
        copy.shiftSrc(offset)
        return copy
    }

    /// Maps source UTF-8 byte ranges into UTF-8 byte ranges inside `outText`.
    public func mapRanges(_ queries: [Range<Int>], in outText: String) -> [Range<Int>] {
        guard !queries.isEmpty, !segments.isEmpty, !outText.isEmpty else { return [] }
        let qs = MarkdownFind.normalizeRanges(queries)
        guard !qs.isEmpty else { return [] }
        if qs[qs.count - 1].upperBound <= segments[0].src.lowerBound ||
            segments[segments.count - 1].src.upperBound <= qs[0].lowerBound {
            return []
        }

        let outBytes = Array(outText.utf8)
        var mapped: [Range<Int>] = []
        var idx = 0
        var high = segments.count
        while idx < high {
            let mid = idx + (high - idx) / 2
            if segments[mid].src.upperBound <= qs[0].lowerBound { idx = mid + 1 }
            else { high = mid }
        }
        for q in qs {
            while idx < segments.count && segments[idx].src.upperBound <= q.lowerBound {
                idx += 1
            }
            if idx >= segments.count { break }
            var j = idx
            while j < segments.count && segments[j].src.lowerBound < q.upperBound {
                let seg = segments[j]
                if let r = Self.mapSegment(query: q, src: seg.src, out: seg.out, outBytes: outBytes) {
                    if let last = mapped.last,
                       last.upperBound >= r.lowerBound || Self.isPadOnlyBytes(outBytes, range: last.upperBound..<r.lowerBound) {
                        mapped[mapped.count - 1] = min(last.lowerBound, r.lowerBound)..<max(last.upperBound, r.upperBound)
                    } else {
                        mapped.append(r)
                    }
                }
                if seg.src.upperBound <= q.upperBound {
                    idx = j + 1
                } else {
                    idx = j
                }
                j += 1
            }
        }
        return mapped
    }

    private static func mapSegment(query: Range<Int>, src: Range<Int>, out: Range<Int>, outBytes: [UInt8]) -> Range<Int>? {
        let s0 = max(query.lowerBound, src.lowerBound)
        let s1 = min(query.upperBound, src.upperBound)
        guard s0 < s1, !src.isEmpty, !out.isEmpty else { return nil }
        let (raw0, raw1): (Int, Int)
        if src.count == out.count {
            raw0 = out.lowerBound + (s0 - src.lowerBound)
            raw1 = out.lowerBound + (s1 - src.lowerBound)
        } else {
            // Products of two 32-bit offsets can exceed Int, including on WASI.
            let numerator0 = UInt64(s0 - src.lowerBound) * UInt64(out.count)
            let numerator1 = UInt64(s1 - src.lowerBound) * UInt64(out.count)
            let length = UInt64(src.count)
            let a = out.lowerBound + Int(numerator0 / length)
            let b = max(a + 1, out.lowerBound + Int((numerator1 + length - 1) / length))
            raw0 = a
            raw1 = b
        }
        let maxLen = outBytes.count
        var clamped0 = min(maxLen, max(out.lowerBound, min(out.upperBound, raw0)))
        while clamped0 > 0 && clamped0 < maxLen && (outBytes[clamped0] & 0xC0) == 0x80 {
            clamped0 -= 1
        }
        var clamped1 = min(maxLen, max(out.lowerBound, min(out.upperBound, raw1)))
        while clamped1 < maxLen && (outBytes[clamped1] & 0xC0) == 0x80 {
            clamped1 += 1
        }
        return clamped0 < clamped1 ? (clamped0..<clamped1) : nil
    }

    private static func isPadOnlyBytes(_ bytes: [UInt8], range: Range<Int>) -> Bool {
        guard range.lowerBound >= 0, range.upperBound <= bytes.count, !range.isEmpty else { return false }
        var i = range.lowerBound
        while i + 2 < range.upperBound {
            // U+200B = E2 80 8B, U+202F = E2 80 AF, U+2066 = E2 81 A6, U+2069 = E2 81 A9
            if bytes[i] == 0xE2 && ((bytes[i + 1] == 0x80 && (bytes[i + 2] == 0xAF || bytes[i + 2] == 0x8B)) || (bytes[i + 1] == 0x81 && (bytes[i + 2] == 0xA6 || bytes[i + 2] == 0xA9))) {
                i += 3
            } else {
                return false
            }
        }
        return i == range.upperBound
    }
}

/// Source-to-output mapping tree matching `MarkdownDocBlock` (`rune_kit::markdown::find::BlockMap`).
public indirect enum MarkdownBlockMap: Sendable, Equatable, Hashable {
    case none
    case inline(MarkdownSpanMap)
    case code(MarkdownSpanMap)
    case diff(open: Bool, map: MarkdownSpanMap)
    case deepTail(lines: Int, map: MarkdownSpanMap)
    case quote([MarkdownBlockMap])
    case list([[MarkdownBlockMap]])
    case table(head: [MarkdownSpanMap], rows: [[MarkdownSpanMap]])

    public func shiftedSrc(_ offset: Int) -> MarkdownBlockMap {
        guard offset != 0 else { return self }
        return mappingSpans { $0.shiftedSrc(offset) }
    }

    internal func mappingSpans(_ f: (MarkdownSpanMap) -> MarkdownSpanMap) -> MarkdownBlockMap {
        enum Step {
            case enter(MarkdownBlockMap)
            case finishQuote(Int)
            case finishItem(Int)
            case finishList(Int)
        }
        var vals: [MarkdownBlockMap] = []
        var itemsVals: [[MarkdownBlockMap]] = []
        var stack: [Step] = [.enter(self)]
        while let step = stack.popLast() {
            switch step {
            case .enter(let m):
                switch m {
                case .none:
                    vals.append(.none)
                case .inline(let sm):
                    vals.append(.inline(f(sm)))
                case .code(let sm):
                    vals.append(.code(f(sm)))
                case let .diff(open, sm):
                    vals.append(.diff(open: open, map: f(sm)))
                case let .deepTail(lines, sm):
                    vals.append(.deepTail(lines: lines, map: f(sm)))
                case let .table(head, rows):
                    vals.append(.table(
                        head: head.map(f),
                        rows: rows.map { $0.map(f) }
                    ))
                case .quote(let inner):
                    stack.append(.finishQuote(inner.count))
                    for c in inner.reversed() { stack.append(.enter(c)) }
                case .list(let items):
                    stack.append(.finishList(items.count))
                    for item in items.reversed() {
                        stack.append(.finishItem(item.count))
                        for c in item.reversed() { stack.append(.enter(c)) }
                    }
                }
            case .finishQuote(let n):
                let start = vals.count - n
                let children = Array(vals[start...])
                vals.removeSubrange(start...)
                vals.append(.quote(children))
            case .finishItem(let n):
                let start = vals.count - n
                let children = Array(vals[start...])
                vals.removeSubrange(start...)
                itemsVals.append(children)
            case .finishList(let n):
                let start = itemsVals.count - n
                let items = Array(itemsVals[start...])
                itemsVals.removeSubrange(start...)
                vals.append(.list(items))
            }
        }
        return vals.popLast() ?? .none
    }
}

/// Table column alignment (`rune_kit::markdown::Align`).
public enum MarkdownTableAlign: Sendable, Equatable, Hashable {
    case start
    case center
    case end

    public var textAlign: TextAlign {
        switch self {
        case .start: .leading
        case .center: .center
        case .end: .trailing
        }
    }
}

/// Parsed GFM table (`rune_kit::markdown::Table`).
public struct MarkdownTableAST: Sendable, Equatable, Hashable {
    public var align: [MarkdownTableAlign]
    public var head: [MarkdownInline]
    public var rows: [[MarkdownInline]]
    public var open: Bool

    public init(align: [MarkdownTableAlign] = [], head: [MarkdownInline] = [], rows: [[MarkdownInline]] = [], open: Bool = false) {
        self.align = align
        self.head = head
        self.rows = rows
        self.open = open
    }
}

/// Metadata tracked per code/mermaid block during parsing (`rune_kit::markdown::Source`).
public struct MarkdownCodeSource: Sendable, Equatable, Hashable {
    public var language: String?
    public var open: Bool
    public var colouredBytes: Int
    public var length: Int

    public init(language: String?, open: Bool, colouredBytes: Int, length: Int) {
        self.language = language
        self.open = open
        self.colouredBytes = colouredBytes
        self.length = length
    }
}

/// Safe cut point for incremental document caching (`rune_kit::markdown::cache::Cut`).
public struct MarkdownCut: Sendable, Equatable, Hashable {
    public var at: Int
    public var blocks: Int
    public var sources: Int
    public var tasks: Int
    /// Siblings preceding this restart point inside the top-level list.
    /// Nil indicates a restart at the start of a top-level block.
    public var listItems: Int? = nil
    public var listTight: Bool = false

    public init(at: Int, blocks: Int, sources: Int, tasks: Int) {
        self.at = at
        self.blocks = blocks
        self.sources = sources
        self.tasks = tasks
    }

    public init(at: Int, blocks: Int, sources: Int, tasks: Int, listItems: Int?, listTight: Bool) {
        self.init(at: at, blocks: blocks, sources: sources, tasks: tasks)
        self.listItems = listItems
        self.listTight = listTight
    }
}

/// Three-state GFM task list checkbox box (`[ ]`, `[~]`, `[x]`, `rune_kit::markdown::task::TaskState`).
public enum MarkdownTaskBoxState: UInt8, Sendable, Equatable, Hashable {
    case open = 0
    case active = 1
    case done = 2

    public static func fromChecked(_ checked: Bool) -> MarkdownTaskBoxState {
        checked ? .done : .open
    }

    public var marker: String {
        switch self {
        case .open: return "[ ]"
        case .active: return "[~]"
        case .done: return "[x]"
        }
    }
}

/// The mark drawn inside an in-progress (`- [~]`) task's box (`rune_kit::markdown::TaskActiveMark`).
public enum TaskActiveMark: Sendable, Equatable, Hashable {
    case dot
    case dash
    case ring
}

/// How a Markdown table narrows its columns when they do not all fit on one line (`rune_kit::markdown::TableShrink`).
public enum TableShrink: Sendable, Equatable, Hashable {
    case proportional
    case widestFirst
}

/// Task list checkbox state + source UTF-8 offset of `[` (`(TaskState, markerOffset)`).
public struct MarkdownTaskState: Sendable, Equatable, Hashable {
    public var state: MarkdownTaskBoxState
    public var markerOffset: Int

    public var checked: Bool {
        get { state == .done }
        set { state = newValue ? .done : .open }
    }

    public var isActive: Bool {
        state == .active
    }

    public init(state: MarkdownTaskBoxState, markerOffset: Int) {
        self.state = state
        self.markerOffset = markerOffset
    }

    public init(checked: Bool, markerOffset: Int) {
        self.state = checked ? .done : .open
        self.markerOffset = markerOffset
    }
}

/// Full CommonMark + GFM nested AST (`rune_kit::markdown::Block`).
public indirect enum MarkdownDocBlock: Sendable, Equatable, Hashable {
    case para(MarkdownInline)
    case heading(level: Int, MarkdownInline)
    case code(String)
    case diff(String)
    case mermaid(String)
    case list(start: UInt64?, items: [[MarkdownDocBlock]])
    case quote([MarkdownDocBlock])
    case table(MarkdownTableAST)
    case image(src: String, alt: String, title: String)
    case rule
}

/// Complete parse output including blocks, fence metadata, tasks, incremental cuts, block byte starts, and span maps.
public struct MarkdownParsedDoc: Sendable, Equatable {
    public var blocks: [MarkdownDocBlock]
    public var sources: [MarkdownCodeSource]
    public var tasks: [MarkdownTaskState?]
    public var cuts: [MarkdownCut]
    public var blockStarts: [Int]
    public var maps: [MarkdownBlockMap]

    public init(
        blocks: [MarkdownDocBlock] = [],
        sources: [MarkdownCodeSource] = [],
        tasks: [MarkdownTaskState?] = [],
        cuts: [MarkdownCut] = [],
        blockStarts: [Int] = [],
        maps: [MarkdownBlockMap] = []
    ) {
        self.blocks = blocks
        self.sources = sources
        self.tasks = tasks
        self.cuts = cuts
        self.blockStarts = blockStarts
        self.maps = maps
    }
}

// MARK: - Legacy Compatibility AST Types (preserved for existing callers & tests)

/// Parsed task list item (`- [ ]` / `- [x]`) for legacy `MarkdownBlock.taskList`.
public struct MarkdownTaskItem: Sendable, Equatable {
    public var checked: Bool
    public var text: String

    public init(checked: Bool, text: String) {
        self.checked = checked
        self.text = text
    }
}

/// Parsed Markdown AST block (existing Swift-friendly enum kept compatible alongside `MarkdownDocBlock`).
public enum MarkdownBlock: Sendable, Equatable {
    case heading(level: Int, text: String)
    case paragraph(String)
    case codeBlock(language: String?, code: String)
    case blockquote(String)
    case unorderedList([String])
    case orderedList([String])
    case taskList([MarkdownTaskItem])
    case table(headers: [String], rows: [[String]])
    case footnoteDefinition(id: String, text: String)
    case thematicBreak
}

// MARK: - Search / Highlight / Case (`rune_kit::markdown::find`)

/// Case sensitivity for `Markdown.find` (`rune_kit::markdown::Case`).
public enum MarkdownCase: Sendable, Equatable, Hashable {
    case sensitive
    case insensitive
}

/// Paint overrides for highlighted search / citation ranges (`rune_kit::markdown::Highlight`).
public struct MarkdownHighlight: Sendable, Equatable, Hashable {
    /// Almost all search hits only distinguish the active match from the
    /// other matches. Keep the much larger set of overrides out of that path.
    private struct Overrides: Sendable, Hashable {
        var bg: Color?
        var fg: Color?
        var ringColor: Color?
        var ringWidth: Float?
        var pad: Float?
        var radius: Float?
        var vpad: Float?
        var key: String?

        var isEmpty: Bool {
            bg == nil && fg == nil && ringColor == nil && ringWidth == nil &&
                pad == nil && radius == nil && vpad == nil && key == nil
        }
    }

    private final class Box: Sendable, Hashable {
        let values: Overrides
        init(_ values: Overrides) { self.values = values }
        func hash(into hasher: inout Hasher) { hasher.combine(values) }
        static func == (lhs: Box, rhs: Box) -> Bool { lhs.values == rhs.values }
    }

    private var custom: Box?
    internal var hasOverrides: Bool { custom != nil }
    private var overrides: Overrides {
        get { custom?.values ?? Overrides() }
        set { custom = newValue.isEmpty ? nil : Box(newValue) }
    }

    public var current: Bool
    public var bg: Color? { get { custom?.values.bg } set { overrides.bg = newValue } }
    public var fg: Color? { get { custom?.values.fg } set { overrides.fg = newValue } }
    public var ringColor: Color? { get { custom?.values.ringColor } set { overrides.ringColor = newValue } }
    public var ringWidth: Float? { get { custom?.values.ringWidth } set { overrides.ringWidth = newValue } }
    public var pad: Float? { get { custom?.values.pad } set { overrides.pad = newValue } }
    public var radius: Float? { get { custom?.values.radius } set { overrides.radius = newValue } }
    public var vpad: Float? { get { custom?.values.vpad } set { overrides.vpad = newValue } }
    public var key: String? { get { custom?.values.key } set { overrides.key = newValue } }

    public init(
        bg: Color? = nil,
        fg: Color? = nil,
        ringColor: Color? = nil,
        ringWidth: Float? = nil,
        pad: Float? = nil,
        radius: Float? = nil,
        vpad: Float? = nil,
        current: Bool = false,
        key: String? = nil
    ) {
        self.current = current
        overrides = Overrides(bg: bg, fg: fg, ringColor: ringColor, ringWidth: ringWidth,
                              pad: pad, radius: radius, vpad: vpad, key: key)
    }

    public static func match() -> MarkdownHighlight { MarkdownHighlight() }
    public static func current() -> Self { Self(current: true) }
    public static func active() -> Self { current() }
    public func currentMatch(_ current: Bool) -> Self { self.current(current) }
    public func color(_ color: Color) -> Self { fg(color) }
    public func current(_ isCurrent: Bool) -> MarkdownHighlight { var c = self; c.current = isCurrent; return c }
    public func bg(_ color: Color) -> MarkdownHighlight { var c = self; c.bg = color; return c }
    public func fg(_ color: Color) -> MarkdownHighlight { var c = self; c.fg = color; return c }
    public func ring(_ color: Color, _ width: Float = 1.0) -> MarkdownHighlight {
        var c = self
        var values = overrides
        values.ringWidth = width.isFinite && width > 0 ? width : nil
        values.ringColor = values.ringWidth == nil ? nil : color
        c.overrides = values
        return c
    }
    public func pad(_ value: Float) -> MarkdownHighlight { var c = self; c.pad = value; return c }
    public func radius(_ value: Float) -> MarkdownHighlight { var c = self; c.radius = max(0, value); return c }
    public func vpad(_ value: Float) -> MarkdownHighlight { var c = self; c.vpad = max(0, value); return c }
    public func key(_ k: String) -> MarkdownHighlight { var c = self; c.key = k; return c }
}

/// Rendered-text search mapping visible characters back to UTF-8 byte ranges in Markdown source (`rune_kit::markdown::find`).
public enum MarkdownFind {
    /// One piece of a block's visible text and the source bytes it shows (`find.rs` `Seg`).
    struct Seg: Sendable, Hashable {
        var src: Range<Int>
        var out: Range<Int>
        var linear: Bool
    }

    /// A block's visible text, its UTF-8 bytes, and the segments mapping it back to the source.
    struct Visible: Sendable, Hashable {
        var text: String
        var bytes: [UInt8]
        var segs: [Seg]
        var isMermaid = false
    }

    public static func normalizeRanges(_ ranges: [Range<Int>]) -> [Range<Int>] {
        let nonEmpty = ranges.filter { $0.lowerBound < $0.upperBound }
        guard !nonEmpty.isEmpty else { return [] }
        if nonEmpty.count > 1 && zip(nonEmpty, nonEmpty.dropFirst()).allSatisfy({ $0.upperBound < $1.lowerBound }) {
            return nonEmpty
        }
        let sorted = nonEmpty.sorted { ($0.lowerBound, $0.upperBound) < ($1.lowerBound, $1.upperBound) }
        var merged: [Range<Int>] = []
        for r in sorted {
            if let last = merged.last, last.upperBound >= r.lowerBound {
                merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, r.upperBound)
            } else {
                merged.append(r)
            }
        }
        return merged
    }

    /// Searches rendered text across `doc` and returns disjoint merged source UTF-8 byte ranges for each match.
    public static func findAll(
        in src: String,
        doc: MarkdownParsedDoc,
        query: String,
        caseSensitivity: MarkdownCase = .insensitive
    ) -> [[Range<Int>]] {
        guard !query.isEmpty, !src.isEmpty else { return [] }
        let srcBytes = Array(src.utf8)
        var out: [[Range<Int>]] = []
        findInBlocks(srcBytes: srcBytes, blocks: doc.blocks, sources: doc.sources, maps: doc.maps, query: query, caseSensitivity: caseSensitivity, out: &out)
        return out
    }

    /// Flattens each match into its encompassing `start..<end` UTF-8 range in `src`.
    public static func findBounds(
        in src: String,
        doc: MarkdownParsedDoc,
        query: String,
        caseSensitivity: MarkdownCase = .insensitive
    ) -> [Range<Int>] {
        findAll(in: src, doc: doc, query: query, caseSensitivity: caseSensitivity).compactMap { segs in
            guard let lo = segs.map(\.lowerBound).min(), let hi = segs.map(\.upperBound).max(), lo < hi else { return nil }
            return lo..<hi
        }
    }

    /// `rune_kit::markdown::find`: matches of `query` in `src`'s rendered text, from the cached parse.
    public static func find(_ src: String, _ query: String, _ caseSensitivity: MarkdownCase = .insensitive) -> [[Range<Int>]] {
        guard !src.isEmpty, !query.isEmpty else { return [] }
        return find(src, query, caseSensitivity, dialect: .init())
    }

    public static func find(_ src: String, _ query: String, _ caseSensitivity: MarkdownCase = .insensitive,
                            dialect: MarkdownDialect, transform: MarkdownInputTransform? = nil) -> [[Range<Int>]] {
        guard !src.isEmpty, !query.isEmpty else { return [] }
        let doc = MarkdownDocCache.shared.docCached(src, dialect: dialect, transform: transform)
        return findAll(in: src, doc: doc, query: query, caseSensitivity: caseSensitivity)
    }

    /// Bytes of Mermaid sources `mermaidSupported` remembers per execution context (`SUPPORTED_BYTES`, r547).
    internal static let mermaidSupportedBytes: Int = 64 << 10

    private struct SupportedSlot {
        var draws: Bool
        var bytes: Int
        var used: UInt64
    }

    private struct SupportedMemo {
        private var webGeneration = KitMermaid.webReadyGeneration()
        var map: [KitSourceKey: SupportedSlot] = [:]

        private mutating func syncGeneration() {
            let current = KitMermaid.webReadyGeneration()
            if current != webGeneration {
                webGeneration = current
                clear()
            }
        }
        var bytes: Int = 0
        var clock: UInt64 = 0

        mutating func get(_ src: String) -> Bool? {
            syncGeneration()
            let key = KitSourceKey(src)
            guard var slot = map[key] else { return nil }
            clock &+= 1
            slot.used = clock
            map[key] = slot
            return slot.draws
        }

        mutating func insert(_ src: String, draws: Bool) {
            syncGeneration()
            let (entryBytes, overflow) = src.utf8.count.addingReportingOverflow(64)
            guard !overflow, entryBytes <= MarkdownFind.mermaidSupportedBytes else { return }
            clock &+= 1
            let used = clock
            let key = KitSourceKey(src)
            if var slot = map[key] {
                slot.draws = draws
                slot.used = used
                map[key] = slot
                return
            }
            let maxExisting = MarkdownFind.mermaidSupportedBytes - entryBytes
            if bytes > maxExisting {
                evict(toMaxBytes: maxExisting)
            }
            map[key] = SupportedSlot(draws: draws, bytes: entryBytes, used: used)
            bytes += entryBytes
        }

        private mutating func evict(toMaxBytes maxBytes: Int) {
            defer {
                // A single large diagram can evict hundreds of small ones.
                // Rebuild only when the table is sparse enough to matter.
                let target = max(8, map.count * 2)
                if map.capacity > target * 2 {
                    var compact = Dictionary<KitSourceKey, SupportedSlot>(minimumCapacity: target)
                    for (key, entry) in map { compact[key] = entry }
                    map = compact
                }
            }
            if let oldest = map.min(by: { $0.value.used < $1.value.used }),
               max(0, bytes - oldest.value.bytes) <= maxBytes {
                map.removeValue(forKey: oldest.key)
                bytes = max(0, bytes - oldest.value.bytes)
                return
            }
            var order = map.map { ($0.value.used, $0.value.bytes, $0.key) }
            order.sort { $0.0 < $1.0 }
            var rem = bytes
            for (_, b, key) in order {
                if rem <= maxBytes { break }
                map.removeValue(forKey: key)
                rem = max(0, rem - b)
            }
            bytes = rem
        }

        mutating func clear() {
            map.removeAll(keepingCapacity: false)
            bytes = 0
        }
    }

    private final class MermaidSupportedStore: @unchecked Sendable {
        var memo = SupportedMemo()
        var parses: Int = 0
        var restRegistered: Bool = false
    }

    private static func mermaidSupportedStore() -> MermaidSupportedStore {
        let store = runeExecutionLocal(forKey: "rune.kit.markdownFindMermaidSupported", create: MermaidSupportedStore.init)
        if !store.restRegistered {
            store.restRegistered = true
            registerThreadRestHook {
                mermaidSupportedStore().memo.clear()
            }
        }
        return store
    }

    /// Whether `src` draws as a Mermaid diagram, memoised per execution context within
    /// `mermaidSupportedBytes` (64 KiB, counting 64 bytes of overhead per source). A diagram bigger
    /// than the whole memo is asked every time instead of emptying it for every fence that follows.
    internal static func mermaidSupported(_ src: String) -> Bool {
        let store = mermaidSupportedStore()
        if let draws = store.memo.get(src) {
            return draws
        }
        store.parses += 1
        let draws = KitMermaid.supported(src)
        store.memo.insert(src, draws: draws)
        return draws
    }

    internal static func mermaidSupportedParses() -> Int {
        mermaidSupportedStore().parses
    }

    internal static var supportedMemoCapacity: Int { mermaidSupportedStore().memo.map.capacity }

    internal static func mermaidSupportedBytesUsed() -> Int {
        mermaidSupportedStore().memo.bytes
    }

    internal static func resetMermaidSupportedCache() {
        let store = mermaidSupportedStore()
        store.memo.clear()
        store.parses = 0
    }

    /// Calls `f` with each searchable text of `blocks` and its map back to the source, in
    /// document order (`find.rs` `each_text`): paragraphs, headings, image alt text, code and
    /// diff blocks (skipping rendered math fences and supported Mermaid diagrams), table head and
    /// body cells, and the blocks of list items and quotes.
    static func eachText(
        blocks: [MarkdownDocBlock],
        sources: [MarkdownCodeSource] = [],
        maps: [MarkdownBlockMap],
        _ emit: (String, MarkdownSpanMap, Bool) -> Void
    ) {
        func f(_ text: String, _ map: MarkdownSpanMap, isMermaid: Bool = false) {
            emit(text, map, isMermaid)
        }
        var nextSource = 0
        var stack: [([MarkdownDocBlock], [MarkdownBlockMap], Int)] = [(blocks, maps, 0)]
        while !stack.isEmpty {
            let topIdx = stack.count - 1
            let i = stack[topIdx].2
            if i >= stack[topIdx].0.count {
                stack.removeLast()
                continue
            }
            let b = stack[topIdx].0[i]
            let map = i < stack[topIdx].1.count ? stack[topIdx].1[i] : .none
            stack[topIdx].2 = i + 1
            switch (b, map) {
            case let (.para(inl), .inline(m)), let (.heading(_, inl), .inline(m)):
                f(inl.text, m)
            case let (.para(inl), .deepTail(_, m)):
                f(inl.text, m)
            case let (.image(_, alt, _), .inline(m)):
                f(alt, m)
            case let (.code(code), .code(m)):
                let n = nextSource
                nextSource += 1
                if n < sources.count {
                    let src = sources[n]
                    if src.length == code.utf8.count && !src.open && KitMath.isMathFence(src.language) && KitMath.isRendered(code) {
                        continue
                    }
                }
                f(code, m)
            case let (.diff(code), .diff(_, m)), let (.diff(code), .code(m)):
                f(code, m)
            case let (.mermaid(code), .code(m)):
                nextSource += 1
                if mermaidSupported(code) { continue }
                f(code, m, isMermaid: true)
            case let (.table(t), .table(head, rows)):
                for (j, cell) in t.head.enumerated() where j < head.count {
                    f(cell.text, head[j])
                }
                for (ri, row) in t.rows.enumerated() where ri < rows.count {
                    let rmaps = rows[ri]
                    for (j, cell) in row.enumerated() where j < rmaps.count {
                        f(cell.text, rmaps[j])
                    }
                }
            case let (.list(_, items), .list(itemMaps)):
                let limit = min(items.count, itemMaps.count)
                for idx in stride(from: limit - 1, through: 0, by: -1) {
                    stack.append((items[idx], itemMaps[idx], 0))
                }
            case let (.quote(inner), .quote(innerMaps)):
                stack.append((inner, innerMaps, 0))
            case (.code, _), (.mermaid, _):
                nextSource += 1
            default:
                continue
            }
        }
    }

    internal struct PreparedNeedle {
        let caseSensitivity: MarkdownCase
        let query: String
        let foldedBytes: [UInt8]
        let isASCII: Bool
        let lps: [Int]

        init(query: String, caseSensitivity: MarkdownCase) {
            self.caseSensitivity = caseSensitivity
            self.query = query
            if caseSensitivity == .insensitive {
                let folded = MarkdownFind.foldQuery(query)
                let bytes = Array(folded.utf8)
                self.foldedBytes = bytes
                self.isASCII = bytes.allSatisfy { $0 < 0x80 }
                let qLen = bytes.count
                var table = [Int](repeating: 0, count: qLen)
                var lpsLen = 0
                var k = 1
                while k < qLen {
                    if bytes[k] == bytes[lpsLen] {
                        lpsLen += 1
                        table[k] = lpsLen
                        k += 1
                    } else if lpsLen != 0 {
                        lpsLen = table[lpsLen - 1]
                    } else {
                        table[k] = 0
                        k += 1
                    }
                }
                self.lps = table
            } else {
                self.foldedBytes = []
                self.isASCII = false
                self.lps = []
            }
        }
    }

    private static func findInBlocks(
        srcBytes: [UInt8],
        blocks: [MarkdownDocBlock],
        sources: [MarkdownCodeSource],
        maps: [MarkdownBlockMap],
        query: String,
        caseSensitivity: MarkdownCase,
        out: inout [[Range<Int>]]
    ) {
        let needle = PreparedNeedle(query: query, caseSensitivity: caseSensitivity)
        // One buffer for every block's lowercased bytes, reused across a search (`7906ba6b5`).
        var lower: [UInt8] = []
        eachText(blocks: blocks, sources: sources, maps: maps) { text, map, _ in
            if let vis = visible(srcBytes: srcBytes, text: text, map: map) {
                findInVisible(srcBytes: srcBytes, vis: vis, needle: needle, lower: &lower, out: &out)
            }
        }
    }

    /// A text's visible characters and the segments mapping them to the source: the text itself
    /// when its map covers it end to end, else the pieces the map names, joined (`find.rs` `visible`).
    static func visible(srcBytes: [UInt8], text: String, map: MarkdownSpanMap) -> Visible? {
        guard !text.isEmpty, !map.segments.isEmpty else { return nil }

        let textBytes = Array(text.utf8)
        let contiguous = map.segments[0].out.lowerBound == 0 &&
            map.segments[map.segments.count - 1].out.upperBound == textBytes.count &&
            zip(map.segments, map.segments.dropFirst()).allSatisfy { $0.out.upperBound == $1.out.lowerBound }

        var vis: String
        var visBytes: [UInt8]
        var segs: [Seg] = []
        segs.reserveCapacity(map.segments.count)

        if contiguous {
            vis = text
            visBytes = textBytes
            for s in map.segments {
                let linear = isLinearSeg(srcBytes: srcBytes, visBytes: visBytes, sSeg: s.src, oSeg: s.out)
                segs.append(Seg(src: s.src, out: s.out, linear: linear))
            }
        } else {
            vis = ""
            for s in map.segments {
                let o0 = max(0, min(s.out.lowerBound, textBytes.count))
                let o1 = max(o0, min(s.out.upperBound, textBytes.count))
                if o0 < o1 {
                    let slice = String(decoding: textBytes[o0..<o1], as: UTF8.self)
                    let start = vis.utf8.count
                    vis.append(slice)
                    let newOut = start..<vis.utf8.count
                    segs.append(Seg(src: s.src, out: newOut, linear: false))
                }
            }
            visBytes = Array(vis.utf8)
            for idx in segs.indices {
                segs[idx].linear = isLinearSeg(srcBytes: srcBytes, visBytes: visBytes, sSeg: segs[idx].src, oSeg: segs[idx].out)
            }
        }
        guard !vis.isEmpty else { return nil }
        return Visible(text: vis, bytes: visBytes, segs: segs)
    }

    /// Matches of `query` in one block's visible text, mapped back to source ranges (`find.rs` `find_in_visible`).
    static func findInVisible(
        srcBytes: [UInt8],
        vis visible: Visible,
        query: String,
        caseSensitivity: MarkdownCase,
        out: inout [[Range<Int>]]
    ) {
        var lower: [UInt8] = []
        findInVisible(
            srcBytes: srcBytes,
            vis: visible,
            needle: PreparedNeedle(query: query, caseSensitivity: caseSensitivity),
            lower: &lower,
            out: &out
        )
    }

    static func findInVisible(
        srcBytes: [UInt8],
        vis visible: Visible,
        needle: PreparedNeedle,
        lower: inout [UInt8],
        out: inout [[Range<Int>]]
    ) {
        let vis = visible.text
        let visBytes = visible.bytes
        let segs = visible.segs
        var segIdx = 0
        switch needle.caseSensitivity {
        case .sensitive:
            var searchStart = vis.startIndex
            while let r = vis.range(of: needle.query, range: searchStart..<vis.endIndex) {
                let b0 = vis.utf8.distance(from: vis.startIndex, to: r.lowerBound)
                let b1 = vis.utf8.distance(from: vis.startIndex, to: r.upperBound)
                let ranges = mapVisRange(srcBytes: srcBytes, segs: segs, segIdx: &segIdx, vRange: b0..<b1)
                if !ranges.isEmpty { out.append(ranges) }
                searchStart = r.upperBound
            }
        case .insensitive:
            let qBytes = needle.foldedBytes
            let qLen = qBytes.count
            guard qLen > 0 else { return }
            let lps = needle.lps

            // ASCII fast path: reuse one lowercase buffer across blocks without building `fToV`.
            if needle.isASCII && visBytes.allSatisfy({ $0 < 0x80 }) {
                guard visBytes.count >= qLen else { return }
                let haystack: [UInt8]
                if visBytes.contains(where: { (65...90).contains($0) }) {
                    lower.removeAll(keepingCapacity: true)
                    lower.reserveCapacity(visBytes.count)
                    for b in visBytes {
                        lower.append((b >= 65 && b <= 90) ? (b &+ 32) : b)
                    }
                    haystack = lower
                } else {
                    haystack = visBytes
                }
                var i = 0
                var j = 0
                while i < haystack.count {
                    if haystack[i] == qBytes[j] {
                        i += 1
                        j += 1
                        if j == qLen {
                            let v0 = i - qLen
                            let ranges = mapVisRange(srcBytes: srcBytes, segs: segs, segIdx: &segIdx, vRange: v0..<i)
                            if !ranges.isEmpty { out.append(ranges) }
                            j = 0
                        }
                    } else if j != 0 {
                        j = lps[j - 1]
                    } else {
                        i += 1
                    }
                }
                return
            }

            // Case-fold scalar by scalar keeping byte index mapping (handles sigma 'ς'/'σ' + multi-char lowercase)
            var fBytes: [UInt8] = []
            var fToV: [Int] = []
            fBytes.reserveCapacity(visBytes.count)
            fToV.reserveCapacity(visBytes.count + 1)
            var curVByte = 0
            for ch in vis {
                if let ascii = ch.asciiValue {
                    fToV.append(curVByte)
                    fBytes.append((ascii >= 65 && ascii <= 90) ? (ascii + 32) : ascii)
                    curVByte += 1
                    continue
                }
                let chBytes = String(ch).utf8.count
                if ch == "ς" {
                    fToV.append(curVByte)
                    fBytes.append(contentsOf: "σ".utf8)
                } else {
                    var first = true
                    for fc in String(ch).lowercased() {
                        let fcUtf8 = String(fc).utf8
                        fToV.append(first ? curVByte : Int.max)
                        first = false
                        fBytes.append(contentsOf: fcUtf8)
                        for _ in 1..<fcUtf8.count { fToV.append(Int.max) }
                    }
                }
                while fToV.count < fBytes.count { fToV.append(Int.max) }
                curVByte += chBytes
            }
            fToV.append(visBytes.count)

            guard fBytes.count >= qLen else { return }
            var j = 0
            var i = 0
            while i < fBytes.count {
                if fBytes[i] == qBytes[j] {
                    i += 1
                    j += 1
                    if j == qLen {
                        let start = i - qLen
                        let v0 = fToV[start]
                        let v1 = fToV[i]
                        if v0 != Int.max && v1 != Int.max && v0 < v1 {
                            let ranges = mapVisRange(srcBytes: srcBytes, segs: segs, segIdx: &segIdx, vRange: v0..<v1)
                            if !ranges.isEmpty { out.append(ranges) }
                            j = 0
                        } else {
                            j = lps[j - 1]
                        }
                    }
                } else if j != 0 {
                    j = lps[j - 1]
                } else {
                    i += 1
                }
            }
        }
    }

    private static func foldQuery(_ q: String) -> String {
        var out = ""
        for ch in q {
            if ch == "ς" {
                out.append("σ")
            } else {
                out.append(String(ch).lowercased())
            }
        }
        return out
    }

    private static func isLinearSeg(srcBytes: [UInt8], visBytes: [UInt8], sSeg: Range<Int>, oSeg: Range<Int>) -> Bool {
        guard sSeg.count == oSeg.count,
              sSeg.lowerBound >= 0, sSeg.upperBound <= srcBytes.count,
              oSeg.lowerBound >= 0, oSeg.upperBound <= visBytes.count else {
            return false
        }
        if srcBytes[sSeg].elementsEqual(visBytes[oSeg]) {
            return true
        }
        return !sSeg.isEmpty && srcBytes[sSeg.lowerBound] != 0x26
    }

    private static func isUTF8BoundaryBytes(_ bytes: [UInt8], _ byte: Int) -> Bool {
        byte <= 0 || byte >= bytes.count || (bytes[byte] & 0xC0) != 0x80
    }

    static func mapVisRange(srcBytes: [UInt8], segs: [Seg], segIdx: inout Int, vRange: Range<Int>) -> [Range<Int>] {
        while segIdx < segs.count && segs[segIdx].out.upperBound <= vRange.lowerBound {
            segIdx += 1
        }
        var ranges: [Range<Int>] = []
        var j = segIdx
        let srcLen = srcBytes.count
        while j < segs.count && segs[j].out.lowerBound < vRange.upperBound {
            let seg = segs[j]
            let o0 = max(vRange.lowerBound, seg.out.lowerBound)
            let o1 = min(vRange.upperBound, seg.out.upperBound)
            if o0 < o1 {
                let rel0 = o0 - seg.out.lowerBound
                let rel1 = o1 - seg.out.lowerBound
                var s0: Int
                var s1: Int
                if seg.linear && isUTF8BoundaryBytes(srcBytes, seg.src.lowerBound + rel0) && isUTF8BoundaryBytes(srcBytes, seg.src.lowerBound + rel1) {
                    s0 = seg.src.lowerBound + rel0
                    s1 = seg.src.lowerBound + rel1
                } else {
                    s0 = seg.src.lowerBound
                    s1 = seg.src.upperBound
                }
                s0 = min(srcLen, max(seg.src.lowerBound, min(seg.src.upperBound, s0)))
                while s0 > 0 && s0 < srcLen && (srcBytes[s0] & 0xC0) == 0x80 { s0 -= 1 }
                s1 = min(srcLen, max(seg.src.lowerBound, min(seg.src.upperBound, s1)))
                while s1 < srcLen && (srcBytes[s1] & 0xC0) == 0x80 { s1 += 1 }
                if s0 < s1 {
                    if let last = ranges.last, last.upperBound == s0 {
                        ranges[ranges.count - 1] = last.lowerBound..<s1
                    } else if ranges.last.map({ $0.upperBound < s0 }) ?? true {
                        ranges.append(s0..<s1)
                    }
                }
            }
            segIdx = (seg.out.upperBound <= vRange.upperBound) ? (j + 1) : j
            j += 1
        }
        return ranges
    }
}

// MARK: - Plain Text Formatter (`rune_kit::markdown::plain`)

/// Renders a `MarkdownParsedDoc` to clean copyable plain text iteratively (`rune_kit::markdown::plain`, #1122).
public enum MarkdownPlain {
    internal struct QuotePlainKey: Hashable {
        let id: ObjectIdentifier
        let firstTask: Int
        let cols: Int
        let lists: Int
    }

    internal struct QuotePlainEntry {
        let taskDelta: Int
        let breaks: (UInt8, UInt8)
        let text: String
    }

    internal typealias QuotePlainCache = [QuotePlainKey: QuotePlainEntry]

    private struct Piece {
        let breaks: (UInt8, UInt8)
        let text: String
    }

    private enum PlainFrame {
        case blocks(
            blocks: [MarkdownDocBlock],
            maps: [MarkdownBlockMap],
            pre: [MarkdownPreBlock]?,
            idx: Int,
            cols: Int,
            lists: Int,
            lead: (String, UInt8)?
        )
        case list(
            start: UInt64?,
            items: [[MarkdownDocBlock]],
            itemMaps: [[MarkdownBlockMap]],
            preItems: [MarkdownPreItem]?,
            idx: Int,
            cols: Int,
            lists: Int
        )
    }

    public static func render(
        blocks: [MarkdownDocBlock],
        tasks: [MarkdownTaskState?] = [],
        nextTask: inout Int
    ) -> String {
        var cache: QuotePlainCache = [:]
        return renderCached(
            quotePre: nil,
            blocks: blocks,
            maps: [],
            pre: nil,
            tasks: tasks,
            nextTask: &nextTask,
            cols: 0,
            lists: 0,
            cache: &cache
        )
    }

    public static func render(_ doc: MarkdownParsedDoc) -> String {
        var next = 0
        var cache: QuotePlainCache = [:]
        return renderCached(
            quotePre: nil,
            blocks: doc.blocks,
            maps: doc.maps,
            pre: nil,
            tasks: doc.tasks,
            nextTask: &next,
            cols: 0,
            lists: 0,
            cache: &cache
        )
    }

    internal static func renderCached(
        quotePre: MarkdownPreBlock?,
        blocks: [MarkdownDocBlock],
        maps: [MarkdownBlockMap],
        pre: [MarkdownPreBlock]?,
        tasks: [MarkdownTaskState?],
        nextTask: inout Int,
        cols: Int,
        lists: Int,
        cache: inout QuotePlainCache
    ) -> String {
        guard !blocks.isEmpty else { return "" }
        let firstTask = nextTask
        let cacheKey = quotePre.map { QuotePlainKey(id: ObjectIdentifier($0), firstTask: firstTask, cols: cols, lists: lists) }
        if let key = cacheKey, let hit = cache[key] {
            nextTask = firstTask + hit.taskDelta
            return hit.text
        }
        if blocks.count == 1, case let .quote(grand) = blocks[0] {
            if grand.isEmpty { return "" }
            if let childPre = pre?.first,
               let hit = cache[QuotePlainKey(id: ObjectIdentifier(childPre), firstTask: firstTask, cols: cols, lists: lists)] {
                if let key = cacheKey { cache[key] = hit }
                nextTask = firstTask + hit.taskDelta
                return hit.text
            }
        }

        var pieces: [Piece] = []
        plainIter(
            rootBlocks: blocks,
            rootMaps: maps,
            rootPre: pre,
            tasks: tasks,
            task: &nextTask,
            rootCols: cols,
            rootLists: lists,
            rootLead: nil,
            cache: cache,
            out: &pieces
        )
        let bounds: (UInt8, UInt8) = if let f = pieces.first, let l = pieces.last {
            (f.breaks.0, l.breaks.1)
        } else {
            (0, 0)
        }
        var out = ""
        let cap = pieces.reduce(0) { $0 + $1.text.utf8.count + 2 }
        out.reserveCapacity(cap)
        var after: UInt8 = 0
        for (i, p) in pieces.enumerated() {
            if i > 0 {
                let n = Int(max(after, p.breaks.0))
                if n > 0 { out.append(String(repeating: "\n", count: n)) }
            }
            out.append(p.text)
            after = p.breaks.1
        }
        if let key = cacheKey {
            let delta = max(0, nextTask - firstTask)
            cache[key] = QuotePlainEntry(taskDelta: delta, breaks: bounds, text: out)
        }
        return out
    }

    private static func plainIter(
        rootBlocks: [MarkdownDocBlock],
        rootMaps: [MarkdownBlockMap],
        rootPre: [MarkdownPreBlock]?,
        tasks: [MarkdownTaskState?],
        task: inout Int,
        rootCols: Int,
        rootLists: Int,
        rootLead: (String, UInt8)?,
        cache: QuotePlainCache,
        out: inout [Piece]
    ) {
        var stack: [PlainFrame] = [
            .blocks(blocks: rootBlocks, maps: rootMaps, pre: rootPre, idx: 0, cols: rootCols, lists: rootLists, lead: rootLead)
        ]
        while !stack.isEmpty {
            let topIdx = stack.count - 1
            switch stack[topIdx] {
            case let .blocks(blocks, maps, pre, idx, cols, lists, lead):
                if idx >= blocks.count {
                    stack.removeLast()
                    continue
                }
                let b = blocks[idx]
                let m: MarkdownBlockMap? = idx < maps.count ? maps[idx] : nil
                let p: MarkdownPreBlock? = pre.flatMap { idx < $0.count ? $0[idx] : nil }
                stack[topIdx] = .blocks(blocks: blocks, maps: maps, pre: pre, idx: idx + 1, cols: cols, lists: lists, lead: nil)
                let here = lead

                switch (b, m) {
                case let (.para(inl), .deepTail):
                    let pad = String(repeating: " ", count: cols)
                    var text = ""
                    text.reserveCapacity(inl.text.utf8.count + 16)
                    let lines = inl.text.split(separator: "\n", omittingEmptySubsequences: false)
                    for (j, line) in lines.enumerated() {
                        if j > 0 { text.append("\n") }
                        text.append(pad)
                        text.append(contentsOf: line)
                    }
                    out.append(Piece(breaks: (2, 2), text: text))
                case let (.para(inl), _), let (.heading(_, inl), _):
                    let text = MarkdownInline.unpadded(inl.text)
                    if let (marker, before) = here {
                        out.append(Piece(breaks: (before, 1), text: marker + text))
                    } else {
                        out.append(Piece(breaks: (2, 2), text: text))
                    }
                case let (.code(s), _), let (.diff(s), _), let (.mermaid(s), _):
                    var trimmed = s
                    while trimmed.hasSuffix("\n") { trimmed.removeLast() }
                    out.append(Piece(breaks: (2, 2), text: trimmed))
                case let (.quote(inner), mapOpt):
                    if inner.isEmpty { continue }
                    if here == nil, let p,
                       let hit = cache[QuotePlainKey(id: ObjectIdentifier(p), firstTask: task, cols: cols, lists: lists)] {
                        task += hit.taskDelta
                        if !hit.text.isEmpty {
                            out.append(Piece(breaks: hit.breaks, text: hit.text))
                        }
                        continue
                    }
                    let innerMaps: [MarkdownBlockMap] = if case let .quote(im) = mapOpt { im } else { [] }
                    stack.append(.blocks(blocks: inner, maps: innerMaps, pre: p?.inner, idx: 0, cols: cols, lists: lists, lead: here))
                case let (.list(start, items), mapOpt):
                    let itemMaps: [[MarkdownBlockMap]] = if case let .list(im) = mapOpt { im } else { [] }
                    stack.append(.list(start: start, items: items, itemMaps: itemMaps, preItems: p?.items, idx: 0, cols: cols, lists: lists))
                case let (.table(t), _):
                    var text = ""
                    let bytes = t.head.reduce(0) { $0 + $1.text.utf8.count + 1 }
                    text.reserveCapacity(t.rows.reduce(bytes) { sum, row in
                        row.reduce(sum) { $0 + $1.text.utf8.count + 1 }
                    })
                    func appendRow(_ cells: [MarkdownInline]) {
                        for (column, cell) in cells.enumerated() {
                            if column != 0 { text.append("\t") }
                            text.append(MarkdownInline.unpadded(cell.text))
                        }
                    }
                    appendRow(t.head)
                    for row in t.rows {
                        text.append("\n")
                        appendRow(row)
                    }
                    out.append(Piece(breaks: (1, 1), text: text))
                case (.image, _), (.rule, _):
                    break
                }

            case let .list(start, items, itemMaps, preItems, idx, cols, lists):
                if idx >= items.count {
                    stack.removeLast()
                    continue
                }
                let k = idx
                stack[topIdx] = .list(start: start, items: items, itemMaps: itemMaps, preItems: preItems, idx: k + 1, cols: cols, lists: lists)
                let itemBlocks = items[k]
                let imap = k < itemMaps.count ? itemMaps[k] : []
                let ipre = preItems.flatMap { k < $0.count ? $0[k].inner : nil }
                if imap.count == 1, case .deepTail = imap[0] {
                    task += 1
                    stack.append(.blocks(blocks: itemBlocks, maps: imap, pre: ipre, idx: 0, cols: cols, lists: lists + 1, lead: nil))
                    continue
                }
                let taskBox: MarkdownTaskBoxState? = task < tasks.count ? tasks[task]?.state : nil
                task += 1
                let markText: String
                let markWidth: Int
                if let state = taskBox {
                    markText = "- \(state.marker) "
                    markWidth = 2
                } else if let n = start {
                    let num = n + UInt64(k)
                    markText = "\(num). "
                    markWidth = String(num).count + 2
                } else {
                    markText = "- "
                    markWidth = 2
                }
                let marker = String(repeating: " ", count: cols) + markText
                let before: UInt8 = (k == 0 && lists == 0) ? 2 : 1
                stack.append(.blocks(
                    blocks: itemBlocks,
                    maps: imap,
                    pre: ipre,
                    idx: 0,
                    cols: cols + markWidth,
                    lists: lists + 1,
                    lead: (marker, before)
                ))
            }
        }
    }
}

// MARK: - Cache (`rune_kit::markdown::cache`)

private struct ParsedSlice {
    let doc: MarkdownParsedDoc
    let edited: Bool
    let hasReferences: Bool
    let patchStart: Int?
}

private let markdownItemKeys = (0..<64).map { "i\($0)" }

@inline(__always)
private func markdownItemKey(_ index: Int) -> String {
    markdownItemKeys.indices.contains(index) ? markdownItemKeys[index] : "i\(index)"
}

private func markdownMayDefineReferences(in bytes: Substring.UTF8View) -> Bool {
    var bracket = false
    for byte in bytes {
        if bracket && byte == 0x3A { return true }
        bracket = byte == 0x5D
    }
    return false
}

/// Thread-safe LRU cache for parsed Markdown documents with incremental cut reuse, precomputed
/// 128-bit block digests (`PreBlock`), and streaming EOF deep-tail extension (`rune_kit::markdown::cache`).
public final class MarkdownDocCache: @unchecked Sendable {
    private final class RestFlag: @unchecked Sendable {
        var registered = false
    }

    private static func ensureRestHook() {
        let flag = runeExecutionLocal(forKey: "rune.kit.markdownCacheRestRegistered", create: RestFlag.init)
        if !flag.registered {
            flag.registered = true
            registerThreadRestHook {
                MarkdownDocCache.shared.rest()
                MarkdownDocCache.sharedStream.rest()
            }
            registerThreadTrimHook {
                MarkdownDocCache.shared.trimUnused()
                MarkdownDocCache.sharedStream.trimUnused()
            }
        }
    }

    public static var shared: MarkdownDocCache {
        ensureRestHook()
        return runeExecutionLocal(forKey: "rune.kit.markdown", create: { MarkdownDocCache() })
    }

    public static var sharedStream: MarkdownDocCache {
        ensureRestHook()
        return runeExecutionLocal(forKey: "rune.kit.streamingMarkdown", create: { MarkdownDocCache(budgetBytes: 1 << 20) })
    }

    private struct Mode: Hashable, Sendable {
        let dialect: MarkdownDialect
        let streaming: Bool
        var transform: MarkdownDigest128? = nil
    }

    private struct Key: Hashable, Sendable {
        let text: MarkdownCacheSourceKey
        let mode: Mode
    }

    private struct ParsedEntry: Sendable {
        var doc: MarkdownParsedDoc
        var meta: [MarkdownPreBlock]
        /// When `src` ended inside an active `MarkdownBlockMap.deepTail` at EOF, holds
        /// `(cutStart, minCols)` so streamed tokens extending that tail update only the leaf.
        var eofDeepTail: (cutStart: Int, minCols: Int)?
        var edited: Bool
        var hasReferences: Bool
        var eofScan: MarkdownReferenceScan
        var tableTail: MarkdownTableTail?
        var lastNewline: Int?
        var childBytes: Int
        var generation = MarkdownDocumentGeneration()
        var chunks = MarkdownChunkIndex()

        var bodyBytes: Int { childBytes + MarkdownCacheBytes.topLevel(doc, meta) + chunks.heapBytes }

        mutating func trimSlack() {
            MarkdownCacheBytes.trimSlack(&doc.blocks)
            MarkdownCacheBytes.trimSlack(&doc.sources)
            MarkdownCacheBytes.trimSlack(&doc.tasks)
            MarkdownCacheBytes.trimSlack(&doc.cuts)
            MarkdownCacheBytes.trimSlack(&doc.blockStarts)
            MarkdownCacheBytes.trimSlack(&doc.maps)
            MarkdownCacheBytes.trimSlack(&meta)
            chunks.trimSlack()
        }

        mutating func syncChunks(reparsed: Int) {
            chunks.sync(validBlocks: doc.blocks.count - reparsed, doc: doc, meta: meta)
        }

        mutating func noteAppend(_ source: String, from oldLength: Int) {
            generation = MarkdownDocumentGeneration()
            let bytes = source.utf8
            let oldEnd = bytes.index(bytes.startIndex, offsetBy: oldLength)
            if let newline = bytes[oldEnd...].lastIndex(of: 10) {
                lastNewline = bytes.distance(from: bytes.startIndex, to: newline)
            }
        }
    }

    private let lock = NSLock()
    internal static let gauge = MemoryGauge.heap("rune.kit.markdown")
    private let docs: BudgetCache<Key, ParsedEntry>
    private let verified: BudgetCache<VerifiedKey, VerifiedEntry>
    private var maxLength = 0
    private var copiedBytes = 0
    private var verifiedHits = 0
    private var parsedBytes = 0
    private var scannedBytes = 0
    private var hashedBytes = 0
    private struct VerifiedKey: Sendable, Hashable {
        let sourceID: UInt64
        let mode: Mode
    }

    private struct VerifiedEntry: Sendable {
        var epoch: UInt64
        var length: Int
        var parsed: ParsedEntry
        var backing: MarkdownEpochBacking?

        mutating func trimSlack() -> Int {
            parsed.trimSlack()
            backing?.trimSlack()
            return bytes
        }

        var bytes: Int {
            let slot = MemoryLayout<Self>.stride + MemoryLayout<VerifiedKey>.stride + 64
            return slot + parsed.bodyBytes + (backing?.heapBytes ?? 0)
        }
    }
    private struct Previous {
        let key: Key
        let hash: MarkdownSourceHash
    }

    /// How many recently parsed streams a next string may extend (upstream `cache::RECENT`). Two
    /// views streaming side by side (a lab's columns, GrowThenShow) alternate strings, so one
    /// remembered source would thrash both back to a whole parse on every chunk; four hold each
    /// view's last two prefixes.
    static let recentLimit = 4

    /// A bounded ring also bounds source retention when transform keys vary.
    private var recent: [Previous] = []
    private var fullParses = 0
    private var extensions = 0
    private var reparsedBlocksCount = 0

    public convenience init(capacity: Int = .max, budgetBytes: Int = 4 << 20) {
        self.init(capacity: capacity, budgetBytes: budgetBytes, frameGeneration: Rune.commitGeneration,
                  localClock: false)
    }

    // Explicit clocks are independent of Rune's process-wide commit IDs.
    // A live sibling with the same numeric ID must not pin a local cache.
    convenience init(capacity: Int = .max, budgetBytes: Int, frameGeneration: @escaping @Sendable () -> UInt64) {
        self.init(capacity: capacity, budgetBytes: budgetBytes, frameGeneration: frameGeneration, localClock: true)
    }

    private init(
        capacity: Int, budgetBytes: Int, frameGeneration: @escaping @Sendable () -> UInt64, localClock: Bool
    ) {
        let budget = max(0, budgetBytes)
        let verifiedBudget = min(1 << 20, max(1, budget / 4))
        docs = BudgetCache(limitBytes: max(1, budget - verifiedBudget), entryLimit: capacity,
                           frameGeneration: frameGeneration, perRuntime: localClock, gauge: Self.gauge)
        verified = BudgetCache(limitBytes: verifiedBudget, entryLimit: min(16, capacity), frameGeneration: frameGeneration,
                               perRuntime: localClock, gauge: Self.gauge, strictLimit: true)
    }

    public var currentEntryCount: Int { docs.count + verified.count }
    public var estimatedBytes: Int { docs.bytes + verified.bytes }
    internal var verifiedCount: Int { verified.count }
    internal var verifiedBytes: Int { verified.bytes }
    internal var verifiedCapacity: Int { verified.capacity }
    internal var recentCapacity: Int { lock.withLock { recent.capacity } }
    internal func verifiedCapacities(_ key: StreamSourceKey) -> [Int]? {
        let slot = VerifiedKey(sourceID: key.sourceID, mode: Mode(dialect: .init(), streaming: true))
        return lock.withLock {
            guard let entry = verified.peek(slot), entry.epoch == key.epoch else { return nil }
            return [entry.parsed.doc.blocks.capacity, entry.parsed.doc.maps.capacity,
                    entry.parsed.meta.capacity, entry.backing?.heapBytes ?? 0]
        }
    }
    internal var gaugeBytes: Int { docs.gaugeBytes + verified.gaugeBytes }
    internal var tableBytes: Int { docs.tableBytes + verified.tableBytes }
    internal var gaugePayloadBytes: Int { docs.gaugePayloadBytes + verified.gaugePayloadBytes }
    internal var verifiedHitCount: Int { lock.withLock { verifiedHits } }
    internal var sourceCopiedBytes: Int { lock.withLock { copiedBytes } }
    internal var reparsedBytes: Int { lock.withLock { parsedBytes } }
    internal func cachedChildBytes(_ source: String, streaming: Bool) -> Int? {
        let mode = Mode(dialect: .init(), streaming: streaming)
        return docs.peek(Key(text: MarkdownCacheSourceKey(source), mode: mode))?.childBytes
    }

    internal var scannedReferenceBytes: Int { lock.withLock { scannedBytes } }
    internal var hashedSourceBytes: Int { lock.withLock { hashedBytes } }
    public var fullParseCount: Int { lock.withLock { fullParses } }
    public var incrementalExtendCount: Int { lock.withLock { extensions } }
    public var reparsedBlockCount: Int { lock.withLock { reparsedBlocksCount } }

    public func rest() {
        lock.withLock {
            docs.rest()
            verified.rest()
            verified.compactPayloads(quietOnly: false) { $0.trimSlack() }
            prune()
        }
    }

    public func trimUnused() { trimUnused(atWall: nil) }

    internal func trimUnused(atWall wall: TimeInterval?) {
        lock.withLock {
            if let wall {
                docs.trimUnused(atWall: wall)
                verified.trimUnused(atWall: wall)
            } else {
                docs.trimUnused()
                verified.trimUnused()
            }
            verified.compactPayloads(quietOnly: true, atWall: wall) { $0.trimSlack() }
            prune()
        }
    }

    private func prune() {
        recent.removeAll { docs.peek($0.key) == nil }
        if recent.isEmpty { recent = [] }
        else if recent.capacity > Self.recentLimit { MarkdownCacheBytes.trimSlack(&recent) }
        maxLength = docs.keys.map { $0.text.source.utf8.count }.max() ?? 0
    }

    public func reset() {
        lock.withLock {
            docs.clear()
            verified.clear()
            maxLength = 0
            verifiedHits = 0
            copiedBytes = 0
            parsedBytes = 0
            scannedBytes = 0
            hashedBytes = 0
            recent.removeAll()
            fullParses = 0
            extensions = 0
            reparsedBlocksCount = 0
        }
    }

    public func peek(_ source: String, autolink: Bool = true, streaming: Bool? = nil, hardBreaks: Bool = false) -> MarkdownParsedDoc? {
        peek(source, dialect: .init(autolink: autolink, hardBreaks: hardBreaks), streaming: streaming)
    }

    public func peek(_ source: String, dialect: MarkdownDialect, streaming: Bool? = nil, transform: MarkdownInputTransform? = nil) -> MarkdownParsedDoc? {
        let text = MarkdownCacheSourceKey(source)
        if let streaming {
            return docs.peek(Key(text: text, mode: Mode(dialect: dialect, streaming: streaming, transform: transform?.id)))?.doc
        }
        return docs.peek(Key(text: text, mode: Mode(dialect: dialect, streaming: false, transform: transform?.id)))?.doc
            ?? docs.peek(Key(text: text, mode: Mode(dialect: dialect, streaming: true, transform: transform?.id)))?.doc
    }

    public func streamCached(_ source: String, autolink: Bool = true, hardBreaks: Bool = false) -> MarkdownParsedDoc {
        cachedWithMeta(source, dialect: .init(autolink: autolink, hardBreaks: hardBreaks), streaming: true).doc
    }

    public func docCached(_ source: String, autolink: Bool = true, hardBreaks: Bool = false) -> MarkdownParsedDoc {
        cachedWithMeta(source, dialect: .init(autolink: autolink, hardBreaks: hardBreaks), streaming: false).doc
    }

    internal func streamCachedWithMeta(_ source: String, autolink: Bool = true, hardBreaks: Bool = false) -> (doc: MarkdownParsedDoc, meta: [MarkdownPreBlock]) {
        cachedWithMeta(source, dialect: .init(autolink: autolink, hardBreaks: hardBreaks), streaming: true)
    }

    internal func docCachedWithMeta(_ source: String, autolink: Bool = true, hardBreaks: Bool = false) -> (doc: MarkdownParsedDoc, meta: [MarkdownPreBlock]) {
        cachedWithMeta(source, dialect: .init(autolink: autolink, hardBreaks: hardBreaks), streaming: false)
    }

    public func docCached(_ source: String, dialect: MarkdownDialect, transform: MarkdownInputTransform? = nil) -> MarkdownParsedDoc {
        cachedWithMeta(source, dialect: dialect, streaming: false, transform: transform).doc
    }

    public func streamCached(_ source: String, dialect: MarkdownDialect, transform: MarkdownInputTransform? = nil) -> MarkdownParsedDoc {
        cachedWithMeta(source, dialect: dialect, streaming: true, transform: transform).doc
    }

    public func docCached(_ source: String, key: StreamSourceKey, dialect: MarkdownDialect = .init(),
                          transform: MarkdownInputTransform? = nil) -> MarkdownParsedDoc {
        cachedWithMeta(source, dialect: dialect, streaming: false, transform: transform, streamKey: key).doc
    }

    public func streamCached(_ source: String, key: StreamSourceKey, dialect: MarkdownDialect = .init(),
                             transform: MarkdownInputTransform? = nil) -> MarkdownParsedDoc {
        cachedWithMeta(source, dialect: dialect, streaming: true, transform: transform, streamKey: key).doc
    }

    internal func cachedWithMeta(
        _ source: String, dialect: MarkdownDialect, streaming: Bool, transform: MarkdownInputTransform? = nil,
        streamKey: StreamSourceKey? = nil, copySource: Bool = false, textLinks: MarkdownTextLinks? = nil
    ) -> (doc: MarkdownParsedDoc, meta: [MarkdownPreBlock]) {
        let result = cachedWithChunks(source, dialect: dialect, streaming: streaming, transform: transform,
                                      streamKey: streamKey, copySource: copySource, textLinks: textLinks)
        return (result.doc, result.meta)
    }

    internal func cachedWithChunks(
        _ source: String, dialect: MarkdownDialect, streaming: Bool, transform: MarkdownInputTransform? = nil,
        streamKey: StreamSourceKey? = nil, copySource: Bool = false, textLinks: MarkdownTextLinks? = nil
    ) -> MarkdownTextLinks.Document {
        let entry = parsedEntry(source, dialect: dialect, streaming: streaming, transform: transform,
                                streamKey: streamKey, copySource: copySource)
        if let textLinks {
            return textLinks.apply(entry.doc, entry.meta, chunks: entry.chunks, generation: entry.generation)
        }
        return (entry.doc, entry.meta, entry.chunks)
    }

    private func parsedEntry(
        _ source: String, dialect: MarkdownDialect, streaming: Bool, transform: MarkdownInputTransform?,
        streamKey: StreamSourceKey?, copySource: Bool
    ) -> ParsedEntry {
        let mode = Mode(dialect: dialect, streaming: streaming, transform: transform?.id)
        lock.lock()
        defer { lock.unlock() }

        func parse(_ slice: String) -> ParsedSlice {
            parsedBytes &+= slice.utf8.count
            // Transforms may query this same cache. Keep callbacks and parsing
            // outside the lock and publish the completed snapshot atomically.
            lock.unlock()
            defer { lock.lock() }
            return MarkdownParser.parseSlice(slice, dialect: dialect, streaming: streaming, transform: transform)
        }
        if let proof = streamKey, proof.len == source.utf8.count {
            return cachedVerified(source, key: proof, mode: mode, copySource: copySource, transform: transform, parse: parse)
        }
        let grown = recent
            .filter { $0.key.mode == mode && $0.key.text.isPrefix(of: source) }
            .sorted { $0.hash.length > $1.hash.length }
        var hash = grown.first?.hash ?? MarkdownSourceHash()
        hashedBytes &+= source.utf8.count - hash.length
        let key = Key(text: hash.finish(source), mode: mode)
        if source.utf8.count <= maxLength, let hit = docs.get(key) { return hit }

        // Try the longest surviving prefix first. Two streams can grow side by
        // side, and any of their older documents may still be visible this frame.
        var extended: ParsedEntry?
        var requiresFullParse = false
        for candidate in grown {
            guard var base = docs.usedNow(candidate.key) ? docs.peek(candidate.key) : docs.take(candidate.key) else { continue }
            if let reparsed = tryExtend(
                base: &base, baseLen: candidate.hash.length, source: source, streaming: streaming,
                transform: transform, requireFullParse: { requiresFullParse = true }, parse: parse
            ) {
                if streaming { base.syncChunks(reparsed: reparsed) }
                extended = base
                extensions += 1
                reparsedBlocksCount += reparsed
                break
            }
            // Earlier prefixes can remain pinned by the current commit. An older
            // scan may mistake a literal HTML fence for code and miss this link.
            if requiresFullParse { break }
        }
        let entry = extended ?? parseFull(source, streaming: streaming, parse: parse)
        // A stream's earlier strings are dead once it grows, unless something drew one this
        // commit; left in, a long stream would fill the budget with its prefixes.
        for candidate in grown where !docs.usedNow(candidate.key) {
            docs.remove(candidate.key)
            recent.removeAll { $0.key == candidate.key }
        }
        let overhead = MemoryLayout<Key>.stride + MemoryLayout<ParsedEntry>.stride + 64
        let evicted = docs.insert(key, value: entry, bytes: entry.bodyBytes + overhead + source.utf8.count)
        if evicted { prune() }
        if !evicted || docs.peek(key) != nil {
            maxLength = max(maxLength, source.utf8.count)
            remember(Previous(key: key, hash: hash))
        }
        return entry
    }

    /// Streaming and regular parses each retain up to four recent prefixes.
    private func remember(_ previous: Previous) {
        recent.removeAll { $0.key == previous.key }
        let streaming = previous.key.mode.streaming
        if recent.lazy.filter({ $0.key.mode.streaming == streaming }).count >= Self.recentLimit,
           let oldest = recent.lastIndex(where: { $0.key.mode.streaming == streaming }) {
            recent.remove(at: oldest)
        }
        recent.insert(previous, at: 0)
    }

    /// The sources in the recent ring for `streaming` mode, newest first (test hook for upstream
    /// `Cache::recent`).
    internal func recentSources(streaming: Bool = true, autolink: Bool = true, hardBreaks: Bool = false) -> [String] {
        let mode = Mode(dialect: .init(autolink: autolink, hardBreaks: hardBreaks), streaming: streaming)
        return lock.withLock { recent.filter { $0.key.mode == mode }.map { $0.key.text.source } }
    }

    private func parseFull(_ source: String, streaming: Bool, parse: (String) -> ParsedSlice) -> ParsedEntry {
        let slice = parse(source)
        let doc = slice.doc
        let meta = MarkdownMemoMeta.precomputeBlocks(doc.blocks, maps: doc.maps)
        let eof = slice.edited ? nil : Self.detectEofDeepTail(source: source, blocks: doc.blocks, maps: doc.maps)
        let bytes = source.utf8
        let last = bytes.lastIndex(of: 10).map { bytes.distance(from: bytes.startIndex, to: $0) }
        fullParses += 1
        reparsedBlocksCount += doc.blocks.count
        var scan = MarkdownReferenceScan()
        let table = slice.edited || slice.hasReferences ? nil : MarkdownTableTail.detect(
            source, doc: doc, patchStart: slice.patchStart, streaming: streaming,
            patched: { parse($0).patchStart != nil }
        )
        if !slice.hasReferences { advance(&scan, source, from: table?.tailStart ?? doc.cuts.last?.at ?? 0) }
        var entry = ParsedEntry(doc: doc, meta: meta, eofDeepTail: eof,
                           edited: slice.edited, hasReferences: slice.hasReferences, eofScan: scan,
                           tableTail: table, lastNewline: last,
                           childBytes: MarkdownCacheBytes.suffix(doc, meta, blockIndex: 0, sourceIndex: 0))
        if streaming { entry.syncChunks(reparsed: doc.blocks.count) }
        return entry
    }

    /// Length and epoch are supplied by an append-only owner. In particular,
    /// never construct a full-source hash key on an exact hit or extension.
    private func cachedVerified(
        _ source: String, key: StreamSourceKey, mode: Mode, copySource: Bool,
        transform: MarkdownInputTransform?, parse: (String) -> ParsedSlice
    ) -> ParsedEntry {
        let slot = VerifiedKey(sourceID: key.sourceID, mode: mode)
        let previous = verified.peek(slot).map { ($0.epoch, $0.length) }
        let resolution = MarkdownStreamResolution.resolve(
            epoch: previous?.0, length: previous?.1, proof: key, byteCount: source.utf8.count
        )
        if resolution == .exact, var current = verified.get(slot) {
            if copySource && current.backing == nil {
                current.backing = MarkdownEpochBacking(source)
                copiedBytes &+= key.len
                verified.insert(slot, value: current, bytes: current.bytes)
            }
            verifiedHits += 1
            return current.parsed
        }

        if case let .append(oldLength) = resolution, var current = verified.take(slot) {
            if !current.parsed.edited,
               let count = tryExtend(
                    base: &current.parsed, baseLen: oldLength, source: source, streaming: mode.streaming,
                    transform: transform, allowEdited: false, parse: parse
               ) {
                if mode.streaming { current.parsed.syncChunks(reparsed: count) }
                extensions += 1
                reparsedBlocksCount += count
            } else {
                current.parsed = parseFull(source, streaming: mode.streaming, parse: parse)
            }
            if copySource {
                if current.backing?.append(source, from: oldLength) == true {
                    copiedBytes &+= key.len - oldLength
                } else {
                    current.backing = MarkdownEpochBacking(source)
                    copiedBytes &+= key.len
                }
            } else {
                current.backing = nil
            }
            current.length = key.len
            verified.insert(slot, value: current, bytes: current.bytes)
            return current.parsed
        }

        _ = verified.remove(slot)
        let saved: ParsedEntry?
        if key.len <= maxLength {
            hashedBytes &+= key.len
            saved = docs.get(Key(text: MarkdownCacheSourceKey(source), mode: mode))
        } else {
            saved = nil
        }
        let parsed = saved ?? parseFull(source, streaming: mode.streaming, parse: parse)
        let current = VerifiedEntry(epoch: key.epoch, length: key.len, parsed: parsed,
                                    backing: copySource ? MarkdownEpochBacking(source) : nil)
        if copySource { copiedBytes &+= key.len }
        verified.insert(slot, value: current, bytes: current.bytes)
        return parsed
    }

    internal func copySource(
        _ source: String, key: StreamSourceKey?, dialect: MarkdownDialect, streaming: Bool,
        transform: MarkdownInputTransform?
    ) -> MarkdownCopySource {
        guard let key, key.len == source.utf8.count else { return .owned(source) }
        let mode = Mode(dialect: dialect, streaming: streaming, transform: transform?.id)
        let slot = VerifiedKey(sourceID: key.sourceID, mode: mode)
        guard let entry = verified.peek(slot), entry.length == key.len, entry.epoch == key.epoch,
              let backing = entry.backing else { return .owned(source) }
        return .stream(backing, key.len)
    }

    private static func detectEofDeepTail(
        source: String,
        blocks: [MarkdownDocBlock],
        maps: [MarkdownBlockMap]
    ) -> (cutStart: Int, minCols: Int)? {
        guard var b = blocks.last, var m = maps.last else { return nil }
        while true {
            switch (b, m) {
            case let (.list(_, items), .list(imaps)):
                guard let nb = items.last?.last, let nm = imaps.last?.last else { return nil }
                b = nb
                m = nm
            case let (.quote(inner), .quote(imaps)):
                guard let nb = inner.last, let nm = imaps.last else { return nil }
                b = nb
                m = nm
            case let (.para, .deepTail(_, spanMap)):
                guard let firstSrc = spanMap.segments.first?.src,
                      let lastSrc = spanMap.segments.last?.src else { return nil }
                var text = source
                return text.withUTF8 { MarkdownDeepTail.detect($0, first: firstSrc, last: lastSrc) }
            default:
                return nil
            }
        }
    }

    /// Replaces the trailing `DeepTail` leaf iteratively (`O(1)` call stack).
    private static func replaceEofDeepTail(
        blocks: inout [MarkdownDocBlock],
        maps: inout [MarkdownBlockMap],
        newBlock: MarkdownDocBlock,
        newMap: MarkdownBlockMap
    ) -> Bool {
        enum SpineStep {
            case quote(blocks: [MarkdownDocBlock], maps: [MarkdownBlockMap])
            case list(start: UInt64?, items: [[MarkdownDocBlock]], itemMaps: [[MarkdownBlockMap]], lastItemBlocks: [MarkdownDocBlock], lastItemMaps: [MarkdownBlockMap])
        }
        guard !blocks.isEmpty, blocks.count == maps.count else { return false }
        var curBlock = blocks[blocks.count - 1]
        var curMap = maps[maps.count - 1]
        var spine: [SpineStep] = []
        while true {
            switch (curBlock, curMap) {
            case let (.list(start, items), .list(imaps)):
                guard let lastItem = items.last, let lastItemMap = imaps.last,
                      !lastItem.isEmpty, lastItem.count == lastItemMap.count else { return false }
                spine.append(.list(start: start, items: items, itemMaps: imaps, lastItemBlocks: lastItem, lastItemMaps: lastItemMap))
                curBlock = lastItem[lastItem.count - 1]
                curMap = lastItemMap[lastItemMap.count - 1]
            case let (.quote(inner), .quote(imaps)):
                guard !inner.isEmpty, inner.count == imaps.count else { return false }
                spine.append(.quote(blocks: inner, maps: imaps))
                curBlock = inner[inner.count - 1]
                curMap = imaps[imaps.count - 1]
            case (.para, .deepTail):
                curBlock = newBlock
                curMap = newMap
                while let step = spine.popLast() {
                    switch step {
                    case var .quote(qBlocks, qMaps):
                        qBlocks[qBlocks.count - 1] = curBlock
                        qMaps[qMaps.count - 1] = curMap
                        curBlock = .quote(qBlocks)
                        curMap = .quote(qMaps)
                    case let .list(start, itemsVal, imapsVal, lastItemBlocksVal, lastItemMapsVal):
                        var items = itemsVal
                        var imaps = imapsVal
                        var lastItemBlocks = lastItemBlocksVal
                        var lastItemMaps = lastItemMapsVal
                        lastItemBlocks[lastItemBlocks.count - 1] = curBlock
                        lastItemMaps[lastItemMaps.count - 1] = curMap
                        items[items.count - 1] = lastItemBlocks
                        imaps[imaps.count - 1] = lastItemMaps
                        curBlock = .list(start: start, items: items)
                        curMap = .list(imaps)
                    }
                }
                blocks[blocks.count - 1] = curBlock
                maps[maps.count - 1] = curMap
                return true
            default:
                return false
            }
        }
    }

    private static func replaceEofDeepTailMeta(
        baseMeta: [MarkdownPreBlock],
        blocks: [MarkdownDocBlock],
        maps: [MarkdownBlockMap]
    ) -> [MarkdownPreBlock]? {
        enum Spine {
            case quote(MarkdownPreBlock)
            case list(UInt64?, MarkdownPreBlock, MarkdownPreItem)
        }
        guard !blocks.isEmpty, baseMeta.count == blocks.count, maps.count == blocks.count else { return nil }
        let last = blocks.count - 1
        var b = blocks[last]
        var m = maps[last]
        var pb = baseMeta[last]
        var spine: [Spine] = []
        var cur: MarkdownPreBlock
        while true {
            switch (b, m) {
            case let (.list(start, items), .list(imaps)):
                guard pb.items.count == items.count,
                      let itemPb = pb.items.last,
                      let itemBlocks = items.last,
                      let itemMaps = imaps.last,
                      itemPb.inner.count == itemBlocks.count,
                      let nb = itemBlocks.last,
                      let nm = itemMaps.last,
                      let npb = itemPb.inner.last else { return nil }
                spine.append(.list(start, pb, itemPb))
                b = nb
                m = nm
                pb = npb
            case let (.quote(inner), .quote(imaps)):
                guard pb.inner.count == inner.count,
                      let nb = inner.last,
                      let nm = imaps.last,
                      let npb = pb.inner.last else { return nil }
                spine.append(.quote(pb))
                b = nb
                m = nm
                pb = npb
            case (.para, .deepTail):
                cur = MarkdownMemoMeta.precomputeBlock(b, map: m)
                while let step = spine.popLast() {
                    switch step {
                    case .quote(let oldQ):
                        var children = Array(oldQ.inner.dropLast())
                        children.append(cur)
                        cur = MarkdownMemoMeta.rebuildQuoteMeta(children)
                    case let .list(start, oldL, oldIt):
                        var itemChildren = Array(oldIt.inner.dropLast())
                        itemChildren.append(cur)
                        let newItem = MarkdownMemoMeta.rebuildItemMeta(itemChildren)
                        var items = Array(oldL.items.dropLast())
                        items.append(newItem)
                        cur = MarkdownMemoMeta.rebuildListMeta(start: start, items: items)
                    }
                }
                var out = Array(baseMeta.dropLast())
                out.append(cur)
                return out
            default:
                return nil
            }
        }
    }

    @discardableResult
    private func advance(_ scan: inout MarkdownReferenceScan, _ source: String, from offset: Int) -> Bool {
        var text = source
        return text.withUTF8 { bytes in
            let start = min(offset, bytes.count)
            scannedBytes &+= bytes.count - start
            return scan.scan(bytes[start...]).mayDefine
        }
    }

    private func extendEofDeepTail(
        base: inout ParsedEntry, baseLen: Int, source: String, transform: MarkdownInputTransform?
    ) -> Bool {
        guard let (cutStart, minCols) = base.eofDeepTail,
              cutStart <= baseLen, baseLen <= source.utf8.count else { return false }
        let checkFrom = max((base.lastNewline ?? -1) + 1, cutStart)
        var text = source
        guard text.withUTF8({ MarkdownDeepTail.canExtend($0, cut: cutStart, from: checkFrom, minCols: minCols) }) else {
            return false
        }
        if let transform {
            guard let tail = utf8Slice(source, range: cutStart..<source.utf8.count) else { return false }
            lock.unlock()
            let unchanged = transform.apply(tail) == nil
            lock.lock()
            guard unchanged else { return false }
        }
        let (nb, nm) = MarkdownParser.buildDeepTail(source: source, range: cutStart..<source.utf8.count)
        let start = max(0, base.doc.blocks.count - 1)
        let oldBytes = MarkdownCacheBytes.suffix(base.doc, base.meta, blockIndex: start, sourceIndex: base.doc.sources.count)
        guard Self.replaceEofDeepTail(blocks: &base.doc.blocks, maps: &base.doc.maps, newBlock: nb, newMap: nm) else {
            return false
        }
        base.meta = Self.replaceEofDeepTailMeta(baseMeta: base.meta, blocks: base.doc.blocks, maps: base.doc.maps)
            ?? MarkdownMemoMeta.precomputeBlocks(base.doc.blocks, maps: base.doc.maps)
        base.eofDeepTail = (cutStart, minCols)
        if !base.hasReferences { advance(&base.eofScan, source, from: baseLen) }
        base.childBytes += MarkdownCacheBytes.suffix(base.doc, base.meta, blockIndex: start, sourceIndex: base.doc.sources.count) - oldBytes
        base.noteAppend(source, from: baseLen)
        return true
    }

    /// Reparse a compact table header and only the rows after the last safe
    /// checkpoint. A paragraph, code block or list after the table is parsed
    /// in this same pass and receives offsets in the original document.
    private func extendTable(
        _ open: MarkdownTableTail, base: inout ParsedEntry, baseLen: Int, source: String,
        streaming: Bool, eofScan: MarkdownReferenceScan, parse: (String) -> ParsedSlice
    ) -> Int? {
        var scan = eofScan
        guard open.canExtend(base.doc, from: baseLen),
              let alignment = open.alignment(in: base.doc),
              let (miniature, prefix) = open.miniature(source, alignment: alignment) else { return nil }

        let slice = parse(miniature)
        let doc = slice.doc
        guard !slice.hasReferences, !slice.edited,
              slice.patchStart.map({ $0 >= prefix }) ?? true,
              doc.blocks.count == doc.maps.count, doc.blocks.count == doc.blockStarts.count,
              doc.cuts.first == MarkdownCut(at: 0, blocks: 0, sources: 0, tasks: 0),
              doc.blockStarts.first == 0,
              case let .table(appended) = doc.blocks.first,
              case let .table(_, maps) = doc.maps.first,
              appended.align == alignment, appended.rows.count == maps.count,
              doc.cuts.dropFirst().allSatisfy({ $0.at >= prefix && $0.blocks > 0 }),
              doc.blockStarts.dropFirst().allSatisfy({ $0 >= prefix }),
              doc.tasks.allSatisfy({ ($0?.markerOffset ?? prefix) >= prefix }) else { return nil }

        let delta = open.tailStart - prefix
        let movedRows = maps.map { row in row.map { $0.shiftedSrc(delta) } }
        let extraMaps = doc.maps.dropFirst().map { $0.shiftedSrc(delta) }
        let onlyTable = doc.blocks.count == 1 && doc.cuts.count == 1 && doc.sources.isEmpty && doc.tasks.isEmpty
        let next = onlyTable ? open.next(
            miniature: miniature, prefix: prefix, addedRows: appended.rows.count,
            patchStart: slice.patchStart, streaming: streaming, patched: { parse($0).patchStart != nil }
        ) : nil

        let settled = open.settledRows
        let oldSourceCount = base.doc.sources.count
        let oldTaskCount = base.doc.tasks.count
        // Remove owning references before mutating the arrays so an exclusive
        // stream can keep its storage. Shared documents stay immutable via COW.
        guard case .table(var table) = base.doc.blocks.popLast(),
              case .table(let head, var rows) = base.doc.maps.popLast(),
              let metaSize = base.meta.last?.heapBytes(),
              let previous = base.meta.popLast()?.table,
              previous.rows.count >= settled else { return nil }
        let index = base.doc.blocks.count
        base.childBytes -= MarkdownCacheBytes.tableTail(table.rows, rows, settled: settled) + metaSize
        table.rows.replaceSubrange(settled..., with: appended.rows)
        table.open = appended.open
        rows.replaceSubrange(settled..., with: movedRows)
        let meta = MarkdownMemoMeta.tableMeta(table, previous: previous, settled: settled, shrink: next == nil)
        base.childBytes += MarkdownCacheBytes.tableTail(table.rows, rows, settled: settled) + meta.heapBytes()
        base.doc.blocks.append(.table(table))
        base.doc.maps.append(.table(head: head, rows: rows))
        base.meta.append(meta)
        if onlyTable {
            base.tableTail = next
            base.eofDeepTail = nil
        } else {
            for (block, map) in zip(doc.blocks.dropFirst(), extraMaps) {
                base.doc.blocks.append(block)
                base.doc.maps.append(map)
                base.meta.append(MarkdownMemoMeta.precomputeBlock(block, map: map))
            }
            base.doc.blockStarts.append(contentsOf: doc.blockStarts.dropFirst().map { $0 + delta })
            base.doc.sources.append(contentsOf: doc.sources)
            base.doc.tasks.append(contentsOf: doc.tasks.map { task in
                task.map { MarkdownTaskState(state: $0.state, markerOffset: $0.markerOffset + delta) }
            })
            base.doc.cuts.append(contentsOf: doc.cuts.dropFirst().map {
                MarkdownCut(at: $0.at + delta, blocks: $0.blocks + index,
                            sources: $0.sources + oldSourceCount, tasks: $0.tasks + oldTaskCount,
                            listItems: $0.listItems, listTight: $0.listTight)
            })
            base.childBytes += MarkdownCacheBytes.suffix(base.doc, base.meta, blockIndex: index + 1, sourceIndex: oldSourceCount)
            base.tableTail = MarkdownTableTail.detect(
                source, doc: base.doc, patchStart: slice.patchStart.map { $0 + delta },
                streaming: streaming, patched: { parse($0).patchStart != nil }
            )
            base.eofDeepTail = Self.detectEofDeepTail(source: source, blocks: base.doc.blocks, maps: base.doc.maps)
        }
        if let next = base.tableTail, next.tailStart > open.tailStart {
            scan = MarkdownReferenceScan()
            advance(&scan, source, from: next.tailStart)
        } else if !onlyTable, scan.inFence, let cut = base.doc.cuts.last,
                  cut.at > open.tableStart, !MarkdownDeepTail.endsInOpenCode(base.doc) {
            scan = MarkdownReferenceScan()
            advance(&scan, source, from: cut.at)
        }
        base.eofScan = scan
        base.noteAppend(source, from: baseLen)
        return doc.blocks.count
    }

    private func tryExtend(
        base: inout ParsedEntry,
        baseLen: Int,
        source: String,
        streaming: Bool,
        transform: MarkdownInputTransform?,
        allowEdited: Bool = true,
        requireFullParse: () -> Void = {},
        parse: (String) -> ParsedSlice
    ) -> Int? {
        if streaming && extendEofDeepTail(base: &base, baseLen: baseLen, source: source, transform: transform) {
            return 1
        }
        var scan = base.eofScan
        guard !base.hasReferences, !advance(&scan, source, from: baseLen) else {
            requireFullParse()
            return nil
        }
        if transform == nil, let open = base.tableTail {
            return extendTable(open, base: &base, baseLen: baseLen, source: source,
                               streaming: streaming, eofScan: scan, parse: parse)
        }
        return incrementalExtend(base: &base, baseLen: baseLen, source: source,
                                 streaming: streaming, allowEdited: allowEdited, eofScan: scan, parse: parse)
    }

    /// A list sub-cut starts at the first byte of a real top-level
    /// sibling. The tail's first list replaces only its open siblings. A
    /// marker change, loose transition or changed nesting requires the
    /// whole parser because the prefix may have acquired different meaning.
    private func mergeListTail(
        _ base: ParsedEntry, cut: MarkdownCut, settled: Int, source: String,
        tail: inout MarkdownParsedDoc, maps: inout [MarkdownBlockMap],
        starts: inout [Int], metadata: inout [MarkdownPreBlock]
    ) -> Bool {
        let index = cut.blocks
        guard settled > 0, base.doc.blocks.indices.contains(index),
              base.doc.maps.indices.contains(index), base.meta.indices.contains(index),
              base.doc.blockStarts.indices.contains(index),
              case let .list(initial, previous) = base.doc.blocks[index],
              case let .list(previousMaps) = base.doc.maps[index],
              settled <= previous.count, settled <= previousMaps.count, settled <= base.meta[index].items.count,
              tail.blocks.count == maps.count, tail.blocks.count == starts.count,
              case let .list(start, first)? = tail.blocks.first,
              case let .list(firstMaps)? = maps.first, first.count == firstMaps.count,
              (start == nil) == (initial == nil), metadata.first?.items.count == first.count,
              tail.cuts.first == MarkdownCut(at: 0, blocks: 0, sources: 0, tasks: 0,
                                             listItems: nil, listTight: cut.listTight) else { return false }
        if cut.listTight {
            let end = tail.blockStarts.dropFirst().first ?? source.utf8.count
            var blank = false
            for line in source.utf8.prefix(end).split(separator: 10, omittingEmptySubsequences: false) {
                if line.allSatisfy({ $0 == 32 || $0 == 9 || $0 == 13 }) { blank = true }
                else if blank { return false }
            }
        }

        // Preserve nested buffers and the already-computed per-item hashes.
        // Both maps and task offsets use byte positions in the full source.
        func join<T>(_ prior: [T], _ fresh: [T]) -> [T] {
            var combined: [T] = []
            combined.reserveCapacity(settled + fresh.count)
            combined.append(contentsOf: prior.prefix(settled))
            combined.append(contentsOf: fresh)
            return combined
        }
        tail.blocks[0] = .list(start: initial, items: join(previous, first))
        maps[0] = .list(join(previousMaps, firstMaps))
        metadata[0] = MarkdownMemoMeta.rebuildListMeta(
            start: initial, items: join(base.meta[index].items, metadata[0].items))
        starts[0] = base.doc.blockStarts[index]
        return true
    }

    private func incrementalExtend(
        base: inout ParsedEntry,
        baseLen: Int,
        source: String,
        streaming: Bool,
        allowEdited: Bool,
        eofScan: MarkdownReferenceScan,
        parse: (String) -> ParsedSlice
    ) -> Int? {
        // A new reference definition changes links throughout the document. Only the
        // final block starting on a completed raw line is safe to rebuild independently.
        let bytes = source.utf8
        guard let newlineOffset = base.lastNewline else { return nil }
        guard let cutIdx = base.doc.cuts.lastIndex(where: { $0.at <= newlineOffset }) else { return nil }
        let cut = base.doc.cuts[cutIdx]
        let previousLastCut = base.doc.cuts.last?.at ?? 0
        var scan = eofScan
        guard cut.at > 0, cut.blocks <= base.doc.blocks.count,
              let tailStr = utf8Slice(source, range: cut.at..<bytes.count) else { return nil }
        let slice = parse(tailStr)
        guard !slice.hasReferences, allowEdited || !slice.edited else { return nil }
        var tail = slice.doc
        var shiftedMaps = tail.maps.map { $0.shiftedSrc(cut.at) }
        var starts = tail.blockStarts.map { $0 + cut.at }
        var tailMeta = MarkdownMemoMeta.precomputeBlocks(tail.blocks, maps: shiftedMaps)
        if let settled = cut.listItems {
            guard mergeListTail(base, cut: cut, settled: settled, source: tailStr,
                                tail: &tail, maps: &shiftedMaps, starts: &starts, metadata: &tailMeta)
            else { return nil }
        }
        base.childBytes -= MarkdownCacheBytes.suffix(base.doc, base.meta, blockIndex: cut.blocks,
                                                     sourceIndex: cut.sources, settledItems: cut.listItems)
        // Reuse the old arrays when the grown prefix was the sole owner. Array COW
        // keeps earlier snapshots and documents also drawn in this commit intact.
        base.doc.blocks.replaceSubrange(cut.blocks..., with: tail.blocks)
        base.meta.replaceSubrange(cut.blocks..., with: tailMeta)
        base.doc.sources.replaceSubrange(cut.sources..., with: tail.sources)
        base.doc.tasks.replaceSubrange(cut.tasks..., with: tail.tasks.map { task in
            task.map { MarkdownTaskState(state: $0.state, markerOffset: $0.markerOffset + cut.at) }
        })
        base.doc.blockStarts.replaceSubrange(cut.blocks..., with: starts)
        base.doc.maps.replaceSubrange(cut.blocks..., with: shiftedMaps)
        base.doc.cuts.replaceSubrange(cutIdx..., with: tail.cuts.map { restart in
            let siblings = restart.blocks == 0
                ? cut.listItems.map { $0 + (restart.listItems ?? 0) } ?? restart.listItems
                : restart.listItems
            return MarkdownCut(at: restart.at + cut.at, blocks: restart.blocks + cut.blocks,
                               sources: restart.sources + cut.sources, tasks: restart.tasks + cut.tasks,
                               listItems: siblings, listTight: restart.listTight)
        })
        base.edited = base.edited || slice.edited
        base.eofDeepTail = base.edited ? nil : Self.detectEofDeepTail(source: source, blocks: base.doc.blocks, maps: base.doc.maps)
        base.tableTail = base.edited ? nil : MarkdownTableTail.detect(
            source, doc: base.doc, patchStart: slice.patchStart.map { $0 + cut.at },
            streaming: streaming, patched: { parse($0).patchStart != nil }
        )
        // A literal line in an HTML block may have resembled a fence. At the
        // next safe boundary the parser can correct that conservative state.
        if let open = base.tableTail {
            scan = MarkdownReferenceScan()
            advance(&scan, source, from: open.tailStart)
        } else if scan.inFence, let lastCut = base.doc.cuts.last,
           lastCut.at > max(previousLastCut, cut.at), !MarkdownDeepTail.endsInOpenCode(base.doc) {
            scan = MarkdownReferenceScan()
            advance(&scan, source, from: lastCut.at)
        }
        base.eofScan = scan
        base.noteAppend(source, from: baseLen)
        base.childBytes += MarkdownCacheBytes.suffix(base.doc, base.meta, blockIndex: cut.blocks,
                                                     sourceIndex: cut.sources, settledItems: cut.listItems)
        return tail.blocks.count
    }
}

// MARK: - Streaming Stabilizer & Tail Stream (`rune_kit::markdown::stream`)

/// Streaming-friendly Markdown accumulator that repairs unclosed fences and inline spans (`rune_kit::markdown::stream`).
public struct MarkdownStream: Sendable, Equatable {
    public private(set) var raw: String = ""

    public init(_ initial: String = "") {
        self.raw = initial
    }

    public mutating func append(_ chunk: String) {
        raw.append(chunk)
    }

    public mutating func reset(_ text: String = "") {
        raw = text
    }

    /// Returns a normalized snapshot safe to parse mid-stream (closing open fences and trailing inline markers).
    public var stabilizedSource: String {
        Self.stabilize(raw)
    }

    /// Parses the stabilized streaming Markdown into legacy `MarkdownBlock` values.
    public func parseBlocks() -> [MarkdownBlock] {
        MarkdownParser.parse(stabilizedSource)
    }

    /// Parses the stabilized streaming Markdown into full `MarkdownParsedDoc`.
    public func parseDocument(autolink: Bool = true) -> MarkdownParsedDoc {
        MarkdownParser.parseDocument(stabilizedSource, autolink: autolink)
    }

    /// Returns the opening fence marker if `source` ends inside an unclosed fenced code block.
    static func unclosedFence(in source: String) -> String? {
        let lines = source.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false)
        var openFence: String? = nil
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let fence = openFence {
                if trimmed.hasPrefix(fence) && trimmed.dropFirst(fence.count).allSatisfy({ $0 == fence.first || $0.isWhitespace }) {
                    openFence = nil
                }
            } else if trimmed.hasPrefix("```") {
                let n = trimmed.prefix(while: { $0 == "`" }).count
                openFence = String(repeating: "`", count: n)
            } else if trimmed.hasPrefix("~~~") {
                let n = trimmed.prefix(while: { $0 == "~" }).count
                openFence = String(repeating: "~", count: n)
            }
        }
        return openFence
    }

    /// Repairs unclosed fenced code blocks and unclosed inline delimiters at the tail of an incomplete Markdown stream.
    public static func stabilize(_ source: String) -> String {
        if let fence = unclosedFence(in: source) {
            var out = source
            if !out.hasSuffix("\n") {
                out.append("\n")
            }
            out.append(fence)
            return out
        }

        let work: String
        if let end = MarkdownTailStream.heldTableEndByte(in: source, parseLastBlock: {
            MarkdownParser.parseDocument(source, autolink: true).blocks.last
        }) {
            work = utf8Slice(source, range: 0..<end) ?? source
        } else {
            work = source
        }

        if let patch = MarkdownTailStream.closeTail(work) {
            let prefixEnd = work.utf8.index(work.utf8.startIndex, offsetBy: min(patch.cut, work.utf8.count))
            let rawKept = String(work[..<prefixEnd])
            let kept = patch.closers.isEmpty ? rawKept : rawKept.trimmingTrailingWhitespaceOnly()
            return kept + patch.closers
        }
        return work
    }
}

/// Tail stabilization & marker holding matching `rune_kit::markdown::stream`.
public struct MarkdownTailStream: Sendable, Equatable {
    public struct Patch: Sendable, Equatable {
        public var cut: Int
        public var closers: String
        public var markers: [Range<Int>]
        public var inCode: Bool
    }

    private struct OpenDelimiter {
        var at: Int
        var ch: UInt8
        var count: Int
    }

    public private(set) var source: String = ""
    public var autolink: Bool

    public init(autolink: Bool = true) {
        self.autolink = autolink
    }

    public mutating func push(_ chunk: String) {
        source.append(chunk)
    }

    public mutating func reset(_ text: String = "") {
        source = text
    }

    /// Stabilized source string closing incomplete trailing inline markers/spans cleanly.
    public var stabilizedSource: String {
        MarkdownStream.stabilize(source)
    }

    public func document(streaming: Bool = true) -> MarkdownParsedDoc {
        streaming
            ? MarkdownDocCache.sharedStream.streamCached(source, autolink: autolink)
            : MarkdownDocCache.shared.docCached(source, autolink: autolink)
    }

    static func parseStreaming(_ source: String, autolink: Bool, hardBreaks: Bool = false) -> MarkdownParsedDoc {
        parseStreaming(source, dialect: .init(autolink: autolink, hardBreaks: hardBreaks))
    }

    static func parseStreaming(_ source: String, dialect: MarkdownDialect) -> MarkdownParsedDoc {
        stabilized(source, dialect: dialect).doc
    }

    static func stabilized(
        _ source: String, dialect: MarkdownDialect, prepared: MarkdownTailProbe? = nil,
        parse: MarkdownTailProbe.Parse = { MarkdownParser.documentWithTail($0, dialect: $1) }
    ) -> (doc: MarkdownParsedDoc, hasReferences: Bool, patchStart: Int?) {
        if prepared == nil && !MarkdownTailProbe.mayNeedPatch(source) {
            let raw = parse(source, dialect)
            return (raw.0, raw.2, nil)
        }
        let probe = prepared ?? MarkdownParser.probeTail(source, dialect: dialect, parse: parse)
        let tail = probe.tail
        let hasReferences = probe.hasReferences
        func original() -> (MarkdownParsedDoc, Bool) {
            if let raw = probe.prepared { return (raw, hasReferences) }
            let raw = parse(source, dialect)
            return (raw.0, hasReferences || raw.2)
        }
        if case .code = tail {
            let raw = original()
            return (raw.0, raw.1, nil)
        }
        var text = source
        let end = text.withUTF8 { heldTableEndByte(in: $0) { probe.columns > 0 } } ?? source.utf8.count
        let work = (end == source.utf8.count) ? source : (utf8Slice(source, range: 0..<end) ?? source)
        guard case let .inline(start, scope) = tail, start < end,
              let run = utf8Slice(source, range: start..<end),
              let patch = Self.scanRun(run, base: start, scope: scope) else {
            if end == source.utf8.count {
                let raw = original()
                return (raw.0, raw.1, nil)
            }
            let shortened = parse(work, dialect)
            return (shortened.0, hasReferences || shortened.2, nil)
        }
        if !patch.closers.isEmpty {
            let rawKept = utf8Slice(work, range: 0..<patch.cut) ?? work
            let kept = rawKept.trimmingTrailingWhitespaceOnly()
            let closed = MarkdownStreamScratch.shared.withJoined(kept, patch.closers) { parse($0, dialect) }
            var doc = closed.0
            let added = kept.utf8.count..<(kept.utf8.count + patch.closers.utf8.count)
            let anyMarkerShown = (patch.markers + [added]).contains { r in
                doc.maps.contains { Self.blockMap($0, shows: r) }
            }
            if !anyMarkerShown {
                if patch.inCode {
                    Self.dropClosingPad(in: &doc)
                }
                return (doc, hasReferences || closed.2, start)
            }
        }
        let cutSrc = utf8Slice(work, range: 0..<patch.cut) ?? work
        let cut = parse(cutSrc, dialect)
        let cutDoc = cut.0
        let rawCols = probe.columns
        if Self.tableColumns(in: cutDoc) >= rawCols {
            return (cutDoc, hasReferences || cut.2, start)
        }
        // Leaving markers out of a header's last cell (`| a | *`) drops that column; keep it empty.
        let padded = MarkdownStreamScratch.shared.withJoined(cutSrc, "|") { parse($0, dialect) }
        if Self.tableColumns(in: padded.0) >= rawCols {
            return (padded.0, hasReferences || padded.2, start)
        }
        let raw = original()
        return (raw.0, raw.1, start)
    }

    static func tableColumns(in doc: MarkdownParsedDoc) -> Int {
        guard case let .table(t) = doc.blocks.last else { return 0 }
        return max(t.align.count, t.head.count)
    }

    private static func blockMap(_ map: MarkdownBlockMap, shows range: Range<Int>) -> Bool {
        func hit(_ spanMap: MarkdownSpanMap) -> Bool {
            spanMap.segments.contains { $0.src.lowerBound < range.upperBound && range.lowerBound < $0.src.upperBound }
        }
        var stack: [MarkdownBlockMap] = [map]
        while let m = stack.popLast() {
            switch m {
            case let .inline(sm), let .code(sm), let .diff(_, sm), let .deepTail(_, sm):
                if hit(sm) { return true }
            case let .list(items):
                for item in items { stack.append(contentsOf: item) }
            case let .quote(inner):
                stack.append(contentsOf: inner)
            case let .table(head, rows):
                if head.contains(where: hit) || rows.contains(where: { $0.contains(where: hit) }) {
                    return true
                }
            case .none:
                break
            }
        }
        return false
    }

    static func heldTableEndByte(in source: String, parseLastBlock: () -> MarkdownDocBlock?) -> Int? {
        var source = source
        return source.withUTF8 { bytes in
            heldTableEndByte(in: bytes) {
                if case .table = parseLastBlock() { return true }
                return false
            }
        }
    }

    private static func heldTableEndByte(in b: UnsafeBufferPointer<UInt8>, lastIsTable: () -> Bool) -> Int? {
        let bodyEnd = (b.last == 0x0A) ? (b.count - 1) : b.count
        let open = (bodyEnd == b.count)
        func lineStart(before end: Int) -> Int {
            var p = end
            while p > 0 && b[p - 1] != 0x0A { p -= 1 }
            return p
        }
        func lineSlice(_ start: Int, _ end: Int) -> String {
            String(decoding: b[start..<end], as: UTF8.self)
        }
        func isPiped(_ s: String) -> Bool {
            s.drop(while: \.isWhitespace).hasPrefix("|")
        }
        func isDelim(_ s: String) -> Bool {
            s.trimmingCharacters(in: .whitespacesAndNewlines).allSatisfy { "|:- ".contains($0) }
        }
        func headerStart(at lineAt: Int) -> Int? {
            guard lineAt >= 1 else { return nil }
            let prevEnd = lineAt - 1
            let s = lineStart(before: prevEnd)
            let prevStr = lineSlice(s, prevEnd)
            guard isPiped(prevStr) && !isDelim(prevStr) else { return nil }
            if s > 0 {
                let aboveEnd = s - 1
                let aboveStart = lineStart(before: aboveEnd)
                if isPiped(lineSlice(aboveStart, aboveEnd)) { return nil }
            }
            return s
        }
        let lineAt = lineStart(before: bodyEnd)
        let curStr = lineSlice(lineAt, bodyEnd)
        guard isPiped(curStr) else { return nil }
        guard !lastIsTable() else { return nil }
        if open {
            if isDelim(curStr), let h = headerStart(at: lineAt) {
                return h
            }
            return lineAt
        }
        if lineAt == 0 { return lineAt }
        let prevEnd = lineAt - 1
        let prevStart = lineStart(before: prevEnd)
        return isPiped(lineSlice(prevStart, prevEnd)) ? nil : lineAt
    }

    /// Computes tail stabilization patch on the last line/paragraph of `source`.
    public static func closeTail(_ source: String) -> Patch? {
        // Operate on the last paragraph (after last blank line) so completed earlier blocks never shift.
        let bytes = Array(source.utf8)
        var base = 0
        var idx = bytes.count
        while idx > 1 {
            if bytes[idx - 1] == 0x0A {
                // Check previous line emptiness
                var j = idx - 2
                while j > 0 && (bytes[j] == 0x20 || bytes[j] == 0x09 || bytes[j] == 0x0D) {
                    j -= 1
                }
                if bytes[j] == 0x0A || (j == 0 && (bytes[0] == 0x20 || bytes[0] == 0x09 || bytes[0] == 0x0D || bytes[0] == 0x0A)) {
                    base = idx
                    break
                }
            }
            idx -= 1
        }
        let runBytes = Array(bytes[base...])
        guard let runStr = String(bytes: runBytes, encoding: .utf8) else { return nil }
        return scanRun(runStr, base: base, scope: .paragraph)
    }

    private static func scanRun(_ run: String, base: Int, scope: MarkdownTailScope) -> Patch? {
        if scope == .paragraph,
           run.split(separator: "\n", omittingEmptySubsequences: false).dropLast().contains(where: { $0.allSatisfy(\.isWhitespace) }) {
            return nil
        }
        let b = Array(run.utf8)
        var stack: [OpenDelimiter] = []
        var code: (at: Int, n: Int)?
        var cut = b.count
        var i = 0

        func charBefore(_ offset: Int) -> Character? {
            guard offset > 0 else { return nil }
            let index = run.utf8.index(run.utf8.startIndex, offsetBy: offset)
            return Character(run.unicodeScalars[run.unicodeScalars.index(before: index)])
        }
        func charAt(_ offset: Int) -> Character? {
            guard offset < b.count, b[offset] & 0xC0 != 0x80 else { return nil }
            let index = run.utf8.index(run.utf8.startIndex, offsetBy: offset)
            return Character(run.unicodeScalars[index])
        }

        while i < b.count {
            switch b[i] {
            case 0x5C: // '\\'
                i += 2
            case 0x0A where scope != .paragraph, 0x7C where scope == .cell:
                stack.removeAll(keepingCapacity: true)
                i += 1
            case 0x60: // '`'
                let n = runLen(b, i)
                if let closeIdx = closingTicks(b, from: i + n, n: n) {
                    i = closeIdx + n
                } else {
                    code = (i, n)
                    i = b.count
                }
            case 0x21 where i + 1 == b.count && isWordStart(charBefore(i)): // '!'
                cut = i
                i = b.count
            case 0x5B where isWordStart(charBefore(i)): // '['
                let at = (i > 0 && b[i - 1] == 0x21) ? (i - 1) : i
                stack.append(OpenDelimiter(at: at, ch: 0x5B, count: i + 1 - at))
                i += 1
            case 0x5D: // ']'
                guard let p = stack.lastIndex(where: { $0.ch == 0x5B }) else {
                    i += 1
                    continue
                }
                if i + 1 >= b.count {
                    cut = i
                    i = b.count
                } else if b[i + 1] == 0x28 { // '('
                    let afterParen = b[(i + 2)...]
                    if let relClose = afterParen.firstIndex(of: 0x29) {
                        stack.removeSubrange(p...)
                        i = relClose + 1
                    } else {
                        stack.removeSubrange((p + 1)...)
                        var destCh: UInt8 = 0x28
                        let destination = String(decoding: afterParen, as: UTF8.self)
                        let title = destination.firstIndex(where: \.isWhitespace).map {
                            destination[$0...].drop(while: \.isWhitespace)
                        }
                        if let title, let quote = title.utf8.first, quote == 0x22 || quote == 0x27,
                           !(title.utf8.count > 1 && title.utf8.last == quote) {
                            destCh = quote
                        }
                        stack[p].ch = destCh
                        i = b.count
                    }
                } else {
                    stack.remove(at: p)
                    i += 1
                }
            case 0x68 where urlAt(runBytes: b, at: i, before: charBefore(i)), 0x77 where urlAt(runBytes: b, at: i, before: charBefore(i)): // 'h', 'w' bare URL
                var k = i
                while k < b.count {
                    if let c = charAt(k), c.isWhitespace { break }
                    k += 1
                }
                i = k
            case 0x2A, 0x5F, 0x7E: // '*', '_', '~'
                let ch = b[i]
                let n = runLen(b, i)
                let before = charBefore(i)
                guard let after = charAt(i + n) else {
                    let mayClose = !(before?.isWhitespace ?? true) && stack.contains(where: { $0.ch == ch })
                    if isWordStart(before) || mayClose {
                        cut = i
                    }
                    i = b.count
                    break
                }
                if ch == 0x7E && n != 2 {
                    i += n
                    continue
                }
                let (opens, closes) = flanks(ch, before: before, after: after)
                var left = n
                if closes {
                    while left > 0 {
                        guard let p = stack.lastIndex(where: { $0.ch == ch }) else { break }
                        let used = min(stack[p].count, left)
                        stack[p].count -= used
                        left -= used
                        if stack[p].count == 0 {
                            stack.removeSubrange(p...)
                        } else {
                            stack.removeSubrange((p + 1)...)
                        }
                    }
                }
                if left > 0 && opens {
                    stack.append(OpenDelimiter(at: i + n - left, ch: ch, count: left))
                }
                i += n
            default:
                i += 1
            }
        }

        if let (at, n) = code {
            var trimmed = cut
            while trimmed > 0 && b[trimmed - 1] == 0x60 { trimmed -= 1 }
            while trimmed > 0, let char = charBefore(trimmed), char.isWhitespace { trimmed -= char.utf8.count }
            if trimmed <= at + n {
                cut = at
                code = nil
            } else {
                cut = trimmed
            }
        }
        if code == nil {
            while let last = stack.last {
                let start = min(cut, last.at + last.count)
                let slice = String(decoding: b[start..<cut], as: UTF8.self).trimmingTrailingWhitespaceOnly()
                if slice.isEmpty || (last.ch == 0x5B && last.count == 1 && (slice == "x" || slice == "X")) {
                    cut = last.at
                    stack.removeLast()
                } else {
                    break
                }
            }
        }

        var closers = ""
        var markers: [Range<Int>] = []
        if let (at, n) = code {
            if at + n < cut && b[at + n] == 0x20 {
                closers.append(" ")
            }
            closers.append(String(repeating: "`", count: n))
            markers.append((base + at)..<(base + at + n))
        }
        for o in stack.reversed() {
            switch o.ch {
            case 0x5B:
                closers.append("]()")
            case 0x28:
                closers.append(")")
            case 0x22, 0x27:
                closers.append(String(UnicodeScalar(o.ch)))
                closers.append(")")
            default:
                closers.append(String(repeating: Character(UnicodeScalar(o.ch)), count: o.count))
            }
            markers.append((base + o.at)..<(base + o.at + o.count))
        }
        guard cut < b.count || !closers.isEmpty else { return nil }
        return Patch(cut: base + cut, closers: closers, markers: markers, inCode: code != nil)
    }

    private static func urlAt(runBytes b: [UInt8], at i: Int, before: Character?) -> Bool {
        let rest = b[i...]
        let matchesPrefix = rest.starts(with: "https://".utf8)
            || rest.starts(with: "http://".utf8)
            || rest.starts(with: "www.".utf8)
        guard matchesPrefix else { return false }
        guard let prev = before else { return true }
        return prev.isWhitespace || "(<[".contains(prev)
    }

    private static func runLen(_ b: [UInt8], _ i: Int) -> Int {
        var j = i
        while j < b.count && b[j] == b[i] { j += 1 }
        return j - i
    }

    private static func closingTicks(_ b: [UInt8], from start: Int, n: Int) -> Int? {
        var i = start
        while i < b.count {
            if b[i] != 0x60 {
                i += 1
                continue
            }
            let len = runLen(b, i)
            if len == n { return i }
            i += len
        }
        return nil
    }

    private static func isSpace(_ c: Character?) -> Bool {
        c?.isWhitespace ?? true
    }

    private static func isPunct(_ c: Character?) -> Bool {
        guard let c else { return false }
        return !c.isLetter && !c.isNumber && !c.isWhitespace
    }

    private static func isWordStart(_ before: Character?) -> Bool {
        isSpace(before) || isPunct(before)
    }

    private static func flanks(_ ch: UInt8, before: Character?, after: Character) -> (opens: Bool, closes: Bool) {
        let left = !isSpace(after) && (!isPunct(after) || isWordStart(before))
        let right = !isSpace(before) && (!isPunct(before) || isWordStart(after))
        if ch == 0x5F { // '_'
            return (left && (!right || isPunct(before)), right && (!left || isPunct(after)))
        }
        return (left && isWordStart(before), right)
    }

    static func dropClosingPad(in doc: inout MarkdownParsedDoc) {
        guard !doc.blocks.isEmpty, !doc.maps.isEmpty else { return }
        func stripPad(_ inl: inout MarkdownInline, _ map: inout MarkdownSpanMap) {
            let len = inl.text.utf8.count
            let closeLen = MarkdownInline.closePad.utf8.count
            let linkCloseLen = MarkdownInline.linkClosePad.utf8.count
            guard let k = inl.spans.firstIndex(where: {
                $0.style == .codePad && $0.end == len && ($0.start + closeLen == len || $0.start + linkCloseLen == len)
            }) else { return }
            let cut = inl.spans[k].start
            inl.spans.remove(at: k)
            inl.text = utf8Slice(inl.text, range: 0..<cut) ?? inl.text
            inl.spans = inl.spans.compactMap { s in
                let hi = min(s.end, cut)
                return s.start < hi ? MarkdownStyleSpan(start: s.start, end: hi, style: s.style) : nil
            }
            inl.links = inl.links.compactMap { l in
                let hi = min(l.end, cut)
                return l.start < hi ? MarkdownLinkSpan(start: l.start, end: hi, url: l.url) : nil
            }
            map.truncateOut(cut)
            inl.preparedBidi = MarkdownInlineBidi(inl)
        }
        enum WalkStep {
            case quote([MarkdownDocBlock], [MarkdownBlockMap])
            case list(UInt64?, [[MarkdownDocBlock]], [[MarkdownBlockMap]], [MarkdownDocBlock], [MarkdownBlockMap])
        }
        let last = doc.blocks.count - 1
        guard last < doc.maps.count else { return }
        var curBlock = doc.blocks[last]
        var curMap = doc.maps[last]
        var spine: [WalkStep] = []
        var modified = false
        while true {
            switch (curBlock, curMap) {
            case (var .para(inl), var .inline(m)):
                stripPad(&inl, &m)
                curBlock = .para(inl)
                curMap = .inline(m)
                modified = true
            case (let .heading(lvl, inlVal), var .inline(m)):
                var inl = inlVal
                stripPad(&inl, &m)
                curBlock = .heading(level: lvl, inl)
                curMap = .inline(m)
                modified = true
            case let (.quote(inner), .quote(im)) where !inner.isEmpty && !im.isEmpty:
                spine.append(.quote(inner, im))
                curBlock = inner[inner.count - 1]
                curMap = im[im.count - 1]
                continue
            case let (.list(start, items), .list(lm)) where !items.isEmpty && !lm.isEmpty:
                let lastItem = items[items.count - 1]
                let lastMap = lm[lm.count - 1]
                if !lastItem.isEmpty && !lastMap.isEmpty {
                    spine.append(.list(start, items, lm, lastItem, lastMap))
                    curBlock = lastItem[lastItem.count - 1]
                    curMap = lastMap[lastMap.count - 1]
                    continue
                }
            case (var .table(t), .table(var head, var rows)):
                if let ri = t.rows.indices.last, let ci = t.rows[ri].indices.last,
                   ri < rows.count, ci < rows[ri].count {
                    stripPad(&t.rows[ri][ci], &rows[ri][ci])
                } else if let hi = t.head.indices.last, hi < head.count {
                    stripPad(&t.head[hi], &head[hi])
                }
                curBlock = .table(t)
                curMap = .table(head: head, rows: rows)
                modified = true
            default:
                break
            }
            break
        }
        guard modified else { return }
        while let step = spine.popLast() {
            switch step {
            case var .quote(inner, im):
                inner[inner.count - 1] = curBlock
                im[im.count - 1] = curMap
                curBlock = .quote(inner)
                curMap = .quote(im)
            case let .list(start, itemsVal, lmVal, lastItemVal, lastMapVal):
                var items = itemsVal
                var lm = lmVal
                var lastItem = lastItemVal
                var lastMap = lastMapVal
                lastItem[lastItem.count - 1] = curBlock
                lastMap[lastMap.count - 1] = curMap
                items[items.count - 1] = lastItem
                lm[lm.count - 1] = lastMap
                curBlock = .list(start: start, items: items)
                curMap = .list(lm)
            }
        }
        doc.blocks[last] = curBlock
        doc.maps[last] = curMap
    }
}

// MARK: - Parser (`rune_kit::markdown::parser` + `interrupt`)

/// Streaming-friendly CommonMark + GFM Table + Task List + Footnote + Syntax Highlighting parser (`rune_kit::markdown::parser`).
public enum MarkdownParser {
    /// Structured inline token (legacy API upgraded to retain `url`!).
    public struct InlineToken: Sendable, Equatable {
        public var text: String
        public var url: String?
        public var isCode: Bool
        public var isBold: Bool
        public var isItalic: Bool
        public var isStrikethrough: Bool
        public var isLink: Bool

        public init(
            text: String,
            url: String? = nil,
            isCode: Bool = false,
            isBold: Bool = false,
            isItalic: Bool = false,
            isStrikethrough: Bool = false,
            isLink: Bool = false
        ) {
            self.text = text
            self.url = url
            self.isCode = isCode
            self.isBold = isBold
            self.isItalic = isItalic
            self.isStrikethrough = isStrikethrough
            self.isLink = isLink
        }
    }

    // MARK: Nesting Bounds (`crates/rune-kit/src/markdown/parser.rs`, #1122)

    /// Maximum open container elements under `<body>` matching Blink's 512-element HTML parser cap:
    /// 255 nested lists, 1 quote + 255 nested lists, or 510 non-empty block quotes on desktop.
    public static let maxElementDepth: Int = 511

    /// Maximum flattened items/blocks rendered individually inside a past-bound container before
    /// grouping remaining lines into one selectable, searchable plain block with a count marker.
    public static let maxFlattenedTailItems: Int = 64

    /// Maximum columns kept in a GFM table; cells past this column are dropped (`MAX_TABLE_COLUMNS = 128`).
    public static let maxTableColumns: Int = 128

    /// Maximum nested flex containers on targets without stack continuation (`wasm32`/`iOS`/`Android`):
    /// preserves all 255 nested lists (765), 1 quote + 255 lists (767), and caps pure block quotes at 385 (770).
    public static let maxUnguardedLayoutDepth: Int = 770

    #if os(Windows) || os(macOS) || os(Linux)
    internal static let defaultUnguardedLayoutLimit: Int? = nil
    #else
    internal static let defaultUnguardedLayoutLimit: Int? = maxUnguardedLayoutDepth
    #endif

    // MARK: Full Upstream AST Parse (`parseDocument` / `parseAST`)

    public static func parseAST(_ source: String, autolink: Bool = true, hardBreaks: Bool = false) -> [MarkdownDocBlock] {
        parseDocument(source, autolink: autolink, hardBreaks: hardBreaks).blocks
    }

    public static func parseDocument(_ source: String, autolink: Bool = true, hardBreaks: Bool = false) -> MarkdownParsedDoc {
        parseDocument(source, dialect: .init(autolink: autolink, hardBreaks: hardBreaks))
    }

    public static func parseAST(_ source: String, dialect: MarkdownDialect, transform: MarkdownInputTransform? = nil) -> [MarkdownDocBlock] {
        parseSlice(source, dialect: dialect, streaming: false, transform: transform).doc.blocks
    }

    public static func parseDocument(_ source: String, dialect: MarkdownDialect = .init(), transform: MarkdownInputTransform) -> MarkdownParsedDoc {
        parseSlice(source, dialect: dialect, streaming: false, transform: transform).doc
    }

    fileprivate static func parseSlice(
        _ raw: String, dialect: MarkdownDialect, streaming: Bool, transform: MarkdownInputTransform?
    ) -> ParsedSlice {
        let projection = transform?.apply(raw)
        let input = projection?.text ?? raw
        let result: (doc: MarkdownParsedDoc, hasReferences: Bool, patchStart: Int?)
        if streaming {
            result = MarkdownTailStream.stabilized(input, dialect: dialect)
        } else {
            let prepared = documentWithTail(input, dialect: dialect)
            result = (prepared.0, prepared.2, nil)
        }
        var doc = result.doc
        projection?.remap(&doc)
        return ParsedSlice(doc: doc, edited: projection != nil, hasReferences: result.hasReferences,
                           patchStart: projection == nil ? result.patchStart : nil)
    }

    public static func parseDocument(_ source: String, dialect: MarkdownDialect) -> MarkdownParsedDoc {
        documentWithTail(source, dialect: dialect).0
    }

    internal static func parseDocument(
        _ source: String,
        autolink: Bool = true,
        hardBreaks: Bool = false,
        unguardedLayoutLimit: Int?
    ) -> MarkdownParsedDoc {
        documentWithTail(source, dialect: .init(autolink: autolink, hardBreaks: hardBreaks), unguardedLayoutLimit: unguardedLayoutLimit).0
    }

    /// Builds a single plain `.para` + `.deepTail` covering `source[range]`, stripping each line's
    /// outer container indentation (`' '`, `'\t'`, `'>'`) while mapping every kept byte 1-to-1 back
    /// to `source` so Find, highlights, selection and copy preserve all lines (`parser::build_deep_tail`).
    internal static func buildDeepTail(source: String, range: Range<Int>) -> (MarkdownDocBlock, MarkdownBlockMap) {
        var text = source
        return text.withUTF8 { buildDeepTail(bytes: $0, range: range) }
    }

    private static func buildDeepTail(
        bytes: UnsafeBufferPointer<UInt8>, range: Range<Int>
    ) -> (MarkdownDocBlock, MarkdownBlockMap) {
        var pos = max(0, min(range.lowerBound, bytes.count))
        let end = max(pos, min(range.upperBound, bytes.count))
        var out = ""
        out.reserveCapacity(end - pos)
        var map = MarkdownSpanMap()
        var lines = 0

        while pos < end {
            var nl = pos
            while nl < end && bytes[nl] != 0x0A { nl += 1 }
            let lineEnd = (nl > pos && bytes[nl - 1] == 0x0D) ? (nl - 1) : nl
            var k = pos
            while k < lineEnd {
                switch bytes[k] {
                case 0x20, 0x09:
                    k += 1
                case 0x3E: // '>'
                    k += 1
                    if k < lineEnd && bytes[k] == 0x20 { k += 1 }
                default:
                    break
                }
                if k < lineEnd && bytes[k] != 0x20 && bytes[k] != 0x09 && bytes[k] != 0x3E {
                    break
                }
            }
            if k < lineEnd {
                lines += 1
                if !out.isEmpty {
                    let nlOut = out.utf8.count
                    out.append("\n")
                    if pos > range.lowerBound && bytes[pos - 1] == 0x0A {
                        map.push(src: (pos - 1)..<pos, out: nlOut..<(nlOut + 1))
                    }
                }
                let o0 = out.utf8.count
                out.append(String(decoding: bytes[k..<lineEnd], as: UTF8.self))
                map.push(src: k..<lineEnd, out: o0..<out.utf8.count)
            }
            pos = nl < end ? (nl + 1) : end
        }
        var inl = MarkdownInline(text: out)
        inl.preparedBidi = MarkdownInlineBidi(inl)
        return (.para(inl), .deepTail(lines: max(1, lines), map: map))
    }

    internal static func lineIndentCols<B: Collection>(_ line: B) -> (cols: Int, blank: Bool, fence: Bool)
        where B.Index == Int, B.Element == UInt8 {
        var i = line.startIndex
        let end = line.endIndex
        var cols = 0
        while i < end {
            switch line[i] {
            case 0x20:
                cols += 1
                i += 1
            case 0x09:
                cols += 4
                i += 1
            case 0x3E: // '>'
                cols += 2
                i += 1
                if i < end && line[i] == 0x20 { i += 1 }
            case 0x0D:
                i += 1
            default:
                let rest = line[i..<end]
                let fence = rest.starts(with: [0x60, 0x60, 0x60]) || rest.starts(with: [0x7E, 0x7E, 0x7E])
                return (cols, false, fence)
            }
        }
        return (cols, true, false)
    }

    /// Share the normal block scanner for the final inline offset and
    /// reference definitions. The probe never builds a second inline AST.
    static func probeTail(
        _ source: String, dialect: MarkdownDialect,
        parse: MarkdownTailProbe.Parse = { documentWithTail($0, dialect: $1) }
    ) -> MarkdownTailProbe {
        var parser = DocumentParser(source: source, baseOffset: 0, dialect: dialect,
                                    unguardedLayoutLimit: defaultUnguardedLayoutLimit, probing: true)
        _ = parser.parseRoot(lines: splitLineSlices(source))
        if parser.needsFullProbe { return MarkdownTailProbe(parse(source, dialect)) }
        return MarkdownTailProbe(parser.tail, hasReferences: parser.lastNewDefinition != nil,
                                 columns: parser.probeColumns)
    }

    static func documentWithTail(
        _ source: String,
        dialect: MarkdownDialect,
        unguardedLayoutLimit: Int? = defaultUnguardedLayoutLimit
    ) -> (MarkdownParsedDoc, MarkdownParseTail, Bool) {
        let lines = splitLineSlices(source)
        var parser = DocumentParser(
            source: source,
            baseOffset: 0,
            dialect: dialect,
            unguardedLayoutLimit: unguardedLayoutLimit
        )
        let first = parser.parseRoot(lines: lines)
        // A later definition can resolve an earlier link or lift an earlier image into a block.
        guard let firstBlock = first.blockStarts.first, let lastDefinition = parser.lastNewDefinition,
              firstBlock < lastDefinition else { return (first, parser.tail, parser.lastNewDefinition != nil) }
        parser.openDisplayFrom = nil
        let resolved = parser.parseRoot(lines: lines)
        return (resolved, parser.tail, true)
    }

    private struct LinkDefinition {
        var url: String
        var title: String
    }

    private struct LineSlice {
        var contentRange: Range<Int> // excludes trailing \r\n / \n
        var lineEnd: Int             // includes trailing newline if any
        var column = 0              // tab stops remain relative to the physical line
        var lazy = false            // continuation without a container marker
        var paragraph = false       // content already started by a task or list interrupt
    }

    private static func splitLineSlices(_ src: String) -> [LineSlice] {
        let bytes = Array(src.utf8)
        var out: [LineSlice] = []
        var start = 0
        var i = 0
        while i < bytes.count {
            if bytes[i] == 0x0A { // '\n'
                let contentEnd = (i > start && bytes[i - 1] == 0x0D) ? (i - 1) : i
                out.append(LineSlice(contentRange: start..<contentEnd, lineEnd: i + 1))
                start = i + 1
            }
            i += 1
        }
        if start < bytes.count {
            let contentEnd = (bytes[bytes.count - 1] == 0x0D) ? (bytes.count - 1) : bytes.count
            out.append(LineSlice(contentRange: start..<contentEnd, lineEnd: bytes.count))
        }
        return out
    }

    private static func collectLinkDefinitions(in source: String) -> [KitSourceKey: LinkDefinition] {
        guard markdownMayDefineReferences(in: source.utf8[...]) else { return [:] }
        var parser = DocumentParser(source: source, baseOffset: 0, dialect: .init(autolink: false), unguardedLayoutLimit: defaultUnguardedLayoutLimit)
        _ = parser.parseRoot(lines: splitLineSlices(source))
        return parser.definitions
    }

    /// Raw blocks inside a list or quote require the container prefix on every line.
    private struct ContainerHTMLTail {
        private var active: MarkdownHTML.BlockEnd?
        private var fence: (char: Character, count: Int)?
        private var paragraph = false
        private var tableHeaderColumns: Int?
        private var inTable = false
        var insideRaw: Bool { active != nil || fence != nil }
        var allowsContinuation: Bool { paragraph && !insideRaw }

        mutating func append(_ line: String) {
            if let fence {
                if isFenceCloser(line, fenceChar: fence.char, minLen: fence.count) { self.fence = nil }
                return
            }
            if let active {
                if case .blankLine = active, line.utf8.allSatisfy({ $0 == 9 || $0 == 32 }) {
                    self.active = nil
                } else {
                    if case let .marker(marker) = active, line.contains(marker) { self.active = nil }
                    return
                }
            }
            if inTable {
                if !line.utf8.allSatisfy({ $0 == 32 || $0 == 9 }) && !interruptsContainer(line, column: 0) {
                    return
                }
                inTable = false
            }
            if let columns = tableHeaderColumns, parseTableDelimiterAlignments(line)?.count == columns {
                inTable = true
                tableHeaderColumns = nil
                paragraph = false
                return
            }
            tableHeaderColumns = nil
            if line.contains("|") && indentWidth(line) < 4 && !endsInEscapedBreak(line) {
                tableHeaderColumns = splitTableRow(line, baseOffset: 0).count
            }
            if let start = MarkdownHTML.blockStart(in: line, interruptsParagraph: paragraph) {
                active = start
                if case let .marker(marker) = start, line.contains(marker) { active = nil }
                paragraph = false
            } else {
                let trimmed = line.drop(while: { $0 == " " || $0 == "\t" })
                if !paragraph && indentWidth(line) >= 4 {
                    return
                }
                if let first = trimmed.first, first == "`" || first == "~", let header = parseFenceHeader(line) {
                    fence = (header.char, header.count)
                    paragraph = false
                } else if trimmed.first == "#",
                          parseATXHeading(source: line, lineRange: 0..<line.utf8.count) != nil {
                    paragraph = false
                } else if isHorizontalRule(line) {
                    paragraph = false
                } else if let marker = parseListMarker(line) {
                    // Lazy continuation belongs to the deepest open prose
                    // item. An empty nested marker has no paragraph to extend.
                    let body = String(decoding: line.utf8.dropFirst(marker.contentOffsetBytes), as: UTF8.self)
                    if let child = parseListMarker(body) {
                        paragraph = body.utf8.dropFirst(child.contentOffsetBytes).contains { $0 != 32 && $0 != 9 }
                    } else {
                        paragraph = !body.trimmingCharacters(in: .whitespaces).isEmpty && indentWidth(body) < 4
                    }
                } else {
                    paragraph = !trimmed.isEmpty
                }
            }
        }
    }

    private struct DocumentParser {
        let source: String
        let baseOffset: Int
        var definitions: [KitSourceKey: LinkDefinition] = [:]
        var lastNewDefinition: Int?
        var mayDefineReferences: Bool?
        let dialect: MarkdownDialect
        let unguardedLayoutLimit: Int?
        var tail: MarkdownParseTail = .none
        var probing = false
        var needsFullProbe = false
        var probeColumns = 0
        var pendingStart: Int?
        /// Start byte of an unclosed root multi-line display equation open at EOF,
        /// suppressing incremental parse cuts after it until the closing delimiter arrives.
        var openDisplayFrom: Int? = nil

        private struct PendingListItem {
            var slices: [LineSlice]
            var task: MarkdownTaskState?
            var rawStart: Int
        }

        private enum ParseFrame {
            case root(lines: [LineSlice], index: Int, blocks: [MarkdownDocBlock], maps: [MarkdownBlockMap], starts: [Int])
            case quote(lines: [LineSlice], index: Int, blockStart: Int, blocks: [MarkdownDocBlock], maps: [MarkdownBlockMap])
            case mergedQuote(lines: [LineSlice], index: Int, rangeEnd: Int)
            case list(blockStart: Int, start: UInt64?, tight: Bool, pendingItems: [PendingListItem], nextItem: Int, items: [[MarkdownDocBlock]], itemMaps: [[MarkdownBlockMap]])
            case siblingList(pendingItems: [PendingListItem], nextItem: Int, rangeEnd: Int)
            case item(lines: [LineSlice], index: Int, blocks: [MarkdownDocBlock], maps: [MarkdownBlockMap])
            case tailLines(lines: [LineSlice], index: Int)

            var elementCost: Int {
                switch self {
                case .quote, .list, .item: return 1
                case .root, .mergedQuote, .siblingList, .tailLines: return 0
                }
            }

            var layoutCost: Int {
                switch self {
                case .quote, .item: return 2
                case .list: return 1
                case .root, .mergedQuote, .siblingList, .tailLines: return 0
                }
            }
        }

        mutating func parseRoot(lines: [LineSlice]) -> MarkdownParsedDoc {
            var doc = MarkdownParsedDoc()
            parseIterative(
                rootLines: lines,
                into: &doc.blocks,
                maps: &doc.maps,
                sources: &doc.sources,
                tasks: &doc.tasks,
                blockStarts: &doc.blockStarts,
                cuts: &doc.cuts
            )
            if probing {
                if let pendingStart, !needsFullProbe {
                    let index = source.utf8.index(source.startIndex, offsetBy: pendingStart)
                    probeColumns = MarkdownTailProbe.pendingTableColumns(source[index...])
                }
                return doc
            }
            // Stream-tolerant pending table at end of root document
            if let last = doc.blocks.last, case .para = last,
               let startByte = doc.blockStarts.last,
               let tailSrc = utf8Slice(source, range: startByte..<source.utf8.count),
               let (table, tableMap) = parsePendingTable(tailSrc, baseOffset: baseOffset + startByte, dialect: dialect, definitions: definitions) {
                doc.blocks[doc.blocks.count - 1] = .table(table)
                doc.maps[doc.maps.count - 1] = tableMap
            }
            return doc
        }

        private mutating func referenceDefinition(firstLine: String, lines: [LineSlice], at start: Int) -> MarkdownReference? {
            if mayDefineReferences == nil { mayDefineReferences = markdownMayDefineReferences(in: source.utf8[...]) }
            guard mayDefineReferences == true else { return nil }
            return MarkdownReference.scan(firstLine: firstLine) { relative in
                let index = start + relative
                guard index < lines.count, let line = utf8Slice(source, range: lines[index].contentRange) else { return nil }
                // Four spaces after a definition's opening line permit a destination or
                // title even when the same text at the margin would begin a new block.
                if indentWidth(line) >= 4 { return line }
                let text = line.trimmingCharacters(in: .whitespaces)
                guard let first = text.first, first != ">",
                      !isHorizontalRule(text), !isFenceHeaderBool(line),
                      parseATXHeading(source: line, lineRange: 0..<line.utf8.count) == nil,
                      MarkdownHTML.blockStart(in: line, interruptsParagraph: true) == nil else { return nil }
                if (first == "-" || first == "=") && text.allSatisfy({ $0 == first }) { return nil }
                if let item = parseListMarker(line), !item.ordered || item.start == 1,
                   !line.utf8.dropFirst(item.contentOffsetBytes).allSatisfy({ $0 == 32 || $0 == 9 }) { return nil }
                if first == "|", index + 1 < lines.count,
                   let delimiter = utf8Slice(source, range: lines[index + 1].contentRange),
                   let align = parseTableDelimiterAlignments(delimiter),
                   align.count == splitTableRow(text, baseOffset: 0).count { return nil }
                return line
            }
        }

        private mutating func recordDefinition(_ reference: MarkdownReference, at offset: Int) {
            let key = KitSourceKey(reference.key)
            guard definitions[key] == nil else { return }
            definitions[key] = LinkDefinition(url: unescapeMarkdown(reference.rawDestination),
                                              title: reference.rawTitle.map(unescapeMarkdown) ?? "")
            lastNewDefinition = offset
        }

        /// The rendering depth guard folds the remaining nested content into
        /// one text leaf. Definitions in that leaf can still resolve links at
        /// the start of the document. Scan the logical container lines here,
        /// without recursing through another potentially unbounded subtree.
        private mutating func readDeepDefinitions(_ bytes: ArraySlice<UInt8>) {
            guard bytes.contains(93), bytes.contains(58) else { return }
            let firstEnd = bytes.firstIndex(of: 10) ?? bytes.endIndex
            let (common, _, _) = MarkdownParser.lineIndentCols(bytes[..<firstEnd])
            var lines: [LineSlice] = []
            var start = bytes.startIndex
            while start < bytes.endIndex {
                let newline = bytes[start...].firstIndex(of: 10) ?? bytes.endIndex
                let end = newline > start && bytes[newline - 1] == 13 ? newline - 1 : newline
                var pos = start
                var col = 0
                prefix: while pos < end && col < common {
                    switch bytes[pos] {
                    case 32: col += 1
                    case 9: col += 4
                    case 62:
                        col += 2
                        if pos + 1 < end && bytes[pos + 1] == 32 { pos += 1 }
                    default: break prefix
                    }
                    pos += 1
                }
                start = min(bytes.endIndex, newline + 1)
                lines.append(.init(contentRange: pos..<end, lineEnd: start))
            }
            var context = ContainerHTMLTail()
            var row = 0
            while row < lines.count {
                let range = lines[row].contentRange
                var text = utf8Slice(source, range: range) ?? ""
                if !context.insideRaw {
                    while let marker = parseListMarker(text) {
                        context = ContainerHTMLTail()
                        text = String(decoding: text.utf8.dropFirst(marker.contentOffsetBytes), as: UTF8.self)
                    }
                    if !context.allowsContinuation, text.drop(while: { $0 == " " }).first == "[",
                       let reference = referenceDefinition(firstLine: text, lines: lines, at: row) {
                        recordDefinition(reference, at: range.lowerBound)
                        row += reference.lineCount
                        continue
                    }
                }
                context.append(text)
                row += 1
            }
        }

        /// Iterative CommonMark + GFM parser enforcing the 511-element nesting bound, optional
        /// 770 flex-container cap on unguarded platforms, and lossless 64-item deep-tail grouping
        /// (`crates/rune-kit/src/markdown/parser.rs`, #1122).
        private mutating func parseIterative(
            rootLines: [LineSlice],
            into outBlocks: inout [MarkdownDocBlock],
            maps outMaps: inout [MarkdownBlockMap],
            sources: inout [MarkdownCodeSource],
            tasks: inout [MarkdownTaskState?],
            blockStarts outStarts: inout [Int],
            cuts: inout [MarkdownCut]
        ) {
            let sourceBytes = Array(source.utf8)
            var frames: [ParseFrame] = [.root(lines: rootLines, index: 0, blocks: [], maps: [], starts: [])]
            // Per-frame `($$, $, \[)` line-index stops where no matching closer exists earlier.
            var noCloseStops: [(Int, Int, Int)] = [(0, 0, 0)]
            var elementDepth = 0
            var layoutCost = 0
            var pastBoundItems = 0
            var activeTaskTextStart: Int?
            var afterReferenceAt: Int?

            func layoutFits(_ add: Int) -> Bool {
                guard let limit = unguardedLayoutLimit else { return true }
                return layoutCost + add <= limit
            }

            func pushFrame(_ frame: ParseFrame) {
                elementDepth += frame.elementCost
                layoutCost += frame.layoutCost
                frames.append(frame)
                noCloseStops.append((0, 0, 0))
            }

            func popFrame() -> ParseFrame {
                let frame = frames.removeLast()
                _ = noCloseStops.removeLast()
                elementDepth -= frame.elementCost
                layoutCost -= frame.layoutCost
                return frame
            }

            func getNoCloseStop(_ frameIdx: Int, closerIdx: Int) -> Int {
                switch closerIdx {
                case 0: return noCloseStops[frameIdx].0
                case 1: return noCloseStops[frameIdx].1
                default: return noCloseStops[frameIdx].2
                }
            }

            func setNoCloseStop(_ frameIdx: Int, closerIdx: Int, value: Int) {
                switch closerIdx {
                case 0: noCloseStops[frameIdx].0 = max(noCloseStops[frameIdx].0, value)
                case 1: noCloseStops[frameIdx].1 = max(noCloseStops[frameIdx].1, value)
                default: noCloseStops[frameIdx].2 = max(noCloseStops[frameIdx].2, value)
                }
            }

            func firstMergedQuoteIndex() -> Int? {
                for idx in frames.indices {
                    if case .mergedQuote = frames[idx] { return idx }
                }
                return nil
            }

            func firstSiblingListIndex() -> Int? {
                for idx in frames.indices {
                    if case .siblingList = frames[idx] { return idx }
                }
                return nil
            }

            func nearestRealContainerIndex() -> Int {
                for idx in stride(from: frames.count - 1, through: 0, by: -1) {
                    switch frames[idx] {
                    case .root, .quote, .list, .item: return idx
                    case .mergedQuote, .siblingList, .tailLines: continue
                    }
                }
                return 0
            }

            func topRealIsListOrItem() -> Bool {
                let idx = nearestRealContainerIndex()
                switch frames[idx] {
                case .list, .item: return true
                default: return false
                }
            }

            func appendToNearestRealContainer(_ block: MarkdownDocBlock, map: MarkdownBlockMap, blockStart: Int) {
                guard !probing else { return }
                switch block {
                case let .para(inline), let .heading(_, inline):
                    if inline.text.isEmpty { return }
                default:
                    break
                }
                let idx = nearestRealContainerIndex()
                switch frames[idx] {
                case .root(let lines, let cursor, var blocks, var maps, var starts):
                    blocks.append(block)
                    maps.append(map)
                    starts.append(blockStart)
                    frames[idx] = .root(lines: lines, index: cursor, blocks: blocks, maps: maps, starts: starts)
                case .quote(let lines, let cursor, let bs, var blocks, var maps):
                    blocks.append(block)
                    maps.append(map)
                    frames[idx] = .quote(lines: lines, index: cursor, blockStart: bs, blocks: blocks, maps: maps)
                case .item(let lines, let cursor, var blocks, var maps):
                    blocks.append(block)
                    maps.append(map)
                    frames[idx] = .item(lines: lines, index: cursor, blocks: blocks, maps: maps)
                case .list(let bs, let start, let tight, let pending, let nextIt, var items, var itemMaps):
                    if !items.isEmpty {
                        items[items.count - 1].append(block)
                        itemMaps[itemMaps.count - 1].append(map)
                    } else {
                        tasks.append(nil)
                        items.append([block])
                        itemMaps.append([map])
                    }
                    frames[idx] = .list(blockStart: bs, start: start, tight: tight, pendingItems: pending, nextItem: nextIt, items: items, itemMaps: itemMaps)
                case .mergedQuote, .siblingList, .tailLines:
                    preconditionFailure("nearestRealContainerIndex returned non-real frame")
                }
            }

            func appendCompletedItem(blocks: [MarkdownDocBlock], maps: [MarkdownBlockMap]) {
                guard !probing else { return }
                for idx in stride(from: frames.count - 1, through: 0, by: -1) {
                    if case .list(let bs, let start, let tight, let pending, let nextIt, var items, var itemMaps) = frames[idx] {
                        items.append(blocks)
                        itemMaps.append(maps)
                        frames[idx] = .list(blockStart: bs, start: start, tight: tight, pendingItems: pending, nextItem: nextIt, items: items, itemMaps: itemMaps)
                        return
                    }
                }
            }

            func emitDeepTail(range: Range<Int>) {
                guard range.lowerBound < range.upperBound else { return }
                readDeepDefinitions(sourceBytes[range])
                let (block, bmap) = MarkdownParser.buildDeepTail(source: source, range: range)
                let idx = nearestRealContainerIndex()
                if case .list(let bs, let start, let tight, let pending, let nextIt, var items, var itemMaps) = frames[idx] {
                    tasks.append(nil)
                    items.append([block])
                    itemMaps.append([bmap])
                    frames[idx] = .list(blockStart: bs, start: start, tight: tight, pendingItems: pending, nextItem: nextIt, items: items, itemMaps: itemMaps)
                } else {
                    appendToNearestRealContainer(block, map: bmap, blockStart: range.lowerBound)
                }
            }

            func deepTailCutStart(at byteOffset: Int) -> Int {
                let clamped = max(0, min(byteOffset, sourceBytes.count))
                var lineStart = 0
                if clamped > 0 {
                    var p = clamped
                    while p > 0 {
                        if sourceBytes[p - 1] == 0x0A {
                            lineStart = p
                            break
                        }
                        p -= 1
                    }
                }
                // Only rewind to line start if everything between lineStart and clamped is container indentation.
                var k = lineStart
                while k < clamped {
                    let ch = sourceBytes[k]
                    if ch == 0x20 || ch == 0x09 || ch == 0x3E {
                        k += 1
                    } else {
                        return clamped
                    }
                }
                return lineStart
            }

            func unwindAbove(_ targetIdx: Int) {
                while frames.count > targetIdx + 1 {
                    let popped = popFrame()
                    switch popped {
                    case let .quote(_, _, bs, blocks, maps):
                        appendToNearestRealContainer(.quote(blocks), map: .quote(maps), blockStart: bs)
                    case let .list(bs, start, _, _, _, items, itemMaps):
                        if !items.isEmpty {
                            appendToNearestRealContainer(.list(start: start, items: items), map: .list(itemMaps), blockStart: bs)
                        }
                    case let .item(_, _, blocks, maps):
                        appendCompletedItem(blocks: blocks, maps: maps)
                    case .mergedQuote, .siblingList, .tailLines, .root:
                        break
                    }
                }
            }

            func isInFreshItem() -> Bool {
                if case let .item(_, _, blocks, _) = frames.last {
                    return blocks.isEmpty
                }
                return false
            }

            func triggerDeepTailIfMergedQuoteExceeded(blockStartByte: Int) -> Bool {
                guard !isInFreshItem(), let mqIdx = firstMergedQuoteIndex() else { return false }
                pastBoundItems += 1
                guard pastBoundItems > MarkdownParser.maxFlattenedTailItems else { return false }
                let ce: Int = if case let .mergedQuote(_, _, rangeEnd) = frames[mqIdx] { rangeEnd } else { sourceBytes.count }
                let cs = deepTailCutStart(at: blockStartByte)
                unwindAbove(mqIdx)
                _ = popFrame()
                pastBoundItems = 0
                tail = .none
                emitDeepTail(range: cs..<ce)
                return true
            }

            func advanceLineCursor(to newIndex: Int) {
                let topIdx = frames.count - 1
                switch frames[topIdx] {
                case let .root(lines, _, blocks, maps, starts):
                    frames[topIdx] = .root(lines: lines, index: newIndex, blocks: blocks, maps: maps, starts: starts)
                case let .quote(lines, _, bs, blocks, maps):
                    frames[topIdx] = .quote(lines: lines, index: newIndex, blockStart: bs, blocks: blocks, maps: maps)
                case let .mergedQuote(lines, _, rangeEnd):
                    frames[topIdx] = .mergedQuote(lines: lines, index: newIndex, rangeEnd: rangeEnd)
                case let .item(lines, _, blocks, maps):
                    frames[topIdx] = .item(lines: lines, index: newIndex, blocks: blocks, maps: maps)
                case let .tailLines(lines, _):
                    frames[topIdx] = .tailLines(lines: lines, index: newIndex)
                case .list, .siblingList:
                    break
                }
            }

            while !frames.isEmpty {
                if probing && frames.count >= 250 {
                    // Deep quote/list flattening needs the constructed tree.
                    needsFullProbe = true
                    return
                }
                let topIdx = frames.count - 1
                switch frames[topIdx] {
                case let .list(bs, start, tight, pendingItems, nextItem, items, itemMaps):
                    if nextItem >= pendingItems.count {
                        _ = popFrame()
                        appendToNearestRealContainer(.list(start: start, items: items), map: .list(itemMaps), blockStart: bs)
                        continue
                    }
                    let next = pendingItems[nextItem]
                    if topIdx == 1, !items.isEmpty, pastBoundItems == 0, !probing,
                       let prior = cuts.last, prior.at < next.rawStart,
                       prior.at == bs || prior.listItems != nil,
                       openDisplayFrom.map({ next.rawStart <= $0 }) ?? true {
                        // Only true siblings at the outer level can restart
                        // independently. Nested and synthetic lists stay intact.
                        let at = next.rawStart
                        var indent = 0
                        while at + indent < sourceBytes.count, sourceBytes[at + indent] == 32 { indent += 1 }
                        if indent <= 3, at + indent < sourceBytes.count, sourceBytes[at + indent] != 9 {
                            cuts.append(MarkdownCut(at: at, blocks: prior.blocks, sources: sources.count,
                                                    tasks: tasks.count, listItems: items.count,
                                                    listTight: prior.listTight))
                        }
                    }
                    frames[topIdx] = .list(blockStart: bs, start: start, tight: tight, pendingItems: pendingItems, nextItem: nextItem + 1, items: items, itemMaps: itemMaps)

                    if firstMergedQuoteIndex() != nil || firstSiblingListIndex() != nil {
                        pastBoundItems += 1
                        if pastBoundItems > MarkdownParser.maxFlattenedTailItems {
                            let cs = deepTailCutStart(at: next.rawStart)
                            if let mqIdx = firstMergedQuoteIndex() {
                                let ce: Int = if case let .mergedQuote(_, _, rangeEnd) = frames[mqIdx] { rangeEnd } else { sourceBytes.count }
                                unwindAbove(mqIdx)
                                _ = popFrame()
                                pastBoundItems = 0
                                tail = .none
                                emitDeepTail(range: cs..<ce)
                            } else if let slIdx = firstSiblingListIndex() {
                                let ce: Int = if case let .siblingList(_, _, rangeEnd) = frames[slIdx] { rangeEnd } else { sourceBytes.count }
                                unwindAbove(slIdx)
                                _ = popFrame()
                                pastBoundItems = 0
                                tail = .none
                                emitDeepTail(range: cs..<ce)
                            }
                            continue
                        }
                    }

                    if let startByte = next.slices.first?.contentRange.lowerBound {
                        tail = .inline(startByte, .paragraph)
                    }
                    activeTaskTextStart = next.task?.isActive == true ? next.slices.first?.contentRange.lowerBound : nil
                    tasks.append(next.task)
                    pushFrame(.item(lines: next.slices, index: 0, blocks: [], maps: []))
                    continue

                case let .siblingList(pendingItems, nextItem, rangeEnd):
                    if nextItem >= pendingItems.count {
                        _ = popFrame()
                        if firstSiblingListIndex() == nil && firstMergedQuoteIndex() == nil {
                            pastBoundItems = 0
                        }
                        continue
                    }
                    let next = pendingItems[nextItem]
                    frames[topIdx] = .siblingList(pendingItems: pendingItems, nextItem: nextItem + 1, rangeEnd: rangeEnd)

                    pastBoundItems += 1
                    if pastBoundItems > MarkdownParser.maxFlattenedTailItems {
                        let cs = deepTailCutStart(at: next.rawStart)
                        if let mqIdx = firstMergedQuoteIndex() {
                            let ce: Int = if case let .mergedQuote(_, _, qEnd) = frames[mqIdx] { qEnd } else { sourceBytes.count }
                            unwindAbove(mqIdx)
                            _ = popFrame()
                            pastBoundItems = 0
                            tail = .none
                            emitDeepTail(range: cs..<ce)
                        } else if let slIdx = firstSiblingListIndex() {
                            let ce: Int = if case let .siblingList(_, _, sEnd) = frames[slIdx] { sEnd } else { sourceBytes.count }
                            unwindAbove(slIdx)
                            _ = popFrame()
                            pastBoundItems = 0
                            tail = .none
                            emitDeepTail(range: cs..<ce)
                        }
                        continue
                    }

                    if let startByte = next.slices.first?.contentRange.lowerBound {
                        tail = .inline(startByte, .paragraph)
                    }
                    activeTaskTextStart = next.task?.isActive == true ? next.slices.first?.contentRange.lowerBound : nil
                    tasks.append(next.task)
                    pushFrame(.item(lines: next.slices, index: 0, blocks: [], maps: []))
                    continue

                case .root, .quote, .mergedQuote, .item, .tailLines:
                    break
                }

                let lines: [LineSlice]
                let i: Int
                let isRoot: Bool
                let rootBlockCount: Int
                switch frames[topIdx] {
                case let .root(l, idx, blocks, _, _):
                    lines = l; i = idx; isRoot = true; rootBlockCount = blocks.count
                case let .quote(l, idx, _, _, _):
                    lines = l; i = idx; isRoot = false; rootBlockCount = 0
                case let .mergedQuote(l, idx, _):
                    lines = l; i = idx; isRoot = false; rootBlockCount = 0
                case let .item(l, idx, _, _):
                    lines = l; i = idx; isRoot = false; rootBlockCount = 0
                case let .tailLines(l, idx):
                    lines = l; i = idx; isRoot = false; rootBlockCount = 0
                case .list, .siblingList:
                    continue
                }

                if i >= lines.count {
                    let finished = popFrame()
                    switch finished {
                    case let .root(_, _, blocks, maps, starts):
                        outBlocks = blocks
                        outMaps = maps
                        outStarts = starts
                    case let .quote(_, _, bs, blocks, maps):
                        appendToNearestRealContainer(.quote(blocks), map: .quote(maps), blockStart: bs)
                    case .mergedQuote:
                        if firstMergedQuoteIndex() == nil && firstSiblingListIndex() == nil {
                            pastBoundItems = 0
                        }
                    case let .item(_, _, blocks, maps):
                        appendCompletedItem(blocks: blocks, maps: maps)
                    case .tailLines, .list, .siblingList:
                        break
                    }
                    continue
                }

                let line = lines[i]
                let raw = utf8Slice(source, range: line.contentRange) ?? ""
                let trimmed = raw.trimmingCharacters(in: .whitespaces)
                let afterDefinition = afterReferenceAt == line.contentRange.lowerBound
                let paragraphStarted = line.paragraph || (afterDefinition &&
                    (indentWidth(raw, column: line.column) >= 4 || trimmed == "-" || trimmed == "+" || trimmed == "*"))
                if trimmed.isEmpty {
                    advanceLineCursor(to: i + 1)
                    continue
                }

                // A reference is defined at a block start, including inside a list item or quote.
                if !paragraphStarted, trimmed.hasPrefix("["), indentWidth(raw, column: line.column) < 4,
                   let reference = referenceDefinition(firstLine: raw, lines: lines, at: i) {
                    recordDefinition(reference, at: lines[i].contentRange.lowerBound)
                    let next = i + reference.lineCount
                    afterReferenceAt = next < lines.count ? lines[next].contentRange.lowerBound : nil
                    advanceLineCursor(to: next)
                    continue
                }

                let blockStartByte = lines[i].contentRange.lowerBound
                if isRoot {
                    pastBoundItems = 0
                    let holdCut = openDisplayFrom.map { blockStartByte > $0 } ?? false
                    if probing {
                        // A heading or HTML-only block can disappear when its
                        // inlines contain no text. Only the full parse knows
                        // whether an earlier table then remains last.
                        if probeColumns > 0 && (trimmed.hasPrefix("#") ||
                            trimmed.hasPrefix("<") || trimmed.hasPrefix("[")) {
                            needsFullProbe = true
                            return
                        }
                        probeColumns = 0
                        pendingStart = nil
                    }
                    if !holdCut && !probing {
                        cuts.append(MarkdownCut(
                            at: blockStartByte,
                            blocks: rootBlockCount,
                            sources: sources.count,
                            tasks: tasks.count
                        ))
                    }
                }

                if !paragraphStarted, let end = MarkdownHTML.blockStart(in: htmlLine(raw, column: line.column)) {
                    tail = .code
                    var line = raw
                    var nextI = i
                    while true {
                        nextI += 1
                        if case let .marker(marker) = end, line.contains(marker) { break }
                        guard nextI < lines.count else { break }
                        line = utf8Slice(source, range: lines[nextI].contentRange) ?? ""
                        if case .blankLine = end, line.utf8.allSatisfy({ $0 == 32 || $0 == 9 }) { break }
                    }
                    if dialect.htmlAsText && !probing {
                        if triggerDeepTailIfMergedQuoteExceeded(blockStartByte: blockStartByte) { continue }
                        var rawText = ""
                        var map = MarkdownSpanMap()
                        for index in i..<nextI {
                            let item = lines[index]
                            let slice = utf8Slice(source, range: item.contentRange) ?? ""
                            let literal = htmlLiteral(item, raw: slice)
                            let range = literal.range
                            appendTabRemainder(literal, baseOffset: baseOffset, text: &rawText, map: &map)
                            let start = rawText.utf8.count
                            rawText.append(utf8Slice(source, range: range) ?? "")
                            let end = rawText.utf8.count
                            map.push(src: (baseOffset + range.lowerBound)..<(baseOffset + range.upperBound), out: start..<end)
                            if index + 1 < nextI {
                                rawText.append("\n")
                                map.push(src: (baseOffset + range.upperBound)..<(baseOffset + lines[index].lineEnd), out: end..<(end + 1))
                            }
                        }
                        appendToNearestRealContainer(.para(.init(text: rawText)), map: .inline(map), blockStart: blockStartByte)
                    }
                    advanceLineCursor(to: nextI)
                    continue
                }

                // 1. Fenced code block (``` or ~~~)
                if !paragraphStarted, let fence = parseFenceHeader(raw) {
                    if triggerDeepTailIfMergedQuoteExceeded(blockStartByte: blockStartByte) { continue }
                    tail = .code
                    var codeRanges: [CodeLine] = []
                    let indent = indentWidth(raw, column: lines[i].column)
                    var j = i + 1
                    var closed = false
                    while j < lines.count {
                        let lineRaw = utf8Slice(source, range: lines[j].contentRange) ?? ""
                        if isFenceCloser(lineRaw, fenceChar: fence.char, minLen: fence.count) {
                            closed = true
                            j += 1
                            break
                        }
                        if !probing { codeRanges.append(codeLine(lines[j], raw: lineRaw, stripping: indent)) }
                        j += 1
                    }
                    if probing { advanceLineCursor(to: j); continue }
                    let hasTrailing = j <= lines.count && !closed && lines.last.map { $0.lineEnd > $0.contentRange.upperBound } == true
                    let (codeText, codeMap) = buildCodeTextAndMap(source: source, baseOffset: baseOffset, lineRanges: codeRanges, closed: closed, hasTrailingNewline: hasTrailing)
                    let langLower = fence.lang?.lowercased()
                    if langLower == "diff" || langLower == "patch" {
                        appendToNearestRealContainer(.diff(codeText), map: .diff(open: !closed, map: codeMap), blockStart: blockStartByte)
                    } else if langLower == "mermaid" {
                        let coloured = (closed || hasTrailing) ? codeText.utf8.count : lastNewlineCut(codeText)
                        sources.append(MarkdownCodeSource(language: fence.lang, open: !closed, colouredBytes: coloured, length: codeText.utf8.count))
                        appendToNearestRealContainer(.mermaid(codeText), map: .code(codeMap), blockStart: blockStartByte)
                    } else {
                        let coloured = (closed || hasTrailing) ? codeText.utf8.count : lastNewlineCut(codeText)
                        sources.append(MarkdownCodeSource(language: fence.lang, open: !closed, colouredBytes: coloured, length: codeText.utf8.count))
                        appendToNearestRealContainer(.code(codeText), map: .code(codeMap), blockStart: blockStartByte)
                    }
                    advanceLineCursor(to: j)
                    continue
                }

                // 2. Thematic break (---, ***, ___) — must precede heading/list check
                if !paragraphStarted, isHorizontalRule(raw) {
                    tail = .none
                    appendToNearestRealContainer(.rule, map: .none, blockStart: blockStartByte)
                    advanceLineCursor(to: i + 1)
                    continue
                }

                // 3. ATX Heading (# ... ######)
                if !paragraphStarted, let (level, headingContentRange) = parseATXHeading(source: source, lineRange: lines[i].contentRange) {
                    if triggerDeepTailIfMergedQuoteExceeded(blockStartByte: blockStartByte) { continue }
                    tail = .inline(blockStartByte, .line)
                    if probing { advanceLineCursor(to: i + 1); continue }
                    let headingStr = utf8Slice(source, range: headingContentRange) ?? ""
                    let (inl, spanMap, _) = parseInline(
                        headingStr,
                        baseOffset: baseOffset + headingContentRange.lowerBound,
                        dialect: dialect,
                        definitions: definitions,
                        trimTrailingCodePad: true
                    )
                    appendToNearestRealContainer(.heading(level: level, inl), map: .inline(spanMap), blockStart: blockStartByte)
                    advanceLineCursor(to: i + 1)
                    continue
                }

                // 4. Indented code block (4 spaces or leading tab)
                if !paragraphStarted, indentWidth(raw, column: line.column) >= 4 {
                    if triggerDeepTailIfMergedQuoteExceeded(blockStartByte: blockStartByte) { continue }
                    tail = .code
                    var ranges: [CodeLine] = []
                    var j = i
                    var lastNonblank = i
                    while j < lines.count {
                        let row = utf8Slice(source, range: lines[j].contentRange) ?? ""
                        if !row.utf8.allSatisfy({ $0 == 32 || $0 == 9 }) {
                            guard indentWidth(row, column: lines[j].column) >= 4 else { break }
                            lastNonblank = j + 1
                        }
                        if !probing { ranges.append(codeLine(lines[j], raw: row, stripping: 4)) }
                        j += 1
                    }
                    if probing { advanceLineCursor(to: lastNonblank); continue }
                    ranges.removeLast(j - lastNonblank)
                    j = lastNonblank
                    let (codeText, codeMap) = buildCodeTextAndMap(source: source, baseOffset: baseOffset, lineRanges: ranges, closed: true, hasTrailingNewline: false)
                    sources.append(MarkdownCodeSource(language: nil, open: false, colouredBytes: codeText.utf8.count, length: codeText.utf8.count))
                    appendToNearestRealContainer(.code(codeText), map: .code(codeMap), blockStart: blockStartByte)
                    advanceLineCursor(to: j)
                    continue
                }

                // 4b. Multi-line display LaTeX equation (`$$`, `$`, or `\[` alone on a line through its closer)
                if !paragraphStarted, indentWidth(raw, column: line.column) < 4, let (closer, closerIdx) = matchDisplayMathOpener(raw) {
                    if i >= getNoCloseStop(topIdx, closerIdx: closerIdx) {
                        var bodyRanges: [Range<Int>] = []
                        var j = i + 1
                        var closed = false
                        var hitStop = false
                        while j < lines.count {
                            let lineStr = utf8Slice(source, range: lines[j].contentRange) ?? ""
                            let lineTrim = lineStr.trimmingCharacters(in: .whitespaces)
                            if lineTrim.isEmpty {
                                setNoCloseStop(topIdx, closerIdx: closerIdx, value: j)
                                hitStop = true
                                break
                            }
                            if lineTrim == closer {
                                closed = true
                                break
                            }
                            if isFenceHeaderBool(lineStr) {
                                setNoCloseStop(topIdx, closerIdx: closerIdx, value: j)
                                hitStop = true
                                break
                            }
                            bodyRanges.append(lines[j].contentRange)
                            j += 1
                        }
                        if closed && !bodyRanges.isEmpty {
                            if triggerDeepTailIfMergedQuoteExceeded(blockStartByte: blockStartByte) { continue }
                            tail = .code
                            if probing { advanceLineCursor(to: j + 1); continue }
                            let (codeText, codeMap) = buildDisplayMathTextAndMap(source: source, baseOffset: baseOffset, lineRanges: bodyRanges)
                            sources.append(MarkdownCodeSource(language: "math", open: false, colouredBytes: codeText.utf8.count, length: codeText.utf8.count))
                            appendToNearestRealContainer(.code(codeText), map: .code(codeMap), blockStart: blockStartByte)
                            advanceLineCursor(to: j + 1)
                            continue
                        } else if !closed && !hitStop {
                            setNoCloseStop(topIdx, closerIdx: closerIdx, value: lines.count)
                            if isRoot {
                                if let existing = openDisplayFrom {
                                    openDisplayFrom = min(existing, blockStartByte)
                                } else {
                                    openDisplayFrom = blockStartByte
                                }
                            }
                        }
                    }
                }

                // 5. Blockquote (> ...)
                if !paragraphStarted, trimmed.hasPrefix(">"), indentWidth(raw, column: line.column) < 4 {
                    var innerLines: [LineSlice] = []
                    var html = ContainerHTMLTail()
                    var j = i
                    while j < lines.count {
                        let lStr = utf8Slice(source, range: lines[j].contentRange) ?? ""
                        let current = lines[j]
                        let indent = indentCut(lStr.utf8, count: 4, column: current.column)
                        let rest = lStr.utf8.dropFirst(indent.bytes)
                        if indent.columns < 4 && rest.first == 62 {
                            let marker = current.column + indent.columns + 1
                            let gap = indentCut(rest.dropFirst(), count: 1, column: marker)
                            let drop = indent.bytes + 1 + gap.bytes - (gap.spaces > 0 ? 1 : 0)
                            let cStart = current.contentRange.lowerBound + drop
                            let slice = LineSlice(contentRange: cStart..<current.contentRange.upperBound,
                                                  lineEnd: current.lineEnd, column: marker + min(1, gap.columns))
                            let content = utf8Slice(source, range: slice.contentRange) ?? ""
                            html.append(htmlLine(content, column: slice.column))
                            innerLines.append(slice)
                            j += 1
                        } else if lStr.trimmingCharacters(in: .whitespaces).isEmpty {
                            break
                        } else if !innerLines.isEmpty && html.allowsContinuation
                                    && !interruptsContainer(lStr, column: current.column) {
                            var continuation = current
                            continuation.lazy = true
                            innerLines.append(continuation)
                            j += 1
                        } else {
                            break
                        }
                    }
                    let quoteRangeEnd = (j > i ? lines[j - 1].lineEnd : lines[i].lineEnd)
                    advanceLineCursor(to: j)
                    if elementDepth + 2 <= MarkdownParser.maxElementDepth && layoutFits(2) {
                        pushFrame(.quote(lines: innerLines, index: 0, blockStart: blockStartByte, blocks: [], maps: []))
                    } else {
                        pushFrame(.mergedQuote(lines: innerLines, index: 0, rangeEnd: quoteRangeEnd))
                    }
                    continue
                }

                // 6. List (- / * / + / 1. / 1))
                if !paragraphStarted, let firstMarker = parseListMarker(raw, column: line.column) {
                    let isOrdered = firstMarker.ordered
                    let startNum = firstMarker.start
                    var contentIndent = firstMarker.contentIndent
                    var pendingItems: [PendingListItem] = []
                    var tight = true
                    var html = ContainerHTMLTail()
                    var j = i
                    while j < lines.count {
                        let current = lines[j]
                        let lStr = utf8Slice(source, range: current.contentRange) ?? ""
                        if lStr.utf8.allSatisfy({ $0 == 32 || $0 == 9 }) {
                            var peek = j + 1
                            while peek < lines.count {
                                let look = utf8Slice(source, range: lines[peek].contentRange) ?? ""
                                if !look.utf8.allSatisfy({ $0 == 32 || $0 == 9 }) { break }
                                peek += 1
                            }
                            guard peek < lines.count, let item = pendingItems.last else { break }
                            let peekStr = utf8Slice(source, range: lines[peek].contentRange) ?? ""
                            let emptyItem = item.slices.count == 1 && item.slices[0].contentRange.isEmpty
                            if let pm = parseListMarker(peekStr, column: lines[peek].column),
                               pm.ordered == isOrdered, pm.marker == firstMarker.marker,
                               !isHorizontalRule(peekStr), emptyItem || pm.indent < contentIndent {
                                if emptyItem { contentIndent = 4 }
                                tight = false
                                j = peek
                                continue
                            }
                            if emptyItem || indentWidth(peekStr, column: lines[peek].column) < contentIndent { break }
                            tight = false
                            html.append("")
                            for blank in lines[j..<peek] {
                                let rawBlank = utf8Slice(source, range: blank.contentRange) ?? ""
                                pendingItems[pendingItems.count - 1].slices.append(
                                    containerSlice(blank, raw: rawBlank, columns: contentIndent)
                                )
                            }
                            j = peek
                            continue
                        }

                        let indent = indentWidth(lStr, column: current.column)
                        if indent < contentIndent && isHorizontalRule(lStr) { break }
                        if let marker = parseListMarker(lStr, column: current.column),
                           marker.ordered == isOrdered, marker.marker == firstMarker.marker,
                           marker.indent < contentIndent {
                            contentIndent = marker.contentIndent
                            var cStart = current.contentRange.lowerBound + marker.contentOffsetBytes
                            var taskState: MarkdownTaskState?
                            if let rest = utf8Slice(source, range: cStart..<current.contentRange.upperBound),
                               let task = parseTaskCheckboxPrefix(rest, ordered: isOrdered, hasNewline: current.lineEnd > current.contentRange.upperBound) {
                                taskState = MarkdownTaskState(state: task.state, markerOffset: baseOffset + cStart + task.boxLeadBytes)
                                cStart += task.dropBytes
                            }
                            let slice = LineSlice(contentRange: cStart..<current.contentRange.upperBound,
                                                  lineEnd: current.lineEnd, column: current.column + contentIndent,
                                                  paragraph: taskState != nil)
                            html = ContainerHTMLTail()
                            let content = utf8Slice(source, range: slice.contentRange) ?? ""
                            html.append(htmlLine(content, column: slice.column))
                            pendingItems.append(PendingListItem(slices: [slice], task: taskState, rawStart: current.contentRange.lowerBound))
                            j += 1
                        } else if !pendingItems.isEmpty {
                            if indent >= contentIndent {
                                let slice = containerSlice(current, raw: lStr, columns: contentIndent)
                                let content = utf8Slice(source, range: slice.contentRange) ?? ""
                                html.append(htmlLine(content, column: slice.column))
                                pendingItems[pendingItems.count - 1].slices.append(slice)
                                j += 1
                            } else if html.allowsContinuation && parseListMarker(lStr, column: current.column) == nil
                                        && !interruptsContainer(lStr, column: current.column) {
                                var continuation = current
                                continuation.lazy = true
                                pendingItems[pendingItems.count - 1].slices.append(continuation)
                                j += 1
                            } else {
                                break
                            }
                        } else {
                            break
                        }
                    }
                    if isRoot, !probing, cuts.last?.at == blockStartByte {
                        cuts[cuts.count - 1].listTight = tight
                    }
                    let listRangeEnd = (j > i ? lines[j - 1].lineEnd : lines[i].lineEnd)
                    advanceLineCursor(to: j)

                    if (elementDepth + 2 <= MarkdownParser.maxElementDepth && layoutFits(3)) || !topRealIsListOrItem() {
                        pushFrame(.list(
                            blockStart: blockStartByte,
                            start: isOrdered ? startNum : nil,
                            tight: tight,
                            pendingItems: pendingItems,
                            nextItem: 0,
                            items: [],
                            itemMaps: []
                        ))
                    } else {
                        // Flatten deeper list items as siblings in the enclosing list (`ListSlot::SiblingItems`).
                        if case let .item(itemLines, itemNext, itemBlocks, itemMaps) = frames.last {
                            _ = popFrame()
                            appendCompletedItem(blocks: itemBlocks, maps: itemMaps)
                            if itemNext < itemLines.count {
                                pushFrame(.tailLines(lines: itemLines, index: itemNext))
                            }
                        }
                        pushFrame(.siblingList(pendingItems: pendingItems, nextItem: 0, rangeEnd: listRangeEnd))
                    }
                    continue
                }

                // 7. GFM Table (header + delimiter row)
                if !paragraphStarted, i + 1 < lines.count, raw.contains("|"),
                   !endsInEscapedBreak(raw), !lines[i + 1].lazy,
                   let nextRaw = utf8Slice(source, range: lines[i + 1].contentRange),
                   let aligns = parseTableDelimiterAlignments(nextRaw) {
                    let headCells = splitTableRow(raw, baseOffset: baseOffset + lines[i].contentRange.lowerBound)
                    if headCells.count == aligns.count {
                        if triggerDeepTailIfMergedQuoteExceeded(blockStartByte: blockStartByte) { continue }
                        tail = .none
                        let cappedAligns = Array(aligns.prefix(MarkdownParser.maxTableColumns))
                        if probing && isRoot { probeColumns = cappedAligns.count }
                        var headInlines: [MarkdownInline] = []
                        var headMaps: [MarkdownSpanMap] = []
                        for cell in headCells.prefix(MarkdownParser.maxTableColumns) {
                            tail = .inline(cell.offset, .cell)
                            if probing { continue }
                            let (inl, sm, _) = parseTableCell(cell.text, offset: cell.offset, dialect: dialect, definitions: definitions)
                            headInlines.append(inl)
                            headMaps.append(sm)
                        }
                        var bodyRows: [[MarkdownInline]] = []
                        var rowMaps: [[MarkdownSpanMap]] = []
                        var j = i + 2
                        var lastOpen = false
                        while j < lines.count {
                            let rowRaw = utf8Slice(source, range: lines[j].contentRange) ?? ""
                            let rTrim = rowRaw.trimmingCharacters(in: .whitespaces)
                            if rTrim.isEmpty || rTrim == "|" || isFenceHeaderBool(rowRaw) || isHorizontalRule(rowRaw) ||
                               parseATXHeading(source: source, lineRange: lines[j].contentRange) != nil ||
                               rTrim.hasPrefix(">") || parseListMarker(rowRaw) != nil ||
                               MarkdownHTML.blockStart(in: rowRaw, interruptsParagraph: true) != nil {
                                break
                            }
                            lastOpen = (lines[j].lineEnd == lines[j].contentRange.upperBound)
                            let cells = splitTableRow(rowRaw, baseOffset: baseOffset + lines[j].contentRange.lowerBound,
                                                      maxColumns: cappedAligns.count)
                            if probing {
                                if let cell = cells.last { tail = .inline(cell.offset, .cell) }
                                j += 1
                                continue
                            }
                            var rInl: [MarkdownInline] = []
                            var rMap: [MarkdownSpanMap] = []
                            for cell in cells {
                                tail = .inline(cell.offset, .cell)
                                let (inl, sm, _) = parseTableCell(cell.text, offset: cell.offset, dialect: dialect, definitions: definitions)
                                rInl.append(inl)
                                rMap.append(sm)
                            }
                            while rInl.count < cappedAligns.count {
                                rInl.append(MarkdownInline(text: ""))
                                rMap.append(MarkdownSpanMap())
                            }
                            bodyRows.append(rInl)
                            rowMaps.append(rMap)
                            j += 1
                        }
                        if probing { advanceLineCursor(to: j); continue }
                        let table = MarkdownTableAST(align: cappedAligns, head: headInlines, rows: bodyRows, open: lastOpen)
                        appendToNearestRealContainer(.table(table), map: .table(head: headMaps, rows: rowMaps), blockStart: blockStartByte)
                        advanceLineCursor(to: j)
                        continue
                    }
                }

                // 8. Setext Heading (single- or multi-line paragraph followed by === or ---)
                // and 9. Paragraph (joining soft lines, breaking on container starts or interrupt-numbered continuations, lifting standalone images on root)
                if triggerDeepTailIfMergedQuoteExceeded(blockStartByte: blockStartByte) { continue }
                var paraRanges: [Range<Int>] = [lines[i].contentRange]
                var setextLevel: Int? = nil
                var j = i + 1
                while j < lines.count {
                    let nextRaw = utf8Slice(source, range: lines[j].contentRange) ?? ""
                    let nextTrim = nextRaw.trimmingCharacters(in: .whitespaces)
                    let nextIndent = indentWidth(nextRaw, column: lines[j].column)
                    // A leading pipe permits a table to start directly after
                    // prose. Without it, the following lines stay prose.
                    if nextIndent < 4, !lines[j].lazy, nextTrim.hasPrefix("|"), !endsInEscapedBreak(nextRaw),
                       j + 1 < lines.count, !lines[j + 1].lazy,
                       let delimiter = utf8Slice(source, range: lines[j + 1].contentRange),
                       let aligns = parseTableDelimiterAlignments(delimiter),
                       splitTableRow(nextRaw, baseOffset: 0).count == aligns.count {
                        break
                    }
                    if !lines[j].lazy && nextIndent < 4 && !nextTrim.isEmpty
                        && (nextTrim.allSatisfy { $0 == "=" } || nextTrim.allSatisfy { $0 == "-" }) {
                        // Single-line display math `$$...$$` is a display math block, not a setext heading.
                        if paraRanges.count == 1 && singleLineDisplayMathRange(source: source, lineRange: paraRanges[0]) != nil {
                            break
                        }
                        setextLevel = (nextTrim.first == "=") ? 1 : 2
                        break
                    }
                    if nextTrim.isEmpty ||
                        MarkdownHTML.blockStart(in: nextRaw, interruptsParagraph: true) != nil ||
                        isFenceHeaderBool(nextRaw) ||
                        isHorizontalRule(nextRaw) ||
                        parseATXHeading(source: source, lineRange: lines[j].contentRange) != nil ||
                        (nextIndent < 4 && nextTrim.hasPrefix(">")) {
                        break
                    }
                    if let lm = parseListMarker(nextRaw, column: lines[j].column) {
                        let itemTail = utf8Slice(source, range: (lines[j].contentRange.lowerBound + lm.contentOffsetBytes)..<lines[j].contentRange.upperBound)?
                            .trimmingCharacters(in: .whitespaces) ?? ""
                        if !itemTail.isEmpty && (!lm.ordered || lm.start == 1) { break }
                    }
                    paraRanges.append(lines[j].contentRange)
                    j += 1
                }
                if let lvl = setextLevel {
                    tail = .inline(blockStartByte, .line)
                    if probing { advanceLineCursor(to: j + 1); continue }
                    let (inl, sm, _) = joinAndParseParagraphLines(paraRanges, blockStart: blockStartByte, allowImageLift: false, trimOuterWhitespace: true)
                    appendToNearestRealContainer(.heading(level: lvl, inl), map: .inline(sm), blockStart: blockStartByte)
                    advanceLineCursor(to: j + 1)
                    continue
                }
                tail = .inline(blockStartByte, .paragraph)
                // Single-line display equation paragraph: `$$...$$` alone on its line.
                if paraRanges.count == 1,
                   let singleTexRange = singleLineDisplayMathRange(source: source, lineRange: paraRanges[0]) {
                    tail = .code
                    if probing { advanceLineCursor(to: j); continue }
                    let (codeText, codeMap) = buildDisplayMathTextAndMap(source: source, baseOffset: baseOffset, lineRanges: [singleTexRange])
                    sources.append(MarkdownCodeSource(language: "math", open: false, colouredBytes: codeText.utf8.count, length: codeText.utf8.count))
                    appendToNearestRealContainer(.code(codeText), map: .code(codeMap), blockStart: blockStartByte)
                    advanceLineCursor(to: j)
                    continue
                }
                if probing {
                    if isRoot && trimmed.hasPrefix("|") { pendingStart = blockStartByte }
                    advanceLineCursor(to: j)
                    continue
                }
                var pBlocks: [MarkdownDocBlock] = []
                var pMaps: [MarkdownBlockMap] = []
                var pStarts: [Int] = []
                // Only loose items contain true paragraphs. In tight items
                // a continuation like "2. nested" remains ordinary text.
                let container = nearestRealContainerIndex()
                let tightItem: Bool
                if case .item = frames[container], container > 0,
                   case let .list(_, _, tight, _, _, _, _) = frames[container - 1] {
                    tightItem = tight
                } else {
                    tightItem = topRealIsListOrItem()
                }
                let numbered = tightItem ? [] : numberedInterruptions(paraRanges, bytes: sourceBytes)
                let firstEnd = numbered.first?.line ?? paraRanges.count
                emitParagraphLines(
                    firstEnd == paraRanges.count ? paraRanges : Array(paraRanges.prefix(firstEnd)),
                    blockStart: blockStartByte,
                    allowImageLift: true,
                    activeTask: activeTaskTextStart == blockStartByte,
                    preserveFirstIndent: false,
                    into: &pBlocks, maps: &pMaps, starts: &pStarts
                )
                if let first = numbered.first {
                    var items: [[MarkdownDocBlock]] = []
                    var maps: [[MarkdownBlockMap]] = []
                    for (index, marker) in numbered.enumerated() {
                        let end = index + 1 < numbered.count ? numbered[index + 1].line : paraRanges.count
                        var itemLines = Array(paraRanges[marker.line..<end])
                        itemLines[0] = marker.content
                        var item: [MarkdownDocBlock] = []
                        var itemMaps: [MarkdownBlockMap] = []
                        var itemStarts: [Int] = []
                        emitParagraphLines(
                            itemLines, blockStart: marker.content.lowerBound, allowImageLift: true,
                            activeTask: false, preserveFirstIndent: true,
                            into: &item, maps: &itemMaps, starts: &itemStarts
                        )
                        tasks.append(nil)
                        items.append(item)
                        maps.append(itemMaps)
                    }
                    // A synthetic list cannot be a restart cut. Parsing from
                    // the first number alone would make a different list.
                    appendBlock(.list(start: first.number, items: items), map: .list(maps),
                                start: paraRanges[first.line].lowerBound,
                                to: &pBlocks, maps: &pMaps, starts: &pStarts)
                }
                for idx in pBlocks.indices {
                    appendToNearestRealContainer(pBlocks[idx], map: pMaps[idx], blockStart: pStarts[idx])
                }
                advanceLineCursor(to: j)
            }
        }

        private struct NumberedInterruption {
            var line: Int
            var number: UInt64
            var content: Range<Int>
        }

        /// Rune recognizes replies that continue numbering after a heading
        /// such as a bold line. This applies to paragraph events only, after
        /// headings, real lists, labels and inline markup have been resolved.
        private func numberedInterruptions(
            _ lines: [Range<Int>], bytes: [UInt8]
        ) -> [NumberedInterruption] {
            guard lines.count > 1 else { return [] }
            var candidates: [Int: NumberedInterruption] = [:]
            var base = 0
            for (index, range) in lines.enumerated() {
                defer { base += range.count + 1 }
                guard index > 0 else { continue }
                let line = bytes[range].drop(while: { $0 == 32 || $0 == 9 })
                let digits = line.prefix(10).prefix(while: { (48...57).contains($0) })
                guard (1...9).contains(digits.count), digits.endIndex + 2 < range.upperBound,
                      bytes[digits.endIndex] == 46,
                      bytes[digits.endIndex + 1] == 32 || bytes[digits.endIndex + 1] == 9,
                      let number = UInt64(String(decoding: digits, as: UTF8.self)) else { continue }
                let content = (digits.endIndex + 2)..<range.upperBound
                guard bytes[content].contains(where: { $0 != 32 && $0 != 9 }) else { continue }
                candidates[base + line.startIndex - range.lowerBound] =
                    NumberedInterruption(line: index, number: number, content: content)
            }
            guard !candidates.isEmpty else { return [] }
            var joined = [UInt8]()
            joined.reserveCapacity(base)
            var breaks = Set<Int>()
            for (index, range) in lines.enumerated() {
                if index > 0 { breaks.insert(joined.count); joined.append(10) }
                joined.append(contentsOf: bytes[range])
            }
            let opaque = scanOpaqueInlineRanges(joined)
            let syntax = scanInlineSyntax(joined, dialect: dialect, definitions: definitions, lineBreaks: breaks, opaqueRanges: opaque)
            var i = 0, depth = 0, opaqueIndex = 0
            var result: [NumberedInterruption] = []
            while i < joined.count {
                while opaqueIndex < opaque.count && opaque[opaqueIndex].upperBound <= i { opaqueIndex += 1 }
                if opaqueIndex < opaque.count, opaque[opaqueIndex].lowerBound == i {
                    i = opaque[opaqueIndex].upperBound
                } else if let end = syntax.labels[i]?.afterClose ?? syntax.math[i] {
                    i = end
                } else if let event = syntax.delimiters[i] {
                    depth += event.opens ? 1 : -1
                    i += event.width
                } else {
                    if depth == 0, let marker = candidates[i] { result.append(marker) }
                    i += 1
                }
            }
            return result
        }

        private func joinAndParseParagraphLines(
            _ lineRanges: [Range<Int>],
            blockStart: Int,
            allowImageLift: Bool,
            activeTask: Bool = false,
            preserveFirstIndent: Bool = false,
            trimOuterWhitespace: Bool
        ) -> (MarkdownInline, MarkdownSpanMap, [LiftedImage]) {
            // Reconstruct combined text + exact byte mapping from line slices while handling hard breaks (`  \n` / `\\\n`)
            var joined = ""
            var lineBreaks: Set<Int> = []
            var srcSegments: [(src: Range<Int>, out: Range<Int>)] = []
            for (idx, lr) in lineRanges.enumerated() {
                let lineStr = utf8Slice(source, range: lr) ?? ""
                // Leave line endings intact until code and HTML have claimed
                // their contents. Only a prose break drops adjacent whitespace.
                let trimLead = idx == 0 && !preserveFirstIndent ? lineStr.prefix(while: { $0 == " " || $0 == "\t" }).count : 0
                var cleanStr = trimLead > 0 ? String(lineStr.dropFirst(trimLead)) : lineStr
                if trimOuterWhitespace && idx + 1 == lineRanges.count {
                    while cleanStr.last == " " || cleanStr.last == "\t" { cleanStr.removeLast() }
                }
                let cleanByteStart = baseOffset + lr.lowerBound + (trimLead > 0 ? String(lineStr.prefix(trimLead)).utf8.count : 0)
                let cleanByteEnd = cleanByteStart + cleanStr.utf8.count
                let outStart = joined.utf8.count
                joined.append(cleanStr)
                let outEnd = joined.utf8.count
                if outStart < outEnd {
                    srcSegments.append((cleanByteStart..<cleanByteEnd, outStart..<outEnd))
                }
                if idx + 1 < lineRanges.count {
                    let brStart = joined.utf8.count
                    lineBreaks.insert(brStart)
                    joined.append("\n")
                    let brEnd = joined.utf8.count
                    let nlByte = baseOffset + lr.upperBound
                    srcSegments.append((nlByte..<min(baseOffset + lineRanges[idx + 1].lowerBound, nlByte + 1), brStart..<brEnd))
                }
            }

            return parseInline(
                joined,
                baseOffset: baseOffset + blockStart,
                customSrcMap: srcSegments,
                lineBreaks: lineBreaks,
                dialect: dialect,
                definitions: definitions,
                trimTrailingCodePad: true,
                collectLiftableImages: allowImageLift,
                activeTask: activeTask
            )
        }

        private mutating func emitParagraphLines(
            _ lineRanges: [Range<Int>],
            blockStart: Int,
            allowImageLift: Bool,
            activeTask: Bool,
            preserveFirstIndent: Bool,
            into blocks: inout [MarkdownDocBlock],
            maps: inout [MarkdownBlockMap],
            starts: inout [Int]
        ) {
            let (inl, rawMap, liftedImages) = joinAndParseParagraphLines(
                lineRanges,
                blockStart: blockStart,
                allowImageLift: allowImageLift,
                activeTask: activeTask,
                preserveFirstIndent: preserveFirstIndent,
                trimOuterWhitespace: false
            )

            if allowImageLift && !liftedImages.isEmpty {
                // Split paragraph around top-level lifted images
                var cursor = 0
                for img in liftedImages {
                    if img.start > cursor {
                        let sub = sliceInline(inl, map: rawMap, range: cursor..<img.start, trimCodePad: true, dialect: dialect)
                        if !sub.inline.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            appendBlock(.para(sub.inline), map: .inline(sub.map), start: blockStart, to: &blocks, maps: &maps, starts: &starts)
                        }
                    }
                    let altMap = sliceSpanMap(rawMap, range: img.start..<img.end, shiftOut: -img.start)
                    appendBlock(.image(src: img.src, alt: img.alt, title: img.title), map: .inline(altMap), start: blockStart, to: &blocks, maps: &maps, starts: &starts)
                    cursor = img.end
                }
                if cursor < inl.text.utf8.count {
                    let sub = sliceInline(inl, map: rawMap, range: cursor..<inl.text.utf8.count, trimCodePad: true, dialect: dialect)
                    if !sub.inline.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        appendBlock(.para(sub.inline), map: .inline(sub.map), start: blockStart, to: &blocks, maps: &maps, starts: &starts)
                    }
                }
            } else {
                appendBlock(.para(inl), map: .inline(rawMap), start: blockStart, to: &blocks, maps: &maps, starts: &starts)
            }
        }
    }

    // MARK: Inline Parser (CommonMark spans, backtick pads, links with URL, GFM autolinks)

    private struct LiftedImage {
        var start: Int
        var end: Int
        var src: String
        var alt: String
        var title: String
    }

    /// GFM removes one slash before each escaped pipe before parsing the
    /// cell, including code, reference labels and destinations. Keep exact
    /// byte ranges so searches still point into the unmodified source.
    private static func parseTableCell(
        _ raw: String, offset: Int, dialect: MarkdownDialect, definitions: [KitSourceKey: LinkDefinition]
    ) -> (MarkdownInline, MarkdownSpanMap, [LiftedImage]) {
        guard raw.contains("\\|") else {
            return parseInline(raw, baseOffset: offset, dialect: dialect, definitions: definitions, trimTrailingCodePad: true)
        }
        let bytes = Array(raw.utf8)
        var cooked = [UInt8]()
        var sources: [(src: Range<Int>, out: Range<Int>)] = []
        var start = 0, i = 0
        func append(_ end: Int) {
            guard start < end else { return }
            let out = cooked.count
            cooked.append(contentsOf: bytes[start..<end])
            sources.append(((offset + start)..<(offset + end), out..<cooked.count))
        }
        while i + 1 < bytes.count {
            if bytes[i] == 92 && bytes[i + 1] == 124 {
                append(i)
                let out = cooked.count
                cooked.append(124)
                sources.append(((offset + i)..<(offset + i + 2), out..<cooked.count))
                i += 2
                start = i
            } else {
                i += 1
            }
        }
        append(bytes.count)
        return parseInline(String(decoding: cooked, as: UTF8.self), baseOffset: offset,
                           customSrcMap: sources, dialect: dialect, definitions: definitions, trimTrailingCodePad: true)
    }

    private static func parseInline(
        _ input: String,
        baseOffset: Int,
        customSrcMap: [(src: Range<Int>, out: Range<Int>)]? = nil,
        lineBreaks: Set<Int> = [],
        dialect: MarkdownDialect,
        definitions: [KitSourceKey: LinkDefinition],
        trimTrailingCodePad: Bool,
        collectLiftableImages: Bool = false,
        activeTask: Bool = false
    ) -> (MarkdownInline, MarkdownSpanMap, [LiftedImage]) {
        let bytes = Array(input.utf8)
        var pendingTaskStrike = activeTask
        var text = ""
        var spans: [MarkdownStyleSpan] = []
        var links: [MarkdownLinkSpan] = []
        var map = MarkdownSpanMap()
        var lifted: [LiftedImage] = []
        var excludedAutolinkRanges: [Range<Int>] = []
        // Start offsets of currently open inline runs (link / strike / strong / em / alt),
        // shifted past a trailing `\u{200B}` break opportunity when appended to `CLOSE`.
        var openStarts: [Int] = []
        // O(1) tracker for the most recently appended non-link closing `.codePad` so `appendRaw`
        // never linearly scans `spans` on huge paragraphs (`#135` / `#2566` / r522).
        var pendingCloseCodePad: (spanIndex: Int, end: Int, lastScalar: Unicode.Scalar?)? = nil
        let backwardScanCounter = backwardScanStore()
        let syntax = scanInlineSyntax(bytes, dialect: dialect, definitions: definitions, lineBreaks: lineBreaks)

        // Tokens arrive in source order. Advancing this cursor once per
        // line or escape keeps long joined paragraphs linear in input size.
        var sourceIndex = 0
        func mappedSegments(_ lo: Int, _ hi: Int) -> ArraySlice<(src: Range<Int>, out: Range<Int>)> {
            guard let segments = customSrcMap else { return [] }
            while sourceIndex > 0 && segments[sourceIndex - 1].out.upperBound > lo { sourceIndex -= 1 }
            while sourceIndex < segments.count && segments[sourceIndex].out.upperBound <= lo { sourceIndex += 1 }
            var end = sourceIndex
            while end < segments.count && segments[end].out.lowerBound < hi { end += 1 }
            return segments[sourceIndex..<end]
        }

        func mapInputRange(_ lo: Int, _ hi: Int) -> Range<Int> {
            let segments = mappedSegments(lo, hi)
            guard let first = segments.first, let last = segments.last else {
                return (baseOffset + lo)..<(baseOffset + hi)
            }
            let before = first.src.count == first.out.count ? max(0, lo - first.out.lowerBound) : 0
            let after = last.src.count == last.out.count ? max(0, last.out.upperBound - hi) : 0
            return (first.src.lowerBound + before)..<(last.src.upperBound - after)
        }

        func pushMappedRanges(inputLo: Int, inputHi: Int, outLo: Int, outHi: Int) {
            guard outLo < outHi, inputLo < inputHi else { return }
            guard inputHi - inputLo == outHi - outLo, customSrcMap != nil else {
                map.push(src: mapInputRange(inputLo, inputHi), out: outLo..<outHi)
                return
            }
            let segments = mappedSegments(inputLo, inputHi)
            if segments.isEmpty {
                map.push(src: (baseOffset + inputLo)..<(baseOffset + inputHi), out: outLo..<outHi)
                return
            }
            for segment in segments {
                let overlap = segment.out.clamped(to: inputLo..<inputHi)
                let start = outLo + overlap.lowerBound - inputLo
                let source: Range<Int>
                if segment.src.count == segment.out.count {
                    let raw = segment.src.lowerBound + overlap.lowerBound - segment.out.lowerBound
                    source = raw..<(raw + overlap.count)
                } else {
                    source = segment.src
                }
                map.push(src: source, out: start..<(start + overlap.count))
            }
        }

        func appendRaw(_ s: String, srcLo: Int, srcHi: Int) {
            guard !s.isEmpty else { return }
            let prevLen = text.utf8.count
            if let pending = pendingCloseCodePad {
                backwardScanCounter.steps += 1
                pendingCloseCodePad = nil
                if pending.end == prevLen,
                   let nextScalar = s.unicodeScalars.first,
                   shouldBreakAfterCodeScalar(pending.lastScalar, next: nextScalar) {
                    text.append("\u{200B}")
                    let newLen = text.utf8.count
                    spans[pending.spanIndex].end = newLen
                    for k in openStarts.indices where openStarts[k] == prevLen {
                        openStarts[k] = newLen
                    }
                }
            } else if !spans.isEmpty {
                backwardScanCounter.steps += 1
            }
            let out0 = text.utf8.count
            text.append(s)
            let out1 = text.utf8.count
            pushMappedRanges(inputLo: srcLo, inputHi: srcHi, outLo: out0, outHi: out1)
        }

        func appendInlineMath(srcLo: Int, srcHi: Int) {
            let rawMath = String(decoding: bytes[srcLo..<srcHi], as: UTF8.self)
            let out0 = text.utf8.count
            text.append(rawMath)
            let out1 = text.utf8.count
            spans.append(MarkdownStyleSpan(start: out0, end: out1, style: .math))
            pushMappedRanges(inputLo: srcLo, inputHi: srcHi, outLo: out0, outHi: out1)
        }

        func appendTokens() {
            var openLabels: [(match: BracketLinkMatch, image: Bool, liftedCount: Int)] = []
            var inLink = false
            var emDepth = 0
            let hi = bytes.count
            var i = 0
            while i < hi {
                let b = bytes[i]
                if let label = openLabels.last, label.match.closeBracket == i {
                    openLabels.removeLast()
                    let start = openStarts.removeLast()
                    let end = text.utf8.count
                    let link = label.match
                    if label.image {
                        if start < end { excludedAutolinkRanges.append(start..<end) }
                        if collectLiftableImages, !inLink, emDepth == 0, !link.url.isEmpty,
                           label.liftedCount == lifted.count {
                            let alt = utf8Slice(text, range: start..<end) ?? ""
                            lifted.append(LiftedImage(start: start, end: end, src: link.url, alt: alt, title: link.title))
                            pendingCloseCodePad = nil
                        }
                    } else {
                        inLink = false
                        if start < end {
                            spans.append(MarkdownStyleSpan(start: start, end: end, style: .link))
                            links.append(MarkdownLinkSpan(start: start, end: end, url: link.url))
                        }
                    }
                    i = link.afterClose
                    continue
                }
                if b == 32 || b == 9 || b == 10 {
                    let start = i
                    while i < hi && (bytes[i] == 32 || bytes[i] == 9) { i += 1 }
                    if lineBreaks.contains(i) {
                        let hard = i - start >= 2 && bytes[i - 2] == 32 && bytes[i - 1] == 32
                        let fresh = text.isEmpty || lifted.last?.end == text.utf8.count
                        if hard || !fresh {
                            appendRaw(hard || dialect.hardBreaks ? "\n" : " ", srcLo: i, srcHi: i + 1)
                        }
                        i += 1
                        while i < hi && (bytes[i] == 32 || bytes[i] == 9) { i += 1 }
                        continue
                    }
                    if start < i {
                        appendRaw(String(decoding: bytes[start..<i], as: UTF8.self), srcLo: start, srcHi: i)
                        continue
                    }
                }

                if let end = syntax.math[i] {
                    appendInlineMath(srcLo: i, srcHi: end)
                    i = end
                    continue
                }

                // 1. Backslash escape
                if b == 0x5C && i + 1 < hi {
                    let next = bytes[i + 1]
                    if next == 0x0A { // '\\\n' already normalized to '\n' or skip
                        let out0 = text.utf8.count
                        text.append("\n")
                        map.push(src: mapInputRange(i, i + 2), out: out0..<text.utf8.count)
                        i += 2
                        while i < hi && (bytes[i] == 32 || bytes[i] == 9) { i += 1 }
                        continue
                    }
                    if isASCIIPunctuation(next) {
                        let ch = String(UnicodeScalar(next))
                        appendRaw(ch, srcLo: i, srcHi: i + 2)
                        i += 2
                        continue
                    }
                }

                // 2. Code span (`...` / ``...``)
                if b == 0x60 {
                    var tickCount = 0
                    while i + tickCount < hi && bytes[i + tickCount] == 0x60 { tickCount += 1 }
                    if let closeStart = findClosingTicks(bytes, from: i + tickCount, limit: hi, count: tickCount) {
                        let innerLo = i + tickCount
                        let innerHi = closeStart
                        var inner = String(bytes: bytes[innerLo..<innerHi], encoding: .utf8) ?? ""
                        inner = inner.replacingOccurrences(of: "\r\n", with: " ")
                            .replacingOccurrences(of: "\r", with: " ")
                            .replacingOccurrences(of: "\n", with: " ")
                        // CommonMark trims a single space byte at each end.
                        // A following combining mark belongs to the code,
                        // even if it clusters with that space in Swift.
                        let trim = inner.utf8.first == 32 && inner.utf8.last == 32 &&
                            inner.utf8.contains { $0 != 32 }
                        let trimmedInner = trim
                            ? String(decoding: inner.utf8.dropFirst().dropLast(), as: UTF8.self)
                            : inner
                        let contentLo = innerLo + (trim ? 1 : 0)
                        let contentHi = innerHi - (trim ? 1 : 0)
                        let open = inLink ? MarkdownInline.linkOpenPad : MarkdownInline.openPad
                        let close = inLink ? MarkdownInline.linkClosePad : MarkdownInline.closePad
                        let padOpenStart = text.utf8.count
                        if !inLink, lifted.last?.end != text.utf8.count,
                           let prevScalar = text.unicodeScalars.last, shouldBreakBeforeCode(prevScalar, code: trimmedInner) {
                            text.append("\u{200B}")
                        }
                        text.append(open)
                        let codeStart = text.utf8.count
                        text.append(trimmedInner)
                        let codeEnd = text.utf8.count
                        text.append(close)
                        let padCloseEnd = text.utf8.count

                        spans.append(MarkdownStyleSpan(start: padOpenStart, end: codeStart, style: .codePad))
                        spans.append(MarkdownStyleSpan(start: codeStart, end: codeEnd, style: .code))
                        let closePadIdx = spans.count
                        spans.append(MarkdownStyleSpan(start: codeEnd, end: padCloseEnd, style: .codePad))
                        pendingCloseCodePad = inLink ? nil : (closePadIdx, padCloseEnd, trimmedInner.unicodeScalars.last)
                        if codeStart < codeEnd {
                            pushMappedRanges(inputLo: contentLo, inputHi: contentHi, outLo: codeStart, outHi: codeEnd)
                        }
                        i = closeStart + tickCount
                        continue
                    } else {
                        appendRaw(String(repeating: "`", count: tickCount), srcLo: i, srcHi: i + tickCount)
                        i += tickCount
                        continue
                    }
                }

                if let link = syntax.labels[i] {
                    let image = b == 0x21
                    openStarts.append(text.utf8.count)
                    openLabels.append((link, image, lifted.count))
                    if !image { inLink = true }
                    i += image ? 2 : 1
                    continue
                }

                if b == 0x3C {
                    let rest = bytes[i..<hi]
                    if let end = MarkdownHTML.autolinkEnd(rest) {
                        let destination = String(decoding: bytes[(i + 1)..<(end - 1)], as: UTF8.self)
                        openStarts.append(text.utf8.count)
                        appendRaw(destination, srcLo: i + 1, srcHi: end - 1)
                        let start = openStarts.removeLast()
                        spans.append(MarkdownStyleSpan(start: start, end: text.utf8.count, style: .link))
                        links.append(MarkdownLinkSpan(start: start, end: text.utf8.count, url: destination))
                        i = end
                        continue
                    }
                    if let end = MarkdownHTML.inlineEnd(rest) {
                        if dialect.htmlAsText {
                            let html = String(decoding: bytes[i..<end], as: UTF8.self)
                            appendRaw(dialect.hardBreaks ? html : html.replacingOccurrences(of: "\n", with: " "),
                                      srcLo: i, srcHi: end)
                        }
                        i = end
                        continue
                    }
                }

                // GFM lets the tilde inside [~] open a strike delimiter.
                // The task owns that opener, so discard only its matching
                // single closer. Double strikes and escaped tildes still parse.
                if pendingTaskStrike, b == 0x7E, syntax.delimiters[i] == nil, !inLink, emDepth == 0, i > 0,
                   bytes[i - 1] != 0x7E, bytes[i - 1] != 0x20, bytes[i - 1] != 0x09,
                   bytes[i - 1] != 0x0A, i + 1 == hi || bytes[i + 1] != 0x7E {
                    pendingTaskStrike = false
                    i += 1
                    continue
                }

                if let event = syntax.delimiters[i] {
                    if event.opens {
                        openStarts.append(text.utf8.count)
                        emDepth += 1
                    } else {
                        let start = openStarts.removeLast()
                        let end = text.utf8.count
                        if start < end {
                            spans.append(MarkdownStyleSpan(start: start, end: end, style: event.style))
                        }
                        emDepth -= 1
                    }
                    i += event.width
                    continue
                }

                // 8. HTML entity `&...;`
                if b == 0x26, let (decoded, nextIdx) = MarkdownEntities.decode(bytes, at: i, limit: hi) {
                    appendRaw(decoded, srcLo: i, srcHi: nextIdx)
                    i = nextIdx
                    continue
                }

                // The syntax bytes are ASCII, so these bounds never split a
                // Unicode scalar. Emit a plain run with one source-map push.
                let start = i
                i += 1
                while i < hi && !isInlineSyntaxByte(bytes[i]) { i += 1 }
                appendRaw(String(decoding: bytes[start..<i], as: UTF8.self), srcLo: start, srcHi: i)
            }
        }

        appendTokens()

        var inline = MarkdownInline(text: text, spans: spans, links: links)
        if trimTrailingCodePad {
            trimEndingCodePadding(&inline, map: &map)
        }
        if !excludedAutolinkRanges.isEmpty {
            let limit = inline.text.utf8.count
            inline.imageRanges = excludedAutolinkRanges.compactMap { range in
                let upper = min(range.upperBound, limit)
                return range.lowerBound < upper ? range.lowerBound..<upper : nil
            }
        }
        // Lifted images split the paragraph into independent text runs.
        // URL boundary checks must see the real start and end of each run.
        if lifted.isEmpty && (dialect.autolink || dialect.autolinkCode) {
            applyGFMAutolinks(to: &inline, excluding: inline.imageRanges, dialect: dialect)
        }
        inline.preparedBidi = MarkdownInlineBidi(inline)
        return (inline, map, lifted)
    }

    private static func trimEndingCodePadding(_ inl: inout MarkdownInline, map: inout MarkdownSpanMap) {
        let len = inl.text.utf8.count
        let trimmedStr = inl.text.trimmingTrailingWhitespaceOnly()
        let cut: Int
        if trimmedStr.hasSuffix("\u{2069}") {
            let restLen = trimmedStr.utf8.count - "\u{2069}".utf8.count
            if let pad = inl.spans.last(where: { $0.style == .codePad && $0.start == restLen }) {
                cut = pad.end
            } else {
                cut = trimmedStr.utf8.count
            }
        } else {
            cut = trimmedStr.utf8.count
        }
        guard cut < len else { return }
        inl.text = utf8Slice(inl.text, range: 0..<cut) ?? inl.text
        inl.spans = inl.spans.compactMap { s in
            let hi = min(s.end, cut)
            return s.start < hi ? MarkdownStyleSpan(start: s.start, end: hi, style: s.style) : nil
        }
        inl.links = inl.links.compactMap { l in
            let hi = min(l.end, cut)
            return l.start < hi ? MarkdownLinkSpan(start: l.start, end: hi, url: l.url) : nil
        }
        map.truncateOut(cut)
    }

    private final class BackwardScanStore {
        var steps: Int = 0
    }

    private static func backwardScanStore() -> BackwardScanStore {
        runeExecutionLocal(forKey: "rune.kit.markdownBackwardScanSteps", create: BackwardScanStore.init)
    }

    internal static func resetBackwardScanSteps() {
        backwardScanStore().steps = 0
    }

    internal static func backwardScanSteps() -> Int {
        backwardScanStore().steps
    }

    private static func applyGFMAutolinks(
        to inl: inout MarkdownInline, excluding: [Range<Int>], dialect: MarkdownDialect
    ) {
        let hasScheme = inl.text.contains("://")
        guard hasScheme || (dialect.autolink && inl.text.contains("www.")) else { return }
        var rawForbidden: [Range<Int>] = []
        rawForbidden.reserveCapacity(inl.links.count + excluding.count)
        for l in inl.links where l.start < l.end {
            rawForbidden.append(l.start..<l.end)
        }
        for r in excluding where !r.isEmpty {
            rawForbidden.append(r)
        }
        for sp in inl.spans where sp.start < sp.end {
            switch sp.style {
            case .code, .codePad, .link, .math:
                rawForbidden.append(sp.start..<sp.end)
            case .strong, .em, .strike:
                break
            }
        }
        rawForbidden.sort { ($0.lowerBound, $0.upperBound) < ($1.lowerBound, $1.upperBound) }
        var scans = dialect.autolink ? MarkdownAutolink.scan(inl.text, excluding: rawForbidden, standalone: false) : []
        if dialect.autolinkCode && hasScheme {
            let code = MarkdownAutolink.eligibleCodeSegments(inl, images: excluding)
            if !code.isEmpty {
                scans += MarkdownAutolink.scan(inl.text, excluding: [], standalone: false, codeSegments: code)
            }
        }
        guard !scans.isEmpty else { return }
        let needSort = !inl.links.isEmpty || scans.count > 1
        for m in scans {
            let b0 = inl.text.utf8.distance(from: inl.text.startIndex, to: m.range.lowerBound)
            let b1 = inl.text.utf8.distance(from: inl.text.startIndex, to: m.range.upperBound)
            inl.spans.append(MarkdownStyleSpan(start: b0, end: b1, style: .link))
            inl.links.append(MarkdownLinkSpan(start: b0, end: b1, url: m.url))
        }
        if needSort {
            inl.links.sort { ($0.start, $0.end) < ($1.start, $1.end) }
            // Keep `.link` spans in `inl.spans` ordered by `(start, end)` to match `inl.links` (`autolink.rs`).
            var k = 0
            for i in inl.spans.indices where inl.spans[i].style == .link {
                inl.spans[i].start = inl.links[k].start
                inl.spans[i].end = inl.links[k].end
                k += 1
            }
        }
    }

    private static func sliceInline(
        _ inl: MarkdownInline,
        map: MarkdownSpanMap,
        range: Range<Int>,
        trimCodePad: Bool,
        dialect: MarkdownDialect
    ) -> (inline: MarkdownInline, map: MarkdownSpanMap) {
        guard let subStr = utf8Slice(inl.text, range: range) else {
            return (MarkdownInline(), MarkdownSpanMap())
        }
        let adjLo = range.lowerBound
        let adjHi = range.upperBound
        let spans = inl.spans.compactMap { s -> MarkdownStyleSpan? in
            let lo = max(s.start, adjLo) - adjLo
            let hi = min(s.end, adjHi) - adjLo
            return lo < hi ? MarkdownStyleSpan(start: lo, end: hi, style: s.style) : nil
        }
        let links = inl.links.compactMap { l -> MarkdownLinkSpan? in
            let lo = max(l.start, adjLo) - adjLo
            let hi = min(l.end, adjHi) - adjLo
            return lo < hi ? MarkdownLinkSpan(start: lo, end: hi, url: l.url) : nil
        }
        var out = MarkdownInline(text: subStr, spans: spans, links: links)
        out.imageRanges = inl.imageRanges.compactMap { original in
            let lower = max(original.lowerBound, adjLo) - adjLo
            let upper = min(original.upperBound, adjHi) - adjLo
            return lower < upper ? lower..<upper : nil
        }
        var subMap = sliceSpanMap(map, range: adjLo..<adjHi, shiftOut: -adjLo)
        if trimCodePad {
            trimEndingCodePadding(&out, map: &subMap)
        }
        if dialect.autolink || dialect.autolinkCode {
            applyGFMAutolinks(to: &out, excluding: out.imageRanges, dialect: dialect)
        }
        out.preparedBidi = MarkdownInlineBidi(out)
        return (out, subMap)
    }

    private static func sliceSpanMap(_ map: MarkdownSpanMap, range: Range<Int>, shiftOut: Int) -> MarkdownSpanMap {
        var out = MarkdownSpanMap()
        for seg in map.segments where seg.out.upperBound > range.lowerBound && seg.out.lowerBound < range.upperBound {
            let o0 = max(seg.out.lowerBound, range.lowerBound)
            let o1 = min(seg.out.upperBound, range.upperBound)
            if o0 < o1 {
                let source: Range<Int>
                if seg.src.count == seg.out.count {
                    let s0 = seg.src.lowerBound + o0 - seg.out.lowerBound
                    source = s0..<(s0 + o1 - o0)
                } else {
                    source = seg.src
                }
                out.push(src: source, out: (o0 + shiftOut)..<(o1 + shiftOut))
            }
        }
        return out
    }

    // MARK: Inline Scanner Helpers

    private struct BracketLinkMatch {
        var closeBracket: Int
        var url: String
        var title: String
        var afterClose: Int
    }

    private struct InlineSyntax {
        var math: [Int: Int] = [:]
        var labels: [Int: BracketLinkMatch] = [:]
        var delimiters: [Int: MarkdownDelimiters.Event] = [:]
    }

    /// Resolve brackets inside out, skipping escaped and opaque text. Once a
    /// link is accepted, an enclosing non-image label can no longer be a link.
    /// Each label then owns its emphasis delimiters independently.
    private static func scanInlineSyntax(
        _ bytes: [UInt8], dialect: MarkdownDialect, definitions: [KitSourceKey: LinkDefinition],
        lineBreaks: Set<Int>, opaqueRanges: [Range<Int>]? = nil
    ) -> InlineSyntax {
        var syntax = InlineSyntax()
        let math = mayHaveInlineMathBytes(bytes)
        let hasDelimiters = bytes.contains(42) || bytes.contains(95) || bytes.contains(126)
        guard math || hasDelimiters || bytes.contains(91) else { return syntax }
        let opaque = opaqueRanges ?? scanOpaqueInlineRanges(bytes)
        var opaqueIndex = 0, parenNoClose = 0
        var skips: [Int: Int] = [:]
        var opens: [(start: Int, image: Bool)] = []
        var lastLink = -1
        var i = 0
        while i < bytes.count {
            while opaqueIndex < opaque.count && opaque[opaqueIndex].upperBound <= i { opaqueIndex += 1 }
            let nextOpaque = opaqueIndex < opaque.count ? opaque[opaqueIndex].lowerBound : bytes.count
            let byte = bytes[i]
            if i == nextOpaque {
                skips[i] = opaque[opaqueIndex].upperBound
                i = opaque[opaqueIndex].upperBound
                continue
            }
            if math && (byte == 92 || byte == 36) {
                var end: Int?
                if byte == 92 {
                    if i + 1 < bytes.count, bytes[i + 1] == 40, i + 2 > parenNoClose {
                        switch parenAt(bytes, at: i, end: bytes.count) {
                        case .matched(let found): end = found
                        case .unclosed(let stop): parenNoClose = stop
                        }
                    }
                } else if i + 1 < bytes.count && bytes[i + 1] == 36 {
                    end = displayAt(bytes, at: i, end: bytes.count)
                } else {
                    end = inlineAt(bytes, at: i, end: bytes.count, allowSuffix: dialect.mathAllowSuffix)
                }
                if let end, end <= nextOpaque {
                    syntax.math[i] = end
                    skips[i] = end
                    i = end
                    continue
                }
                if byte == 36 {
                    repeat { i += 1 } while i < bytes.count && bytes[i] == 36
                    continue
                }
            }
            if byte == 92, i + 1 < bytes.count, isASCIIPunctuation(bytes[i + 1]) {
                i += 2
                continue
            }
            if byte == 33, i + 1 < bytes.count, bytes[i + 1] == 91 {
                opens.append((i, true))
                i += 2
                continue
            }
            if byte == 91 {
                opens.append((i, false))
            } else if byte == 93, let open = opens.popLast(), open.image || open.start > lastLink,
                      let link = matchBracketLink(
                        bytes: bytes, openBracket: open.image ? open.start + 1 : open.start,
                        closeBracket: i, definitions: definitions, lineBreaks: lineBreaks
                      ) {
                if !open.image { lastLink = open.start }
                syntax.labels[open.start] = link
                skips[open.start] = link.afterClose
                i = link.afterClose
                continue
            }
            i += 1
        }
        if hasDelimiters {
            MarkdownDelimiters.resolve(bytes, in: bytes.indices, result: &syntax.delimiters) { skips[$0] }
            for (start, link) in syntax.labels {
                let label = start + (bytes[start] == 33 ? 2 : 1)
                MarkdownDelimiters.resolve(bytes, in: label..<link.closeBracket, result: &syntax.delimiters) { skips[$0] }
            }
        }
        return syntax
    }

    private static func matchBracketLink(
        bytes: [UInt8], openBracket: Int, closeBracket: Int,
        definitions: [KitSourceKey: LinkDefinition], lineBreaks: Set<Int>
    ) -> BracketLinkMatch? {
        let limit = bytes.count
        if let inline = MarkdownReference.inlineDestination(bytes, at: closeBracket + 1, lineBreaks: lineBreaks) {
            return BracketLinkMatch(closeBracket: closeBracket, url: unescapeMarkdown(inline.url),
                                    title: unescapeMarkdown(inline.title), afterClose: inline.end)
        }

        guard !definitions.isEmpty else { return nil }
        // Full and collapsed references. A well-formed second label suppresses the
        // shortcut even when its destination is missing.
        func label() -> String {
            String(decoding: bytes[(openBracket + 1)..<closeBracket], as: UTF8.self)
        }
        if closeBracket + 1 < limit && bytes[closeBracket + 1] == 0x5B {
            let start = closeBracket + 2
            var end = start
            while end < limit {
                if bytes[end] == 0x5C && end + 1 < limit && isASCIIPunctuation(bytes[end + 1]) { end += 2; continue }
                if bytes[end] == 0x5B || bytes[end] == 0x5D { break }
                end += 1
            }
            if end < limit && bytes[end] == 0x5D {
                let raw = end == start ? label() : String(decoding: bytes[start..<end], as: UTF8.self)
                if let key = MarkdownReference.key(raw) {
                    guard let def = definitions[KitSourceKey(key)] else { return nil }
                    return BracketLinkMatch(closeBracket: closeBracket, url: def.url, title: def.title, afterClose: end + 1)
                }
            }
        }

        if let key = MarkdownReference.key(label()), let def = definitions[KitSourceKey(key)] {
            return BracketLinkMatch(closeBracket: closeBracket, url: def.url, title: def.title, afterClose: closeBracket + 1)
        }
        return nil
    }

    private static func findClosingTicks(_ bytes: [UInt8], from start: Int, limit: Int, count: Int) -> Int? {
        var i = start
        while i < limit {
            if bytes[i] == 0x60 {
                var len = 0
                while i + len < limit && bytes[i + len] == 0x60 { len += 1 }
                if len == count { return i }
                i += len
                continue
            }
            i += 1
        }
        return nil
    }

    private static func unescapeMarkdown(_ raw: String) -> String {
        guard raw.utf8.contains(92) || raw.utf8.contains(38) else { return raw }
        let bytes = Array(raw.utf8)
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)
        var i = 0
        while i < bytes.count {
            if bytes[i] == 92, i + 1 < bytes.count, isASCIIPunctuation(bytes[i + 1]) {
                out.append(bytes[i + 1])
                i += 2
            } else if bytes[i] == 38, let (text, next) = MarkdownEntities.decode(bytes, at: i, limit: bytes.count) {
                out.append(contentsOf: text.utf8)
                i = next
            } else {
                out.append(bytes[i])
                i += 1
            }
        }
        return String(decoding: out, as: UTF8.self)
    }

    private static func isASCIIPunctuation(_ b: UInt8) -> Bool {
        (b >= 0x21 && b <= 0x2F) || (b >= 0x3A && b <= 0x40) || (b >= 0x5B && b <= 0x60) || (b >= 0x7B && b <= 0x7E)
    }

    private static func isASCIIAlphaNum(_ b: UInt8) -> Bool {
        (b >= 0x30 && b <= 0x39) || (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A)
    }

    private static func isInlineSyntaxByte(_ byte: UInt8) -> Bool {
        switch byte {
        case 9, 10, 32, 33, 36, 38, 42, 60, 91, 92, 93, 95, 96, 126: true
        default: false
        }
    }

    // MARK: Block Scanner Helpers

    private static func appendBlock(
        _ b: MarkdownDocBlock,
        map: MarkdownBlockMap,
        start: Int,
        to blocks: inout [MarkdownDocBlock],
        maps: inout [MarkdownBlockMap],
        starts: inout [Int]
    ) {
        switch b {
        case let .para(inline), let .heading(_, inline):
            if inline.text.isEmpty { return }
        default: break
        }
        blocks.append(b)
        maps.append(map)
        starts.append(start)
    }

    private static func lastNewlineCut(_ text: String) -> Int {
        guard let idx = text.lastIndex(of: "\n") else { return 0 }
        return text.utf8.distance(from: text.startIndex, to: idx)
    }

    private static func buildCodeTextAndMap(
        source: String,
        baseOffset: Int,
        lineRanges: [CodeLine],
        closed: Bool,
        hasTrailingNewline: Bool
    ) -> (String, MarkdownSpanMap) {
        _ = hasTrailingNewline
        _ = closed
        var text = ""
        var map = MarkdownSpanMap()
        for (idx, part) in lineRanges.enumerated() {
            let lr = part.range
            let line = utf8Slice(source, range: lr) ?? ""
            appendTabRemainder(part, baseOffset: baseOffset, text: &text, map: &map)
            let out0 = text.utf8.count
            text.append(line)
            let out1 = text.utf8.count
            if out0 < out1 {
                map.push(src: (baseOffset + lr.lowerBound)..<(baseOffset + lr.upperBound), out: out0..<out1)
            }
            if idx + 1 < lineRanges.count {
                let nl0 = text.utf8.count
                text.append("\n")
                map.push(src: (baseOffset + lr.upperBound)..<(baseOffset + lr.upperBound + 1), out: nl0..<(nl0 + 1))
            }
        }
        return (text, map)
    }

    private static func parseFenceHeader(_ raw: String) -> (char: Character, count: Int, lang: String?)? {
        let stripped = raw.drop(while: { $0 == " " })
        let leadSpaces = raw.count - stripped.count
        guard leadSpaces <= 3, let first = stripped.first, first == "`" || first == "~" else { return nil }
        let count = stripped.prefix(while: { $0 == first }).count
        guard count >= 3 else { return nil }
        let info = String(stripped.dropFirst(count)).trimmingCharacters(in: .whitespaces)
        if first == "`" && info.contains("`") { return nil }
        let word = info.split(whereSeparator: { $0.isWhitespace || $0 == "," }).first.map(String.init)
        return (first, count, (word?.isEmpty == false) ? word : nil)
    }

    private static func isFenceHeaderBool(_ raw: String) -> Bool {
        parseFenceHeader(raw) != nil
    }

    private static func isFenceCloser(_ raw: String, fenceChar: Character, minLen: Int) -> Bool {
        let stripped = raw.drop(while: { $0 == " " })
        guard raw.count - stripped.count <= 3 else { return false }
        let count = stripped.prefix(while: { $0 == fenceChar }).count
        guard count >= minLen else { return false }
        return stripped.dropFirst(count).allSatisfy { $0.isWhitespace }
    }

    /// When a container or fence consumes only the first columns of a tab,
    /// the unconsumed columns are literal spaces mapped to that one authored byte.
    private struct CodeLine {
        var range: Range<Int>
        var spaces: Int
    }

    private static func codeLine(_ line: LineSlice, raw: String, stripping count: Int) -> CodeLine {
        let cut = indentCut(raw.utf8, count: count, column: line.column)
        let start = line.contentRange.lowerBound + cut.bytes
        return CodeLine(range: start..<line.contentRange.upperBound, spaces: cut.spaces)
    }

    private static func htmlLine(_ raw: String, column: Int) -> String {
        guard column % 4 != 0, raw.utf8.first == 9 else { return raw }
        return String(repeating: " ", count: 4 - column % 4) + raw.dropFirst()
    }

    private static func htmlLiteral(_ line: LineSlice, raw: String) -> CodeLine {
        let range = line.contentRange
        guard line.column % 4 != 0, raw.utf8.first == 9 else { return CodeLine(range: range, spaces: 0) }
        return CodeLine(range: (range.lowerBound + 1)..<range.upperBound, spaces: 4 - line.column % 4)
    }

    private static func interruptsContainer(_ raw: String, column: Int) -> Bool {
        guard indentWidth(raw, column: column) < 4 else { return false }
        if let marker = parseListMarker(raw, column: column) {
            if raw.utf8.dropFirst(marker.contentOffsetBytes).contains(where: { $0 != 32 && $0 != 9 }) { return true }
        }
        return MarkdownHTML.blockStart(in: raw, interruptsParagraph: true) != nil
            || isFenceHeaderBool(raw) || isHorizontalRule(raw)
            || parseATXHeading(source: raw, lineRange: 0..<raw.utf8.count) != nil
            || raw.utf8.drop(while: { $0 == 32 || $0 == 9 }).first == 62
    }

    private static func appendTabRemainder(
        _ part: CodeLine, baseOffset: Int, text: inout String, map: inout MarkdownSpanMap
    ) {
        guard part.spaces > 0 else { return }
        let start = text.utf8.count
        let end = baseOffset + part.range.lowerBound
        text.append(String(repeating: " ", count: part.spaces))
        map.push(src: (end - 1)..<end, out: start..<text.utf8.count)
    }

    private static func isHorizontalRule(_ trimmed: String) -> Bool {
        guard indentWidth(trimmed) < 4 else { return false }
        let compact = trimmed.filter { $0 != " " && $0 != "\t" }
        guard compact.count >= 3, let first = compact.first else { return false }
        return (first == "-" || first == "*" || first == "_") && compact.allSatisfy { $0 == first }
    }

    private static func parseATXHeading(source: String, lineRange: Range<Int>) -> (level: Int, contentRange: Range<Int>)? {
        guard let raw = utf8Slice(source, range: lineRange) else { return nil }
        let trimmedLead = raw.drop(while: { $0 == " " })
        let leadBytes = raw.utf8.count - String(trimmedLead).utf8.count
        guard leadBytes <= 3, trimmedLead.hasPrefix("#") else { return nil }
        let hashes = trimmedLead.prefix(while: { $0 == "#" })
        guard (1...6).contains(hashes.count) else { return nil }
        let afterHashes = trimmedLead.dropFirst(hashes.count)
        guard afterHashes.isEmpty || afterHashes.first == " " || afterHashes.first == "\t" else { return nil }
        var content = afterHashes.trimmingCharacters(in: .whitespaces)
        var innerStart = lineRange.lowerBound + leadBytes + hashes.count + (afterHashes.utf8.count - String(afterHashes.drop(while: { $0 == " " || $0 == "\t" })).utf8.count)
        // Strip optional closing ### sequence preceded by whitespace
        if let lastSpace = content.lastIndex(where: { $0.isWhitespace }),
           content[content.index(after: lastSpace)...].allSatisfy({ $0 == "#" }) {
            content = String(content[..<lastSpace]).trimmingCharacters(in: .whitespaces)
        } else if content.allSatisfy({ $0 == "#" }) {
            content = ""
        }
        innerStart = min(innerStart, lineRange.upperBound)
        let innerEnd = min(lineRange.upperBound, innerStart + content.utf8.count)
        return (hashes.count, innerStart..<innerEnd)
    }

    private struct ListMarkerInfo {
        var indent: Int
        var ordered: Bool
        var marker: Character
        var start: UInt64
        var contentIndent: Int
        var contentOffsetBytes: Int
    }

    private static func parseListMarker(_ raw: String, column: Int = 0) -> ListMarkerInfo? {
        let lead = indentCut(raw.utf8, count: 4, column: column)
        guard lead.columns < 4 else { return nil }
        let body = raw.utf8.dropFirst(lead.bytes)
        guard let first = body.first else { return nil }
        let marker: UInt8
        let start: UInt64
        let ordered: Bool
        let markerWidth: Int
        if first == 45 || first == 42 || first == 43 {
            marker = first
            markerWidth = 1
            ordered = false
            start = 1
        } else {
            let digits = body.prefix(10).prefix { (48...57).contains($0) }
            guard (1...9).contains(digits.count),
                  let delimiter = body.dropFirst(digits.count).first, delimiter == 46 || delimiter == 41,
                  let number = UInt64(String(decoding: digits, as: UTF8.self)) else { return nil }
            marker = delimiter
            markerWidth = digits.count + 1
            start = number
            ordered = true
        }
        let after = body.dropFirst(markerWidth)
        let markerEnd = lead.columns + markerWidth
        let pad = indentCut(after, count: 5, column: column + markerEnd)
        guard pad.columns > 0 || after.isEmpty else { return nil }
        // A blank first line or a gap wider than four uses one column of
        // padding. Extra indentation belongs to the item, possibly code.
        let useOne = pad.columns > 4 || after.dropFirst(pad.bytes).isEmpty
        let gap = useOne ? indentCut(after, count: 1, column: column + markerEnd) : pad
        return ListMarkerInfo(
            indent: lead.columns, ordered: ordered, marker: Character(Unicode.Scalar(marker)), start: start,
            contentIndent: markerEnd + (useOne ? 1 : pad.columns),
            contentOffsetBytes: lead.bytes + markerWidth + gap.bytes - (gap.spaces > 0 ? 1 : 0)
        )
    }

    private static func parseTaskCheckboxPrefix(_ rest: String, ordered: Bool, hasNewline: Bool) -> (state: MarkdownTaskBoxState, boxLeadBytes: Int, dropBytes: Int)? {
        let leadBlanks = rest.prefix(while: { $0 == " " || $0 == "\t" }).utf8.count
        guard leadBlanks <= 3 else { return nil }
        let afterLead = leadBlanks == 0 ? rest : (utf8Slice(rest, range: leadBlanks..<rest.utf8.count) ?? "")
        if afterLead.hasPrefix("[ ] ") || afterLead.hasPrefix("[ ]\t") {
            return (.open, leadBlanks, leadBlanks + 4)
        }
        if afterLead.hasPrefix("[x] ") || afterLead.hasPrefix("[X] ") || afterLead.hasPrefix("[x]\t") || afterLead.hasPrefix("[X]\t") {
            return (.done, leadBlanks, leadBlanks + 4)
        }
        if hasNewline && afterLead == "[ ]" { return (.open, leadBlanks, leadBlanks + 3) }
        if hasNewline && (afterLead == "[x]" || afterLead == "[X]") { return (.done, leadBlanks, leadBlanks + 3) }
        if !ordered && afterLead.hasPrefix("[~]") {
            let tail = afterLead.dropFirst(3)
            let space = tail.prefix(while: { $0 == " " || $0 == "\t" }).utf8.count
            if space > 0 && !tail.dropFirst(space).trimmingCharacters(in: .whitespaces).isEmpty {
                return (.active, leadBlanks, leadBlanks + 3 + space)
            }
        }
        return nil
    }

    // MARK: CJK/Punctuation Break Helpers Around Inline Code (`parser.rs`, #2566)

    private static func isCjkLetter(_ s: Unicode.Scalar) -> Bool {
        switch s.value {
        case 0x1100...0x11FF,
             0x3005...0x3007,
             0x3040...0x309F,
             0x30A0...0x30FF,
             0x3100...0x312F,
             0x3130...0x318F,
             0x31A0...0x31BF,
             0x3400...0x4DBF,
             0x4E00...0x9FFF,
             0xAC00...0xD7AF,
             0xF900...0xFAFF,
             0xFF66...0xFF9F,
             0x20000...0x323AF:
            return true
        default:
            return false
        }
    }

    private static func isCjkNonStarter(_ s: Unicode.Scalar) -> Bool {
        switch s.value {
        case 0x3005, 0x309D, 0x309E, 0x30FD, 0x30FE, 0x30FC, 0x30FB, 0xFF65,
             0x3041, 0x3043, 0x3045, 0x3047, 0x3049, 0x3063, 0x3083, 0x3085, 0x3087, 0x308E, 0x3095, 0x3096,
             0x30A1, 0x30A3, 0x30A5, 0x30A7, 0x30A9, 0x30C3, 0x30E3, 0x30E5, 0x30E7, 0x30EE, 0x30F5, 0x30F6,
             0xFF67, 0xFF68, 0xFF69, 0xFF6A, 0xFF6B, 0xFF6F, 0xFF6C, 0xFF6D, 0xFF6E, 0xFF70:
            return true
        default:
            return false
        }
    }

    private static func isBreakAfterPunct(_ s: Unicode.Scalar) -> Bool {
        switch s.value {
        case 0x3001, 0x3002, 0xFF0C, 0xFF0E, 0xFF1A, 0xFF1B, 0xFF01, 0xFF1F,
             0xFF09, 0xFF3D, 0xFF5D,
             0x300D, 0x300F, 0x3011, 0x300B, 0x3009, 0x3015, 0x3017, 0x3019, 0x301B, 0x301E, 0x301F,
             0x30FB, 0xFF65, 0xFF61, 0xFF63, 0xFF64,
             0x301C, 0xFF5E, 0xFF0F, 0xFF5C,
             0x2014, 0x2026:
            return true
        default:
            return false
        }
    }

    private static func isCjkOpenPunct(_ s: Unicode.Scalar) -> Bool {
        switch s.value {
        case 0xFF08, 0xFF3B, 0xFF5B,
             0x300C, 0x300E, 0x3010, 0x300A, 0x3008, 0x3014, 0x3016, 0x3018, 0x301A, 0x301D, 0xFF62:
            return true
        default:
            return false
        }
    }

    private static func isOpenOrPrefix(_ s: Unicode.Scalar) -> Bool {
        switch s.value {
        case 0x28, 0x5B, 0x7B, 0x3C, 0x22, 0x27, 0x201C, 0x2018, 0x00A1, 0x00BF:
            return true
        default:
            return isCjkOpenPunct(s)
        }
    }

    private static func shouldBreakBeforeCode(_ prev: Unicode.Scalar, code: String) -> Bool {
        if prev.properties.isWhitespace || prev.value == 0x2D || prev.value == 0x2013 {
            return false
        }
        if isCjkLetter(prev) || isBreakAfterPunct(prev) {
            return true
        }
        guard !isOpenOrPrefix(prev), let first = code.unicodeScalars.first else { return false }
        return (isCjkLetter(first) && !isCjkNonStarter(first)) || isCjkOpenPunct(first)
    }

    private static func shouldBreakAfterCodeScalar(_ last: Unicode.Scalar?, next: Unicode.Scalar) -> Bool {
        if next.properties.isWhitespace {
            return false
        }
        if (isCjkLetter(next) && !isCjkNonStarter(next)) || isCjkOpenPunct(next) || next.value == 0x2014 {
            return true
        }
        let isAsciiAlnum = (next.value >= 0x30 && next.value <= 0x39)
            || (next.value >= 0x41 && next.value <= 0x5A)
            || (next.value >= 0x61 && next.value <= 0x7A)
        guard isAsciiAlnum, let last else { return false }
        return isCjkLetter(last) || isBreakAfterPunct(last)
    }

    // MARK: LaTeX Math Parsing Helpers (`markdown/parser/math.rs`, #1294/#1350/#2740)

    private enum ParenScanResult {
        case matched(Int?)
        case unclosed(Int)
    }

    private static func matchDisplayMathOpener(_ raw: String) -> (closer: String, index: Int)? {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        switch trimmed {
        case "$$": return ("$$", 0)
        case "$": return ("$", 1)
        case "\\[": return ("\\]", 2)
        default: return nil
        }
    }

    private static func singleLineDisplayMathRange(source: String, lineRange: Range<Int>) -> Range<Int>? {
        guard let line = utf8Slice(source, range: lineRange) else { return nil }
        let b = Array(line.utf8)
        var tStart = 0
        var tEnd = b.count
        while tStart < tEnd && (b[tStart] == 0x20 || b[tStart] == 0x09 || b[tStart] == 0x0D) { tStart += 1 }
        while tEnd > tStart && (b[tEnd - 1] == 0x20 || b[tEnd - 1] == 0x09 || b[tEnd - 1] == 0x0D) { tEnd -= 1 }
        guard tEnd - tStart > 4, b[tStart] == 0x24, b[tStart + 1] == 0x24,
              displayAt(b, at: tStart, end: tEnd) == tEnd else { return nil }
        return (lineRange.lowerBound + tStart + 2)..<(lineRange.lowerBound + tEnd - 2)
    }

    private static func buildDisplayMathTextAndMap(
        source: String,
        baseOffset: Int,
        lineRanges: [Range<Int>]
    ) -> (String, MarkdownSpanMap) {
        var text = ""
        var map = MarkdownSpanMap()
        for (k, lr) in lineRanges.enumerated() {
            if k > 0 { text.append("\n") }
            let out0 = text.utf8.count
            let line = utf8Slice(source, range: lr) ?? ""
            text.append(line)
            let out1 = text.utf8.count
            if out0 < out1 {
                map.push(src: (baseOffset + lr.lowerBound)..<(baseOffset + lr.upperBound), out: out0..<out1)
            }
        }
        return (text, map)
    }

    private static func mayHaveInlineMathBytes(_ bytes: [UInt8]) -> Bool {
        var i = 0
        while i < bytes.count {
            let b = bytes[i]
            if b == 0x24 { return true }
            if b == 0x5C && i + 1 < bytes.count && bytes[i + 1] == 0x28 { return true }
            i += 1
        }
        return false
    }

    private static func scanOpaqueInlineRanges(_ bytes: [UInt8]) -> [Range<Int>] {
        guard bytes.contains(60) || bytes.contains(96) else { return [] }
        var out: [Range<Int>] = []
        var i = 0
        let n = bytes.count
        while i < n {
            let b = bytes[i]
            if b == 0x5C && i + 1 < n {
                i += 2
                continue
            }
            if b == 0x60 {
                var ticks = 0
                while i + ticks < n && bytes[i + ticks] == 0x60 { ticks += 1 }
                if let closeStart = findClosingTicks(bytes, from: i + ticks, limit: n, count: ticks) {
                    let end = closeStart + ticks
                    out.append(i..<end)
                    i = end
                    continue
                }
                i += ticks
                continue
            }
            if b == 0x3C {
                let rest = bytes[i..<n]
                if let end = MarkdownHTML.autolinkEnd(rest) {
                    out.append(i..<end)
                    i = end
                    continue
                }
                if let end = MarkdownHTML.inlineEnd(rest) {
                    out.append(i..<end)
                    i = end
                    continue
                }
            }
            i += 1
        }
        return out
    }

    private static func isASCIIWhitespaceByte(_ b: UInt8) -> Bool {
        b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D || b == 0x0C
    }

    private static func parenAt(_ s: [UInt8], at i: Int, end: Int) -> ParenScanResult {
        var j = i + 2
        while j < end {
            switch s[j] {
            case 0x0A:
                return .unclosed(j)
            case 0x5C where j + 1 < end && s[j + 1] == 0x29:
                let hasNonWS = s[(i + 2)..<j].contains { !isASCIIWhitespaceByte($0) }
                return .matched(hasNonWS ? (j + 2) : nil)
            case 0x5C:
                j += 2
            default:
                j += 1
            }
        }
        return .unclosed(j)
    }

    private static func displayAt(_ s: [UInt8], at i: Int, end: Int) -> Int? {
        if i + 2 < end && s[i + 2] == 0x24 { return nil }
        var j = i + 2
        while j + 1 < end {
            switch s[j] {
            case 0x0A:
                return nil
            case 0x5C where s[j + 1] == 0x0A:
                return nil
            case 0x5C:
                j += 2
            case 0x24 where s[j + 1] == 0x24:
                return j > i + 2 ? (j + 2) : nil
            default:
                j += 1
            }
        }
        return nil
    }

    private static func inlineAt(_ s: [UInt8], at i: Int, end: Int, allowSuffix: Bool) -> Int? {
        if i > 0 && isASCIIAlphaNum(s[i - 1]) { return nil }
        guard i + 1 < end else { return nil }
        let first = s[i + 1]
        if isASCIIWhitespaceByte(first) || first == 0x24 { return nil }
        var j = i + 1
        var solid = false
        while j < end {
            switch s[j] {
            case 0x0A:
                return nil
            case 0x5C:
                guard j + 1 < end else { return nil }
                let next = s[j + 1]
                if next == 0x0A { return nil }
                solid = !isASCIIWhitespaceByte(next)
                j += 2
            case 0x24:
                if j + 1 < end {
                    let next = s[j + 1]
                    let blocked = allowSuffix ? (48...57).contains(next) : (isASCIIAlphaNum(next) || next == 0x5F)
                    if blocked { return nil }
                }
                return solid ? j + 1 : nil
            default:
                solid = !isASCIIWhitespaceByte(s[j])
                j += 1
            }
        }
        return nil
    }

    private static func indentWidth(_ s: String, column: Int = 0) -> Int {
        indentCut(s.utf8, count: .max, column: column).columns
    }

    /// Columns are relative to the current container. Tab stops are absolute.
    private static func indentCut<Bytes: Collection>(
        _ bytes: Bytes, count: Int, column: Int
    ) -> (bytes: Int, columns: Int, spaces: Int) where Bytes.Element == UInt8 {
        var width = 0, consumed = 0
        for byte in bytes {
            guard width < count else { break }
            if byte == 32 { width += 1 }
            else if byte == 9 { width += 4 - ((column + width) % 4) }
            else { break }
            consumed += 1
        }
        return (consumed, width, max(0, width - count))
    }

    /// Keep a partially consumed tab in the source slice until the inner
    /// block can decide whether it denotes indentation or literal spacing.
    private static func containerSlice(_ line: LineSlice, raw: String, columns: Int) -> LineSlice {
        let cut = indentCut(raw.utf8, count: columns, column: line.column)
        let start = line.contentRange.lowerBound + cut.bytes - (cut.spaces > 0 ? 1 : 0)
        return LineSlice(contentRange: start..<line.contentRange.upperBound, lineEnd: line.lineEnd,
                         column: line.column + columns)
    }

    private static func endsInEscapedBreak(_ line: String) -> Bool {
        line.utf8.reversed().prefix(while: { $0 == 92 }).count % 2 != 0
    }

    private static func parseTableDelimiterAlignments(_ raw: String) -> [MarkdownTableAlign]? {
        guard let count = MarkdownTableTail.delimiterColumns(raw) else { return nil }
        let cells = splitPipeCellsPlain(raw)
        guard cells.count == count else { return nil }
        var out: [MarkdownTableAlign] = []
        for c in cells {
            let t = c.trimmingCharacters(in: .whitespaces)
            guard !t.isEmpty, t.contains("-"), t.allSatisfy({ $0 == "-" || $0 == ":" }) else { return nil }
            let left = t.hasPrefix(":")
            let right = t.hasSuffix(":") && t.count > 1
            switch (left, right) {
            case (true, true): out.append(.center)
            case (false, true): out.append(.end)
            default: out.append(.start)
            }
        }
        return out
    }

    private static func parsePendingTable(
        _ src: String,
        baseOffset: Int,
        dialect: MarkdownDialect,
        definitions: [KitSourceKey: LinkDefinition]
    ) -> (MarkdownTableAST, MarkdownBlockMap)? {
        let rawLines = src.trimmingTrailingWhitespaceOnly().split(maxSplits: 2, omittingEmptySubsequences: false) {
            $0 == "\n" || $0 == "\r\n"
        }.map(String.init)
        guard !rawLines.isEmpty, rawLines.count <= 2 else { return nil }
        let leadWS = rawLines[0].prefix(while: \.isWhitespace).utf8.count
        let head = rawLines[0].trimmingCharacters(in: .whitespaces)
        guard head.hasPrefix("|") else { return nil }
        let headCells = Array(splitTableRow(head, baseOffset: baseOffset + leadWS, maxColumns: MarkdownParser.maxTableColumns))
        guard headCells.count >= 2 else { return nil }
        var aligns = Array(repeating: MarkdownTableAlign.start, count: headCells.count)
        if rawLines.count == 2 {
            let delim = rawLines[1].trimmingCharacters(in: .whitespaces)
            guard delim.hasPrefix("|"), delim.utf8.allSatisfy({ $0 == 124 || $0 == 58 || $0 == 45 || $0 == 32 }) else {
                return nil
            }
            let specs = splitTableRow(delim, baseOffset: 0, maxColumns: MarkdownParser.maxTableColumns)
            for (i, sp) in specs.enumerated() where i < aligns.count {
                let s = sp.text
                if s.hasPrefix(":") && s.count > 1 && s.hasSuffix(":") { aligns[i] = .center }
                else if s.count > 1 && s.hasSuffix(":") { aligns[i] = .end }
                else { aligns[i] = .start }
            }
        }
        var headInlines: [MarkdownInline] = []
        var headMaps: [MarkdownSpanMap] = []
        for c in headCells {
            let (inl, sm, _) = parseTableCell(c.text, offset: c.offset, dialect: dialect, definitions: definitions)
            headInlines.append(inl)
            headMaps.append(sm)
        }
        return (MarkdownTableAST(align: aligns, head: headInlines, rows: [], open: true), .table(head: headMaps, rows: []))
    }

    private static func splitTableRow(_ line: String, baseOffset: Int, maxColumns: Int? = nil) -> [(offset: Int, text: String)] {
        let bytes = Array(line.utf8)
        var pipeOff = 0
        while pipeOff < bytes.count && (bytes[pipeOff] == 32 || bytes[pipeOff] == 9) { pipeOff += 1 }
        if pipeOff < bytes.count && bytes[pipeOff] == 124 { pipeOff += 1 }
        var cells: [(offset: Int, raw: [UInt8])] = [(baseOffset + pipeOff, [])]
        var i = pipeOff
        while i < bytes.count {
            if bytes[i] == 0x5C && i + 1 < bytes.count && bytes[i + 1] == 0x7C {
                cells[cells.count - 1].raw.append(contentsOf: [0x5C, 0x7C])
                i += 2
                continue
            }
            if bytes[i] == 0x7C {
                if let cap = maxColumns, cells.count > cap {
                    break
                }
                cells.append((baseOffset + i + 1, []))
                i += 1
                continue
            }
            cells[cells.count - 1].raw.append(bytes[i])
            i += 1
        }
        let trimmedEnd = line.trimmingTrailingWhitespaceOnly()
        if let last = cells.last,
           (String(bytes: last.raw, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespaces).isEmpty,
           trimmedEnd.hasSuffix("|") && !trimmedEnd.hasSuffix("\\|") {
            cells.removeLast()
        }
        if let cap = maxColumns, cells.count > cap {
            cells.removeSubrange(cap...)
        }
        return cells.map { cell in
            let str = String(bytes: cell.raw, encoding: .utf8) ?? ""
            let lead = str.prefix(while: \.isWhitespace).utf8.count
            return (cell.offset + lead, str.trimmingCharacters(in: .whitespaces))
        }
    }

    private static func splitPipeCellsPlain(_ line: String) -> [String] {
        var s = line.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("|") { s.removeFirst() }
        if s.hasSuffix("|") && !s.hasSuffix("\\|") { s.removeLast() }
        return s.split(separator: "|", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
    }

    // MARK: Legacy `MarkdownParser.parse` / `inlineTokens` / `inlineSpans` / `highlightCode` (kept compatible + fixed URLs!)

    public static func parse(_ markdown: String) -> [MarkdownBlock] {
        // Parse footnotes if present, plus clean AST conversion so legacy tests pass 100%
        let lines = markdown.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var blocks: [MarkdownBlock] = []
        var i = 0

        while i < lines.count {
            let raw = lines[i]
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { i += 1; continue }

            // Fenced code
            if let fence = parseFenceHeader(raw) {
                var codeLines: [String] = []
                i += 1
                while i < lines.count {
                    if isFenceCloser(lines[i], fenceChar: fence.char, minLen: fence.count) {
                        i += 1
                        break
                    }
                    codeLines.append(lines[i])
                    i += 1
                }
                blocks.append(.codeBlock(language: fence.lang, code: codeLines.joined(separator: "\n")))
                continue
            }

            // Footnote definition `[^id]: ...`
            if trimmed.hasPrefix("[^"),
               let closeBracket = trimmed.dropFirst(2).firstIndex(of: "]") {
                let fnID = String(trimmed[trimmed.index(trimmed.startIndex, offsetBy: 2)..<closeBracket])
                let afterBracket = trimmed[trimmed.index(after: closeBracket)...]
                if afterBracket.hasPrefix(":") && !fnID.isEmpty {
                    var bodyLines = [String(afterBracket.dropFirst()).trimmingCharacters(in: .whitespaces)]
                    i += 1
                    while i < lines.count {
                        let next = lines[i]
                        if next.hasPrefix("  ") || next.hasPrefix("\t") {
                            bodyLines.append(next.trimmingCharacters(in: .whitespaces))
                            i += 1
                        } else {
                            break
                        }
                    }
                    blocks.append(.footnoteDefinition(id: fnID, text: bodyLines.joined(separator: " ")))
                    continue
                }
            }

            // Thematic break
            if isHorizontalRule(trimmed) {
                blocks.append(.thematicBreak)
                i += 1
                continue
            }

            // Heading
            if trimmed.hasPrefix("#") {
                let level = trimmed.prefix(while: { $0 == "#" }).count
                if (1...6).contains(level) && trimmed.dropFirst(level).first?.isWhitespace == true {
                    blocks.append(.heading(level: level, text: trimmed.dropFirst(level).trimmingCharacters(in: .whitespaces)))
                    i += 1
                    continue
                }
            }

            // Blockquote
            if trimmed.hasPrefix(">") {
                var q: [String] = []
                while i < lines.count {
                    let t = lines[i].trimmingCharacters(in: .whitespaces)
                    if t.hasPrefix(">") {
                        var line = String(t.dropFirst())
                        if line.hasPrefix(" ") { line.removeFirst() }
                        q.append(line)
                        i += 1
                    } else if t.isEmpty {
                        break
                    } else {
                        break
                    }
                }
                blocks.append(.blockquote(q.joined(separator: "\n")))
                continue
            }

            // Task list
            if parseLegacyTaskItem(trimmed) != nil {
                var items: [MarkdownTaskItem] = []
                while i < lines.count, let task = parseLegacyTaskItem(lines[i].trimmingCharacters(in: .whitespaces)) {
                    items.append(task)
                    i += 1
                }
                blocks.append(.taskList(items))
                continue
            }

            // GFM Table
            if trimmed.contains("|") && i + 1 < lines.count && parseTableDelimiterAlignments(lines[i + 1]) != nil {
                let headers = splitPipeCellsPlain(trimmed)
                i += 2
                var rows: [[String]] = []
                while i < lines.count {
                    let rt = lines[i].trimmingCharacters(in: .whitespaces)
                    if rt.isEmpty || !rt.contains("|") { break }
                    rows.append(splitPipeCellsPlain(rt))
                    i += 1
                }
                blocks.append(.table(headers: headers, rows: rows))
                continue
            }

            // Unordered list
            if let firstItem = parseUnorderedBullet(trimmed) {
                var items = [firstItem]
                i += 1
                while i < lines.count, let next = parseUnorderedBullet(lines[i].trimmingCharacters(in: .whitespaces)) {
                    items.append(next)
                    i += 1
                }
                blocks.append(.unorderedList(items))
                continue
            }

            // Ordered list
            if let firstOrd = parseOrderedBullet(trimmed) {
                var items = [firstOrd]
                i += 1
                while i < lines.count, let next = parseOrderedBullet(lines[i].trimmingCharacters(in: .whitespaces)) {
                    items.append(next)
                    i += 1
                }
                blocks.append(.orderedList(items))
                continue
            }

            // Paragraph
            var para: [String] = []
            while i < lines.count {
                let t = lines[i].trimmingCharacters(in: .whitespaces)
                if t.isEmpty || t.hasPrefix("#") || isFenceHeaderBool(lines[i]) || t.hasPrefix(">") ||
                    isHorizontalRule(t) || parseLegacyTaskItem(t) != nil || parseUnorderedBullet(t) != nil || parseOrderedBullet(t) != nil || t.hasPrefix("[^") {
                    break
                }
                para.append(t)
                i += 1
            }
            if !para.isEmpty {
                blocks.append(.paragraph(para.joined(separator: " ")))
            }
        }
        return blocks
    }

    /// Parses inline formatting tokens including destination URLs (`[label](url)` and autolinks).
    public static func inlineTokens(_ source: String) -> [InlineToken] {
        let defs = collectLinkDefinitions(in: source)
        let (inl, _, _) = parseInline(source, baseOffset: 0, dialect: .init(), definitions: defs, trimTrailingCodePad: false)
        let cleanText = MarkdownInline.unpadded(inl.text)
        guard !cleanText.isEmpty else { return [] }
        // Build clean byte offsets mapping back to spans/links
        var cuts: Set<Int> = [0, inl.text.utf8.count]
        for s in inl.spans where s.style != .codePad {
            cuts.insert(s.start)
            cuts.insert(s.end)
        }
        for l in inl.links {
            cuts.insert(l.start)
            cuts.insert(l.end)
        }
        let sorted = cuts.sorted()
        var tokens: [InlineToken] = []
        for k in 0..<(sorted.count - 1) {
            let a = sorted[k]
            let b = sorted[k + 1]
            guard a < b, let seg = utf8Slice(inl.text, range: a..<b) else { continue }
            let cleanSeg = MarkdownInline.unpadded(seg)
            guard !cleanSeg.isEmpty else { continue }
            let isCode = inl.spans.contains { $0.style == .code && $0.start <= a && b <= $0.end }
            let isBold = inl.spans.contains { $0.style == .strong && $0.start <= a && b <= $0.end }
            let isItalic = inl.spans.contains { $0.style == .em && $0.start <= a && b <= $0.end }
            let isStrike = inl.spans.contains { $0.style == .strike && $0.start <= a && b <= $0.end }
            let link = inl.links.first { $0.start <= a && b <= $0.end }
            tokens.append(InlineToken(
                text: cleanSeg,
                url: link?.url,
                isCode: isCode,
                isBold: isBold,
                isItalic: isItalic,
                isStrikethrough: isStrike,
                isLink: link != nil
            ))
        }
        return tokens
    }

    public static func inlineSpans(
        _ source: String,
        kit: Kit,
        baseColor: Color? = nil,
        searchQuery: String? = nil,
        activeMatch: Int? = nil
    ) -> [TextSpan] {
        let fg = baseColor ?? kit.c.textBase
        let tokens = inlineTokens(source)
        var spans = tokens.map { tok -> TextSpan in
            TextSpan(
                tok.text,
                color: tok.isLink || tok.isCode ? kit.c.textAccent : (tok.isStrikethrough ? kit.c.textMuted : fg),
                background: tok.isCode && !tok.isLink ? kit.alpha(kit.c.textBase, 0.08) : nil,
                weight: tok.isBold ? 670 : (tok.isLink ? 500 : nil),
                italic: tok.isItalic,
                monospace: tok.isCode,
                underline: tok.isLink,
                strikethrough: tok.isStrikethrough
            )
        }
        if let query = searchQuery, !query.isEmpty {
            spans = applySearchHighlight(
                spans: spans,
                query: query,
                activeMatch: activeMatch,
                highlightColor: kit.alpha(kit.c.warning.icon, 0.24),
                activeColor: kit.alpha(kit.c.warning.icon, 0.45)
            )
        }
        return spans
    }

    public static func highlightCode(_ code: String, language: String?, kit: Kit) -> [TextSpan] {
        let highlights = SyntaxHighlighter.builtin.highlight(language: language, code: code)
        return SyntaxTheme.fromKit(kit).spans(for: code, highlights: highlights, defaultColor: kit.c.textBase)
    }

    public static func findMatches(in source: String, query: String) -> [Range<String.Index>] {
        guard !query.isEmpty else { return [] }
        let doc = MarkdownParser.parseDocument(source)
        let matches = MarkdownFind.findBounds(in: source, doc: doc, query: query, caseSensitivity: .insensitive)
        return matches.compactMap { m -> Range<String.Index>? in
            let utf8 = source.utf8
            guard let lo = utf8.index(utf8.startIndex, offsetBy: m.lowerBound, limitedBy: utf8.endIndex),
                  let hi = utf8.index(utf8.startIndex, offsetBy: m.upperBound, limitedBy: utf8.endIndex),
                  let s = String.Index(lo, within: source),
                  let e = String.Index(hi, within: source) else {
                return nil
            }
            return s..<e
        }
    }

    private static func parseLegacyTaskItem(_ trimmed: String) -> MarkdownTaskItem? {
        guard trimmed.hasPrefix("- [") || trimmed.hasPrefix("* [") || trimmed.hasPrefix("+ [") else { return nil }
        let rest = String(trimmed.dropFirst(2))
        if rest.hasPrefix("[ ] ") { return MarkdownTaskItem(checked: false, text: String(rest.dropFirst(4))) }
        if rest.hasPrefix("[x] ") || rest.hasPrefix("[X] ") { return MarkdownTaskItem(checked: true, text: String(rest.dropFirst(4))) }
        return nil
    }

    private static func parseUnorderedBullet(_ trimmed: String) -> String? {
        if (trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("+ ")) && parseLegacyTaskItem(trimmed) == nil {
            return String(trimmed.dropFirst(2))
        }
        return nil
    }

    private static func parseOrderedBullet(_ trimmed: String) -> String? {
        let digits = trimmed.prefix(while: { $0.isASCII && $0.isNumber })
        guard !digits.isEmpty else { return nil }
        let after = trimmed.dropFirst(digits.count)
        if after.hasPrefix(". ") { return String(after.dropFirst(2)) }
        if after.hasPrefix(") ") { return String(after.dropFirst(2)) }
        return nil
    }
}

// MARK: - Search Highlight Splitting Helper

private func applySearchHighlight(
    spans: [TextSpan],
    query: String,
    activeMatch: Int?,
    highlightColor: Color,
    activeColor: Color
) -> [TextSpan] {
    guard !query.isEmpty else { return spans }
    let fullText = spans.map(\.text).joined()
    let lowerFull = fullText.lowercased()
    let lowerQuery = query.lowercased()
    var matchRanges: [Range<Int>] = []
    var searchStart = lowerFull.startIndex
    while let range = lowerFull.range(of: lowerQuery, range: searchStart..<lowerFull.endIndex) {
        let startByte = fullText.utf8.distance(from: fullText.startIndex, to: range.lowerBound)
        let endByte = fullText.utf8.distance(from: fullText.startIndex, to: range.upperBound)
        matchRanges.append(startByte..<endByte)
        searchStart = range.upperBound
    }
    guard !matchRanges.isEmpty else { return spans }
    return applyUTF8Highlights(spans: spans, ranges: matchRanges.map { ($0, false) }, activeIndex: activeMatch, bg: highlightColor, activeBg: activeColor, fg: nil, activeFg: nil)
}

private func applyUTF8Highlights(
    spans: [TextSpan],
    ranges: [(range: Range<Int>, isCurrent: Bool)],
    activeIndex: Int?,
    bg: Color,
    activeBg: Color,
    fg: Color?,
    activeFg: Color?
) -> [TextSpan] {
    guard !ranges.isEmpty else { return spans }
    let indexed = ranges.enumerated()
        .map { (offset: $0.offset, range: $0.element.range, isCurrent: $0.element.isCurrent) }
        .sorted { ($0.range.lowerBound, $0.range.upperBound) < ($1.range.lowerBound, $1.range.upperBound) }

    var out: [TextSpan] = []
    out.reserveCapacity(spans.count)
    var cursor = 0
    var rCursor = 0
    for span in spans {
        let len = span.text.utf8.count
        let sStart = cursor
        let sEnd = cursor + len
        cursor = sEnd
        guard len > 0 else { continue }

        while rCursor < indexed.count && indexed[rCursor].range.upperBound <= sStart {
            rCursor += 1
        }
        if rCursor >= indexed.count || indexed[rCursor].range.lowerBound >= sEnd {
            out.append(span)
            continue
        }

        var localCuts: [Int] = [0, len]
        var overlappingEnd = rCursor
        while overlappingEnd < indexed.count && indexed[overlappingEnd].range.lowerBound < sEnd {
            let r = indexed[overlappingEnd].range
            if r.upperBound > sStart {
                localCuts.append(max(0, min(len, r.lowerBound - sStart)))
                localCuts.append(max(0, min(len, r.upperBound - sStart)))
            }
            overlappingEnd += 1
        }
        localCuts.sort()

        let spanBytes = Array(span.text.utf8)
        var hitPos = rCursor
        var prevCut = -1
        for idx in 0..<(localCuts.count - 1) {
            let a = localCuts[idx]
            let b = localCuts[idx + 1]
            if a == b || a == prevCut { continue }
            prevCut = a
            let absStart = sStart + a
            let absEnd = sStart + b
            var piece = span
            piece.text = String(decoding: spanBytes[a..<b], as: UTF8.self)
            while hitPos < overlappingEnd && indexed[hitPos].range.upperBound <= absStart {
                hitPos += 1
            }
            var scan = hitPos
            while scan < overlappingEnd && indexed[scan].range.lowerBound <= absStart {
                if indexed[scan].range.upperBound >= absEnd {
                    let hit = indexed[scan]
                    let isCur = hit.isCurrent || (activeIndex == hit.offset)
                    piece.background = isCur ? activeBg : bg
                    if let c = isCur ? activeFg : fg { piece.color = c }
                    break
                }
                scan += 1
            }
            out.append(piece)
        }
    }
    return out
}

// MARK: - MarkdownStyle & Sub-Styles (`rune_kit::markdown::style`)

public struct MarkdownTaskActive: Sendable, Equatable, Hashable {
    public var mark: TaskActiveMark
    public var ink: Color
    public var fill: Color
    public var border: Color

    public init(mark: TaskActiveMark = .dot, ink: Color, fill: Color, border: Color) {
        self.mark = mark
        self.ink = ink
        self.fill = fill
        self.border = border
    }
}

public struct MarkdownTaskPaint: Sendable, Equatable, Hashable {
    public var fillOn: Color
    public var borderOn: Color
    public var borderOff: Color
    public var fillOff: Color
    public var hover: Color
    public var focusRing: Color
    public var mark: Color
    public var check: SVGIcon
    public var radius: Float
    public var motion: Spring
    public var hoverMotion: (enter: Anim<Float>, exit: Anim<Float>)?
    public var size: Float
    public var left: Float?
    public var top: Float?
    public var active: MarkdownTaskActive?

    public static func == (lhs: MarkdownTaskPaint, rhs: MarkdownTaskPaint) -> Bool {
        lhs.fillOn == rhs.fillOn && lhs.borderOn == rhs.borderOn && lhs.borderOff == rhs.borderOff &&
        lhs.fillOff == rhs.fillOff && lhs.hover == rhs.hover && lhs.focusRing == rhs.focusRing &&
        lhs.mark == rhs.mark && lhs.check == rhs.check && lhs.radius == rhs.radius &&
        lhs.motion == rhs.motion && lhs.hoverMotion?.enter == rhs.hoverMotion?.enter &&
        lhs.hoverMotion?.exit == rhs.hoverMotion?.exit && lhs.size == rhs.size &&
        lhs.left == rhs.left && lhs.top == rhs.top && lhs.active == rhs.active
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(fillOn)
        hasher.combine(borderOn)
        hasher.combine(borderOff)
        hasher.combine(fillOff)
        hasher.combine(hover)
        hasher.combine(focusRing)
        hasher.combine(mark)
        hasher.combine(check)
        hasher.combine(radius)
        hasher.combine(motion)
        if let hm = hoverMotion {
            hasher.combine(UInt8(1))
            hasher.combine(hm.enter)
            hasher.combine(hm.exit)
        } else {
            hasher.combine(UInt8(0))
        }
        hasher.combine(size)
        hasher.combine(left)
        hasher.combine(top)
        hasher.combine(active)
    }
}

public struct MarkdownQuoteLook: Sendable, Equatable, Hashable {
    public var width: Float
    public var pad: Float
    public var text: Color?

    public init(width: Float = 2.0, pad: Float = 12.0, text: Color? = nil) {
        self.width = width
        self.pad = pad
        self.text = text
    }
}

public struct MarkdownShellLook: Sendable, Equatable, Hashable {
    public var fill: Color
    public var border: Color
    public var text: Color

    public init(fill: Color, border: Color, text: Color) {
        self.fill = fill
        self.border = border
        self.text = text
    }
}

public struct MarkdownTableFrame: Sendable, Equatable, Hashable {
    public var fill: Color
    public var ring: Color
    public var pad: Float

    public init(fill: Color, ring: Color, pad: Float) {
        self.fill = fill
        self.ring = ring
        self.pad = pad
    }
}

public struct MarkdownTableBody: Sendable, Equatable, Hashable {
    public var fill: Color
    public var radius: Float
    public var shadows: [Shadow]

    public init(fill: Color, radius: Float, shadows: [Shadow]) {
        self.fill = fill
        self.radius = radius
        self.shadows = shadows
    }
}

public struct MarkdownDiagramPaint: Sendable, Equatable, Hashable {
    public static let defaultMaxItems: Int = 400
    public static let maxItemsCeiling: Int = 1_500

    public var text: Color
    public var muted: Color
    public var surface: Color
    public var surfaceBorder: Color
    public var nodeFill: Color
    public var nodeBorder: Color
    public var line: Color
    public var clusterFill: Color
    public var noteFill: Color
    public var noteBorder: Color
    public var font: TextStyle
    public var maxWidth: Float
    public var minScale: Float
    public var maxItems: Int
    public var hover: Color
    public var hoverNeighbours: Bool
}

public enum MarkdownLinkIconPosition: Sendable, Equatable, Hashable {
    case leading(gap: Float, size: Float)
    case trailing(gap: Float, size: Float)
}

/// Visual tokens for a rendered Markdown document (`rune_kit::markdown::MarkdownStyle`).
public struct MarkdownStyle: Sendable, Equatable, Hashable {
    private static let defaultTaskGap: Float = 8.0

    private final class Storage: @unchecked Sendable {
        var text: Color
        var muted: Color
        var accent: Color
        var linkUnderline: Color
        var codeBg: Color
        var inlineCodeText: Color?
        var shortcutKeycaps: Bool
        var shortcutBorder: Color?
        var codeBlockFill: Color
        var codeBlockBorder: Color
        var quoteRule: Color
        var quote: MarkdownQuoteLook
        var rule: Color
        var body: TextStyle
        var headings: [TextStyle]
        var headingColor: Color?
        var codeBlock: TextStyle
        var codeText: Color?
        var plainCodeText: Color?
        var shell: MarkdownShellLook?
        var linkHover: Color?
        var listOutside: Bool
        var listNested: [Float]?
        var tableAlign: Bool
        var inlineCodeScale: Float
        var inlineCodeWeight: Float
        var inlineCodePad: Float
        var codeBlockPad: [Float]
        var codeBlockRadius: Float
        var listIndent: Float
        var listGap: Float
        var strongWeight: Float
        var strongColor: Color?
        var tableOutline: Color?
        var tableRule: Color
        var tableColRule: Color?
        var tableRowHover: Color?
        var hoverMotion: (enter: Anim<Float>, exit: Anim<Float>)?
        var tableShrink: TableShrink
        var tableHeadFill: Color
        var tableHeadText: Color
        var tableHeadRule: Color?
        var tableHeadWeight: Float?
        var tableMinColumn: Float
        var tableTabular: Bool
        var tableFont: TextStyle?
        var tablePad: [Float]
        var tableFlushLeft: Bool
        var tableFrame: MarkdownTableFrame?
        var tableBody: MarkdownTableBody?
        var tableHeadPad: [Float]?
        var tableFullWidth: Bool
        var paragraphMargin: [Float]
        var headingMargin: [[Float]]
        var imageMargin: [Float]
        var tableMargin: [Float]
        var codeMargin: [Float]
        var blockMargin: [[Float]]
        var tableBar: [Color]?
        var textWidth: Float?
        var proseWidth: Float?
        var proseCenter: Bool
        var wideFade: Float
        var tableFade: Float
        var mathScale: Float
        var linkIcon: MarkdownLinkIconPosition?
        var diffAdd: Color
        var diffRemove: Color
        var diffAddText: Color
        var diffRemoveText: Color
        var diffHues: [Color]
        var diffHunk: Color
        var textFloor: Float
        var syntax: SyntaxTheme
        var highlight: Bool
        var selection: Color
        var highlightBg: Color
        var highlightFg: Color?
        var highlightRing: (Color, Float)?
        var highlightCurrentBg: Color
        var highlightCurrentFg: Color?
        var highlightCurrentRing: (Color, Float)?
        var task: MarkdownTaskPaint
        var diagram: MarkdownDiagramPaint
        var diagramFlowchart: FlowchartGeometry

        init(
            text: Color,
            muted: Color,
            accent: Color,
            linkUnderline: Color,
            codeBg: Color,
            inlineCodeText: Color?,
            shortcutKeycaps: Bool = true,
            shortcutBorder: Color? = nil,
            codeBlockFill: Color,
            codeBlockBorder: Color,
            quoteRule: Color,
            quote: MarkdownQuoteLook,
            rule: Color,
            body: TextStyle,
            headings: [TextStyle],
            headingColor: Color?,
            codeBlock: TextStyle,
            codeText: Color?,
            plainCodeText: Color?,
            shell: MarkdownShellLook?,
            linkHover: Color?,
            listOutside: Bool,
            listNested: [Float]?,
            tableAlign: Bool,
            inlineCodeScale: Float,
            inlineCodeWeight: Float,
            inlineCodePad: Float,
            codeBlockPad: [Float],
            codeBlockRadius: Float,
            listIndent: Float,
            listGap: Float,
            strongWeight: Float,
            strongColor: Color?,
            tableOutline: Color?,
            tableRule: Color,
            tableColRule: Color?,
            tableRowHover: Color?,
            hoverMotion: (enter: Anim<Float>, exit: Anim<Float>)?,
            tableShrink: TableShrink,
            tableHeadFill: Color,
            tableHeadText: Color,
            tableHeadRule: Color?,
            tableHeadWeight: Float?,
            tableMinColumn: Float,
            tableTabular: Bool,
            tableFont: TextStyle?,
            tablePad: [Float],
            tableFlushLeft: Bool,
            tableFrame: MarkdownTableFrame?,
            tableBody: MarkdownTableBody?,
            tableHeadPad: [Float]?,
            tableFullWidth: Bool,
            paragraphMargin: [Float],
            headingMargin: [[Float]],
            imageMargin: [Float],
            tableMargin: [Float],
            codeMargin: [Float],
            blockMargin: [[Float]],
            tableBar: [Color]?,
            textWidth: Float?,
            proseWidth: Float?,
            proseCenter: Bool,
            wideFade: Float,
            tableFade: Float,
            mathScale: Float,
            linkIcon: MarkdownLinkIconPosition?,
            diffAdd: Color,
            diffRemove: Color,
            diffAddText: Color,
            diffRemoveText: Color,
            diffHues: [Color],
            diffHunk: Color,
            textFloor: Float,
            syntax: SyntaxTheme,
            highlight: Bool,
            selection: Color,
            highlightBg: Color,
            highlightFg: Color?,
            highlightRing: (Color, Float)?,
            highlightCurrentBg: Color,
            highlightCurrentFg: Color?,
            highlightCurrentRing: (Color, Float)?,
            task: MarkdownTaskPaint,
            diagram: MarkdownDiagramPaint,
            diagramFlowchart: FlowchartGeometry = .default
        ) {
            self.text = text
            self.muted = muted
            self.accent = accent
            self.linkUnderline = linkUnderline
            self.codeBg = codeBg
            self.inlineCodeText = inlineCodeText
            self.shortcutKeycaps = shortcutKeycaps
            self.shortcutBorder = shortcutBorder
            self.codeBlockFill = codeBlockFill
            self.codeBlockBorder = codeBlockBorder
            self.quoteRule = quoteRule
            self.quote = quote
            self.rule = rule
            self.body = body
            self.headings = headings
            self.headingColor = headingColor
            self.codeBlock = codeBlock
            self.codeText = codeText
            self.plainCodeText = plainCodeText
            self.shell = shell
            self.linkHover = linkHover
            self.listOutside = listOutside
            self.listNested = listNested
            self.tableAlign = tableAlign
            self.inlineCodeScale = inlineCodeScale
            self.inlineCodeWeight = inlineCodeWeight
            self.inlineCodePad = inlineCodePad
            self.codeBlockPad = codeBlockPad
            self.codeBlockRadius = codeBlockRadius
            self.listIndent = listIndent
            self.listGap = listGap
            self.strongWeight = strongWeight
            self.strongColor = strongColor
            self.tableOutline = tableOutline
            self.tableRule = tableRule
            self.tableColRule = tableColRule
            self.tableRowHover = tableRowHover
            self.hoverMotion = hoverMotion
            self.tableShrink = tableShrink
            self.tableHeadFill = tableHeadFill
            self.tableHeadText = tableHeadText
            self.tableHeadRule = tableHeadRule
            self.tableHeadWeight = tableHeadWeight
            self.tableMinColumn = tableMinColumn
            self.tableTabular = tableTabular
            self.tableFont = tableFont
            self.tablePad = tablePad
            self.tableFlushLeft = tableFlushLeft
            self.tableFrame = tableFrame
            self.tableBody = tableBody
            self.tableHeadPad = tableHeadPad
            self.tableFullWidth = tableFullWidth
            self.paragraphMargin = paragraphMargin
            self.headingMargin = headingMargin
            self.imageMargin = imageMargin
            self.tableMargin = tableMargin
            self.codeMargin = codeMargin
            self.blockMargin = blockMargin
            self.tableBar = tableBar
            self.textWidth = textWidth
            self.proseWidth = proseWidth
            self.proseCenter = proseCenter
            self.wideFade = wideFade
            self.tableFade = tableFade
            self.mathScale = mathScale
            self.linkIcon = linkIcon
            self.diffAdd = diffAdd
            self.diffRemove = diffRemove
            self.diffAddText = diffAddText
            self.diffRemoveText = diffRemoveText
            self.diffHues = diffHues
            self.diffHunk = diffHunk
            self.textFloor = textFloor
            self.syntax = syntax
            self.highlight = highlight
            self.selection = selection
            self.highlightBg = highlightBg
            self.highlightFg = highlightFg
            self.highlightRing = highlightRing
            self.highlightCurrentBg = highlightCurrentBg
            self.highlightCurrentFg = highlightCurrentFg
            self.highlightCurrentRing = highlightCurrentRing
            self.task = task
            self.diagram = diagram
            self.diagramFlowchart = diagramFlowchart
        }

        func copy() -> Storage {
            Storage(
                text: text, muted: muted, accent: accent, linkUnderline: linkUnderline,
                codeBg: codeBg, inlineCodeText: inlineCodeText,
                shortcutKeycaps: shortcutKeycaps, shortcutBorder: shortcutBorder,
                codeBlockFill: codeBlockFill,
                codeBlockBorder: codeBlockBorder, quoteRule: quoteRule, quote: quote, rule: rule,
                body: body, headings: headings, headingColor: headingColor, codeBlock: codeBlock,
                codeText: codeText, plainCodeText: plainCodeText, shell: shell, linkHover: linkHover,
                listOutside: listOutside, listNested: listNested, tableAlign: tableAlign,
                inlineCodeScale: inlineCodeScale, inlineCodeWeight: inlineCodeWeight,
                inlineCodePad: inlineCodePad, codeBlockPad: codeBlockPad, codeBlockRadius: codeBlockRadius,
                listIndent: listIndent, listGap: listGap, strongWeight: strongWeight,
                strongColor: strongColor, tableOutline: tableOutline, tableRule: tableRule,
                tableColRule: tableColRule, tableRowHover: tableRowHover, hoverMotion: hoverMotion,
                tableShrink: tableShrink, tableHeadFill: tableHeadFill, tableHeadText: tableHeadText,
                tableHeadRule: tableHeadRule, tableHeadWeight: tableHeadWeight,
                tableMinColumn: tableMinColumn, tableTabular: tableTabular, tableFont: tableFont,
                tablePad: tablePad, tableFlushLeft: tableFlushLeft, tableFrame: tableFrame,
                tableBody: tableBody, tableHeadPad: tableHeadPad, tableFullWidth: tableFullWidth,
                paragraphMargin: paragraphMargin, headingMargin: headingMargin, imageMargin: imageMargin,
                tableMargin: tableMargin, codeMargin: codeMargin, blockMargin: blockMargin,
                tableBar: tableBar, textWidth: textWidth, proseWidth: proseWidth,
                proseCenter: proseCenter, wideFade: wideFade, tableFade: tableFade,
                mathScale: mathScale, linkIcon: linkIcon, diffAdd: diffAdd, diffRemove: diffRemove,
                diffAddText: diffAddText, diffRemoveText: diffRemoveText, diffHues: diffHues,
                diffHunk: diffHunk, textFloor: textFloor, syntax: syntax, highlight: highlight, selection: selection,
                highlightBg: highlightBg, highlightFg: highlightFg, highlightRing: highlightRing,
                highlightCurrentBg: highlightCurrentBg, highlightCurrentFg: highlightCurrentFg,
                highlightCurrentRing: highlightCurrentRing, task: task, diagram: diagram,
                diagramFlowchart: diagramFlowchart
            )
        }
    }

    private var _s: Storage

    private mutating func ensureUnique() {
        if !isKnownUniquelyReferenced(&_s) {
            _s = _s.copy()
        }
    }

    private init(_storage: Storage) {
        self._s = _storage
    }

    public var text: Color { get { _s.text } set { ensureUnique(); _s.text = newValue } }
    public var muted: Color { get { _s.muted } set { ensureUnique(); _s.muted = newValue } }
    public var accent: Color { get { _s.accent } set { ensureUnique(); _s.accent = newValue } }
    public var linkUnderline: Color { get { _s.linkUnderline } set { ensureUnique(); _s.linkUnderline = newValue } }
    public var codeBg: Color { get { _s.codeBg } set { ensureUnique(); _s.codeBg = newValue } }
    public var shortcutKeycaps: Bool { get { _s.shortcutKeycaps } set { ensureUnique(); _s.shortcutKeycaps = newValue } }
    public var shortcutBorder: Color? { get { _s.shortcutBorder } set { ensureUnique(); _s.shortcutBorder = newValue } }
    public var inlineCodeText: Color? { get { _s.inlineCodeText } set { ensureUnique(); _s.inlineCodeText = newValue } }
    public var codeBlockFill: Color { get { _s.codeBlockFill } set { ensureUnique(); _s.codeBlockFill = newValue } }
    public var codeBlockBorder: Color { get { _s.codeBlockBorder } set { ensureUnique(); _s.codeBlockBorder = newValue } }
    public var quoteRule: Color { get { _s.quoteRule } set { ensureUnique(); _s.quoteRule = newValue } }
    public var quote: MarkdownQuoteLook { get { _s.quote } set { ensureUnique(); _s.quote = newValue } }
    public var rule: Color { get { _s.rule } set { ensureUnique(); _s.rule = newValue } }
    public var body: TextStyle { get { _s.body } set { ensureUnique(); _s.body = newValue } }
    public var headings: [TextStyle] { get { _s.headings } set { ensureUnique(); _s.headings = newValue } }
    public var headingColor: Color? { get { _s.headingColor } set { ensureUnique(); _s.headingColor = newValue } }
    public var codeBlock: TextStyle { get { _s.codeBlock } set { ensureUnique(); _s.codeBlock = newValue } }
    public var codeText: Color? { get { _s.codeText } set { ensureUnique(); _s.codeText = newValue } }
    public var plainCodeText: Color? { get { _s.plainCodeText } set { ensureUnique(); _s.plainCodeText = newValue } }
    public var shell: MarkdownShellLook? { get { _s.shell } set { ensureUnique(); _s.shell = newValue } }
    public var linkHover: Color? { get { _s.linkHover } set { ensureUnique(); _s.linkHover = newValue } }
    public var listOutside: Bool { get { _s.listOutside } set { ensureUnique(); _s.listOutside = newValue } }
    public var listNested: [Float]? { get { _s.listNested } set { ensureUnique(); _s.listNested = newValue } }
    public var tableAlign: Bool { get { _s.tableAlign } set { ensureUnique(); _s.tableAlign = newValue } }
    public var inlineCodeScale: Float { get { _s.inlineCodeScale } set { ensureUnique(); _s.inlineCodeScale = newValue } }
    public var inlineCodeWeight: Float { get { _s.inlineCodeWeight } set { ensureUnique(); _s.inlineCodeWeight = newValue } }
    public var inlineCodePad: Float { get { _s.inlineCodePad } set { ensureUnique(); _s.inlineCodePad = newValue } }
    public var codeBlockPad: [Float] { get { _s.codeBlockPad } set { ensureUnique(); _s.codeBlockPad = newValue } }
    public var codeBlockRadius: Float { get { _s.codeBlockRadius } set { ensureUnique(); _s.codeBlockRadius = newValue } }
    public var listIndent: Float { get { _s.listIndent } set { ensureUnique(); _s.listIndent = newValue } }
    public var listGap: Float { get { _s.listGap } set { ensureUnique(); _s.listGap = newValue } }
    public var strongWeight: Float { get { _s.strongWeight } set { ensureUnique(); _s.strongWeight = newValue } }
    public var strongColor: Color? { get { _s.strongColor } set { ensureUnique(); _s.strongColor = newValue } }
    public var tableOutline: Color? { get { _s.tableOutline } set { ensureUnique(); _s.tableOutline = newValue } }
    public var tableRule: Color { get { _s.tableRule } set { ensureUnique(); _s.tableRule = newValue } }
    public var tableColRule: Color? { get { _s.tableColRule } set { ensureUnique(); _s.tableColRule = newValue } }
    public var tableRowHover: Color? { get { _s.tableRowHover } set { ensureUnique(); _s.tableRowHover = newValue } }
    public var hoverMotion: (enter: Anim<Float>, exit: Anim<Float>)? { get { _s.hoverMotion } set { ensureUnique(); _s.hoverMotion = newValue } }
    public var tableShrink: TableShrink { get { _s.tableShrink } set { ensureUnique(); _s.tableShrink = newValue } }
    public var tableHeadFill: Color { get { _s.tableHeadFill } set { ensureUnique(); _s.tableHeadFill = newValue } }
    public var tableHeadText: Color { get { _s.tableHeadText } set { ensureUnique(); _s.tableHeadText = newValue } }
    public var tableHeadRule: Color? { get { _s.tableHeadRule } set { ensureUnique(); _s.tableHeadRule = newValue } }
    public var tableHeadWeight: Float? { get { _s.tableHeadWeight } set { ensureUnique(); _s.tableHeadWeight = newValue } }
    public var tableMinColumn: Float { get { _s.tableMinColumn } set { ensureUnique(); _s.tableMinColumn = newValue } }
    public var tableTabular: Bool { get { _s.tableTabular } set { ensureUnique(); _s.tableTabular = newValue } }
    public var tableFont: TextStyle? { get { _s.tableFont } set { ensureUnique(); _s.tableFont = newValue } }
    public var tablePad: [Float] { get { _s.tablePad } set { ensureUnique(); _s.tablePad = newValue } }
    public var tableFlushLeft: Bool { get { _s.tableFlushLeft } set { ensureUnique(); _s.tableFlushLeft = newValue } }
    public var tableFrame: MarkdownTableFrame? { get { _s.tableFrame } set { ensureUnique(); _s.tableFrame = newValue } }
    public var tableBody: MarkdownTableBody? { get { _s.tableBody } set { ensureUnique(); _s.tableBody = newValue } }
    public var tableHeadPad: [Float]? { get { _s.tableHeadPad } set { ensureUnique(); _s.tableHeadPad = newValue } }
    public var tableFullWidth: Bool { get { _s.tableFullWidth } set { ensureUnique(); _s.tableFullWidth = newValue } }
    public var paragraphMargin: [Float] { get { _s.paragraphMargin } set { ensureUnique(); _s.paragraphMargin = newValue } }
    public var headingMargin: [[Float]] { get { _s.headingMargin } set { ensureUnique(); _s.headingMargin = newValue } }
    public var imageMargin: [Float] { get { _s.imageMargin } set { ensureUnique(); _s.imageMargin = newValue } }
    public var tableMargin: [Float] { get { _s.tableMargin } set { ensureUnique(); _s.tableMargin = newValue } }
    public var codeMargin: [Float] { get { _s.codeMargin } set { ensureUnique(); _s.codeMargin = newValue } }
    /// Margins `[top, bottom]` for `[list, quote, rule]` (`markdown/margin.rs`).
    public var blockMargin: [[Float]] { get { _s.blockMargin } set { ensureUnique(); _s.blockMargin = newValue } }
    public var tableBar: [Color]? { get { _s.tableBar } set { ensureUnique(); _s.tableBar = newValue } }
    public var textWidth: Float? { get { _s.textWidth } set { ensureUnique(); _s.textWidth = newValue } }
    public var proseWidth: Float? { get { _s.proseWidth } set { ensureUnique(); _s.proseWidth = newValue } }
    public var proseCenter: Bool { get { _s.proseCenter } set { ensureUnique(); _s.proseCenter = newValue } }
    public var wideFade: Float { get { _s.wideFade } set { ensureUnique(); _s.wideFade = newValue } }
    public var tableFade: Float { get { _s.tableFade } set { ensureUnique(); _s.tableFade = newValue } }
    public var mathScale: Float { get { _s.mathScale } set { ensureUnique(); _s.mathScale = newValue } }
    public var linkIcon: MarkdownLinkIconPosition? { get { _s.linkIcon } set { ensureUnique(); _s.linkIcon = newValue } }
    public var diffAdd: Color { get { _s.diffAdd } set { ensureUnique(); _s.diffAdd = newValue } }
    public var diffRemove: Color { get { _s.diffRemove } set { ensureUnique(); _s.diffRemove = newValue } }
    public var diffAddText: Color { get { _s.diffAddText } set { ensureUnique(); _s.diffAddText = newValue } }
    public var diffRemoveText: Color { get { _s.diffRemoveText } set { ensureUnique(); _s.diffRemoveText = newValue } }
    public var diffHues: [Color] { get { _s.diffHues } set { ensureUnique(); _s.diffHues = newValue } }
    var textFloor: Float { _s.textFloor }
    public var diffHunk: Color { get { _s.diffHunk } set { ensureUnique(); _s.diffHunk = newValue } }
    public var syntax: SyntaxTheme { get { _s.syntax } set { ensureUnique(); _s.syntax = newValue } }
    public var highlight: Bool { get { _s.highlight } set { ensureUnique(); _s.highlight = newValue } }
    public var selection: Color { get { _s.selection } set { ensureUnique(); _s.selection = newValue } }
    public var highlightBg: Color { get { _s.highlightBg } set { ensureUnique(); _s.highlightBg = newValue } }
    public var highlightFg: Color? { get { _s.highlightFg } set { ensureUnique(); _s.highlightFg = newValue } }
    public var highlightRing: (Color, Float)? { get { _s.highlightRing } set { ensureUnique(); _s.highlightRing = newValue } }
    public var highlightCurrentBg: Color { get { _s.highlightCurrentBg } set { ensureUnique(); _s.highlightCurrentBg = newValue } }
    public var highlightCurrentFg: Color? { get { _s.highlightCurrentFg } set { ensureUnique(); _s.highlightCurrentFg = newValue } }
    public var highlightCurrentRing: (Color, Float)? { get { _s.highlightCurrentRing } set { ensureUnique(); _s.highlightCurrentRing = newValue } }
    public var task: MarkdownTaskPaint { get { _s.task } set { ensureUnique(); _s.task = newValue } }
    /// Geometry used for plain rectangles in Mermaid flowcharts.
    public var diagramFlowchart: FlowchartGeometry { _s.diagramFlowchart }

    public func diagramFlowchartGeometry(_ geometry: FlowchartGeometry) -> Self {
        var copy = self
        copy.ensureUnique()
        copy._s.diagramFlowchart = geometry
        return copy
    }

    public var diagram: MarkdownDiagramPaint { get { _s.diagram } set { ensureUnique(); _s.diagram = newValue } }

    public static func == (lhs: MarkdownStyle, rhs: MarkdownStyle) -> Bool {
        if lhs._s === rhs._s { return true }
        let a = lhs._s
        let b = rhs._s
        return a.text == b.text && a.muted == b.muted && a.accent == b.accent &&
        a.linkUnderline == b.linkUnderline && a.codeBg == b.codeBg &&
        a.inlineCodeText == b.inlineCodeText && a.shortcutKeycaps == b.shortcutKeycaps && a.shortcutBorder == b.shortcutBorder &&
        a.codeBlockFill == b.codeBlockFill && a.codeBlockBorder == b.codeBlockBorder &&
        a.quoteRule == b.quoteRule && a.quote == b.quote && a.rule == b.rule &&
        a.body == b.body && a.headings == b.headings && a.headingColor == b.headingColor &&
        a.codeBlock == b.codeBlock &&
        a.codeText == b.codeText && a.plainCodeText == b.plainCodeText &&
        a.shell == b.shell && a.linkHover == b.linkHover &&
        a.listOutside == b.listOutside && a.listNested == b.listNested &&
        a.tableAlign == b.tableAlign && a.inlineCodeScale == b.inlineCodeScale &&
        a.inlineCodeWeight == b.inlineCodeWeight && a.inlineCodePad == b.inlineCodePad &&
        a.codeBlockPad == b.codeBlockPad && a.codeBlockRadius == b.codeBlockRadius &&
        a.listIndent == b.listIndent &&
        a.listGap == b.listGap && a.strongWeight == b.strongWeight &&
        a.strongColor == b.strongColor &&
        a.tableOutline == b.tableOutline && a.tableRule == b.tableRule &&
        a.tableColRule == b.tableColRule && a.tableRowHover == b.tableRowHover &&
        a.hoverMotion?.enter == b.hoverMotion?.enter && a.hoverMotion?.exit == b.hoverMotion?.exit &&
        a.tableShrink == b.tableShrink &&
        a.tableHeadFill == b.tableHeadFill && a.tableHeadText == b.tableHeadText &&
        a.tableHeadRule == b.tableHeadRule && a.tableHeadWeight == b.tableHeadWeight &&
        a.tableMinColumn == b.tableMinColumn && a.tableTabular == b.tableTabular &&
        a.tableFont == b.tableFont && a.tablePad == b.tablePad &&
        a.tableFlushLeft == b.tableFlushLeft && a.tableFrame == b.tableFrame &&
        a.tableBody == b.tableBody && a.tableHeadPad == b.tableHeadPad &&
        a.tableFullWidth == b.tableFullWidth &&
        a.paragraphMargin == b.paragraphMargin && a.headingMargin == b.headingMargin &&
        a.imageMargin == b.imageMargin && a.tableMargin == b.tableMargin &&
        a.codeMargin == b.codeMargin && a.blockMargin == b.blockMargin &&
        a.tableBar == b.tableBar &&
        a.textWidth == b.textWidth && a.proseWidth == b.proseWidth &&
        a.proseCenter == b.proseCenter && a.wideFade == b.wideFade &&
        a.tableFade == b.tableFade && a.mathScale == b.mathScale &&
        a.linkIcon == b.linkIcon && a.diffAdd == b.diffAdd &&
        a.diffRemove == b.diffRemove && a.diffAddText == b.diffAddText &&
        a.diffRemoveText == b.diffRemoveText && a.diffHues == b.diffHues &&
        a.diffHunk == b.diffHunk && a.textFloor == b.textFloor && a.syntax == b.syntax &&
        a.highlight == b.highlight && a.selection == b.selection &&
        a.highlightBg == b.highlightBg && a.highlightFg == b.highlightFg &&
        a.highlightRing?.0 == b.highlightRing?.0 && a.highlightRing?.1 == b.highlightRing?.1 &&
        a.highlightCurrentBg == b.highlightCurrentBg && a.highlightCurrentFg == b.highlightCurrentFg &&
        a.highlightCurrentRing?.0 == b.highlightCurrentRing?.0 && a.highlightCurrentRing?.1 == b.highlightCurrentRing?.1 &&
        a.task == b.task && a.diagram == b.diagram && a.diagramFlowchart == b.diagramFlowchart
    }

    public func hash(into hasher: inout Hasher) {
        let a = _s
        hasher.combine(a.text)
        hasher.combine(a.muted)
        hasher.combine(a.accent)
        hasher.combine(a.linkUnderline)
        hasher.combine(a.codeBg)
        hasher.combine(a.inlineCodeText)
        hasher.combine(a.shortcutKeycaps)
        hasher.combine(a.shortcutBorder)
        hasher.combine(a.codeBlockFill)
        hasher.combine(a.codeBlockBorder)
        hasher.combine(a.quoteRule)
        hasher.combine(a.quote)
        hasher.combine(a.rule)
        hasher.combine(a.body)
        hasher.combine(a.headings)
        hasher.combine(a.headingColor)
        hasher.combine(a.codeBlock)
        hasher.combine(a.codeText)
        hasher.combine(a.plainCodeText)
        hasher.combine(a.shell)
        hasher.combine(a.linkHover)
        hasher.combine(a.listOutside)
        hasher.combine(a.listNested)
        hasher.combine(a.tableAlign)
        hasher.combine(a.inlineCodeScale)
        hasher.combine(a.inlineCodeWeight)
        hasher.combine(a.inlineCodePad)
        hasher.combine(a.codeBlockPad)
        hasher.combine(a.codeBlockRadius)
        hasher.combine(a.listIndent)
        hasher.combine(a.listGap)
        hasher.combine(a.strongWeight)
        hasher.combine(a.strongColor)
        hasher.combine(a.tableOutline)
        hasher.combine(a.tableRule)
        hasher.combine(a.tableColRule)
        hasher.combine(a.tableRowHover)
        if let hm = a.hoverMotion {
            hasher.combine(UInt8(1))
            hasher.combine(hm.enter)
            hasher.combine(hm.exit)
        } else {
            hasher.combine(UInt8(0))
        }
        hasher.combine(a.tableShrink)
        hasher.combine(a.tableHeadFill)
        hasher.combine(a.tableHeadText)
        hasher.combine(a.tableHeadRule)
        hasher.combine(a.tableHeadWeight)
        hasher.combine(a.tableMinColumn)
        hasher.combine(a.tableTabular)
        hasher.combine(a.tableFont)
        hasher.combine(a.tablePad)
        hasher.combine(a.tableFlushLeft)
        hasher.combine(a.tableFrame)
        hasher.combine(a.tableBody)
        hasher.combine(a.tableHeadPad)
        hasher.combine(a.tableFullWidth)
        hasher.combine(a.paragraphMargin)
        hasher.combine(a.headingMargin)
        hasher.combine(a.imageMargin)
        hasher.combine(a.tableMargin)
        hasher.combine(a.codeMargin)
        hasher.combine(a.blockMargin)
        hasher.combine(a.tableBar)
        hasher.combine(a.textWidth)
        hasher.combine(a.proseWidth)
        hasher.combine(a.proseCenter)
        hasher.combine(a.wideFade)
        hasher.combine(a.tableFade)
        hasher.combine(a.mathScale)
        hasher.combine(a.linkIcon)
        hasher.combine(a.diffAdd)
        hasher.combine(a.diffRemove)
        hasher.combine(a.diffAddText)
        hasher.combine(a.diffRemoveText)
        hasher.combine(a.diffHues)
        hasher.combine(a.diffHunk)
        hasher.combine(a.textFloor)
        hasher.combine(a.syntax)
        hasher.combine(a.highlight)
        hasher.combine(a.selection)
        hasher.combine(a.highlightBg)
        hasher.combine(a.highlightFg)
        hasher.combine(a.highlightRing?.0)
        hasher.combine(a.highlightRing?.1)
        hasher.combine(a.highlightCurrentBg)
        hasher.combine(a.highlightCurrentFg)
        hasher.combine(a.highlightCurrentRing?.0)
        hasher.combine(a.highlightCurrentRing?.1)
        hasher.combine(a.task)
        hasher.combine(a.diagram)
        hasher.combine(a.diagramFlowchart)
    }

    public static func fromKit(_ k: Kit) -> MarkdownStyle {
        let c = k.c
        let link = k.roleColor(.link)
        let added = k.roleColor(.added)
        let removed = k.roleColor(.removed)
        let find = k.findHighlightColors()
        let body = k.ty.body.lh(k.textSize(22.4))
        func font(_ base: TextStyle, _ size: Float, _ height: Float) -> TextStyle {
            var style = base
            style.size = k.textSize(size)
            style.lineHeight = k.textSize(height)
            return style
        }
        func heading(_ size: Float, _ lh: Float) -> TextStyle {
            var style = font(body, size, lh)
            style.weight = 600
            return style
        }
        return MarkdownStyle(_storage: Storage(
            text: c.textBase,
            muted: c.textMuted,
            accent: link,
            linkUnderline: k.alpha(link, 0.4),
            codeBg: k.alpha(c.textBase, 0.08),
            inlineCodeText: k.roles.code,
            shortcutBorder: k.forced.map { _ in c.textBase },
            codeBlockFill: c.layer01,
            codeBlockBorder: c.borderMuted,
            quoteRule: c.layer03,
            quote: MarkdownQuoteLook(width: 2.0, pad: 12.0, text: nil),
            rule: c.borderBase,
            body: body,
            headings: [heading(17, 24), heading(15, 24), heading(13, 20), heading(13, 20)],
            headingColor: nil,
            codeBlock: font(k.ty.mono, 13, 20),
            codeText: nil,
            plainCodeText: nil,
            shell: nil,
            linkHover: nil,
            listOutside: false,
            listNested: nil,
            tableAlign: true,
            inlineCodeScale: 0.9,
            inlineCodeWeight: 400,
            inlineCodePad: 3.5,
            codeBlockPad: [12, 12],
            codeBlockRadius: 6,
            listIndent: k.textSize(32),
            listGap: 4,
            strongWeight: 670,
            strongColor: nil,
            tableOutline: c.borderMuted,
            tableRule: c.borderMuted,
            tableColRule: nil,
            tableRowHover: nil,
            hoverMotion: k.motion.hover,
            tableShrink: .proportional,
            tableHeadFill: c.layer01,
            tableHeadText: c.textBase,
            tableHeadRule: nil,
            tableHeadWeight: nil,
            tableMinColumn: 120,
            tableTabular: true,
            tableFont: nil,
            tablePad: [10, 6],
            tableFlushLeft: false,
            tableFrame: nil,
            tableBody: nil,
            tableHeadPad: nil,
            tableFullWidth: false,
            paragraphMargin: [0, 12],
            headingMargin: [[28, 12], [24, 10], [20, 8], [20, 8]],
            imageMargin: [24, 24],
            tableMargin: [12, 16],
            codeMargin: [12, 24],
            blockMargin: [[8, 12], [16, 16], [32, 32]],
            tableBar: nil,
            textWidth: nil,
            proseWidth: nil,
            proseCenter: false,
            wideFade: 12,
            tableFade: 24,
            mathScale: 2.0,
            linkIcon: nil,
            diffAdd: k.changeTint(c.layer01, added, k.dark ? 0.11 : 0.14),
            diffRemove: k.changeTint(c.layer01, removed, k.dark ? 0.11 : 0.14),
            diffAddText: c.textBase,
            diffRemoveText: c.textBase,
            diffHues: [added, removed],
            diffHunk: k.roleColor(.meta),
            textFloor: k.textFloor(),
            syntax: SyntaxTheme.fromKit(k),
            highlight: true,
            selection: k.selection(),
            highlightBg: find.bg,
            highlightFg: find.fg,
            highlightRing: find.ring.map { ($0.color, $0.width) },
            highlightCurrentBg: find.currentBg,
            highlightCurrentFg: find.currentFg,
            highlightCurrentRing: find.currentRing.map { ($0.color, $0.width) },
            task: MarkdownTaskPaint(
                fillOn: c.surfaceWeak,
                borderOn: c.stdBorder,
                borderOff: c.borderWeak,
                fillOff: .transparent,
                hover: c.surfaceHover,
                focusRing: c.borderActive,
                mark: c.stdIcon,
                check: k.glyph.check,
                radius: k.radius.sm,
                motion: k.motion.control,
                hoverMotion: k.motion.hover,
                size: k.textSize(16),
                left: nil,
                top: nil,
                active: nil
            ),
            diagram: MarkdownDiagramPaint(
                text: c.textBase,
                muted: c.textMuted,
                surface: c.bgBase,
                surfaceBorder: c.borderMuted,
                nodeFill: k.dark ? c.layer02 : c.bgBase,
                nodeBorder: k.alpha(c.textBase, k.dark ? 0.16 : 0.18),
                line: k.alpha(c.textBase, 0.5),
                clusterFill: k.alpha(c.textBase, k.dark ? 0.035 : 0.03),
                noteFill: c.warning.bg,
                noteBorder: c.warning.border,
                font: font(k.ty.body, 13, 18),
                maxWidth: 680,
                minScale: 0.75,
                maxItems: MarkdownDiagramPaint.defaultMaxItems,
                hover: k.alpha(c.textBase, 0.9),
                hoverNeighbours: false
            )
        ))
    }

    public static func neutral(dark: Bool) -> MarkdownStyle {
        fromKit(Kit.neutral(dark: dark))
    }

    public func findHighlightColors() -> FindHighlightColors {
        FindHighlightColors(
            bg: highlightBg, fg: highlightFg,
            ring: highlightRing.map { TextRing(color: $0.0, width: $0.1) },
            currentBg: highlightCurrentBg, currentFg: highlightCurrentFg,
            currentRing: highlightCurrentRing.map { TextRing(color: $0.0, width: $0.1) }
        )
    }

    func listMarkerSpace() -> Float {
        max(0, TextMeasure.measure("x x", style: body).x - TextMeasure.measure("xx", style: body).x)
    }

    /// Measure one tabular marker column for the whole list, including digit rollovers.
    func listColumn(start: UInt64?, count: Int, nested: Bool) -> (indent: Float, space: Float?) {
        let base: Float
        if nested, let columns = listNested, columns.count == 2 {
            base = Self.pts(columns[start == nil ? 0 : 1])
        } else {
            base = Self.pts(listIndent)
        }
        guard let start, count > 0 else { return (base, nil) }
        let last = start + min(UInt64.max - start, UInt64(count - 1))
        let marker = TextMeasure.measure("\(last).", style: body.tabularNums(true)).x
        let space = listMarkerSpace()
        return (max(base, ceil(marker + (listOutside ? space : 2 * space))), space)
    }

    // MARK: Style Builders

    private static func pts(_ v: Float) -> Float { (v.isFinite && v > 0) ? v : 0 }

    public func text(_ color: Color) -> MarkdownStyle { var s = self; s.text = color; return s }
    public func muted(_ color: Color) -> MarkdownStyle { var s = self; s.muted = color; return s }
    public func link(_ color: Color) -> MarkdownStyle { var s = self; s.accent = color; s.linkUnderline = color.alpha(0.4); return s }
    public func linkUnderline(_ color: Color) -> MarkdownStyle { var s = self; s.linkUnderline = color; return s }
    /// Display unambiguous keyboard shortcuts inside code spans as inline keycaps.
    public func shortcutKeycaps(_ on: Bool = true) -> Self {
        var value = self
        value.shortcutKeycaps = on
        return value
    }
    public func inlineCodeBg(_ color: Color) -> MarkdownStyle { var s = self; s.codeBg = color; return s }
    public func inlineCodeText(_ color: Color) -> MarkdownStyle { var s = self; s.inlineCodeText = color; return s }
    public func codeBlock(_ fill: Color, _ border: Color) -> MarkdownStyle { var s = self; s.codeBlockFill = fill; s.codeBlockBorder = border; return s }
    public func codeBlockPadding(_ x: Float, _ y: Float) -> MarkdownStyle { var s = self; s.codeBlockPad = [x, y]; return s }
    public func codeBlockRadius(_ radius: Float) -> MarkdownStyle { var s = self; s.codeBlockRadius = Self.pts(radius); return s }
    public func list(_ indent: Float, _ gap: Float) -> MarkdownStyle { var s = self; s.listIndent = indent; s.listGap = gap; return s }
    public func quoteRule(_ color: Color) -> MarkdownStyle { var s = self; s.quoteRule = color; return s }
    public func quote(_ rule: Color, width: Float, pad: Float, text: Color) -> MarkdownStyle {
        var s = self
        s.quoteRule = rule
        s.quote = MarkdownQuoteLook(width: max(0, width), pad: max(0, pad), text: text)
        return s
    }
    public func linkHover(_ color: Color) -> MarkdownStyle { var s = self; s.linkHover = color; return s }
    public func codeBlockText(_ color: Color) -> MarkdownStyle { var s = self; s.codeText = color; return s }
    public func plainCodeText(_ color: Color) -> MarkdownStyle { var s = self; s.plainCodeText = color; return s }
    public func shellCode(fill: Color, border: Color, text: Color) -> MarkdownStyle {
        var s = self
        s.shell = MarkdownShellLook(fill: fill, border: border, text: text)
        return s
    }
    public func listMarkersOutside(_ on: Bool) -> MarkdownStyle { var s = self; s.listOutside = on; return s }
    public func listNestedIndent(bullets: Float, numbers: Float) -> MarkdownStyle {
        var s = self
        s.listNested = [max(0, bullets), max(0, numbers)]
        return s
    }
    public func taskCheckbox(
        size: Float,
        radius: Float,
        left: Float,
        top: Float? = nil,
        fillOn: Color,
        mark: Color,
        fillOff: Color,
        borderOff: Color
    ) -> MarkdownStyle {
        var s = self
        s.task.size = max(0, size)
        s.task.radius = max(0, radius)
        s.task.left = max(0, left)
        s.task.top = top
        s.task.fillOn = fillOn
        s.task.borderOn = fillOn
        s.task.mark = mark
        s.task.fillOff = fillOff
        s.task.borderOff = borderOff
        return s
    }
    public func taskActive(_ mark: TaskActiveMark, ink: Color, fill: Color, border: Color) -> MarkdownStyle {
        var s = self
        s.task.active = MarkdownTaskActive(mark: mark, ink: ink, fill: fill, border: border)
        return s
    }
    internal func taskActiveLook() -> MarkdownTaskActive {
        task.active ?? MarkdownTaskActive(
            mark: .dot,
            ink: accent,
            fill: task.fillOff,
            border: accent.alpha(accent.a * 0.55)
        )
    }
    internal func taskMargins(indent: Float) -> (ml: Float, mr: Float) {
        let gap: Float = if let left = task.left {
            max(0, listIndent - left - task.size)
        } else {
            Self.defaultTaskGap
        }
        let ml: Float = if let left = task.left, listIndent < left + task.size {
            left
        } else {
            max(0, indent - task.size - gap)
        }
        return (ml, gap)
    }
    internal func taskInset(indent: Float) -> Float {
        let (ml, mr) = taskMargins(indent: indent)
        return ml + task.size + mr
    }
    public func rule(_ color: Color) -> MarkdownStyle { var s = self; s.rule = color; return s }
    public func bodyFont(_ f: TextStyle) -> MarkdownStyle { var s = self; s.body = f; return s }
    public func headingFont(_ level: Int, _ f: TextStyle) -> MarkdownStyle {
        var s = self
        let idx = min(max(level, 1), 4) - 1
        s.headings[idx] = f
        if idx == 2 { s.headings[3] = f }
        return s
    }
    public func headingColor(_ color: Color) -> MarkdownStyle { var s = self; s.headingColor = color; return s }
    public func codeBlockFont(_ f: TextStyle) -> MarkdownStyle { var s = self; s.codeBlock = f; return s }
    public func inlineCodeFont(scale: Float, weight: Float) -> MarkdownStyle {
        var s = self
        s.inlineCodeScale = scale
        s.inlineCodeWeight = weight
        return s
    }
    public func inlineCodePad(_ pad: Float) -> MarkdownStyle { var s = self; s.inlineCodePad = pad; return s }
    public func strongWeight(_ w: Float) -> MarkdownStyle { var s = self; s.strongWeight = w; return s }
    public func strongColor(_ color: Color) -> MarkdownStyle { var s = self; s.strongColor = color; return s }
    public func textWidth(_ points: Float) -> MarkdownStyle {
        var s = self
        s.textWidth = (points.isFinite && points > 0) ? points : nil
        return s
    }
    public func proseWidth(_ points: Float) -> MarkdownStyle {
        var s = self
        s.proseWidth = (points.isFinite && points > 0) ? points : nil
        return s
    }
    public func proseCenter(_ on: Bool) -> MarkdownStyle {
        var s = self
        s.proseCenter = on
        return s
    }
    public func wideFade(_ points: Float) -> MarkdownStyle {
        var s = self
        s.wideFade = points.isFinite ? max(0, points) : 0
        return s
    }
    public func tableFade(_ points: Float) -> MarkdownStyle {
        var s = self
        s.tableFade = points.isFinite ? max(0, points) : 0
        return s
    }
    public func mathScale(_ scale: Float) -> MarkdownStyle {
        var s = self
        s.mathScale = scale.isFinite ? min(max(scale, 1.0), 3.0) : 2.0
        return s
    }
    public func paragraphMargin(top: Float, bottom: Float) -> MarkdownStyle {
        var s = self
        s.paragraphMargin = [Self.pts(top), Self.pts(bottom)]
        return s
    }
    public func headingMargin(_ level: Int, top: Float, bottom: Float) -> MarkdownStyle {
        var s = self
        let i = min(max(level, 1), 4) - 1
        let pair = [Self.pts(top), Self.pts(bottom)]
        s.headingMargin[i] = pair
        if i == 2 { s.headingMargin[3] = pair }
        return s
    }
    public func imageMargin(top: Float, bottom: Float) -> MarkdownStyle {
        var s = self
        s.imageMargin = [Self.pts(top), Self.pts(bottom)]
        return s
    }
    public func listMargin(top: Float, bottom: Float) -> MarkdownStyle {
        var s = self
        s.blockMargin[0] = [Self.pts(top), Self.pts(bottom)]
        return s
    }
    public func quoteMargin(top: Float, bottom: Float) -> MarkdownStyle {
        var s = self
        s.blockMargin[1] = [Self.pts(top), Self.pts(bottom)]
        return s
    }
    public func ruleMargin(top: Float, bottom: Float) -> MarkdownStyle {
        var s = self
        s.blockMargin[2] = [Self.pts(top), Self.pts(bottom)]
        return s
    }
    public func codeMargin(top: Float, bottom: Float) -> MarkdownStyle {
        var s = self
        s.codeMargin = [Self.pts(top), Self.pts(bottom)]
        return s
    }
    public func diff(added: Color, removed: Color) -> MarkdownStyle {
        var s = self
        s.diffAdd = added
        s.diffRemove = removed
        return s
    }
    public func diffText(added: Color, removed: Color) -> MarkdownStyle {
        var s = self
        s.diffAddText = added
        s.diffRemoveText = removed
        return s
    }
    public func diffTextTint(_ amount: Float) -> MarkdownStyle {
        var s = self
        let t = max(0, min(1, amount))
        guard s.diffHues.count == 2 else { return s }
        let base = s.text.toOKLab()
        func tint(_ hue: Color) -> Color {
            let h = hue.toOKLab()
            return .fromOKLab([base[0] + (h[0] - base[0]) * t, base[1] + (h[1] - base[1]) * t,
                               base[2] + (h[2] - base[2]) * t, base[3]])
        }
        s.diffAddText = tint(s.diffHues[0])
        s.diffRemoveText = tint(s.diffHues[1])
        return s
    }
    public func diffHunk(_ color: Color) -> MarkdownStyle { var s = self; s.diffHunk = color; return s }
    public func syntax(_ kind: Syntax, _ color: Color) -> MarkdownStyle { var s = self; s.syntax = s.syntax.with(kind, color); return s }
    public func syntaxTheme(_ theme: SyntaxTheme) -> MarkdownStyle { var s = self; s.syntax = theme; return s }
    public func syntaxHighlight(_ on: Bool) -> MarkdownStyle { var s = self; s.highlight = on; return s }
    public func selection(_ color: Color) -> MarkdownStyle { var s = self; s.selection = color; return s }
    public func diagram(nodeFill: Color, nodeBorder: Color, line: Color) -> MarkdownStyle {
        var s = self
        s.diagram.nodeFill = nodeFill
        s.diagram.nodeBorder = nodeBorder
        s.diagram.line = line
        return s
    }
    public func diagramSurface(fill: Color, border: Color, subgraph: Color) -> MarkdownStyle {
        var s = self
        s.diagram.surface = fill
        s.diagram.surfaceBorder = border
        s.diagram.clusterFill = subgraph
        return s
    }
    public func diagramTypography(font: TextStyle, maxWidth: Float, minScale: Float) -> MarkdownStyle {
        var s = self
        s.diagram.font = font
        s.diagram.maxWidth = maxWidth
        s.diagram.minScale = minScale
        return s
    }
    public func diagramFont(_ font: TextStyle) -> MarkdownStyle {
        var s = self
        s.diagram.font = font
        return s
    }
    public func diagramMaxWidth(_ points: Float) -> MarkdownStyle {
        var s = self
        s.diagram.maxWidth = max(120, points)
        return s
    }
    public func diagramMinScale(_ k: Float) -> MarkdownStyle {
        var s = self
        s.diagram.minScale = min(max(k, 0), 1)
        return s
    }
    public func diagramMaxItems(_ limit: Int) -> MarkdownStyle {
        var s = self
        s.diagram.maxItems = min(max(limit, 1), MarkdownDiagramPaint.maxItemsCeiling)
        return s
    }
    public func diagramHover(_ color: Color, neighbours: Bool = false) -> MarkdownStyle {
        var s = self
        s.diagram.hover = color
        s.diagram.hoverNeighbours = neighbours
        return s
    }
    /// Sets sequence diagram note fill and border colors (`MarkdownStyle::diagram_note`).
    public func diagramNote(_ fill: Color, _ border: Color) -> MarkdownStyle {
        var s = self
        s.diagram.noteFill = fill
        s.diagram.noteBorder = border
        return s
    }
    public func highlightBg(_ color: Color) -> MarkdownStyle { var s = self; s.highlightBg = color; return s }
    public func highlightFg(_ color: Color?) -> MarkdownStyle { var s = self; s.highlightFg = color; return s }
    public func highlightRing(_ color: Color, _ width: Float = 1.0) -> MarkdownStyle {
        var s = self
        s.highlightRing = (color, max(0, width))
        return s
    }
    public func highlightRing(_ ring: (Color, Float)?) -> MarkdownStyle {
        var s = self
        s.highlightRing = ring
        return s
    }
    public func highlightCurrentBg(_ color: Color) -> MarkdownStyle {
        var s = self
        s.highlightCurrentBg = color
        return s
    }
    public func highlightCurrentFg(_ color: Color?) -> MarkdownStyle {
        var s = self
        s.highlightCurrentFg = color
        return s
    }
    public func highlightCurrentRing(_ ring: (Color, Float)?) -> MarkdownStyle {
        var s = self
        s.highlightCurrentRing = ring
        return s
    }
    public func highlightCurrent(bg: Color, fg: Color? = nil, ring: (Color, Float)? = nil) -> MarkdownStyle {
        var s = self
        s.highlightCurrentBg = bg
        s.highlightCurrentFg = fg
        s.highlightCurrentRing = ring.map { ($0.0, max(0, $0.1)) }
        return s
    }
    public func linkIcon(_ position: MarkdownLinkIconPosition?) -> MarkdownStyle { var s = self; s.linkIcon = position; return s }
    /// Shows an inline globe (or GitHub / favicon) icon before external `http`/`https` links (`size` pt square, `gap` pt before text).
    public func linkIcons(_ size: Float, _ gap: Float) -> MarkdownStyle {
        var s = self
        s.linkIcon = .leading(gap: max(0, gap), size: max(0, size))
        return s
    }

    // Table styles
    public func tableOutline(_ color: Color?) -> MarkdownStyle { var s = self; s.tableOutline = color; s.tableFrame = nil; return s }
    public func tableRules(_ color: Color) -> MarkdownStyle { var s = self; s.tableRule = color; return s }
    public func tableColumnRules(_ color: Color?) -> MarkdownStyle { var s = self; s.tableColRule = color; return s }
    public func tableRowHover(_ color: Color?) -> MarkdownStyle { var s = self; s.tableRowHover = color; return s }
    public func tableShrink(_ rule: TableShrink) -> MarkdownStyle { var s = self; s.tableShrink = rule; return s }
    public func tableHeader(fill: Color, text: Color) -> MarkdownStyle {
        var s = self
        s.tableHeadFill = fill
        s.tableHeadText = text
        return s
    }
    /// Set only the header fill, leaving its text, rule and table outline unchanged.
    public func tableHeaderFill(_ color: Color) -> MarkdownStyle { var s = self; s.tableHeadFill = color; return s }
    public func tableHeaderText(_ color: Color) -> MarkdownStyle { var s = self; s.tableHeadText = color; return s }
    public func tableHeaderRule(_ color: Color) -> MarkdownStyle { var s = self; s.tableHeadRule = color; return s }
    public func tableHeaderWeight(_ w: Float) -> MarkdownStyle { var s = self; s.tableHeadWeight = w; return s }
    public func tableTabularFigures(_ on: Bool) -> MarkdownStyle { var s = self; s.tableTabular = on; return s }
    public func tableMinColumn(_ points: Float) -> MarkdownStyle { var s = self; s.tableMinColumn = Self.pts(points); return s }
    public func tableFont(_ f: TextStyle) -> MarkdownStyle { var s = self; s.tableFont = f; return s }
    public func tableCellPadding(x: Float, y: Float) -> MarkdownStyle { var s = self; s.tablePad = [Self.pts(x), Self.pts(y)]; return s }
    public func tableFlushLeft(_ on: Bool) -> MarkdownStyle { var s = self; s.tableFlushLeft = on; return s }
    public func tableLike(_ t: TableStyle) -> MarkdownStyle {
        var s = self
        s.tableFont = t.font
        s.tablePad = [t.cellPad, max(0, (t.rowHeight - (t.font.lineHeight ?? 20)) / 2)]
        s.tableRule = t.rule
        s.tableHeadText = t.headerText
        if s.tableOutline != nil { s.tableOutline = t.rule }
        s.tableFrame = nil
        s.tableBody = nil
        s.tableHeadPad = nil
        return s
    }
    public func tableFrame(fill: Color, ring: Color, pad: Float) -> MarkdownStyle {
        var s = self
        s.tableOutline = nil
        s.tableFrame = MarkdownTableFrame(fill: fill, ring: ring, pad: Self.pts(pad))
        return s
    }
    public func tableBody(fill: Color, radius: Float, shadows: [Shadow]) -> MarkdownStyle {
        var s = self
        s.tableBody = MarkdownTableBody(fill: fill, radius: Self.pts(radius), shadows: shadows)
        return s
    }
    public func tableHeaderPad(x: Float, y: Float) -> MarkdownStyle { var s = self; s.tableHeadPad = [Self.pts(x), Self.pts(y)]; return s }
    public func tableFullWidth(_ on: Bool) -> MarkdownStyle { var s = self; s.tableFullWidth = on; return s }
    public func tableColumnAlign(_ on: Bool) -> MarkdownStyle { var s = self; s.tableAlign = on; return s }
    public func tableMargin(top: Float, bottom: Float) -> MarkdownStyle { var s = self; s.tableMargin = [Self.pts(top), Self.pts(bottom)]; return s }
    public func tableScrollBar(thumb: Color, thumbHover: Color) -> MarkdownStyle { var s = self; s.tableBar = [thumb, thumbHover]; return s }

    public func tableCard(_ k: Kit) -> MarkdownStyle {
        let c = k.c
        let raised = k.shadowLayers(k.elevation.raised)
        return tableFrame(fill: c.layer01, ring: c.borderMuted, pad: 2.0)
            .tableBody(fill: c.bgBase, radius: 4.0, shadows: raised)
            .tableRules(c.borderMuted)
            .tableHeaderText(c.textFaint)
            .tableHeaderWeight(500)
            .tableHeaderPad(x: 12, y: 8)
            .tableCellPadding(x: 12, y: 10)
            .tableFont(TextStyle(size: k.ty.uiCompact.size, weight: 440, lineHeight: k.ty.uiCompact.lineHeight, letterSpacing: -0.04, family: k.ty.uiCompact.family))
            .tableTabularFigures(true)
            .tableFullWidth(true)
            .tableMargin(top: 16, bottom: 16)
    }

    func mermaidTheme() -> MermaidTheme {
        var t = MermaidTheme.neutral(dark: text.luminance > diagram.surface.luminance)
            .minScale(diagram.minScale)
            .maxItems(diagram.maxItems)
            .flowchartGeometry(diagramFlowchart)
        t.text = diagram.text
        t.muted = diagram.muted
        t.surface = diagram.surface
        t.surfaceBorder = diagram.surfaceBorder
        t.nodeFill = diagram.nodeFill
        t.nodeBorder = diagram.nodeBorder
        t.line = diagram.line
        t.clusterFill = diagram.clusterFill
        t.noteFill = diagram.noteFill
        t.noteBorder = diagram.noteBorder
        t.font = diagram.font
        t.maxWidth = diagram.maxWidth
        return t
    }
}

// MARK: - Frame Contexts & Callbacks (`rune_kit::markdown`)

public struct MarkdownDiagramFrameContext: Sendable, Equatable {
    public var index: Int
    public var source: String
    public var open: Bool

    public init(index: Int, source: String, open: Bool) {
        self.index = index
        self.source = source
        self.open = open
    }
}

public struct MarkdownDiffFrameContext: Sendable, Equatable {
    public var index: Int
    public var source: String
    public var open: Bool

    public init(index: Int, source: String, open: Bool) {
        self.index = index
        self.source = source
        self.open = open
    }
}

public typealias DiffFrame = MarkdownDiffFrameContext
public typealias CodeFrame = MarkdownCodeFrameContext
public typealias DiagramFrame = MarkdownDiagramFrameContext
public typealias QuoteFrame = MarkdownQuoteFrameContext

public struct MarkdownCodeFrameContext: Sendable, Equatable {
    public var index: Int
    public var source: String
    public var language: String?
    public var open: Bool
    /// Whether this block currently wraps long lines instead of scrolling sideways (`CodeFrame::wrapped`).
    public var wrapped: Bool
    internal var digest: MarkdownDigest128?
    internal var font: TextStyle
    internal var textWidth: Float?
    internal var inset: Float
    internal var padX: Float

    public init(
        index: Int,
        source: String,
        language: String?,
        open: Bool,
        wrapped: Bool = false
    ) {
        self.index = index
        self.source = source
        self.language = language
        self.open = open
        self.wrapped = wrapped
        self.digest = nil
        self.font = TextStyle(size: 13, weight: 400, lineHeight: 20, family: .monospace)
        self.textWidth = nil
        self.inset = 0
        self.padX = 12
    }

    internal init(
        index: Int,
        source: String,
        language: String?,
        open: Bool,
        wrapped: Bool,
        digest: MarkdownDigest128?,
        font: TextStyle,
        textWidth: Float?,
        inset: Float,
        padX: Float
    ) {
        self.index = index
        self.source = source
        self.language = language
        self.open = open
        self.wrapped = wrapped
        self.digest = digest
        self.font = font
        self.textWidth = textWidth
        self.inset = inset
        self.padX = padX
    }

    public static func == (lhs: MarkdownCodeFrameContext, rhs: MarkdownCodeFrameContext) -> Bool {
        lhs.index == rhs.index && lhs.source == rhs.source && lhs.language == rhs.language && lhs.open == rhs.open && lhs.wrapped == rhs.wrapped
    }

    /// Whether at least one unwrapped line exceeds this block's inner width at `scale = 1.0`.
    public func overflows() -> Bool {
        overflowsAt(1.0)
    }

    /// Like ``overflows()``, using the exact pixel-snapped border thickness for device `scale`.
    public func overflowsAt(_ scale: Float) -> Bool {
        MarkdownCodeOverflowCache.codeOverflowsAt(
            code: source,
            digest: digest,
            font: font,
            textWidth: textWidth,
            inset: inset,
            padX: padX,
            scale: scale
        )
    }
}

/// Tab stops are counted in Unicode scalars. Keep the tab itself in the
/// visible string so excluding only the inserted spaces restores the source.
private struct MarkdownCodeTabs {
    private var positions: [(source: Int, shown: Int, pad: Int, total: Int)] = []
    private(set) var text = ""

    init(_ code: String) {
        text.reserveCapacity(code.utf8.count + code.utf8.count / 8)
        var column = 0
        var byte = 0
        for scalar in code.unicodeScalars {
            if scalar == "\t" {
                let pad = 3 - column % 4
                let total = (positions.last?.total ?? 0) + pad
                positions.append((byte, text.utf8.count, pad, total))
                text.append("\t")
                if pad > 0 { text.append(String(repeating: " ", count: pad)) }
                column += pad + 1
            } else {
                column = scalar == "\n" ? 0 : column + 1
                text.unicodeScalars.append(scalar)
            }
            byte += scalar.utf8.count
        }
    }

    var uncopied: [Range<Int>] {
        positions.map { ($0.shown + 1)..<($0.shown + 1 + $0.pad) }
    }

    func shift(_ byte: Int) -> Int {
        var lower = 0
        var upper = positions.count
        while lower < upper {
            let mid = lower + (upper - lower) / 2
            if positions[mid].source < byte { lower = mid + 1 }
            else { upper = mid }
        }
        guard lower > 0 else { return byte }
        let extra = positions[lower - 1].total
        return min(byte, Int.max - extra) + extra
    }
}

/// A proportional-font projection changes byte coordinates. CertifiedSpans
/// invalidates the proof on that path and preserves it on every untouched path.
internal struct MarkdownPreparedCode {
    let text: String
    private(set) var spans: CertifiedSpans
    private(set) var highlights: [TextHighlight]
    let uncopied: [Range<Int>]

    init(_ code: String, spans: CertifiedSpans, highlights: [TextHighlight], style: TextStyle) {
        self.spans = spans
        self.highlights = highlights
        guard !style.family.isMonospace, code.utf8.contains(9) else {
            text = code
            uncopied = []
            return
        }
        let tabs = MarkdownCodeTabs(code)
        text = tabs.text
        uncopied = tabs.uncopied
        self.spans.remapRanges { (tabs.shift($0), tabs.shift($1)) }
        for i in self.highlights.indices {
            let range = self.highlights[i].byteRange
            self.highlights[i].byteRange = tabs.shift(range.lowerBound)..<tabs.shift(range.upperBound)
        }
    }
}

internal struct MarkdownCodeSyntax {
    let highlighter: SyntaxHighlighter
    let style: MarkdownStyle
    let streaming: Bool

    private func prefix(_ code: String, source: MarkdownCodeSource) -> String? {
        guard style.highlight, !highlighter.isBuiltin || (source.language.map { Syntax.known($0) } ?? false),
              source.colouredBytes > 0, source.colouredBytes <= code.utf8.count else { return nil }
        if source.colouredBytes == code.utf8.count { return code }
        return utf8Slice(code, range: 0..<source.colouredBytes)
    }

    func shared(_ code: String, source: MarkdownCodeSource?) -> SharedSpans? {
        guard let source, style.highlight, !(streaming && source.open) else { return nil }
        guard let slice = prefix(code, source: source) else { return .empty }
        let spans = highlighter.sharedSpans(language: source.language, code: slice, theme: style.syntax)
        return .fromShared(spans)
    }

    func certified(_ code: String, source: MarkdownCodeSource?) -> CertifiedSpans {
        guard let source, let slice = prefix(code, source: source) else { return CertifiedSpans() }
        if streaming && source.open {
            return highlighter.certifiedSpansStreaming(language: source.language, code: slice, theme: style.syntax)
        }
        return highlighter.certifiedSpans(language: source.language, code: slice, theme: style.syntax)
    }
}

internal enum MarkdownCodeOverflowCache {
    private struct OverflowKey: Hashable {
        let digest: MarkdownDigest128
        let len: Int
        let font: TextStyle
        let availBits: UInt32
        let epoch: UInt64
    }

    private struct AsciiKey: Hashable {
        let font: TextStyle
        let epoch: UInt64
    }

    private final class State: @unchecked Sendable {
        var asciiMetrics: [AsciiKey: (advances: [Float], widest: Float, fixedPitch: Bool)?] = [:]
        var overflowMap: [OverflowKey: Bool] = [:]
        var overflowOrder: [OverflowKey] = []
        var streams = MarkdownOverflowPrefixes()
        static let cap = 256

        func store(_ value: Bool, for key: OverflowKey) {
            if overflowMap.updateValue(value, forKey: key) == nil {
                overflowOrder.append(key)
                while overflowOrder.count > Self.cap {
                    let oldest = overflowOrder.removeFirst()
                    overflowMap.removeValue(forKey: oldest)
                }
            }
        }

        func rest() {
            asciiMetrics.removeAll(keepingCapacity: asciiMetrics.capacity <= 32)
            overflowMap.removeAll(keepingCapacity: overflowMap.capacity <= 32)
            overflowOrder.removeAll(keepingCapacity: overflowOrder.capacity <= 32)
            streams = MarkdownOverflowPrefixes()
        }
    }

    private static var state: State {
        runtimeSlot(State.init, rest: { cache, _ in cache.rest() }).value
    }

    internal static var entryCount: Int { state.overflowMap.count }
    internal static var streamCount: Int { state.streams.count }
    internal static func rest() { state.rest() }

    private static func asciiMetricsCached(_ font: TextStyle, epoch: UInt64) -> (advances: [Float], widest: Float, fixedPitch: Bool)? {
        let st = state
        let key = AsciiKey(font: font, epoch: epoch)
        if let hit = st.asciiMetrics[key] { return hit }
        let m = TextMeasure.asciiMetrics(font)
        if st.asciiMetrics.count >= 64 { st.asciiMetrics.removeAll(keepingCapacity: true) }
        st.asciiMetrics[key] = m
        return m
    }

    private static func measureCodeLine(_ line: String, font: TextStyle, monoFamily: Bool) -> Float {
        if monoFamily || !line.contains("\t") {
            return TextMeasure.measure(line, style: font).x
        }
        return TextMeasure.measure(MarkdownCodeTabs(line).text, style: font).x
    }

    private static func lineOverflows(
        _ line: String,
        font: TextStyle,
        avail: Float,
        ascii: (advances: [Float], widest: Float, fixedPitch: Bool)?,
        monoFamily: Bool,
        nonAsciiUB: Float
    ) -> Bool {
        let bytes = Array(line.utf8)
        let hasTab = bytes.contains(0x09)
        if let ascii, ascii.advances.count >= 95 {
            let isPrintableAscii = bytes.allSatisfy { $0 >= 0x20 && $0 < 0x7F }
            if !hasTab && isPrintableAscii {
                if ascii.fixedPitch {
                    let colW = ascii.advances[0]
                    if colW > 0 {
                        let est = Float(bytes.count) * colW
                        if est > avail + colW { return true }
                        if est + colW < avail { return false }
                    }
                    return measureCodeLine(line, font: font, monoFamily: monoFamily) > avail
                }
                if Float(bytes.count) * ascii.widest * 1.05 + 2.0 <= avail { return false }
                var sum: Float = 0
                for b in bytes { sum += ascii.advances[Int(b - 0x20)] }
                if sum * 1.05 + 2.0 <= avail { return false }
                return measureCodeLine(line, font: font, monoFamily: monoFamily) > avail
            }
            if ascii.fixedPitch && monoFamily && font.letterSpacing == 0 && bytes.allSatisfy({ ($0 >= 0x20 && $0 < 0x7F) || $0 == 0x09 }) {
                let colW = ascii.advances[0]
                if colW > 0 {
                    var cols = 0
                    for b in bytes {
                        if b == 0x09 { cols += 4 - (cols % 4) } else { cols += 1 }
                    }
                    let est = Float(cols) * colW
                    if est > avail + colW { return true }
                    if est + colW < avail { return false }
                }
                return measureCodeLine(line, font: font, monoFamily: monoFamily) > avail
            }
            if !hasTab {
                var ub: Float = 0
                for sc in line.unicodeScalars {
                    let u = sc.value
                    if u >= 0x20 && u < 0x7F { ub += ascii.advances[Int(u - 0x20)] }
                    else { ub += nonAsciiUB }
                }
                if ub * 1.05 + 2.0 <= avail { return false }
            }
        }
        return measureCodeLine(line, font: font, monoFamily: monoFamily) > avail
    }

    static func codeOverflowsAt(
        code: String,
        digest: MarkdownDigest128?,
        font: TextStyle,
        textWidth: Float?,
        inset: Float,
        padX: Float,
        scale: Float
    ) -> Bool {
        guard let textW = textWidth, !code.isEmpty else { return false }
        let s = (scale.isFinite && scale > 0) ? scale : 1.0
        let borderSide = max(1.0, floor(0.5 * s + 1.0 / 64.0)) / s
        let avail = textW - inset - 2.0 * padX - 2.0 * borderSide
        if avail <= 0 {
            return code.utf8.contains { $0 != 0x0A && $0 != 0x0D }
        }
        let epoch = Rune.fontEpoch()
        let context = MarkdownOverflowPrefixes.Context(font: font, available: avail.bitPattern, epoch: epoch)
        let st = state
        func makeKey() -> OverflowKey {
            let resolved: MarkdownDigest128
            if let digest {
                resolved = digest
            } else {
                var hash = MarkdownPairHasher()
                hash.writeString(code)
                resolved = hash.finish128()
            }
            return OverflowKey(digest: resolved, len: code.utf8.count, font: font,
                               availBits: context.available, epoch: epoch)
        }
        if digest != nil, let cached = st.overflowMap[makeKey()] { return cached }

        var text = code
        return text.withUTF8 { bytes in
            let hit = st.streams.take(bytes, context)
            var slot = hit ?? MarkdownOverflowPrefixes.Entry(context)
            let growing = hit != nil && bytes.count > slot.lastLength
            if slot.overflows {
                slot.lastLength = bytes.count
                st.streams.put(slot)
                if !growing && digest != nil { st.store(true, for: makeKey()) }
                return true
            }
            // A growing fence only updates the prefix ring. Do not fill the
            // ordinary digest cache with a fresh entry for every appended token.
            let key = growing ? nil : makeKey()
            if digest == nil, let key, let value = st.overflowMap[key] {
                st.streams.put(slot)
                return value
            }
            let scan = scanLines(bytes, from: slot.settled, font: font, avail: avail, epoch: epoch)
            slot.extend(bytes, through: scan.complete, overflows: scan.closedOverflow)
            st.streams.put(slot)
            if let key { st.store(scan.overflows, for: key) }
            return scan.overflows
        }
    }

    private static func scanLines(
        _ bytes: UnsafeBufferPointer<UInt8>, from start: Int, font: TextStyle, avail: Float, epoch: UInt64
    ) -> (complete: Int, closedOverflow: Bool, overflows: Bool) {
        let ascii = asciiMetricsCached(font, epoch: epoch)
        let monoFamily = font.family.isMonospace
        let nonAsciiUB = max(ascii?.widest ?? font.size, font.size) * 2.5
        var offset = start
        while offset < bytes.count {
            let end = bytes[offset...].firstIndex(of: 10) ?? bytes.count
            for part in bytes[offset..<end].split(separator: 13) {
                let line = String(decoding: part, as: UTF8.self)
                if lineOverflows(line, font: font, avail: avail, ascii: ascii,
                                 monoFamily: monoFamily, nonAsciiUB: nonAsciiUB) {
                    // Never freeze the incomplete line. It can shrink on the next update.
                    return end == bytes.count ? (offset, false, true) : (end + 1, true, true)
                }
            }
            if end == bytes.count { break }
            offset = end + 1
        }
        return (offset, false, false)
    }
}

public struct MarkdownQuoteFrameContext: Sendable, Equatable {
    public var text: String

    public init(text: String) {
        self.text = text
    }
}

public struct MarkdownImageFrameContext: Sendable, Equatable {
    public var src: String
    public var alt: String
    public var title: String

    /// The ready picture supplied by the resolver. Swift also supports wrapping
    /// the missing-picture glyph when a document has no resolver.
    public var image: CachedImage?

    public init(src: String, alt: String, title: String) {
        self.init(src: src, alt: alt, title: title, image: nil)
    }

    public init(src: String, alt: String, title: String, image: CachedImage?) {
        self.src = src
        self.alt = alt
        self.title = title
        self.image = image
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.src == rhs.src && lhs.alt == rhs.alt && lhs.title == rhs.title && lhs.image?.id == rhs.image?.id
    }
}

// MARK: - Fluent `Markdown` Document & `MarkdownView<State>` Builder (`rune_kit::markdown::Markdown`)

/// Built-in icons placed before external links when `MarkdownStyle.linkIcons` is set (`link_icon.rs`).
public enum MarkdownLinkIcons {
    public static let globe = SVGIcon(
        viewBox: 16.0,
        body: #"<circle cx="8" cy="8" r="6" stroke="currentColor"/><ellipse cx="8" cy="8" rx="2.5" ry="6" stroke="currentColor"/><path d="M2 8h12" stroke="currentColor"/>"#
    )
    public static let github = SVGIcon(
        viewBox: 16.0,
        body: #"<path d="M8 0C3.58 0 0 3.58 0 8c0 3.54 2.29 6.53 5.47 7.59.4.07.55-.17.55-.38 0-.19-.01-.82-.01-1.49-2.23.49-2.69-.94-2.69-.94-.36-.92-.89-1.17-.89-1.17-.73-.5.06-.49.06-.49.8.06 1.22.82 1.22.82.71 1.21 1.87.86 2.33.66.07-.51.28-.86.51-1.06-1.78-.2-3.64-.89-3.64-3.95 0-.87.31-1.59.82-2.15-.08-.2-.36-1.02.08-2.12 0 0 .67-.21 2.2.82.64-.18 1.32-.27 2-.27s1.36.09 2 .27c1.53-1.04 2.2-.82 2.2-.82.44 1.1.16 1.92.08 2.12.51.56.82 1.27.82 2.15 0 3.07-1.87 3.75-3.65 3.95.29.25.54.73.54 1.48 0 1.07-.01 1.93-.01 2.19 0 .21.15.46.55.38A8.013 8.013 0 0 0 16 8c0-4.42-3.58-8-8-8z" fill="currentColor"/>"#
    )

    static func linkHost(_ url: String) -> String? {
        let rest: Substring
        if url.hasPrefix("https://") {
            rest = url.dropFirst(8)
        } else if url.hasPrefix("http://") {
            rest = url.dropFirst(7)
        } else if let idx = url.range(of: "://") {
            let scheme = url[..<idx.lowerBound].lowercased()
            guard scheme == "http" || scheme == "https" else { return nil }
            rest = url[idx.upperBound...]
        } else {
            return nil
        }
        let authority = rest.split(whereSeparator: { $0 == "/" || $0 == "?" || $0 == "#" }).first ?? rest
        let hostPart: Substring
        if let atIdx = authority.lastIndex(of: "@") {
            hostPart = authority[authority.index(after: atIdx)...]
        } else {
            hostPart = authority
        }
        let host: Substring
        if hostPart.hasPrefix("[") {
            if let close = hostPart.firstIndex(of: "]") {
                host = hostPart[...close]
            } else {
                host = hostPart
            }
        } else if let colon = hostPart.firstIndex(of: ":") {
            host = hostPart[..<colon]
        } else {
            host = hostPart
        }
        return host.isEmpty ? nil : host.lowercased()
    }
}

/// Resting text styles and the hover paint for a Markdown link.
/// The Markdown label supplies the text. Its strong, italic and code
/// runs still apply on top of the corresponding link span.
public struct MarkdownLinkStyle: Sendable, Equatable {
    public var span: TextSpan
    public var hover: LinkPaint
    var usesStyleDefaults: Bool

    public init(span: TextSpan, hover: LinkPaint = LinkPaint()) {
        self.span = span
        self.span.text = ""
        self.hover = hover
        self.usesStyleDefaults = false
    }

    /// The original Swift fields inherit missing ink and hover ink from
    /// MarkdownStyle. A complete span and hover paint are used as supplied.
    public init(
        color: Color? = nil,
        underline: Bool = true,
        weight: Float? = nil,
        bg: Color? = nil,
        hoverColor: Color? = nil,
        hoverBg: Color? = nil
    ) {
        self.span = TextSpan("", color: color, background: bg, weight: weight, underline: underline)
        self.hover = LinkPaint(color: hoverColor, background: hoverBg)
        self.usesStyleDefaults = true
    }

    public var color: Color? { get { span.color } set { span.color = newValue } }
    public var underline: Bool { get { span.underline } set { span.underline = newValue } }
    public var weight: Float? { get { span.weight } set { span.weight = newValue } }
    public var bg: Color? { get { span.background } set { span.background = newValue } }
    public var hoverColor: Color? { get { hover.color } set { hover.color = newValue } }
    public var hoverBg: Color? { get { hover.background } set { hover.background = newValue } }
}

/// Fluent, full-parity CommonMark + GFM Markdown component (`rune_kit::markdown::Markdown`).
public struct Markdown: Sendable {
    final class UncachedRenderCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Int = 0
        func increment() { lock.lock(); value += 1; lock.unlock() }
        func take() -> Int { lock.lock(); defer { value = 0; lock.unlock() }; return value }
    }

    @TaskLocal static var activeRenderCounter: UncachedRenderCounter?

    static func withRenderCounter<T>(_ body: (UncachedRenderCounter) -> T) -> T {
        let box = UncachedRenderCounter()
        return $activeRenderCounter.withValue(box) { body(box) }
    }

    static func recordUncachedRender() {
        activeRenderCounter?.increment()
    }

    fileprivate struct LinkKeys: Sendable {
        var press: UInt64?
        var secondary: UInt64?
        var hover: UInt64?
        var help: UInt64?
        var favicon: UInt64?
        var helpSite: UInt64?
        var faviconSite: UInt64?
        var keyedHelp: Bool { help != nil && helpSite != nil }
        var keyedFavicon: Bool { favicon != nil && faviconSite != nil }
    }

    private final class Storage: @unchecked Sendable {
        var source: String
        var linkKeys = LinkKeys()
        var customStyle: MarkdownStyle?
        var revealDelay: Float = -1.0
        var inlineTextKey: UInt64?
        var revealUnit: RevealUnit = .word
        var revealCaret: MarkdownRevealCaret?
        var revealLines: Float?
        var justify = false
        var isStreaming: Bool = false
        var streamingMotionEnabled = true
        var callerBlockKeys: [(offset: Int, key: String)] = []
        var highlightsList: [(ranges: [Range<Int>], style: MarkdownHighlight)] = []
        var dialect = MarkdownDialect()
        var inputTransform: MarkdownInputTransform?
        var textLinksWire: MarkdownTextLinks?
        var linkPolicy = MarkdownLinkPolicy()
        var streamKey: StreamSourceKey?
        var isSelectable: Bool = false
        var copySourceMode: Bool = false
        var tentativeDirection: MarkdownDirection?
        var isScrollWide: Bool = false
        var linkMenu: Bool = true
        var wrapCode: Bool = false
        var codeWrapFn: (@Sendable (Int, String) -> Bool)?
        var wrapAnywhere: Bool = false
        var emojiFn: (@Sendable (String) -> Pixels?)?
        var areTasksReadOnly: Bool = false
        var syntaxHighlighter: SyntaxHighlighter = .builtin
        var linkLookFn: (@Sendable (String) -> (color: Color?, underline: Bool, weight: Float?, hoverColor: Color?)?)?
        var linkPaintFn: (@Sendable (String) -> MarkdownLinkStyle?)?
        var linkRingFn: (@Sendable (String) -> (Color, Float)?)?
        var linkHelpFn: (@Sendable (String) -> String?)?
        var linkFaviconFn: (@Sendable (String) -> RGBA8Atlas?)?
        var codeLinkMatchFn: (@Sendable (String) -> (url: String, color: Color)?)?
        var codeLinkColorValue: Color?
        var imageAltVisible: Bool = false
        var imageResolver: (@Sendable (String) -> CachedImage?)?
        var missingImage: MissingImage = .glyph
        var codeFrameKeyValue: UInt64?
        var codeWrapKeyValue: UInt64?
        var diagramFrameKeyValue: UInt64?
        var rendererOverrides: MarkdownRenderers?
        var rootKey: String?

        init(_ source: String) {
            self.source = source
        }

        func copy() -> Storage {
            let c = Storage(source)
            c.customStyle = customStyle
            c.revealDelay = revealDelay
            c.inlineTextKey = inlineTextKey
            c.revealUnit = revealUnit
            c.revealCaret = revealCaret
            c.revealLines = revealLines
            c.justify = justify
            c.isStreaming = isStreaming
            c.streamingMotionEnabled = streamingMotionEnabled
            c.callerBlockKeys = callerBlockKeys
            c.highlightsList = highlightsList
            c.dialect = dialect
            c.inputTransform = inputTransform
            c.textLinksWire = textLinksWire
            c.linkPolicy = linkPolicy
            c.streamKey = streamKey
            c.isSelectable = isSelectable
            c.copySourceMode = copySourceMode
            c.tentativeDirection = tentativeDirection
            c.isScrollWide = isScrollWide
            c.linkMenu = linkMenu
            c.wrapCode = wrapCode
            c.codeWrapFn = codeWrapFn
            c.wrapAnywhere = wrapAnywhere
            c.emojiFn = emojiFn
            c.areTasksReadOnly = areTasksReadOnly
            c.syntaxHighlighter = syntaxHighlighter
            c.linkLookFn = linkLookFn
            c.linkPaintFn = linkPaintFn
            c.linkRingFn = linkRingFn
            c.linkKeys = linkKeys
            c.linkHelpFn = linkHelpFn
            c.linkFaviconFn = linkFaviconFn
            c.codeLinkMatchFn = codeLinkMatchFn
            c.codeLinkColorValue = codeLinkColorValue
            c.imageAltVisible = imageAltVisible
            c.imageResolver = imageResolver
            c.missingImage = missingImage
            c.codeFrameKeyValue = codeFrameKeyValue
            c.codeWrapKeyValue = codeWrapKeyValue
            c.diagramFrameKeyValue = diagramFrameKeyValue
            c.rendererOverrides = rendererOverrides
            c.rootKey = rootKey
            return c
        }
    }

    private var _s: Storage

    private mutating func ensureUnique() {
        if !isKnownUniquelyReferenced(&_s) {
            _s = _s.copy()
        }
    }

    public var source: String { get { _s.source } set { ensureUnique(); _s.source = newValue } }
    public var customStyle: MarkdownStyle? { get { _s.customStyle } set { ensureUnique(); _s.customStyle = newValue } }
    var inlineTextKey: UInt64? { _s.inlineTextKey }

    /// Identify all captured inputs when memoising an inline hook.
    public func onInlineTextKey<K: Hashable>(_ key: K) -> Self {
        var copy = self
        copy.ensureUnique()
        copy._s.inlineTextKey = Markdown.frameKeyDigest(key)
        return copy
    }

    var revealCaret: MarkdownRevealCaret? { _s.revealCaret }
    var revealLineCount: Float? { _s.revealLines }
    var revealUnitValue: RevealUnit { _s.revealUnit }
    var isJustified: Bool { _s.justify }
    public var revealDelay: Float { get { _s.revealDelay } set { ensureUnique(); _s.revealDelay = newValue } }
    public var streamingMotionEnabled: Bool { get { _s.streamingMotionEnabled } set { ensureUnique(); _s.streamingMotionEnabled = newValue } }
    var hasStreamingMotion: Bool { isStreaming && streamingMotionEnabled }
    public var isStreaming: Bool { get { _s.isStreaming } set { ensureUnique(); _s.isStreaming = newValue } }
    public var callerBlockKeys: [(offset: Int, key: String)] { get { _s.callerBlockKeys } set { ensureUnique(); _s.callerBlockKeys = newValue } }
    public var highlightsList: [(ranges: [Range<Int>], style: MarkdownHighlight)] { get { _s.highlightsList } set { ensureUnique(); _s.highlightsList = newValue } }
    public var streamKey: StreamSourceKey? { get { _s.streamKey } set { ensureUnique(); _s.streamKey = newValue } }
    internal var linkPolicy: MarkdownLinkPolicy {
        get { _s.linkPolicy }
        set { ensureUnique(); _s.linkPolicy = newValue }
    }
    internal var textLinksWire: MarkdownTextLinks? {
        get { _s.textLinksWire }
        set { ensureUnique(); _s.textLinksWire = newValue }
    }
    public var inputTransform: MarkdownInputTransform? { get { _s.inputTransform } set { ensureUnique(); _s.inputTransform = newValue } }
    public var dialect: MarkdownDialect { get { _s.dialect } set { ensureUnique(); _s.dialect = newValue } }
    public var isAutolinkEnabled: Bool { get { dialect.autolink } set { dialect.autolink = newValue } }
    public var isSelectable: Bool { get { _s.isSelectable } set { ensureUnique(); _s.isSelectable = newValue } }
    public var copySourceMode: Bool { get { _s.copySourceMode } set { ensureUnique(); _s.copySourceMode = newValue } }
    public var tentativeDirection: MarkdownDirection? { get { _s.tentativeDirection } set { ensureUnique(); _s.tentativeDirection = newValue } }
    public var isScrollWide: Bool { get { _s.isScrollWide } set { ensureUnique(); _s.isScrollWide = newValue } }
    public var linkMenu: Bool { get { _s.linkMenu } set { ensureUnique(); _s.linkMenu = newValue } }
    public var wrapCode: Bool { get { _s.wrapCode } set { ensureUnique(); _s.wrapCode = newValue } }
    public var codeWrapFn: (@Sendable (Int, String) -> Bool)? { get { _s.codeWrapFn } set { ensureUnique(); _s.codeWrapFn = newValue } }
    public var wrapAnywhere: Bool { get { _s.wrapAnywhere } set { ensureUnique(); _s.wrapAnywhere = newValue } }
    public var hardBreaks: Bool { get { dialect.hardBreaks } set { dialect.hardBreaks = newValue } }
    public var emojiFn: (@Sendable (String) -> Pixels?)? { get { _s.emojiFn } set { ensureUnique(); _s.emojiFn = newValue } }
    public var areTasksReadOnly: Bool { get { _s.areTasksReadOnly } set { ensureUnique(); _s.areTasksReadOnly = newValue } }
    public var syntaxHighlighter: SyntaxHighlighter { get { _s.syntaxHighlighter } set { ensureUnique(); _s.syntaxHighlighter = newValue } }
    public var linkLookFn: (@Sendable (String) -> (color: Color?, underline: Bool, weight: Float?, hoverColor: Color?)?)? { get { _s.linkLookFn } set { ensureUnique(); _s.linkLookFn = newValue } }
    public var linkPaintFn: (@Sendable (String) -> MarkdownLinkStyle?)? { get { _s.linkPaintFn } set { ensureUnique(); _s.linkPaintFn = newValue } }
    public var linkRingFn: (@Sendable (String) -> (Color, Float)?)? { get { _s.linkRingFn } set { ensureUnique(); _s.linkRingFn = newValue } }
    fileprivate var linkKeys: LinkKeys {
        get { _s.linkKeys }
        set { ensureUnique(); _s.linkKeys = newValue }
    }
    public var linkHelpFn: (@Sendable (String) -> String?)? {
        get { _s.linkHelpFn }
        set {
            ensureUnique()
            _s.linkHelpFn = newValue
            _s.linkKeys.helpSite = nil
        }
    }
    public var linkFaviconFn: (@Sendable (String) -> RGBA8Atlas?)? {
        get { _s.linkFaviconFn }
        set {
            ensureUnique()
            _s.linkFaviconFn = newValue
            _s.linkKeys.faviconSite = nil
        }
    }
    public var codeLinkMatchFn: (@Sendable (String) -> (url: String, color: Color)?)? { get { _s.codeLinkMatchFn } set { ensureUnique(); _s.codeLinkMatchFn = newValue } }
    internal var codeLinkColorValue: Color? { get { _s.codeLinkColorValue } set { ensureUnique(); _s.codeLinkColorValue = newValue } }
    public var imageAltVisible: Bool { get { _s.imageAltVisible } set { ensureUnique(); _s.imageAltVisible = newValue } }
    public var imageResolver: (@Sendable (String) -> CachedImage?)? {
        get { _s.imageResolver }
        set { ensureUnique(); _s.imageResolver = newValue }
    }
    /// How an image without a ready picture is drawn (`Markdown::missing_image`, upstream 21eaf61c6).
    public var missingImageMode: MissingImage { get { _s.missingImage } set { ensureUnique(); _s.missingImage = newValue } }
    /// `Markdown::code_frame_key` (upstream d869c611b).
    public var codeFrameKeyValue: UInt64? { get { _s.codeFrameKeyValue } set { ensureUnique(); _s.codeFrameKeyValue = newValue } }
    /// `Markdown::code_wrap_key` (upstream d869c611b).
    public var codeWrapKeyValue: UInt64? { get { _s.codeWrapKeyValue } set { ensureUnique(); _s.codeWrapKeyValue = newValue } }
    /// `Markdown::diagram_frame_key` (upstream d869c611b).
    var rootKey: String? {
        get { _s.rootKey }
        set { ensureUnique(); _s.rootKey = newValue }
    }
    var rendererOverrides: MarkdownRenderers? {
        get { _s.rendererOverrides }
        set { ensureUnique(); _s.rendererOverrides = newValue }
    }
    public var diagramFrameKeyValue: UInt64? { get { _s.diagramFrameKeyValue } set { ensureUnique(); _s.diagramFrameKeyValue = newValue } }

    /// A stable-in-process 64-bit digest of a frame key (upstream `syntax::hash_of`).
    static func frameKeyDigest<K: Hashable>(_ key: K) -> UInt64 {
        var h = Hasher()
        h.combine(key)
        return UInt64(bitPattern: Int64(h.finalize()))
    }

    public init(_ source: String) {
        self._s = Storage(source)
    }

    public func style(_ style: MarkdownStyle) -> Markdown { var c = self; c.customStyle = style; return c }
    /// Justify completed prose with total-fit breaking. Streaming keeps its open paragraph greedy.
    public func justify(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.ensureUnique()
        copy._s.justify = enabled
        return copy
    }
    /// Clip just the last paragraph. A fractional line fades out at the lower edge.
    public func revealLines(_ count: Float?) -> Self {
        var copy = self
        copy.ensureUnique()
        copy._s.revealLines = count.flatMap { $0.isFinite ? max(0, $0) : nil }
        return copy
    }
    public func revealUnit(_ unit: RevealUnit) -> Self {
        var copy = self
        copy.ensureUnique()
        copy._s.revealUnit = unit
        return copy
    }
    public func revealGraphemes(_ fade: Float) -> Self {
        reveal(fade).revealUnit(.grapheme)
    }
    public func revealCaretInto(_ output: Live<SIMD4<Float>>) -> Self {
        var copy = self
        copy.ensureUnique()
        copy._s.revealCaret = .vector(output)
        return copy
    }
    public func revealCaretInto(_ output: Live<MotionRect>) -> Self {
        var copy = self
        copy.ensureUnique()
        copy._s.revealCaret = .rect(output)
        return copy
    }
    public func reveal(_ seconds: Float) -> Markdown { var c = self; c.revealDelay = max(0, seconds); return c }
    /// Disable implicit reveal and growth animations while retaining open-tail parsing and caching.
    public func streamingMotion(_ on: Bool) -> Markdown { var c = self; c.streamingMotionEnabled = on; return c }
    public func streaming(_ on: Bool = true) -> Markdown { var c = self; c.isStreaming = on; return c }
    public func blockKeys(_ keys: [(offset: Int, key: String)]) -> Markdown { var c = self; c.callerBlockKeys = keys; return c }
    public func highlights(_ items: [(ranges: [Range<Int>], style: MarkdownHighlight)]) -> Markdown { var c = self; c.highlightsList.append(contentsOf: items); return c }
    public func highlight(_ range: Range<Int>, _ style: MarkdownHighlight = .match()) -> Markdown { var c = self; c.highlightsList.append(([range], style)); return c }
    public func highlight(_ ranges: [Range<Int>], _ style: MarkdownHighlight = .match()) -> Markdown { var c = self; c.highlightsList.append((ranges, style)); return c }
    public func autolink(_ on: Bool) -> Markdown { var c = self; c.isAutolinkEnabled = on; return c }
    public func selectable(_ on: Bool = true) -> Markdown { var c = self; c.isSelectable = on; return c }
    public func copySource(_ on: Bool = true) -> Markdown { var c = self; c.copySourceMode = on; return c }
    public func dirTentative(_ dir: MarkdownDirection?) -> Markdown { var c = self; c.tentativeDirection = dir; return c }
    public func scrollWide(_ on: Bool = true) -> Markdown { var c = self; c.isScrollWide = on; return c }
    public func linkMenu(_ on: Bool) -> Markdown { var c = self; c.linkMenu = on; return c }
    public func wrapCode(_ on: Bool = true) -> Markdown { var c = self; c.wrapCode = on; return c }
    public func codeWrap(_ fn: @escaping @Sendable (Int, String) -> Bool) -> Markdown { var c = self; c.codeWrapFn = fn; return c }
    public func wrapAnywhere(_ on: Bool = true) -> Markdown { var c = self; c.wrapAnywhere = on; return c }
    public func hardBreaks(_ on: Bool = true) -> Markdown { var c = self; c.hardBreaks = on; return c }
    public func emoji(_ fn: @escaping @Sendable (String) -> Pixels?) -> Markdown { var c = self; c.emojiFn = fn; return c }
    public func tasksReadOnly(_ on: Bool = true) -> Markdown { var c = self; c.areTasksReadOnly = on; return c }
    public func highlight(
        file: StaticString = #fileID, line: UInt = #line, column: UInt = #column,
        _ fn: @escaping @Sendable (String?, String) -> [SyntaxHighlight]
    ) -> Markdown {
        highlighter(SyntaxHighlighter(file: file, line: line, column: column, fn))
    }
    public func highlighter(_ hl: SyntaxHighlighter) -> Markdown { var c = self; c.syntaxHighlighter = hl; return c }
    public func codeLink(match: @escaping @Sendable (String) -> String?, color: Color) -> Markdown {
        var c = self
        c.codeLinkMatchFn = { code in match(code).map { ($0, color) } }
        c.codeLinkColorValue = color
        return c
    }
    public func linkStyle(_ fn: @escaping @Sendable (String) -> (color: Color?, underline: Bool, weight: Float?, hoverColor: Color?)?) -> Markdown {
        var c = self; c.linkLookFn = fn; c.linkPaintFn = nil; return c
    }
    public func linkStyle(_ fn: @escaping @Sendable (String) -> MarkdownLinkStyle?) -> Markdown {
        var c = self; c.linkPaintFn = fn; c.linkLookFn = nil; return c
    }
    /// Supplies a resting span and hover paint. The span's text is ignored.
    public func linkStyle(_ fn: @escaping @Sendable (String) -> (TextSpan, LinkPaint)?) -> Markdown {
        linkStyle { url -> MarkdownLinkStyle? in
            fn(url).map { MarkdownLinkStyle(span: $0.0, hover: $0.1) }
        }
    }
    public func linkRing(_ fn: @escaping @Sendable (String) -> (Color, Float)?) -> Markdown {
        var c = self; c.linkRingFn = fn; return c
    }
    public func linkHelp(
        file: String = #fileID, line: Int = #line, column: Int = #column,
        _ fn: @escaping @Sendable (String) -> String?
    ) -> Markdown {
        var c = self
        c.linkHelpFn = fn
        c._s.linkKeys.helpSite = MarkdownLinkSites.digest(file, line, column)
        return c
    }
    public func linkFavicon(
        file: String = #fileID, line: Int = #line, column: Int = #column,
        _ fn: @escaping @Sendable (String) -> RGBA8Atlas?
    ) -> Markdown {
        var c = self
        c.linkFaviconFn = fn
        c._s.linkKeys.faviconSite = MarkdownLinkSites.digest(file, line, column)
        return c
    }
    /// Resolve image sources with an application-owned image cache. The resolver
    /// is called during view construction. A pending or failed decode uses the
    /// selected missing-image mode until the cache wakes the application.
    public func images(_ resolve: @escaping @Sendable (String) -> CachedImage?) -> Markdown {
        var copy = self
        copy.imageResolver = resolve
        return copy
    }

    public func images(_ showAlt: Bool = true) -> Markdown {
        var c = self; c.imageAltVisible = showAlt; return c
    }
    /// How an image without a ready picture is drawn ([`MissingImage.glyph`] by default).
    ///
    /// Pass `.altText` when the app deliberately skips loading images and wants only the alt
    /// text without a broken-image glyph or zoom-in cursor, or `.hidden` to omit missing images
    /// altogether (`Markdown::missing_image`, upstream 21eaf61c6).
    public func missingImage(_ mode: MissingImage) -> Markdown {
        var c = self; c.missingImageMode = mode; return c
    }
    /// Cache key for `diagramFrame`: pass everything the frame closure captures beyond
    /// `MarkdownDiagramFrameContext` itself (palette, lightbox hidden id, etc.) so settled
    /// diagrams stay memoised across streaming tokens and rebuild only when the key changes
    /// (`Markdown::diagram_frame_key`, upstream d869c611b).
    public func diagramFrameKey<K: Hashable>(_ key: K) -> Markdown {
        var c = self; c.diagramFrameKeyValue = Self.frameKeyDigest(key); return c
    }
    /// Cache key for `codeFrame`: pass everything the frame closure captures beyond
    /// `MarkdownCodeFrameContext` itself (palette, active copy ticks, wrap default, device scale)
    /// so settled code blocks stay memoised across streaming tokens and rebuild only when the key
    /// changes (`Markdown::code_frame_key`, upstream d869c611b).
    public func codeFrameKey<K: Hashable>(_ key: K) -> Markdown {
        var c = self; c.codeFrameKeyValue = Self.frameKeyDigest(key); return c
    }
    /// Cache key for `codeWrap`: pass a digest of any per-block wrap overrides so settled code
    /// blocks stay memoised while no override changes (`Markdown::code_wrap_key`, upstream d869c611b).
    public func codeWrapKey<K: Hashable>(_ key: K) -> Markdown {
        var c = self; c.codeWrapKeyValue = Self.frameKeyDigest(key); return c
    }

    /// Include all values captured by `onLink` to reuse settled blocks containing links.
    public func onLinkKey<K: Hashable>(_ key: K) -> Self {
        var c = self; c.linkKeys.press = Self.frameKeyDigest(key); return c
    }
    /// Include all values captured by `onLinkSecondary` to reuse settled blocks containing links.
    public func onLinkSecondaryKey<K: Hashable>(_ key: K) -> Self {
        var c = self; c.linkKeys.secondary = Self.frameKeyDigest(key); return c
    }
    /// Include all values captured by `onLinkHover` to reuse settled blocks containing links.
    public func onLinkHoverKey<K: Hashable>(_ key: K) -> Self {
        var c = self; c.linkKeys.hover = Self.frameKeyDigest(key); return c
    }
    /// Include all values captured by `linkHelp` to reuse settled blocks containing links.
    public func linkHelpKey<K: Hashable>(_ key: K) -> Self {
        var c = self; c.linkKeys.help = Self.frameKeyDigest(key); return c
    }
    /// Include all values captured by `linkFavicon` to reuse settled blocks containing links.
    public func linkFaviconKey<K: Hashable>(_ key: K) -> Self {
        var c = self; c.linkKeys.favicon = Self.frameKeyDigest(key); return c
    }

    // State-bound view elevation helpers
    public func view<State>(for _: State.Type = State.self) -> MarkdownView<State> {
        MarkdownView<State>(config: self)
    }

    public func onLink<State>(
        file: String = #fileID, line: Int = #line, column: Int = #column,
        _ fn: @escaping @Sendable (inout State, String, inout Tx) -> Void
    ) -> MarkdownView<State> {
        MarkdownView<State>(config: self).onLink(file: file, line: line, column: column, fn)
    }
    /// Bind a noncapturing Swift function without a dependency key.
    @_disfavoredOverload
    public func onLink<State>(
        pure fn: @escaping @convention(thin) @Sendable (inout State, String, inout Tx) -> Void
    ) -> MarkdownView<State> {
        MarkdownView<State>(config: self).onLink(pure: fn)
    }
    public func onLinkSecondary<State>(
        file: String = #fileID, line: Int = #line, column: Int = #column,
        _ fn: @escaping @Sendable (inout State, String, inout Tx) -> Void
    ) -> MarkdownView<State> {
        MarkdownView<State>(config: self).onLinkSecondary(file: file, line: line, column: column, fn)
    }
    public func onLinkSecondary<State>(
        file: String = #fileID, line: Int = #line, column: Int = #column,
        _ fn: @escaping @Sendable (inout State, String, PointerPress, inout Tx) -> Void
    ) -> MarkdownView<State> {
        MarkdownView<State>(config: self).onLinkSecondary(file: file, line: line, column: column, fn)
    }
    /// Bind a noncapturing Swift function without a dependency key.
    @_disfavoredOverload
    public func onLinkSecondary<State>(
        pure fn: @escaping @convention(thin) @Sendable (inout State, String, PointerPress, inout Tx) -> Void
    ) -> MarkdownView<State> {
        MarkdownView<State>(config: self).onLinkSecondary(pure: fn)
    }
    public func onLinkHover<State>(
        file: String = #fileID, line: Int = #line, column: Int = #column,
        _ fn: @escaping @Sendable (inout State, String?, [Float]?, inout Tx) -> Void
    ) -> MarkdownView<State> {
        MarkdownView<State>(config: self).onLinkHover(file: file, line: line, column: column, fn)
    }
    /// Bind a noncapturing Swift function without a dependency key.
    @_disfavoredOverload
    public func onLinkHover<State>(
        pure fn: @escaping @convention(thin) @Sendable (inout State, String?, [Float]?, inout Tx) -> Void
    ) -> MarkdownView<State> {
        MarkdownView<State>(config: self).onLinkHover(pure: fn)
    }
    /// Receive the block key, checkbox byte offset and next checked state.
    public func onTask<State>(_ fn: @escaping @Sendable (inout State, String, Int, Bool) -> Void) -> MarkdownView<State> {
        view(for: State.self).onTask(fn)
    }
    public func onTask<State>(_ fn: @escaping @Sendable (inout State, String, Int, Bool, inout Tx) -> Void) -> MarkdownView<State> {
        onTaskTx(fn)
    }
    /// Receive the press transaction along with the task change.
    public func onTaskTx<State>(_ fn: @escaping @Sendable (inout State, String, Int, Bool, inout Tx) -> Void) -> MarkdownView<State> {
        view(for: State.self).onTaskTx(fn)
    }
    public func diagramFrame<State>(_ fn: @escaping @Sendable (El<State>, MarkdownDiagramFrameContext) -> El<State>) -> MarkdownView<State> {
        MarkdownView<State>(config: self).diagramFrame(fn)
    }
    public func codeFrame<State>(_ fn: @escaping @Sendable (El<State>, MarkdownCodeFrameContext) -> El<State>) -> MarkdownView<State> {
        MarkdownView<State>(config: self).codeFrame(fn)
    }
    public func diffFrame<State>(_ fn: @escaping @Sendable (El<State>, MarkdownDiffFrameContext) -> El<State>) -> MarkdownView<State> {
        MarkdownView<State>(config: self).diffFrame(fn)
    }
    public func quoteFrame<State>(_ fn: @escaping @Sendable (El<State>, MarkdownQuoteFrameContext) -> El<State>) -> MarkdownView<State> {
        MarkdownView<State>(config: self).quoteFrame(fn)
    }
    public func imageFrame<State>(_ fn: @escaping @Sendable (El<State>, MarkdownImageFrameContext) -> El<State>) -> MarkdownView<State> {
        MarkdownView<State>(config: self).imageFrame(fn)
    }

    /// Places `child` (such as a chat timestamp or read receipt) at the trailing edge of the
    /// document's last paragraph line when it fits with at least `gap` points between them, or on
    /// a trailing-aligned row below otherwise (`Markdown::trailing_on_last_line`, `#3011`).
    public func trailingOnLastLine<State>(_ gap: Float, _ child: El<State>) -> MarkdownView<State> {
        MarkdownView<State>(config: self).trailingOnLastLine(gap, child)
    }

    /// Labeled convenience overload for `trailingOnLastLine(_:_:)`.
    public func trailingOnLastLine<State>(gap: Float, _ child: El<State>) -> MarkdownView<State> {
        trailingOnLastLine(gap, child)
    }

    // Pure document operations (no State needed)
    public func document() -> MarkdownParsedDoc {
        let cache = isStreaming ? MarkdownDocCache.sharedStream : MarkdownDocCache.shared
        return cache.cachedWithMeta(source, dialect: dialect, streaming: isStreaming, transform: inputTransform, streamKey: streamKey).doc
    }

    public func blocks() -> [MarkdownDocBlock] {
        document().blocks
    }

    public func plainText() -> String {
        MarkdownPlain.render(document())
    }

    public func find(_ query: String, caseSensitivity: MarkdownCase = .insensitive) -> [Range<Int>] {
        let doc = MarkdownDocCache.shared.cachedWithMeta(source, dialect: dialect, streaming: false, transform: inputTransform, streamKey: streamKey).doc
        return MarkdownFind.findBounds(in: source, doc: doc, query: query, caseSensitivity: caseSensitivity)
    }

    public func findRanges(_ query: String, caseSensitivity: MarkdownCase = .insensitive) -> [[Range<Int>]] {
        let doc = MarkdownDocCache.shared.cachedWithMeta(source, dialect: dialect, streaming: false, transform: inputTransform, streamKey: streamKey).doc
        return MarkdownFind.findAll(in: source, doc: doc, query: query, caseSensitivity: caseSensitivity)
    }

    public static func highlightKey(_ index: Int) -> String {
        "h\(index)"
    }

    /// Resolves the raw Markdown source copied for `selection` when `Markdown.copySource(true)`
    /// is active (`crates/rune-kit/src/markdown/render/source_copy.rs`, #2378).
    public static func sourceCopy(
        source: String,
        blockStarts: [Int],
        blockKeys: [String],
        selection: TextSelection
    ) -> String? {
        sourceCopy(source: source, blockStarts: blockStarts, blockKeys: blockKeys,
                   chunked: false, selection: selection)
    }

    internal static func sourceCopy(
        source: String, blockStarts: [Int], blockKeys: [String], chunked: Bool, selection: TextSelection
    ) -> String? {
        var byKey: [String: Int] = [:]
        for (index, key) in blockKeys.enumerated() where !key.isEmpty && byKey[key] == nil {
            byKey[key] = index
        }
        func blockMatch(for path: String) -> (index: Int, rest: Substring)? {
            // Caller keys may include slashes. Prefer the earliest matching path
            // component and then the longest key, including Rune's keyed "@" paths.
            if chunked {
                var rest = path[...]
                // Selection paths may include the group owner before the generated components.
                while !rest.isEmpty {
                    let (group, afterGroup) = splitFirst(rest)
                    let (leaf, afterLeaf) = splitFirst(afterGroup)
                    let (block, afterBlock) = splitFirst(afterLeaf)
                    if let g = parsePrefixedIndex(group, prefix: "g"),
                       let c = parsePrefixedIndex(leaf, prefix: "c"),
                       let i = parsePrefixedIndex(block, prefix: "b"), i < blockStarts.count,
                       i / MarkdownChunkIndex.groupBlocks == g,
                       (i % MarkdownChunkIndex.groupBlocks) / MarkdownChunkIndex.leafSize == c {
                        return (i, afterBlock)
                    }
                    rest = afterGroup
                }
                return nil
            }
            var start = path.startIndex
            while start < path.endIndex {
                var end = path.endIndex
                while start < end {
                    let candidate = path[start..<end]
                    let idx: Int? = byKey[String(candidate)] ?? (candidate.first == "@" ? byKey[String(candidate.dropFirst())] : nil)
                    if let idx {
                        let rest: Substring
                        if end == path.endIndex {
                            rest = ""
                        } else if path[end] == "/" {
                            rest = path[path.index(after: end)...]
                        } else {
                            rest = path[end...]
                        }
                        return (idx, rest)
                    }
                    guard let slash = candidate.lastIndex(of: "/") else { break }
                    end = slash
                }
                guard let next = path[start...].firstIndex(of: "/") else { break }
                start = path.index(after: next)
            }
            return nil
        }
        func blockIndex(for path: String) -> Int? {
            blockMatch(for: path)?.index
        }
        func stripAt(_ seg: Substring) -> Substring {
            seg.first == "@" ? seg.dropFirst() : seg
        }
        func parsePrefixedIndex(_ seg: Substring, prefix ch: Character) -> Int? {
            let clean = stripAt(seg)
            guard clean.first == ch, let i = Int(clean.dropFirst()), i >= 0 else { return nil }
            return i
        }
        func splitFirst(_ rest: Substring) -> (head: Substring, tail: Substring) {
            guard let slash = rest.firstIndex(of: "/") else { return (rest, "") }
            return (rest[..<slash], rest[rest.index(after: slash)...])
        }
        func trimEndWhitespace(_ s: String) -> String {
            var scalars = s.unicodeScalars
            while let lastScalar = scalars.last, lastScalar.properties.isWhitespace {
                scalars.removeLast()
            }
            return String(scalars)
        }

        // Source tree for list/quote item-subset slicing (`render/source_copy.rs`).
        enum SrcNode {
            case list([SrcItem])
            case quote([SrcNode])
            case leaf
        }
        struct SrcItem {
            var range: Range<Int>
            var children: [SrcNode]
        }

        func parseBlockTree(_ blockSrc: String) -> [SrcNode] {
            struct Line { var content: Range<Int>; var end: Int }
            let bytes = Array(blockSrc.utf8)
            var lines: [Line] = []
            var s = 0
            var idx = 0
            while idx < bytes.count {
                if bytes[idx] == 0x0A {
                    let cEnd = (idx > s && bytes[idx - 1] == 0x0D) ? (idx - 1) : idx
                    lines.append(Line(content: s..<cEnd, end: idx + 1))
                    s = idx + 1
                }
                idx += 1
            }
            if s < bytes.count {
                let cEnd = (bytes[bytes.count - 1] == 0x0D) ? (bytes.count - 1) : bytes.count
                lines.append(Line(content: s..<cEnd, end: bytes.count))
            }

            func indentW(_ str: String) -> Int {
                var w = 0
                for c in str {
                    if c == " " { w += 1 } else if c == "\t" { w += 4 - (w % 4) } else { break }
                }
                return w
            }
            func stripIndentCols(_ str: String, target: Int) -> Int {
                var cols = 0; var b = 0
                for sc in str.unicodeScalars {
                    if cols >= target { break }
                    if sc == " " { cols += 1; b += 1 }
                    else if sc == "\t" { cols += 4 - (cols % 4); b += 1 }
                    else { break }
                }
                return b
            }
            func parseMarker(_ raw: String) -> (indent: Int, ordered: Bool, marker: Character, contentIndent: Int, offset: Int)? {
                let ind = indentW(raw)
                let trimmed = raw.drop(while: { $0 == " " || $0 == "\t" })
                let leadB = raw.utf8.count - String(trimmed).utf8.count
                if let first = trimmed.first, (first == "-" || first == "*" || first == "+") {
                    let after = trimmed.dropFirst()
                    if after.isEmpty || after.first == " " || after.first == "\t" {
                        let sp = after.first != nil ? 1 : 0
                        return (ind, false, first, ind + 1 + sp, leadB + 1 + sp)
                    }
                }
                let digits = trimmed.prefix(while: { $0.isASCII && $0.isNumber })
                if !digits.isEmpty && digits.count <= 9, UInt64(digits) != nil {
                    let afterD = trimmed.dropFirst(digits.count)
                    if let delim = afterD.first, delim == "." || delim == ")" {
                        let afterDelim = afterD.dropFirst()
                        if afterDelim.isEmpty || afterDelim.first == " " || afterDelim.first == "\t" {
                            let sp = afterDelim.first != nil ? 1 : 0
                            return (ind, true, delim, ind + digits.count + 1 + sp, leadB + digits.count + 1 + sp)
                        }
                    }
                }
                return nil
            }
            func isFence(_ raw: String) -> (Character, Int)? {
                let stripped = raw.drop(while: { $0 == " " })
                guard raw.count - stripped.count <= 3, let f = stripped.first, f == "`" || f == "~" else { return nil }
                let n = stripped.prefix(while: { $0 == f }).count
                guard n >= 3 else { return nil }
                let info = String(stripped.dropFirst(n)).trimmingCharacters(in: .whitespaces)
                if f == "`" && info.contains("`") { return nil }
                return (f, n)
            }
            func isCloser(_ raw: String, ch: Character, minLen: Int) -> Bool {
                let stripped = raw.drop(while: { $0 == " " })
                guard raw.count - stripped.count <= 3 else { return false }
                let n = stripped.prefix(while: { $0 == ch }).count
                return n >= minLen && stripped.dropFirst(n).allSatisfy(\.isWhitespace)
            }
            func isRule(_ trimmed: String) -> Bool {
                let compact = trimmed.filter { !$0.isWhitespace }
                guard compact.count >= 3, let f = compact.first else { return false }
                return (f == "-" || f == "*" || f == "_") && compact.allSatisfy { $0 == f }
            }
            func parseNodes(_ slice: [Line]) -> [SrcNode] {
                var nodes: [SrcNode] = []
                var i = 0
                while i < slice.count {
                    let raw = utf8Slice(blockSrc, range: slice[i].content) ?? ""
                    let trimmed = raw.trimmingCharacters(in: .whitespaces)
                    if trimmed.isEmpty { i += 1; continue }
                    if let fence = isFence(raw) {
                        var j = i + 1
                        while j < slice.count {
                            let lr = utf8Slice(blockSrc, range: slice[j].content) ?? ""
                            j += 1
                            if isCloser(lr, ch: fence.0, minLen: fence.1) { break }
                        }
                        nodes.append(.leaf)
                        i = j
                        continue
                    }
                    if isRule(trimmed) {
                        nodes.append(.leaf)
                        i += 1
                        continue
                    }
                    if trimmed.hasPrefix("#"), indentW(raw) < 4 {
                        nodes.append(.leaf)
                        i += 1
                        continue
                    }
                    if trimmed.hasPrefix(">"), indentW(raw) < 4 {
                        var inner: [Line] = []
                        var j = i
                        while j < slice.count {
                            let lr = utf8Slice(blockSrc, range: slice[j].content) ?? ""
                            let lt = lr.drop(while: { $0 == " " })
                            if lt.hasPrefix(">") {
                                let lead = lr.utf8.count - String(lt).utf8.count
                                var drop = lead + 1
                                if lt.dropFirst().first == " " { drop += 1 }
                                let cs = min(slice[j].content.upperBound, slice[j].content.lowerBound + drop)
                                inner.append(Line(content: cs..<slice[j].content.upperBound, end: slice[j].end))
                                j += 1
                            } else if lr.trimmingCharacters(in: .whitespaces).isEmpty {
                                break
                            } else if !inner.isEmpty && isFence(lr) == nil && !isRule(lr.trimmingCharacters(in: .whitespaces)) && parseMarker(lr) == nil {
                                inner.append(slice[j])
                                j += 1
                            } else {
                                break
                            }
                        }
                        nodes.append(.quote(parseNodes(inner)))
                        i = j
                        continue
                    }
                    if let firstM = parseMarker(raw) {
                        var rawItems: [(start: Int, end: Int, lines: [Line])] = []
                        var j = i
                        while j < slice.count {
                            let lr = utf8Slice(blockSrc, range: slice[j].content) ?? ""
                            if lr.trimmingCharacters(in: .whitespaces).isEmpty {
                                var peek = j + 1
                                while peek < slice.count && (utf8Slice(blockSrc, range: slice[peek].content) ?? "").trimmingCharacters(in: .whitespaces).isEmpty {
                                    peek += 1
                                }
                                if peek < slice.count {
                                    let ps = utf8Slice(blockSrc, range: slice[peek].content) ?? ""
                                    if let pm = parseMarker(ps), pm.ordered == firstM.ordered, pm.marker == firstM.marker, pm.indent <= firstM.contentIndent {
                                        if !rawItems.isEmpty {
                                            rawItems[rawItems.count - 1].end = slice[peek - 1].end
                                        }
                                        j = peek
                                        continue
                                    }
                                    if indentW(ps) >= firstM.contentIndent, !rawItems.isEmpty {
                                        rawItems[rawItems.count - 1].lines.append(slice[j])
                                        rawItems[rawItems.count - 1].end = slice[j].end
                                        j += 1
                                        continue
                                    }
                                }
                                break
                            }
                            if let m = parseMarker(lr), m.ordered == firstM.ordered, m.marker == firstM.marker, m.indent < firstM.contentIndent {
                                var lineStart = slice[j].content.lowerBound
                                while lineStart > 0 && bytes[lineStart - 1] != 0x0A { lineStart -= 1 }
                                let cs = min(slice[j].content.lowerBound + m.offset, slice[j].content.upperBound)
                                let itemLine = Line(content: cs..<slice[j].content.upperBound, end: slice[j].end)
                                rawItems.append((start: lineStart, end: slice[j].end, lines: [itemLine]))
                                j += 1
                            } else if !rawItems.isEmpty {
                                let ind = indentW(lr)
                                if ind >= firstM.contentIndent {
                                    let stripped = stripIndentCols(lr, target: firstM.contentIndent)
                                    let cs = min(slice[j].content.lowerBound + stripped, slice[j].content.upperBound)
                                    rawItems[rawItems.count - 1].lines.append(Line(content: cs..<slice[j].content.upperBound, end: slice[j].end))
                                    rawItems[rawItems.count - 1].end = slice[j].end
                                    j += 1
                                } else if isFence(lr) == nil && !isRule(lr.trimmingCharacters(in: .whitespaces)) && parseMarker(lr) == nil && !lr.trimmingCharacters(in: .whitespaces).hasPrefix(">") && !lr.trimmingCharacters(in: .whitespaces).hasPrefix("#") {
                                    rawItems[rawItems.count - 1].lines.append(slice[j])
                                    rawItems[rawItems.count - 1].end = slice[j].end
                                    j += 1
                                } else {
                                    break
                                }
                            } else {
                                break
                            }
                        }
                        let items = rawItems.map { SrcItem(range: $0.start..<$0.end, children: parseNodes($0.lines)) }
                        nodes.append(.list(items))
                        i = j
                        continue
                    }
                    // Paragraph / table / leaf
                    var j = i + 1
                    while j < slice.count {
                        let nr = utf8Slice(blockSrc, range: slice[j].content) ?? ""
                        let nt = nr.trimmingCharacters(in: .whitespaces)
                        if nt.isEmpty || isFence(nr) != nil || isRule(nt) || nt.hasPrefix(">") || nt.hasPrefix("#") || parseMarker(nr) != nil {
                            break
                        }
                        j += 1
                    }
                    nodes.append(.leaf)
                    i = j
                }
                return nodes
            }
            return parseNodes(lines)
        }

        func sliceWithinNode(
            _ blockSrc: String,
            node: SrcNode,
            blockTexts: [(text: SelectedText, rest: Substring)]
        ) -> String? {
            let selectedTexts = blockTexts.filter { !$0.text.range.isEmpty }
            switch node {
            case .leaf:
                return nil
            case .quote(let children):
                var touchedIdx: Int? = nil
                var childTexts: [(text: SelectedText, rest: Substring)] = []
                for entry in blockTexts {
                    let (seg0, after0) = splitFirst(entry.rest)
                    guard seg0 == "#1" else {
                        if !entry.text.range.isEmpty { return nil }
                        continue
                    }
                    let (seg1, after1) = splitFirst(after0)
                    guard let bIdx = parsePrefixedIndex(seg1, prefix: "b") else {
                        if !entry.text.range.isEmpty { return nil }
                        continue
                    }
                    if !entry.text.range.isEmpty {
                        if let prev = touchedIdx, prev != bIdx { return nil }
                        touchedIdx = bIdx
                    }
                    childTexts.append((entry.text, after1))
                }
                guard let idx = touchedIdx, idx < children.count else { return nil }
                let filtered = blockTexts.compactMap { entry -> (SelectedText, Substring)? in
                    let (seg0, after0) = splitFirst(entry.rest)
                    guard seg0 == "#1" else { return nil }
                    let (seg1, after1) = splitFirst(after0)
                    guard parsePrefixedIndex(seg1, prefix: "b") == idx else { return nil }
                    return (entry.text, after1)
                }
                return sliceWithinNode(blockSrc, node: children[idx], blockTexts: filtered)
            case .list(let items):
                var touchedRange: (Int, Int)? = nil
                for entry in selectedTexts {
                    let (seg0, _) = splitFirst(entry.rest)
                    guard let idx = parsePrefixedIndex(seg0, prefix: "i") else { return nil }
                    if let cur = touchedRange {
                        touchedRange = (min(cur.0, idx), max(cur.1, idx))
                    } else {
                        touchedRange = (idx, idx)
                    }
                }
                guard let (firstItem, lastItem) = touchedRange, lastItem < items.count else { return nil }
                let allTouchedWhole = blockTexts.filter { entry in
                    let (seg0, _) = splitFirst(entry.rest)
                    guard let idx = parsePrefixedIndex(seg0, prefix: "i") else { return false }
                    return idx >= firstItem && idx <= lastItem
                }.allSatisfy { $0.text.whole || $0.text.len == 0 }
                if allTouchedWhole {
                    let start = items[firstItem].range.lowerBound
                    var end = items[lastItem].range.upperBound
                    if lastItem + 1 < items.count {
                        end = min(end, items[lastItem + 1].range.lowerBound)
                    }
                    guard let slice = utf8Slice(blockSrc, range: start..<end) else { return nil }
                    return trimEndWhitespace(slice)
                }
                if firstItem == lastItem {
                    var childIdx: Int? = nil
                    for entry in selectedTexts {
                        let (seg0, after0) = splitFirst(entry.rest)
                        guard parsePrefixedIndex(seg0, prefix: "i") == firstItem else { return nil }
                        let (seg1, after1) = splitFirst(after0)
                        guard seg1 == "#1" else { return nil }
                        let (seg2, _) = splitFirst(after1)
                        guard let bIdx = parsePrefixedIndex(seg2, prefix: "b") else { return nil }
                        if let prev = childIdx, prev != bIdx { return nil }
                        childIdx = bIdx
                    }
                    guard let idx = childIdx, idx < items[firstItem].children.count else { return nil }
                    let filtered = blockTexts.compactMap { entry -> (SelectedText, Substring)? in
                        let (seg0, after0) = splitFirst(entry.rest)
                        guard parsePrefixedIndex(seg0, prefix: "i") == firstItem else { return nil }
                        let (seg1, after1) = splitFirst(after0)
                        guard seg1 == "#1" else { return nil }
                        let (seg2, after2) = splitFirst(after1)
                        guard parsePrefixedIndex(seg2, prefix: "b") == idx else { return nil }
                        return (entry.text, after2)
                    }
                    return sliceWithinNode(blockSrc, node: items[firstItem].children[idx], blockTexts: filtered)
                }
                return nil
            }
        }

        var touched: (first: Int, last: Int)? = nil
        for t in selection.texts where !t.range.isEmpty {
            guard let b = blockIndex(for: t.path) else { continue }
            if let cur = touched {
                touched = (min(cur.first, b), max(cur.last, b))
            } else {
                touched = (b, b)
            }
        }
        guard let (first, last) = touched else { return nil }
        if first == last {
            let matchedTexts: [(text: SelectedText, rest: Substring)] = selection.texts.compactMap { t in
                guard let m = blockMatch(for: t.path), m.index == first else { return nil }
                return (t, m.rest)
            }
            if !matchedTexts.allSatisfy({ $0.text.whole || $0.text.len == 0 }) {
                let inList = matchedTexts.contains { entry in
                    !entry.text.range.isEmpty
                        && entry.rest.split(separator: "/").contains { parsePrefixedIndex($0, prefix: "i") != nil }
                }
                guard inList, first < blockStarts.count else { return nil }
                let startByte = blockStarts[first]
                let endByte = (first + 1 < blockStarts.count) ? blockStarts[first + 1] : source.utf8.count
                guard let blockSrc = utf8Slice(source, range: startByte..<endByte) else { return nil }
                let tree = parseBlockTree(blockSrc)
                guard let root = tree.first else { return nil }
                return sliceWithinNode(blockSrc, node: root, blockTexts: matchedTexts)
            }
        }
        if (first == 0 && last + 1 >= blockStarts.count)
            || selection.texts.allSatisfy({ $0.whole || $0.len == 0 }) {
            return source
        }
        guard first < blockStarts.count else { return nil }
        let startByte = blockStarts[first]
        let endByte = (last + 1 < blockStarts.count) ? blockStarts[last + 1] : source.utf8.count
        guard let slice = utf8Slice(source, range: startByte..<endByte) else { return nil }
        return trimEndWhitespace(slice)
    }

    public func build<State>(_ kit: Kit) -> El<State> {
        MarkdownView<State>(config: self).build(kit)
    }

    public func render<State>(_ style: MarkdownStyle) -> El<State> {
        MarkdownView<State>(config: self).render(style)
    }
}

/// Inline code uses a pair of narrow spaces on each side. For wide
/// padding, expand the spaces' advances without increasing line height.
private struct MarkdownPadStyles {
    struct Value {
        let size: Float?
        let tracking: Float?
    }
    private struct Key: Hashable {
        let font: TextStyle
        let pad: Float
        let epoch: UInt64
    }
    private var values: [Key: Value] = [:]
    private static let probe = String(repeating: MarkdownInline.pad, count: 64)

    static func style(font: TextStyle, pad: Float) -> Value {
        let reset: Float? = font.tracking == 0 ? nil : 0
        guard pad.isFinite, pad > 0, font.size.isFinite, font.size > 0 else {
            return Value(size: 0, tracking: reset)
        }
        let key = Key(font: font, pad: pad, epoch: Rune.fontEpoch())
        let slot = runtimeSlot(Self.init, rest: { cache, _ in
            cache.values.removeAll(keepingCapacity: cache.values.capacity <= 32)
        })
        if let hit = slot.withValue({ $0.values[key] }) { return hit }
        var probeStyle = font.tracking(0)
        probeStyle.spanStyles = []
        func wide(_ size: Float) -> Float {
            probeStyle.size = size
            let width = TextMeasure.measure(probe, style: probeStyle).x / 64
            return width.isFinite ? max(0, width) : 0
        }
        let base = wide(font.size)
        func bodySize() -> Value {
            let extra = (pad - base) * 0.5
            return Value(size: nil, tracking: extra == 0 ? reset : extra)
        }
        let value: Value
        if pad >= base {
            value = bodySize()
        } else {
            // Optical sizing can change space width nonlinearly. Measure
            // again at the first estimate before committing the smaller size.
            let estimate = min(font.size, font.size * pad / max(0.1, base))
            let size = min(font.size, estimate * pad / max(0.1, wide(estimate)))
            value = size >= font.size ? bodySize() : Value(size: size, tracking: reset)
        }
        slot.withValue { cache in
            if cache.values.count >= 64 { cache.values.removeAll(keepingCapacity: true) }
            cache.values[key] = value
        }
        return value
    }
}

/// Stateful interactive `MarkdownView<State>` holding link, task, and frame callbacks (`rune_kit::markdown::Markdown`).
public struct MarkdownView<State>: Sendable {
    private final class Handlers: @unchecked Sendable {
        var inlineTextHandler: InlineTextHandler<State>?
        var inlineTextID: UInt64 = 0
        var pureInlineText = false
        var linkSites = MarkdownLinkSites()
        var onLinkHandler: (@Sendable (inout State, String, inout Tx) -> Void)?
        var onLinkSecondaryHandler: (@Sendable (inout State, String, PointerPress, inout Tx) -> Void)?
        var onLinkHoverHandler: (@Sendable (inout State, String?, [Float]?, inout Tx) -> Void)?
        var onTaskHandler: (@Sendable (inout State, String, Int, Bool, inout Tx) -> Void)?
        var diagramFrameHandler: (@Sendable (El<State>, MarkdownDiagramFrameContext) -> El<State>)?
        var codeFrameHandler: (@Sendable (El<State>, MarkdownCodeFrameContext) -> El<State>)?
        var diffFrameHandler: (@Sendable (El<State>, MarkdownDiffFrameContext) -> El<State>)?
        var quoteFrameHandler: (@Sendable (El<State>, MarkdownQuoteFrameContext) -> El<State>)?
        var imageFrameHandler: (@Sendable (El<State>, MarkdownImageFrameContext) -> El<State>)?
        var trailingLastLine: (gap: Float, child: El<State>)?

        func copy() -> Handlers {
            let c = Handlers()
            c.inlineTextHandler = inlineTextHandler
            c.inlineTextID = inlineTextID
            c.pureInlineText = pureInlineText
            c.linkSites = linkSites
            c.onLinkHandler = onLinkHandler
            c.onLinkSecondaryHandler = onLinkSecondaryHandler
            c.onLinkHoverHandler = onLinkHoverHandler
            c.onTaskHandler = onTaskHandler
            c.diagramFrameHandler = diagramFrameHandler
            c.codeFrameHandler = codeFrameHandler
            c.diffFrameHandler = diffFrameHandler
            c.quoteFrameHandler = quoteFrameHandler
            c.imageFrameHandler = imageFrameHandler
            c.trailingLastLine = trailingLastLine
            return c
        }
    }

    public var config: Markdown
    private var _h: Handlers

    private mutating func ensureUniqueHandlers() {
        if !isKnownUniquelyReferenced(&_h) {
            _h = _h.copy()
        }
    }

    var inlineTextHandler: InlineTextHandler<State>? { get { _h.inlineTextHandler } set { ensureUniqueHandlers(); _h.inlineTextHandler = newValue } }
    var inlineTextID: UInt64 { get { _h.inlineTextID } set { ensureUniqueHandlers(); _h.inlineTextID = newValue } }
    var pureInlineText: Bool { get { _h.pureInlineText } set { ensureUniqueHandlers(); _h.pureInlineText = newValue } }
    fileprivate var linkSites: MarkdownLinkSites { _h.linkSites }

    func canMemoLinks(hasLinks: Bool) -> Bool {
        guard hasLinks else { return true }
        let keys = config.linkKeys
        return (onLinkHandler == nil || linkSites.press.allows(keys.press))
            && (onLinkSecondaryHandler == nil || linkSites.secondary.allows(keys.secondary))
            && (onLinkHoverHandler == nil || linkSites.hover.allows(keys.hover))
    }

    var canMemoInline: Bool { inlineTextHandler == nil || pureInlineText || config.inlineTextKey != nil }
    public var onLinkHandler: (@Sendable (inout State, String, inout Tx) -> Void)? {
        get { _h.onLinkHandler }
        set {
            ensureUniqueHandlers()
            _h.onLinkHandler = newValue
            _h.linkSites.press = .untracked
        }
    }
    public var onLinkSecondaryHandler: (@Sendable (inout State, String, PointerPress, inout Tx) -> Void)? {
        get { _h.onLinkSecondaryHandler }
        set {
            ensureUniqueHandlers()
            _h.onLinkSecondaryHandler = newValue
            _h.linkSites.secondary = .untracked
        }
    }
    public var onLinkHoverHandler: (@Sendable (inout State, String?, [Float]?, inout Tx) -> Void)? {
        get { _h.onLinkHoverHandler }
        set {
            ensureUniqueHandlers()
            _h.onLinkHoverHandler = newValue
            _h.linkSites.hover = .untracked
        }
    }
    public var onTaskHandler: (@Sendable (inout State, String, Int, Bool, inout Tx) -> Void)? { get { _h.onTaskHandler } set { ensureUniqueHandlers(); _h.onTaskHandler = newValue } }
    public var diagramFrameHandler: (@Sendable (El<State>, MarkdownDiagramFrameContext) -> El<State>)? { get { _h.diagramFrameHandler } set { ensureUniqueHandlers(); _h.diagramFrameHandler = newValue } }
    public var codeFrameHandler: (@Sendable (El<State>, MarkdownCodeFrameContext) -> El<State>)? { get { _h.codeFrameHandler } set { ensureUniqueHandlers(); _h.codeFrameHandler = newValue } }
    public var diffFrameHandler: (@Sendable (El<State>, MarkdownDiffFrameContext) -> El<State>)? { get { _h.diffFrameHandler } set { ensureUniqueHandlers(); _h.diffFrameHandler = newValue } }
    public var quoteFrameHandler: (@Sendable (El<State>, MarkdownQuoteFrameContext) -> El<State>)? { get { _h.quoteFrameHandler } set { ensureUniqueHandlers(); _h.quoteFrameHandler = newValue } }
    public var imageFrameHandler: (@Sendable (El<State>, MarkdownImageFrameContext) -> El<State>)? { get { _h.imageFrameHandler } set { ensureUniqueHandlers(); _h.imageFrameHandler = newValue } }
    internal var trailingLastLine: (gap: Float, child: El<State>)? { get { _h.trailingLastLine } set { ensureUniqueHandlers(); _h.trailingLastLine = newValue } }

    public init(_ source: String) {
        self.config = Markdown(source)
        self._h = Handlers()
    }

    public init(config: Markdown) {
        self.config = config
        self._h = Handlers()
    }

    public func style(_ style: MarkdownStyle) -> Self { var c = self; c.config.customStyle = style; return c }
    public func reveal(_ seconds: Float) -> Self { var c = self; c.config.revealDelay = max(0, seconds); return c }
    public func streamingMotion(_ on: Bool) -> Self { var c = self; c.config.streamingMotionEnabled = on; return c }
    public func streaming(_ on: Bool = true) -> Self { var c = self; c.config.isStreaming = on; return c }
    public func blockKeys(_ keys: [(offset: Int, key: String)]) -> Self { var c = self; c.config.callerBlockKeys = keys; return c }
    public func highlights(_ items: [(ranges: [Range<Int>], style: MarkdownHighlight)]) -> Self { var c = self; c.config.highlightsList.append(contentsOf: items); return c }
    public func highlight(_ range: Range<Int>, _ style: MarkdownHighlight = .match()) -> Self { var c = self; c.config.highlightsList.append(([range], style)); return c }
    public func autolink(_ on: Bool) -> Self { var c = self; c.config.isAutolinkEnabled = on; return c }
    public func selectable(_ on: Bool = true) -> Self { var c = self; c.config.isSelectable = on; return c }
    public func copySource(_ on: Bool = true) -> Self { var c = self; c.config.copySourceMode = on; return c }
    public func dirTentative(_ dir: MarkdownDirection?) -> Self { var c = self; c.config.tentativeDirection = dir; return c }
    public func scrollWide(_ on: Bool = true) -> Self { var c = self; c.config.isScrollWide = on; return c }
    public func linkMenu(_ on: Bool) -> Self { var c = self; c.config.linkMenu = on; return c }
    public func wrapCode(_ on: Bool = true) -> Self { var c = self; c.config.wrapCode = on; return c }
    public func codeWrap(_ fn: @escaping @Sendable (Int, String) -> Bool) -> Self { var c = self; c.config.codeWrapFn = fn; return c }
    public func wrapAnywhere(_ on: Bool = true) -> Self { var c = self; c.config.wrapAnywhere = on; return c }
    public func hardBreaks(_ on: Bool = true) -> Self { var c = self; c.config.hardBreaks = on; return c }
    public func emoji(_ fn: @escaping @Sendable (String) -> Pixels?) -> Self { var c = self; c.config.emojiFn = fn; return c }
    public func tasksReadOnly(_ on: Bool = true) -> Self { var c = self; c.config.areTasksReadOnly = on; return c }
    public func highlight(
        file: StaticString = #fileID, line: UInt = #line, column: UInt = #column,
        _ fn: @escaping @Sendable (String?, String) -> [SyntaxHighlight]
    ) -> Self {
        highlighter(SyntaxHighlighter(file: file, line: line, column: column, fn))
    }
    public func highlighter(_ hl: SyntaxHighlighter) -> Self { var c = self; c.config.syntaxHighlighter = hl; return c }
    public func codeLink(match: @escaping @Sendable (String) -> String?, color: Color) -> Self {
        var c = self; c.config = c.config.codeLink(match: match, color: color); return c
    }
    public func linkStyle(_ fn: @escaping @Sendable (String) -> (color: Color?, underline: Bool, weight: Float?, hoverColor: Color?)?) -> Self {
        var c = self; c.config.linkLookFn = fn; c.config.linkPaintFn = nil; return c
    }
    public func linkStyle(_ fn: @escaping @Sendable (String) -> MarkdownLinkStyle?) -> Self {
        var c = self; c.config.linkPaintFn = fn; c.config.linkLookFn = nil; return c
    }
    public func linkStyle(_ fn: @escaping @Sendable (String) -> (TextSpan, LinkPaint)?) -> Self {
        var c = self; c.config = c.config.linkStyle(fn); return c
    }
    public func linkRing(_ fn: @escaping @Sendable (String) -> (Color, Float)?) -> Self {
        var c = self; c.config.linkRingFn = fn; return c
    }
    public func linkHelp(
        file: String = #fileID, line: Int = #line, column: Int = #column,
        _ fn: @escaping @Sendable (String) -> String?
    ) -> Self {
        var c = self
        c.config = config.linkHelp(file: file, line: line, column: column, fn)
        return c
    }
    public func linkFavicon(
        file: String = #fileID, line: Int = #line, column: Int = #column,
        _ fn: @escaping @Sendable (String) -> RGBA8Atlas?
    ) -> Self {
        var c = self
        c.config = config.linkFavicon(file: file, line: line, column: column, fn)
        return c
    }
    public func onLink(
        file: String = #fileID, line: Int = #line, column: Int = #column,
        _ fn: @escaping @Sendable (inout State, String, inout Tx) -> Void
    ) -> Self {
        var c = self
        c.onLinkHandler = fn
        c._h.linkSites.press = .site(MarkdownLinkSites.digest(file, line, column))
        return c
    }
    /// Bind a noncapturing Swift function without a dependency key.
    @_disfavoredOverload
    public func onLink(
        pure fn: @escaping @convention(thin) @Sendable (inout State, String, inout Tx) -> Void
    ) -> Self {
        var c = self
        c.onLinkHandler = { state, url, tx in fn(&state, url, &tx) }
        c._h.linkSites.press = .function(MarkdownLinkSites.address(fn))
        return c
    }
    public func onLinkSecondary(
        file: String = #fileID, line: Int = #line, column: Int = #column,
        _ fn: @escaping @Sendable (inout State, String, inout Tx) -> Void
    ) -> Self {
        var c = self
        c.onLinkSecondaryHandler = { state, url, _, tx in fn(&state, url, &tx) }
        c._h.linkSites.secondary = .site(MarkdownLinkSites.digest(file, line, column))
        return c
    }
    public func onLinkSecondary(
        file: String = #fileID, line: Int = #line, column: Int = #column,
        _ fn: @escaping @Sendable (inout State, String, PointerPress, inout Tx) -> Void
    ) -> Self {
        var c = self
        c.onLinkSecondaryHandler = fn
        c._h.linkSites.secondary = .site(MarkdownLinkSites.digest(file, line, column))
        return c
    }
    /// Bind a noncapturing Swift function without a dependency key.
    @_disfavoredOverload
    public func onLinkSecondary(
        pure fn: @escaping @convention(thin) @Sendable (inout State, String, PointerPress, inout Tx) -> Void
    ) -> Self {
        var c = self
        c.onLinkSecondaryHandler = { state, url, event, tx in fn(&state, url, event, &tx) }
        c._h.linkSites.secondary = .function(MarkdownLinkSites.address(fn))
        return c
    }
    public func onLinkHover(
        file: String = #fileID, line: Int = #line, column: Int = #column,
        _ fn: @escaping @Sendable (inout State, String?, [Float]?, inout Tx) -> Void
    ) -> Self {
        var c = self
        c.onLinkHoverHandler = fn
        c._h.linkSites.hover = .site(MarkdownLinkSites.digest(file, line, column))
        return c
    }
    /// Bind a noncapturing Swift function without a dependency key.
    @_disfavoredOverload
    public func onLinkHover(
        pure fn: @escaping @convention(thin) @Sendable (inout State, String?, [Float]?, inout Tx) -> Void
    ) -> Self {
        var c = self
        c.onLinkHoverHandler = { state, url, rect, tx in fn(&state, url, rect, &tx) }
        c._h.linkSites.hover = .function(MarkdownLinkSites.address(fn))
        return c
    }
    /// Replace the current task handler, including one installed with `onTaskTx`.
    public func onTask(_ fn: @escaping @Sendable (inout State, String, Int, Bool) -> Void) -> Self {
        onTaskTx { state, key, offset, checked, _ in fn(&state, key, offset, checked) }
    }
    public func onTask(_ fn: @escaping @Sendable (inout State, String, Int, Bool, inout Tx) -> Void) -> Self {
        onTaskTx(fn)
    }
    public func onTaskTx(_ fn: @escaping @Sendable (inout State, String, Int, Bool, inout Tx) -> Void) -> Self {
        var copy = self
        copy.onTaskHandler = fn
        return copy
    }
    public func diagramFrame(_ fn: @escaping @Sendable (El<State>, MarkdownDiagramFrameContext) -> El<State>) -> Self {
        var c = self; c.diagramFrameHandler = fn; return c
    }
    public func codeFrame(_ fn: @escaping @Sendable (El<State>, MarkdownCodeFrameContext) -> El<State>) -> Self {
        var c = self; c.codeFrameHandler = fn; return c
    }
    public func diffFrame(_ fn: @escaping @Sendable (El<State>, MarkdownDiffFrameContext) -> El<State>) -> Self {
        var c = self; c.diffFrameHandler = fn; return c
    }
    public func quoteFrame(_ fn: @escaping @Sendable (El<State>, MarkdownQuoteFrameContext) -> El<State>) -> Self {
        var c = self; c.quoteFrameHandler = fn; return c
    }
    public func imageFrame(_ fn: @escaping @Sendable (El<State>, MarkdownImageFrameContext) -> El<State>) -> Self {
        var c = self; c.imageFrameHandler = fn; return c
    }
    /// See `Markdown.missingImage(_:)` (upstream 21eaf61c6).
    public func images(_ resolve: @escaping @Sendable (String) -> CachedImage?) -> Self {
        var copy = self
        copy.config.imageResolver = resolve
        return copy
    }

    public func missingImage(_ mode: MissingImage) -> Self { var c = self; c.config.missingImageMode = mode; return c }
    /// See `Markdown.diagramFrameKey(_:)` (upstream d869c611b).
    public func diagramFrameKey<K: Hashable>(_ key: K) -> Self { var c = self; c.config = c.config.diagramFrameKey(key); return c }
    /// Include all values captured by `onLink` to reuse settled blocks containing links.
    public func onLinkKey<K: Hashable>(_ key: K) -> Self {
        var c = self; c.config = c.config.onLinkKey(key); return c
    }
    /// Include all values captured by `onLinkSecondary` to reuse settled blocks containing links.
    public func onLinkSecondaryKey<K: Hashable>(_ key: K) -> Self {
        var c = self; c.config = c.config.onLinkSecondaryKey(key); return c
    }
    /// Include all values captured by `onLinkHover` to reuse settled blocks containing links.
    public func onLinkHoverKey<K: Hashable>(_ key: K) -> Self {
        var c = self; c.config = c.config.onLinkHoverKey(key); return c
    }
    /// Include all values captured by `linkHelp` to reuse settled blocks containing links.
    public func linkHelpKey<K: Hashable>(_ key: K) -> Self {
        var c = self; c.config = c.config.linkHelpKey(key); return c
    }
    /// Include all values captured by `linkFavicon` to reuse settled blocks containing links.
    public func linkFaviconKey<K: Hashable>(_ key: K) -> Self {
        var c = self; c.config = c.config.linkFaviconKey(key); return c
    }

    /// See `Markdown.codeFrameKey(_:)` (upstream d869c611b).
    public func codeFrameKey<K: Hashable>(_ key: K) -> Self { var c = self; c.config = c.config.codeFrameKey(key); return c }
    /// See `Markdown.codeWrapKey(_:)` (upstream d869c611b).
    public func codeWrapKey<K: Hashable>(_ key: K) -> Self { var c = self; c.config = c.config.codeWrapKey(key); return c }

    /// Places `child` (such as a chat timestamp or read receipt) at the trailing edge of the
    /// document's last paragraph line when it fits with at least `gap` points between them, or on
    /// a trailing-aligned row below otherwise (`Markdown::trailing_on_last_line`, `#3011`).
    public func trailingOnLastLine(_ gap: Float, _ child: El<State>) -> Self {
        let safeGap: Float = gap.isFinite ? max(0.0, gap) : 0.0
        var c = self
        c.trailingLastLine = (safeGap, child)
        return c
    }

    /// Labeled convenience overload for `trailingOnLastLine(_:_:)`.
    public func trailingOnLastLine(gap: Float, _ child: El<State>) -> Self {
        trailingOnLastLine(gap, child)
    }

    public func build(_ kit: Kit) -> El<State> {
        render(config.customStyle ?? MarkdownStyle.fromKit(kit))
    }

    public func render(_ style: MarkdownStyle) -> El<State> {
        let root: El<State>
        let registry = MarkdownRegistry.shared.snapshot()
        let tail = MarkdownGreedyTail(config)
        if let digest = cacheDigest(style, registry: registry, tail: tail) {
            root = Rune.cached(digest) { self.renderUncached(style, registry: registry, tail: tail) }
        } else {
            root = renderUncached(style, registry: registry, tail: tail)
        }
        // The publication target belongs to this view, not to the cached document.
        let keyed = config.rootKey.map { root.key($0) } ?? root
        return config.revealCaret?.attach(to: keyed) ?? keyed
    }

    // Release the cache-key temporaries before recursively building the block tree.
    private func cacheDigest(_ style: MarkdownStyle, registry: MarkdownRegistrySnapshot, tail: MarkdownGreedyTail) -> (UInt64, UInt64)? {
        let canCache = !config.isStreaming && canMemoInline
            && config.textLinksWire == nil && config.streamKey == nil
            && onLinkHandler == nil
            && onLinkSecondaryHandler == nil
            && onLinkHoverHandler == nil
            && config.linkPolicy.allow == nil && config.linkPolicy.pill == nil
            && config.linkLookFn == nil
            && config.linkPaintFn == nil
            && config.linkHelpFn == nil
            && config.linkRingFn == nil
            && config.codeLinkMatchFn == nil
            && onTaskHandler == nil
            && !(config.isSelectable && config.copySourceMode)
            && config.syntaxHighlighter.id == SyntaxHighlighter.builtin.id
            && config.rendererOverrides == nil
            && diagramFrameHandler == nil
            && codeFrameHandler == nil
            && config.codeWrapFn == nil
            && diffFrameHandler == nil
            && quoteFrameHandler == nil
            && imageFrameHandler == nil
            && config.imageResolver == nil
            && config.linkFaviconFn == nil
            && config.emojiFn == nil
            && trailingLastLine == nil
            && !config.source.contains("mermaid")
            && !KitMath.mayHaveMath(config.source)
        guard canCache else { return nil }
        let fenced = registry.generation != 0 &&
            (config.source.contains("```") || config.source.contains("~~~"))
        if fenced && !registry.hooks.isEmpty { return nil }

        var h = MarkdownPairHasher()
        if fenced { h.writeUInt64(registry.generation) }
        h.writeSyntaxGeneration()
        h.writeDigest(MarkdownRenderer<State>.computeBaseDigest(view: self, style: style))
        h.writeString(config.source)
        h.writeOptionalString(config.rootKey)
        tail.hashSettle(into: &h)
        h.writeInt(config.callerBlockKeys.count)
        for item in config.callerBlockKeys {
            h.writeInt(item.offset)
            h.writeString(item.key)
        }
        h.writeBool(config.wrapCode)
        h.writeDirection(config.tentativeDirection)
        let digest = h.finish128()
        return (digest.lo, digest.hi)
    }

    private func renderUncached(_ style: MarkdownStyle, registry: MarkdownRegistrySnapshot, tail: MarkdownGreedyTail) -> El<State> {
        Markdown.recordUncachedRender()
        let (doc, meta, chunks, keys) = prepareDocument(copySource: config.copySourceMode && config.isSelectable)
        let renderer = MarkdownRenderer<State>(view: self, style: style, doc: doc, meta: meta, registry: registry, tail: tail)
        return renderer.renderRoot(keys: keys, chunks: chunks)
    }

    private func prepareDocument(copySource: Bool) -> (MarkdownParsedDoc, [MarkdownPreBlock], MarkdownChunkIndex, [String]) {
        let cache = config.isStreaming ? MarkdownDocCache.sharedStream : MarkdownDocCache.shared
        let (doc, meta, chunks) = cache.cachedWithChunks(
            config.source, dialect: config.dialect, streaming: config.isStreaming, transform: config.inputTransform,
            streamKey: config.streamKey, copySource: copySource, textLinks: config.textLinksWire
        )
        let keys = matchBlockKeys(starts: doc.blockStarts, callerKeys: config.callerBlockKeys)
        return (doc, meta, chunks, keys)
    }

    /// Resolve one top-level GFM table once and build its rows on demand.
    /// Recreate this snapshot after changing callbacks, style, font or known width.
    public func tablePlan(_ blockIndex: Int, style: MarkdownStyle) -> TablePlan<State>? {
        let (doc, meta, _, keys) = prepareDocument(copySource: false)
        guard doc.blocks.indices.contains(blockIndex), case let .table(table) = doc.blocks[blockIndex] else { return nil }
        let (head, rows): ([MarkdownSpanMap], [[MarkdownSpanMap]])
        if doc.maps.indices.contains(blockIndex), case let .table(h, r) = doc.maps[blockIndex] {
            (head, rows) = (h, r)
        } else {
            (head, rows) = ([], [])
        }
        let data = MarkdownTableRows(
            table: table, preBlock: meta.indices.contains(blockIndex) ? meta[blockIndex] : nil,
            headMaps: head, rowMaps: rows
        )
        let key = keys.isEmpty ? "b\(blockIndex)" : Markdown.renderedKeys(count: doc.blocks.count, keys: keys)[blockIndex]
        let registry = MarkdownRegistry.shared.snapshot()
        let renderer = MarkdownRenderer(view: self, style: style, doc: doc, meta: meta, registry: registry, tail: .init())
        let geometry = renderer.tableGeometry(data, topLevel: true)
        let direction = geometry.dir ?? meta.prefix(blockIndex).reversed().lazy.compactMap(\.dir).first
            ?? config.tentativeDirection ?? meta.lazy.compactMap(\.dir).first
        return TablePlan(
            config: config, style: style, rows: data, key: key, geometry: geometry,
            direction: direction, blockIndex: blockIndex, starts: doc.blockStarts
        ) { index in
            let renderer = MarkdownRenderer(view: self, style: style, doc: doc, meta: meta, registry: registry, tail: .init())
            renderer.currentTopBlock = blockIndex
            renderer.currentBlockKey = key
            if let index { return renderer.bodyRow(data, geometry, index: index) }
            return renderer.headRow(data, geometry)
        }
    }

    private func matchBlockKeys(starts: [Int], callerKeys: [(offset: Int, key: String)]) -> [String] {
        guard !callerKeys.isEmpty else { return [] }
        var byOffset: [Int: String] = [:]
        byOffset.reserveCapacity(callerKeys.count)
        for (offset, key) in callerKeys where byOffset[offset] == nil { byOffset[offset] = key }
        return starts.map { byOffset[$0] ?? "" }
    }
}

extension Markdown {
    /// Resolves block keys in `O(B + K)` while keeping first-seen caller keys and avoiding
    /// forward collisions with later caller-claimed keys (`markdown/render.rs::rendered_keys`, r522).
    internal static func renderedKeys(count: Int, keys: [String]) -> [String] {
        if keys.isEmpty {
            return (0..<count).map { "b\($0)" }
        }
        var remaining: [String: Int] = [:]
        remaining.reserveCapacity(keys.count)
        for k in keys where !k.isEmpty {
            remaining[k, default: 0] += 1
        }
        var used: Set<String> = []
        used.reserveCapacity(count)
        var nextN = 0
        var out: [String] = []
        out.reserveCapacity(count)
        for i in 0..<count {
            if i < keys.count {
                let k = keys[i]
                if !k.isEmpty {
                    if let rem = remaining[k] {
                        remaining[k] = rem - 1
                    }
                    if used.insert(k).inserted {
                        out.append(k)
                        continue
                    }
                }
            }
            var cand = "b\(i)"
            while used.contains(cand) || (remaining[cand] ?? 0) > 0 {
                cand = "b\(nextN)"
                nextN += 1
            }
            used.insert(cand)
            out.append(cand)
        }
        return out
    }

    /// Exposes resolved `TextSpan`s for a parsed inline block for white-box tests
    /// (`markdown/perf_tests.rs::five_thousand_links_in_one_paragraph_merge_spans_linearly_and_keep_precedence`).
    internal func debugTextSpans(
        for inline: MarkdownInline,
        style: MarkdownStyle,
        font: TextStyle? = nil,
        baseColor: Color? = nil
    ) -> [TextSpan] {
        let doc = MarkdownDocCache.shared.cachedWithMeta(source, dialect: dialect, streaming: false, transform: inputTransform, streamKey: streamKey).doc
        let renderer = MarkdownRenderer<Void>(view: self.view(for: Void.self), style: style, doc: doc, meta: [])
        return renderer.buildTextSpans(inline, font: font ?? style.body, baseColor: baseColor ?? style.text)
    }
}

// MARK: - Internal Renderer (`rune_kit::markdown::render` + `table`)

private final class MarkdownRenderer<State> {
    let view: MarkdownView<State>
    let s: MarkdownStyle
    let doc: MarkdownParsedDoc
    let meta: [MarkdownPreBlock]
    let baseDigest: MarkdownDigest128
    let registry: MarkdownRegistrySnapshot
    let tail: MarkdownGreedyTail
    var currentTopBlock = 0
    var nextSource = 0
    var nextDiff = 0
    var nextTask = 0
    var currentBlockKey = "b0"
    var trailingLastLine: (gap: Float, child: El<State>)?
    var flow = FlowState()

    enum Lead {
        case bullet
        case number(UInt64)
        case task(MarkdownTaskBoxState)

        var marker: String {
            switch self {
            case .bullet: return "- "
            case let .number(n): return "\(n). "
            case let .task(state): return "- \(state.marker) "
            }
        }

        var width: Int {
            switch self {
            case let .number(n): return String(n).count + 2
            case .bullet, .task: return 2
            }
        }
    }

    struct FlowState {
        var lists = 0
        var quoted = false
        var inset: Float = 0
        var ink: Color? = nil
        var cols: Int = 0
        var lead: (cols: Int, lead: Lead, before: UInt8)? = nil
    }

    private final class BlocksFrame {
        let blocks: [MarkdownDocBlock]
        let pre: [MarkdownPreBlock]?
        let maps: [MarkdownBlockMap]
        let names: [String]
        let topLevel: Bool
        let inItem: Bool
        let openTail: Bool
        let allowMemo: Bool
        let end: Int
        var idx: Int
        var prevMb: Float = 0
        var afterHeading: Bool = false
        var lastDir: MarkdownDirection?
        var curCol: El<State>
        var pending: (key: String, top: Float, prose: Bool, capProse: Bool, own: MarkdownDirection?)? = nil

        init(
            blocks: [MarkdownDocBlock],
            pre: [MarkdownPreBlock]?,
            maps: [MarkdownBlockMap],
            names: [String],
            topLevel: Bool,
            inItem: Bool,
            openTail: Bool,
            allowMemo: Bool,
            lastDir: MarkdownDirection?,
            curCol: El<State>,
            range: Range<Int>? = nil
        ) {
            self.blocks = blocks
            self.idx = range?.lowerBound ?? 0
            self.end = range?.upperBound ?? blocks.count
            self.pre = pre
            self.maps = maps
            self.names = names
            self.topLevel = topLevel
            self.inItem = inItem
            self.openTail = openTail
            self.allowMemo = allowMemo
            self.lastDir = lastDir
            self.curCol = curCol
        }
    }

    private final class QuoteFrame {
        let quotePre: MarkdownPreBlock?
        let inner: [MarkdownDocBlock]
        let innerPre: [MarkdownPreBlock]?
        let innerMaps: [MarkdownBlockMap]
        let savedFlow: FlowState
        let firstTask: Int
        let quoteDir: MarkdownDirection?

        init(
            quotePre: MarkdownPreBlock?,
            inner: [MarkdownDocBlock],
            innerPre: [MarkdownPreBlock]?,
            innerMaps: [MarkdownBlockMap],
            savedFlow: FlowState,
            firstTask: Int,
            quoteDir: MarkdownDirection?
        ) {
            self.quotePre = quotePre
            self.inner = inner
            self.innerPre = innerPre
            self.innerMaps = innerMaps
            self.savedFlow = savedFlow
            self.firstTask = firstTask
            self.quoteDir = quoteDir
        }
    }

    private final class ListFrame {
        let start: UInt64?
        let items: [[MarkdownDocBlock]]
        let preItems: [MarkdownPreItem]?
        let itemMaps: [[MarkdownBlockMap]]
        let savedFlow: FlowState
        let indent: Float
        var space: Float?
        let openTail: Bool
        let allowMemo: Bool
        let listDir: MarkdownDirection?
        let realN: Int
        var idx: Int = 0
        var listCol: El<State>
        var pendingItem: (k: Int, gapMt: Float, task: MarkdownTaskState?, isDeepTail: Bool)? = nil

        init(
            start: UInt64?,
            items: [[MarkdownDocBlock]],
            preItems: [MarkdownPreItem]?,
            itemMaps: [[MarkdownBlockMap]],
            savedFlow: FlowState,
            indent: Float,
            space: Float? = nil,
            openTail: Bool,
            allowMemo: Bool,
            listDir: MarkdownDirection?,
            listCol: El<State>
        ) {
            self.start = start
            self.items = items
            self.preItems = preItems
            self.itemMaps = itemMaps
            self.savedFlow = savedFlow
            self.indent = indent
            self.space = space
            self.openTail = openTail
            self.allowMemo = allowMemo
            self.listDir = listDir
            let hasTrailingDeepTail: Bool = {
                guard !items.isEmpty, let lastMap = itemMaps.last, lastMap.count == 1, case .deepTail = lastMap[0] else { return false }
                return true
            }()
            self.realN = items.count - (hasTrailingDeepTail ? 1 : 0)
            self.listCol = listCol
        }
    }

    private enum RenderFrame {
        case blocks(BlocksFrame)
        case quote(QuoteFrame)
        case list(ListFrame)
    }

    init(
        view: MarkdownView<State>, style: MarkdownStyle, doc: MarkdownParsedDoc, meta: [MarkdownPreBlock],
        registry: MarkdownRegistrySnapshot = MarkdownRegistry.shared.snapshot(),
        tail: MarkdownGreedyTail? = nil
    ) {
        self.registry = registry
        self.tail = tail ?? MarkdownGreedyTail(view.config)
        self.view = view
        self.s = style
        self.doc = doc
        self.meta = meta
        self.trailingLastLine = view.trailingLastLine
        self.baseDigest = Self.computeBaseDigest(view: view, style: style)
    }

    fileprivate static func computeBaseDigest(view: MarkdownView<State>, style: MarkdownStyle) -> MarkdownDigest128 {
        var h = MarkdownPairHasher()
        h.writeStyle(style)
        h.writeInt(view.config.highlightsList.count)
        for item in view.config.highlightsList {
            h.writeInt(item.ranges.count)
            for r in item.ranges {
                h.writeInt(r.lowerBound)
                h.writeInt(r.upperBound)
            }
            h.writeHighlight(item.style)
        }
        h.writeFloat(view.config.revealDelay)
        h.writeByte(view.config.revealUnitValue.rawValue)
        h.writeOptionalFloat(view.config.revealLineCount)
        h.writeBool(view.config.isJustified)
        h.writeBool(view.config.isStreaming)
        h.writeBool(view.config.streamingMotionEnabled)
        h.writeBool(view.config.areTasksReadOnly)
        h.writeBool(view.config.isSelectable)
        h.writeBool(view.config.isScrollWide)
        h.writeBool(view.config.wrapAnywhere)
        if let policy = view.config.textLinksWire { h.writeDigest(policy.id) }
        h.writeBool(view.config.inputTransform != nil)
        if let transform = view.config.inputTransform { h.writeDigest(transform.id) }
        h.writeBool(view.config.dialect.autolink)
        h.writeBool(view.config.dialect.autolinkCode)
        h.writeBool(view.config.dialect.hardBreaks)
        h.writeBool(view.config.dialect.htmlAsText)
        h.writeBool(view.config.dialect.mathAllowSuffix)
        h.writeBool(view.config.linkMenu)
        h.writeBool(view.config.imageAltVisible)
        h.writeByte(view.config.missingImageMode.digestTag)
        if view.inlineTextHandler != nil {
            h.writeByte(1)
            h.writeBool(view.pureInlineText)
            h.writeUInt64(view.inlineTextID)
            h.writeBool(view.config.inlineTextKey != nil)
            h.writeUInt64(view.config.inlineTextKey ?? 0)
        }
        return h.finish128()
    }

    private func cachedSubtree(_ digest: MarkdownDigest128, build: () -> El<State>) -> El<State> {
        Rune.cached((digest.lo, digest.hi), build: build)
    }

    private func blockDir(_ b: MarkdownDocBlock, pre: MarkdownPreBlock?) -> MarkdownDirection? {
        if let pre { return pre.dir }
        return MarkdownBidi.blockDirection(b)
    }

    func renderRoot(keys: [String], chunks: MarkdownChunkIndex) -> El<State> {
        if doc.blocks.isEmpty { tail.clear() }
        let chunked = view.config.isStreaming && keys.isEmpty
            && doc.blocks.count > MarkdownChunkIndex.leafSize && meta.count == doc.blocks.count
        let rootDir = chunks.rootDirection(meta)
            ?? (meta.isEmpty ? MarkdownBidi.blocksDirection(doc.blocks) : nil)
            ?? view.config.tentativeDirection
        let names = chunked ? [] : renderedKeys(count: doc.blocks.count, keys: keys)
        let drawn: El<State>
        if chunked {
            drawn = chunkedTopLevel(chunks)
        } else {
            var quotePlainCache: MarkdownPlain.QuotePlainCache = [:]
            let rootFrame = BlocksFrame(
                blocks: doc.blocks, pre: meta, maps: doc.maps, names: names,
                topLevel: true, inItem: false,
                openTail: view.config.isStreaming || view.config.revealLineCount != nil || tail.settled,
                allowMemo: view.canMemoInline, lastDir: view.config.tentativeDirection,
                curCol: col().wFull()
            )
            drawn = runFrames(initial: [.blocks(rootFrame)], quotePlainCache: &quotePlainCache)
        }
        var root = drawn.markdownDirection(rootDir).selectionGroup(view.config.isSelectable)
        if view.config.isStreaming && !view.config.streamingMotionEnabled { root = root.instantChanges() }
        guard view.config.isSelectable && view.config.copySourceMode else { return root }
        let cache = view.config.isStreaming ? MarkdownDocCache.sharedStream : MarkdownDocCache.shared
        let src = cache.copySource(view.config.source, key: view.config.streamKey, dialect: view.config.dialect,
                                   streaming: view.config.isStreaming, transform: view.config.inputTransform)
        let starts = doc.blockStarts
        return root.selectionCopy { selection in
            Markdown.sourceCopy(source: src.text(), blockStarts: starts, blockKeys: names,
                                chunked: chunked, selection: selection)
        }
    }

    /// State passed across adjacent leaves. The first block in a new leaf collapses its margin
    /// against the previous leaf and inherits the last strong paragraph direction.
    private struct BlockCursor: Equatable {
        var previousBottom: Float = 0
        var afterHeading = false
        var lastDir: MarkdownDirection?
    }

    private func settledChunkDigest(
        _ summary: MarkdownChunkIndex.Summary, group: Bool, range: Range<Int>, cursor: BlockCursor
    ) -> MarkdownDigest128? {
        let config = view.config
        guard config.highlightsList.isEmpty, view.canMemoInline,
              !summary.openSource, !summary.mathFence, !summary.deepTail,
              !summary.task || config.areTasksReadOnly || view.onTaskHandler == nil,
              canUsePrecomputedInline(flags: summary.flags, hasLinks: summary.link),
              canMemoFlags(summary.flags), canMemoLinks(hasLinks: summary.link),
              nextSource + summary.sourceCount <= doc.sources.count,
              nextTask + summary.taskCount <= doc.tasks.count else { return nil }
        if summary.link {
            // URL-specific paint must be resolved per block unless the callback is keyed.
            guard config.linkLookFn == nil, config.linkPaintFn == nil, config.linkRingFn == nil,
                  config.linkHelpFn == nil || config.linkKeys.keyedHelp,
                  s.linkIcon == nil || config.linkFaviconFn == nil || config.linkKeys.keyedFavicon,
                  config.linkPolicy.pill == nil || config.linkPolicy.key != nil else { return nil }
        }
        var hash = MarkdownPairHasher()
        hash.writeByte(group ? 8 : 7)
        hash.writeDigest(baseDigest)
        hash.writeInt(range.lowerBound)
        hash.writeInt(range.upperBound)
        hash.writeFloat(cursor.previousBottom)
        hash.writeBool(cursor.afterHeading)
        hash.writeDirection(cursor.lastDir)
        hash.writeDigest(summary.content)
        if summary.link { hashLinkKeys(into: &hash) }
        if summary.flags & MarkdownPreFlags.hasCode != 0 {
            if registry.generation != 0 {
                for source in doc.sources[nextSource..<(nextSource + summary.sourceCount)] {
                    guard !registry.hooks.hasCodeHook(source.language) else { return nil }
                    hash.writeUInt64(registry.generation(for: source.language))
                }
            }
            hash.writeBool(config.wrapCode)
            hashCodeFrameKeys(into: &hash)
        }
        if summary.flags & MarkdownPreFlags.hasDiff != 0 { hash.writeSyntaxGeneration() }
        if summary.flags & MarkdownPreFlags.hasMermaid != 0 {
            hashDiagramKeys(into: &hash)
        }
        if summary.sourceCount > 0 {
            hash.writeInt(nextSource)
            hash.writeDigest(summary.sources)
        }
        if summary.taskCount > 0 {
            hash.writeInt(nextTask)
            hash.writeDigest(summary.tasks)
        }
        return hash.finish128()
    }

    private func topRange(
        _ range: Range<Int>, allowMemo: Bool, cursor: inout BlockCursor,
        quotePlainCache: inout MarkdownPlain.QuotePlainCache
    ) -> El<State> {
        let frame = BlocksFrame(
            blocks: doc.blocks, pre: meta, maps: doc.maps, names: [],
            topLevel: true, inItem: false, openTail: range.upperBound == doc.blocks.count,
            allowMemo: allowMemo && view.canMemoInline, lastDir: cursor.lastDir,
            curCol: col().wFull(), range: range
        )
        frame.prevMb = cursor.previousBottom
        frame.afterHeading = cursor.afterHeading
        let node = runFrames(initial: [.blocks(frame)], quotePlainCache: &quotePlainCache)
        cursor = BlockCursor(previousBottom: frame.prevMb, afterHeading: frame.afterHeading, lastDir: frame.lastDir)
        return node
    }

    /// A cache hit must advance all three document cursors exactly as a fresh subtree would.
    private func settledChunk(
        _ summary: MarkdownChunkIndex.Summary, range: Range<Int>, group: Bool,
        key: String, cursor: inout BlockCursor
    ) -> El<State>? {
        guard let digest = settledChunkDigest(summary, group: group, range: range, cursor: cursor) else { return nil }
        let source = nextSource, diff = nextDiff, task = nextTask
        let first = cursor
        let last = range.upperBound - 1
        let exit = BlockCursor(
            previousBottom: collapsedBottom(doc.blocks[last], index: last, inItem: false),
            afterHeading: summary.endsHeading, lastDir: summary.lastDir ?? first.lastDir
        )
        Markdown.noteMemoLookup()
        let result = cachedSubtree(digest) {
            Markdown.noteBlockBuild(range.count)
            var sub = first
            var cache: MarkdownPlain.QuotePlainCache = [:]
            var drawn: El<State>
            if group {
                drawn = col().wFull()
                for c in 0..<MarkdownChunkIndex.groupSize {
                    let i = range.lowerBound + c * MarkdownChunkIndex.leafSize
                    let leaf = self.topRange(i..<(i + MarkdownChunkIndex.leafSize), allowMemo: false,
                                             cursor: &sub, quotePlainCache: &cache)
                    drawn.children.append(leaf.key("c\(c)"))
                }
            } else {
                drawn = self.topRange(range, allowMemo: false, cursor: &sub, quotePlainCache: &cache)
            }
            assert(self.nextSource == source + summary.sourceCount)
            assert(self.nextDiff == diff + summary.diffCount)
            assert(self.nextTask == task + summary.taskCount)
            assert(sub == exit)
            return drawn.key(key)
        }
        nextSource = source + summary.sourceCount
        nextDiff = diff + summary.diffCount
        nextTask = task + summary.taskCount
        cursor = exit
        return result
    }

    private func chunkedTopLevel(_ chunks: MarkdownChunkIndex) -> El<State> {
        let count = doc.blocks.count
        let groupWidth = MarkdownChunkIndex.groupBlocks, leafWidth = MarkdownChunkIndex.leafSize
        var cursor = BlockCursor(lastDir: view.config.tentativeDirection)
        var root: El<State> = col().wFull()
        var cache: MarkdownPlain.QuotePlainCache = [:]
        for start in stride(from: 0, to: count, by: groupWidth) {
            let g = start / groupWidth, end = min(count, start + groupWidth)
            let groupKey = "g\(g)"
            if end < count, g < chunks.groups.count,
               let hit = settledChunk(chunks.groups[g], range: start..<end, group: true,
                                      key: groupKey, cursor: &cursor) {
                root.children.append(hit)
                continue
            }
            var group: El<State> = col().key(groupKey).wFull()
            for i in stride(from: start, to: end, by: leafWidth) {
                let c = i / leafWidth, range = i..<min(end, i + leafWidth)
                let leafKey = "c\(c % MarkdownChunkIndex.groupSize)"
                if range.upperBound < count, c < chunks.leaves.count,
                   let hit = settledChunk(chunks.leaves[c], range: range, group: false,
                                          key: leafKey, cursor: &cursor) {
                    group.children.append(hit)
                } else {
                    let leaf = topRange(range, allowMemo: true, cursor: &cursor, quotePlainCache: &cache)
                    group.children.append(leaf.key(leafKey))
                }
            }
            root.children.append(group)
        }
        return root
    }

    private func applySelect(_ node: El<State>) -> El<State> {
        view.config.isSelectable
            ? node.selectable(true).selectionStyle(SelectionStyle(highlight: s.selection)).cursor(.text)
            : node
    }

    private func renderedKeys(count: Int, keys: [String]) -> [String] {
        Markdown.renderedKeys(count: count, keys: keys)
    }

    private func margins(_ b: MarkdownDocBlock) -> (top: Float, bottom: Float) {
        switch b {
        case .para: return (s.paragraphMargin[0], s.paragraphMargin[1])
        case let .heading(lvl, _):
            let idx = min(max(lvl, 1), 4) - 1
            return (s.headingMargin[idx][0], s.headingMargin[idx][1])
        case .code, .diff, .mermaid: return (s.codeMargin[0], s.codeMargin[1])
        case .list: return (s.blockMargin[0][0], s.blockMargin[0][1])
        case .quote: return (s.blockMargin[1][0], s.blockMargin[1][1])
        case .rule: return (s.blockMargin[2][0], s.blockMargin[2][1])
        case .table: return (s.tableMargin[0], s.tableMargin[1])
        case .image: return (s.imageMargin[0], s.imageMargin[1])
        }
    }

    private func ownMargins(_ b: MarkdownDocBlock, index i: Int, inItem: Bool) -> (top: Float, bottom: Float) {
        switch b {
        case .para where inItem:
            return (i == 0 ? 0 : 8, i == 0 ? 0 : 12)
        case .list where inItem:
            return (4, 4)
        default:
            return margins(b)
        }
    }

    private func collapsedTop(_ startBlock: MarkdownDocBlock, index startIndex: Int, inItem startInItem: Bool) -> Float {
        var b = startBlock
        var i = startIndex
        var inItem = startInItem
        var top: Float = 0
        while true {
            top = max(top, ownMargins(b, index: i, inItem: inItem).top)
            switch b {
            case let .quote(inner):
                guard let first = inner.first else { return top }
                b = first; i = 0; inItem = false
            case let .list(_, items):
                guard let first = items.first?.first else { return top }
                b = first; i = 0; inItem = true
            default:
                return top
            }
        }
    }

    private func collapsedBottom(_ startBlock: MarkdownDocBlock, index startIndex: Int, inItem startInItem: Bool) -> Float {
        var b = startBlock
        var i = startIndex
        var inItem = startInItem
        var bot: Float = 0
        while true {
            bot = max(bot, ownMargins(b, index: i, inItem: inItem).bottom)
            switch b {
            case let .quote(inner):
                guard let last = inner.last else { return bot }
                b = last; i = inner.count - 1; inItem = false
            case let .list(_, items):
                guard let item = items.last else { return bot }
                bot = max(bot, s.listGap)
                guard let last = item.last else { return bot }
                b = last; i = item.count - 1; inItem = true
            default:
                return bot
            }
        }
    }

    private func collapsed(_ b: MarkdownDocBlock, index i: Int, inItem: Bool) -> (top: Float, bottom: Float) {
        (collapsedTop(b, index: i, inItem: inItem), collapsedBottom(b, index: i, inItem: inItem))
    }

    private func listItemGap(items: [[MarkdownDocBlock]], k: Int) -> Float {
        guard k > 0 else { return 0 }
        let prevEdge: Float = items[k - 1].last.map { collapsedBottom($0, index: items[k - 1].count - 1, inItem: true) } ?? 0
        let curEdge: Float = items[k].first.map { collapsedTop($0, index: 0, inItem: true) } ?? 0
        return max(s.listGap, max(prevEdge, curEdge))
    }

    // MARK: Settled Block / Item / Code-Card / Table-Row Memo Digests (`memo.rs`, #1130)

    private func hashFlow(_ f: FlowState, into h: inout MarkdownPairHasher) {
        h.writeInt(f.lists)
        h.writeBool(f.quoted)
        h.writeOptionalColor(f.ink)
        h.writeFloat(f.inset)
        h.writeInt(f.cols)
        if let lead = f.lead {
            h.writeByte(1)
            h.writeInt(lead.cols)
            h.writeByte(lead.before)
            switch lead.lead {
            case .bullet: h.writeByte(0)
            case .number(let n):
                h.writeByte(1)
                h.writeUInt64(n)
            case .task(let state):
                h.writeByte(2)
                h.writeByte(state.rawValue)
            }
        } else {
            h.writeByte(0)
        }
    }

    private func canMemoLinks(hasLinks: Bool) -> Bool {
        view.canMemoLinks(hasLinks: hasLinks)
    }

    // A dependency key describes captures. The callback's declaration
    // also matters when switching implementations at an unchanged key.
    private func hashLinkKeys(into h: inout MarkdownPairHasher) {
        let keys = view.config.linkKeys
        let sites = view.linkSites
        if view.onLinkHandler != nil { sites.press.write(to: &h, key: keys.press) } else { h.writeByte(0) }
        if view.onLinkSecondaryHandler != nil {
            sites.secondary.write(to: &h, key: keys.secondary)
        } else { h.writeByte(0) }
        if view.onLinkHoverHandler != nil { sites.hover.write(to: &h, key: keys.hover) } else { h.writeByte(0) }
        if view.config.linkHelpFn != nil, let site = keys.helpSite, let key = keys.help {
            MarkdownLinkSites.Identity.site(site).write(to: &h, key: key)
        } else { h.writeByte(0) }
        if view.config.linkFaviconFn != nil, let site = keys.faviconSite, let key = keys.favicon {
            MarkdownLinkSites.Identity.site(site).write(to: &h, key: key)
        } else { h.writeByte(0) }
        view.config.linkPolicy.hashPillKey(into: &h)
    }

    private func canMemoFlags(_ flags: UInt8) -> Bool {
        if (flags & MarkdownPreFlags.hasMath) != 0 {
            return false
        }
        if (flags & MarkdownPreFlags.hasCode) != 0 && (!view.config.syntaxHighlighter.isBuiltin
            || view.config.rendererOverrides?.hasCodeOrMath == true
            || (view.codeFrameHandler != nil && view.config.codeFrameKeyValue == nil)
            || (view.config.codeWrapFn != nil && view.config.codeWrapKeyValue == nil)) {
            return false
        }
        if (flags & MarkdownPreFlags.hasMermaid) != 0 && (
            (view.diagramFrameHandler != nil && view.config.diagramFrameKeyValue == nil)
            || !view.config.syntaxHighlighter.isBuiltin
            || view.config.rendererOverrides?.hasDiagram == true
            || registry.hooks.hasDiagram
        ) {
            return false
        }
        if (flags & MarkdownPreFlags.hasImage) != 0 && (view.imageFrameHandler != nil || view.config.imageResolver != nil) {
            return false
        }
        if (flags & MarkdownPreFlags.hasQuote) != 0 && view.quoteFrameHandler != nil {
            return false
        }
        if (flags & MarkdownPreFlags.hasDiff) != 0 && view.diffFrameHandler != nil {
            return false
        }
        if (flags & MarkdownPreFlags.hasOpenTable) != 0 && view.config.isStreaming {
            return false
        }
        return true
    }

    private func hashDiagramKeys(into h: inout MarkdownPairHasher) {
        hashOptionalKey(view.config.diagramFrameKeyValue, into: &h)
        h.writeUInt64(registry.diagramGeneration)
        let ready = KitMermaid.webReadyGeneration()
        if ready != 0 { h.writeUInt64(ready) }
    }

    private func hashOptionalKey(_ key: UInt64?, into h: inout MarkdownPairHasher) {
        if let key {
            h.writeByte(1)
            h.writeUInt64(key)
        } else {
            h.writeByte(0)
        }
    }

    /// Upstream `code_frame.as_ref().map(|w| (w.frame_key, w.wrap_key))`: present only when a
    /// code wire exists (a code frame, a code wrap callback, or the wrap default).
    private func hashCodeFrameKeys(into h: inout MarkdownPairHasher) {
        h.writeSyntaxGeneration()
        guard view.codeFrameHandler != nil || view.config.codeWrapFn != nil || view.config.wrapCode else {
            h.writeByte(0)
            return
        }
        h.writeByte(1)
        hashOptionalKey(view.config.codeFrameKeyValue, into: &h)
        hashOptionalKey(view.config.codeWrapKeyValue, into: &h)
    }

    private func hashLinkURL(_ url: String, allowIcon: Bool = true, into h: inout MarkdownPairHasher) {
        let isPill = view.config.linkPolicy.hashPill(url, measuring: false, into: &h)
        if !isPill && (view.config.linkPaintFn != nil || view.config.linkLookFn != nil) {
            h.writeLinkStyle(resolvedLinkStyle(url))
        }
        if !isPill, let ringFn = view.config.linkRingFn {
            if let ring = ringFn(url) {
                h.writeByte(1)
                h.writeColor(ring.0)
                h.writeFloat(ring.1)
            } else {
                h.writeByte(0)
            }
        }
        if !view.config.linkKeys.keyedHelp, let helpFn = view.config.linkHelpFn {
            h.writeOptionalString(helpFn(url))
        }
        if allowIcon, !isPill, s.linkIcon != nil, !view.config.linkKeys.keyedFavicon,
           let host = MarkdownLinkIcons.linkHost(url),
           host != "github.com",
           let favFn = view.config.linkFaviconFn {
            h.writeRGBA8Atlas(favFn(url))
        }
    }

    private func canUsePrecomputedInline(flags: UInt8, hasLinks: Bool) -> Bool {
        view.config.emojiFn == nil
            && (view.config.codeLinkMatchFn == nil || (flags & MarkdownPreFlags.hasInlineCode) == 0)
            && (view.config.linkPolicy.allow == nil || !hasLinks)
            && (s.linkIcon == nil || view.config.linkFaviconFn == nil || view.config.linkKeys.keyedFavicon
                || (flags & MarkdownPreFlags.hasInlineCode) == 0 || !hasLinks)
    }

    private func hashInlineDirect(_ inl: MarkdownInline, into h: inout MarkdownPairHasher) -> Bool {
        if inl.spans.contains(where: { $0.style == .math }) { return false }
        let (resolved, codeLinks) = resolveLinks(inl)
        guard canMemoLinks(hasLinks: !resolved.links.isEmpty) else { return false }
        h.writeByte(1)
        h.writeInline(resolved)
        if !resolved.links.isEmpty { hashLinkKeys(into: &h) }
        hashEmoji(inl, into: &h)
        let codeRanges = codeLinks.matched
        let sortedLinks = Self.isLinksSorted(resolved.links)
            ? resolved.links
            : resolved.links.sorted { ($0.start, $0.end) < ($1.start, $1.end) }
        for lk in resolved.links {
            if let c = codeLinkColorIn(start: lk.start, end: lk.end, codeRanges: codeRanges, links: sortedLinks, text: resolved.text) {
                h.writeByte(1)
                h.writeColor(c)
            } else {
                h.writeByte(0)
            }
            hashLinkURL(lk.url, allowIcon: !codeLinks.contains(lk), into: &h)
        }
        return true
    }

    private enum HashBlockStep {
        case block(MarkdownDocBlock, MarkdownBlockMap?)
        case len(Int)
    }

    private func hashBlockDirect(_ rootBlock: MarkdownDocBlock, map rootMap: MarkdownBlockMap?, into h: inout MarkdownPairHasher) -> Bool {
        var stack: [HashBlockStep] = [.block(rootBlock, rootMap)]
        while let step = stack.popLast() {
            switch step {
            case .len(let n):
                h.writeInt(n)
            case let .block(b, mapOpt):
                switch (b, mapOpt) {
                case let (.para(inl), .deepTail(lines, _)):
                    h.writeByte(11)
                    h.writeInt(lines)
                    h.writeString(inl.text)
                case let (.para(inl), _):
                    h.writeByte(1)
                    if !hashInlineDirect(inl, into: &h) { return false }
                case let (.heading(level, inl), _):
                    h.writeByte(2)
                    h.writeInt(level)
                    if !hashInlineDirect(inl, into: &h) { return false }
                case let (.code(code), _):
                    guard canMemoFlags(MarkdownPreFlags.hasCode) else { return false }
                    h.writeByte(3)
                    h.writeBool(view.config.wrapCode)
                    hashCodeFrameKeys(into: &h)
                    h.writeString(code)
                case let (.diff(src), mapVal):
                    guard canMemoFlags(MarkdownPreFlags.hasDiff) else { return false }
                    h.writeSyntaxGeneration()
                    let open: Bool = if case .diff(open: true, _) = mapVal { true } else { false }
                    h.writeByte(4)
                    h.writeBool(open)
                    h.writeString(src)
                case let (.mermaid(src), _):
                    guard canMemoFlags(MarkdownPreFlags.hasMermaid) else { return false }
                    hashDiagramKeys(into: &h)
                    h.writeByte(5)
                    h.writeString(src)
                case (.rule, _):
                    h.writeByte(6)
                case let (.image(src, alt, title), _):
                    guard canMemoFlags(MarkdownPreFlags.hasImage) else { return false }
                    h.writeByte(7)
                    h.writeString(src)
                    h.writeString(alt)
                    h.writeString(title)
                case let (.quote(inner), mapVal):
                    guard canMemoFlags(MarkdownPreFlags.hasQuote) else { return false }
                    let innerMaps: [MarkdownBlockMap] = if case let .quote(m) = mapVal { m } else { [] }
                    h.writeByte(8)
                    h.writeInt(inner.count)
                    for i in stride(from: inner.count - 1, through: 0, by: -1) {
                        stack.append(.block(inner[i], i < innerMaps.count ? innerMaps[i] : nil))
                    }
                case let (.list(start, items), mapVal):
                    let itemMaps: [[MarkdownBlockMap]] = if case let .list(m) = mapVal { m } else { [] }
                    h.writeByte(9)
                    if let st = start { h.writeByte(1); h.writeUInt64(st) } else { h.writeByte(0) }
                    h.writeInt(items.count)
                    for k in stride(from: items.count - 1, through: 0, by: -1) {
                        let item = items[k]
                        let imap = k < itemMaps.count ? itemMaps[k] : []
                        for j in stride(from: item.count - 1, through: 0, by: -1) {
                            stack.append(.block(item[j], j < imap.count ? imap[j] : nil))
                        }
                        stack.append(.len(item.count))
                    }
                case let (.table(t), _):
                    if t.open && view.config.isStreaming { return false }
                    h.writeByte(10)
                    h.writeBool(t.open)
                    h.writeInt(t.align.count)
                    h.writeInt(t.head.count)
                    h.writeInt(t.rows.count)
                    for a in t.align { h.writeAlign(a) }
                    for c in t.head { if !hashInlineDirect(c, into: &h) { return false } }
                    for row in t.rows {
                        h.writeInt(row.count)
                        for c in row { if !hashInlineDirect(c, into: &h) { return false } }
                    }
                }
            }
        }
        return true
    }

    private func hashSources(_ srcs: ArraySlice<MarkdownCodeSource>, into h: inout MarkdownPairHasher) {
        h.writeInt(srcs.count)
        // A frame or wrap callback can depend on the fence ordinal. A preceding
        // sibling may become a fence while this block (or list item) stays identical.
        if !srcs.isEmpty, view.codeFrameHandler != nil || view.config.codeWrapFn != nil || view.diagramFrameHandler != nil {
            h.writeInt(srcs.startIndex)
        }
        for src in srcs {
            h.writeOptionalString(src.language)
            h.writeUInt64(registry.generation(for: src.language))
            h.writeInt(src.length)
            h.writeInt(src.colouredBytes)
            h.writeBool(src.open)
        }
    }

    private func hashTasks(_ tasks: ArraySlice<MarkdownTaskState?>, into h: inout MarkdownPairHasher) {
        h.writeInt(tasks.count)
        for t in tasks {
            if let t {
                h.writeByte(1)
                h.writeByte(t.state.rawValue)
                h.writeInt(t.markerOffset)
            } else {
                h.writeByte(0)
            }
        }
    }

    private func settledBlockDigest(
        _ b: MarkdownDocBlock,
        pre: MarkdownPreBlock?,
        map: MarkdownBlockMap,
        key: String,
        top: Float,
        dir: MarkdownDirection?,
        capProse: Bool,
        srcRange: (at: Int, count: Int),
        taskRange: (at: Int, count: Int)
    ) -> MarkdownDigest128? {
        guard srcRange.at >= 0, srcRange.at + srcRange.count <= doc.sources.count,
              taskRange.at >= 0, taskRange.at + taskRange.count <= doc.tasks.count else { return nil }
        let srcs = doc.sources[srcRange.at..<(srcRange.at + srcRange.count)]
        if srcs.contains(where: \.open) { return nil }
        if srcs.contains(where: { KitMath.isMathFence($0.language) || registry.hooks.hasCodeHook($0.language) }) { return nil }
        let tasks = doc.tasks[taskRange.at..<(taskRange.at + taskRange.count)]
        if view.onTaskHandler != nil && !view.config.areTasksReadOnly && tasks.contains(where: { $0 != nil }) {
            return nil
        }
        var h = MarkdownPairHasher()
        h.writeByte(1)
        h.writeDigest(baseDigest)
        h.writeString(key)
        h.writeFloat(top)
        h.writeDirection(dir)
        h.writeBool(capProse)
        if let p = pre, canUsePrecomputedInline(flags: p.flags, hasLinks: !p.links.isEmpty) {
            guard canMemoFlags(p.flags), canMemoLinks(hasLinks: !p.links.isEmpty) else { return nil }
            h.writeDigest(p.digest)
            if (p.flags & MarkdownPreFlags.hasCode) != 0 {
                h.writeBool(view.config.wrapCode)
                hashCodeFrameKeys(into: &h)
            }
            if (p.flags & MarkdownPreFlags.hasDiff) != 0 { h.writeSyntaxGeneration() }
            if (p.flags & MarkdownPreFlags.hasMermaid) != 0 {
                hashDiagramKeys(into: &h)
            }
            if !p.links.isEmpty { hashLinkKeys(into: &h) }
            for url in p.links { hashLinkURL(url, into: &h) }
        } else {
            guard hashBlockDirect(b, map: map, into: &h) else { return nil }
        }
        hashFlow(flow, into: &h)
        hashSources(srcs, into: &h)
        hashTasks(tasks, into: &h)
        if !view.config.highlightsList.isEmpty {
            h.writeBlockMap(map)
        }
        return h.finish128()
    }

    private func settledItemDigest(
        _ item: [MarkdownDocBlock],
        pre: MarkdownPreItem?,
        imap: [MarkdownBlockMap],
        srcRange: (at: Int, count: Int),
        taskRange: (at: Int, count: Int)
    ) -> MarkdownDigest128? {
        guard srcRange.at >= 0, srcRange.at + srcRange.count <= doc.sources.count,
              taskRange.at >= 0, taskRange.at + taskRange.count <= doc.tasks.count else { return nil }
        let srcs = doc.sources[srcRange.at..<(srcRange.at + srcRange.count)]
        if srcs.contains(where: \.open) { return nil }
        if srcs.contains(where: { KitMath.isMathFence($0.language) || registry.hooks.hasCodeHook($0.language) }) { return nil }
        let tasks = doc.tasks[taskRange.at..<(taskRange.at + taskRange.count)]
        if view.onTaskHandler != nil && !view.config.areTasksReadOnly && tasks.contains(where: { $0 != nil }) {
            return nil
        }
        var h = MarkdownPairHasher()
        h.writeByte(2)
        h.writeDigest(baseDigest)
        if let p = pre, canUsePrecomputedInline(flags: p.flags, hasLinks: !p.links.isEmpty) {
            guard canMemoFlags(p.flags), canMemoLinks(hasLinks: !p.links.isEmpty) else { return nil }
            h.writeDigest(p.digest)
            if (p.flags & MarkdownPreFlags.hasCode) != 0 {
                h.writeBool(view.config.wrapCode)
                hashCodeFrameKeys(into: &h)
            }
            if (p.flags & MarkdownPreFlags.hasDiff) != 0 { h.writeSyntaxGeneration() }
            if (p.flags & MarkdownPreFlags.hasMermaid) != 0 {
                hashDiagramKeys(into: &h)
            }
            if !p.links.isEmpty { hashLinkKeys(into: &h) }
            for url in p.links { hashLinkURL(url, into: &h) }
        } else {
            h.writeInt(item.count)
            for (j, b) in item.enumerated() {
                guard hashBlockDirect(b, map: j < imap.count ? imap[j] : nil, into: &h) else { return nil }
            }
        }
        hashFlow(flow, into: &h)
        hashSources(srcs, into: &h)
        hashTasks(tasks, into: &h)
        if !view.config.highlightsList.isEmpty {
            h.writeInt(imap.count)
            for m in imap { h.writeBlockMap(m) }
        }
        return h.finish128()
    }

    private func settledCodeCardDigest(_ code: String, source: MarkdownCodeSource?, map: MarkdownSpanMap?, wrapped: Bool) -> MarkdownDigest128? {
        guard view.config.syntaxHighlighter.isBuiltin, source?.open != true else { return nil }
        var h = MarkdownPairHasher()
        h.writeByte(3)
        h.writeDigest(baseDigest)
        h.writeSyntaxGeneration()
        h.writeBool(wrapped)
        h.writeString(code)
        if let src = source {
            h.writeByte(1)
            h.writeOptionalString(src.language)
            h.writeInt(src.length)
            h.writeInt(src.colouredBytes)
            h.writeBool(src.open)
        } else {
            h.writeByte(0)
        }
        if !view.config.highlightsList.isEmpty, let m = map {
            h.writeSpanMap(m)
        }
        return h.finish128()
    }

    private func settledDiffCardDigest(_ src: String, open: Bool, map: MarkdownSpanMap?) -> MarkdownDigest128? {
        guard !open else { return nil }
        var h = MarkdownPairHasher()
        h.writeByte(6)
        h.writeDigest(baseDigest)
        h.writeSyntaxGeneration()
        h.writeString(src)
        if !view.config.highlightsList.isEmpty, let m = map {
            h.writeSpanMap(m)
        }
        return h.finish128()
    }

    private func settledMathCardDigest(_ code: String, ink: Color, avail: Float?, renderedId: UInt64) -> MarkdownDigest128 {
        var h = MarkdownPairHasher()
        h.writeByte(5)
        h.writeDigest(baseDigest)
        h.writeColor(ink)
        h.writeOptionalFloat(avail)
        h.writeUInt64(renderedId)
        h.writeString(code)
        return h.finish128()
    }

    private func settledTableRowDigest(
        cells: [MarkdownInline],
        pre: MarkdownPreRow?,
        maps: [MarkdownSpanMap],
        align: [MarkdownTableAlign],
        tableDir: MarkdownDirection?,
        natural: [Float],
        minWidths: [Float],
        widths: [Float]?,
        font: TextStyle,
        color: Color,
        pad: [Float],
        cellRoleTag: UInt8,
        key: String,
        extraTag: UInt8,
        extraBool: Bool = false,
        extraA: Float = 0,
        extraB: Float = 0,
        liveCols: Bool = false
    ) -> MarkdownDigest128? {
        var h = MarkdownPairHasher()
        guard view.canMemoInline else { return nil }
        h.writeByte(4)
        h.writeDigest(baseDigest)
        if view.inlineTextHandler != nil { hashFlow(flow, into: &h) }
        h.writeByte(cellRoleTag)
        h.writeString(key)
        h.writeByte(extraTag)
        h.writeBool(extraBool)
        h.writeFloat(extraA)
        h.writeFloat(extraB)
        h.writeBool(liveCols)
        h.writeTextStyle(font)
        h.writeColor(color)
        h.writeInt(pad.count)
        for p in pad { h.writeFloat(p) }
        h.writeDirection(tableDir)
        if let p = pre, canUsePrecomputedInline(flags: p.flags, hasLinks: !p.links.isEmpty) {
            guard canMemoFlags(p.flags), canMemoLinks(hasLinks: !p.links.isEmpty) else { return nil }
            h.writeDigest(p.digest)
            if !p.links.isEmpty { hashLinkKeys(into: &h) }
            for url in p.links { hashLinkURL(url, into: &h) }
        } else {
            h.writeInt(cells.count)
            for c in cells {
                guard hashInlineDirect(c, into: &h) else { return nil }
            }
        }
        h.writeInt(align.count)
        for a in align { h.writeAlign(a) }
        h.writeInt(natural.count)
        for w in natural { h.writeFloat(w) }
        h.writeInt(minWidths.count)
        for w in minWidths { h.writeFloat(w) }
        if let ws = widths {
            h.writeByte(1)
            h.writeInt(ws.count)
            for w in ws { h.writeFloat(w) }
        } else {
            h.writeByte(0)
        }
        if !view.config.highlightsList.isEmpty {
            h.writeInt(maps.count)
            for m in maps { h.writeSpanMap(m) }
        }
        return h.finish128()
    }

    private func hashTableWidthStyle(into h: inout MarkdownPairHasher, epoch: UInt64) {
        h.writeFloat(s.inlineCodeScale)
        h.writeFloat(s.inlineCodeWeight)
        h.writeFloat(s.inlineCodePad)
        h.writeTextStyle(s.codeBlock)
        h.writeBool(s.shortcutKeycaps)
        if s.shortcutKeycaps { h.writeTextStyle(s.body) }
        h.writeFloat(s.strongWeight)
        h.writeUInt64(epoch)
    }

    /// The block digest already covers every cell. Use it only when sizing
    /// cannot depend on the current result of a per-URL callback.
    private func tableWidthDigest(
        _ block: MarkdownPreBlock, head: TextStyle, body: TextStyle, epoch: UInt64,
        key: MarkdownPairHasher
    ) -> MarkdownDigest128? {
        let links = !block.links.isEmpty
        guard canUsePrecomputedInline(flags: block.flags, hasLinks: links) else { return nil }
        let policy = view.config.linkPolicy
        if links && (view.config.linkLookFn != nil || view.config.linkPaintFn != nil ||
                     (policy.pill != nil && policy.key == nil)) { return nil }
        var h = key
        h.writeByte(1)
        h.writeDigest(block.digest)
        h.writeTextStyle(head)
        h.writeTextStyle(body)
        hashTableWidthStyle(into: &h, epoch: epoch)
        policy.hashPillKey(into: &h)
        if view.inlineTextHandler != nil {
            h.writeDigest(baseDigest)
            h.writeColor(s.tableHeadText)
            h.writeColor(s.text)
            hashFlow(flow, into: &h)
        }
        return h.finish128()
    }

    private func tableRowWidthKey(
        cells: [MarkdownInline],
        pre: MarkdownPreRow?,
        colCount n: Int,
        font: TextStyle,
        epoch: UInt64,
        header: Bool = false
    ) -> MarkdownDigest128 {
        var h = MarkdownPairHasher()
        if view.inlineTextHandler != nil {
            h.writeDigest(baseDigest)
            hashFlow(flow, into: &h)
            h.writeBool(header)
        }
        h.writeInt(n)
        h.writeTextStyle(font)
        hashTableWidthStyle(into: &h, epoch: epoch)
        h.writeInt(min(cells.count, n))
        func hashWidths(_ urls: some Sequence<String>) {
            view.config.linkPolicy.hashPillKey(into: &h)
            for url in urls {
                if view.config.linkPolicy.hashPill(url, measuring: true, into: &h) { continue }
                if view.config.linkPaintFn != nil || view.config.linkLookFn != nil {
                    h.writeLinkMetrics(resolvedLinkStyle(url))
                }
            }
        }
        if let p = pre, cells.count <= n, canUsePrecomputedInline(flags: p.flags, hasLinks: !p.links.isEmpty) {
            h.writeDigest(p.digest)
            if !p.links.isEmpty { hashWidths(p.links) }
        } else {
            for j in 0..<min(cells.count, n) {
                let (resolved, _) = resolveLinks(cells[j])
                h.writeInline(resolved)
                hashEmoji(cells[j], into: &h)
                if !resolved.links.isEmpty { hashWidths(resolved.links.lazy.map(\.url)) }
            }
        }
        return h.finish128()
    }

    // MARK: Iterative Frame-Stack Block / Quote / List Renderer (`render/blocks.rs`)

    private func isProseBlock(_ b: MarkdownDocBlock) -> Bool {
        switch b {
        case .para, .heading, .list, .quote: return true
        default: return false
        }
    }

    private func capProseWidth(_ node: El<State>, width: Float?, center: Bool) -> El<State> {
        guard let w = width else { return node }
        return center ? node.maxW(w).selfCenter() : node.maxW(w)
    }

    /// A keyed frame owns its key. Give the enclosing block its own node only
    /// in this case, keeping unkeyed blocks at their original depth.
    private func finishBlockEl(
        _ child: El<State>, direction: MarkdownDirection?, cap: Bool, key: String, top: Float
    ) -> El<State> {
        var block: El<State> = child.keyRef() == nil ? child : col().wFull().child(child)
        block.setMarkdownDirection(direction)
        block = capProseWidth(block, width: cap ? s.proseWidth : nil, center: s.proseCenter).key(key)
        return top > 0 ? block.mt(top) : block
    }

    private func listContainer(start: UInt64?) -> El<State> {
        let c: El<State> = col().role(.list).wFull()
        return start.map { c.listStart($0) } ?? c
    }

    @inline(never)
    private func unmemoisedBlock(
        _ b: MarkdownDocBlock,
        pre: MarkdownPreBlock?,
        map: MarkdownBlockMap,
        quotePlainCache: inout MarkdownPlain.QuotePlainCache,
        topLevel: Bool
    ) -> El<State> {
        switch b {
        case let .quote(inner):
            let innerMaps = map.quoteMaps ?? []
            let saved = flow
            let firstTask = nextTask
            flow = FlowState(
                lists: saved.lists, quoted: true,
                inset: saved.inset + s.quote.width + s.quote.pad,
                ink: s.quote.text ?? saved.ink,
                cols: saved.cols,
                lead: saved.lead
            )
            let qFrame = QuoteFrame(
                quotePre: pre,
                inner: inner,
                innerPre: pre?.inner,
                innerMaps: innerMaps,
                savedFlow: saved,
                firstTask: firstTask,
                quoteDir: blockDir(b, pre: pre)
            )
            let bFrame = BlocksFrame(
                blocks: inner,
                pre: pre?.inner,
                maps: innerMaps,
                names: renderedKeys(count: inner.count, keys: []),
                topLevel: false,
                inItem: false,
                openTail: false,
                allowMemo: false,
                lastDir: nil,
                curCol: col().wFull()
            )
            return runFrames(initial: [.quote(qFrame), .blocks(bFrame)], quotePlainCache: &quotePlainCache)
        case let .list(start, items):
            let itemMaps = map.listMaps ?? []
            let saved = flow
            let (indent, space) = s.listColumn(start: start, count: items.count, nested: saved.lists > 0)
            let lFrame = ListFrame(
                start: start,
                items: items,
                preItems: pre?.items,
                itemMaps: itemMaps,
                savedFlow: saved,
                indent: indent,
                space: space,
                openTail: false,
                allowMemo: false,
                listDir: blockDir(b, pre: pre),
                listCol: listContainer(start: start)
            )
            return runFrames(initial: [.list(lFrame)], quotePlainCache: &quotePlainCache)
        default:
            return leafBlock(b, pre: pre, map: map, topLevel: topLevel)
        }
    }

    @inline(never)
    private func runFrames(
        initial: [RenderFrame],
        quotePlainCache: inout MarkdownPlain.QuotePlainCache
    ) -> El<State> {
        var stack = initial
        var ret: El<State>? = nil

        while let top = stack.last {
            switch top {
            case .blocks(let frame):
                stepBlocksFrame(frame, stack: &stack, ret: &ret)
            case .quote(let frame):
                stack.removeLast()
                ret = finishQuoteFrame(frame, drawn: ret ?? col().wFull(), quotePlainCache: &quotePlainCache)
            case .list(let frame):
                stepListFrame(frame, stack: &stack, ret: &ret)
            }
        }
        return ret ?? col().wFull()
    }

    @inline(never)
    private func buildMemoisedBlock(
        _ b: MarkdownDocBlock,
        pre pb: MarkdownPreBlock?,
        map: MarkdownBlockMap,
        key: String,
        top: Float,
        prose: Bool,
        capProse: Bool,
        topLevel: Bool,
        dir: MarkdownDirection?,
        srcAt: Int,
        srcN: Int,
        taskAt: Int,
        taskN: Int,
        digest: MarkdownDigest128
    ) -> El<State> {
        let diffAt = nextDiff
        let diffN = pb.map { Int($0.diffN) } ?? MarkdownMemoMeta.sourceCount(b, diffs: true)
        Markdown.noteMemoLookup()
        let cachedEl = cachedSubtree(digest) {
            Markdown.noteBlockBuild()
            self.nextDiff = diffAt
            self.nextSource = srcAt
            self.nextTask = taskAt
            var subQpc: MarkdownPlain.QuotePlainCache = [:]
            let childEl = self.unmemoisedBlock(b, pre: pb, map: map, quotePlainCache: &subQpc, topLevel: topLevel)
            assert(self.nextDiff == diffAt + diffN)
            assert(self.nextSource == srcAt + srcN)
            assert(self.nextTask == taskAt + taskN)
            return self.finishBlockEl(childEl, direction: prose ? dir : nil, cap: capProse, key: key, top: top)
        }
        nextDiff = diffAt + diffN
        nextSource = srcAt + srcN
        nextTask = taskAt + taskN
        return cachedEl
    }

    @inline(never)
    private func stepBlocksFrame(
        _ frame: BlocksFrame,
        stack: inout [RenderFrame],
        ret: inout El<State>?
    ) {
        if let childEl = ret {
            ret = nil
            if let p = frame.pending {
                frame.pending = nil
                let direction = p.prose ? p.own ?? frame.lastDir : nil
                if let own = p.own { frame.lastDir = own }
                frame.curCol.children.append(finishBlockEl(
                    childEl, direction: direction, cap: p.capProse, key: p.key, top: p.top
                ))
            }
            return
        }

        while frame.idx < frame.end {
            let i = frame.idx
            frame.idx += 1
            let b = frame.blocks[i]
            if view.config.isStreaming, case let .code(codeStr) = b, codeStr.isEmpty {
                if nextSource < doc.sources.count, doc.sources[nextSource].open, doc.sources[nextSource].length == 0 {
                    nextSource += 1
                    continue
                }
            }

            let (mt, mb) = collapsed(b, index: i, inItem: frame.inItem)
            let top: Float
            if i == 0 {
                top = 0
            } else {
                switch b {
                case .heading, .rule, .image: top = max(mt, frame.prevMb)
                default: top = frame.afterHeading ? frame.prevMb : max(mt, frame.prevMb)
                }
            }
            frame.prevMb = mb
            if case .heading = b { frame.afterHeading = true } else { frame.afterHeading = false }

            let key = frame.names.isEmpty ? "b\(i)" : frame.names[i]
            if frame.topLevel {
                currentBlockKey = key
                currentTopBlock = i
            }
            if i > 0 { flow.lead = nil }

            let pb: MarkdownPreBlock? = frame.pre.flatMap { i < $0.count ? $0[i] : nil }
            let own = blockDir(b, pre: pb)
            let prose: Bool = switch b {
            case .code, .diff, .mermaid, .image, .rule: false
            default: true
            }
            let isTable: Bool = if case .table = b { true } else { false }
            let capProse = frame.topLevel && (isProseBlock(b) || (s.proseCenter && !isTable))
            let dir: MarkdownDirection? = prose ? (own ?? frame.lastDir) : nil
            let map: MarkdownBlockMap = i < frame.maps.count ? frame.maps[i] : .none
            let childOpenTail = frame.openTail && (i + 1 == frame.blocks.count)
            let isDeepTail: Bool = if case .para = b, case .deepTail = map { true } else { false }
            let isPara: Bool = if case .para = b { true } else { false }
            let attachTrailing = frame.topLevel
                && (i + 1 == frame.blocks.count)
                && isPara
                && !isDeepTail
                && trailingLastLine != nil
            let canMemoHere = frame.allowMemo
                && !childOpenTail
                && !(view.config.isStreaming && isDeepTail)
                && !attachTrailing

            if canMemoHere {
                let srcAt = nextSource
                let srcN = pb.map { Int($0.srcN) } ?? MarkdownMemoMeta.sourceCount(b)
                let taskAt = nextTask
                let taskN = pb.map { Int($0.taskN) } ?? MarkdownMemoMeta.taskCount(b)
                if let digest = settledBlockDigest(
                    b, pre: pb, map: map, key: key, top: top, dir: dir, capProse: capProse,
                    srcRange: (srcAt, srcN), taskRange: (taskAt, taskN)
                ) {
                    let cachedEl = buildMemoisedBlock(
                        b, pre: pb, map: map, key: key, top: top, prose: prose, capProse: capProse,
                        topLevel: frame.topLevel, dir: dir,
                        srcAt: srcAt, srcN: srcN, taskAt: taskAt, taskN: taskN, digest: digest
                    )
                    if let own { frame.lastDir = own }
                    frame.curCol.children.append(cachedEl)
                    continue
                }
            }

            switch b {
            case let .quote(inner):
                frame.pending = (key: key, top: top, prose: prose, capProse: capProse, own: own)
                let innerMaps = map.quoteMaps ?? []
                let saved = flow
                let firstTask = nextTask
                flow = FlowState(
                    lists: saved.lists, quoted: true,
                    inset: saved.inset + s.quote.width + s.quote.pad,
                    ink: s.quote.text ?? saved.ink,
                    cols: saved.cols,
                    lead: saved.lead
                )
                stack.append(.quote(QuoteFrame(
                    quotePre: pb,
                    inner: inner,
                    innerPre: pb?.inner,
                    innerMaps: innerMaps,
                    savedFlow: saved,
                    firstTask: firstTask,
                    quoteDir: own
                )))
                stack.append(.blocks(BlocksFrame(
                    blocks: inner,
                    pre: pb?.inner,
                    maps: innerMaps,
                    names: renderedKeys(count: inner.count, keys: []),
                    topLevel: false,
                    inItem: false,
                    openTail: childOpenTail,
                    allowMemo: frame.allowMemo,
                    lastDir: nil,
                    curCol: col().wFull()
                )))
                return
            case let .list(start, items):
                frame.pending = (key: key, top: top, prose: prose, capProse: capProse, own: own)
                let itemMaps = map.listMaps ?? []
                let saved = flow
                let (indent, space) = s.listColumn(start: start, count: items.count, nested: saved.lists > 0)
                stack.append(.list(ListFrame(
                    start: start,
                    items: items,
                    preItems: pb?.items,
                    itemMaps: itemMaps,
                    savedFlow: saved,
                    indent: indent,
                    space: space,
                    openTail: childOpenTail,
                    allowMemo: frame.allowMemo,
                    listDir: own,
                    listCol: listContainer(start: start)
                )))
                return
            default:
                var drawn = leafBlock(b, pre: pb, map: map, topLevel: frame.topLevel, openTail: childOpenTail, blockKey: key)
                if childOpenTail, isPara, let lines = view.config.revealLineCount {
                    let line = s.body.linePx()
                    let fade = lines.rounded(.down) < lines ? line * 0.75 : 0
                    drawn = col().wFull().maxH(lines * line).clipFade(bottom: fade).child(drawn)
                }
                if attachTrailing, let trailing = trailingLastLine {
                    trailingLastLine = nil
                    drawn = drawn.trailingOnLastLine(trailing.gap, trailing.child)
                }
                if let own { frame.lastDir = own }
                frame.curCol.children.append(finishBlockEl(
                    drawn, direction: prose ? dir : nil, cap: capProse, key: key, top: top
                ))
            }
        }

        stack.removeLast()
        if frame.topLevel, frame.end == frame.blocks.count, let trailing = trailingLastLine {
            trailingLastLine = nil
            let mt: Float = frame.blocks.isEmpty ? 0.0 : 4.0
            let cap: Bool = frame.blocks.last.map { lastBlock in
                let lastIsTable: Bool = if case .table = lastBlock { true } else { false }
                return isProseBlock(lastBlock) || (s.proseCenter && !lastIsTable)
            } ?? false
            let trailingRow: El<State> = capProseWidth(
                row().wFull().justifyEnd().child(trailing.child),
                width: cap ? s.proseWidth : nil,
                center: s.proseCenter
            ).mt(mt)
            frame.curCol.children.append(trailingRow)
        }
        ret = frame.curCol
    }

    @inline(never)
    private func finishQuoteFrame(
        _ frame: QuoteFrame,
        drawn: El<State>,
        quotePlainCache: inout MarkdownPlain.QuotePlainCache
    ) -> El<State> {
        flow = frame.savedFlow
        let qEl: El<State> = row()
            .role(.blockquote)
            .wFull()
            .child(el().w(s.quote.width).hFull().rounded(min(s.quote.width / 2.0, 1.0)).bg(s.quoteRule))
            .child(drawn.shrink(1).pl(s.quote.pad))
            .markdownDirection(frame.quoteDir)
        if let qFrame = view.quoteFrameHandler {
            var tIdx = frame.firstTask
            let plain = MarkdownPlain.renderCached(
                quotePre: frame.quotePre,
                blocks: frame.inner,
                maps: frame.innerMaps,
                pre: frame.innerPre,
                tasks: doc.tasks,
                nextTask: &tIdx,
                cols: frame.savedFlow.cols,
                lists: frame.savedFlow.lists,
                cache: &quotePlainCache
            )
            return qFrame(qEl, MarkdownQuoteFrameContext(text: plain))
        }
        return qEl
    }

    @inline(never)
    private func buildMemoisedListItem(
        frame: ListFrame, index: Int, gap: Float, task: MarkdownTaskState?,
        item: [MarkdownDocBlock],
        ipre: MarkdownPreItem?,
        imap: [MarkdownBlockMap],
        srcAt: Int,
        srcN: Int,
        taskAt: Int,
        taskN: Int,
        digest: MarkdownDigest128
    ) -> El<State> {
        let diffAt = nextDiff
        let diffN = ipre.map { Int($0.diffN) }
            ?? item.reduce(0) { $0 + MarkdownMemoMeta.sourceCount($1, diffs: true) }
        let direction = ipre.map(\.dir) ?? MarkdownBidi.blocksDirection(item)
        var key = MarkdownPairHasher()
        key.writeByte(4)
        key.writeDigest(digest)
        key.writeInt(index)
        key.writeFloat(gap)
        key.writeFloat(frame.indent)
        key.writeDirection(direction)
        key.writeBool(frame.start != nil)
        if let first = frame.start { key.writeUInt64(first) }
        key.writeBool(task != nil)
        if let task { key.writeByte(task.state.rawValue) }
        let result = cachedSubtree(key.finish128()) {
            Markdown.noteBlockBuild()
            self.nextDiff = diffAt
            self.nextSource = srcAt
            self.nextTask = taskAt
            var subQpc: MarkdownPlain.QuotePlainCache = [:]
            let itemFrame = BlocksFrame(
                blocks: item,
                pre: ipre?.inner,
                maps: imap,
                names: self.renderedKeys(count: item.count, keys: []),
                topLevel: false,
                inItem: true,
                openTail: false,
                allowMemo: false,
                lastDir: nil,
                curCol: col().wFull()
            )
            let body = self.runFrames(initial: [.blocks(itemFrame)], quotePlainCache: &subQpc)
            assert(self.nextDiff == diffAt + diffN)
            assert(self.nextSource == srcAt + srcN)
            assert(self.nextTask == taskAt + taskN)
            let itemRow: El<State>
            if let task {
                itemRow = self.renderTaskItemBody(
                    k: index, n: 0, indent: frame.indent, item: item, itemBody: body,
                    markerOffset: task.markerOffset, state: task.state)
            } else {
                let raw = self.withReveal(self.renderListMarker(
                    start: frame.start, k: index, indent: frame.indent, space: &frame.space))
                let marker = frame.start != nil ? raw.role("list-marker") : raw.a11yHidden()
                itemRow = row().key(markdownItemKey(index)).role(.listItem).wFull()
                    .child(marker).child(body.shrink(1))
            }
            let directed = itemRow.markdownDirection(direction)
            return gap > 0 ? directed.mt(gap) : directed
        }
        nextDiff = diffAt + diffN
        nextSource = srcAt + srcN
        nextTask = taskAt + taskN
        // The set grows as tokens arrive. Keep the accessibility count out
        // of the cached element and refresh it even on a cache hit.
        return result.positionInSet(index + 1, size: frame.realN)
    }

    @inline(never)
    private func stepListFrame(
        _ frame: ListFrame,
        stack: inout [RenderFrame],
        ret: inout El<State>?
    ) {
        if let itemBody = ret {
            ret = nil
            if let p = frame.pendingItem {
                frame.pendingItem = nil
                let rowEl: El<State>
                if p.isDeepTail {
                    rowEl = row().key(markdownItemKey(p.k)).wFull().pl(frame.indent).child(itemBody.shrink(1))
                } else if let task = p.task {
                    rowEl = renderTaskItemBody(
                        k: p.k, n: frame.realN, indent: frame.indent, item: frame.items[p.k],
                        itemBody: itemBody, markerOffset: task.markerOffset, state: task.state
                    )
                } else {
                    let rawMarker = withReveal(renderListMarker(start: frame.start, k: p.k, indent: frame.indent, space: &frame.space))
                    let marker = frame.start != nil ? rawMarker.role("list-marker") : rawMarker.a11yHidden()
                    rowEl = row()
                        .key(markdownItemKey(p.k))
                        .role(.listItem)
                        .positionInSet(p.k + 1, size: frame.realN)
                        .wFull()
                        .child(marker)
                        .child(itemBody.shrink(1))
                }
                // A neutral item inherits its list. Otherwise place the marker
                // alongside the item’s own leading edge, also for task controls.
                let metadata = frame.preItems.flatMap { p.k < $0.count ? $0[p.k] : nil }
                let direction = metadata.map(\.dir) ?? MarkdownBidi.blocksDirection(frame.items[p.k])
                let item = rowEl.markdownDirection(direction)
                frame.listCol.children.append(p.gapMt > 0 ? item.mt(p.gapMt) : item)
            }
            return
        }

        while frame.idx < frame.items.count {
            let k = frame.idx
            frame.idx += 1
            let item = frame.items[k]
            let ipre: MarkdownPreItem? = frame.preItems.flatMap { k < $0.count ? $0[k] : nil }
            let imap = k < frame.itemMaps.count ? frame.itemMaps[k] : []
            let isDeepTail: Bool = imap.count == 1 && ({ if case .deepTail = imap[0] { return true }; return false }())
            let itemOpenTail = frame.openTail && (k + 1 == frame.items.count)
            let gapMt = listItemGap(items: frame.items, k: k)
            let taskIdx = nextTask
            nextTask = taskIdx + 1

            if isDeepTail {
                flow = FlowState(
                    lists: frame.savedFlow.lists + 1, quoted: frame.savedFlow.quoted,
                    inset: frame.savedFlow.inset + frame.indent,
                    ink: frame.savedFlow.ink,
                    cols: frame.savedFlow.cols,
                    lead: nil
                )
                frame.pendingItem = (k: k, gapMt: gapMt, task: nil, isDeepTail: true)
                stack.append(.blocks(BlocksFrame(
                    blocks: item,
                    pre: ipre?.inner,
                    maps: imap,
                    names: renderedKeys(count: item.count, keys: []),
                    topLevel: false,
                    inItem: true,
                    openTail: itemOpenTail,
                    allowMemo: false,
                    lastDir: nil,
                    curCol: col().wFull()
                )))
                return
            }

            let task: MarkdownTaskState? = taskIdx < doc.tasks.count ? doc.tasks[taskIdx] : nil
            let lead: Lead
            if let task {
                lead = .task(task.state)
            } else if let start = frame.start {
                lead = .number(start + min(UInt64.max - start, UInt64(k)))
            } else {
                lead = .bullet
            }
            let itemInset: Float = task != nil ? s.taskInset(indent: frame.indent) : frame.indent
            let beforeBreaks: UInt8 = (k == 0 && frame.savedFlow.lists == 0) ? 2 : 1
            flow = FlowState(
                lists: frame.savedFlow.lists + 1, quoted: frame.savedFlow.quoted,
                inset: frame.savedFlow.inset + itemInset,
                ink: frame.savedFlow.ink,
                cols: frame.savedFlow.cols + lead.width,
                lead: (frame.savedFlow.cols, lead, beforeBreaks)
            )

            let stableTask = task == nil || view.onTaskHandler == nil || view.config.areTasksReadOnly
            if stableTask && frame.allowMemo && !itemOpenTail {
                let srcAt = nextSource
                let srcN = ipre.map { Int($0.srcN) } ?? item.reduce(0) { $0 + MarkdownMemoMeta.sourceCount($1) }
                let taskAt = nextTask
                let taskN = ipre.map { Int($0.taskN) } ?? item.reduce(0) { $0 + MarkdownMemoMeta.taskCount($1) }
                if let digest = settledItemDigest(
                    item, pre: ipre, imap: imap,
                    srcRange: (srcAt, srcN), taskRange: (taskAt, taskN)
                ) {
                    let element = buildMemoisedListItem(
                        frame: frame, index: k, gap: gapMt, task: task,
                        item: item, ipre: ipre, imap: imap,
                        srcAt: srcAt, srcN: srcN, taskAt: taskAt, taskN: taskN, digest: digest
                    )
                    frame.listCol.children.append(element)
                    continue
                }
            }

            frame.pendingItem = (k: k, gapMt: gapMt, task: task, isDeepTail: false)
            stack.append(.blocks(BlocksFrame(
                blocks: item,
                pre: ipre?.inner,
                maps: imap,
                names: renderedKeys(count: item.count, keys: []),
                topLevel: false,
                inItem: true,
                openTail: itemOpenTail,
                allowMemo: frame.allowMemo,
                lastDir: nil,
                curCol: col().wFull()
            )))
            return
        }

        stack.removeLast()
        flow = frame.savedFlow
        ret = frame.listCol.markdownDirection(frame.listDir)
    }

    private func renderListMarker(start: UInt64?, k: Int, indent: Float, space: inout Float?) -> El<State> {
        if start == nil && s.listOutside {
            return el().w(indent).h(s.body.linePx()).child(el().outsideListDisc(s.body).bg(s.muted))
        }
        let label = start.map { "\($0 + min(UInt64.max - $0, UInt64(k)))." } ?? "•"
        let font = start != nil ? s.body.tabularNums(true) : s.body
        let words: El<State> = text(label).font(font).color(s.muted).exactLines().w(indent)
        if s.listOutside {
            let sp: Float
            if let cached = space {
                sp = cached
            } else {
                sp = s.listMarkerSpace()
                space = sp
            }
            return words.textAlign(.trailing).pr(sp)
        }
        return words.textAlign(.center)
    }

    /// Renders a past-bound deep-tail block as one selectable, searchable, copyable plain card
    /// preceded by a visible, unselectable `RuneLabel.moreNestedLines(lines)` marker (`#1122`).
    private func renderDeepTail(_ inl: MarkdownInline, lines: Int, map: MarkdownSpanMap) -> El<State> {
        let chunkCap = 32 * 1024
        let pad = String(repeating: " ", count: flow.cols)
        let label = RuneLabels.shared.label(for: .moreNestedLines(lines))
        let header: El<State> = el()
            .key("more")
            .role(.group)
            .label(label)
            .wFull()
            .child(withReveal(text(label)).font(s.codeBlock).color(s.muted).wFull().a11yHidden())
        let allHl = makeTextHighlights(for: inl.text, map: map)
        let ink = flow.ink ?? s.text
        var card: El<State> = col()
            .key("deep-tail")
            .wFull()
            .gap(4)
            .px(10)
            .py(8)
            .rounded(s.codeBlockRadius)
            .bg(s.codeBlockFill)
            .border(0.5, s.codeBlockBorder)
            .borderLayout()
            .child(header)

        let full = inl.text
        let fullBytes = Array(full.utf8)
        var start = 0
        var chunkIdx = 0
        while start < fullBytes.count || chunkIdx == 0 {
            let maxEnd = min(start + chunkCap, fullBytes.count)
            let end: Int
            if maxEnd == fullBytes.count {
                end = fullBytes.count
            } else if let relNl = fullBytes[start..<maxEnd].lastIndex(of: 0x0A) {
                end = relNl
            } else {
                let floored = floorUTF8Boundary(full, byte: maxEnd)
                end = floored > start ? floored : ceilUTF8Boundary(full, byte: maxEnd + 1)
            }
            let slice = utf8Slice(full, range: start..<end) ?? ""
            let chunkHl: [TextHighlight] = allHl.compactMap { h in
                let a = max(h.byteRange.lowerBound, start)
                let b = min(h.byteRange.upperBound, end)
                guard a < b else { return nil }
                var copy = h
                copy.byteRange = (a - start)..<(b - start)
                return copy
            }
            let isLast = end >= fullBytes.count
            var chunkNode = tabbedRich(slice, highlights: chunkHl, style: s.codeBlock, color: ink).wrapGreedy()
            if view.config.wrapAnywhere { chunkNode = chunkNode.wrapAnywhere() }
            let rawNode = withReveal(chunkNode)
                .wFull()
                .copyPrefix(pad)
                .copyBreaks(chunkIdx == 0 ? 2 : 1, isLast ? 2 : 1)
            let node = applySelect(rawNode).key("c\(chunkIdx)")
            card.children.append(node)
            chunkIdx += 1
            if isLast { break }
            start = (end < fullBytes.count && fullBytes[end] == 0x0A) ? (end + 1) : end
        }
        return card
    }

    private func leafBlock(
        _ b: MarkdownDocBlock, pre: MarkdownPreBlock?, map: MarkdownBlockMap,
        topLevel: Bool, openTail: Bool = false, blockKey: String = ""
    ) -> El<State> {
        if openTail {
            switch b {
            case .para: break
            default: tail.clear()
            }
        }
        let capW = (s.proseCenter || !topLevel) ? s.proseWidth : nil
        let effW: Float? = switch (s.textWidth, capW) {
        case let (w?, pw?): min(w, pw)
        case let (w?, nil): w
        case let (nil, pw?): pw
        case (nil, nil): nil
        }
        if case let .para(inl) = b, case let .deepTail(lines, tailMap) = map {
            return renderDeepTail(inl, lines: lines, map: tailMap)
        }
        let inlMap: MarkdownSpanMap? = if case let .inline(m) = map { m } else { nil }
        let codeMap: MarkdownSpanMap? = switch map {
        case let .code(m), let .diff(_, m): m
        default: nil
        }

        switch b {
        case let .para(inl):
            let greedy = openTail && tail.greedy(
                view.config, topBlock: currentTopBlock, blockKey: blockKey, lists: flow.lists,
                quoted: flow.quoted, map: inlMap, text: inl.text
            )
            return renderPara(inl, map: inlMap, font: s.body, color: flow.ink ?? s.text, greedy: greedy)

        case let .heading(lvl, inl):
            let clamped = min(max(lvl, 1), 4) - 1
            let hFont = s.headings[clamped]
            let hColor = s.headingColor ?? (lvl >= 4 ? s.muted : s.text)
            return renderPara(inl, map: inlMap, font: hFont, color: hColor, kind: .heading(lvl))
                .headingLevel(lvl)

        case let .code(code):
            let idx = nextSource
            nextSource += 1
            let srcMeta = (idx < doc.sources.count && doc.sources[idx].length == code.utf8.count) ? doc.sources[idx] : nil
            if let language = srcMeta?.language {
                let context = fenceContext(language, index: idx, open: srcMeta?.open == true, width: effW)
                if let renderer = view.config.rendererOverrides?.codeRenderer(language, open: context.open)
                    ?? registry.hooks.codeRenderer(language, open: context.open) {
                    if let card = renderer(code, context) { return liftFence(card) }
                } else {
                    if !context.open, KitMath.isMathFence(language),
                       case let .ready(rendered) = KitMath.pollOrEnqueue(
                        code, bodyPt: s.body.size, ink: context.ink, scale: s.mathScale
                       ) {
                        let avail = context.availableWidth
                        let digest = settledMathCardDigest(code, ink: context.ink, avail: avail, renderedId: rendered.id)
                        return cachedSubtree(digest) {
                            Markdown.noteBlockBuild()
                            return KitMath.view(code, rendered: rendered, wideFade: self.s.wideFade,
                                                availWidth: avail, scrollWide: self.view.config.isScrollWide)
                        }
                    }
                    if let placeholder = view.config.rendererOverrides?.codePlaceholder(language)?(code, context)
                        ?? registry.hooks.codePlaceholder(language)?(code, context) {
                        return liftFence(placeholder)
                    }
                }
            }
            let wrapped = wrapsCode(index: idx, code: code)
            if let frameFn = view.codeFrameHandler {
                let card: El<State>
                if let digest = settledCodeCardDigest(code, source: srcMeta, map: codeMap, wrapped: wrapped) {
                    card = cachedSubtree(digest) {
                        Markdown.noteBlockBuild()
                        return self.renderCode(code, source: srcMeta, map: codeMap, wrapped: wrapped).key("card")
                    }
                } else {
                    card = renderCode(code, source: srcMeta, map: codeMap, wrapped: wrapped).key("card")
                }
                let ctx = MarkdownCodeFrameContext(
                    index: idx,
                    source: code,
                    language: srcMeta?.language,
                    open: srcMeta?.open ?? false,
                    wrapped: wrapped,
                    digest: pre?.digest,
                    font: s.codeBlock,
                    textWidth: effW,
                    inset: flow.inset,
                    padX: s.codeBlockPad[0]
                )
                return frameFn(card, ctx)
            }
            if view.config.codeWrapFn != nil {
                if let digest = settledCodeCardDigest(code, source: srcMeta, map: codeMap, wrapped: wrapped) {
                    return cachedSubtree(digest) {
                        Markdown.noteBlockBuild()
                        return self.renderCode(code, source: srcMeta, map: codeMap, wrapped: wrapped)
                    }
                }
            }
            return renderCode(code, source: srcMeta, map: codeMap, wrapped: wrapped)

        case let .diff(src):
            let idx = nextDiff
            nextDiff += 1
            let open: Bool = if case .diff(open: true, _) = map { true } else { false }
            if let frameFn = view.diffFrameHandler {
                let card: El<State>
                if let digest = settledDiffCardDigest(src, open: open, map: codeMap) {
                    card = cachedSubtree(digest) {
                        Markdown.noteBlockBuild()
                        return self.renderDiff(src, map: codeMap).key("card")
                    }
                } else {
                    card = renderDiff(src, map: codeMap).key("card")
                }
                return frameFn(card, MarkdownDiffFrameContext(index: idx, source: src, open: open))
            }
            return renderDiff(src, map: codeMap)

        case let .mermaid(src):
            let idx = nextSource
            nextSource += 1
            let srcMeta = (idx < doc.sources.count && doc.sources[idx].length == src.utf8.count) ? doc.sources[idx] : nil
            return renderMermaidBlock(src, source: srcMeta, map: codeMap, index: idx, width: effW)

        case let .table(t):
            let (hm, rm): ([MarkdownSpanMap], [[MarkdownSpanMap]]) = if case let .table(head, rows) = map { (head, rows) } else { ([], []) }
            return renderTable(t, pre: pre, headMaps: hm, rowMaps: rm, topLevel: topLevel)
                .markdownDirection(MarkdownBidi.tableDirection(t))

        case let .image(src, alt, title):
            return renderImage(src: src, alt: alt, title: title)

        case .rule:
            return s.rule.a <= 0 ? el().wFull().h(0) : el().wFull().h(0.5).bg(s.rule)

        case .list, .quote:
            preconditionFailure("Containers handled iteratively in runFrames")
        }
    }

    private func renderImage(src: String, alt: String, title: String) -> El<State> {
        if let picture = view.config.imageResolver?(src) {
            if picture.isReady, picture.error == nil, let size = picture.size {
                var rendered: El<State> = el().role(.image).label(alt.isEmpty ? "Image preview" : alt)
                    .wFull().maxW(Float(size.width)).pixels(picture.pixels).rounded(4).cursor(.zoomIn)
                if !title.isEmpty { rendered = rendered.help(title) }
                if let frame = view.imageFrameHandler {
                    let context = MarkdownImageFrameContext(src: src, alt: alt, title: title, image: picture)
                    return frame(rendered, context)
                }
                return rendered
            }
            MarkdownMissingPictures.retain(picture)
        }
        let mode = view.config.missingImageMode
        if mode == .hidden || alt.isEmpty {
            return el().wFull().h(0)
        }
        let ink = flow.ink ?? s.text
        var altText: El<State> = text(alt).font(s.body).color(ink)
        if view.config.wrapAnywhere {
            altText = altText.wrapAnywhere()
        }
        let altEl = withReveal(altText)
        switch mode {
        case .glyph:
            let imgBox: El<State> = row()
                .role(.image)
                .label(alt)
                .wFull()
                .gap(6)
                .cursor(.zoomIn)
                .child(markdownBrokenImageGlyph())
                .child(altEl.shrink(1))
            if view.config.imageResolver == nil, let imgFrame = view.imageFrameHandler {
                return imgFrame(imgBox, MarkdownImageFrameContext(src: src, alt: alt, title: title))
            }
            return imgBox
        case .altText:
            let shown = view.config.isSelectable
                ? altEl.selectable(true).selectionStyle(SelectionStyle(highlight: s.selection)).cursor(.text)
                : altEl
            return row().role(.image).label(alt).wFull().child(shown.shrink(1))
        case .hidden:
            return el().wFull().h(0)
        }
    }

    private static func isLinksSorted(_ links: [MarkdownLinkSpan]) -> Bool {
        guard links.count > 1 else { return true }
        for i in 1..<links.count {
            let prev = links[i - 1]
            let cur = links[i]
            if (cur.start, cur.end) < (prev.start, prev.end) { return false }
        }
        return true
    }

    private static func isSpansSorted(_ spans: [MarkdownStyleSpan]) -> Bool {
        guard spans.count > 1 else { return true }
        for i in 1..<spans.count {
            let prev = spans[i - 1]
            let cur = spans[i]
            if (cur.start, cur.end) < (prev.start, prev.end) { return false }
        }
        return true
    }

    private static func findLinkURL(in links: [MarkdownLinkSpan], start a: Int, end b: Int) -> String? {
        var lo = 0
        var hi = links.count
        while lo < hi {
            let mid = (lo + hi) >> 1
            let l = links[mid]
            if (l.start, l.end) < (a, b) {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        guard lo < links.count, links[lo].start == a, links[lo].end == b else { return nil }
        return links[lo].url
    }

    private static func linksOverlap(_ links: [MarkdownLinkSpan], start a: Int, end b: Int) -> Bool {
        var lo = 0
        var hi = links.count
        while lo < hi {
            let mid = (lo + hi) >> 1
            if links[mid].start < b {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        return lo > 0 && a < links[lo - 1].end
    }

    private static func containsCodeRange(_ sorted: [(Int, Int)], _ target: (Int, Int)) -> Bool {
        var lo = 0
        var hi = sorted.count
        while lo < hi {
            let mid = (lo + hi) >> 1
            if sorted[mid] < target {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        return lo < sorted.count && sorted[lo] == target
    }

    private func resolveLinks(_ inl: MarkdownInline) -> (MarkdownInline, MarkdownCodeLinks) {
        let allow = view.config.linkPolicy.allow
        guard view.config.codeLinkMatchFn != nil || allow != nil else { return (inl, MarkdownCodeLinks(inl)) }
        var found: [MarkdownLinkSpan] = []
        if let matcher = view.config.codeLinkMatchFn {
            // Code inside an authored link belongs to that link. A rejected
            // destination must never activate a nested code matcher instead.
            let links = Self.isLinksSorted(inl.links)
                ? inl.links
                : inl.links.sorted { ($0.start, $0.end) < ($1.start, $1.end) }
            for sp in inl.spans where sp.style == .code {
                guard !Self.linksOverlap(links, start: sp.start, end: sp.end),
                      let code = utf8Slice(inl.text, range: sp.start..<sp.end),
                      let (url, _) = matcher(code.trimmingCharacters(in: .whitespacesAndNewlines)),
                      allow?(url) != false else { continue }
                found.append(.init(start: sp.start, end: sp.end, url: url))
            }
        }
        var out = inl
        if let allow, !inl.links.isEmpty {
            let kept = inl.links.filter { allow($0.url) }
            if kept.count != inl.links.count {
                out.links = kept
                let ranges = Set(kept.map { $0.start..<$0.end })
                out.spans.removeAll { $0.style == .link && !ranges.contains($0.start..<$0.end) }
            }
        }
        guard !found.isEmpty else { return (out, MarkdownCodeLinks(out)) }
        out.links.append(contentsOf: found)
        out.links.sort { ($0.start, $0.end) < ($1.start, $1.end) }
        for link in found {
            out.spans.append(.init(start: link.start, end: link.end, style: .link))
        }
        var k = 0
        for i in out.spans.indices where out.spans[i].style == .link && k < out.links.count {
            out.spans[i].start = out.links[k].start
            out.spans[i].end = out.links[k].end
            k += 1
        }
        return (out, MarkdownCodeLinks(out, matched: found))
    }

    /// The colour of the code link over `a..<b`, resolved via binary search (`links.rs::code_link_color_in`).
    private func codeLinkColorIn(
        start a: Int,
        end b: Int,
        codeRanges: [(Int, Int)],
        links: [MarkdownLinkSpan],
        text: String
    ) -> Color? {
        guard let matcher = view.config.codeLinkMatchFn else { return nil }
        guard Self.containsCodeRange(codeRanges, (a, b)),
              Self.findLinkURL(in: links, start: a, end: b) != nil else { return nil }
        if let color = view.config.codeLinkColorValue {
            return color
        }
        guard let slice = utf8Slice(text, range: a..<b) else { return nil }
        return matcher(slice.trimmingCharacters(in: .whitespacesAndNewlines))?.color
    }

    internal func buildTextSpans(_ rawInl: MarkdownInline, font: TextStyle, baseColor: Color) -> [TextSpan] {
        let (inl, codeLinks) = resolveLinks(rawInl)
        let shortcuts = MarkdownShortcuts(inl, style: s, streaming: view.config.isStreaming)
        return buildResolvedTextSpans(inl, codeLinks: codeLinks, shortcuts: shortcuts, pills: view.config.linkPolicy.chips(inl),
                                      font: font, baseColor: baseColor).spans
    }

    private func buildResolvedTextSpans(
        _ inl: MarkdownInline, codeLinks: MarkdownCodeLinks, shortcuts: MarkdownShortcuts,
        pills: MarkdownLinkPills, font: TextStyle, baseColor: Color
    ) -> (spans: [TextSpan], style: TextStyle) {
        if inl.spans.isEmpty && inl.links.isEmpty { return ([TextSpan(inl.text, color: baseColor)], font) }
        let bytes = Array(inl.text.utf8)
        guard !bytes.isEmpty else { return ([TextSpan("", color: baseColor)], font) }
        var padStyle: MarkdownPadStyles.Value?
        var spanStyles: [SpanStyle] = []

        var cuts: [Int] = []
        cuts.reserveCapacity(2 + inl.spans.count * 2 + inl.links.count * 2)
        cuts.append(0)
        cuts.append(bytes.count)
        for s in inl.spans {
            cuts.append(max(0, min(bytes.count, s.start)))
            cuts.append(max(0, min(bytes.count, s.end)))
        }
        for l in inl.links {
            cuts.append(max(0, min(bytes.count, l.start)))
            cuts.append(max(0, min(bytes.count, l.end)))
        }
        cuts.sort()
        var sorted: [Int] = []
        sorted.reserveCapacity(cuts.count)
        for c in cuts {
            if sorted.last != c {
                sorted.append(c)
            }
        }
        let spansByStart = Self.isSpansSorted(inl.spans)
            ? inl.spans
            : inl.spans.sorted { ($0.start, $0.end) < ($1.start, $1.end) }
        let linksByStart = Self.isLinksSorted(inl.links)
            ? inl.links
            : inl.links.sorted { ($0.start, $0.end) < ($1.start, $1.end) }
        let codeRanges = codeLinks.matched
        var sIdx = 0
        var lIdx = 0
        var activeSpans: [MarkdownStyleSpan] = []
        var activeLinks: [MarkdownLinkSpan] = []

        var spans: [TextSpan] = []
        spans.reserveCapacity(max(1, sorted.count - 1))

        for i in 0..<(sorted.count - 1) {
            let a = sorted[i]
            let b = sorted[i + 1]
            guard a < b else { continue }
            let seg = String(decoding: bytes[a..<b], as: UTF8.self)

            while sIdx < spansByStart.count && spansByStart[sIdx].start <= a {
                activeSpans.append(spansByStart[sIdx])
                sIdx += 1
            }
            activeSpans.removeAll(where: { $0.end <= a })

            while lIdx < linksByStart.count && linksByStart[lIdx].start <= a {
                activeLinks.append(linksByStart[lIdx])
                lIdx += 1
            }
            activeLinks.removeAll(where: { $0.end <= a })

            var isCodePad = false
            var isCode = false
            var isStrong = false
            var isEm = false
            var isStrike = false
            for sp in activeSpans where sp.start <= a && b <= sp.end && !shortcuts.suppresses(sp) {
                switch sp.style {
                case .codePad: isCodePad = true
                case .code: isCode = true
                case .strong: isStrong = true
                case .em: isEm = true
                case .strike: isStrike = true
                case .link, .math: break
                }
            }
            let link = activeLinks.first(where: { $0.start <= a && b <= $0.end })
            let isPill = link.map(pills.contains) ?? false
            let insideCode = link.map(codeLinks.contains) ?? false

            var fg: Color = baseColor
            var bg: Color? = nil
            var weight: Float? = isStrong ? s.strongWeight : nil
            var underline = false
            var underlineColor: Color?
            var spanSize: Float? = nil
            var spanPad: Float = 0
            var linkSpan: TextSpan?

            if let clColor = isCode && !isPill ? codeLinkColorIn(start: a, end: b, codeRanges: codeRanges, links: linksByStart, text: inl.text) : nil {
                fg = clColor
                weight = s.inlineCodeWeight
                spanSize = font.size * s.inlineCodeScale
            } else {
                if let link, !isPill {
                    if let custom = resolvedLinkStyle(link.url) {
                        linkSpan = custom.span
                        spanSize = custom.span.size
                        spanPad = custom.span.pad
                        fg = custom.color ?? (custom.usesStyleDefaults ? s.accent : baseColor)
                        underline = custom.underline
                        underlineColor = custom.span.underlineColor
                        if !isStrong && !isCode, let w = custom.weight { weight = w }
                        if let lbg = custom.bg { bg = lbg }
                    } else if !insideCode {
                        fg = s.accent
                        underline = true
                        underlineColor = s.linkUnderline
                    }
                } else if isStrong, let sc = s.strongColor {
                    fg = sc
                }
                if isCode {
                    weight = s.inlineCodeWeight
                    // Authored outer links style their whole label. URLs inside
                    // commands retain the surrounding monospace pill at rest.
                    spanSize = (insideCode ? font.size : (spanSize ?? font.size)) * s.inlineCodeScale
                    if link == nil || insideCode {
                        bg = s.codeBg
                        spanPad = s.inlineCodePad
                        if let ict = s.inlineCodeText { fg = ict }
                    }
                } else if isCodePad {
                    if link == nil {
                        let pad = padStyle ?? MarkdownPadStyles.style(font: font, pad: s.inlineCodePad)
                        padStyle = pad
                        spanSize = pad.size
                        if let tracking = pad.tracking, let spaces = seg.range(of: MarkdownInline.pad) {
                            let start = a + seg.utf8.distance(from: seg.startIndex, to: spaces.lowerBound)
                            let range = start..<(start + MarkdownInline.pad.utf8.count)
                            spanStyles.append(SpanStyle(range).letterSpacing(tracking))
                        }
                    }
                }
            }

            // A mono face starts with its own defaults. Apply explicit
            // code font features only to the code, including links, never
            // to prose or to the padding glyphs on either edge.
            if isCode, !s.codeBlock.features.isEmpty {
                let overrides = SpanStyle(a..<b).featuresCSS(s.codeBlock.features)
                if !overrides.spanFeatures.isEmpty { spanStyles.append(overrides) }
            }
            var span = TextSpan(
                seg,
                color: fg,
                background: bg,
                weight: weight,
                italic: isEm || linkSpan?.italic == true,
                monospace: isCode || linkSpan?.monospace == true,
                underline: underline,
                strikethrough: isStrike || linkSpan?.strikethrough == true,
                overline: linkSpan?.overline == true,
                size: spanSize,
                pad: spanPad
            )
            span.underlineColor = underlineColor
            span.fontFamily = linkSpan?.fontFamily
            span.fontFeatures = linkSpan?.fontFeatures ?? []
            spans.append(span)
        }
        return (spans, spanStyles.isEmpty ? font : font.spanStyles(spanStyles))
    }

    private func withReveal(_ node: El<State>) -> El<State> {
        let config = view.config
        guard config.revealDelay >= 0 || config.hasStreamingMotion else { return node }
        return node.reveal(max(0, config.revealDelay)).revealUnit(config.revealUnitValue)
    }

    /// Resolves `hl` against `MarkdownStyle` into a `TextHighlight` template (`0..<0`, `render/inline.rs::text_highlight_template`).
    private func textHighlightTemplate(idx: Int, hl: MarkdownHighlight) -> TextHighlight {
        let bg = hl.bg ?? (hl.current ? s.highlightCurrentBg : s.highlightBg)
        let fg = hl.fg ?? (hl.current ? s.highlightCurrentFg : s.highlightFg)
        let ringTuple = (hl.ringColor != nil && hl.ringWidth != nil)
            ? (hl.ringColor!, hl.ringWidth!)
            : (hl.current ? s.highlightCurrentRing : s.highlightRing)
        let rawKey = hl.key ?? Markdown.highlightKey(idx)
        let key = (hl.key == nil && rawKey.isEmpty) ? Markdown.highlightKey(idx) : rawKey
        var th = TextHighlight(0..<0, bg: bg, fg: fg, ring: ringTuple.map { TextRing(color: $0.0, width: $0.1) }, key: key)
        if let p = hl.pad { th = th.pad(p) }
        if let rad = hl.radius { th = th.radius(rad) }
        if let vp = hl.vpad { th = th.vpad(vp) }
        return th
    }

    private func makeTextHighlights(for renderedText: String, map: MarkdownSpanMap?) -> [TextHighlight] {
        rankedTextHighlights(for: renderedText, map: map).map(\.item)
    }

    private func rankedTextHighlights(
        for renderedText: String, map: MarkdownSpanMap?
    ) -> [MarkdownShortcuts.Highlight] {
        guard let map, !view.config.highlightsList.isEmpty else { return [] }
        var out: [MarkdownShortcuts.Highlight] = []
        for (idx, item) in view.config.highlightsList.enumerated() {
            let mapped = map.mapRanges(item.ranges, in: renderedText)
            guard !mapped.isEmpty else { continue }
            let rank: UInt8 = item.style.current ? 3 : item.style.key != nil ? 2 : item.style.ringColor != nil ? 1 : 0
            let template = textHighlightTemplate(idx: idx, hl: item.style)
            out.reserveCapacity(out.count + mapped.count)
            for r in mapped {
                var th = template
                th.byteRange = r
                out.append((th, rank))
            }
        }
        return out
    }

    private func hasLinkIcon(inl: MarkdownInline, codeLinks: MarkdownCodeLinks, pills: MarkdownLinkPills) -> Bool {
        guard s.linkIcon != nil else { return false }
        return inl.links.contains { link in
            !codeLinks.contains(link) && !pills.contains(link)
                && MarkdownLinkIcons.linkHost(link.url) != nil
                && utf8Slice(inl.text, range: link.start..<link.end)?.contains { !$0.isWhitespace } == true
        }
    }

    private func applyLinkIcons(
        _ node: El<State>, inl: MarkdownInline, codeLinks: MarkdownCodeLinks, pills: MarkdownLinkPills
    ) -> El<State> {
        guard let pos = s.linkIcon, !inl.links.isEmpty else { return node }
        let size: Float
        let gap: Float
        switch pos {
        case let .leading(g, sz), let .trailing(g, sz):
            size = sz
            gap = g
        }
        var out = node
        for link in inl.links {
            guard !codeLinks.contains(link), !pills.contains(link), let host = MarkdownLinkIcons.linkHost(link.url),
                  let slice = utf8Slice(inl.text, range: link.start..<link.end),
                  !slice.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                continue
            }
            let icon: InlineIcon
            if host != "github.com", let px = view.config.linkFaviconFn?(link.url) {
                icon = InlineIcon.image(px).radius(2.0).size(size).gap(gap)
            } else {
                let glyph = (host == "github.com") ? MarkdownLinkIcons.github : MarkdownLinkIcons.globe
                icon = InlineIcon.glyph(glyph).color(s.accent).size(size).gap(gap)
            }
            out = out.inlineIcon(at: link.start, icon)
        }
        return out
    }

    private func resolvedLinkStyle(_ url: String) -> MarkdownLinkStyle? {
        if let p = view.config.linkPaintFn?(url) {
            return p
        }
        if let legacy = view.config.linkLookFn?(url) {
            return MarkdownLinkStyle(
                color: legacy.color,
                underline: legacy.underline,
                weight: legacy.weight,
                bg: nil,
                hoverColor: legacy.hoverColor,
                hoverBg: nil
            )
        }
        return nil
    }

    private func wireLinks(
        _ node: inout El<State>, inl: MarkdownInline, codeLinks: MarkdownCodeLinks, pills: MarkdownLinkPills
    ) {
        guard !inl.links.isEmpty else { return }
        // A resting ring is visual and does not opt a link into focus or
        // hit testing. Only the active handlers add navigation stops.
        if let ring = view.config.linkRingFn {
            for link in inl.links where !pills.contains(link) {
                if let (color, width) = ring(link.url), link.start < link.end, width > 0, width.isFinite {
                    node.spanRingsSpec.append((link.start..<link.end, color, width))
                }
            }
        }
        guard view.onLinkHandler != nil || view.onLinkSecondaryHandler != nil || view.onLinkHoverHandler != nil else { return }
        // selectInline only decorates rich-text leaves created by this renderer.
        var links = node.textLinks
        links.reserveCapacity(links.count + inl.links.count)
        let codeRanges = codeLinks.matched
        let sortedLinks = Self.isLinksSorted(inl.links)
            ? inl.links
            : inl.links.sorted { ($0.start, $0.end) < ($1.start, $1.end) }
        for link in inl.links {
            var paint = LinkPaint()
            if pills.contains(link) {
                // The capsule owns foreground, background and ring at rest and on hover.
            } else if let color = codeLinkColorIn(start: link.start, end: link.end, codeRanges: codeRanges,
                                                   links: sortedLinks, text: inl.text) {
                paint = paint.underline(color.alpha(0.4))
            } else {
                let look = resolvedLinkStyle(link.url)
                if let look, !look.usesStyleDefaults {
                    paint = look.hover
                } else if look == nil && codeLinks.contains(link) {
                    let ink = s.linkHover ?? s.accent
                    paint = paint.color(ink).underline(ink)
                } else {
                    if let ink = look?.hoverColor ?? s.linkHover { paint = paint.color(ink) }
                    if let bg = look?.hoverBg { paint = paint.bg(bg) }
                    if let look {
                        paint = paint.underline(look.underline)
                    } else {
                        paint = paint.underline(s.linkHover ?? s.accent)
                    }
                }
                if paint.ring == nil, let ring = view.config.linkRingFn?(link.url) {
                    paint = paint.ring(ring.0, width: ring.1)
                }
            }
            let help = view.config.linkHelpFn?(link.url)
            links.append(TextLink(link.start..<link.end, id: link.url, hover: paint, help: help))
        }
        node.textLinks = links
        node.focusable = true
        if !view.config.linkMenu {
            node = node.linkMenu(false)
        }
        if let onLink = view.onLinkHandler {
            node.handlers.onLink = onLink
        }
        if let onSec = view.onLinkSecondaryHandler {
            node.handlers.onLinkSecondary = onSec
        }
        if let onHover = view.onLinkHoverHandler {
            node.handlers.onLinkHover = onHover
        }
    }

    private func selectInline(
        _ node: consuming El<State>, inl: MarkdownInline, codeLinks: MarkdownCodeLinks, pills: MarkdownLinkPills,
        shortcuts: MarkdownShortcuts, decor: InlineDecorations<State>?,
        font: TextStyle, color: Color, map: MarkdownSpanMap?
    ) -> El<State> {
        var content = node
        if !pills.chips.isEmpty { content = content.pills(pills.chips) }
        let highlights = rankedTextHighlights(for: inl.text, map: map)
        if !shortcuts.isEmpty {
            let all = highlights + (decor?.highlights.map { (item: $0, rank: UInt8(0)) } ?? [])
            content = shortcuts.applying(
                to: content, text: inl.text, highlights: all, style: s, font: font, color: flow.ink ?? color
            )
        }
        var out = applyLinkIcons(content, inl: inl, codeLinks: codeLinks, pills: pills)
        out.textHighlights = highlights.map(\.item)
        wireLinks(&out, inl: inl, codeLinks: codeLinks, pills: pills)
        out = applySelect(out)
        if view.config.isSelectable {
            for sp in inl.spans where sp.style == .codePad {
                out = out.uncopied(sp.start..<sp.end)
            }
        }
        return out
    }

    // MARK: Inline LaTeX Math & Custom Emoji (`render/inline.rs`, `emoji.rs`)

    private static var inlineMathSize: Float { 1.1 / 1.21 }
    private static var emojiHeightEm: Float { 1.2 }
    private static var emojiDescentEm: Float { 0.25 }

    private func withMath(_ node: El<State>, inl: MarkdownInline, font: TextStyle, ink: Color) -> El<State> {
        var out = node
        if let renderer = view.config.rendererOverrides?.inlineMath ?? registry.hooks.inlineMath {
            let context = InlineMathContext(style: s, font: font, ink: ink, scale: s.mathScale)
            for sp in inl.spans where sp.style == .math {
                guard let raw = utf8Slice(inl.text, range: sp.start..<sp.end),
                      let image = renderer(raw, context) else { continue }
                out = out.inlineImage(sp.start..<sp.end, image)
            }
            return out
        }
        let size = font.size * Self.inlineMathSize
        for sp in inl.spans where sp.style == .math {
            guard let raw = utf8Slice(inl.text, range: sp.start..<sp.end) else { continue }
            if case let .ready(r) = KitMath.pollInline(raw, bodyPt: size, ink: ink, scale: s.mathScale) {
                let m = r.marginPt
                let image = InlineImage(
                    pixels: r.pixels,
                    width: max(0, r.widthPt - 2.0 * m),
                    ascent: max(0, r.baselinePt - m),
                    descent: max(0, r.heightPt - r.baselinePt - m),
                    bleed: m
                )
                out = out.inlineImage(sp.start..<sp.end, image)
            }
        }
        return out
    }

    private static func emojiShortcodes(in inl: MarkdownInline) -> [(range: Range<Int>, name: String)] {
        let bytes = Array(inl.text.utf8)
        func isNameByte(_ b: UInt8) -> Bool {
            (b >= 0x30 && b <= 0x39)
                || (b >= 0x41 && b <= 0x5A)
                || (b >= 0x61 && b <= 0x7A)
                || b == 0x5F || b == 0x2B || b == 0x2D
        }
        func shouldSkip(_ a: Int, _ b: Int) -> Bool {
            if inl.spans.contains(where: { ($0.style == .code || $0.style == .codePad || $0.style == .math) && $0.start < b && a < $0.end }) {
                return true
            }
            return inl.links.contains(where: { $0.start < b && a < $0.end && MarkdownInlineBidi.showsAddress(in: inl, start: $0.start, end: $0.end, url: $0.url) })
        }
        var out: [(Range<Int>, String)] = []
        var i = 0
        while i < bytes.count {
            guard let open = bytes[i...].firstIndex(of: 0x3A) else { break }
            var len = 0
            while open + 1 + len < bytes.count && isNameByte(bytes[open + 1 + len]) {
                len += 1
            }
            let close = open + 1 + len
            if len == 0 || close >= bytes.count || bytes[close] != 0x3A {
                i = open + 1
                continue
            }
            if !shouldSkip(open, close + 1) {
                let name = String(decoding: bytes[(open + 1)..<close], as: UTF8.self)
                out.append((open..<(close + 1), name))
            }
            i = close
        }
        return out
    }

    private func emojiHits(in inl: MarkdownInline) -> [(range: Range<Int>, pixels: Pixels)] {
        guard let fn = view.config.emojiFn else { return [] }
        var out: [(Range<Int>, Pixels)] = []
        for (range, name) in Self.emojiShortcodes(in: inl) {
            if let last = out.last, range.lowerBound < last.0.upperBound { continue }
            if let px = fn(name) {
                out.append((range, px))
            }
        }
        return out
    }

    private func emojiSized(in inl: MarkdownInline, font: TextStyle) -> [(range: Range<Int>, pixels: Pixels, width: Float)] {
        let h = font.size * Self.emojiHeightEm
        return emojiHits(in: inl).map { range, px in
            let sz = px.size
            let w: Float = (sz.width > 0 && sz.height > 0) ? (h * Float(sz.width) / Float(sz.height)) : h
            return (range, px, w)
        }
    }

    private func withEmoji(_ node: El<State>, inl: MarkdownInline, font: TextStyle) -> El<State> {
        guard view.config.emojiFn != nil else { return node }
        let h = font.size * Self.emojiHeightEm
        let descent = font.size * Self.emojiDescentEm
        var out = node
        for (range, px, w) in emojiSized(in: inl, font: font) {
            out = out.inlineImage(range, InlineImage(pixels: px, width: w, ascent: h - descent, descent: descent))
        }
        return out
    }

    private func emojiContentWidths(
        _ inl: MarkdownInline,
        font: TextStyle,
        widths: (min: Float, max: Float)
    ) -> (min: Float, max: Float) {
        guard view.config.emojiFn != nil else { return widths }
        let sized = emojiSized(in: inl, font: font)
        guard !sized.isEmpty else { return widths }
        var maxW = widths.max
        var widest: Float = 0
        for (range, _, w) in sized {
            let textW: Float = utf8Slice(inl.text, range: range).map { TextMeasure.measure($0, style: font).x } ?? 0
            maxW += w - textW
            widest = max(widest, w)
        }
        maxW = max(maxW, widest)
        return (max(min(widths.min, maxW), widest), maxW)
    }

    private func hashEmoji(_ inl: MarkdownInline, into h: inout MarkdownPairHasher) {
        guard view.config.emojiFn != nil else { return }
        let hits = emojiHits(in: inl)
        h.writeInt(hits.count)
        for (range, px) in hits {
            h.writeInt(range.lowerBound)
            h.writeInt(range.upperBound)
            let sig = px.signature
            let sz = px.size
            h.writeUInt64(sig.id)
            h.writeUInt64(sig.generation)
            h.writeUInt64(UInt64(sz.width))
            h.writeUInt64(UInt64(sz.height))
        }
    }

    private func inlineDecorations(
        _ inl: MarkdownInline, shortcuts: MarkdownShortcuts, kind: InlineBlockKind, font: TextStyle, color: Color
    ) -> InlineDecorations<State>? {
        guard let handler = view.inlineTextHandler else { return nil }
        let context = InlineTextCtx(
            kind: kind, font: font, color: color, style: s, text: inl.text, spans: inl.spans, links: inl.links,
            listDepth: flow.lists, inQuote: flow.quoted, streaming: view.config.isStreaming,
            selectable: view.config.isSelectable, imageRanges: inl.imageRanges
        )
        return handler(context, inl.text).validated(in: context, reserved: shortcuts.hits.map(\.fullRange))
    }

    private func renderPara(
        _ rawInl: MarkdownInline, map: MarkdownSpanMap?, font: TextStyle, color: Color,
        kind: InlineBlockKind = .paragraph, greedy: Bool = false
    ) -> El<State> {
        let (inl, codeLinks) = resolveLinks(rawInl)
        let shortcuts = MarkdownShortcuts(inl, style: s, streaming: view.config.isStreaming)
        let decor = inlineDecorations(inl, shortcuts: shortcuts, kind: kind, font: font, color: color)
        let pills = view.config.linkPolicy.chips(inl)
        let rendered = buildResolvedTextSpans(inl, codeLinks: codeLinks, shortcuts: shortcuts, pills: pills, font: font, baseColor: color)
        let spans = decor?.styled(rendered.spans, in: inl.text, font: font) ?? rendered.spans
        var rawRich: El<State> = rich(spans).font(rendered.style).color(color).wrap(.wrap).exactLines()
        let config = view.config
        if config.isJustified, case .paragraph = kind, inl.text.utf8.contains(32),
           !(flow.quoted && inl.spans.contains { $0.style == .code }) {
            rawRich = greedy ? rawRich.justify().wrapGreedy() : rawRich.justifyTotalFit()
            rawRich = rawRich.noWrapRanges(Markdown.justifiedAtoms(inl))
        } else {
            rawRich = rawRich.wrapGreedy()
        }
        if view.config.wrapAnywhere {
            rawRich = rawRich.wrapAnywhere()
        }
        rawRich = withMath(rawRich, inl: inl, font: font, ink: color)
        rawRich = withEmoji(rawRich, inl: inl, font: font)
        var elNode: El<State> = rawInl.bidi.isolate(withReveal(rawRich).wFull())
        if let lead = flow.lead {
            elNode = elNode.copyPrefix(String(repeating: " ", count: lead.cols) + lead.lead.marker).copyBreaks(lead.before, 1)
        } else {
            elNode = elNode.copyBreaks(2, 2)
        }
        let selected = selectInline(elNode, inl: inl, codeLinks: codeLinks, pills: pills, shortcuts: shortcuts,
                                    decor: decor, font: font, color: color, map: map)
        return decor?.applying(to: selected, text: inl.text, selectable: view.config.isSelectable) ?? selected
    }

    private func codeText(
        _ richText: consuming El<State>, highlights: [TextHighlight], style: TextStyle, color: Color
    ) -> El<State> {
        // Keep the Swift TextSpan projection useful to callers inspecting a
        // rendered tree. The authored span array remains shared and unmodified.
        var node = richText
        if var runs = node.richSpans, runs.contains(where: { $0.color == nil }) {
            node.richSpans = nil
            for index in runs.indices where runs[index].color == nil { runs[index].color = color }
            node.richSpans = runs
        }
        return node.font(style).color(color).wrap(.wrap).textHighlights(highlights)
    }

    private func tabbedRich(
        _ code: String, spans: CertifiedSpans = CertifiedSpans(), highlights: [TextHighlight],
        style: TextStyle, color: Color
    ) -> El<State> {
        let shown = MarkdownPreparedCode(code, spans: spans, highlights: highlights, style: style)
        var node: El<State> = rich(shown.text, shown.spans)
        for range in shown.uncopied where !range.isEmpty { node = node.uncopied(range) }
        return codeText(node, highlights: shown.highlights, style: style, color: color)
    }

    private func wrapsCode(index: Int, code: String) -> Bool {
        if let fn = view.config.codeWrapFn {
            return fn(index, code)
        }
        return view.config.wrapCode
    }

    private func renderCode(_ code: String, source: MarkdownCodeSource?, map: MarkdownSpanMap?, wrapped: Bool) -> El<State> {
        let lang = source?.language
        let langLower = lang?.lowercased()
        let shell = langLower.flatMap { MarkdownRendererShared.shells.contains($0) ? s.shell : nil }
        let isPlain = langLower.map { MarkdownRendererShared.plainLangs.contains($0) } ?? true

        let fill: Color
        let border: Color
        let ink: Color
        if let shell {
            fill = shell.fill
            border = shell.border
            ink = shell.text
        } else if isPlain {
            fill = s.codeBlockFill
            border = s.codeBlockBorder
            ink = s.plainCodeText ?? s.codeText ?? s.text
        } else {
            fill = s.codeBlockFill
            border = s.codeBlockBorder
            ink = s.codeText ?? s.text
        }

        let highlights = makeTextHighlights(for: code, map: map)
        let syntax = MarkdownCodeSyntax(
            highlighter: view.config.syntaxHighlighter, style: s, streaming: view.config.isStreaming
        )
        let needsTabPad = !s.codeBlock.family.isMonospace && code.utf8.contains(9)
        let content = code.isEmpty ? " " : code
        var bodyNode: El<State>
        if shell == nil, !needsTabPad, let spans = syntax.shared(code, source: source) {
            bodyNode = codeText(rich(content, spans), highlights: highlights, style: s.codeBlock, color: ink)
        } else {
            let spans = shell == nil ? syntax.certified(code, source: source) : CertifiedSpans()
            bodyNode = tabbedRich(content, spans: spans, highlights: highlights, style: s.codeBlock, color: ink)
        }
        bodyNode = bodyNode.byLine()
        if wrapped || view.config.isScrollWide {
            bodyNode = bodyNode.wrapAnywhere().wrapGreedy()
        } else if view.config.wrapAnywhere {
            bodyNode = bodyNode.wrapAnywhere()
        }
        let richCode = withReveal(bodyNode).copyBreaks(2, 2)
        let codeFrame: El<State> = col()
            .role(.code)
            .dir(.ltr)
            .wFull()
            .rounded(s.codeBlockRadius)
            .clipRounded(s.codeBlockRadius)
            .bg(fill)
            .border(0.5, border)
            .borderLayout()
        let frame: El<State> = view.config.hasStreamingMotion
            ? codeFrame.markdownGrowthCard(0, 36)
            : codeFrame

        if view.config.isScrollWide {
            // Keep `frame -> scroll -> pad -> body` in both states so toggling wrap keeps `body`'s NodeId.
            let viewport: El<State>
            if wrapped {
                viewport = col().key("scroll").wFull()
            } else {
                var v: El<State> = col().key("scroll").wFull().scrollX()
                if s.wideFade > 0 { v = v.scrollEdgeFade(s.wideFade) }
                viewport = v
            }
            let inner: El<State> = col().px(s.codeBlockPad[0]).py(s.codeBlockPad[1])
            let padded = wrapped
                ? inner.wFull().child(applySelect(richCode.wFull()))
                : inner.child(applySelect(richCode))
            return frame.child(viewport.child(padded))
        }
        return frame.px(s.codeBlockPad[0]).py(s.codeBlockPad[1]).child(applySelect(richCode.wFull()))
    }

    /// Composite on the actual card. A translucent user tint can move its
    /// luminance into the gap where even pure black and white miss a 7:1
    /// target. In that case use the strongest attainable amount of the tint.
    private func diffRowFill(_ tint: Color, on base: Color) -> Color {
        let row = opaqueOver(tint, base)
        func supportsInk(_ fill: Color) -> Bool {
            max(Color.black.contrastRatio(with: fill), Color.white.contrastRatio(with: fill)) >= s.textFloor
        }
        guard tint.a > 0, tint.a < 1, !supportsInk(row), supportsInk(base) else { return row }
        var low: Float = 0
        var high: Float = 1
        for _ in 0..<14 {
            let mid = (low + high) * 0.5
            if supportsInk(base.mix(with: row, t: mid)) { low = mid }
            else { high = mid }
        }
        return base.mix(with: row, t: low)
    }

    private func renderDiff(_ src: String, map: MarkdownSpanMap?) -> El<State> {
        let hls = makeTextHighlights(for: src, map: map)
        var c: El<State> = col().role(.code).dir(.ltr).wFull().py(s.codeBlockPad[1]).rounded(s.codeBlockRadius).bg(s.codeBlockFill).border(0.5, s.codeBlockBorder).borderLayout()
        if view.config.streamingMotionEnabled { c = c.markdownGrowthCard(s.codeBlockPad[1], s.codeBlockPad[1] * 2) }
        var offset = 0
        let rawLines = src.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let last = max(0, rawLines.count - 1)
        let baseFill = s.codeBlockFill.alpha(1)
        for (n, rawLine) in rawLines.enumerated() {
            let lineEnd = offset + rawLine.utf8.count
            let lineHLs: [TextHighlight] = hls.compactMap { hl in
                let a = max(hl.byteRange.lowerBound, offset)
                let b = min(hl.byteRange.upperBound, lineEnd)
                guard a < b else { return nil }
                var shifted = hl
                shifted.byteRange = (a - offset)..<(b - offset)
                return shifted
            }
            offset = lineEnd + 1
            let line = rawLine.hasSuffix("\r") ? String(rawLine.dropLast()) : rawLine
            let isHeader = ["@@", "diff ", "index ", "--- ", "+++ "].contains { line.hasPrefix($0) }
            let tint: Color?
            let color: Color
            if isHeader {
                tint = nil
                color = s.diffHunk
            } else if line.hasPrefix("+") {
                tint = s.diffAdd
                color = s.diffAddText
            } else if line.hasPrefix("-") {
                tint = s.diffRemove
                color = s.diffRemoveText
            } else {
                tint = nil
                color = s.text
            }
            let shown = line.isEmpty ? " " : line
            let fill = tint.map { diffRowFill($0, on: baseFill) } ?? baseFill
            let ink = legible(color, fill, min: s.textFloor)
            var lineText = tabbedRich(shown, highlights: lineHLs, style: s.codeBlock, color: ink).wrapGreedy()
            if view.config.wrapAnywhere {
                lineText = lineText.wrapAnywhere()
            }
            let lineNode = applySelect(
                withReveal(lineText)
                    .wFull()
                    .copyBreaks(n == 0 ? 2 : 1, n == last ? 2 : 1)
            )
            var r: El<State> = row().key("l\(n)").wFull().px(s.codeBlockPad[0]).child(lineNode)
            if tint != nil { r = r.bg(fill) }
            c = c.child(r)
        }
        return c
    }

    private func fenceContext(_ language: String, index: Int, open: Bool, width: Float?) -> FenceContext {
        let config = view.config
        return FenceContext(
            language: language, style: s, ink: flow.ink ?? s.text,
            availableWidth: width.map { max(0, $0 - flow.inset) },
            streaming: config.isStreaming, streamingMotion: config.hasStreamingMotion,
            open: open, scrollWide: config.isScrollWide, index: index
        )
    }

    private func liftFence(_ card: El<Void>) -> El<State> {
        let typed: El<State> = (card as? El<State>) ?? card.mapState(get: { () }, set: { _ in })
        // Markdown assigns its own stable block or card key to the returned
        // root. A keyed replacement keeps its identity inside that slot.
        return typed.keyId == nil ? typed : col().wFull().child(typed)
    }

    private func renderMermaidBlock(_ src: String, source: MarkdownCodeSource?, map: MarkdownSpanMap?, index: Int, width: Float?) -> El<State> {
        let open = source?.open ?? false
        let live = view.config.isStreaming && open
        let lines = live ? (utf8Slice(src, range: 0..<min(source?.colouredBytes ?? src.utf8.count, src.utf8.count)) ?? src) : src
        let custom = view.config.rendererOverrides?.diagramRenderer ?? registry.hooks.diagramRenderer
        let diagram: El<State>?
        if let custom {
            diagram = custom(lines, fenceContext("mermaid", index: index, open: open, width: width)).map(liftFence)
        } else {
            let fence = tail.fenceDocument.map {
                FenceId(document: $0, index: index, offset: map?.segments.first?.src.lowerBound ?? 0)
            }
            diagram = KitMermaid.diagram(lines, style: s, streaming: view.config.isStreaming,
                                         open: open, fence: fence)
        }
        if let diagram {
            let labeled = (view.config.streamingMotionEnabled ? diagram : diagram.instantChanges().instantEntrances()).key("card")
            let framed = view.diagramFrameHandler?(labeled, MarkdownDiagramFrameContext(index: index, source: lines, open: open)) ?? labeled
            return col().wFull().transition(.none).child(framed)
        }
        if custom == nil && open && view.config.isStreaming && mayDrawMermaid(lines) {
            return col().wFull().transition(.none)
        }
        return col().wFull().child(renderCode(src, source: source, map: map, wrapped: false).key("source"))
    }

    private func activeMark(look: MarkdownTaskActive, size: Float) -> El<State> {
        func side(_ want: Float) -> Float {
            let w = max(1.0, want.rounded())
            let diff = (size.rounded() - w).truncatingRemainder(dividingBy: 2.0)
            if diff == 0.0 { return w }
            return want > w ? (w + 1.0) : max(1.0, w - 1.0)
        }
        switch look.mark {
        case .dot:
            let d = side(size * 0.4)
            return el().size(d, d).rounded(d * 0.5).bg(look.ink)
        case .dash:
            return el().size(side(size * 0.55), 2.0).rounded(1.0).bg(look.ink)
        case .ring:
            let d = side(size * 0.55)
            return el().size(d, d).rounded(d * 0.5).border(1.5, look.ink)
        }
    }

    private func renderTaskItemBody(
        k: Int,
        n: Int,
        indent: Float,
        item: [MarkdownDocBlock],
        itemBody: El<State>,
        markerOffset: Int,
        state: MarkdownTaskBoxState
    ) -> El<State> {
        let t = s.task
        let interactive = view.onTaskHandler != nil && !view.config.areTasksReadOnly
        let checked = state == .done
        let active: MarkdownTaskActive? = state == .active ? s.taskActiveLook() : nil
        let fill: Color
        let border: Color
        if checked {
            fill = t.fillOn
            border = t.borderOn
        } else if let a = active {
            fill = a.fill
            border = a.border
        } else {
            fill = t.fillOff
            border = t.borderOff
        }
        let markEl: El<State> = if let a = active {
            activeMark(look: a, size: t.size).key("active")
        } else {
            icon(t.check, size: t.size * 0.625).key("mark").color(t.mark).opacity(checked ? 1 : 0)
        }
        let (ml, mr) = s.taskMargins(indent: indent)
        let topPad = t.top ?? max(0, ((s.body.lineHeight ?? 22.4) - t.size) * 0.5)
        var control: El<State> = el()
            .key("control")
            .size(t.size, t.size)
            .ml(ml)
            .mr(mr)
            .mt(topPad)
            .center()
            .rounded(t.radius)
            .bg(fill)
            .border(1, border)
            .child(markEl)
            .a11yHidden()
        if interactive {
            control = control.hover(t.hover)
            if let hm = t.hoverMotion {
                control = control.tokenHoverMotion(hm.enter, hm.exit)
            }
        }
        let bodyText = item.compactMap { block -> String? in
            if case let .para(inl) = block { return inl.unpaddedText }
            if case let .heading(_, inl) = block { return inl.unpaddedText }
            return nil
        }.joined(separator: "\n")

        var r: El<State> = row()
            .key(markdownItemKey(k))
            .role(.checkbox)
            .label(bodyText)
        if active != nil {
            r = r.checkedMixed().description("In progress")
        } else {
            r = r.checked(checked)
        }
        r = r
            .readOnly(!interactive)
            .positionInSet(k + 1, size: n)
            .selected(checked ? "true" : "false")
            .focusable(interactive)
            .wFull()
            .child(control)
            .child(itemBody.shrink(1))
        if let onTask = view.onTaskHandler, interactive {
            let bKey = currentBlockKey
            r = r.cursor(.pointer).onClick { state, tx in
                onTask(&state, bKey, markerOffset, !checked, &tx)
            }
        }
        return r
    }

    private static var widestFirstCellGrow: Float { 1_048_576.0 }

    func tableGeometry(_ data: MarkdownTableRows, topLevel: Bool) -> MarkdownTableGeometry {
        let t = data.table
        let center = topLevel && s.proseCenter && s.proseWidth != nil
        let n = max(t.align.count, max(t.head.count, 1))
        let settledCount = (t.open && view.config.isStreaming) ? max(0, t.rows.count - 1) : t.rows.count
        let settledRows = t.rows.prefix(settledCount)
        let colWidths = measureTableColumns(t, preBlock: data.preBlock, colCount: n, settledRows: settledRows)
        let total = colWidths.natural.reduce(0, +)

        let ring: Color? = s.tableFrame?.ring ?? s.tableOutline
        let fill: Color? = s.tableFrame?.fill
        let inset: Float = s.tableFrame.map { max(0.5, $0.pad) } ?? (s.tableOutline != nil ? 0.5 : 0)

        let fixed: (widths: [Float], over: Bool)? = (s.textWidth.flatMap { view.config.isScrollWide ? $0 : nil }).map { w in
            let colW = topLevel ? w : (s.proseWidth.map { min($0, w) } ?? w)
            let textW = max(0, colW - flow.inset)
            let target: Float
            if center, let pw = s.proseWidth {
                target = min(max(total + 2 * inset, min(pw, textW)), textW)
            } else {
                target = textW
            }
            let avail = max(0, target - 2 * inset)
            let widths = MarkdownTableGeometry.autoLayoutColumns(natural: colWidths.natural, fit: colWidths.fit, avail: avail, fullWidth: s.tableFullWidth, shrink: s.tableShrink)
            let over = widths.reduce(0, +) > avail + 0.5
            return (widths, over)
        }
        return MarkdownTableGeometry(
            cols: colWidths, fixed: fixed, center: center, ring: ring, fill: fill, inset: inset,
            dir: MarkdownBidi.tableDirection(t)
        )
    }

    func headRow(_ data: MarkdownTableRows, _ g: MarkdownTableGeometry) -> El<State> {
        let table = data.table
        let pad = s.tableHeadPad ?? s.tablePad
        let base = s.tableFont ?? s.body
        let raw = TextStyle(size: base.size, weight: s.tableHeadWeight ?? s.strongWeight,
                            lineHeight: base.lineHeight, family: base.family, features: base.features)
        let font = s.tableTabular ? raw.tabularNums(true) : raw
        let card = s.tableBody != nil
        let clip = g.ring != nil && !(card && g.fixed != nil)
        let r: Float = card && g.ring == nil ? 0 : max(0, 6 - g.inset)
        let b: Float = !card && table.rows.isEmpty ? r : 0

        func build() -> El<State> {
            let row = renderTableRow(
                cells: table.head, maps: data.headMaps, table: table, tableDir: g.dir,
                widths: g.fixed?.widths, natural: g.cols.natural, minWidths: g.cols.min,
                font: font, color: s.tableHeadText, pad: pad, cellRole: .columnHeader
            ).key("th")
            if card { return clip ? row.clipCorners(tl: r, tr: r, br: 0, bl: 0) : row.clipSoft(0) }
            let filled = row.bg(s.tableHeadFill)
            return clip ? filled.clipCorners(tl: r, tr: r, br: b, bl: b) : filled
        }
        guard let digest = settledTableRowDigest(
            cells: table.head, pre: data.pre?.head, maps: data.headMaps, align: table.align, tableDir: g.dir,
            natural: g.cols.natural, minWidths: g.cols.min, widths: g.fixed?.widths,
            font: font, color: s.tableHeadText, pad: pad, cellRoleTag: 1, key: "th",
            extraTag: card ? 1 : 3, extraBool: clip, extraA: r, extraB: b, liveCols: view.config.hasStreamingMotion
        ) else { return build() }
        return cachedSubtree(digest) {
            Markdown.noteBlockBuild()
            return build()
        }
    }

    func bodyRow(_ data: MarkdownTableRows, _ g: MarkdownTableGeometry, index i: Int) -> El<State> {
        let table = data.table
        let key = "r\(i)", cells = table.rows[i]
        let maps = data.rowMaps.indices.contains(i) ? data.rowMaps[i] : []
        let pre = data.pre.flatMap { $0.rows.indices.contains(i) ? $0.rows[i] : nil }
        let base = s.tableFont ?? s.body
        let font = s.tableTabular ? base.tabularNums(true) : base
        let card = s.tableBody != nil, last = i + 1 == table.rows.count
        let rounded = !card && last && g.ring != nil && s.tableRowHover != nil
        let r = rounded ? max(0, 6 - g.inset) : 0

        func build() -> El<State> {
            var row = renderTableRow(
                cells: cells, maps: maps, table: table, tableDir: g.dir, widths: g.fixed?.widths,
                natural: g.cols.natural, minWidths: g.cols.min, font: font, color: s.text, pad: s.tablePad,
                cellRole: .gridCell
            ).key(key)
            if let hover = s.tableRowHover {
                row = row.hover(hover)
                if let motion = s.hoverMotion { row = row.tokenHoverMotion(motion.enter, motion.exit) }
            }
            if card && !last { return row.borderSides(bottom: 0.5, color: s.tableRule).borderLayout() }
            return rounded ? row.clipCorners(tl: 0, tr: 0, br: r, bl: r) : row
        }
        guard !view.config.isStreaming || !table.open || !last,
              let digest = settledTableRowDigest(
                cells: cells, pre: pre, maps: maps, align: table.align, tableDir: g.dir,
                natural: g.cols.natural, minWidths: g.cols.min, widths: g.fixed?.widths,
                font: font, color: s.text, pad: s.tablePad, cellRoleTag: 2, key: key,
                extraTag: card ? 2 : 4, extraBool: card ? !last : rounded, extraA: r,
                liveCols: view.config.hasStreamingMotion
              ) else { return build() }
        return cachedSubtree(digest) {
            Markdown.noteBlockBuild()
            return build()
        }
    }

    private func tableRule(before: Int?, empty: Bool) -> El<State> {
        MarkdownTableRows.rule(before: before, empty: empty, style: s, live: view.config.hasStreamingMotion)
    }

    private func renderTable(
        _ t: MarkdownTableAST,
        pre: MarkdownPreBlock?,
        headMaps: [MarkdownSpanMap],
        rowMaps: [[MarkdownSpanMap]],
        topLevel: Bool
    ) -> El<State> {
        let data = MarkdownTableRows(table: t, preBlock: pre, headMaps: headMaps, rowMaps: rowMaps)
        let geometry = tableGeometry(data, topLevel: topLevel)
        let total = geometry.cols.natural.reduce(0, +)
        let center = geometry.center
        let inset = geometry.inset, fill = geometry.fill, ring = geometry.ring
        let fixed = geometry.fixed

        let stationaryBody = fixed != nil && s.tableBody != nil
        var frame: El<State> = col().wFull()
        var decor: El<State> = col().role(.table).wFull()
        if stationaryBody {
            decor = decor.p(inset)
        } else {
            frame = frame.p(inset)
        }
        if fixed == nil {
            frame = frame.role(.table)
        }
        if !s.tableFullWidth {
            frame = frame.maxW(total + 2 * inset)
        }
        if let fill {
            if fixed != nil {
                decor = decor.rounded(6).bg(fill)
            } else {
                frame = frame.rounded(6).bg(fill)
            }
        }
        if let ring {
            func ringed(_ element: El<State>) -> El<State> {
                let rounded = element.rounded(6)
                guard s.tableFrame != nil else { return rounded.border(0.5, ring) }
                return rounded.shadow(Shadow(y: 0, blur: 0, spread: 0.5, color: ring, inset: true))
            }
            if fixed != nil { decor = ringed(decor) }
            else { frame = ringed(frame) }
        }
        if view.config.hasStreamingMotion {
            if fixed != nil {
                decor = decor.markdownGrowthCard(0, 38)
                frame = frame.markdownGrowthCard(0, 38)
            } else {
                frame = frame.markdownGrowthCard(0, 38)
            }
        }
        let liveCols = view.config.hasStreamingMotion

        frame = frame.child(headRow(data, geometry))
        let round = ring != nil || fill != nil
        var viewportCorners = SIMD4<Float>(repeating: round ? 6 : 0)
        if let bodyLook = s.tableBody {
            let r: Float = round ? max(0, 6 - inset) : 0
            let bottom = t.rows.isEmpty ? r : bodyLook.radius
            viewportCorners = SIMD4(r, r, bottom, bottom)
            if !t.rows.isEmpty {
                var rowsCol: El<State> = col().key("tbc").wFull().clipRounded(bodyLook.radius)
                for i in t.rows.indices {
                    rowsCol = rowsCol.child(bodyRow(data, geometry, index: i))
                }
                var rows = tableMotion(rowsCol, liveCols)
                if liveCols { rows = rows.markdownGrowthCard(inset, 0) }
                if stationaryBody {
                    var background: El<State> = el().key("tb").pin(top: 0, right: inset, left: inset)
                        .spanYOf("tbc").rounded(bodyLook.radius).bg(bodyLook.fill).a11yHidden()
                    background = tableMotion(background, liveCols)
                    if liveCols { background = background.markdownGrowthCard(inset, 0) }
                    decor = decor.child(background.shadows(bodyLook.shadows))
                    frame = frame.child(rows.clipInScroll())
                } else {
                    var card: El<State> = col().key("tb").wFull().rounded(bodyLook.radius).bg(bodyLook.fill)
                    card = tableMotion(card, liveCols)
                    if liveCols { card = card.markdownGrowthCard(inset, 0) }
                    frame = frame.child(card.shadows(bodyLook.shadows).child(rows))
                }
            }
        } else {
            if fixed == nil {
                frame = ring != nil ? frame.clipRounded(6.0) : frame.clipSoft(0.0)
            }
            for i in t.rows.indices {
                frame = frame.child(tableRule(before: i, empty: false)).child(bodyRow(data, geometry, index: i))
            }
            if ring == nil { frame = frame.child(tableRule(before: nil, empty: t.rows.isEmpty)) }
        }

        if let fixed {
            let wTotal = fixed.widths.reduce(0, +)
            let cardW = wTotal + 2 * inset
            if !s.tableFullWidth { decor = decor.maxW(cardW) }
            return renderWideTableFrame(
                decor: decor, rows: frame.w(stationaryBody ? wTotal : cardW), over: fixed.over,
                cap: center ? cardW : nil, corners: viewportCorners, liveCols: liveCols
            )
        }
        let cardW = total + 2 * inset
        let proseCap: Float? = (center ? s.proseWidth : nil).map { s.tableFullWidth ? max(cardW, $0) : cardW }
        if view.config.isScrollWide {
            frame = s.tableFullWidth ? frame.maxW(proseCap ?? cardW) : frame.w(cardW)
            var viewport: El<State> = col().key("scroll").wFull().scrollX()
            if s.tableFade > 0 {
                viewport = viewport.scrollEdgeFade(s.tableFade)
            }
            // The document assigns a block key to the root. Keep the Swift
            // scroll key stable on a separate viewport for programmatic access.
            var outer: El<State> = col().wFull()
            if let cap = proseCap {
                outer = outer.maxW(cap).selfCenter()
            } else if !s.tableFullWidth {
                outer = outer.maxW(cardW)
            }
            let scroller = tableMotion(viewport, liveCols).child(tableMotion(frame, liveCols))
            return tableRootMotion(outer, liveCols).child(scroller)
        }
        if let cap = proseCap {
            frame = frame.maxW(cap).selfCenter()
        }
        return tableRootMotion(frame, liveCols)
    }

    /// The row, text, rules, viewport and shadow share one spring, including
    /// the frame where the last row closes. An instant layout still lets a
    /// running spring finish when the final target has not changed.
    private func tableMotion(_ element: El<State>, _ live: Bool) -> El<State> {
        MarkdownTableRows.motion(element, live: live)
    }

    private func tableRootMotion(_ element: El<State>, _ live: Bool) -> El<State> {
        MarkdownTableRows.motion(element, live: live, root: true)
    }

    private func renderWideTableFrame(
        decor: El<State>, rows: El<State>, over: Bool, cap: Float?, corners: SIMD4<Float>, liveCols: Bool
    ) -> El<State> {
        let sized = cap.map { decor.maxW($0).selfCenter() } ?? decor
        let root = tableRootMotion(sized, liveCols)
        var viewport: El<State> = col().key("scroll").wFull().scrollX()
        if corners == .zero {
            viewport = viewport.clipSoft(0)
        } else {
            viewport = viewport.clipCorners(tl: corners.x, tr: corners.y, br: corners.z, bl: corners.w)
        }
        if liveCols { viewport = viewport.markdownGrowthCard(0, 38) }
        if s.tableFade > 0 { viewport = viewport.scrollEdgeFade(s.tableFade) }
        viewport = tableMotion(viewport, liveCols).child(tableMotion(rows, liveCols))
        guard let colors = s.tableBar, colors.count >= 2 else { return root.child(viewport) }
        // Reserve the same path even before overflow so live column springs
        // survive the transition into a scrollable table.
        if !over {
            let wrapped = viewport.wrapScrollArea(file: "markdown/table", line: 0, column: 0)
            return root.child(tableMotion(wrapped.outer, liveCols).child(wrapped.viewport))
        }
        let bar = KitScrollBarStyle.tableOverlay(thumb: colors[0], thumbHover: colors[1]).horizontal()
        return root.child(tableMotion(viewport.scrollBarStyled(bar), liveCols))
    }

    private func renderTableRow(
        cells: [MarkdownInline],
        maps: [MarkdownSpanMap],
        table: MarkdownTableAST,
        tableDir: MarkdownDirection?,
        widths: [Float]?,
        natural: [Float],
        minWidths: [Float],
        font: TextStyle,
        color: Color,
        pad: [Float],
        cellRole: ElementRole
    ) -> El<State> {
        let total = natural.reduce(0, +)
        var r: El<State> = row().role(.row).wFull()
        let widestFirst = widths == nil && !view.config.isScrollWide && s.tableShrink == .widestFirst
        let full = s.tableFullWidth && total > 0
        let liveCols = view.config.hasStreamingMotion
        r = tableMotion(r, liveCols)
        func withColRule(_ e: El<State>, _ c: Color?) -> El<State> {
            guard let c else { return e }
            let rule: El<State> = el()
                .key("rule")
                // Logical start mirrors with the table, independent of the cell text direction.
                .pin(top: 0, bottom: 0, left: 0)
                .w(0.5)
                .bg(c)
                .a11yHidden()
            return e.child(tableMotion(rule, liveCols))
        }
        for j in 0..<natural.count {
            let rawInl = j < cells.count ? cells[j] : MarkdownInline()
            let (inl, codeLinks) = resolveLinks(rawInl)
            let m = j < maps.count ? maps[j] : nil
            let colAlign = (s.tableAlign && j < table.align.count) ? table.align[j] : .start
            var align = colAlign
            let bidi = rawInl.bidi
            let dir = bidi.direction
            if let dir, dir != tableDir {
                if align == .start { align = .end }
                else if align == .end { align = .start }
            }
            let kind: InlineBlockKind = cellRole == .columnHeader ? .tableHeader : .tableCell
            let shortcuts = MarkdownShortcuts(inl, style: s, streaming: view.config.isStreaming)
            let decor = inlineDecorations(inl, shortcuts: shortcuts, kind: kind, font: font, color: color)
            let pills = view.config.linkPolicy.chips(inl)
            let rendered = buildResolvedTextSpans(inl, codeLinks: codeLinks, shortcuts: shortcuts, pills: pills, font: font, baseColor: color)
            let spans = decor?.styled(rendered.spans, in: inl.text, font: font) ?? rendered.spans
            // Keep the shaped line independent of the moving width when it is guaranteed
            // to fit at either endpoint. Other cells still need full word wrapping, even
            // in scroll-wide tables (replacement icons and chips affect the line width).
            let leftPad = (j == 0 && s.tableFlushLeft) ? 0 : pad[0]
            let minimum: Float
            if let widths, j < widths.count { minimum = widths[j] }
            else { minimum = view.config.isScrollWide ? natural[j] : minWidths[j] }
            let available = max(0, minimum - leftPad - pad[0])
            let singleLineAligned = (align != .start || (dir ?? tableDir) == .rtl)
                && !view.config.wrapAnywhere && !inl.text.isEmpty && !inl.text.contains("\n")
                && decor == nil && shortcuts.isEmpty && pills.chips.isEmpty
                && !hasLinkIcon(inl: inl, codeLinks: codeLinks, pills: pills)
                && view.config.emojiFn == nil && !inl.spans.contains { $0.style == .math }
                && TextMeasure.contentWidths(inl.text, spans: spans, style: rendered.style).1 <= available + 0.001
            var cellText: El<State> = rich(spans).font(rendered.style).color(color).textAlign(align.textAlign)
                .wrap(singleLineAligned ? .noWrap : .wrap).wrapGreedy(!singleLineAligned)
            if view.config.wrapAnywhere {
                cellText = cellText.wrapAnywhere()
            }
            cellText = withMath(cellText, inl: inl, font: font, ink: color)
            cellText = withEmoji(cellText, inl: inl, font: font)
            let rawContent: El<State> = withReveal(cellText).wFull()
            let selected = selectInline(bidi.isolate(rawContent).markdownDirection(dir), inl: inl, codeLinks: codeLinks, pills: pills,
                                        shortcuts: shortcuts, decor: decor, font: font, color: color, map: m)
            var content = decor?.applying(to: selected, text: inl.text, selectable: view.config.isSelectable) ?? selected
            content = tableMotion(content, liveCols)
            if !liveCols {
                for i in content.children.indices where content.children[i].layoutAnim == nil {
                    content.children[i].layoutAnim = .instant
                }
            }
            var cell: El<State> = col().key("c\(j)").role(cellRole)
            if let fixed = widths, j < fixed.count {
                cell = cell.w(fixed[j])
            } else if widestFirst && !full {
                cell = cell.grow(1).minW(minWidths[j]).maxW(max(natural[j], minWidths[j]))
            } else if widestFirst && full {
                cell = cell.grow(Self.widestFirstCellGrow).minW(minWidths[j]).maxW(max(natural[j], minWidths[j]))
            } else if full && !view.config.isScrollWide {
                cell = cell.wFrac(natural[j] / total).shrink(1).minW(minWidths[j])
            } else if full && view.config.isScrollWide {
                cell = cell.wFrac(natural[j] / total).shrink(1).minW(natural[j])
            } else {
                cell = cell.w(natural[j]).shrink(1).minW(minWidths[j])
            }
            // Clipped: a word wider than a shrunk column (or a row still streaming in) must
            // not run into the next column. Columns glide only while an open table streams.
            cell = cell.pl(leftPad).pr(pad[0]).py(pad[1]).clipSoft(0.0)
            cell = tableMotion(cell, liveCols).child(content)
            let colRule: Color? = j > 0 ? s.tableColRule : nil
            if widestFirst && full {
                let share = natural[j] / total
                func gapEl(_ key: String, _ g: Float) -> El<State> {
                    let gap: El<State> = el().key(key).grow(g).a11yHidden()
                    return tableMotion(gap, liveCols)
                }
                switch colAlign {
                case .start:
                    r = r.child(withColRule(cell, colRule)).child(gapEl("g\(j)", share))
                case .end:
                    r = r.child(withColRule(gapEl("g\(j)", share), colRule)).child(cell)
                case .center:
                    r = r
                        .child(withColRule(gapEl("g\(j)l", share * 0.5), colRule))
                        .child(cell)
                        .child(gapEl("g\(j)r", share * 0.5))
                }
            } else {
                r = r.child(withColRule(cell, colRule))
            }
        }
        return r
    }

    /// Measure all streaming and small tables exactly. For a large settled
    /// table, sample body cells without changing row content or wrapping.
    private func measureTableColumns(
        _ t: MarkdownTableAST,
        preBlock: MarkdownPreBlock?,
        colCount n: Int,
        settledRows: ArraySlice<[MarkdownInline]>
    ) -> MarkdownTableColumns {
        let rawTableFont = s.tableFont ?? s.body
        let baseFont = s.tableTabular ? rawTableFont.tabularNums(true) : rawTableFont
        let rawHeadFont = TextStyle(size: rawTableFont.size, weight: s.tableHeadWeight ?? s.strongWeight, lineHeight: rawTableFont.lineHeight, family: rawTableFont.family, features: rawTableFont.features)
        let headFont = s.tableTabular ? rawHeadFont.tabularNums(true) : rawHeadFont
        let headPad = s.tableHeadPad ?? s.tablePad

        // An unkeyed inline handler runs for each measurement. In this case,
        // avoid hashing each cell and invoking its link resolvers for a cache
        // that would never be read.
        let caches = view.canMemoInline ? MarkdownTableWidthCaches.shared : nil
        let pre = preBlock?.table
        let sampled = !view.config.isStreaming && settledRows.count > 32
        let epoch = caches == nil ? 0 : Rune.fontEpoch()
        var tableHash = MarkdownPairHasher()
        var fastKey: MarkdownDigest128?
        func lookup(_ key: MarkdownDigest128) -> MarkdownTableColumns? {
            guard let hit = caches?.widths.get(key), hit.natural.count == n,
                  hit.min.count == n, hit.fit.count == n else { return nil }
            return hit
        }
        if caches != nil {
            tableHash.writeInt(n)
            tableHash.writeBool(sampled)
            tableHash.writeInt(settledRows.count)
            tableHash.writeFloat(s.tableMinColumn)
            tableHash.writeInt(s.tablePad.count)
            for p in s.tablePad { tableHash.writeFloat(p) }
            tableHash.writeInt(headPad.count)
            for p in headPad { tableHash.writeFloat(p) }
            tableHash.writeBool(s.tableFlushLeft)
            // A repeat lookup must return before scanning or hashing tail cells.
            if settledRows.count == t.rows.count, let preBlock, pre?.rows.count == settledRows.count {
                fastKey = tableWidthDigest(preBlock, head: headFont, body: baseFont, epoch: epoch, key: tableHash)
                if let fastKey, let hit = lookup(fastKey) {
                    Markdown.noteTableSample(0, scanned: false)
                    return hit
                }
            }
        }

        let indices = sampled ? MarkdownTableRows.sampleIndices(settledRows, columns: n) : nil
        let bodyCount = indices?.count ?? settledRows.count
        let keys: (table: MarkdownDigest128, head: MarkdownDigest128, body: [MarkdownDigest128])?
        if caches != nil {
            let headRKey = tableRowWidthKey(cells: t.head, pre: pre?.head, colCount: n, font: headFont, epoch: epoch, header: true)
            var bodyRKeys: [MarkdownDigest128] = []
            bodyRKeys.reserveCapacity(bodyCount)
            for slot in 0..<bodyCount {
                let i = indices?[slot] ?? slot
                let rpre: MarkdownPreRow? = pre.flatMap { i < $0.rows.count ? $0.rows[i] : nil }
                bodyRKeys.append(tableRowWidthKey(cells: settledRows[i], pre: rpre, colCount: n, font: baseFont, epoch: epoch))
            }
            if let fastKey {
                keys = (fastKey, headRKey, bodyRKeys)
            } else {
                tableHash.writeByte(0)
                if let indices {
                    tableHash.writeInt(indices.count)
                    for i in indices { tableHash.writeInt(i) }
                }
                tableHash.writeDigest(headRKey)
                tableHash.writeInt(bodyRKeys.count)
                for rk in bodyRKeys { tableHash.writeDigest(rk) }
                let tableKey = tableHash.finish128()
                if let hit = lookup(tableKey) {
                    Markdown.noteTableSample(0, scanned: sampled)
                    return hit
                }
                keys = (tableKey, headRKey, bodyRKeys)
            }
        } else {
            keys = nil
        }
        Markdown.noteTableSample(bodyCount, scanned: sampled)

        func measureRow(_ cells: [MarkdownInline], rkey: MarkdownDigest128?, font: TextStyle, header: Bool) -> MarkdownTableRowWidths {
            if let caches, let rkey, let hit = caches.rowWidths.get(rkey),
               hit.natural.count == n && hit.fit.count == n {
                return hit
            }
            Markdown.noteTableRowMeasurement()
            var natural = Array(repeating: Float(0), count: n)
            var fit = Array(repeating: Float(0), count: n)
            for j in 0..<min(n, cells.count) {
                let inl = cells[j]
                if inl.text.isEmpty && view.inlineTextHandler == nil { continue }
                let color = header ? s.tableHeadText : s.text
                let (resolved, codeLinks) = resolveLinks(inl)
                let shortcuts = MarkdownShortcuts(resolved, style: s, streaming: view.config.isStreaming)
                let decor = inlineDecorations(resolved, shortcuts: shortcuts, kind: header ? .tableHeader : .tableCell, font: font, color: color)
                if inl.text.isEmpty, decor?.boxes.isEmpty != false { continue }
                let pills = view.config.linkPolicy.chips(resolved)
                let rendered = buildResolvedTextSpans(resolved, codeLinks: codeLinks, shortcuts: shortcuts, pills: pills, font: font, baseColor: color)
                let spans = decor?.styled(rendered.spans, in: inl.text, font: font) ?? rendered.spans
                let rawWidths: (min: Float, max: Float) = inl.text.isEmpty ? (0, 0)
                    : TextMeasure.contentWidths(inl.text, spans: spans, style: rendered.style)
                let measured = emojiContentWidths(inl, font: font, widths: rawWidths)
                let keyed = shortcuts.contentWidths(measured, spans: spans, style: s, font: font)
                let decorated = decor?.widths(keyed, spans: spans, font: font) ?? keyed
                let (minW, maxW) = pills.contentWidths(decorated, spans: spans, font: font)
                // Closed spans include their closing pad in the text. Only
                // open code that still draws as code needs the extra advance.
                let textLen = resolved.text.utf8.count
                let openEnd = resolved.spans.contains { span in
                    guard span.style == .code, span.end >= textLen,
                          !Self.containsCodeRange(codeLinks.matched, (span.start, span.end)),
                          !shortcuts.suppresses(span) else { return false }
                    return !resolved.links.contains {
                        $0.start <= span.start && span.end <= $0.end &&
                            ($0.start < span.start || span.end < $0.end)
                    }
                }
                let padVal: Float = openEnd ? s.inlineCodePad : 0
                natural[j] = maxW + padVal + 0.01
                fit[j] = minW + padVal + 0.01
            }
            let rw = MarkdownTableRowWidths(natural: natural, fit: fit)
            if let caches, let rkey { caches.rowWidths.insert(rkey, value: rw, bytes: 8 * n + 48) }
            return rw
        }

        func foldRows(_ rows: ArraySlice<[MarkdownInline]>, font: TextStyle, header: Bool = false) -> ([Float], [Float], [Float]) {
            var natural = Array(repeating: Float(0), count: n)
            var fit = Array(repeating: Float(0), count: n)
            for index in 0..<(header ? 1 : bodyCount) {
                let row = rows[header ? 0 : (indices?[index] ?? index)]
                let key = header ? keys?.head : keys?.body[index]
                let rw = measureRow(row, rkey: key, font: font, header: header)
                if rw.natural.count == n && rw.fit.count == n {
                    for j in 0..<n {
                        natural[j] = max(natural[j], rw.natural[j])
                        fit[j] = max(fit[j], rw.fit[j])
                    }
                }
            }
            let mins = fit.map { min($0, s.tableMinColumn) }
            return (natural, mins, fit)
        }

        let (hn, hm, hf) = foldRows([t.head][...], font: headFont, header: true)
        let (bn, bm, bf) = foldRows(settledRows, font: baseFont)
        let headPadX = headPad[0]
        let bodyPadX = s.tablePad[0]
        let hasBody = !settledRows.isEmpty

        func pad(_ j: Int, _ x: Float) -> Float {
            ((j == 0 && s.tableFlushLeft) ? 0 : x) + x
        }

        var nat: [Float] = []
        var mins: [Float] = []
        var fits: [Float] = []
        nat.reserveCapacity(n)
        mins.reserveCapacity(n)
        fits.reserveCapacity(n)
        for j in 0..<n {
            let hp = pad(j, headPadX)
            let bp = pad(j, bodyPadX)
            nat.append(hasBody ? max(hn[j] + hp, bn[j] + bp) : (hn[j] + hp))
            mins.append(hasBody ? max(hm[j] + hp, bm[j] + bp) : (hm[j] + hp))
            fits.append(hasBody ? max(hf[j] + hp, bf[j] + bp) : (hf[j] + hp))
        }
        let cols = MarkdownTableColumns(natural: nat, min: mins, fit: fits)
        if let caches, let keys { caches.widths.insert(keys.table, value: cols, bytes: 12 * n + 64) }
        return cols
    }

    private func expandTabs(_ code: String) -> String {
        guard code.contains("\t") else { return code }
        var out = ""
        var col = 0
        for ch in code {
            if ch == "\t" {
                let pad = 4 - (col % 4)
                out.append(String(repeating: " ", count: pad))
                col += pad
            } else if ch == "\n" {
                out.append(ch)
                col = 0
            } else {
                out.append(ch)
                col += 1
            }
        }
        return out
    }
}

private extension MarkdownBlockMap {
    var listMaps: [[MarkdownBlockMap]]? {
        if case let .list(m) = self { return m }
        return nil
    }
    var quoteMaps: [MarkdownBlockMap]? {
        if case let .quote(m) = self { return m }
        return nil
    }
}

// MARK: - Kit.markdown Legacy + Convenience Entry Points

extension Kit {
    /// Renders a CommonMark + GFM Markdown document into a native `Rune` element tree (`Kit::markdown`).
    public func markdown<State>(_ source: String, key: String = "md") -> El<State> {
        markdown(source, key: key, searchQuery: nil, activeMatch: nil, streaming: false)
    }

    /// Renders Markdown with optional search highlighting and streaming stabilization.
    public func markdown<State>(
        _ source: String,
        key: String = "md",
        searchQuery: String?,
        activeMatch: Int? = nil,
        streaming: Bool = false
    ) -> El<State> {
        var md = Markdown(source).streaming(streaming)
        if let q = searchQuery, !q.isEmpty {
            let matches = md.find(q, caseSensitivity: .insensitive)
            let items: [(ranges: [Range<Int>], style: MarkdownHighlight)] = matches.enumerated().map { idx, range in
                ([range], MarkdownHighlight.match().current(activeMatch == idx))
            }
            md = md.highlights(items)
        }
        return md.build(self).key(key)
    }
}

// MARK: - UTF-8 Helpers

private func utf8Slice(_ str: String, range: Range<Int>) -> String? {
    let total = str.utf8.count
    let lo = max(0, min(total, range.lowerBound))
    let hi = max(lo, min(total, range.upperBound))
    let sIdx = str.utf8.index(str.startIndex, offsetBy: lo)
    let eIdx = str.utf8.index(str.startIndex, offsetBy: hi)
    return String(str[sIdx..<eIdx])
}

private func isUTF8Boundary(_ str: String, _ byteOffset: Int) -> Bool {
    if let isBoundary = str.utf8.withContiguousStorageIfAvailable({ buf -> Bool in
        guard byteOffset >= 0 && byteOffset <= buf.count else { return false }
        if byteOffset == 0 || byteOffset == buf.count { return true }
        return (buf[byteOffset] & 0xC0) != 0x80
    }) {
        return isBoundary
    }
    guard byteOffset >= 0 && byteOffset <= str.utf8.count else { return false }
    if byteOffset == 0 || byteOffset == str.utf8.count { return true }
    let idx = str.utf8.index(str.startIndex, offsetBy: byteOffset)
    return idx.samePosition(in: str.unicodeScalars) != nil
}

private func floorUTF8Boundary(_ str: String, byte: Int) -> Int {
    var b = max(0, min(str.utf8.count, byte))
    while b > 0 && !isUTF8Boundary(str, b) { b -= 1 }
    return b
}

private func ceilUTF8Boundary(_ str: String, byte: Int) -> Int {
    let maxB = str.utf8.count
    var b = max(0, min(maxB, byte))
    while b < maxB && !isUTF8Boundary(str, b) { b += 1 }
    return b
}

private extension String {
    func trimmingTrailingWhitespaceOnly() -> String {
        var copy = self
        while let last = copy.last, last.isWhitespace {
            copy.removeLast()
        }
        return copy
    }
}

private enum MarkdownRendererShared {
    static let shells: Set<String> = ["bash", "sh", "shell", "zsh", "fish", "console", "terminal"]
    static let plainLangs: Set<String> = ["text", "txt", "plain", "plaintext"]
}

fileprivate extension El {
    /// Forwards to core `El.growthCard(_:_:)` (`crates/rune/src/el/pixel_snap.rs`, upstream
    /// 0fe180b4b): clamps a card's painted bottom to its enclosing streaming growth row's
    /// presented bottom minus `insetBottom` (above `minH`).
    func markdownGrowthCard(_ insetBottom: Float, _ minH: Float) -> Self {
        growthCard(insetBottom, minH)
    }
}
