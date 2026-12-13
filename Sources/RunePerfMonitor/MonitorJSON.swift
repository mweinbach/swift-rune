/// RFC 8259 fragments shared by full captures and panel summaries. Values
/// are rendered without system locale, platform date limits or a conversion
/// from binary32 to binary64 that could invent precision.
enum MonitorJSON {
    static func quote(_ value: String?) -> String {
        guard let value else { return "null" }
        var escaped = "\""
        escaped.reserveCapacity(value.utf8.count + 2)
        for scalar in value.unicodeScalars {
            switch scalar.value {
            case 34: escaped += "\\\""
            case 92: escaped += "\\\\"
            case 8: escaped += "\\b"
            case 12: escaped += "\\f"
            case 10: escaped += "\\n"
            case 13: escaped += "\\r"
            case 9: escaped += "\\t"
            case 0...31:
                escaped += scalar.value < 16 ? "\\u000" : "\\u00"
                escaped += String(scalar.value, radix: 16)
            default: escaped.unicodeScalars.append(scalar)
            }
        }
        escaped += "\""
        return escaped
    }

    static func strings(_ values: [String]) -> String {
        "[" + values.map { quote($0) }.joined(separator: ", ") + "]"
    }

    static func integer<T: BinaryInteger>(_ value: T?) -> String {
        value.map { String($0) } ?? "null"
    }

    static func number<T: BinaryFloatingPoint & CustomStringConvertible>(_ value: T?) -> String {
        guard let value, value.isFinite else { return "null" }
        if value == 0 { return "0" }
        // Rust Display prints the shortest decimal without exponent notation.
        let text = value.description
        guard let e = text.firstIndex(of: "e"), let exponent = Int(text[text.index(after: e)...]) else {
            return text.hasSuffix(".0") ? String(text.dropLast(2)) : text
        }
        let sign = value < 0 ? "-" : ""
        let mantissa = text[..<e].dropFirst(sign.count)
        let digits = mantissa.filter { $0 != "." }
        let point = mantissa.prefix(while: { $0 != "." }).count + exponent
        if point <= 0 { return sign + "0." + String(repeating: "0", count: -point) + digits }
        if point >= digits.count { return sign + digits + String(repeating: "0", count: point - digits.count) }
        return sign + digits.prefix(point) + "." + digits.dropFirst(point)
    }

    static func ms<T: UnsignedInteger>(_ microseconds: T?) -> String {
        guard let value = microseconds else { return "null" }
        let us = UInt64(clamping: value)
        let remainder = us % 1_000
        let whole = String(us / 1_000)
        guard remainder != 0 else { return whole }
        var fraction = String(remainder + 1_000).dropFirst()
        while fraction.last == "0" { fraction.removeLast() }
        return whole + "." + fraction
    }

    static func ms(_ microseconds: MonitorDelta) -> String {
        (microseconds.isNegative ? "-" : "") + ms(microseconds.magnitude)
    }

    static func range(_ range: BinRange?) -> String {
        guard let range else { return "null" }
        return "[\(ms(range.lower.roundedMicroseconds)), \(ms(range.upperExclusive?.roundedMicroseconds))]"
    }

    static func cache(_ counts: CacheCounts) -> String {
        #"{ "hits": \#(counts.hits), "misses": \#(counts.misses), "hitRate": \#(number(counts.hitRate)) }"#
    }

    /// Gregorian calendar in UTC, from civil_from_days by Howard Hinnant.
    static func utc(_ milliseconds: UInt64?) -> String {
        guard let milliseconds else { return "null" }
        let seconds = milliseconds / 1_000
        let time = seconds % 86_400
        let days = seconds / 86_400 + 719_468
        let era = days / 146_097
        let dayOfEra = days % 146_097
        let yearOfEra = (dayOfEra - dayOfEra / 1_460 + dayOfEra / 36_524 - dayOfEra / 146_096) / 365
        let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
        let monthIndex = (5 * dayOfYear + 2) / 153
        let day = dayOfYear - (153 * monthIndex + 2) / 5 + 1
        let month = monthIndex < 10 ? monthIndex + 3 : monthIndex - 9
        let year = era * 400 + yearOfEra + (month <= 2 ? 1 : 0)
        guard year <= 9_999 else { return "null" }
        func two(_ n: UInt64) -> Substring { String(n + 100).dropFirst() }
        let date = "\(year)-\(two(month))-\(two(day))"
        let clock = "\(two(time / 3_600)):\(two(time / 60 % 60)):\(two(time % 60))"
        return "\"\(date)T\(clock).\(String(milliseconds % 1_000 + 1_000).dropFirst())Z\""
    }
}
