// Small public TextEdit accessors upstream exposes (`TextEdit::{line_of_byte, line_range,
// is_composing}`). The `El::conceal` / `El::replace_range(s)` builders are S1's
// (El/ElDisplayTransforms.swift), built on `TextEdit.setConcealed` / `setReplacements`.

extension TextEdit {
    /// Whether an IME composition is open (`TextEdit::is_composing`).
    public var isComposing: Bool {
        preedit != nil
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
