import Rune

extension MarkdownAutolink {
    /// Bare prose never sees code spans. For the opt-in code pass, skip a
    /// whole span if any enclosing link, image or math already owns it.
    static func eligibleCodeSegments(_ inline: MarkdownInline, images: [Range<Int>]) -> [Range<Int>] {
        var excluded = images
        var code: [Range<Int>] = []
        let end = inline.text.utf8.count
        for span in inline.spans where span.start >= 0 && span.start < span.end && span.end <= end {
            switch span.style {
            case .code: code.append(span.start..<span.end)
            case .math, .link: excluded.append(span.start..<span.end)
            default: break
            }
        }
        guard !code.isEmpty, !excluded.isEmpty else { return code }
        code.sort { $0.lowerBound < $1.lowerBound }
        excluded.sort { $0.lowerBound < $1.lowerBound }
        var cursor = 0
        return code.filter { range in
            while cursor < excluded.count && excluded[cursor].upperBound <= range.lowerBound {
                cursor += 1
            }
            return cursor == excluded.count || excluded[cursor].lowerBound >= range.upperBound
        }
    }
}

/// Distinguish links created by a code matcher from literal HTTP URLs in
/// inline code and from authored links that enclose a code label.
struct MarkdownCodeLinks {
    private var spans: [Range<Int>] = []
    let matched: [(Int, Int)]

    init(_ inl: MarkdownInline, matched: [MarkdownLinkSpan] = []) {
        self.matched = matched.map { ($0.start, $0.end) }.sorted { $0 < $1 }
        guard !inl.links.isEmpty else { return }
        var ordered = true
        for span in inl.spans where span.style == .code && span.start < span.end {
            if let last = spans.last, (span.start, span.end) < (last.lowerBound, last.upperBound) {
                ordered = false
            }
            spans.append(span.start..<span.end)
        }
        if !ordered {
            spans.sort { ($0.lowerBound, $0.upperBound) < ($1.lowerBound, $1.upperBound) }
        }
    }

    func contains(_ link: MarkdownLinkSpan) -> Bool {
        var lo = 0, hi = spans.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if spans[mid].lowerBound <= link.start { lo = mid + 1 } else { hi = mid }
        }
        return lo > 0 && link.end <= spans[lo - 1].upperBound
    }
}
