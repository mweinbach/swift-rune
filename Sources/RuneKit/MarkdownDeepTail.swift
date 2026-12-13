/// A deep tail has already exceeded the layout nesting limit. While its
/// indentation is intact a token usually changes only the final plain leaf.
/// A real link definition is different, since it may affect earlier blocks.
internal enum MarkdownDeepTail {
    typealias Bytes = UnsafeBufferPointer<UInt8>

    static func endsInOpenCode(_ doc: MarkdownParsedDoc) -> Bool {
        if doc.sources.last?.open == true { return true }
        var map = doc.maps.last
        while let current = map {
            switch current {
            case .diff(open: true, map: _): return true
            case let .quote(maps): map = maps.last
            case let .list(items): map = items.last?.last
            default: return false
            }
        }
        return false
    }

    static func detect(
        _ bytes: Bytes, first: Range<Int>, last: Range<Int>
    ) -> (cutStart: Int, minCols: Int)? {
        guard last.upperBound <= bytes.count, first.lowerBound <= last.upperBound else { return nil }
        guard bytes[last.upperBound...].allSatisfy({ $0 == 32 || (9...13).contains($0) }) else { return nil }
        let start = bytes[..<first.lowerBound].lastIndex(of: 10).map { $0 + 1 } ?? 0
        let end = bytes[start...].firstIndex(of: 10) ?? bytes.endIndex
        let (cols, blank, fence) = MarkdownParser.lineIndentCols(bytes[start..<end])
        return !blank && !fence && cols >= 4 ? (start, cols) : nil
    }

    static func canExtend(_ bytes: Bytes, cut: Int, from start: Int, minCols: Int) -> Bool {
        guard !mayDefine(bytes, cut: cut, from: start) else { return false }
        var position = start
        while position < bytes.count {
            let end = bytes[position...].firstIndex(of: 10) ?? bytes.endIndex
            let (cols, blank, fence) = MarkdownParser.lineIndentCols(bytes[position..<end])
            if end == bytes.endIndex && blank { break }
            if fence || cols < minCols { return false }
            position = end + 1
        }
        return true
    }

    static func mayDefine(_ bytes: Bytes, cut: Int, from start: Int) -> Bool {
        // A previous line ended with an empty destination which is now supplied.
        if start > cut, bytes[start - 1] == 10 {
            var end = start - 1
            while end > cut && isSpace(bytes[end - 1]) { end -= 1 }
            if end >= cut + 2, bytes[end - 2] == 93, bytes[end - 1] == 58,
               let first = bytes[start...].first(where: { !isSpace($0) && $0 != 62 }),
               first != 10, closesLabel(bytes, floor: cut, at: end - 2) { return true }
        }
        var i = start
        while i + 1 < bytes.count {
            if bytes[i] == 93, bytes[i + 1] == 58, closesLabel(bytes, floor: cut, at: i) {
                return true
            }
            i += 1
        }
        return false
    }

    private static func isSpace(_ b: UInt8) -> Bool { b == 32 || b == 9 || b == 13 }
    private static func isDigit(_ b: UInt8) -> Bool { b >= 48 && b <= 57 }

    private static func escaped(_ bytes: Bytes, floor: Int, at index: Int) -> Bool {
        var i = index
        while i > floor && bytes[i - 1] == 92 { i -= 1 }
        return (index - i) % 2 == 1
    }

    private static func closesLabel(_ bytes: Bytes, floor: Int, at close: Int) -> Bool {
        guard !escaped(bytes, floor: floor, at: close) else { return false }
        var line = true
        var content = false
        var count = 0
        var i = close
        while i > floor {
            i -= 1
            let b = bytes[i]
            if b == 10 {
                guard line else { return false }
                line = false
            } else if b == 93 && !escaped(bytes, floor: floor, at: i) {
                return false
            } else if b == 91 && !escaped(bytes, floor: floor, at: i) {
                guard content else { return false }
                let start = bytes[floor..<i].lastIndex(of: 10).map { $0 + 1 } ?? floor
                return containerPrefix(bytes, start..<i)
            } else if !isSpace(b) {
                content = true
                line = true
            }
            if b != 13 && b & 0xc0 != 0x80 {
                count += 1
                if count > 999 { return false }
            }
        }
        return true
    }

    private static func containerPrefix(_ bytes: Bytes, _ range: Range<Int>) -> Bool {
        var i = range.lowerBound
        let end = range.upperBound
        while i < end {
            switch bytes[i] {
            case 32, 9, 62: i += 1
            case 45, 42, 43:
                guard i + 1 < end, bytes[i + 1] == 32 || bytes[i + 1] == 9 else { return false }
                i += 2
            case 48...57:
                let start = i
                while i < end && i - start < 9 && isDigit(bytes[i]) { i += 1 }
                guard i + 1 < end, bytes[i] == 46 || bytes[i] == 41,
                      bytes[i + 1] == 32 || bytes[i + 1] == 9 else { return false }
                i += 2
            default: return false
            }
        }
        return true
    }
}
