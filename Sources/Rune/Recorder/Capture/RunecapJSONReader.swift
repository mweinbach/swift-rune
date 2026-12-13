import Foundation

/// Streaming reader used for untrusted .runecap files. Unknown fields are skipped
/// in place and every collection has a bound before elements are appended. A
/// dictionary decoder would lose duplicate keys before checking them.
struct RunecapJSONReader {
    typealias Error = RunecapError
    private let bytes: ArraySlice<UInt8>
    private var index: Int
    private var depth = 0

    init(_ bytes: ArraySlice<UInt8>) throws {
        guard String(validating: bytes, as: UTF8.self) != nil else {
            throw Error.invalidPayload("invalid UTF-8")
        }
        self.bytes = bytes
        index = bytes.startIndex
    }

    /// Report positions within the JSON payload itself, even when the
    /// input is an ArraySlice beginning after the binary header.
    @inline(never)
    private func invalid(_ message: String, at position: Int? = nil) -> Error {
        .invalidPayload("\(message) at byte \((position ?? index) - bytes.startIndex)")
    }

    @inline(never)
    private func expected(_ byte: UInt8) -> Error {
        invalid("expected '\(Unicode.Scalar(byte))'")
    }

    mutating func finish() throws {
        whitespace()
        guard index == bytes.endIndex else { throw invalid("trailing characters after JSON payload") }
    }

    private var peek: UInt8? { index < bytes.endIndex ? bytes[index] : nil }

    private mutating func whitespace() {
        while let b = peek, b == 32 || b == 9 || b == 10 || b == 13 { index += 1 }
    }

    private mutating func take(_ byte: UInt8) -> Bool {
        guard peek == byte else { return false }
        index += 1
        return true
    }

    mutating func expect(_ byte: UInt8) throws {
        whitespace()
        guard take(byte) else {
            throw expected(byte)
        }
    }

    private mutating func token(_ s: String) throws {
        for b in s.utf8 {
            guard take(b) else { throw invalid("invalid literal") }
        }
    }

    mutating func optional<T>(_ parse: (inout Self) throws -> T) throws -> T? {
        whitespace()
        if peek == 110 {
            try token("null")
            return nil
        }
        return try parse(&self)
    }

    mutating func bool() throws -> Bool {
        whitespace()
        switch peek {
        case 116: try token("true"); return true
        case 102: try token("false"); return false
        default: throw invalid("expected boolean")
        }
    }

    private mutating func hex4() throws -> UInt32 {
        var value: UInt32 = 0
        for _ in 0..<4 {
            guard let b = peek else { throw Error.invalidPayload("truncated unicode escape") }
            value <<= 4
            switch b {
            case 48...57: value += UInt32(b - 48)
            case 65...70: value += UInt32(b - 55)
            case 97...102: value += UInt32(b - 87)
            default: throw invalid("invalid hex digit in \\u escape")
            }
            index += 1
        }
        return value
    }

    private mutating func escape() throws -> Unicode.Scalar {
        guard let b = peek else { throw Error.invalidPayload("truncated escape") }
        index += 1
        switch b {
        case 34, 47, 92: return Unicode.Scalar(b)
        case 98: return "\u{08}"
        case 102: return "\u{0c}"
        case 110: return "\n"
        case 114: return "\r"
        case 116: return "\t"
        case 117:
            var u = try hex4()
            if (0xD800...0xDBFF).contains(u) {
                try token("\\u")
                let low = try hex4()
                guard (0xDC00...0xDFFF).contains(low) else {
                    throw Error.invalidPayload("expected low surrogate")
                }
                u = 0x10000 + ((u - 0xD800) << 10) + low - 0xDC00
            }
            guard let scalar = Unicode.Scalar(u) else { throw Error.invalidPayload("invalid unicode scalar") }
            return scalar
        default: throw invalid("invalid JSON string escape")
        }
    }

    mutating func string() throws -> String { try readString(limit: Int.max) }

    // All v1 property names are short ASCII. Skip escaped unknown keys that
    // exceed 128 bytes without retaining them or stopping validation.
    private mutating func readString(limit: Int) throws -> String {
        try expect(34)
        var start = index
        var result = ""
        var discard = limit == 0
        while let b = peek {
            guard b >= 32 else { throw Error.invalidPayload("control character in string") }
            if b == 34 || b == 92 {
                if !discard {
                    if index - start > limit - result.utf8.count {
                        discard = true
                    } else {
                        result += String(decoding: bytes[start..<index], as: UTF8.self)
                    }
                }
                index += 1
                if b == 34 { return discard ? "" : result }
                let s = try escape()
                if !discard {
                    result.unicodeScalars.append(s)
                    discard = result.utf8.count > limit
                }
                start = index
            } else {
                index += 1
            }
        }
        throw Error.invalidPayload("unterminated string")
    }

    private mutating func digits(_ error: String, numberStart: Int) throws {
        let start = index
        while let b = peek, (48...57).contains(b) { index += 1 }
        guard index > start else { throw invalid(error, at: numberStart) }
    }

