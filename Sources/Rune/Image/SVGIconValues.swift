import Foundation

extension SVGIconAdmission {
    func trim(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func format(_ value: Float) -> String {
        if value == 0 { return "0" }
        let text = String(value)
        if text.hasSuffix(".0") { return String(text.dropLast(2)) }
        if let separator = text.firstIndex(of: "e"), let exponent = Int(text[text.index(after: separator)...]) {
            return "\(text[..<separator])e\(exponent)"
        }
        return text
    }

    func formatList(_ values: [Float]) -> String {
        values.map(format).joined(separator: " ")
    }

    func finite(_ tag: String, _ key: String, _ raw: String) throws -> Float {
        let text = trim(raw)
        let parsed = Float(text)
        if let parsed, !parsed.isFinite {
            throw invalid(tag, key, "non-finite number \(raw.debugDescription) in \(key) on <\(tag)>")
        }
        guard let result = parsed,
              text.utf8.allSatisfy({ (48...57).contains($0) || [43, 45, 46, 69, 101].contains($0) }) else {
            throw invalid(tag, key, "invalid number \(raw.debugDescription) in \(key) on <\(tag)>")
        }
        return result
    }

    /// A sign separates adjacent coordinates unless it is part of an exponent.
    func numbers(_ tag: String, _ key: String, _ raw: String, maximum: Int) throws -> [Float] {
        let bytes = Array(raw.utf8)
        var values: [Float] = []
        var start: Int?
        var prior: UInt8 = 32
        for index in 0...bytes.count {
            let byte = index == bytes.count ? 32 : bytes[index]
            let sign = (byte == 45 || byte == 43) && prior != 69 && prior != 101
            let delimiter = byte == 44 || byte == 32 || (9...13).contains(byte)
            if (sign || delimiter), let first = start {
                guard values.count < maximum else {
                    throw limit(tag, key, "too many numeric arguments in \(key) on <\(tag)>")
                }
                values.append(try finite(tag, key, String(decoding: bytes[first..<index], as: UTF8.self)))
                start = nil
            }
            if !delimiter, start == nil { start = index }
            prior = byte
        }
        return values
    }

    private func pixels(_ tag: String, _ key: String, _ raw: String) throws -> Float {
        var text = trim(raw)[...]
        while text.hasSuffix("px") { text.removeLast(2) }
        return try finite(tag, key, String(text))
    }

    func length(_ tag: String, _ key: String, _ raw: String, _ low: Float, _ high: Float) throws -> Float {
        let n = try pixels(tag, key, raw)
        guard n >= low, n <= high else {
            throw limit(tag, key,
                        "dimension \(raw.debugDescription) out of [\(format(low)), \(format(high))] in \(key) on <\(tag)>")
        }
        return n
    }

    func coordinate(_ tag: String, _ key: String, _ raw: String, nonnegative: Bool = false) throws -> Float {
        let n = try pixels(tag, key, raw)
        guard abs(n) <= limits.maxCoord else {
            throw limit(tag, key, "\(key) coordinate \(raw.debugDescription) out of bounds on <\(tag)>")
        }
        if nonnegative && n < 0 {
            throw invalid(tag, key, "negative \(key) \(raw.debugDescription) on <\(tag)>")
        }
        return n
    }

    func rootDimension(_ key: String, _ raw: String) throws -> Float? {
        let text = trim(raw)
        if text.hasSuffix("%") {
            let percentage = try finite("svg", key, String(text.dropLast()))
            guard percentage > 0, percentage <= 1000 else {
                throw limit("svg", key, "\(key) percentage \(raw.debugDescription) out of bounds on <svg>")
            }
            return nil
        }
        return try length("svg", key, text, limits.minViewDim, limits.maxViewDim)
    }

    func opacity(_ tag: String, _ key: String, _ raw: String) throws -> Float {
        let text = trim(raw)
        let percent = text.hasSuffix("%")
        let n = try finite(tag, key, percent ? String(text.dropLast()) : text)
        return min(1, max(0, percent ? n / 100 : n))
    }

    func clock(_ tag: String, _ key: String, _ raw: String) throws -> Float {
        let text = trim(raw)
        for (suffix, factor) in [("ms", Float(0.001)), ("min", 60), ("h", 3600), ("s", 1)]
        where text.hasSuffix(suffix) {
            let n = try finite(tag, key, String(text.dropLast(suffix.count)))
            return suffix == "ms" ? n / 1000 : n * factor
        }
        return try finite(tag, key, text)
    }

    func points(_ tag: String, _ raw: String) throws -> String {
        guard raw.utf8.count <= limits.maxPathBytes else {
            throw limit(tag, "points", "points exceed \(limits.maxPathBytes) byte limit")
        }
        let values = try numbers(tag, "points", raw, maximum: limits.maxPointsNumbers)
        guard values.count >= 4, values.count.isMultiple(of: 2) else {
            throw invalid(tag, "points", "invalid points list on <\(tag)>")
        }
        guard values.allSatisfy({ abs($0) <= limits.maxCoord }) else {
            throw limit(tag, "points", "points coordinate out of bounds on <\(tag)>")
        }
        return formatList(values)
    }

    func validateAspectRatio(_ raw: String) throws {
        let tokens = raw.split(whereSeparator: { $0.isWhitespace })
        if tokens == ["none"] { return }
        let alignment: Set<Substring> = [
            "xMinYMin", "xMidYMin", "xMaxYMin", "xMinYMid", "xMidYMid", "xMaxYMid",
            "xMinYMax", "xMidYMax", "xMaxYMax",
        ]
        guard let first = tokens.first, alignment.contains(first), tokens.count <= 2,
              tokens.count == 1 || tokens[1] == "meet" || tokens[1] == "slice" else {
            throw invalid("svg", "preserveAspectRatio", "invalid preserveAspectRatio \(raw.debugDescription) on <svg>")
        }
    }

    struct Affine {
        var a, b, c, d, x, y: Double

        static let identity = Self(a: 1, b: 0, c: 0, d: 1, x: 0, y: 0)

        static func translation(_ x: Double, _ y: Double) -> Self {
            Self(a: 1, b: 0, c: 0, d: 1, x: x, y: y)
        }

        func multiply(_ other: Self) -> Self {
            Self(
                a: a * other.a + c * other.b,
                b: b * other.a + d * other.b,
                c: a * other.c + c * other.d,
                d: b * other.c + d * other.d,
                x: a * other.x + c * other.y + x,
                y: b * other.x + d * other.y + y
            )
        }

        /// Limit both transformed basis vectors and both output axes. A
        /// sequence of individually legal scales can otherwise amplify a path.
        func fits(_ limits: SVGLimits) -> Bool {
            let maxTranslation = Double(limits.maxCoord) * 4
            return [a, b, c, d, x, y].allSatisfy(\.isFinite) &&
                hypot(a, b) <= 256 && hypot(c, d) <= 256 &&
                hypot(a, c) <= 256 && hypot(b, d) <= 256 &&
                abs(x) <= maxTranslation && abs(y) <= maxTranslation
        }
    }

    private func operation(_ name: String, _ values: [Float]) -> Affine? {
        let n = values.map(Double.init)
        let maxScale = Double(limits.maxScale)
        let maxCoord = Double(limits.maxCoord)
        switch name {
        case "matrix" where n.count == 6 && n.prefix(4).allSatisfy({ abs($0) <= maxScale }) &&
                n.suffix(2).allSatisfy({ abs($0) <= maxCoord }):
            return Affine(a: n[0], b: n[1], c: n[2], d: n[3], x: n[4], y: n[5])
        case "translate" where (1...2).contains(n.count) && n.allSatisfy({ abs($0) <= maxCoord }):
            return .translation(n[0], n.count == 2 ? n[1] : 0)
        case "scale" where (1...2).contains(n.count) && n.allSatisfy({ abs($0) <= maxScale }):
            return Affine(a: n[0], b: 0, c: 0, d: n[n.count - 1], x: 0, y: 0)
        case "rotate" where (n.count == 1 || n.count == 3) && abs(n[0]) <= 36_000 &&
                n.dropFirst().allSatisfy({ abs($0) <= maxCoord }):
            let radians = n[0] * .pi / 180
            let sine = sin(radians), cosine = cos(radians)
            let cx = n.count == 3 ? n[1] : 0, cy = n.count == 3 ? n[2] : 0
            return Affine(
                a: cosine, b: sine, c: -sine, d: cosine,
                x: cx - cosine * cx + sine * cy, y: cy - sine * cx - cosine * cy
            )
        case "skewX", "skewY":
            guard n.count == 1, abs(n[0]) <= Double(limits.maxSkewDeg) else { return nil }
            let skew = tan(n[0] * .pi / 180)
            return Affine(a: 1, b: name == "skewY" ? skew : 0, c: name == "skewX" ? skew : 0, d: 1, x: 0, y: 0)
        default: return nil
        }
    }

    func transform(_ tag: String, _ raw: String, parent: Affine) throws -> (String, Affine) {
        var matrix = parent
        var operations: [String] = []
        var rest = raw[...]
        while true {
            rest = rest.drop(while: { $0 == "," || $0.isWhitespace })
            if rest.isEmpty { break }
            guard operations.count < limits.maxTransformOps else {
                throw limit(tag, "transform", "too many transform operations on <\(tag)>")
            }
            guard let open = rest.firstIndex(of: "(") else {
                throw invalid(tag, "transform", "malformed transform \(raw.debugDescription) on <\(tag)>")
            }
            guard let close = rest[open...].firstIndex(of: ")") else {
                throw invalid(tag, "transform", "unclosed transform \(raw.debugDescription) on <\(tag)>")
            }
            let op = trim(String(rest[..<open]))
            let rawArgs = String(rest[rest.index(after: open)..<close])
            let args = try numbers(tag, "transform", rawArgs, maximum: 6)
            guard let transform = operation(op, args) else {
                let known = ["translate", "rotate", "scale", "matrix", "skewX", "skewY"]
                if !known.contains(op) {
                    throw invalid(tag, "transform", "disallowed transform function \(op.debugDescription) on <\(tag)>")
                }
                throw invalid(tag, "transform", "invalid transform \(op.debugDescription) arguments on <\(tag)>")
            }
            matrix = matrix.multiply(transform)
            guard matrix.fits(limits) else {
                throw limit(tag, "transform", "combined transform exceeds safe scale or translation on <\(tag)>")
            }
            operations.append("\(op)(\(formatList(args)))")
            rest = rest[rest.index(after: close)...]
        }
        return (operations.joined(separator: " "), matrix)
    }
}
