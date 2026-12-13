import Foundation
import CoreFoundation
import RunePreview
import Rune

/// Input limits are applied while reading. A file that grows after stat
/// cannot cause the caller to allocate beyond the command's budget.
enum CLIJSON {
    static func read(_ file: String) throws -> Any {
        let bytes = try readFileBounded(URL(fileURLWithPath: file), limit: UInt64(Runecap.maxDecodeBytes))
        do {
            return try JSONSerialization.jsonObject(with: Data(bytes), options: .fragmentsAllowed)
        } catch {
            throw CLIError("\(file): invalid JSON: \(error.localizedDescription)")
        }
    }

    static func number(_ value: Any?) -> NSNumber? {
        guard let value = value as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID() else { return nil }
        return value
    }

    static func unsigned(_ value: Any?) -> UInt64? {
        guard let n = number(value), !["f", "d"].contains(String(cString: n.objCType)) else { return nil }
        return UInt64(n.stringValue)
    }

    static func optional<T>(_ value: T?) -> Any { value.map { $0 as Any } ?? NSNull() }

    private static func decimal(_ number: Double) throws -> String {
        guard number.isFinite else { throw CLIError("cannot encode a non-finite JSON number") }
        let value = String(number)
        guard let e = value.firstIndex(of: "e"), let n = Int(value[value.index(after: e)...]), n < 0 else { return value }
        if n == -5 {
            return (number < 0 ? "-0.0000" : "0.0000") + value[..<e].filter { $0.isNumber }
        }
        return value[...e] + String(n)
    }

    /// Stable UTF-8 key order, promoted f32 values and explicit null fields
    /// keep command output interchangeable with the Rust editor's JSON.
    static func encode(_ value: Any, pretty: Bool = true, normalizeSignedZero: Bool = false) throws -> String {
        var text = ""
        func newline(_ depth: Int) {
            if pretty { text += "\n" + String(repeating: "  ", count: depth) }
        }
        func string(_ string: String) {
            text += "\""
            for scalar in string.unicodeScalars {
                switch scalar.value {
                case 8: text += "\\b"
                case 9: text += "\\t"
                case 10: text += "\\n"
                case 12: text += "\\f"
                case 13: text += "\\r"
                case 34: text += "\\\""
                case 92: text += "\\\\"
                case 0...31: text += String(format: "\\u%04x", scalar.value)
                default: text.unicodeScalars.append(scalar)
                }
            }
            text += "\""
        }
        func emit(_ current: Any, depth: Int) throws {
            guard depth < 128 else { throw CLIError("JSON nesting exceeds command output limit") }
            switch current {
            case let object as [String: Any]:
                text += "{"
                for (index, key) in object.keys.sorted(by: { $0.utf8.lexicographicallyPrecedes($1.utf8) }).enumerated() {
                    if index > 0 { text += "," }
                    newline(depth + 1)
                    string(key)
                    text += pretty ? ": " : ":"
                    try emit(object[key] ?? NSNull(), depth: depth + 1)
                }
                if !object.isEmpty { newline(depth) }
                text += "}"
            case let array as [Any]:
                text += "["
                for (index, item) in array.enumerated() {
                    if index > 0 { text += "," }
                    newline(depth + 1)
                    try emit(item, depth: depth + 1)
                }
                if !array.isEmpty { newline(depth) }
                text += "]"
            case let value as String: string(value)
            case let value as NSNumber:
                if CFGetTypeID(value) == CFBooleanGetTypeID() {
                    text += value.boolValue ? "true" : "false"
                } else if ["d", "f"].contains(String(cString: value.objCType)) {
                    let n = value.doubleValue
                    text += try decimal(normalizeSignedZero && n == 0 ? 0 : n)
                } else {
                    text += value.stringValue
                }
            case is NSNull: text += "null"
            default: throw CLIError("unsupported JSON value")
            }
        }
        try emit(value, depth: 0)
        return text
    }

    static func terminal(_ value: String) -> String {
        var output = ""
        for scalar in value.unicodeScalars {
            switch scalar.value {
            case 9: output += "\\t"
            case 10: output += "\\n"
            case 13: output += "\\r"
            case 0...31, 127...159: output += "\\u{\(String(scalar.value, radix: 16))}"
            default: output.unicodeScalars.append(scalar)
            }
        }
        return output
    }
}
