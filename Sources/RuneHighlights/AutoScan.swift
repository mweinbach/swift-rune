// rune-highlights/src/auto/scan.rs

extension UInt8 {
    var autoWhitespace: Bool { self == 32 || self == 9 || self == 10 || self == 12 || self == 13 }
    var autoUpper: Bool { self >= 65 && self <= 90 }
    var autoLower: Bool { self >= 97 && self <= 122 }
    var autoIdentifierStart: Bool { autoUpper || autoLower || self == 95 }
    var autoIdentifier: Bool { autoIdentifierStart || autoDigit }
    var autoDigit: Bool { self >= 48 && self <= 57 }
    var autoHex: Bool { autoDigit || (65...70).contains(self) || (97...102).contains(self) }
    var autoOctal: Bool { self >= 48 && self <= 55 }
    var autoValueEnd: Bool { autoIdentifier || self == 41 || self == 93 }
}

extension AutoScanner {
    // Offsets in a scan always point to scalar boundaries of a Swift String.
    func scalar(_ start: Int) -> Unicode.Scalar {
        let first = bytes[start]
        if first < 128 { return Unicode.Scalar(first) }
        let count = first < 224 ? 2 : first < 240 ? 3 : 4
        var value = UInt32(first & (0x7f >> count))
        for byte in bytes[(start + 1)..<(start + count)] {
            value = (value << 6) | UInt32(byte & 0x3f)
        }
        return Unicode.Scalar(value)!
    }

    func identifier(from start: Int) -> Int {
        var i = start
        while i < bytes.count {
            let b = bytes[i]
            if b.autoIdentifier { i += 1 }
            else if b >= 128 {
                let ch = scalar(i)
                if !ch.properties.isXIDContinue { break }
                i += ch.utf8.count
            } else { break }
        }
        return i
    }

    func strictIdentifier(_ start: Int) -> Int {
        guard let b = at(start) else { return start }
        if b.autoIdentifierStart { return identifier(from: start + 1) }
        if b >= 128 {
            let ch = scalar(start)
            if ch.properties.isXIDStart { return identifier(from: start + ch.utf8.count) }
        }
        return start
    }

    func callSuffix(_ end: Int) -> Bool {
        switch at(end) {
        case 40: return true
        case 58: return at(end + 1) == 58 && at(end + 2) == 60
        case 33:
            switch at(end + 1) {
            case 40, 91, 123, 60: return true
            default: return false
            }
        default: return false
        }
    }

    func classify(_ start: Int, _ end: Int) -> (Kind, Bool) {
        let wordBytes = bytes[start..<end]
        if wordBytes.count <= 16 && wordBytes.allSatisfy({ $0 < 128 }) {
            let name = String(decoding: wordBytes, as: UTF8.self)
            if afterDot {
                if name == "await" { return (.keywordControl, false) }
            } else {
                if AutoLexicon.controls.contains(name) { return (.keywordControl, false) }
                if AutoLexicon.constants.contains(name) { return (.constantBuiltin, false) }
                if AutoLexicon.keywords.contains(name) { return (.keyword, AutoLexicon.declarations.contains(name)) }
                if AutoLexicon.types.contains(name) { return (.type, false) }
            }
        }
        if afterDot && callSuffix(end) { return (.function, false) }
        if wordBytes.count >= 2 {
            if wordBytes.allSatisfy({ $0.autoUpper || $0.autoDigit || $0 == 95 }),
               wordBytes.contains(where: { $0.autoUpper }) { return (.constant, false) }
            if bytes[start].autoUpper && wordBytes.contains(where: { $0.autoLower }) { return (.type, false) }
        }
        if !afterDot && (afterDeclaration || callSuffix(end)) { return (.function, false) }
        return (.none, false)
    }

    mutating func scanBlockComment(depth: UInt8, doc: Bool, to limit: Int) {
        let start = offset
        var depth = depth
        while offset < limit {
            switch (bytes[offset], at(offset + 1)) {
            case (47, 42):
                if depth < .max { depth += 1 }
                offset += 2
            case (42, 47):
                offset += 2
                depth -= 1
            default:
                offset += bytes[offset] < 128 ? 1 : scalar(offset).utf8.count
            }
            if depth == 0 { break }
        }
        push(start, offset, doc ? .commentDoc : .comment)
        if depth == 0 {
            state = .line(.normal)
            afterDeclaration = false
            afterDot = false
        } else {
            state = .line(.blockComment(depth: depth, doc: doc))
        }
    }

