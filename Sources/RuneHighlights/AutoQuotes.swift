// rune-highlights/src/auto/quotes.rs

extension AutoScanner {
    mutating func beginDoubleQuote(prefixEnd: Int, raw: Bool) {
        if at(prefixEnd + 1) == 34 && at(prefixEnd + 2) == 34 {
            push(offset, prefixEnd + 3, .string)
            offset = prefixEnd + 3
            state = .line(.tripleDouble)
        } else {
            push(offset, prefixEnd + 1, .string)
            offset = prefixEnd + 1
            state = raw ? .line(.raw(hashes: 0)) : .doubleQuote
        }
    }

    mutating func prefixedLiteral(_ start: Int) -> Bool {
        let prefixLength: Int
        switch (bytes[start], at(start + 1)) {
        case (98, 114), (99, 114), (102, 114), (114, 98), (114, 102): prefixLength = 2
        default: prefixLength = 1
        }
        let prefixEnd = start + prefixLength
        let raw = bytes[start] == 114 || at(start + 1) == 114
        if raw && at(prefixEnd) == 35 {
            var end = prefixEnd
            while end - prefixEnd <= 255 && at(end) == 35 { end += 1 }
            guard end - prefixEnd <= 255 && at(end) == 34 else { return false }
            push(start, end + 1, .string)
            offset = end + 1
            state = .line(.raw(hashes: UInt8(end - prefixEnd)))
            return true
        }
        if at(prefixEnd) == 34 {
            beginDoubleQuote(prefixEnd: prefixEnd, raw: raw)
            return true
        }
        if prefixLength == 1, bytes[start] == 98, characterEnd(prefixEnd) != nil {
            push(start, prefixEnd, .string)
            offset = singleQuote(prefixEnd)
            advance(bytes[offset - 1])
            return true
        }
        return false
    }

    mutating func scanString(to limit: Int) {
        var segment = offset
        while offset < limit {
            let b = bytes[offset]
            if case let .line(.raw(hashes)) = state {
                recordProbe()
                if b == 34 {
                    var got = 0
                    while got < Int(hashes) && at(offset + 1 + got) == 35 { got += 1 }
                    recordProbe(got)
                    offset += got + 1
                    if got == Int(hashes) { state = .line(.normal); break }
                } else {
                    offset += b < 128 ? 1 : scalar(offset).utf8.count
                }
                continue
            }
            if b == 92 {
                let end = escape(offset)
                push(segment, offset, .string)
                push(offset, end, .stringEscape)
                segment = end
                offset = end
                continue
            }
            let closing: Int
            switch state {
            case .doubleQuote where b == 34: closing = 1
            case .line(.backtick) where b == 96: closing = 1
            case .line(.tripleDouble) where b == 34 && at(offset + 1) == 34 && at(offset + 2) == 34: closing = 3
            case .line(.tripleSingle) where b == 39 && at(offset + 1) == 39 && at(offset + 2) == 39: closing = 3
            default: closing = 0
            }
            if closing > 0 {
                offset += closing
                state = .line(.normal)
                break
            }
            offset += b < 128 ? 1 : scalar(offset).utf8.count
        }
        push(segment, offset, .string)
        if offset == bytes.count && state == .doubleQuote { state = .line(.normal) }
    }

    private func escape(_ slash: Int) -> Int {
        guard let next = at(slash + 1) else { return slash + 1 }
        let start = slash + 2
        switch next {
        case 117 where at(start) == 123:
            var i = start + 1
            while i < bytes.count && i < start + 9 && (bytes[i].autoHex || bytes[i] == 95) { i += 1 }
            return i > start + 1 && at(i) == 125 ? i + 1 : start
        case 117, 85, 120:
            let end = start + (next == 117 ? 4 : next == 85 ? 8 : 2)
            return end <= bytes.count && bytes[start..<end].allSatisfy(\.autoHex) ? end : start
        case 48...55:
            var end = start
            while end < slash + 4 && at(end)?.autoOctal == true { end += 1 }
            return end
        default:
            return next < 128 ? start : slash + 1 + scalar(slash + 1).utf8.count
        }
    }

