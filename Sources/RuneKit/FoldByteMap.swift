#if !RuneKitCoreOnly || RuneKitCodeEditor
/// UTF-8 byte offsets shared by the editor, gutter and layout snapshots.
/// A collapsed source interval maps to its left edge in both directions.
/// Binary searches use one prefix sum per hidden run without retaining the source.
public struct FoldByteMap: Equatable, Sendable {
    public let sourceLen: Int
    public let concealedRanges: [Range<Int>]
    private let removed: [Int]

    public var isEmpty: Bool { concealedRanges.isEmpty }
    public var spanCount: Int { concealedRanges.count }
    public var hiddenByteCount: Int { removed.last ?? 0 }
    public var displayLen: Int { sourceLen - hiddenByteCount }

    private init(length: Int, normalized: [Range<Int>]) {
        sourceLen = max(0, length)
        concealedRanges = normalized
        var hidden = 0
        removed = normalized.map {
            hidden += $0.count
            return hidden
        }
    }

    public static func empty(_ sourceLen: Int) -> Self { Self(length: sourceLen, normalized: []) }

    /// Clip to the source, round invalid UTF-8 endpoints down and coalesce overlapping or adjacent runs.
    public static func fromConcealed(_ source: String, _ concealed: [Range<Int>]) -> Self {
        let length = source.utf8.count
        guard !source.isEmpty, !concealed.isEmpty else { return .empty(length) }
        var previous = -1
        let ordered = concealed.allSatisfy { range in
            defer { previous = range.upperBound }
            return !range.isEmpty && range.lowerBound > previous && range.upperBound <= length
                && CodeSource.floorByte(source, range.lowerBound) == range.lowerBound
                && CodeSource.floorByte(source, range.upperBound) == range.upperBound
        }
        if ordered { return Self(length: length, normalized: concealed) }

        var ranges = concealed.compactMap { range -> Range<Int>? in
            let start = CodeSource.floorByte(source, range.lowerBound)
            let end = CodeSource.floorByte(source, range.upperBound)
            return start < end ? start..<end : nil
        }
        ranges.sort { $0.lowerBound < $1.lowerBound }
        var used = 0
        for i in ranges.indices {
            let range = ranges[i]
            if used > 0, ranges[used - 1].upperBound >= range.lowerBound {
                let old = ranges[used - 1]
                ranges[used - 1] = old.lowerBound..<max(old.upperBound, range.upperBound)
            } else {
                ranges[used] = range
                used += 1
            }
        }
        ranges.removeLast(ranges.count - used)
        return Self(length: length, normalized: ranges)
    }

    public init(_ source: String, concealed: [Range<Int>]) {
        self = .fromConcealed(source, concealed)
    }

    public func displayText(_ source: String) -> String {
        CodeSource.strip(source, concealedRanges)
    }

    /// Maps raw UTF-8 offsets, including offsets within a scalar. FoldMap's
    /// source-taking overload rounds the input to a scalar boundary first.
    public func sourceToDisplayByte(_ sourceByte: Int) -> Int {
        let source = min(sourceLen, max(0, sourceByte))
        let index = CodeSource.partition(spanCount) { concealedRanges[$0].upperBound <= source }
        let hidden = index > 0 ? removed[index - 1] : 0
        let start = index < spanCount ? concealedRanges[index].lowerBound : source
        return min(start, source) - hidden
    }

    public func displayToSourceByte(_ displayByte: Int) -> Int {
        let display = min(sourceLen, max(0, displayByte))
        let index = CodeSource.partition(spanCount) { i in
            concealedRanges[i].upperBound - removed[i] < display
        }
        let hidden = index == 0 ? 0 : removed[index - 1]
        return min(display, sourceLen - hidden) + hidden
    }
}

/// Linear lookup over sorted, disjoint source ranges. Use FoldByteMap for repeated queries.
public func mapSourceToDisplayByte(_ concealed: [Range<Int>], _ sourceByte: Int) -> Int {
    let source = max(0, sourceByte)
    var hidden = 0
    for range in concealed {
        let lo = max(0, range.lowerBound)
        if source <= lo { break }
        if source < range.upperBound { return max(0, lo - hidden) }
        hidden += min(source - hidden, max(0, range.upperBound) - lo)
    }
    return max(0, source - hidden)
}

/// At a concealed interval's display edge the source position is the fold header's end.
public func mapDisplayToSourceByte(_ concealed: [Range<Int>], _ displayByte: Int, _ sourceLen: Int) -> Int {
    let limit = max(0, sourceLen)
    var source = min(limit, max(0, displayByte))
    for range in concealed {
        let lo = max(0, range.lowerBound)
        if source <= lo { break }
        source += min(limit - source, max(0, range.upperBound) - lo)
    }
    return source
}
#endif
