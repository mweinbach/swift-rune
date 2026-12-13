/// Groups a rich text's accessibility line runs under `Block.heading` wrappers (the heading part
/// of upstream `crates/rune/src/a11y/text.rs`, `3a146c000`).
///
/// Upstream wraps the `Role::TextRun` lines of each heading paragraph (and its soft-broken
/// continuations of the same level) in one `Role::Heading` node whose label is the joined run
/// text and whose bounds are the union of its runs. The Swift accessibility projection builds
/// per-line runs in the S1 a11y layer; this is the portable grouping it calls, so the wrapper
/// logic lives with `Block` and is tested here.
public enum RichHeadingA11y {
    /// One child of the text node: a heading wrapper over `lines`, or (when `level == nil`) a
    /// single plain line run.
    public struct Group: Sendable, Equatable {
        /// Heading level `1...Block.maxHeadingLevel`, or `nil` for a plain run. Accessibility
        /// trees that store zero-based levels use `level - 1` (as `set_level` upstream does).
        public var level: UInt8?
        /// Indices into the line list, in order.
        public var lines: [Int]
        /// The heading's label: its runs' text joined, trailing newlines trimmed (empty for runs).
        public var label: String

        public init(level: UInt8?, lines: [Int], label: String) {
            self.level = level
            self.lines = lines
            self.label = label
        }
    }

    /// Groups lines starting at UTF-8 offsets `lineStarts` (in `content`, with run text
    /// `lineTexts`) by paragraph block. Returns one plain group per line when no block is a heading.
    public static func group(
        content: String,
        lineStarts: [Int],
        lineTexts: [String],
        blocks: [Block],
        softBreaks: [Int]
    ) -> [Group] {
        let count = min(lineStarts.count, lineTexts.count)
        guard blocks.contains(where: \.isHeading) else {
            return (0..<count).map { Group(level: nil, lines: [$0], label: "") }
        }
        return group(content: content, lineStarts: lineStarts, lineTexts: lineTexts, softBreaks: softBreaks) {
            $0 < blocks.count ? blocks[$0] : .paragraph
        }
    }

    // Editors use a sparse block store. Look up just the represented paragraphs.
    internal static func group(
        content: String,
        lineStarts: [Int],
        lineTexts: [String],
        softBreaks: [Int],
        blockAt: (Int) -> Block
    ) -> [Group] {
        let count = min(lineStarts.count, lineTexts.count)
        let bytes = Array(content.utf8)
        let soft = Set(softBreaks)
        var out: [Group] = []
        var open: (para: Int, group: Group)? = nil
        func flush() {
            guard var h = open?.group else { return }
            while let last = h.label.last, last == "\n" || last == "\r" || last == "\r\n" { h.label.removeLast() }
            out.append(h)
            open = nil
        }
        var byteAt = 0
        var paraIdx = 0
        for k in 0..<count {
            let start = min(max(0, lineStarts[k]), bytes.count)
            if start < byteAt {
                byteAt = 0
                paraIdx = 0
            }
            while byteAt < start {
                if bytes[byteAt] == 0x0A { paraIdx += 1 }
                byteAt += 1
            }
            let blk = blockAt(paraIdx)
            guard let level = blk.headingLevel else {
                flush()
                out.append(Group(level: nil, lines: [k], label: ""))
                continue
            }
            let continues = open.map { o in
                o.para == paraIdx || (soft.contains(paraIdx) && o.para + 1 == paraIdx && o.group.level == level)
            } ?? false
            if continues {
                open?.para = paraIdx
                open?.group.lines.append(k)
                open?.group.label += lineTexts[k]
            } else {
                flush()
                open = (paraIdx, Group(level: level, lines: [k], label: lineTexts[k]))
            }
        }
        flush()
        return out
    }
}
