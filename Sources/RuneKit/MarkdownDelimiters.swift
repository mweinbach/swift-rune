/// Match emphasis and strike delimiter runs before appending text. Pairing is
/// iterative, even for a long run that opens thousands of nested strong spans.
enum MarkdownDelimiters {
    struct Event {
        let opens: Bool
        let style: MarkdownInlineStyle
        let width: Int
    }

    private struct Opener {
        let marker: UInt8
        let offset: Int
        let width: Int
        let canClose: Bool
        var remaining: Int
    }

    private enum Neighbor {
        case space
        case punctuation
        case word
    }

    private static func neighbor(_ bytes: [UInt8], _ position: Int, in range: Range<Int>) -> Neighbor {
        guard range.contains(position) else { return .space }
        let byte = bytes[position]
        if byte < 128 {
            if byte == 32 || (9...13).contains(byte) { return .space }
            if (33...47).contains(byte) || (58...64).contains(byte)
                || (91...96).contains(byte) || (123...126).contains(byte) { return .punctuation }
            return .word
        }
        var start = position
        while start > range.lowerBound && bytes[start] & 0xC0 == 0x80 { start -= 1 }
        let end = min(start + 4, range.upperBound)
        guard let scalar = String(decoding: bytes[start..<end], as: UTF8.self).unicodeScalars.first else { return .word }
        if scalar.properties.isWhitespace { return .space }
        switch scalar.properties.generalCategory {
        case .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation,
             .initialPunctuation, .finalPunctuation, .otherPunctuation, .mathSymbol,
             .currencySymbol, .modifierSymbol, .otherSymbol:
            return .punctuation
        default:
            return .word
        }
    }

    /// The caller skips code, raw HTML, math and links. A link label gets
    /// its own stack, so a delimiter can never cross the label boundary.
    static func resolve(
        _ bytes: [UInt8], in range: Range<Int>, result: inout [Int: Event], skip: (Int) -> Int?
    ) {
        var openers: [Opener] = []
        // A failed search can rule out all earlier openers for this marker,
        // flanking and modulo-three combination until the stack is popped.
        var floors = [Int](repeating: 0, count: 13)
        var i = range.lowerBound
        while i < range.upperBound {
            let marker = bytes[i]
            if marker == 33 || marker == 36 || marker == 60 || marker == 91 || marker == 92 || marker == 96,
               let end = skip(i), end > i, end <= range.upperBound {
                i = end
                continue
            }
            if marker == 92 && i + 1 < range.upperBound {
                i += 2
                continue
            }
            guard marker == 42 || marker == 95 || marker == 126 else {
                i += 1
                continue
            }
            let start = i
            repeat { i += 1 } while i < range.upperBound && bytes[i] == marker
            let width = i - start
            if marker == 126 && width > 2 { continue }
            let left = neighbor(bytes, start - 1, in: range)
            let right = neighbor(bytes, i, in: range)
            let doubleTilde = marker == 126 && width == 2
            let canOpen = right != .space &&
                (left != .word || doubleTilde || (marker == 42 && right == .word))
            let canClose = left != .space &&
                (right != .word || ((marker == 42 || doubleTilde) && left == .word))
            var remaining = width
            if canClose {
                // Both strike spellings share the same failed-search floor.
                let slot = marker == 126 ? 12 : (marker == 42 ? 0 : 6) + width % 3 + (canOpen ? 3 : 0)
                while remaining > 0 {
                    let floor = floors[slot]
                    var index = openers.count
                    while index > floor {
                        let opener = openers[index - 1]
                        let same = opener.marker == marker && (marker != 126 || opener.width == width)
                        if same && ((!canOpen && !opener.canClose)
                            || (opener.width + width) % 3 != 0 || width % 3 == 0) { break }
                        index -= 1
                    }
                    guard index > floor else {
                        floors[slot] = openers.count
                        break
                    }
                    var opener = openers[index - 1]
                    openers.removeSubrange((index - 1)...)
                    while remaining > 0 && opener.remaining > 0 {
                        let use = min(2, min(opener.remaining, remaining))
                        let style: MarkdownInlineStyle = marker == 126 ? .strike : (use == 2 ? .strong : .em)
                        opener.remaining -= use
                        result[opener.offset + opener.remaining] = Event(opens: true, style: style, width: use)
                        result[i - remaining] = Event(opens: false, style: style, width: use)
                        remaining -= use
                    }
                    if opener.remaining > 0 { openers.append(opener) }
                    for j in floors.indices where floors[j] > openers.count { floors[j] = openers.count }
                }
            }
            if canOpen && remaining > 0 {
                openers.append(Opener(marker: marker, offset: i - remaining, width: width,
                                      canClose: canClose, remaining: remaining))
            }
        }
    }
}
