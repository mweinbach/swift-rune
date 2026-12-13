/// Reads RFC 8259 tokens directly from the pack's UTF-8 storage. Only the
/// requested fields survive a scan. Unknown fields still have to be valid JSON.
struct IconPackJSON {
    private let kind: String
    private let bytes: String.UTF8View
    private var cursor: String.UTF8View.Index

    init(_ json: String, kind: String) throws {
        guard json.utf8.count <= IconPack.maxBytes else {
            throw IconPackError("\(kind) icon pack JSON exceeds \(IconPack.maxBytes) bytes")
        }
        self.kind = kind
        bytes = json.utf8
        cursor = bytes.startIndex
    }

    private func error(_ message: String) -> IconPackError {
        let offset = bytes.distance(from: bytes.startIndex, to: cursor)
        return IconPackError("Invalid \(kind) icon pack JSON at byte \(offset). \(message)")
    }

    private var current: UInt8 { cursor == bytes.endIndex ? 0 : bytes[cursor] }
    private var digit: Bool { (48...57).contains(current) }

    private mutating func advance() { bytes.formIndex(after: &cursor) }

    private mutating func take(_ token: Unicode.Scalar) -> Bool {
        guard current == token.value else { return false }
        advance()
        return true
    }

    private mutating func require(_ token: Unicode.Scalar) throws {
        guard take(token) else { throw error("Expected '\(token)'") }
    }

    private mutating func whitespace() {
        while current == 32 || current == 9 || current == 10 || current == 13 { advance() }
    }

    mutating func finish() throws {
        whitespace()
        guard cursor == bytes.endIndex else { throw error("Unexpected trailing input") }
    }

    mutating func object(_ visit: (inout Self, String) throws -> Void) throws {
        whitespace()
        try require("{")
        whitespace()
        if take("}") { return }
        repeat {
            let key = try string()
            whitespace()
            try require(":")
            whitespace()
            try visit(&self, key)
            whitespace()
        } while take(",")
        try require("}")
    }

    mutating func array(_ visit: (inout Self) throws -> Void) throws {
        whitespace()
        try require("[")
        whitespace()
        if take("]") { return }
        repeat {
            whitespace()
            try visit(&self)
            whitespace()
        } while take(",")
        try require("]")
    }

    var atString: Bool { current == 34 }

    mutating func string() throws -> String {
        whitespace()
        try require("\"")
        var start = cursor
        var escaped: [UInt8] = []
        while cursor != bytes.endIndex {
            let end = cursor
            if take("\"") {
                if escaped.isEmpty { return String(decoding: bytes[start..<end], as: UTF8.self) }
                escaped.append(contentsOf: bytes[start..<end])
                return String(decoding: escaped, as: UTF8.self)
            }
            if take("\\") {
                escaped.append(contentsOf: bytes[start..<end])
                switch current {
                case 34, 47, 92: escaped.append(current)
                case 98: escaped.append(8)
                case 102: escaped.append(12)
                case 110: escaped.append(10)
                case 114: escaped.append(13)
                case 116: escaped.append(9)
                case 117:
                    advance()
                    var value = try hexQuad()
                    if (0xd800...0xdbff).contains(value) {
                        try require("\\")
                        try require("u")
                        let low = try hexQuad()
                        guard (0xdc00...0xdfff).contains(low) else { throw error("Expected a low surrogate") }
                        value = 0x10000 + ((value - 0xd800) << 10) + (low - 0xdc00)
                    }
                    guard let scalar = Unicode.Scalar(value) else { throw error("Invalid Unicode escape") }
                    escaped.append(contentsOf: scalar.utf8)
                    start = cursor
                    continue
                default: throw error("Invalid string escape")
                }
                advance()
                start = cursor
            } else {
                guard current >= 32 else { throw error("Unescaped control character") }
                advance()
            }
        }
        throw error("Unterminated string")
    }

    private mutating func hexQuad() throws -> UInt32 {
        var value: UInt32 = 0
        for _ in 0..<4 {
            value <<= 4
            switch current {
            case 48...57: value += UInt32(current - 48)
            case 65...70, 97...102: value += UInt32((current | 32) - 87)
            default: throw error("Expected four hexadecimal digits")
            }
            advance()
        }
        return value
    }

    private mutating func digits() throws {
        guard digit else { throw error("Expected a digit") }
        repeat { advance() } while digit
    }

    private mutating func number() throws -> Double {
        let start = cursor
        _ = take("-")
        if !take("0") { try digits() }
        if take(".") { try digits() }
        if take("e") || take("E") {
            if !take("+") { _ = take("-") }
            try digits()
        }
        let raw = String(decoding: bytes[start..<cursor], as: UTF8.self)
        guard let number = Double(raw), number.isFinite else { throw error("Non-finite number") }
        return number
    }

    mutating func skipValue(depth: Int = 0) throws {
        guard depth < 128 else { throw error("Exceeded maximum JSON nesting depth") }
        switch current {
        case 34: _ = try string()
        case 45, 48...57: _ = try number()
        case 123: try object { scanner, _ in try scanner.skipValue(depth: depth + 1) }
        case 91: try array { scanner in try scanner.skipValue(depth: depth + 1) }
        case 116, 102, 110:
            let word = current == 116 ? "true" : current == 102 ? "false" : "null"
            for scalar in word.unicodeScalars { try require(scalar) }
        default: throw error("Unexpected token")
        }
    }

    /// Validate each occurrence before a duplicate field can replace it.
    mutating func icon(_ name: String) throws -> OpenCodeIconData {
        var view: Float?
        var body: String?
        var paths: [String]?
        try object { scanner, field in
            switch field {
            case "view":
                let size = Float(try scanner.number())
                guard size > 0, size <= 16_384, size.isFinite else {
                    throw IconPackError("Invalid view size for \(name)")
                }
                view = size
            case "body":
                let svg = try scanner.string()
                guard !svg.isEmpty, svg.utf8.count <= IconPack.maxBody else {
                    throw IconPackError("Invalid SVG body length for \(name)")
                }
                var fragment = IconPackSVG(svg)
                paths = try fragment.validate(name)
                body = svg
            default: try scanner.skipValue()
            }
        }
        guard let view, let body else { throw error("Missing view or body for \(name)") }
        return OpenCodeIconData(mark: name, view: view, stroke: nil, body: body, paths: paths)
    }
}
