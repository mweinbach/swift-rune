import RuneJustify

/// Breaks a shaped paragraph while retaining its original string offsets. CoreText
/// supplies UTF-16 offsets and the portable renderer supplies UTF-8 offsets.
internal enum TotalFit {
    struct Fragment {
        let start, end: Int
        let text: String
        let natural, setWidth, spacing: Float
    }

    private static let options: RuneJustify.Options = {
        var o = RuneJustify.Options()
        o.tracking = 0
        o.hanging = 0
        o.opening = 0
        o.protrusion = 0
        o.ending = .soft
        return o
    }()

    /// Match the paragraph solver's conservative coverage, including directional
    /// controls that intentionally have no strong bidi class.
    static func eligible(_ text: String, style: TextStyle) -> Bool {
        style.isTotalFit && style.align == .justified && style.wrap == .wrap
            && style.direction != .rtl && !style.family.isMonospace
            && style.paragraphBlocks.allSatisfy { $0 == .paragraph }
            && !text.unicodeScalars.contains { scalar in
                switch scalar.value {
                case 9, 0x0590...0x08FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFF,
                     0x10800...0x10FFF, 0x1E800...0x1EFFF, 0x202B, 0x202E, 0x2067:
                    return true
                default:
                    return false
                }
            }
    }

    static func lines(
        _ text: String, width: Float, continuationWidth: Float? = nil, style: TextStyle, rtl: Bool,
        base: Int, utf16: Bool, protected: [Range<Int>], documentEligible: Bool? = nil,
        advance: (Character, Int, Int) -> Float
    ) -> [Fragment]? {
        guard width.isFinite, width > 0, !rtl, documentEligible ?? eligible(text, style: style),
              text.contains(" ") else { return nil }

        // Delay the gap until we see the following word. Terminal spaces keep
        // their advance for carets and editing but never force an empty line.
        var paragraph = RuneJustify.Paragraph(space: 0)
        var starts: [(String.Index, Int)] = [(text.startIndex, base)]
        var trailing = [Double]()
        var pos = base
        var word = 0.0, gap = 0.0
        var characters = 0, gapCount = 0, inner = 0
        for index in text.indices {
            let ch = text[index]
            let next = pos + (utf16 ? ch.utf16.count : ch.utf8.count)
            let w = Double(advance(ch, pos, next))
            guard w.isFinite else { return nil }
            if ch == " ", characters > 0,
               !TextNoWrap.isBreakSuppressed(at: next, in: protected) {
                if paragraph.space == 0 { paragraph.space = max(0.01, w) }
                gap += w
                gapCount += 1
            } else {
                if gapCount > 0 {
                    paragraph.pushWord(width: word, characters: Double(characters), inner: inner)
                    paragraph.pushGap(width: gap, opportunities: gapCount)
                    trailing.append(gap)
                    starts.append((index, pos))
                    word = 0
                    inner = 0
                    characters = 0
                    gap = 0
                    gapCount = 0
                }
                word += w
                characters += 1
                if ch == " " || ch == "\u{A0}" { inner += 1 }
            }
            pos = next
        }
        guard !paragraph.isEmpty else { return nil }
        paragraph.pushWord(width: word, characters: Double(characters), inner: inner)
        starts.append((text.endIndex, pos))
        trailing.append(gap)
        let rest = max(1, continuationWidth ?? width)
        let measure = rest == width ? [Double(width)] : [Double(width), Double(rest)]
        guard let layout = try? RuneJustify.solve(paragraph, measure: measure, options: options) else { return nil }
        return layout.lines.map { line in
            let (lo, start) = starts[line.start]
            let (hi, end) = starts[line.end]
            return Fragment(start: start, end: end, text: String(text[lo..<hi]),
                            natural: Float(line.natural + trailing[line.end - 1]),
                            setWidth: Float(line.setWidth(paragraph)), spacing: Float(line.wordSpacing))
        }
    }
}
