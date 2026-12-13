import Foundation

/// A lossless view of the project, Cargo manifest and lockfile tables.
/// Ranges are UTF-8 offsets into the original source. A pin update touches
/// only dependency fields and leaves unrelated formatting and comments alone.
struct ProjectTOML {
    final class Value {
        enum Kind { case table, arrayTable, inline, array, string, integer, bool, scalar }
        let kind: Kind
        fileprivate(set) var keys = [String]()
        fileprivate var entries = [String: Value]()
        fileprivate(set) var items = [Value]()
        fileprivate(set) var text: String?
        fileprivate(set) var range: Range<Int> = 0..<0
        fileprivate(set) var statement: Range<Int>?
        fileprivate(set) var keyRange: Range<Int>?
        fileprivate(set) var header: Range<Int>?
        fileprivate(set) var end: Int = 0

        init(_ kind: Kind, text: String? = nil) {
            self.kind = kind
            self.text = text
        }

        var isTable: Bool { kind == .table || kind == .inline }
        var string: String? { kind == .string ? text : nil }
        var bool: Bool? { kind == .bool ? text.flatMap(Bool.init) : nil }
        var integer: Int? { kind == .integer ? text.flatMap { Int($0.replacingOccurrences(of: "_", with: "")) } : nil }
        var strings: [String]? {
            guard kind == .array, items.allSatisfy({ $0.kind == .string }) else { return nil }
            return items.compactMap(\.string)
        }
        subscript(_ key: String) -> Value? { entries[key] }

        func at(_ path: [String]) -> Value? {
            path.reduce(Optional(self)) { node, key in node?[key] }
        }

        fileprivate func insert(_ key: String, value: Value) {
            keys.append(key)
            entries[key] = value
        }
    }

    let bytes: [UInt8]
    let root: Value
    var requiredPatches: [String] { root["patch"]?["crates-io"]?.keys ?? [] }

    init(_ text: String, name: String = "manifest") throws {
        bytes = Array(text.utf8)
        var parser = Parser(source: bytes, name: name)
        root = try parser.read()
    }

    static func read(_ file: URL) throws -> Self {
        try Self(ProjectEnvironment.read(file), name: file.path)
    }

