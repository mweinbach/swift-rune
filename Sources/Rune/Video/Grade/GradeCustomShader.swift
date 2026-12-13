import Foundation

extension GradeShader {
    /// Translate just the user library through Rune's WGSL front end. The
    /// grade wrapper provides the four arguments to grade_custom.
    static func custom(_ custom: CustomPass) throws -> Self {
        try Self.custom(custom, features: nil)
    }

    static func custom(_ custom: CustomPass, features: GpuRequiredFeatures?) throws -> Self {
        let source = try custom.declarations() + custom.wgsl
        let module = try WGSLToMSL.translateLibrary(source, requiring: "grade_custom", features: features)
        #if canImport(Metal)
        return Self(helpers: """
            struct RuneEnv {
                texture2d<float> a, b;
                sampler s;
                constant GradeUniforms* uniforms;
            };
            #define t_a rune_env.a
            #define t_b rune_env.b
            #define s_lin rune_env.s
            #define u (*rune_env.uniforms)
            \(module)
            #undef u
            #undef s_lin
            #undef t_b
            #undef t_a
            """, body: """
            RuneEnv env = { uTex0, uTex1, gradeLinear, &u };
            array<float4, 4> params = {u.v0, u.v1, u.v2, u.v3};
            return grade_custom(env, GRADE_SAMPLE(uTex0, uv), GRADE_SAMPLE(uTex1, uv), uv, params);
            """)
        #else
        var glsl = try GradeGLSLLibrary(module)
        return try Self(helpers: glsl.translate(), body: """
            vec4 params[4] = vec4[4](u.v0, u.v1, u.v2, u.v3);
            return grade_custom(GRADE_SAMPLE(uTex0, uv), GRADE_SAMPLE(uTex1, uv), uv, params);
            """)
        #endif
    }
}

#if !canImport(Metal)
/// Lower the common front end's scalar/vector declarations, function
/// signatures and expressions to GLSL ES 3.0. An unsupported expression
/// fails compilation instead of silently dropping the custom pass.
private struct GradeGLSLLibrary {
    private let tokens: [String]
    private var types: [String: String] = [:]

    init(_ module: String) throws {
        let source = module
            .replacingOccurrences(of: "thread const RuneEnv& rune_env, ", with: "")
            .replacingOccurrences(of: "thread const RuneEnv& rune_env", with: "")
            .replacingOccurrences(of: "(rune_env, ", with: "(")
            .replacingOccurrences(of: "(rune_env)", with: "()")
            .replacingOccurrences(of: ".sample(s_lin, ", with: ".sample(")
        tokens = try WGSLToMSL.tokenize(source).map { Self.glsl($0.text) }
    }

    private static let names: [String: String] = [
        "constant": "const", "t_a": "uTex0", "t_b": "uTex1",
        "rsqrt": "inversesqrt", "dfdx": "dFdx", "dfdy": "dFdy", "rint": "roundEven",
        "atan2": "atan", "popcount": "bitCount", "reverse_bits": "bitfieldReverse",
        "extract_bits": "bitfieldExtract", "insert_bits": "bitfieldInsert",
        "pack_float_to_unorm4x8": "packUnorm4x8", "unpack_unorm4x8_to_float": "unpackUnorm4x8",
        "float2": "vec2", "float3": "vec3", "float4": "vec4",
        "half2": "vec2", "half3": "vec3", "half4": "vec4", "half": "float",
        "int2": "ivec2", "int3": "ivec3", "int4": "ivec4",
        "uint2": "uvec2", "uint3": "uvec3", "uint4": "uvec4",
        "bool2": "bvec2", "bool3": "bvec3", "bool4": "bvec4",
    ]
    private static let reserved: Set<String> = [
        "input", "output", "in", "out", "common", "sample", "filter", "active", "layout", "varying",
        "precision", "attribute", "uniform", "packed", "flat", "smooth", "centroid", "invariant", "buffer",
    ]

    private static func glsl(_ text: String) -> String {
        if let mapped = names[text] { return mapped }
        if reserved.contains(text) { return "grade_" + text }
        if text.first?.isNumber == true && !text.hasPrefix("0x") && (text.last == "f" || text.last == "h") {
            return String(text.dropLast())
        }
        if text.hasPrefix("float"), text.count == 8, text.suffix(3).contains("x") {
            return "mat" + text.suffix(3)
        }
        return text
    }

    private static let scalars: Set<String> = ["float", "int", "bool", "uint"]
    private static func isType(_ token: String) -> Bool {
        scalars.contains(token) || token.hasPrefix("mat") || token.hasPrefix("vec")
            || token.hasPrefix("ivec") || token.hasPrefix("uvec") || token.hasPrefix("bvec")
    }

