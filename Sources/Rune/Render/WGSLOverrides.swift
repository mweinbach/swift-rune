import Foundation

public extension WGSLToMSL {
    /// Resolve WGSL pipeline constants using the numeric id when one was
    /// declared and the variable name otherwise. This leaves expressions,
    /// control flow and resource declarations intact for the target compiler.
    static func resolvingOverrides(_ source: String, constants: [String: Double] = [:]) throws -> String {
        guard source.contains("override") else { return source }
        var starts: [Int] = []
        let tokens = try tokenize(source) { starts.append($0) }
        guard tokens.contains(where: { $0.text == "override" }) else { return source }
        let scalars = Array(source.unicodeScalars)
        var output = ""
        var cursor = 0
        var identifiers: Set<UInt16> = []
        var names: Set<String> = []
        var types: [String: String] = [:]
        let scalarTypes: Set<String> = ["u32", "i32", "f32", "f16", "bool"]

        func token(_ i: Int) -> String { tokens.indices.contains(i) ? tokens[i].text : "" }
        func code(_ lo: Int, _ hi: Int) -> String { String(String.UnicodeScalarView(scalars[lo..<hi])) }
        func type(of name: String) -> String? { scalarTypes.contains(name) ? name : types[name] }

        func inferredType(_ expression: ArraySlice<Token>) -> String? {
            var inferred: String?
            for item in expression {
                switch item.text {
                case "true", "false", "!", "&&", "||", "<", ">", "==", "!=", "<=", ">=": return "bool"
                default: break
                }
                if let known = type(of: item.text) { return known }
                guard item.kind == .number else { continue }
                let word = item.text.lowercased()
                let hex = word.hasPrefix("0x")
                if word.hasSuffix("i") { return "i32" }
                if word.hasSuffix("u") { return "u32" }
                if word.hasSuffix("h") { return "f16" }
                if word.hasSuffix("f") && !hex { return "f32" }
                if word.contains(".") || word.contains(hex ? "p" : "e") { inferred = "f32" }
                else if inferred == nil { inferred = "i32" }
            }
            return inferred
        }

        var i = 0
        var depth = 0
        while i < tokens.count {
            if token(i) == "{" { depth += 1 }
            if token(i) == "}" { depth -= 1 }
            guard depth == 0 else { i += 1; continue }
            if token(i) == "alias", token(i + 2) == "=", token(i + 4) == ";",
               let scalar = type(of: token(i + 3)) {
                types[token(i + 1)] = scalar
                i += 5
                continue
            }
            let start = starts[i]
            var key: String?
            if token(i) == "@", token(i + 1) == "id" {
                var literal = token(i + 3)
                if literal.hasSuffix("u") || literal.hasSuffix("i") { literal.removeLast() }
                let hex = literal.lowercased().hasPrefix("0x")
                let close = token(i + 4) == "," ? i + 5 : i + 4
                guard token(i + 2) == "(", token(close) == ")", token(close + 1) == "override",
                      let id = UInt16(literal.dropFirst(hex ? 2 : 0), radix: hex ? 16 : 10),
                      identifiers.insert(id).inserted else {
                    throw ElementShaderSourceError("WGSL: invalid or duplicate override id '\(literal)'")
                }
                key = String(id)
                i = close + 1
            }
            let overriding = token(i) == "override"
            guard overriding || token(i) == "const" else { i += 1; continue }
            let name = token(i + 1)
            guard tokens.indices.contains(i + 1), tokens[i + 1].kind == .ident, names.insert(name).inserted,
                  let end = tokens[(i + 2)...].firstIndex(where: { $0.text == ";" }) else {
                throw ElementShaderSourceError("WGSL: invalid or duplicate module constant '\(name)'")
            }
            let equal = tokens[(i + 2)..<end].firstIndex(where: { $0.text == "=" }) ?? end
            let typed = token(i + 2) == ":"
            let scalar: String?
            if typed {
                scalar = equal == i + 4 ? type(of: token(i + 3)) : nil
            } else {
                scalar = equal < end ? inferredType(tokens[(equal + 1)..<end]) : nil
            }
            if let scalar { types[name] = scalar }
            if overriding {
                let id = key ?? name
                guard equal == i + (typed ? 4 : 2), !typed || scalar != nil,
                      equal == end || equal + 1 < end else {
                    throw ElementShaderSourceError("WGSL: invalid scalar override '\(name)'")
                }
                let value: String
                if let supplied = constants[id] {
                    guard let scalar else {
                        throw ElementShaderSourceError("WGSL: cannot infer the scalar type of override '\(name)'")
                    }
                    value = try overrideLiteral(supplied, type: scalar, key: id)
                } else if equal < end {
                    value = code(starts[equal + 1], starts[end])
                } else {
                    throw ElementShaderSourceError("WGSL: missing pipeline constant '\(id)'")
                }
                output += code(cursor, start)
                let annotation = typed ? ": " + token(i + 3) : ""
                output += "const \(name)\(annotation) = \(value);"
                cursor = starts[end] + 1
            }
            i = end + 1
        }
        output += code(cursor, scalars.count)
        return output
    }

    private static func overrideLiteral(_ value: Double, type: String, key: String) throws -> String {
        if type == "bool" { return value != 0 && !value.isNaN ? "true" : "false" }
        guard value.isFinite else {
            throw ElementShaderSourceError("WGSL: nonfinite pipeline constant '\(key)'")
        }
        switch type {
        case "u32":
            if let n = UInt32(exactly: value.rounded(.towardZero)) { return "\(n)u" }
        case "i32":
            if let n = Int32(exactly: value.rounded(.towardZero)) {
                return n == .min ? "(-2147483647i-1i)" : "\(n)i"
            }
        case "f32":
            let result = Float(value)
            if result.isFinite { return "\(result)f" }
        case "f16":
            // Direct round-to-nearest-even avoids a second rounding via
            // Float, including on platforms without native Float16.
            if abs(value) < 65520 {
                let step = Double(sign: .plus, exponent: max(-14, value.exponent) - 10, significand: 1)
                let result = (value / step).rounded(.toNearestOrEven) * step
                return "\(Float(result))h"
            }
        default: break
        }
        throw ElementShaderSourceError("WGSL: pipeline constant '\(key)' exceeds the range of \(type)")
    }
}
