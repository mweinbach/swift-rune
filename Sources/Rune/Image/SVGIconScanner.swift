import Foundation

/// Bounded UTF-8 tokenization shared by the restricted icon grammar and
/// preflighted raster SVG documents. Icon mode rejects all declarations
/// except the optional leading XML declaration and all numeric entities.
internal struct SVGIconScanner {
    typealias Attributes = [(name: String, value: String)]

    enum Token {
        case text(String)
        case close(String)
        case open(String, Attributes, selfClosing: Bool)
    }

    private let bytes: [UInt8]
    private let maxAttrs: Int
    private let raster: Bool
    private var index = 0
    private var canDeclare = true

    init(_ raw: String, maxAttrs: Int, raster: Bool = false) throws {
        self.raster = raster
        self.maxAttrs = maxAttrs
        bytes = Array(raw.utf8)
        if bytes.starts(with: [0xef, 0xbb, 0xbf]) { index = 3 }
        for byte in bytes where byte < 32 && byte != 9 && byte != 10 && byte != 13 {
            let reason = byte == 0 ? "NUL byte" : "disallowed control byte 0x\(String(byte, radix: 16))"
            throw SVGDiagnostic(.malformedXML, "SVG contains \(reason)")
        }
    }

    mutating func next() throws -> Token? {
        while index < bytes.count {
            guard take(60) else {
                let start = index
                while index < bytes.count, bytes[index] != 60 { index += 1 }
                let text = string(start, index)
                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { canDeclare = false }
                return .text(raster ? try Self.decodeEntities(text, numeric: true) : text)
            }
            if take(33) {
                if raster, bytes[index...].starts(with: "[CDATA[".utf8) {
                    index += 7
                    let start = index
                    while index < bytes.count, !(bytes[index] == 93 && peek(1) == 93 && peek(2) == 62) {
                        index += 1
                    }
                    guard index < bytes.count else { throw SVGDiagnostic(.malformedXML, "unterminated CDATA") }
                    let text = string(start, index)
                    index += 3
                    return .text(text)
                }
                guard take(45), take(45) else {
                    throw SVGDiagnostic(.disallowedProlog, "XML DTD, entity declaration, or CDATA is not allowed")
                }
                canDeclare = false
                var malformed = false
                while index < bytes.count {
                    if bytes[index] == 45, peek(1) == 45 {
                        if peek(2) == 62 { break }
                        malformed = true
                    }
                    index += 1
                }
                guard index < bytes.count else { throw SVGDiagnostic(.malformedXML, "unterminated XML comment") }
                guard !malformed else { throw SVGDiagnostic(.malformedXML, "XML comment contains disallowed '--'") }
                index += 3
                continue
            }
            if take(63) {
                guard let end = bytes[index...].indices.first(where: {
                    bytes[$0] == 63 && $0 + 1 < bytes.count && bytes[$0 + 1] == 62
                }) else {
                    throw SVGDiagnostic(.malformedXML, "unterminated processing instruction")
                }
                if raster {
                    // Processing instructions are never re-emitted or executed.
                    index = end + 2
                    continue
                }
                guard canDeclare, take(120), take(109), take(108), let byte = peek(), Self.whitespace(byte) else {
                    throw SVGDiagnostic(.disallowedProlog, "XML processing instruction is not allowed")
                }
                canDeclare = false
                try declaration(until: end)
                index = end + 2
                continue
            }
            canDeclare = false
            if take(47) {
                let start = index
                while index < bytes.count, bytes[index] != 62 { index += 1 }
                let name = string(start, index).trimmingCharacters(in: .whitespacesAndNewlines)
                guard take(62) else { throw SVGDiagnostic(.malformedXML, "unterminated closing tag") }
                guard !name.contains("<") else { throw SVGDiagnostic(.malformedXML, "unexpected '<' in closing tag") }
                guard Self.validName(name) else {
                    throw SVGDiagnostic(.malformedXML, "invalid closing tag name \(name.debugDescription)")
                }
                return .close(name)
            }
            let name = readName()
            guard Self.validName(name) else { throw SVGDiagnostic(.malformedXML, "invalid opening tag name \(name.debugDescription)") }
            var attributes: Attributes = []
            var names: Set<String> = []
            while true {
                let separated = skipWhitespace()
                guard peek() != nil else {
                    throw SVGDiagnostic(.malformedXML, "unterminated opening tag <\(name)>", element: name)
                }
                if take(62) { return .open(name, attributes, selfClosing: false) }
                if take(47) {
                    guard take(62) else {
                        throw SVGDiagnostic(.malformedXML, "malformed self-closing tag <\(name)/>", element: name)
                    }
                    return .open(name, attributes, selfClosing: true)
                }
                guard separated else {
                    throw SVGDiagnostic(.malformedXML, "missing whitespace before attribute on <\(name)>", element: name)
                }
                let (key, value) = try attribute(on: name)
                guard attributes.count < maxAttrs else {
                    throw SVGDiagnostic(.limitExceeded, "too many attributes on <\(name)> (limit \(maxAttrs))", element: name)
                }
                guard names.insert(key).inserted else {
                    throw SVGDiagnostic(.malformedXML, "duplicate attribute \(key.debugDescription) on <\(name)>", element: name, attribute: key)
                }
                attributes.append((key, try Self.decodeEntities(value, numeric: raster)))
            }
        }
        return nil
    }

