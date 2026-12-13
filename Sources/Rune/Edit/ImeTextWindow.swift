extension TextEdit {
    /// Default UTF-8 byte budget for a native editor's surrounding-text window.
    public static let imeWindowBytes = 4096

    /// A multiline UTF-8 window for platform input connections. Keep its origin
    /// while the selection has room to move. Changing the origin invalidates
    /// every outstanding position in the native editor.
    public func imeTextWindow(previousStart: Int? = nil, maxBytes: Int = TextEdit.imeWindowBytes) -> ImeText? {
        guard !isSecure, !isComposing else { return nil }
        return Self.imeWindow(in: text, selection: selectedUTF8Range, previousStart: previousStart,
                              maxBytes: maxBytes)
    }

    static func imeWindow(in text: String, selection: Range<Int>, previousStart: Int?, maxBytes: Int) -> ImeText? {
        let bytes = text.utf8
        let count = bytes.count
        let a = selection.lowerBound, b = selection.upperBound
        guard a >= 0, b <= count, b - a <= maxBytes else { return nil }
        let slack = maxBytes - (b - a)
        let margin = min(maxBytes / 8, slack / 4)

        func index(_ byte: Int) -> String.Index { bytes.index(bytes.startIndex, offsetBy: byte) }
        func boundary(_ i: Int) -> Bool { i == count || bytes[index(i)] & 0xc0 != 0x80 }
        func splitsCRLF(_ i: Int) -> Bool {
            i > 0 && i < count && bytes[index(i - 1)] == 13 && bytes[index(i)] == 10
        }
        func end(for start: Int) -> Int {
            var e = max(b, start + min(maxBytes, count - start))
            while e > b, !boundary(e) { e -= 1 }
            if splitsCRLF(e) {
                if e > b { e -= 1 }
                else if e - start < maxBytes { e += 1 }
            }
            return e
        }
        func slice(_ start: Int, _ end: Int) -> ImeText {
            let contents = start == 0 && end == count ? text :
                String(decoding: bytes[index(start)..<index(end)], as: UTF8.self)
            return ImeText(startUTF8: start, text: contents, selectionUTF8: (a - start)..<(b - start))
        }
        guard boundary(a), boundary(b) else { return nil }
        if let start = previousStart, start >= 0, start <= a, b - start <= maxBytes,
           boundary(start), !splitsCRLF(start) {
            let e = end(for: start)
            if (start == 0 || a - start >= margin) && (e == count || e - b >= margin) {
                return slice(start, e)
            }
        }
        if count <= maxBytes { return slice(0, count) }
        var start = a - min(a, slack / 2)
        while start < a, !boundary(start) { start += 1 }
        if splitsCRLF(start) {
            if start < a { start += 1 }
            else if b - start < maxBytes { start -= 1 }
        }
        return slice(start, end(for: start))
    }
}
