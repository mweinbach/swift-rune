import Foundation

/// Source offsets for the project manifest and the live edit guard. Strings,
/// interpolation and nested comments are opaque to the declaration scanner.
struct ProjectSource {
    struct Token: Equatable {
        enum Kind { case identifier, number, string, character, symbol, doc }
        let kind: Kind
        let text: String
        let range: Range<Int>
    }

    let bytes: [UInt8]
    let tokens: [Token]
    let pairs: [Int: Int]

    init(_ source: String, language: ProjectToolchain) throws {
        bytes = Array(source.utf8)
        var scanner = Scanner(bytes: bytes, swift: language == .swift)
        var tokens = [Token](), pairs = [Int: Int](), stack = [Int]()
        while let token = try scanner.next(depth: 0) {
            switch token.text {
            case "(", "[", "{": stack.append(tokens.count)
            case ")", "]", "}":
                guard let before = stack.popLast(),
                      let first = tokens[before].text.utf8.first,
                      let last = token.text.utf8.first,
                      last == first + (first == 40 ? 1 : 2)
                else { throw scanner.error("unmatched '\(token.text)'") }
                pairs[before] = tokens.count
                pairs[tokens.count] = before
            default: break
            }
            tokens.append(token)
        }
        if let index = stack.last { throw scanner.error("unclosed '\(tokens[index].text)'") }
        self.tokens = tokens
        self.pairs = pairs
    }

    subscript(_ index: Int) -> String {
        tokens.indices.contains(index) ? tokens[index].text : ""
    }

    func range(_ indices: Range<Int>) -> Range<Int> {
        if indices.isEmpty {
            let offset = indices.lowerBound < tokens.count ? tokens[indices.lowerBound].range.lowerBound : bytes.count
            return offset..<offset
        }
        return tokens[indices.lowerBound].range.lowerBound..<tokens[indices.upperBound - 1].range.upperBound
    }

    /// Split at top-level separators, leaving nested lists or closures intact.
    func split(_ indices: Range<Int>, by separator: String = ",") -> [Range<Int>] {
        var result = [Range<Int>]()
        var start = indices.lowerBound, i = start
        while i < indices.upperBound {
            if self[i] == separator {
                result.append(start..<i)
                start = i + 1
            } else if let end = pairs[i], end > i { i = end }
            i += 1
        }
        if start < indices.upperBound { result.append(start..<indices.upperBound) }
        return result
    }

