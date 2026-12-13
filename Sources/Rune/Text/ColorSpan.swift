// rune-text/src/layout/span.rs

/// One glyph color in logical UTF-8 byte coordinates. Two 32-bit offsets
/// and the four color channels take 24 bytes, independent of pointer width.
@frozen public struct ColorSpan: Hashable, Sendable {
    @usableFromInline var lower: UInt32
    @usableFromInline var upper: UInt32
    public var color: Color

    public init(_ start: Int, _ end: Int, _ color: Color) {
        lower = UInt32(clamping: start)
        upper = UInt32(clamping: end)
        self.color = color
    }

    public init(_ range: Range<Int>, color: Color) {
        self.init(range.lowerBound, range.upperBound, color)
    }

    public init(start: Int, end: Int, color: Color) { self.init(start, end, color) }

    public var start: Int {
        get { Int(clamping: lower) }
        set { lower = UInt32(clamping: newValue) }
    }

    public var end: Int {
        get { Int(clamping: upper) }
        set { upper = UInt32(clamping: newValue) }
    }

    public var byteRange: Range<Int> { start..<max(start, end) }
    public func toSpan() -> RichSpan { RichSpan(byteRange).color(color) }
}

/// Flatten overlapping paint in declaration order, dropping empty ranges
/// and coalescing exactly adjacent runs of the same color.
public func flattenColorSpans(_ spans: [ColorSpan]) -> [ColorSpan] {
    let map = SpanMap<Color>(spans.lazy.map { ($0.byteRange, $0.color) })
    var output: [ColorSpan] = []
    output.reserveCapacity(map.count)
    for item in map.entries {
        if let last = output.last, last.end == item.start, last.color == item.value {
            output[output.count - 1].end = item.end
        } else {
            output.append(ColorSpan(item.start, item.end, item.value))
        }
    }
    return output
}

extension Array where Element == ColorSpan {
    /// First run whose end lies after the byte. Requires sorted disjoint ranges.
    func colorIndex(at byte: Int) -> Int {
        var low = 0, high = count
        while low < high {
            let mid = low + (high - low) / 2
            if self[mid].end <= byte { low = mid + 1 } else { high = mid }
        }
        return low
    }
}