    /// Infer the type of WGSL locals without explicit type annotations.
    /// Arithmetic preserves the largest vector width of its operands.
    private func inferredType(_ start: Int) -> String {
        var index = start, result = "float", depth = 0
        while index < tokens.count, tokens[index] != ";" {
            let value = tokens[index]
            if ["<", ">", "<=", ">=", "==", "!=", "&&", "||"].contains(value), depth == 0 { return "bool" }
            if value == "(" { depth += 1 }
            if value == ")" { depth -= 1 }
            var type = types[value] ?? ""
            if Self.isType(value) { type = value }
            if ["dot", "length", "distance", "determinant"].contains(value) { type = "float" }
            if ["uTex0", "uTex1"].contains(value) { type = "vec4" }
            if value == "true" || value == "false" { type = "bool" }
            if value.last == "u", value.first?.isNumber == true { type = "uint" }
            if !type.isEmpty {
                var end = index + 1
                if end < tokens.count, tokens[end] == "(" || tokens[end] == "[" {
                    end = (matching(end) ?? end) + 1
                }
                if end + 1 < tokens.count, tokens[end] == "." {
                    let field = tokens[end + 1]
                    if field.allSatisfy({ "rgbaxyzw".contains($0) }) {
                        type = field.count == 1 ? "float" : "vec\(field.count)"
                    }
                }
                if !Self.scalars.contains(type) { return type }
                result = type
                index = end
            } else {
                index += 1
            }
        }
        return result
    }

    private func matching(_ index: Int) -> Int? {
        let a = tokens[index], b = a == "(" ? ")" : "]"
        var depth = 0
        for i in index..<tokens.count {
            if tokens[i] == a { depth += 1 }
            if tokens[i] == b {
                depth -= 1
                if depth == 0 { return i }
            }
        }
        return nil
    }

    private func texture(_ index: Int, through end: Int) throws -> String {
        let name = tokens[index], op = tokens[index + 2]
        let args = Array(tokens[(index + 4)..<end])
        var groups = [String](), current = [String](), depth = 0
        for token in args {
            if token == "(" { depth += 1 }
            if token == ")" { depth -= 1 }
            if token == ",", depth == 0 {
                groups.append(current.joined(separator: " "))
                current = []
            } else {
                current.append(token)
            }
        }
        if !current.isEmpty { groups.append(current.joined(separator: " ")) }
        let first = groups.first ?? "0", last = groups.last ?? "0"
        switch op {
        case "get_width", "get_height":
            let channel = op == "get_width" ? "x" : "y"
            return "uint(textureSize(\(name), int(\(first))).\(channel))"
        case "get_num_mip_levels": return "1u"
        case "grade_sample":
            if groups.count == 1 { return "texture(\(name), \(first))" }
            let suffix = last.drop(while: { $0 != "(" }).dropFirst().dropLast()
            if last.hasPrefix("level") { return "textureLod(\(name), \(first), \(suffix))" }
            if last.hasPrefix("bias") { return "texture(\(name), \(first), \(suffix))" }
            if last.hasPrefix("gradient2d") { return "textureGrad(\(name), \(first), \(suffix))" }
        case "read": return "texelFetch(\(name), ivec2(\(first)), int(\(groups.count > 1 ? last : "0")))"
        default: break
        }
        throw GradeError.invalidCustomShader("unsupported custom texture operation")
    }

    mutating func translate() throws -> String {
        var index = 0, result: [String] = []
        var depth = 0
        while index < tokens.count {
            var word = tokens[index]
            if word == "{" { depth += 1 }
            if word == "}" { depth -= 1 }
            if word == "const", depth > 0 {
                // GLSL const requires a compile-time initializer. WGSL let
                // can be initialized from any runtime expression.
                index += 1
                continue
            }
            if (word == "uTex0" || word == "uTex1"), index + 3 < tokens.count,
               tokens[index + 1] == ".", tokens[index + 3] == "(", let end = matching(index + 3) {
                result.append(try texture(index, through: end))
                index = end + 1
                continue
            }
            if word == "array", index + 6 < tokens.count, tokens[index + 1] == "<",
               tokens[index + 3] == ",", tokens[index + 5] == ">" {
                let element = tokens[index + 2], count = tokens[index + 4], name = tokens[index + 6]
                types[name] = element
                result.append("\(element) \(name)[\(count)]")
                index += 7
                continue
            }
            if word == "auto", index + 3 < tokens.count, tokens[index + 2] == "=" {
                word = inferredType(index + 3)
            }
            if Self.isType(word), index + 1 < tokens.count, tokens[index + 1] != "(" {
                types[tokens[index + 1]] = word
            }
            result.append(word)
            index += 1
        }
        return result.joined(separator: " ")
    }
}
#endif