    private struct Scanner {
        let bytes: [UInt8]
        let swift: Bool
        var index = 0
        func byte(_ offset: Int = 0) -> UInt8? {
            index + offset < bytes.count ? bytes[index + offset] : nil
        }
        func error(_ reason: String) -> CLIError {
            let line = bytes[..<min(index, bytes.count)].lazy.filter { $0 == 10 }.count + 1
            return CLIError("source line \(line): \(reason)")
        }
        func identifier(_ c: UInt8) -> Bool {
            c == 95 || c >= 128 || (65...90).contains(c) || (97...122).contains(c) || (swift && c == 36)
        }
        func number(_ c: UInt8) -> Bool { (48...57).contains(c) }
        var rustDoc: Bool {
            guard !swift, byte() == 47 else { return false }
            if byte(1) == 47 { return byte(2) == 33 || (byte(2) == 47 && byte(3) != 47) }
            if byte(1) == 42 { return byte(2) == 33 || (byte(2) == 42 && byte(3) != 42 && byte(3) != 47) }
            return false
        }
        mutating func comment() throws {
            let multiline = byte(1) == 42
            index += 2
            guard multiline else {
                while let c = byte(), c != 10 && c != 13 { index += 1 }
                return
            }
            var depth = 1
            while let c = byte() {
                if c == 47 && byte(1) == 42 { depth += 1; index += 2 }
                else if c == 42 && byte(1) == 47 {
                    depth -= 1; index += 2
                    if depth == 0 { return }
                } else { index += 1 }
            }
            throw error("unclosed block comment")
        }
        mutating func skipTrivia() throws {
            while let c = byte() {
                if c == 32 || (9...13).contains(c) { index += 1 }
                else if c == 47 && (byte(1) == 47 || byte(1) == 42) && !rustDoc {
                    try comment()
                } else { break }
            }
        }
        mutating func next(depth: Int) throws -> Token? {
            guard depth < 256 else { throw error("nested string interpolation is too deep") }
            try skipTrivia()
            guard let c = byte() else { return nil }
            let start = index
            let kind: Token.Kind
            if rustDoc {
                try comment()
                kind = .doc
            } else if let literal = try literalStart(depth: depth) {
                kind = literal
            } else if swift && c == 96 {
                index += 1
                while let n = byte(), n != 96 && n != 10 { index += 1 }
                guard byte() == 96 else { throw error("unclosed identifier") }
                index += 1
                kind = .identifier
            } else if identifier(c) {
                index += 1
                if !swift && c == 114 && byte() == 35 { index += 1 }
                while let n = byte(), identifier(n) || number(n) { index += 1 }
                kind = .identifier
            } else if number(c) {
                index += 1
                while let n = byte() {
                    if identifier(n) || number(n) { index += 1 }
                    else if n == 46, let second = byte(1), number(second) { index += 1 }
                    else if (n == 43 || n == 45) && (bytes[index - 1] == 101 || bytes[index - 1] == 69) {
                        index += 1
                    } else { break }
                }
                kind = .number
            } else {
                index += 1
                kind = .symbol
            }
            return Token(kind: kind, text: String(decoding: bytes[start..<index], as: UTF8.self), range: start..<index)
        }
        mutating func literalStart(depth: Int) throws -> Token.Kind? {
            var prefix = 0, hashes = 0
            if !swift, byte() == 98 || byte() == 99 { prefix += 1 }
            let rawRust = !swift && byte(prefix) == 114
            if rawRust { prefix += 1 }
            if swift || rawRust {
                while byte(prefix + hashes) == 35 { hashes += 1 }
            }
            guard let quote = byte(prefix + hashes) else { return nil }
            if quote == 39 && !swift {
                guard !rawRust else { return nil }
                // A lifetime or loop label starts with an apostrophe too.
                if prefix == 0, let first = byte(1), identifier(first) {
                    var size = 2
                    while let c = byte(size), c & 192 == 128 { size += 1 }
                    if byte(size) != 39 { return nil }
                }
            } else if quote == 47 && swift && hashes > 0 {
                // An extended-delimiter regex may contain arbitrary braces.
            } else if quote != 34 { return nil }
            index += prefix + hashes
            let quotes = swift && quote == 34 && byte(1) == 34 && byte(2) == 34 ? 3 : 1
            index += quotes
            while let c = byte() {
                if c == quote && has(quote, count: quotes) && has(35, count: hashes, after: quotes) {
                    index += quotes + hashes
                    return quote == 39 ? .character : .string
                }
                if !rawRust && c == 92 && has(35, count: hashes, after: 1) {
                    index += hashes + 1
                    if swift && byte() == 40 {
                        index += 1
                        var level = 1
                        while level > 0 {
                            guard let token = try next(depth: depth + 1) else { throw error("unclosed string interpolation") }
                            if token.text == "(" { level += 1 }
                            if token.text == ")" { level -= 1 }
                        }
                    } else if byte() != nil { index += 1 }
                    continue
                }
                if swift && quotes == 1 && quote == 34 && c == 10 { throw error("newline in string literal") }
                index += 1
            }
            throw error("unclosed literal")
        }
        func has(_ expected: UInt8, count: Int, after: Int = 0) -> Bool {
            for i in 0..<count where byte(after + i) != expected { return false }
            return true
        }
    }
}

struct SourceEdit {
    let range: Range<Int>
    let replacement: String

    init(_ range: Range<Int>, _ replacement: String) {
        self.range = range
        self.replacement = replacement
    }

    static func apply(_ edits: [SourceEdit], to bytes: [UInt8]) throws -> String {
        var result = [UInt8]()
        result.reserveCapacity(bytes.count)
        var start = 0
        for edit in edits.sorted(by: {
            if $0.range.lowerBound == $1.range.lowerBound { return $0.range.isEmpty && !$1.range.isEmpty }
            return $0.range.lowerBound < $1.range.lowerBound
        }) {
            guard edit.range.lowerBound >= start, edit.range.upperBound <= bytes.count else {
                throw CLIError("overlapping changes in the manifest")
            }
            result += bytes[start..<edit.range.lowerBound]
            result += edit.replacement.utf8
            start = edit.range.upperBound
        }
        result += bytes[start...]
        return String(decoding: result, as: UTF8.self)
    }
}