    private mutating func number() throws -> ArraySlice<UInt8> {
        whitespace()
        let start = index
        _ = take(45)
        if take(48) {
            if let b = peek, (48...57).contains(b) {
                throw invalid("leading zero in JSON number", at: start)
            }
        } else {
            try digits("expected JSON number", numberStart: start)
        }
        if take(46) { try digits("invalid fraction in JSON number", numberStart: start) }
        if take(101) || take(69) {
            if !take(43) { _ = take(45) }
            try digits("invalid exponent in JSON number", numberStart: start)
        }
        return bytes[start..<index]
    }

    mutating func int<I: FixedWidthInteger>() throws -> I {
        let digits = try number()
        guard let value = I(String(decoding: digits, as: UTF8.self)),
              I.isSigned || digits.first != 45 else {
            throw Error.invalidPayload("integer outside \(I.self)")
        }
        return value
    }

    mutating func double() throws -> Double {
        guard let value = Double(String(decoding: try number(), as: UTF8.self)), value.isFinite else {
            throw Error.invalidPayload("invalid finite number")
        }
        return value
    }

    mutating func float() throws -> Float {
        let value = Float(try double())
        guard value.isFinite else { throw Error.invalidPayload("value overflows f32") }
        return value
    }

    private mutating func enter(_ byte: UInt8) throws {
        try expect(byte)
        guard depth < 64 else { throw Error.invalidPayload("JSON nesting depth exceeds 64") }
        depth += 1
    }

    @inline(never)
    private func fieldError(_ error: String, _ label: String, _ field: String) -> Error {
        .invalidPayload("\(error) \(label).\(field)")
    }

    mutating func object(
        _ label: String, required: Set<String>, optional: Set<String> = [],
        _ parse: (String, inout Self) throws -> Void
    ) throws {
        try enter(123)
        whitespace()
        var seen: Set<String> = []
        if !take(125) {
            repeat {
                let key = try readString(limit: 128)
                try expect(58)
                if required.contains(key) || optional.contains(key) {
                    guard seen.insert(key).inserted else {
                        throw fieldError("duplicate", label, key)
                    }
                    try parse(key, &self)
                } else {
                    try skip()
                }
                whitespace()
            } while take(44)
            try expect(125)
        }
        depth -= 1
        if let missing = required.first(where: { !seen.contains($0) }) {
            throw fieldError("missing", label, missing)
        }
    }

    mutating func array<T>(
        _ label: String, max: Int, _ parse: (inout Self) throws -> T
    ) throws -> [T] {
        try enter(91)
        var result: [T] = []
        whitespace()
        if !take(93) {
            repeat {
                guard result.count < max else { throw Error.invalidPayload("\(label) exceeds \(max) items") }
                result.append(try parse(&self))
                whitespace()
            } while take(44)
            try expect(93)
        }
        depth -= 1
        return result
    }

    /// Fixed-width tuples are read without allocating an intermediate array.
    mutating func tuple<T>(_ parse: (inout Self) throws -> T) throws -> T {
        try enter(91)
        let item = try parse(&self)
        try expect(93)
        depth -= 1
        return item
    }

    private mutating func skip() throws {
        whitespace()
        switch peek {
        case 34: _ = try readString(limit: 0)
        case 110: try token("null")
        case 116, 102: _ = try bool()
        case 91:
            try enter(91)
            whitespace()
            if !take(93) {
                repeat {
                    try skip()
                    whitespace()
                } while take(44)
                try expect(93)
            }
            depth -= 1
        case 123:
            try enter(123)
            whitespace()
            if !take(125) {
                repeat {
                    _ = try readString(limit: 0)
                    try expect(58)
                    try skip()
                    whitespace()
                } while take(44)
                try expect(125)
            }
            depth -= 1
        default: _ = try number()
        }
    }
}

extension RunecapJSONReader {
    /// Replay parameters are application-defined JSON. Bound their aggregate
    /// allocation separately from the byte and nesting limits.
    mutating func replayValue(remaining: inout Int) throws -> ReplayValue {
        guard remaining > 0 else { throw Error.invalidPayload("replay parameters too large") }
        remaining -= 1
        whitespace()
        switch peek {
        case 34: return .string(try string())
        case 116, 102: return .bool(try bool())
        case 110: try token("null"); return .null
        case 91:
            return .array(try array("params", max: remaining) { try $0.replayValue(remaining: &remaining) })
        case 123:
            try enter(123)
            whitespace()
            var fields = ReplayObject()
            if !take(125) {
                repeat {
                    let key = try string()
                    guard fields[key] == nil else { throw Error.invalidPayload("duplicate parameter key") }
                    try expect(58)
                    fields[key] = try replayValue(remaining: &remaining)
                    whitespace()
                } while take(44)
                try expect(125)
            }
            depth -= 1
            return .object(fields)
        default:
            let digits = String(decoding: try number(), as: UTF8.self)
            if let signed = Int64(digits) { return .integer(signed) }
            if let unsigned = UInt64(digits) { return .unsigned(unsigned) }
            guard let floating = Double(digits), floating.isFinite else {
                throw Error.invalidPayload("invalid replay number")
            }
            return .double(floating)
        }
    }
}
