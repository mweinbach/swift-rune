/// A static text projection retains the authored spelling for copy and accessibility. Only
/// replacements, hidden bytes and case expansions require entries in the offset map.
public struct TextCaseMapping: Sendable, Equatable {
    public let displayed: String
    public let authored: String
    private let map: DisplayMap
    internal var sourceUncopied: [Range<Int>] = []
    public var hasConcealed: Bool { map.spans.contains(where: \.isConcealed) }
    public var shownLen: Int { map.displayLen }

    public init(source: String, textCase: TextCase) {
        self.init(source: source, defaultCase: textCase)
    }

    /// Later case ranges override earlier ranges. A literal replacement is atomic, and
    /// concealment wins when it overlaps a replacement.
    public init(
        source: String, defaultCase: TextCase? = nil, caseRanges: [(Range<Int>, TextCase)] = [],
        concealed: [Range<Int>] = [], replacements: [TextReplacement] = []
    ) {
        let hidden = DisplayTransforms.canonicalizeConcealed(source, concealed)
        let replacements = DisplayTransforms.canonicalizeReplacements(source, replacements)
        let cases = Self.caseRuns(source, defaultCase: defaultCase, ranges: caseRanges)
        var shown = ""
        shown.reserveCapacity(source.utf8.count)
        var spans: [(Range<Int>, Int)] = []
        spans.reserveCapacity(hidden.count + replacements.count)
        var cursor = 0
        var runIndex = 0

        func appendSource(until end: Int) {
            while cursor < end && runIndex < cases.count {
                let run = cases[runIndex]
                let hi = min(run.range.upperBound, end)
                if hi > cursor {
                    Self.appendRange(source, cursor..<hi, mode: run.mode, shown: &shown, spans: &spans)
                    cursor = hi
                }
                if run.range.upperBound <= cursor { runIndex += 1 }
            }
        }
        func appendReplacement(_ range: Range<Int>, _ literal: String) {
            appendSource(until: range.lowerBound)
            spans.append((range, literal.utf8.count))
            shown.append(literal)
            cursor = range.upperBound
        }
        var h = 0
        for item in replacements {
            while h < hidden.count && hidden[h].upperBound <= item.range.lowerBound {
                appendReplacement(hidden[h], "")
                h += 1
            }
            if h == hidden.count || item.range.upperBound <= hidden[h].lowerBound {
                appendReplacement(item.range, item.text)
            }
        }
        for range in hidden.dropFirst(h) { appendReplacement(range, "") }
        appendSource(until: source.utf8.count)
        authored = source
        displayed = shown
        map = .fromReplacements(modelLen: source.utf8.count, spans)
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.map == rhs.map && lhs.sourceUncopied == rhs.sourceUncopied &&
            TextUTF8Key.equalBytes(lhs.authored, rhs.authored) && TextUTF8Key.equalBytes(lhs.displayed, rhs.displayed)
    }

    internal static func caseRuns(
        _ source: String, defaultCase: TextCase?, ranges: [(Range<Int>, TextCase)]
    ) -> [(range: Range<Int>, mode: TextCase?)] {
        let len = source.utf8.count
        guard !ranges.isEmpty else { return [(0..<len, defaultCase)] }
        var edges: [(offset: Int, index: Int, starts: Bool)] = []
        edges.reserveCapacity(2 * ranges.count)
        for (index, item) in ranges.enumerated() {
            let lo = max(0, min(item.0.lowerBound, len))
            let hi = max(0, min(item.0.upperBound, len))
            guard lo < hi, DisplayTransforms.floorCharBoundary(source, lo) == lo,
                  DisplayTransforms.floorCharBoundary(source, hi) == hi else { continue }
            edges.append((lo, index, true))
            edges.append((hi, index, false))
        }
        edges.sort { $0.offset < $1.offset }
        var active: Set<Int> = []
        var runs: [(range: Range<Int>, mode: TextCase?)] = []
        var cursor = 0
        func close(_ end: Int) {
            guard cursor < end else { return }
            let mode = active.max().map { ranges[$0].1 } ?? defaultCase
            if let last = runs.last, last.mode == mode {
                runs[runs.count - 1].range = last.range.lowerBound..<end
            } else {
                runs.append((cursor..<end, mode))
            }
            cursor = end
        }
        for edge in edges {
            close(edge.offset)
            if edge.starts { active.insert(edge.index) } else { active.remove(edge.index) }
        }
        close(len)
        return runs
    }

