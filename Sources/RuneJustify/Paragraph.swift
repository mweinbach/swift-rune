/// A measurement-only paragraph solver. All distances use the caller's units.
public enum Mode: Sendable { case balanced, strict }
public enum Ending: Sendable { case soft, fit }
public enum LineCount: Sendable, Equatable { case exactly(Int), ragged }
public enum Invalid: Error, Equatable { case measure, policy, lineCount, space }

public struct Options: Sendable, Equatable {
    public var stretch = 0.6
    public var shrink = 0.25
    public var mode = Mode.balanced
    public var tracking = 0.3
    public var compressionPenalty = 2.0
    public var emergencyStretch = 0.15
    public var hanging = 1.0
    public var opening = 0.3
    public var protrusion = 1.0
    public var adjacentPenalty = 100.0
    public var lastLine = 0.33
    public var ending = Ending.fit
    public var widowPenalty = 300.0
    public var lines: LineCount?

    public init() {}
}

public struct Paragraph: Sendable {
    public var space: Double
    public var count: Int { widths.count - 1 }
    public var isEmpty: Bool { count == 0 }

    // Word and gap prefix sums give constant-time widths for any candidate line.
    private var widths = [0.0]
    private var chars = [0.0]
    private var inner = [0.0]
    private var gaps = [0.0]
    private var opportunities = [0.0]
    internal private(set) var endHangs = [Double]()
    internal private(set) var startHangs = [Double]()
    internal private(set) var startProtrusions: [Double]?
    internal private(set) var endProtrusions: [Double]?

    public init(space: Double) { self.space = space }

    public static func fromText(_ text: String, measure: (String) -> Double) -> Self {
        var result = Self(space: measure(" "))
        // Split by ASCII whitespace scalars. An extended grapheme can
        // contain CRLF or a space followed by a nonspacing mark.
        for word in text.unicodeScalars.split(whereSeparator: {
            switch $0.value {
            case 9, 10, 12, 13, 32: true
            default: false
            }
        }) {
            if !result.isEmpty { result.pushGap(width: result.space) }
            let width = measure(String(word))
            let index = result.count
            result.pushWord(width: width, characters: Double(word.count))
            let punctuation = word.reversed().prefix { ".,;:!?…’”'\"".unicodeScalars.contains($0) }
            if !punctuation.isEmpty {
                let suffix = word.suffix(punctuation.count)
                result.setEndHang(index, min(width, measure(String(suffix))))
            }
            if let first = word.first, "“‘\"'«‹".unicodeScalars.contains(first) {
                result.setStartHang(index, min(width, measure(String(first))))
            }
        }
        return result
    }

    /// Inner spaces stretch but never permit a break.
    public mutating func pushWord(width: Double, characters: Double, inner: Int = 0) {
        precondition(count == 0 || gaps.count == count + 1, "Insert a gap between words")
        widths.append(widths[count] + width)
        chars.append(chars[chars.count - 1] + characters)
        self.inner.append(self.inner[self.inner.count - 1] + Double(inner))
        endHangs.append(0)
        startHangs.append(0)
        startProtrusions?.append(0)
        endProtrusions?.append(0)
    }

    public mutating func pushGap(width: Double, opportunities: Int = 1) {
        precondition(count > 0 && gaps.count == count, "A gap must follow a word")
        gaps.append(gaps[count - 1] + width)
        self.opportunities.append(self.opportunities[count - 1] + Double(opportunities))
    }

    public mutating func setStartHang(_ word: Int, _ amount: Double) { startHangs[word] = amount }
    public mutating func setEndHang(_ word: Int, _ amount: Double) { endHangs[word] = amount }
    public mutating func setProtrusions(start: [Double], end: [Double]) {
        precondition(start.count == count && end.count == count)
        startProtrusions = start
        endProtrusions = end
    }

    public func natural(_ start: Int, _ end: Int) -> Double {
        widths[end] - widths[start] + gaps[end - 1] - gaps[start]
    }

    public func opportunities(_ start: Int, _ end: Int) -> Double {
        opportunities[end - 1] - opportunities[start] + inner[end] - inner[start]
    }

    internal func characters(_ start: Int, _ end: Int) -> Double {
        chars[end] - chars[start] + Double(end - start - 1)
    }

    /// Pruning earlier breaks is valid only if adding a word cannot shorten a compressed line.
    internal func isMonotone(_ options: Options) -> Bool {
        let compression = space * options.shrink
        for i in 0..<count {
            if widths[i + 1] - widths[i] - (inner[i + 1] - inner[i]) * compression
                < (chars[i + 1] - chars[i]) * options.tracking { return false }
            if i > 0 && gaps[i] - gaps[i - 1] - (opportunities[i] - opportunities[i - 1]) * compression
                < options.tracking { return false }
        }
        return true
    }
}

public struct Line: Sendable, Equatable {
    public let start, end: Int
    public let width, natural, wordSpacing, tracking, hanging, opening, residual: Double
    public let relaxed, last: Bool
    public let fitness: Int
    public internal(set) var cost: Double

    public func setWidth(_ paragraph: Paragraph) -> Double {
        natural + wordSpacing * paragraph.opportunities(start, end) + tracking * paragraph.characters(start, end)
    }
}

public struct Layout: Sendable, Equatable {
    public let lines: [Line]
    public let cost: Double
    public let candidates: Int
}