    /// Parse only the part before the closing ?>. A missing quote must not
    /// consume a following SVG attribute while looking for the end of a value.
    private mutating func declaration(until end: Int) throws {
        var seen: Set<String> = []
        while index < end {
            let separated = skipWhitespace()
            if index == end { break }
            guard separated else { throw SVGDiagnostic(.disallowedProlog, "malformed XML declaration") }
            let keyStart = index
            while index < end, !Self.whitespace(bytes[index]), ![61, 34, 39, 60, 62, 63].contains(bytes[index]) {
                index += 1
            }
            let key = string(keyStart, index)
            skipWhitespace()
            guard take(61) else { throw SVGDiagnostic(.disallowedProlog, "malformed XML declaration") }
            skipWhitespace()
            guard let quote = peek(), quote == 34 || quote == 39 else {
                throw SVGDiagnostic(.disallowedProlog, "malformed XML declaration attribute")
            }
            index += 1
            let start = index
            while index < end, bytes[index] != quote { index += 1 }
            guard index < end else { throw SVGDiagnostic(.malformedXML, "unterminated XML declaration attribute") }
            let value = string(start, index)
            index += 1
            let valid: Bool
            switch key {
            case "version": valid = value == "1.0" || value == "1.1"
            case "encoding": valid = ["utf-8", "us-ascii", "ascii"].contains(value.lowercased())
            case "standalone": valid = value == "yes" || value == "no"
            default: valid = false
            }
            guard valid, seen.insert(key).inserted else {
                throw SVGDiagnostic(.disallowedProlog, "disallowed XML declaration parameter \(key.debugDescription)")
            }
        }
        guard seen.contains("version") else { throw SVGDiagnostic(.disallowedProlog, "XML declaration missing version") }
    }

    private mutating func attribute(on tag: String) throws -> (String, String) {
        let name = readName()
        guard Self.validName(name) else {
            throw SVGDiagnostic(.malformedXML, "invalid attribute name \(name.debugDescription) on <\(tag)>", element: tag)
        }
        func detail() -> String { "attribute \(name.debugDescription) on <\(tag)>" }
        skipWhitespace()
        guard take(61) else {
            throw SVGDiagnostic(.malformedXML, "expected '=' after \(detail())", element: tag, attribute: name)
        }
        skipWhitespace()
        guard let quote = peek(), quote == 34 || quote == 39 else {
            throw SVGDiagnostic(.malformedXML, "\(detail()) must be quoted", element: tag, attribute: name)
        }
        index += 1
        let start = index
        while let byte = peek(), byte != quote {
            guard byte != 60 else {
                throw SVGDiagnostic(.malformedXML, "unescaped '<' in \(detail())", element: tag, attribute: name)
            }
            index += 1
        }
        guard take(quote) else {
            throw SVGDiagnostic(.malformedXML, "unterminated \(detail())", element: tag, attribute: name)
        }
        return (name, string(start, index - 1))
    }