    mutating func scanHash() {
        let i = offset
        if let end = hashAttribute(i) {
            token(to: end, .attribute)
            return
        }
        if i == 0 && at(1) == 33 {
            state = .comment(doc: false)
            return
        }
        var end = i + 1
        while end < bytes.count && bytes[end].autoHex { end += 1 }
        switch end - i - 1 {
        case 3, 4, 6, 8:
            if at(end)?.autoIdentifier != true {
                token(to: end, .number)
                return
            }
        default: break
        }
        if i == 0 || bytes[i - 1].autoWhitespace {
            if let first = at(i + 1), first.autoLower || first == 95 {
                end = i + 2
                while end < bytes.count && (bytes[end].autoLower || bytes[end].autoDigit || bytes[end] == 95) {
                    end += 1
                }
                if at(end)?.autoIdentifier != true {
                    let directive = String(decoding: bytes[(i + 1)..<end], as: UTF8.self)
                    if AutoLexicon.directives.contains(directive) {
                        token(to: end, AutoLexicon.attributes.contains(directive) ? .attribute : .preproc)
                        return
                    }
                }
            }
            state = .comment(doc: false)
        } else {
            token(to: i + 1, .operator)
        }
    }

    // Bound attribute lookahead, including nested brackets and quoted payloads.
    private mutating func hashAttribute(_ start: Int) -> Int? {
        let bracket: Int
        if at(start + 1) == 91 { bracket = start + 1 }
        else if at(start + 1) == 33 && at(start + 2) == 91 { bracket = start + 2 }
        else { return nil }

        let limit = min(bytes.count, start + 512)
        var probe = max(noBracketBefore, bracket + 1)
        while probe < limit && bytes[probe] != 93 { probe += 1 }
        recordProbe(probe - max(noBracketBefore, bracket + 1))
        noBracketBefore = max(noBracketBefore, probe)
        if noBracketBefore < limit {
            var depth = 1, j = bracket + 1
            var inString = false
            while j < limit {
                recordProbe()
                let b = bytes[j]
                if inString {
                    if b == 92 { j += 2; continue }
                    if b == 34 { inString = false }
                } else if b == 34 {
                    inString = true
                } else if b == 35 && at(j + 1) == 91 {
                    break
                } else if b == 91 {
                    depth += 1
                    if depth > 8 { break }
                } else if b == 93 {
                    depth -= 1
                    if depth == 0 { return j + 1 }
                }
                j += 1
            }
        }
        let nameLimit = min(bytes.count, bracket + 1 + 512)
        var end = bracket + 1
        while end < nameLimit && (bytes[end].autoIdentifier || bytes[end] == 58) { end += 1 }
        recordProbe(end - bracket - 1)
        return end
    }

    func number(_ start: Int) -> Int {
        var end = start
        let radix: Int
        switch (bytes[start], at(start + 1)) {
        case (48, 120), (48, 88): radix = 16; end += 2
        case (48, 98), (48, 66): radix = 2; end += 2
        case (48, 111), (48, 79): radix = 8; end += 2
        default: radix = 10
        }
        func digit(_ b: UInt8) -> Bool {
            switch radix {
            case 16: return b.autoHex
            case 2: return b == 48 || b == 49
            case 8: return b.autoOctal
            default: return b.autoDigit
            }
        }
        while end < bytes.count && (bytes[end] == 95 || digit(bytes[end])) { end += 1 }
        if radix == 16 || radix == 10 {
            if at(end) == 46, let next = at(end + 1), digit(next) {
                end += 1
                while end < bytes.count && (bytes[end] == 95 || digit(bytes[end])) { end += 1 }
            }
            let exponent: UInt8 = radix == 16 ? 112 : 101
            if let b = at(end), b | 32 == exponent {
                var i = end + 1
                if at(i) == 43 || at(i) == 45 { i += 1 }
                if at(i)?.autoDigit == true {
                    while i < bytes.count && (bytes[i].autoDigit || bytes[i] == 95) { i += 1 }
                    end = i
                }
            }
        }
        if at(end)?.autoIdentifierStart == true {
            repeat { end += 1 } while end < bytes.count && bytes[end].autoIdentifier
        }
        return end
    }
}