    private static func appendRange(
        _ source: String, _ range: Range<Int>, mode: TextCase?, shown: inout String,
        spans: inout [(Range<Int>, Int)]
    ) {
        let bytes = source.utf8
        let lo = bytes.index(bytes.startIndex, offsetBy: range.lowerBound)
        let hi = bytes.index(lo, offsetBy: range.count)
        let piece = range.count == bytes.count ? source : String(decoding: bytes[lo..<hi], as: UTF8.self)
        guard let mode else { shown.append(piece); return }
        if piece.utf8.allSatisfy({ $0 < 128 }) {
            shown.append(mode == .uppercase ? piece.uppercased() : piece.lowercased())
            return
        }
        // Final sigma depends on neighboring cased letters in the same uninterrupted run.
        let scalars = Array(piece.unicodeScalars)
        var cursor = range.lowerBound
        for (i, scalar) in scalars.enumerated() {
            let transformed: String
            if mode == .uppercase {
                transformed = String(scalar).uppercased()
            } else if scalar == "\u{03A3}" {
                let left = scalars[..<i].reversed().first { !$0.properties.isCaseIgnorable }
                let right = scalars[(i + 1)...].first { !$0.properties.isCaseIgnorable }
                transformed = left?.properties.isCased == true && right?.properties.isCased != true ? "\u{03C2}" : "\u{03C3}"
            } else {
                transformed = String(scalar).lowercased()
            }
            let end = cursor + scalar.utf8.count
            if transformed.utf8.count != scalar.utf8.count || transformed.unicodeScalars.count != 1 {
                spans.append((cursor..<end, transformed.utf8.count))
            }
            shown.append(transformed)
            cursor = end
        }
    }

    private func aligned(_ offset: Int, in text: String, up: Bool) -> Int {
        let floor = DisplayTransforms.floorCharBoundary(text, offset)
        guard up && floor < text.utf8.count && floor < offset else { return floor }
        let bytes = text.utf8
        var i = floor + 1
        while i < bytes.count && bytes[bytes.index(bytes.startIndex, offsetBy: i)] & 0xC0 == 0x80 { i += 1 }
        return i
    }

    public func displayedOffset(forSourceUTF8Offset offset: Int, up: Bool = false) -> Int {
        let byte = aligned(offset, in: authored, up: up)
        return up ? map.modelToDisplayEnd(byte) : map.modelToDisplay(byte)
    }

    private func sourceOffset(_ offset: Int, up: Bool, extendEdges: Bool) -> Int {
        let byte = aligned(offset, in: displayed, up: up)
        if extendEdges {
            if !up && byte == 0 { return 0 }
            if up && byte == map.displayLen { return map.modelLen }
        }
        let left = map.displayToModelStart(byte)
        let right = map.displayToModel(byte)
        if left == right { return left }
        // A selection ending at a fold boundary stops before the hidden bytes. A selection
        // beginning there starts after them. Inside a visible replacement use the whole atom.
        let concealed = map.modelToDisplay(left) == map.modelToDisplay(right)
        return up != concealed ? right : left
    }

    public func sourceOffset(forDisplayedUTF8Offset offset: Int, up: Bool = false) -> Int {
        sourceOffset(offset, up: up, extendEdges: true)
    }

    public func displayedRange(forSourceUTF8Range range: Range<Int>) -> Range<Int> {
        let lo = displayedOffset(forSourceUTF8Offset: range.lowerBound)
        let hi = range.isEmpty ? lo : displayedOffset(forSourceUTF8Offset: range.upperBound, up: true)
        return min(lo, hi)..<max(lo, hi)
    }

    public func sourceRange(forDisplayedUTF8Range range: Range<Int>) -> Range<Int> {
        let lo = sourceOffset(range.lowerBound, up: false, extendEdges: true)
        let hi = sourceOffset(range.upperBound, up: true, extendEdges: true)
        return min(lo, hi)..<hi
    }

    /// For link labels and highlights, exclude concealed bytes at the outside edges.
    public func innerSourceRange(forDisplayedUTF8Range range: Range<Int>) -> Range<Int> {
        let lo = sourceOffset(range.lowerBound, up: false, extendEdges: false)
        let hi = sourceOffset(range.upperBound, up: true, extendEdges: false)
        return min(lo, hi)..<hi
    }
}
