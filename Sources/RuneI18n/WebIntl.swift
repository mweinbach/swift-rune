import Foundation
#if os(WASI) && RUNE_BROWSER_TEXT
import CRuneDesktopText
#endif

/// Error for the browser decimal string and byte constructors. FixedDecimal's
/// ordinary initializer also supports the wider native exponent range.
public struct DecimalParseError: Error, Equatable, Sendable, CustomStringConvertible {
    public init() {}
    public var description: String { "invalid decimal syntax" }
}

public extension FixedDecimal {
    init() { self.init(0) }

    var isZero: Bool {
        integer.utf8.allSatisfy { $0 == 48 } && fraction.utf8.allSatisfy { $0 == 48 }
    }

    static func tryFromUTF8(_ input: [UInt8]) throws(DecimalParseError) -> Self {
        guard let value = String(validating: input, as: UTF8.self) else { throw DecimalParseError() }
        return try tryFromStr(value)
    }

    /// Browser guest convention. Preserve written zeroes for a literal
    /// decimal and a zero coefficient. For a nonzero power of ten, move the
    /// decimal point relative to the first and last significant digit.
    static func tryFromStr(_ input: String) throws(DecimalParseError) -> Self {
        var body = input.utf8[...]
        let sign: String
        if let c = body.first, c == 43 || c == 45 {
            sign = c == 45 ? "-" : "+"
            body = body.dropFirst()
        } else { sign = "" }
        var exponent = 0
        if let e = body.firstIndex(where: { $0 == 69 || $0 == 101 }) {
            let suffix = body[body.index(after: e)...]
            guard let number = Int(String(decoding: suffix, as: UTF8.self)), (-1000...1000).contains(number) else {
                throw DecimalParseError()
            }
            exponent = number
            body = body[..<e]
        }
        let dot = body.firstIndex(of: 46) ?? body.endIndex
        let whole = body[..<dot]
        let frac = body[dot...].dropFirst()
        guard dot == body.endIndex || !frac.isEmpty, !whole.isEmpty || !frac.isEmpty,
              whole.allSatisfy({ (48...57).contains($0) }), frac.allSatisfy({ (48...57).contains($0) }) else {
            throw DecimalParseError()
        }
        if exponent == 0 || (whole.allSatisfy { $0 == 48 } && frac.allSatisfy { $0 == 48 }) {
            guard frac.count <= UInt16.max else { throw DecimalParseError() }
            return Self(sign: sign, integer: whole.isEmpty ? "0" : String(decoding: whole, as: UTF8.self),
                        fraction: String(decoding: frac, as: UTF8.self))
        }
        let digits = Array(whole) + frac
        guard let first = digits.firstIndex(where: { $0 != 48 }), let last = digits.lastIndex(where: { $0 != 48 }) else {
            throw DecimalParseError()
        }
        let split = whole.count + exponent
        guard last + 1 - split <= UInt16.max else { throw DecimalParseError() }
        let integer: String
        let fraction: String
        if split > last {
            integer = String(decoding: digits[first...last], as: UTF8.self) + String(repeating: "0", count: split - last - 1)
            fraction = ""
        } else if split <= first {
            integer = "0"
            fraction = String(repeating: "0", count: first - split) + String(decoding: digits[first...last], as: UTF8.self)
        } else {
            integer = String(decoding: digits[first..<split], as: UTF8.self)
            fraction = String(decoding: digits[split...last], as: UTF8.self)
        }
        return Self(sign: sign, integer: integer, fraction: fraction)
    }
}

/// Bound numeric operands to the precision JavaScript plural rules can
/// represent while retaining low-order digits and visible fraction zeroes.
enum WebIntl {
    static func pluralOperand(_ value: UInt64) -> String {
        String(value <= 9_007_199_254_740_991 ? value : 1_000_000 + value % 1_000_000)
    }

    static func pluralOperand(_ value: FixedDecimal) -> (text: String, digits: Int) {
        let trimmed = value.integer.drop { $0 == "0" }
        let whole = trimmed.isEmpty ? "0" : String(trimmed)
        let fraction = value.fraction
        if fraction.isEmpty {
            return (whole.count <= 7 ? whole : "1" + whole.suffix(6), 0)
        }
        if whole.count + fraction.count <= 12 { return (whole + "." + fraction, fraction.count) }
        let integer = whole.count <= 4 ? whole : "1" + whole.suffix(3)
        var significant = fraction[...]
        while significant.last == "0" { significant = significant.dropLast() }
        let reduced: String
        if significant.isEmpty {
            reduced = String(fraction.prefix(3))
        } else {
            let nonzero = significant.count <= 3 ? String(significant) : "0" + significant.suffix(2)
            reduced = nonzero + String(repeating: "0", count: min(fraction.count - significant.count, 2))
        }
        return (integer + "." + reduced, reduced.count)
    }

    static func root(_ value: FixedDecimal) -> String {
        let whole = value.integer.utf8
        var bytes = Array(value.sign.utf8)
        bytes.reserveCapacity(whole.count + whole.count / 3 + value.fractionDigits + 2)
        for (i, byte) in whole.enumerated() {
            if i > 0, (whole.count - i) % 3 == 0 { bytes.append(44) }
            bytes.append(byte)
        }
        if !value.fraction.isEmpty {
            bytes.append(46)
            bytes.append(contentsOf: value.fraction.utf8)
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    #if os(WASI) && RUNE_BROWSER_TEXT
    enum Operation: Int32 {
        case canonical, maximize, plural, integer, decimal, exact, list, listOr, hourCycle
    }

    static func call(_ op: Operation, _ tag: String, bytes: [UInt8], digits: Int = 0) -> String? {
        let language = Array(tag.utf8)
        var buffer = [UInt8](repeating: 0, count: 128)
        func run() -> Int {
            let capacity = buffer.count
            return Int(rune_browser_intl(
                op.rawValue, language, language.count, bytes, bytes.count, Int32(clamping: digits), &buffer, capacity
            ))
        }
        var count = run()
        if count > buffer.count {
            buffer = [UInt8](repeating: 0, count: count)
            count = run()
        }
        guard count >= 0 && count <= buffer.count else { return nil }
        return String(decoding: buffer.prefix(count), as: UTF8.self)
    }

    static func call(_ op: Operation, _ tag: String, _ value: String = "", digits: Int = 0) -> String? {
        call(op, tag, bytes: Array(value.utf8), digits: digits)
    }

    static func category(_ tag: String, _ operand: String, digits: Int = 0) -> PluralCategory {
        call(.plural, tag, operand, digits: digits).flatMap(PluralCategory.init(rawValue:)) ?? .other
    }

    static func category(_ tag: String, _ decimal: FixedDecimal) -> PluralCategory {
        let value = pluralOperand(decimal)
        return category(tag, value.text, digits: value.digits)
    }

    static func list(_ op: Operation, _ tag: String, _ items: [String]) -> String {
        guard items.count > 1 else { return items.first ?? "" }
        var bytes: [UInt8] = []
        for item in items {
            withUnsafeBytes(of: UInt32(item.utf8.count).littleEndian) { bytes.append(contentsOf: $0) }
            bytes.append(contentsOf: item.utf8)
        }
        return call(op, tag, bytes: bytes) ?? items.joined(separator: ", ")
    }
    #endif
}
