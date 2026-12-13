/// ASCII delimiters in UTF-8. Every range used for decoding starts and
/// ends at a delimiter, including when a malformed tag interrupts another.
struct MarkupScanner {
    let bytes: [UInt8]
    var count: Int { bytes.count }

    init(_ text: String) { bytes = Array(text.utf8) }
    init(bytes: [UInt8]) { self.bytes = bytes }

    struct Tag {
        var closing: Bool
        var name: Range<Int>
        var local: String
        var end: Int { name.upperBound }
    }

    func text(_ range: Range<Int>) -> String { String(decoding: bytes[range], as: UTF8.self) }

    func matches(_ lower: String, at index: Int) -> Bool {
        guard index + lower.utf8.count <= count else { return false }
        return zip(bytes[index...], lower.utf8).allSatisfy { $0.asciiLower == $1 }
    }

    func find(_ literal: String, from start: Int) -> Int? {
        guard let first = literal.utf8.first, start < count else { return nil }
        var i = start
        while let at = bytes[i...].firstIndex(of: first) {
            if bytes[at...].starts(with: literal.utf8) { return at }
            i = at + 1
        }
        return nil
    }

    func startsTag(_ lower: String, at start: Int) -> Bool {
        matches(lower, at: start) && isTagBoundary(start + lower.utf8.count)
    }

    func isTagBoundary(_ index: Int) -> Bool {
        index == count || bytes[index].asciiSpace || bytes[index] == 62 || bytes[index] == 47
    }

    static func nameByte(_ b: UInt8) -> Bool {
        b.asciiAlphanumeric || b == 45 || b == 58 || b == 95
    }

    func tag(at lt: Int) -> Tag? {
        let closing = lt + 1 < count && bytes[lt + 1] == 47
        let start = lt + (closing ? 2 : 1)
        guard start < count && bytes[start].asciiAlpha else { return nil }
        var i = start
        var localStart = start
        while i < count && Self.nameByte(bytes[i]) {
            if bytes[i] == 58 { localStart = i + 1 }
            i += 1
        }
        return Tag(closing: closing, name: start..<i, local: text(localStart..<i).lowercased())
    }

    /// A stray quote does not begin a quoted value. Only a quote immediately
    /// following '=' and optional whitespace consumes subsequent angle brackets.
    func tagEnd(_ start: Int, closing: Bool = false, stopAtLessThan: Bool = false) -> Int? {
        if closing { return bytes[start...].firstIndex { $0 == 62 || $0 == 60 } }
        var quote: UInt8?
        var expectValue = false
        for index in start..<count {
            let b = bytes[index]
            if let q = quote {
                if b == q { quote = nil; expectValue = false }
            } else if b == 62 || (stopAtLessThan && b == 60) {
                return index
            } else if b == 61 {
                expectValue = true
            } else if expectValue && (b == 34 || b == 39) {
                quote = b
                expectValue = false
            } else if !b.asciiSpace {
                expectValue = false
            }
        }
        return nil
    }

    func skipTag(_ tag: Tag) -> Int {
        guard let end = tagEnd(tag.end, closing: tag.closing, stopAtLessThan: true) else { return count }
        return bytes[end] == 62 ? end + 1 : end
    }

    func closingTag(_ localName: String, from start: Int) -> Range<Int>? {
        var i = start
        while let next = bytes[i...].firstIndex(of: 60) {
            if let tag = tag(at: next), tag.closing, tag.local == localName, isTagBoundary(tag.end) {
                guard let end = tagEnd(tag.end, closing: true) else { return nil }
                if bytes[end] == 62 { return next..<(end + 1) }
            }
            i = next + 1
        }
        return nil
    }

    func attributes(_ range: Range<Int>, visit: (String, String?) throws -> Void) rethrows -> Bool {
        var selfClosing = false
        var i = range.lowerBound
        let end = range.upperBound
        func skipWhitespace() {
            while i < end && bytes[i].asciiSpace { i += 1 }
        }
        while i < end {
            skipWhitespace()
            if i == end { break }
            if bytes[i] == 47 { selfClosing = true; i += 1; continue }
            let start = i
            while i < end && !bytes[i].asciiSpace && bytes[i] != 61 && bytes[i] != 47 && bytes[i] != 62 {
                i += 1
            }
            let name = start..<i
            skipWhitespace()
            var value: String?
            if i < end && bytes[i] == 61 {
                i += 1
                skipWhitespace()
                if i == end {
                    value = ""
                } else if bytes[i] == 34 || bytes[i] == 39 {
                    let q = bytes[i]
                    i += 1
                    let first = i
                    while i < end && bytes[i] != q { i += 1 }
                    value = text(first..<i)
                    if i < end { i += 1 }
                } else {
                    let first = i
                    while i < end && !bytes[i].asciiSpace && bytes[i] != 62 {
                        if bytes[i] == 47 && i + 1 == end { break }
                        i += 1
                    }
                    value = text(first..<i)
                }
            }
            if !name.isEmpty && bytes[name].allSatisfy(Self.nameByte) {
                try visit(text(name), value)
            }
            if i == start { i += 1 }
        }
        return selfClosing
    }
}
