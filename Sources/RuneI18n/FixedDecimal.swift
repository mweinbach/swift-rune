import Foundation

/// An exact base-10 value for localized numbers. The written scale is part of
/// the value because "1" and "1.0" can select different plural forms.
public struct FixedDecimal: Sendable, Hashable, Codable, LosslessStringConvertible {
    let integer: String
    let fraction: String
    let sign: String

    public init<T: FixedWidthInteger>(_ value: T) {
        integer = String(value.magnitude)
        fraction = ""
        sign = value < 0 ? "-" : ""
    }

    /// Parses ASCII decimal notation, including an optional exponent. Limit
    /// both magnitudes to the signed 16-bit range used by fixed_decimal.
    public init?(_ text: String) {
        guard !text.isEmpty, text.utf8.count <= 65_548 else { return nil }
        var bytes = text.utf8[...]
        if let byte = bytes.first, byte == 43 || byte == 45 {
            sign = byte == 45 ? "-" : "+"
            bytes = bytes.dropFirst()
        } else {
            sign = ""
        }
        var digits: [UInt8] = []
        var point: Int?
        while let byte = bytes.first {
            if (48...57).contains(byte) {
                digits.append(byte)
            } else if byte == 46, point == nil {
                point = digits.count
            } else {
                break
            }
            bytes = bytes.dropFirst()
        }
        guard !digits.isEmpty else { return nil }
        var index = point ?? digits.count
        if let byte = bytes.first {
            guard byte == 69 || byte == 101, let exponent = Int(String(decoding: bytes.dropFirst(), as: UTF8.self)),
                  (-32_768...32_767).contains(exponent) else { return nil }
            index += exponent
        }
        guard index <= 32_768, digits.count - index <= 32_768 else { return nil }
        if index <= 0 {
            integer = "0"
            fraction = String(repeating: "0", count: -index) + String(decoding: digits, as: UTF8.self)
        } else if index >= digits.count {
            integer = String(decoding: digits, as: UTF8.self) + String(repeating: "0", count: index - digits.count)
            fraction = ""
        } else {
            integer = String(decoding: digits[..<index], as: UTF8.self)
            fraction = String(decoding: digits[index...], as: UTF8.self)
        }
    }

    public var description: String {
        sign + integer + (fraction.isEmpty ? "" : "." + fraction)
    }

    public var fractionDigits: Int { fraction.utf8.count }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        guard let parsed = FixedDecimal(try container.decode(String.self)) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid fixed decimal")
        }
        self = parsed
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(description)
    }

    /// Half-expand the shortest round-trip string in decimal space. Avoid
    /// conversion through a binary float or a 38-digit Decimal coefficient.
    func rounded(maxFraction: Int) -> FixedDecimal {
        let keep = max(0, min(fractionDigits, maxFraction))
        var digits = Array(integer.utf8)
        digits.append(contentsOf: fraction.utf8.prefix(keep))
        if keep < fractionDigits, fraction.utf8.dropFirst(keep).first! >= 53 {
            var carry = true
            for i in digits.indices.reversed() {
                if digits[i] == 57 {
                    digits[i] = 48
                } else {
                    digits[i] += 1
                    carry = false
                    break
                }
            }
            if carry { digits.insert(49, at: 0) }
        }
        let split = digits.count - keep
        while digits.count > split, digits.last == 48 { digits.removeLast() }
        return FixedDecimal(sign: sign, integer: String(decoding: digits[..<split], as: UTF8.self),
                            fraction: String(decoding: digits[split...], as: UTF8.self))
    }

    init(sign: String, integer: String, fraction: String) {
        self.sign = sign
        self.integer = integer
        self.fraction = fraction
    }
}

public typealias I18nDecimal = FixedDecimal

/// The format style delegates digit mapping and punctuation to the platform
/// locale database. Capture a sample once per locale, including Indian
/// secondary groups and the four-digit grouping exception in e.g. Spanish.
private struct DecimalSymbols {
    let digits: [String]
    let primary: Int
    let secondary: Int
    let minimum: Int
    let grouping: String
    let decimal: String
    let negativePrefix: String
    let negativeSuffix: String
    let plus: String

    init(_ tag: String) {
        let locale = Locale(identifier: tag == "und" ? "en" : tag)
        let f = NumberFormatter()
        f.locale = locale
        f.numberStyle = .decimal
        let style = IntegerFormatStyle<Int>.number.locale(locale)
        digits = (0...9).map { $0.formatted(style) }
        decimal = f.decimalSeparator ?? "."
        negativePrefix = f.negativePrefix ?? "-"
        negativeSuffix = f.negativeSuffix ?? ""
        plus = f.plusSign ?? "+"
        let separator = f.groupingSeparator ?? ","
        grouping = separator
        let groups = 123_456_789.formatted(style).components(separatedBy: separator)
        if groups.count >= 2 {
            primary = groups.last!.count
            secondary = groups.count > 2 ? groups[groups.count - 2].count : primary
            minimum = 1234.formatted(style).contains(separator) ? 4 : 5
        } else {
            primary = 3
            secondary = 3
            minimum = .max
        }
    }

    func render(_ value: FixedDecimal) -> String {
        var result = value.sign == "-" ? negativePrefix : (value.sign == "+" ? plus : "")
        let count = value.integer.utf8.count
        for (index, d) in value.integer.utf8.enumerated() {
            let remaining = count - index
            if count >= minimum, index > 0, remaining >= primary, secondary > 0,
               (remaining - primary) % secondary == 0 {
                result += grouping
            }
            result += digits[Int(d - 48)]
        }
        if !value.fraction.isEmpty {
            result += decimal
            for d in value.fraction.utf8 { result += digits[Int(d - 48)] }
        }
        if value.sign == "-" { result += negativeSuffix }
        return result
    }
}

/// Cache only immutable strings and lengths. NumberFormatter itself does
/// not cross threads and never rounds a user-entered decimal.
final class LocaleDecimalFormatter: @unchecked Sendable {
    private let lock = NSLock()
    private var symbols: DecimalSymbols?

    func render(_ value: FixedDecimal, tag: String) -> String {
        let current = lock.withLock {
            if let symbols { return symbols }
            let computed = DecimalSymbols(tag)
            symbols = computed
            return computed
        }
        return current.render(value)
    }
}
