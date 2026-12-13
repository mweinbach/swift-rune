import Foundation

/// IMM offsets count UTF-16 units. Rune stores byte offsets and preserves
/// the original code points, including canonically equivalent spellings.
enum WindowsIme {
    private static func targeted(_ attribute: UInt8) -> Bool {
        attribute == 1 || attribute == 3 // ATTR_TARGET_CONVERTED, ATTR_TARGET_NOTCONVERTED
    }

    static func preedit(
        _ text: String, cursor: Int32, boundaries: [UInt32], attributes: [UInt8]
    ) -> ImePreedit {
        var first: Int?, last: Int?
        var byte = 0, unit = 0
        var offsets: [Int] = []
        let hasClauses = boundaries.count > 1
        if hasClauses { offsets.reserveCapacity(text.utf16.count + 1) }
        for scalar in text.unicodeScalars {
            if unit < attributes.count {
                if targeted(attributes[unit]) {
                    if first == nil { first = byte }
                } else if first != nil && last == nil {
                    last = byte
                }
            }
            let width = scalar.utf16.count
            if hasClauses {
                offsets.append(byte)
                if width == 2 { offsets.append(byte) }
            }
            unit += width
            byte += scalar.utf8.count
        }
        let selection: Range<Int>?
        if let first {
            selection = first..<(last ?? byte)
        } else if cursor >= 0 {
            let start = ImeUTF16Bridge.utf8Offset(in: text, fromUTF16Offset: Int(cursor))
            selection = start..<start
        } else {
            selection = nil
        }
        var clauses: [ImeClause] = []
        if hasClauses {
            offsets.append(byte)
            for (a, b) in zip(boundaries, boundaries.dropFirst()) {
                guard a < b, b <= unit else { continue }
                let start = offsets[Int(a)], end = offsets[Int(b)]
                guard start < end else { continue }
                let marked = a < attributes.count && targeted(attributes[Int(a)])
                clauses.append(ImeClause(utf8Range: start..<end, isTarget: marked))
            }
        }
        return ImePreedit(text: text, cursorUTF8: selection, clauses: clauses)
    }

    /// IMR_CONFIRMRECONVERTSTRING describes the start in bytes, the length
    /// in code units, and both relative to the beginning of the slice.
    static func confirm(_ slice: ImeText, offsetBytes: UInt32, length: UInt32) -> Range<Int>? {
        guard offsetBytes & 1 == 0, let count = Int(exactly: length) else { return nil }
        let start = Int(offsetBytes / 2)
        guard start <= slice.text.utf16.count, count <= slice.text.utf16.count - start else { return nil }
        return ImeUTF16Bridge.resolveReplacement(NSRange(location: start, length: count), in: slice)
    }

    /// A document feed has an empty selection at the caret. A reconversion
    /// without an explicit selection uses the UAX #29 segment at that byte.
    static func reconversion(_ slice: ImeText, feed: Bool) -> NSRange {
        let text = slice.text
        let selection = slice.selectionUTF8
        if feed {
            let at = ImeUTF16Bridge.utf16Offset(in: text, fromUTF8Offset: selection.upperBound)
            return NSRange(location: at, length: 0)
        }
        let at = selection.lowerBound
        if selection.isEmpty && at >= 0 && at < text.utf8.count {
            let range = word(in: text, at: at)
            let start = text.utf8.index(text.startIndex, offsetBy: range.lowerBound)
            let end = text.utf8.index(text.startIndex, offsetBy: range.upperBound)
            if !text.unicodeScalars[start..<end].allSatisfy({ $0.properties.isWhitespace }) {
                return ImeUTF16Bridge.nsRange(in: text, fromUTF8Range: range)
            }
        }
        return ImeUTF16Bridge.nsRange(in: text, fromUTF8Range: selection)
    }
}
