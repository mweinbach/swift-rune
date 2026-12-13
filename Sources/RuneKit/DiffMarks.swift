import Rune

/// A match in the diff's source text. The active match uses the current-find palette.
public enum DiffMark: Hashable, Sendable { case match, active }

/// Rust exposes this as diff::Mark. The longer spelling avoids ambiguity in
/// Swift clients importing other components with their own Mark.
public typealias Mark = DiffMark

/// Stored in the virtual row's appearance so changes to a ring, key, color
/// or range update the row even when its code and syntax spans are unchanged.
struct DiffRowHighlights: Equatable {
    var old: [TextHighlight] = []
    var new: [TextHighlight] = []

    static func collect<State>(
        host: State, file: Int, row: DiffRow, state: DiffState,
        marks: (@Sendable (State, Int, DiffLineRef) -> [(Range<Int>, DiffMark)])?,
        highlights: (@Sendable (State, Int, DiffLineRef) -> [TextHighlight])?,
        colors: FindHighlightColors
    ) -> Self {
        guard marks != nil || highlights != nil else { return Self() }
        func read(_ side: DiffSide) -> [TextHighlight] {
            guard let n = row.line(on: side)?.lineNumber(for: side) else { return [] }
            let point = DiffLineRef(side: side, line: n)
            var out: [TextHighlight] = []
            if let marks {
                for (range, mark) in marks(host, file, point) where !range.isEmpty {
                    let highlight = colors.highlight(range, current: mark == .active)
                    if !highlight.byteRange.isEmpty { out.append(highlight) }
                }
            }
            if let highlights {
                out.append(contentsOf: highlights(host, file, point).filter { !$0.byteRange.isEmpty })
            }
            return out
        }
        if state.mode == .unified {
            let preferred = read(.new)
            return Self(new: preferred.isEmpty ? read(.old) : preferred)
        }
        let single = state.singleColumn(file: file)
        return Self(old: single == .new ? [] : read(.old), new: single == .old ? [] : read(.new))
    }

    /// Clamp each endpoint to a Unicode scalar boundary before shifting it
    /// through tab expansion and optional zero-width wrapping opportunities.
    static func project(_ highlights: [TextHighlight], code: String, offsets: [Int]?) -> [TextHighlight] {
        guard !highlights.isEmpty else { return [] }
        let bytes = code.utf8
        let end = bytes.count
        func byte(_ index: Int) -> UInt8 { bytes[bytes.index(bytes.startIndex, offsetBy: index)] }
        return highlights.compactMap { value in
            var lo = max(0, value.byteRange.lowerBound)
            var hi = min(end, value.byteRange.upperBound)
            guard lo < hi else { return nil }
            while lo > 0 && byte(lo) & 0xc0 == 0x80 { lo -= 1 }
            while hi < end && byte(hi) & 0xc0 == 0x80 { hi += 1 }
            if let offsets, offsets.count == end + 1 {
                // Padding belongs to the tab that generated it. A break after
                // punctuation belongs to neither neighboring match.
                let before = offsets[hi - 1] + 1
                let after = offsets[hi]
                hi = byte(hi - 1) == 9 ? after : min(after, before)
                lo = offsets[lo]
            }
            var projected = value
            projected.byteRange = lo..<hi
            return projected
        }
    }
}
