// Small public TextEdit accessors upstream exposes (`TextEdit::{line_of_byte, line_range,
// is_composing}`). The `El::conceal` / `El::replace_range(s)` builders are S1's
// (El/ElDisplayTransforms.swift), built on `TextEdit.setConcealed` / `setReplacements`.

extension TextEdit {
    /// Whether an IME composition is open (`TextEdit::is_composing`).
    public var isComposing: Bool {
        preeditByteCount != nil
    }

    /// Index of the `\n`-separated line holding `byte` (`TextEdit::line_of_byte`).
    public func lineOfByte(_ byte: Int) -> Int {
        lineIndexOfUTF8(byte)
    }

    /// UTF-8 byte range of line `lineIndex`, without its `\n` (`TextEdit::line_range`).
    public func lineRange(_ lineIndex: Int) -> Range<Int> {
        lineRangeUTF8(of: lineIndex)
    }
}

extension TextEdit {
    /// Maps source-line metadata through replacements, concealment and IME
    /// preedit. Unaffected suffixes stay aligned to their committed lines.
    public func remapLines<T>(_ items: [T], default fallback: T) -> [T] {
        guard !items.isEmpty, !isSecure else { return [] }
        if hasDisplayTransforms {
            let displayed = display().text
            let map = displayMap()
            var result = [T]()
            var modelLine = 0
            // Both the display and its model offsets advance monotonically.
            // Count model line endings once, including bytes hidden by a fold.
            let model = text.utf8
            var cursor = model.startIndex
            var byte = 0
            func appendLine(_ start: Int) {
                let offset = map.displayToModel(start)
                while byte < offset, cursor < model.endIndex {
                    if model[cursor] == 0x0a { modelLine += 1 }
                    byte += 1
                    model.formIndex(after: &cursor)
                }
                result.append(modelLine < items.count ? items[modelLine] : fallback)
            }
            appendLine(0)
            for (i, b) in displayed.utf8.enumerated() where b == 0x0a { appendLine(i + 1) }
            return result
        }
        guard let preedit else { return items }
        let first = lineOfByte(min(anchor, cursor))
        guard first < items.count else { return items }
        let last = lineOfByte(max(anchor, cursor))
        let inserted = 1 + preedit.text.utf8.count(where: { $0 == 0x0a })
        guard last - first + 1 != inserted else { return items }
        var result = items
        result.replaceSubrange(first..<min(items.count, last + 1),
                               with: repeatElement(items[first], count: inserted))
        return result
    }
}
