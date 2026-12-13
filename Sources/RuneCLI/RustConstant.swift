import Foundation

/// Decide which initializer tokens may change without changing a Rust
/// constant's storage or the layout of any type using it. An arbitrary
/// call or block is never reduced to its return value.
struct RustConstant {
    enum Mode {
        case fixed
        case value
        case literals([String])
        var eligible: Bool {
            if case .fixed = self { return false }
            return true
        }
    }

    private static let scalars: Set<String> = [
        "i8", "i16", "i32", "i64", "i128", "isize", "u8", "u16", "u32", "u64", "u128", "usize", "bool", "char",
    ]
    private static let floats: Set<String> = ["f32", "f64"]
    private static let binary: Set<String> = [
        "+", "-", "*", "/", "%", "&&", "||", "^", "&", "|", "<<", ">>", "==", "<", "<=", "!=", ">=", ">",
        "+=", "-=", "*=", "/=", "%=", "&=", "|=", "^=", "<<=", ">>=",
    ]
    let source: ProjectSource

    func mode(type: Range<Int>, value: Range<Int>, escapes: Bool, crateContext: Bool) -> Mode {
        guard !type.isEmpty, !value.isEmpty, !forbidden(type) else { return .fixed }
        let scalar = Self.scalars.contains(primitive(type))
        if scalar && escapes && !crateContext { return .fixed }
        if isValueType(type), expression(value, constructors: false) != nil { return .value }
        if !scalar, let leaves = expression(value, constructors: true) { return .literals(leaves) }
        return .fixed
    }

    private func unwrapped(_ range: Range<Int>) -> Range<Int> {
        var current = range
        while enclosed(current, "(") {
            let inside = (current.lowerBound + 1)..<(current.upperBound - 1)
            let parts = source.split(inside)
            if parts.count != 1 || parts[0] != inside { break }
            current = inside
        }
        return current
    }

    private func enclosed(_ range: Range<Int>, _ open: String) -> Bool {
        !range.isEmpty && source[range.lowerBound] == open && source.pairs[range.lowerBound] == range.upperBound - 1
    }

    private func primitive(_ range: Range<Int>) -> String {
        let path = unwrapped(range)
        var index = path.lowerBound
        let end = path.upperBound
        if index + 1 < end, source[index] == ":", source[index + 1] == ":" { index += 2 }
        if end - index == 7, ["core", "std"].contains(source[index]), source[index + 3] == "primitive",
           [1, 2, 4, 5].allSatisfy({ source[index + $0] == ":" }) { index += 6 }
        guard end - index == 1 else { return "" }
        return source[index]
    }

    private func isValueType(_ input: Range<Int>, depth: Int = 0) -> Bool {
        guard depth < 128 else { return false }
        let range = unwrapped(input)
        let name = primitive(range)
        if Self.scalars.contains(name) || Self.floats.contains(name) { return true }
        let start = range.lowerBound
        let end = range.upperBound
        if enclosed(range, "(") {
            return source.split((start + 1)..<(end - 1)).allSatisfy { isValueType($0, depth: depth + 1) }
        }
        var element = range
        let reference = source[start] == "&"
        if reference {
            var cursor = start + 1
            if source[cursor] == "'", source[cursor + 1] == "static" { cursor += 2 }
            guard cursor < end else { return false }
            element = unwrapped(cursor..<end)
            if primitive(element) == "str" { return true }
        }
        if enclosed(element, "[") {
            let parts = source.split((element.lowerBound + 1)..<(element.upperBound - 1), by: ";")
            return (parts.count == 2 || (reference && parts.count == 1)) &&
                isValueType(parts[0], depth: depth + 1)
        }
        return false
    }

    private func forbidden(_ range: Range<Int>) -> Bool {
        range.contains { ["fn", "dyn", "impl", "*", "mut", "!", "_"].contains(source[$0]) }
    }

    private func literal(_ index: Int) -> String? {
        let text = source[index]
        if text == "true" || text == "false" { return "@bool" }
        switch source.tokens[index].kind {
        case .string:
            return text.hasPrefix("b") ? "@bytes" : (text.hasPrefix("c") ? "@cstr" : "@str")
        case .character: return text.hasPrefix("b") ? "@byte" : "@char"
        case .number:
            let nondecimal = text.hasPrefix("0x") || text.hasPrefix("0b") || text.hasPrefix("0o")
            let integer = Self.scalars.first { text.hasSuffix($0) }
            if let integer { return "@int:" + integer }
            if !nondecimal, let float = Self.floats.first(where: { text.hasSuffix($0) }) {
                return "@float:" + float
            }
            if !nondecimal && (text.contains(".") || text.contains("e") || text.contains("E")) { return "@float" }
            return "@int"
        default: return nil
        }
    }