    static func quote(_ value: String) -> String {
        var literal = "\""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\"": literal += "\\\""
            case "\\": literal += "\\\\"
            case "\n": literal += "\\n"
            case "\r": literal += "\\r"
            case "\t": literal += "\\t"
            default:
                if scalar.value < 32 || scalar.value == 127 {
                    literal += String(format: "\\u%04X", scalar.value)
                } else { literal.unicodeScalars.append(scalar) }
            }
        }
        return literal + "\""
    }

    static func key(_ name: String) -> String {
        !name.isEmpty && name.utf8.allSatisfy(Parser.bare) ? name : quote(name)
    }

    private struct Parser {
        let source: [UInt8]
        let name: String
        var index = 0
        var current: UInt8? { index < source.count ? source[index] : nil }
        func error(_ reason: String) -> CLIError {
            let line = 1 + source[..<index].lazy.filter { $0 == 10 }.count
            return CLIError("invalid TOML in \(name) at line \(line): \(reason)")
        }
        func string(_ first: Int, _ end: Int) -> String {
            String(decoding: source[first..<end], as: UTF8.self)
        }
        @discardableResult mutating func take(_ byte: UInt8) -> Bool {
            guard current == byte else { return false }
            index += 1
            return true
        }
        mutating func space() {
            while current == 32 || current == 9 { index += 1 }
        }
        mutating func newline() throws {
            if take(35) { while let next = current, next != 10 && next != 13 { index += 1 } }
            if current == nil { return }
            _ = take(13)
            guard take(10) else { throw error("expected end of line") }
        }
        mutating func separators() throws {
            while true {
                space()
                guard current == 35 || current == 10 || current == 13 else { return }
                try newline()
            }
        }
        static func bare(_ byte: UInt8) -> Bool {
            (97...122).contains(byte) || (65...90).contains(byte) || (48...57).contains(byte) || byte == 45 || byte == 95
        }
        mutating func read() throws -> Value {
            if source.starts(with: [239, 187, 191]) { index = 3 }
            let root = Value(.table)
            var table = root
            try separators()
            while current != nil {
                if take(91) {
                    let start = index - 1
                    let array = take(91)
                    let keys = try path()
                    guard take(93), !array || take(93) else { throw error("unclosed table header") }
                    space()
                    try newline()
                    table = try header(keys, root: root, array: array)
                    table.header = start..<index
                    table.end = index
                } else {
                    try field(in: table, depth: 0, inline: false)
                    table.end = index
                }
                try separators()
            }
            return root
        }
        mutating func path() throws -> [String] {
            var keys = [String]()
            repeat {
                guard keys.count < 128 else { throw error("key path is too deep") }
                space()
                if current == 34 || current == 39 {
                    keys.append(try quoted(key: true))
                } else {
                    let start = index
                    while let byte = current, Self.bare(byte) { index += 1 }
                    guard start != index else { throw error("expected a key") }
                    keys.append(string(start, index))
                }
                space()
            } while take(46)
            return keys
        }
        func table(_ node: Value, path: ArraySlice<String>, allowArray: Bool) throws -> Value {
            var parent = node
            for part in path {
                if let existing = parent[part] {
                    if existing.kind == .arrayTable, allowArray, let last = existing.items.last {
                        parent = last
                    } else if existing.kind == .table {
                        parent = existing
                    } else { throw error("'\(part)' is already defined") }
                } else {
                    let next = Value(.table)
                    parent.insert(part, value: next)
                    parent = next
                }
            }
            return parent
        }
        func header(_ keys: [String], root: Value, array: Bool) throws -> Value {
            guard let last = keys.last else { throw error("missing table name") }
            let parent = try table(root, path: keys.dropLast(), allowArray: true)
            if array {
                let list = parent[last] ?? Value(.arrayTable)
                guard list.kind == .arrayTable else { throw error("'\(last)' is already defined") }
                if parent[last] == nil { parent.insert(last, value: list) }
                let value = Value(.table)
                list.items.append(value)
                return value
            }
            let value = parent[last] ?? Value(.table)
            guard value.kind == .table, value.header == nil else { throw error("duplicate table '\(last)'") }
            if parent[last] == nil { parent.insert(last, value: value) }
            return value
        }
        mutating func field(in parent: Value, depth: Int, inline: Bool) throws {
            let start = index
            let keys = try path()
            guard let key = keys.last else { throw error("expected a key") }
            var keyEnd = index
            while keyEnd > start && (source[keyEnd - 1] == 9 || source[keyEnd - 1] == 32) { keyEnd -= 1 }
            guard take(61) else { throw error("expected '='") }
            space()
            let node = try table(parent, path: keys.dropLast(), allowArray: false)
            guard node[key] == nil else { throw error("duplicate key '\(key)'") }
            let value = try expression(depth: depth)
            if !inline {
                space()
                try newline()
            }
            value.keyRange = start..<keyEnd
            value.statement = start..<index
            node.insert(key, value: value)
        }
        mutating func expression(depth: Int) throws -> Value {
            guard depth < 128 else { throw error("table or array is too deep") }
            let start = index
            let value: Value
            switch current {
            case 34, 39:
                value = Value(.string, text: try quoted(key: false))
            case 91:
                value = Value(.array)
                index += 1
                try separators()
                while !take(93) {
                    value.items.append(try expression(depth: depth + 1))
                    try separators()
                    if take(93) { break }
                    guard take(44) else { throw error("expected ',' or ']'") }
                    try separators()
                }
            case 123:
                value = Value(.inline)
                index += 1
                try separators()
                while !take(125) {
                    try field(in: value, depth: depth + 1, inline: true)
                    try separators()
                    if take(125) { break }
                    guard take(44) else { throw error("expected ',' or '}'") }
                    try separators()
                }
            default:
                while let byte = current, ![9, 10, 13, 35, 44, 93, 125].contains(byte) { index += 1 }
                while index > start && source[index - 1] == 32 { index -= 1 }
                let raw = string(start, index)
                if raw == "true" || raw == "false" { value = Value(.bool, text: raw) }
                else if raw.range(of: #"^[+-]?(?:0|[1-9](?:_?[0-9])*)$"#, options: .regularExpression) != nil {
                    guard Int64(raw.replacingOccurrences(of: "_", with: "")) != nil else { throw error("integer out of range") }
                    value = Value(.integer, text: raw)
                } else if Self.scalar(raw) {
                    value = Value(.scalar, text: raw)
                } else { throw error("invalid value '\(raw)'") }
            }
            value.range = start..<index
            return value
        }
        private static func scalar(_ raw: String) -> Bool {
            let number = #"^[+-]?(?:nan|inf|(?:0|[1-9](?:_?[0-9])*)(?:\.[0-9](?:_?[0-9])*)?(?:[eE][+-]?[0-9](?:_?[0-9])*)?)$"#
            let radix = #"^(?:0x[\da-fA-F](?:_?[\da-fA-F])*|0o[0-7](?:_?[0-7])*|0b[01](?:_?[01])*)$"#
            let time = #"^\d{2}:\d{2}(?::\d{2}(?:\.\d+)?)?$"#
            let date = #"^\d{4}-\d{2}-\d{2}(?:[Tt ]\d{2}:\d{2}(?::\d{2}(?:\.\d+)?)?(?:[Zz]|[+-]\d{2}:\d{2})?)?$"#
            return [number, radix, time, date].contains { raw.range(of: $0, options: .regularExpression) != nil }
        }
        mutating func quoted(key: Bool) throws -> String {
            guard let quote = current else { throw error("expected quoted string") }
            index += 1
            let multiline = !key && current == quote && index + 1 < source.count && source[index + 1] == quote
            if multiline {
                index += 2
                if current == 13 || current == 10 { try newline() }
            }
            var bytes = [UInt8]()
            while let byte = current {
                index += 1
                if byte == quote {
                    if !multiline { return String(decoding: bytes, as: UTF8.self) }
                    var count = 1
                    while take(quote) { count += 1 }
                    guard count <= 5 else { throw error("too many quotes closing a string") }
                    if count >= 3 {
                        bytes += repeatElement(quote, count: count - 3)
                        return String(decoding: bytes, as: UTF8.self)
                    }
                    bytes += repeatElement(quote, count: count)
                } else if byte == 92 && quote == 34 {
                    if multiline {
                        space()
                        if current == 13 || current == 10 {
                            repeat {
                                try newline()
                                space()
                            } while current == 13 || current == 10
                            continue
                        }
                    }
                    guard let escaped = current else { throw error("incomplete string escape") }
                    index += 1
                    switch escaped {
                    case 92, 34: bytes.append(escaped)
                    case 98: bytes.append(8)
                    case 116: bytes.append(9)
                    case 110: bytes.append(10)
                    case 102: bytes.append(12)
                    case 114: bytes.append(13)
                    case 101: bytes.append(27)
                    case 120, 117, 85:
                        let length = escaped == 117 ? 4 : escaped == 85 ? 8 : 2
                        guard index + length <= source.count,
                              let number = UInt32(string(index, index + length), radix: 16),
                              let scalar = Unicode.Scalar(number) else { throw error("invalid Unicode escape") }
                        index += length
                        bytes += String(scalar).utf8
                    default: throw error("invalid string escape")
                    }
                } else if multiline && (byte == 10 || byte == 13) {
                    guard byte == 10 || take(10) else { throw error("invalid line ending") }
                    bytes.append(10)
                } else {
                    guard (byte >= 32 && byte != 127) || byte == 9 else { throw error("invalid control character in string") }
                    bytes.append(byte)
                }
            }
            throw error("unterminated string")
        }
    }
}