    private func characterEnd(_ start: Int) -> Int? {
        guard at(start) == 39, let value = at(start + 1), value != 39 else { return nil }
        let end = value == 92 ? escape(start + 1) : start + 1 + scalar(start + 1).utf8.count
        return at(end) == 39 ? end + 1 : nil
    }

    private func wordCharacter(at i: Int) -> Bool {
        guard bytes.indices.contains(i) else { return false }
        return bytes[i] < 128 ? bytes[i].autoIdentifier : scalar(i).properties.isXIDContinue
    }

    private func wordCharacter(before i: Int) -> Bool {
        guard i > 0 else { return false }
        var start = i - 1
        while start > 0 && bytes[start] & 0xc0 == 0x80 { start -= 1 }
        return wordCharacter(at: start)
    }

    /// A plausible closing quote may instead start a character after a
    /// lifetime. Skip escaped bytes, double quotes and comment bodies while
    /// disambiguating it, with one cached lookahead per candidate.
    private mutating func opensCharacter(_ i: Int) -> Bool {
        guard let end = characterEnd(i) else { return false }
        if wordCharacter(before: i) && !(bytes[i - 1] == 98 && !wordCharacter(before: i - 1)) { return false }
        if wordCharacter(at: end) || at(end) == 39 || at(end) == 92 { return false }
        var j = end
        while j < bytes.count {
            switch bytes[j] {
            case 47 where at(j + 1) == 47 || at(j + 1) == 42: return true
            case 34:
                j += 1
                while j < bytes.count {
                    if bytes[j] == 92 { j = escape(j) }
                    else if bytes[j] == 34 { j += 1; break }
                    else { j += 1 }
                }
            case 92: j = escape(j)
            case 39: return strictIdentifier(j + 1) > j + 1 || findClosingQuote(j) != nil
            default: j += 1
            }
        }
        return true
    }

    private mutating func findClosingQuote(_ open: Int) -> Int? {
        var j = open + 1
        while j < bytes.count {
            recordProbe()
            switch bytes[j] {
            case 92: j = escape(j)
            case 39: return j
            default: j += 1
            }
        }
        return nil
    }

    private mutating func cachedClosingQuote(_ open: Int) -> Int? {
        if noClosingQuote { return nil }
        if closingQuote > open { return closingQuote }
        guard let next = findClosingQuote(open) else { noClosingQuote = true; return nil }
        closingQuote = next
        closingOpensCharacter = opensCharacter(next)
        return next
    }

    mutating func singleQuote(_ start: Int) -> Int {
        if at(start + 1) == 39 {
            push(start, start + 2, .string)
            return start + 2
        }
        if let end = characterEnd(start) {
            if at(start + 1) == 92 {
                push(start, start + 1, .string)
                push(start + 1, end - 1, .stringEscape)
                push(end - 1, end, .string)
            } else {
                push(start, end, .string)
            }
            return end
        }
        let nameEnd = strictIdentifier(start + 1)
        if nameEnd > start + 1 {
            if at(nameEnd) == 39 {
                push(start, nameEnd + 1, .string)
                return nameEnd + 1
            }
            let label = at(nameEnd) == 58 && at(nameEnd + 1) != 58
            if !label, previous != 38, previous != 60, let end = cachedClosingQuote(start),
               !closingOpensCharacter, strictIdentifier(end + 1) == end + 1 {
                return quotedString(start, end)
            }
            push(start, nameEnd, .label)
            return nameEnd
        }
        guard let close = cachedClosingQuote(start) else { return start + 1 }
        return quotedString(start, close)
    }

    private mutating func quotedString(_ start: Int, _ end: Int) -> Int {
        var segment = start, i = start + 1
        while i < end {
            if bytes[i] == 92 {
                let after = min(end, escape(i))
                push(segment, i, .string)
                push(i, after, .stringEscape)
                i = after
                segment = after
            } else { i += 1 }
        }
        push(segment, end + 1, .string)
        return end + 1
    }
}