    private func string(_ start: Int, _ end: Int) -> String {
        String(decoding: bytes[start..<end], as: UTF8.self)
    }

    private func peek(_ offset: Int = 0) -> UInt8? {
        index + offset < bytes.count ? bytes[index + offset] : nil
    }

    private mutating func take(_ byte: UInt8) -> Bool {
        guard peek() == byte else { return false }
        index += 1
        return true
    }

    private static func whitespace(_ byte: UInt8) -> Bool {
        byte == 32 || byte == 9 || byte == 10 || byte == 13
    }

    @discardableResult
    private mutating func skipWhitespace() -> Bool {
        let start = index
        while let byte = peek(), Self.whitespace(byte) { index += 1 }
        return start != index
    }

    private mutating func readName() -> String {
        let start = index
        while let byte = peek(), !Self.whitespace(byte), ![47, 60, 61, 62, 34, 39].contains(byte) {
            index += 1
        }
        return string(start, index)
    }

    private static func validName(_ name: String) -> Bool {
        func letter(_ byte: UInt8) -> Bool { (65...90).contains(byte) || (97...122).contains(byte) || byte == 95 }
        guard let first = name.utf8.first, letter(first) else { return false }
        return name.utf8.dropFirst().allSatisfy { letter($0) || (48...57).contains($0) || $0 == 45 || $0 == 58 || $0 == 46 }
    }

    static func decodeEntities(_ raw: String, numeric: Bool = false) throws -> String {
        guard raw.utf8.contains(38) else { return raw }
        let bytes = Array(raw.utf8)
        var output: [UInt8] = []
        output.reserveCapacity(bytes.count)
        var index = 0
        while index < bytes.count {
            let byte = bytes[index]
            index += 1
            guard byte == 38 else { output.append(byte); continue }
            guard let end = bytes[index...].firstIndex(of: 59) else {
                throw SVGDiagnostic(.malformedXML, "malformed XML entity")
            }
            switch String(decoding: bytes[index..<end], as: UTF8.self) {
            case "amp": output.append(38)
            case "lt": output.append(60)
            case "gt": output.append(62)
            case "quot": output.append(34)
            case "apos": output.append(39)
            case let token where numeric && token.hasPrefix("#"):
                let hex = token.hasPrefix("#x")
                let digits = token.dropFirst(hex ? 2 : 1)
                guard let code = UInt32(digits, radix: hex ? 16 : 10),
                      let scalar = Unicode.Scalar(code),
                      code == 9 || code == 10 || code == 13 ||
                      (code >= 32 && code != 0xfffe && code != 0xffff) else {
                    throw SVGDiagnostic(.malformedXML, "invalid numeric XML reference")
                }
                output.append(contentsOf: scalar.utf8)
            case let entity:
                throw SVGDiagnostic(.disallowedEntity, "disallowed XML entity &\(entity);")
            }
            index = end + 1
        }
        return String(decoding: output, as: UTF8.self)
    }

    static func appendAttributes(_ attrs: Attributes, to output: inout String) {
        for (name, value) in attrs {
            output += " \(name)=\""
            for scalar in value.unicodeScalars {
                switch scalar {
                case "&": output += "&amp;"
                case "<": output += "&lt;"
                case ">": output += "&gt;"
                case "\"": output += "&quot;"
                case "'": output += "&apos;"
                default: output.unicodeScalars.append(scalar)
                }
            }
            output += "\""
        }
    }
}
