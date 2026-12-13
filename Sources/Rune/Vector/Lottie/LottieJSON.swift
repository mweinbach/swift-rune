// rune-core/src/vector/lottie/parse.rs
import Foundation
import RuneMotion

typealias LottieObject = [String: LottieJSON]

enum LottieJSON {
    case null
    case boolean(Bool)
    case number(Double)
    case string(String)
    case object(LottieObject)
    case array([LottieJSON])

    var object: LottieObject? { if case .object(let o) = self { o } else { nil } }
    var array: [Self]? { if case .array(let a) = self { a } else { nil } }
    var string: String? { if case .string(let s) = self { s } else { nil } }
    var double: Double? { if case .number(let v) = self { v } else { nil } }
    var float: Float? {
        guard let v = double, Float(v).isFinite else { return nil }
        return Float(v)
    }
    var int: Int? {
        guard let v = double else { return nil }
        return v >= Double(Int.max) ? .max : v <= Double(Int.min) ? .min : Int(v)
    }
    var bool: Bool {
        switch self {
        case .boolean(let b): b
        case .number(let n): Int64(exactly: n).map { $0 != 0 } ?? false
        default: false
        }
    }
    var vec: Vec2? {
        guard let a = array, a.count >= 2, let x = a[0].float, let y = a[1].float else { return nil }
        return Vec2(x, y)
    }
    var color: Color? {
        guard let a = array, a.count >= 3,
              let r = a[0].float, let g = a[1].float, let b = a[2].float else { return nil }
        let alpha = a.element(3)?.float ?? 1
        let scale: Float = max(r, g, b) > 1 ? 255 : 1
        return .srgb(vectorAlpha(r / scale), vectorAlpha(g / scale), vectorAlpha(b / scale),
                     vectorAlpha(alpha > 1 ? alpha / scale : alpha))
    }

    static func parse(_ bytes: [UInt8], limits: LottieLimits) throws -> Self {
        let start = bytes.starts(with: [0xef, 0xbb, 0xbf]) ? 3 : 0
        guard bytes.count - start <= limits.maxBytes else {
            throw LottieError.inputTooLarge(bytes: bytes.count - start, max: limits.maxBytes)
        }
        var parser = LottieJSONParser(bytes: bytes, limits: limits, index: start)
        let value = try parser.read(0)
        parser.skipWhitespace()
        guard parser.index == bytes.count else { throw parser.invalid("trailing data") }
        return value
    }
}

extension Array where Element == LottieJSON {
    func element(_ i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

extension Dictionary where Key == String, Value == LottieJSON {
    func flag(_ key: String) -> Bool { self[key]?.bool ?? false }
    func trimmed(_ key: String) -> String? {
        guard let s = self[key]?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
        return s
    }
}

/// Charge a value before allocating it, including values overwritten by duplicate keys.
/// Decoding into an unrestricted object graph first would bypass both resource limits.
private struct LottieJSONParser {
    let bytes: [UInt8]
    let limits: LottieLimits
    var index: Int
    var values = 0
    var current: UInt8? { index < bytes.count ? bytes[index] : nil }

    func invalid(_ message: String) -> LottieError { .invalidJson("\(message) at byte \(index)") }

    mutating func skipWhitespace() {
        while let b = current, b == 32 || b == 10 || b == 13 || b == 9 { index += 1 }
    }

    mutating func consume(_ byte: UInt8) -> Bool {
        guard current == byte else { return false }
        index += 1
        return true
    }

    mutating func read(_ depth: Int) throws -> LottieJSON {
        guard values < limits.maxJsonValues else { throw LottieError.jsonNodeLimitExceeded(max: limits.maxJsonValues) }
        values += 1
        skipWhitespace()
        guard let b = current else { throw invalid("missing value") }
        if b == 123 || b == 91 {
            guard depth < limits.maxJsonDepth else { throw LottieError.jsonDepthExceeded(max: limits.maxJsonDepth) }
            // Keep serde_json's hard recursion guard even when the configured limit is very high.
            guard depth < 127 else { throw invalid("recursion limit exceeded") }
            index += 1
            skipWhitespace()
            if b == 91 {
                var a: [LottieJSON] = []
                if !consume(93) {
                    repeat {
                        a.append(try read(depth + 1))
                        skipWhitespace()
                    } while consume(44)
                    guard consume(93) else { throw invalid("expected ]") }
                }
                return .array(a)
            }
            var o: LottieObject = [:]
            if !consume(125) {
                repeat {
                    skipWhitespace()
                    let key = try readString()
                    skipWhitespace()
                    guard consume(58) else { throw invalid("expected colon") }
                    o[key] = try read(depth + 1)
                    skipWhitespace()
                } while consume(44)
                guard consume(125) else { throw invalid("expected }") }
            }
            return .object(o)
        }
        switch b {
        case 34: return .string(try readString())
        case 45, 48...57: return .number(try readNumber())
        case 116 where bytes[index...].starts(with: "true".utf8): index += 4; return .boolean(true)
        case 102 where bytes[index...].starts(with: "false".utf8): index += 5; return .boolean(false)
        case 110 where bytes[index...].starts(with: "null".utf8): index += 4; return .null
        default: throw invalid("expected a JSON value")
        }
    }

    mutating func digits() throws {
        let start = index
        while let b = current, (48...57).contains(b) { index += 1 }
        if start == index { throw invalid("expected digit") }
    }

    mutating func readNumber() throws -> Double {
        let start = index
        _ = consume(45)
        if !consume(48) { try digits() }
        if consume(46) { try digits() }
        if consume(69) || consume(101) {
            if !consume(43) { _ = consume(45) }
            try digits()
        }
        guard let n = Double(String(decoding: bytes[start..<index], as: UTF8.self)), n.isFinite else {
            throw invalid("number out of range")
        }
        return n
    }

    mutating func readString() throws -> String {
        let start = index
        guard consume(34) else { throw invalid("expected string") }
        var escaped = false
        while let b = current {
            index += 1
            if b == 34 {
                if escaped {
                    // Only a single, already delimited string goes through Foundation.
                    let data = Data(bytes[start..<index])
                    if let s = try? JSONDecoder().decode(String.self, from: data) { return s }
                } else if let s = String(validating: bytes[(start + 1)..<(index - 1)], as: UTF8.self) {
                    return s
                }
                throw invalid("invalid JSON string")
            }
            if b == 92 {
                escaped = true
                guard index < bytes.count else { break }
                index += 1
            } else if b < 32 {
                throw invalid("unescaped control character")
            }
        }
        throw invalid("unterminated string")
    }
}
