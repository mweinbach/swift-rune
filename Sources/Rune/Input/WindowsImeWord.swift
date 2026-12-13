extension ImeWordBreak {
    static func properties(of scalar: Unicode.Scalar) -> (kind: Self, pictographic: Bool) {
        var lower = 0, upper = runs.count
        while lower + 1 < upper {
            let middle = (lower + upper) / 2
            if runs[middle] >> 6 <= scalar.value { lower = middle } else { upper = middle }
        }
        let flags = runs[lower]
        return (Self(rawValue: UInt8(flags & 31))!, flags & 32 != 0)
    }
}

extension WindowsIme {
    /// Reconversion uses the untailored Unicode word boundaries (UAX #29).
    /// Dictionary segmentation would combine adjacent Han characters. Swift's
    /// regex boundaries can split a run of Hangul syllables into single letters.
    static func word(in text: String, at byte: Int) -> Range<Int> {
        guard byte >= 0 && byte < text.utf8.count else { return byte..<byte }
        var found = byte..<byte
        ImeWordBreak.visitSegments(text) { range in
            guard byte < range.upperBound else { return true }
            found = range
            return false
        }
        return found
    }
}

extension ImeWordBreak {
    /// Shared UAX #29 walker. A reconversion stops on the hit word while
    /// document selection needs every boundary in a non-dictionary gap.
    static func visitSegments(_ text: String, _ visit: (Range<Int>) -> Bool) {
        typealias Kind = ImeWordBreak
        func letter(_ k: Kind) -> Bool { k == .letter || k == .hebrew }
        func numberOrLetter(_ k: Kind) -> Bool { letter(k) || k == .number }
        func extendable(_ k: Kind) -> Bool { numberOrLetter(k) || k == .katakana || k == .extendNumLet }
        func newline(_ k: Kind) -> Bool { k == .newline || k == .lf || k == .cr }

        let scalars = text.unicodeScalars
        var start = 0, index = scalars.startIndex
        while index < scalars.endIndex {
            var previous = Kind.properties(of: scalars[index]).kind
            // Only a quote that follows Hebrew can join the next letter.
            if previous == .singleQuote { previous = .other }
            var end = start + scalars[index].utf8.count
            scalars.formIndex(after: &index)
            var joined = previous == .zwj
            var skipped = false
            // WB6/7, WB7b/c and WB11/12 need the next significant
            // scalar before punctuation can be included in this segment.
            var pending: (position: String.Index, byte: Int, required: Kind?)?
            while index < scalars.endIndex {
                let scalar = scalars[index]
                let (current, pictographic) = Kind.properties(of: scalar)
                if previous == .cr && current == .lf {
                    end += 1
                    scalars.formIndex(after: &index)
                    break
                }
                if newline(previous) || newline(current) { break }
                if current == .extend || current == .format || current == .zwj {
                    skipped = true
                } else if joined && pictographic {
                    previous = .other
                    pending = nil
                } else if let look = pending {
                    guard look.required.map({ $0 == current }) ?? letter(current) else { break }
                    previous = current
                    pending = nil
                } else if previous == .hebrew && current == .singleQuote {
                    // WB7a permits a final apostrophe without a following letter.
                    previous = .singleQuote
                } else if (letter(previous) && (current == .midLetter || current == .midNumLet || current == .singleQuote)) ||
                            (previous == .hebrew && current == .doubleQuote) ||
                            (previous == .number && (current == .midNum || current == .midNumLet || current == .singleQuote)) {
                    let requires: Kind? = previous == .number ? .number :
                        (current == .doubleQuote ? .hebrew : nil)
                    pending = (index, end, requires)
                } else if previous == .regional && current == .regional {
                    previous = .other // WB15/16 pair regional indicators.
                } else if (numberOrLetter(previous) && numberOrLetter(current)) ||
                            (previous == .singleQuote && letter(current)) ||
                            (previous == .katakana && current == .katakana) ||
                            (previous == .extendNumLet && extendable(current)) ||
                            (extendable(previous) && current == .extendNumLet) ||
                            (previous == .space && current == .space && !skipped) {
                    previous = current
                } else {
                    break
                }
                joined = current == .zwj
                scalars.formIndex(after: &index)
                end += scalar.utf8.count
            }
            if let pending { index = pending.position; end = pending.byte }
            if !visit(start..<end) { return }
            start = end
        }
    }
}
