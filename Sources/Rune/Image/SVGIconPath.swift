import Foundation

extension SVGIconAdmission {
    func validatePath(_ raw: String) throws -> String {
        guard raw.utf8.count <= limits.maxPathBytes else {
            throw limit("path", "d", "SVG path data exceeds \(limits.maxPathBytes) byte limit")
        }
        var path = IconPath(bytes: Array(raw.utf8), bound: Double(limits.maxCoord))
        try path.validate(commandLimit: limits.maxPathCommands)
        return trim(raw)
    }
}

/// Count implicit segments and check coordinates after relative moves and
/// reflected controls as well as the explicit values in the source.
private struct IconPath {
    typealias Point = SIMD2<Double>
    let bytes: [UInt8]
    let bound: Double
    var index = 0

    private static let commands = Set("MmLlHhVvCcSsQqTtAaZz".utf8)
    private static let valid = commands.union("0123456789eE.+-, \t\r\n".utf8)

    mutating func validate(commandLimit: Int) throws {
        guard bytes.allSatisfy(Self.valid.contains) else {
            throw error(.invalidValue, "invalid character in SVG path d attribute")
        }
        var current = Point.zero
        var subpath = Point.zero
        var quadratic: Point?
        var previous: UInt8?
        var count = 0
        while true {
            skip(comma: false)
            guard let byte else { break }
            let explicit = Self.commands.contains(byte)
            let command: UInt8
            if explicit {
                guard count > 0 || byte == UInt8(ascii: "M") || byte == UInt8(ascii: "m") else {
                    throw error(.invalidValue, "SVG path d attribute must start with M or m")
                }
                index += 1
                command = byte
            } else if let previous {
                command = previous
            } else {
                throw error(.invalidValue, "unexpected coordinate in SVG path d attribute")
            }
            count += 1
            guard count <= commandLimit else {
                throw error(.limitExceeded, "SVG path exceeds \(commandLimit) command limit")
            }

            let relative = command >= 97
            let origin = relative ? current : .zero
            let upper = Character(Unicode.Scalar(command & 0xdf))
            let priorControl = quadratic
            quadratic = nil
            previous = command
            switch upper {
            case "Z":
                current = subpath
                previous = nil
            case "M":
                current = try point(origin: origin, comma: !explicit)
                subpath = current
                previous = relative ? UInt8(ascii: "l") : UInt8(ascii: "L")
            case "L":
                current = try point(origin: origin, comma: !explicit)
            case "T":
                let reflected = priorControl.map { current * 2 - $0 } ?? current
                try check(reflected.x)
                try check(reflected.y)
                current = try point(origin: origin, comma: !explicit)
                quadratic = reflected
            case "H":
                let x = try coordinate(comma: !explicit)
                current.x = origin.x + x
                try check(current.x)
            case "V":
                let y = try coordinate(comma: !explicit)
                current.y = origin.y + y
                try check(current.y)
            case "S", "Q", "C":
                let control = try point(origin: origin, comma: !explicit)
                if upper == "C" { _ = try point(origin: origin, comma: true) }
                current = try point(origin: origin, comma: true)
                if upper == "Q" { quadratic = control }
            case "A":
                _ = try coordinate(comma: !explicit)
                _ = try coordinate(comma: true)
                guard abs(try number(comma: true)) <= 36_000 else {
                    throw error(.limitExceeded, "SVG path arc rotation out of bounds")
                }
                try flag()
                try flag()
                current = try point(origin: origin, comma: true)
            default:
                throw error(.invalidValue, "invalid command in SVG path d attribute")
            }
        }
        guard count > 0 else { throw error(.invalidValue, "empty SVG path d attribute") }
    }

    private func error(_ kind: SVGDiagnosticKind, _ message: String) -> SVGDiagnostic {
        SVGDiagnostic(kind, message, element: "path", attribute: "d")
    }

    private var byte: UInt8? { index < bytes.count ? bytes[index] : nil }

    private mutating func skip(comma: Bool) {
        while let byte, byte == 32 || byte == 9 || byte == 10 || byte == 13 { index += 1 }
        if comma && byte == 44 {
            index += 1
            while let byte, byte == 32 || byte == 9 || byte == 10 || byte == 13 { index += 1 }
        }
    }

    private mutating func flag() throws {
        skip(comma: true)
        guard byte == 48 || byte == 49 else { throw error(.invalidValue, "invalid arc flag in SVG path d attribute") }
        index += 1
    }

    private mutating func digits() -> Bool {
        let first = index
        while let byte, (48...57).contains(byte) { index += 1 }
        return index > first
    }

    private mutating func number(comma: Bool) throws -> Double {
        skip(comma: comma)
        let start = index
        if byte == 43 || byte == 45 { index += 1 }
        let integer = digits()
        var fraction = false
        if byte == 46 {
            index += 1
            fraction = digits()
        }
        guard integer || fraction else { throw error(.invalidValue, "malformed number in SVG path d attribute") }
        if byte == 69 || byte == 101 {
            index += 1
            if byte == 43 || byte == 45 { index += 1 }
            guard digits() else { throw error(.invalidValue, "malformed exponent in SVG path d attribute") }
        }
        let raw = String(decoding: bytes[start..<index], as: UTF8.self)
        guard let value = Double(raw) else {
            throw error(.invalidValue, "invalid number \(raw.debugDescription) in SVG path d attribute")
        }
        guard value.isFinite, Float(value).isFinite else {
            throw error(.limitExceeded, "non-finite number \(raw.debugDescription) in SVG path d attribute")
        }
        return value
    }

    private func check(_ value: Double) throws {
        guard value.isFinite, Float(value).isFinite, abs(value) <= bound else {
            let text = String(bound)
            let limit = text.hasSuffix(".0") ? String(text.dropLast(2)) : text
            throw error(.limitExceeded, "SVG path coordinate exceeds ±\(limit) limit")
        }
    }

    private mutating func coordinate(comma: Bool) throws -> Double {
        let result = try number(comma: comma)
        try check(result)
        return result
    }

    private mutating func point(origin: Point, comma: Bool) throws -> Point {
        let x = try coordinate(comma: comma)
        let y = try coordinate(comma: true)
        let result = origin + Point(x, y)
        try check(result.x)
        try check(result.y)
        return result
    }
}
