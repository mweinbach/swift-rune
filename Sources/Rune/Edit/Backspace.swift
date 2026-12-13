/// UTF-8 offset where Backspace starts deleting before `byte` (`rune_edit::prev_backspace`).
/// Clamp to the preceding scalar boundary, including inside a grapheme
/// during native composition. A byte beyond the text means end of input.
/// CRLF and emoji sequences delete together. Combining accents, vowel
/// signs and decomposed jamo otherwise come off one scalar at a time.
public func prevBackspace(in text: String, before byte: Int) -> Int {
    guard byte > 0 else { return 0 }
    let utf8 = text.utf8
    var end = utf8.index(utf8.startIndex, offsetBy: min(byte, utf8.count))
    while end.samePosition(in: text.unicodeScalars) == nil {
        utf8.formIndex(before: &end)
    }
    guard end > text.startIndex else { return 0 }
    let prefix = text[..<end]
    let start = prefix.index(before: prefix.endIndex)
    let cluster = prefix[start...]
    let scalars = cluster.unicodeScalars
    let whole = cluster == "\r\n" || scalars.contains { scalar in
        switch scalar.value {
        case 0xFE0F, 0x20E3, 0x1F3FB...0x1F3FF, 0x1F1E6...0x1F1FF, 0xE0020...0xE007F: true
        default: false
        }
    } || (scalars.contains("\u{200D}") && scalars.contains { ImeWordBreak.properties(of: $0).pictographic })
    let previous = whole ? start : text.unicodeScalars.index(before: end)
    return text.utf8.distance(from: text.utf8.startIndex, to: previous)
}
