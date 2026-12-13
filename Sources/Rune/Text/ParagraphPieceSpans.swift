extension TextLayoutBox {
    /// Authored document windows in visual paragraph order. A single layout
    /// borrows the source spans directly and needs no scratch allocation.
    internal var documentPieces: [ParagraphPiece] {
        if let paragraphs { return paragraphs.pieces(top: 0, bottom: paragraphs.height) }
        return [.init(layout: self, start: 0, end: authText.utf8.count, y: 0,
                      height: shaped.size.y * pixelScale, flow: shaped.primaryIsRTL ? .rtl : .ltr,
                      index: -1)]
    }
}

extension ParagraphPiece {
    /// Swift keeps marker insertions in a side table, so the per-piece offsets
    /// used by its glyphs remain in the authored UTF-8 string.
    private func window(_ slice: [RichSpan], disjoint: Bool) -> Range<Int> {
        guard !isWhole, disjoint, slice.count > 8 else { return slice.indices }
        let lo = partitionPoint(slice) { $0.byteRange.upperBound <= start }
        let hi = partitionPoint(slice) { $0.byteRange.lowerBound < end }
        return lo..<max(lo, hi)
    }

    private func localRange(_ range: Range<Int>) -> Range<Int>? {
        if isWhole { return range }
        let lower = max(start, range.lowerBound)
        let upper = min(end, range.upperBound)
        return lower < upper ? (lower - start)..<(upper - start) : nil
    }

    func spans(_ spans: CertifiedSpans, into scratch: inout [RichSpan]) -> [RichSpan] {
        let slice = spans.asSlice
        guard !isWhole, !slice.isEmpty else { return slice }
        scratch.removeAll(keepingCapacity: true)
        for index in window(slice, disjoint: spans.isSortedDisjoint) {
            guard let range = localRange(slice[index].byteRange) else { continue }
            var local = slice[index]
            local.byteRange = range
            scratch.append(local)
        }
        return scratch
    }

    func spans(_ spans: CertifiedSpans) -> [RichSpan] {
        var scratch: [RichSpan] = []
        return self.spans(spans, into: &scratch)
    }

    @discardableResult
    func forEachSpanColor(_ spans: CertifiedSpans, _ visit: (Int, Int, Color?) -> Void) -> Int {
        let slice = spans.asSlice
        var count = 0
        for index in window(slice, disjoint: spans.isSortedDisjoint) {
            guard let range = localRange(slice[index].byteRange) else { continue }
            visit(range.lowerBound, range.upperBound, slice[index].color)
            count += 1
        }
        return count
    }

    func hashSpanColors<Value: Hashable>(
        _ spans: CertifiedSpans, into hasher: inout Hasher,
        mapRange: (Int, Int) -> (Int, Int), mapColor: (Color) -> Value
    ) {
        let slice = spans.asSlice
        let indices = window(slice, disjoint: spans.isSortedDisjoint)
        let count = isWhole ? slice.count : indices.count { localRange(slice[$0].byteRange) != nil }
        hasher.combine(count)
        if count == 0 { return }
        for index in indices {
            guard let range = localRange(slice[index].byteRange) else { continue }
            let (lo, hi) = mapRange(range.lowerBound, range.upperBound)
            hasher.combine(lo)
            hasher.combine(hi)
            hasher.combine(slice[index].color.map(mapColor))
        }
    }
}