    /// A successful parse yields the constructor shape, preserving every
    /// path, method, field, operator and array count. Literal signs and
    /// payloads can move, while their kinds and numeric suffixes must match.
    private func expression(_ range: Range<Int>, constructors: Bool, depth: Int = 0) -> [String]? {
        guard depth < 128, !range.isEmpty else { return nil }
        var result = [String]()
        var i = range.lowerBound
        let end = range.upperBound
        func identifier(_ pos: Int) -> Bool {
            pos < end && source.tokens[pos].kind == .identifier &&
                !["if", "else", "let", "mut", "unsafe", "match", "return", "loop", "async", "const"].contains(source[pos])
        }
        func group(_ open: Int, fields: Bool, constructors: Bool) -> (Int, [String])? {
            guard let close = source.pairs[open], close > open, close < end else { return nil }
            let body = (open + 1)..<close
            var tokens = [source[open]]
            if source[open] == "[" {
                let repeatParts = source.split(body, by: ";")
                if repeatParts.count == 2 {
                    guard let item = expression(repeatParts[0], constructors: constructors, depth: depth + 1),
                          expression(repeatParts[1], constructors: false, depth: depth + 1) != nil else { return nil }
                    tokens += item
                    tokens.append(";")
                    tokens += source.tokens[repeatParts[1]].map(\.text)
                    tokens.append("]")
                    return (close + 1, tokens)
                }
                if repeatParts.count > 2 { return nil }
            }
            for var part in source.split(body) {
                let begin = part.lowerBound
                if fields, begin + 1 < part.upperBound {
                    if source[begin] == ".", source[begin + 1] == "." {
                        tokens += [".", "."]
                        part = (begin + 2)..<part.upperBound
                    } else if source[begin + 1] == ":", source[begin + 2] != ":" {
                        tokens += [source[begin], ":"]
                        part = (begin + 2)..<part.upperBound
                    }
                }
                guard let value = expression(part, constructors: constructors, depth: depth + 1) else { return nil }
                tokens += value
                if source[part.upperBound] == "," { tokens.append(",") }
            }
            tokens.append(source[close])
            return (close + 1, tokens)
        }

        while i < end {
            while i < end && ["-", "!", "&"].contains(source[i]) {
                if source[i] != "-" || i + 1 >= end || source.tokens[i + 1].kind != .number {
                    result.append(source[i])
                }
                i += 1
            }
            guard i < end else { return nil }
            if let token = literal(i) {
                result.append(token)
                i += 1
            } else if source[i] == "(" || source[i] == "[" {
                guard let (next, tokens) = group(i, fields: false, constructors: constructors) else { return nil }
                result += tokens
                i = next
            } else {
                let start = i
                if source[i] == ":", source[i + 1] == ":" { i += 2 }
                guard identifier(i) else { return nil }
                i += 1
                while i + 2 < end, source[i] == ":", source[i + 1] == ":", identifier(i + 2) { i += 3 }
                result += source.tokens[start..<i].map(\.text)
                if source[start] == "concat", i == start + 1, source[i] == "!",
                   let close = source.pairs[i + 1], close > i + 1, close < end {
                    let values = source.split((i + 2)..<close)
                    guard values.allSatisfy({ $0.count == 1 && literal($0.lowerBound) != nil }) else { return nil }
                    result.append("!@literals")
                    i = close + 1
                } else if i < end, source[i] == "(" || source[i] == "{" {
                    guard constructors, let (next, tokens) = group(i, fields: source[i] == "{", constructors: true) else { return nil }
                    result += tokens
                    i = next
                }
            }

            while i < end && source[i] == "." {
                guard constructors, identifier(i + 1), source[i + 2] == "(",
                      let (next, tokens) = group(i + 2, fields: false, constructors: true) else { return nil }
                result += [".", source[i + 1]] + tokens
                i = next
            }
            while i < end && source[i] == "as" {
                let cast = i
                i += 1
                let start = i
                if source[i] == ":", source[i + 1] == ":" { i += 2 }
                guard identifier(i) else { return nil }
                i += 1
                while i + 2 < end, source[i] == ":", source[i + 1] == ":", identifier(i + 2) { i += 3 }
                let name = primitive(start..<i)
                guard Self.scalars.contains(name) || Self.floats.contains(name) else { return nil }
                result += source.tokens[cast..<i].map(\.text)
            }
            if i == end { return result }
            var matched = false
            for length in stride(from: min(3, end - i), through: 1, by: -1) {
                let op = source.tokens[i..<(i + length)].map(\.text).joined()
                if Self.binary.contains(op) {
                    result.append(op)
                    i += length
                    matched = true
                    break
                }
            }
            if !matched || i == end { return nil }
        }
        return result
    }
}
