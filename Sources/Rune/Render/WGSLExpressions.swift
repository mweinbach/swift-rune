import Foundation

extension WGSLToGLSL.Value {
    /// WGSL integer literals fit their use site. ES 300 does not provide
    /// the desktop implicit scalar conversions for those overloads.
    func converted(to target: String) -> String {
        guard literal, target != type, ["float", "uint", "int"].contains(target) else { return code }
        return "\(target)(\(code))"
    }
}

extension WGSLToGLSL {
    private static let precedence = [
        "||": 1, "&&": 2, "|": 3, "^": 4, "&": 5, "==": 6, "!=": 6,
        "<": 7, ">": 7, "<=": 7, ">=": 7, "<<": 8, ">>": 8, "+": 9, "-": 9,
        "*": 10, "/": 10, "%": 10,
    ]

    private static let comparisons = [
        "==": "equal", "!=": "notEqual", "<": "lessThan", ">": "greaterThan",
        "<=": "lessThanEqual", ">=": "greaterThanEqual",
    ]

    mutating func expression(_ minimum: Int = 1) throws -> Value {
        guard recursion < 128 else { throw Error("WGSL: expression nesting is too deep") }
        recursion += 1
        defer { recursion -= 1 }
        var lhs = try atom()
        while let priority = Self.precedence[next], priority >= minimum {
            let op = try lexer.next().text
            let rhs = try expression(priority + 1)
            lhs = Self.binary(lhs, op, rhs)
        }
        return lhs
    }

    private static func binary(_ a: Value, _ op: String, _ b: Value) -> Value {
        let width = max(lanes(a.type), lanes(b.type))
        let scalar = a.literal && !b.literal ? scalar(b.type) : scalar(a.type)
        let lhs = a.converted(to: scalar)
        let rhs = b.converted(to: scalar)
        if let compare = comparisons[op], width > 1 {
            return Value("bvec\(width)", "\(compare)(\(lhs), \(rhs))")
        }
        var type: String
        if comparisons[op] != nil || op == "&&" || op == "||" {
            type = "bool"
        } else if a.type.hasPrefix("mat") || b.type.hasPrefix("mat") {
            if lanes(a.type) > 1 {
                type = "vec" + String(b.type.dropFirst(3).prefix(1))
            } else if lanes(b.type) > 1 {
                type = "vec" + String(a.type.suffix(1))
            } else if a.type.hasPrefix("mat") && b.type.hasPrefix("mat"), op == "*" {
                type = "mat" + b.type.dropFirst(3).prefix(1) + "x" + a.type.suffix(1)
            } else {
                type = a.type.hasPrefix("mat") ? a.type : b.type
            }
        } else {
            type = vector(scalar, lanes: width)
        }
        let literal = a.literal && b.literal && type == "int"
        if op == "%", scalar == "float" {
            // WGSL truncates toward zero, whereas mod() uses floor().
            return Value(type, "(\(lhs) - \(rhs) * trunc(\(lhs) / \(rhs)))")
        }
        return Value(type, "(\(lhs) \(op) \(rhs))", literal: literal)
    }

    private mutating func atom() throws -> Value {
        var value: Value
        if eat("(") {
            value = try expression()
            try lexer.expect(")")
        } else if ["+", "-", "!", "~"].contains(next) {
            let op = try lexer.next().text
            let arg = try expression(11)
            if op == "!", Self.lanes(arg.type) > 1 {
                value = Value(arg.type, "not(\(arg.code))")
            } else {
                value = Value(arg.type, "(\(op)\(arg.code))", literal: arg.literal)
            }
        } else if let token = lexer.peek(), token.kind == .number {
            lexer.pos += 1
            var number = Lexer.number(token.text)
            let hex = number.hasPrefix("0x") || number.hasPrefix("0X")
            let floating = !hex && number.contains(where: { ".eEfh".contains($0) })
            if floating && (number.hasSuffix("f") || number.hasSuffix("h")) { number.removeLast() }
            let type = number.hasSuffix("u") ? "uint" : (floating ? "float" : "int")
            value = Value(type, number, literal: type == "int" && !token.text.hasSuffix("i"))
        } else if lexer.isTypeStart(next) || aliases[next] != nil {
            let type = try parseType()
            let args = try arguments()
            if args.isEmpty {
                value = Value(type, try zero(type))
            } else {
                let fields = structures[type]
                let components = args.enumerated().map { index, component in
                    let target = fields.flatMap { $0.indices.contains(index) ? $0[index].type : nil }
                    return component.converted(to: target ?? Self.scalar(type))
                }
                value = Value(type, "\(type)(\(components.joined(separator: ", ")))")
            }
        } else {
            let name = try lexer.expectIdent()
            if name == "bitcast", eat("<") {
                let result = try parseType()
                try lexer.closeTemplate()
                let params = try arguments()
                guard let arg = params.first, params.count == 1 else { throw Error("WGSL: invalid bitcast") }
                let from = Self.scalar(arg.type)
                let to = Self.scalar(result)
                let function: String
                switch (from, to) {
                case ("float", "uint"): function = "floatBitsToUint"
                case ("float", "int"): function = "floatBitsToInt"
                case ("uint", "float"): function = "uintBitsToFloat"
                case ("int", "float"): function = "intBitsToFloat"
                default: function = result
                }
                value = Value(result, "\(function)(\(arg.code))")
            } else if lexer.at("(") {
                let params = try arguments()
                value = try call(name, args: params)
            } else if let type = bindings[name] {
                value = Value(type, "wg_\(name)")
            } else if name == "true" || name == "false" {
                value = Value("bool", name)
            } else if name == "u_rune" || name == "s_src" || Self.shaderTextures.contains(name) {
                value = Value(name, name)
            } else {
                throw Error("WGSL: unknown variable \(name)")
            }
        }

        while lexer.at(".") || lexer.at("[") {
            if eat(".") {
                let field = try lexer.expectIdent()
                if value.type == "u_rune", let type = Self.uniforms[field] {
                    value = Value(type, "u_rune." + field)
                } else if value.type == "RuneShaderTex" {
                    let type: String
                    switch field {
                    case "atlas_uv", "place_rect": type = "vec4"
                    case "size": type = "vec2"
                    case "flags", "_pad": type = "uint"
                    default: throw Error("WGSL: invalid auxiliary texture field")
                    }
                    value = Value(type, "\(value.code).\(field)")
                } else if value.type == "RuneShaderIn", field == "uv" || field == "pos" {
                    value = Value(field == "uv" ? "vec2" : "vec4", "\(value.code).\(field)")
                } else if let member = structures[value.type]?.first(where: { $0.name == field }) {
                    value = Value(member.type, "\(value.code).wg_\(field)")
                } else if Self.lanes(value.type) > 1 && field.count <= 4 && field.allSatisfy({ "xyzwrgba".contains($0) }) {
                    let type = Self.vector(Self.scalar(value.type), lanes: field.count)
                    value = Value(type, "\(value.code).\(field)")
                } else {
                    throw Error("WGSL: unknown member \(field) of \(value.type)")
                }
            } else {
                try lexer.expect("[")
                let index = try expression()
                try lexer.expect("]")
                let type: String
                if let suffix = value.type.lastIndex(of: "[") {
                    type = String(value.type[..<suffix])
                } else if value.type.hasPrefix("mat") {
                    type = "vec" + value.type.suffix(1)
                } else {
                    type = Self.scalar(value.type)
                }
                value = Value(type, "\(value.code)[\(index.code)]")
            }
        }
        return value
    }

    private mutating func arguments() throws -> [Value] {
        try lexer.expect("(")
        var args: [Value] = []
        while !eat(")") {
            args.append(try expression())
            if !eat(",") && !lexer.at(")") { throw Error("WGSL: expected ',' or ')'") }
        }
        return args
    }

    private static let shaderTextures: Set<String> = ["t_src", "t_tex0", "t_tex1", "t_tex2", "t_tex3"]
    private static let helperTypes = [
        "rune_tex_size": "vec2", "rune_p3_to_srgb_linear": "vec3",
        "rune_tex0": "vec4", "rune_tex0_srgb": "vec4", "rune_tex0_size": "vec2",
        "rune_tex1": "vec4", "rune_tex1_srgb": "vec4", "rune_tex1_size": "vec2",
        "rune_tex2": "vec4", "rune_tex2_srgb": "vec4", "rune_tex2_size": "vec2",
        "rune_tex3": "vec4", "rune_tex3_srgb": "vec4", "rune_tex3_size": "vec2",
        "rune_src_uv": "vec2", "rune_sample": "vec4", "rune_sample_srgb": "vec4",
        "rune_to_srgb": "vec4", "rune_from_srgb": "vec4",
        "rune_linear_to_srgb": "vec3", "rune_srgb_to_linear": "vec3", "rune_param": "float",
    ]

    private static let builtinNames = [
        "dpdx": "dFdx", "dpdxCoarse": "dFdx", "dpdxFine": "dFdx", "dpdy": "dFdy",
        "dpdyCoarse": "dFdy", "dpdyFine": "dFdy", "fwidthCoarse": "fwidth", "fwidthFine": "fwidth",
        "atan2": "atan", "inverseSqrt": "inversesqrt", "faceForward": "faceforward",
        "countOneBits": "bitCount", "reverseBits": "bitfieldReverse", "extractBits": "bitfieldExtract",
        "insertBits": "bitfieldInsert", "pack2x16float": "packHalf2x16", "unpack2x16float": "unpackHalf2x16",
        "pack4x8unorm": "packUnorm4x8", "unpack4x8unorm": "unpackUnorm4x8",
    ]

    private func call(_ name: String, args: [Value]) throws -> Value {
        if let fn = functions[name] {
            guard args.count == fn.params.count else { throw Error("WGSL: invalid argument count to \(name)") }
            let values = zip(args, fn.params).map { $0.converted(to: $1.type) }
            return Value(fn.result, "wg_\(name)(\(values.joined(separator: ", ")))")
        }
        if args.isEmpty, name.hasSuffix("_size"), name != "rune_tex_size", Self.helperTypes[name] != nil {
            return Value("vec2", "\(name)()")
        }
        guard let first = args.first else { throw Error("WGSL: unknown function \(name)") }
        if let type = Self.helperTypes[name] {
            guard args.count == 1 else { throw Error("WGSL: invalid arguments to \(name)") }
            let argument = name == "rune_param" || name == "rune_tex_size" ? first.converted(to: "uint") : first.code
            return Value(type, "\(name)(\(argument))")
        }
        if name.hasPrefix("texture") { return try texture(name, args: args) }
        if name == "select" {
            guard args.count == 3 else { throw Error("WGSL: select needs three arguments") }
            let b = args[1], condition = args[2]
            if condition.type == "bool" {
                return Value(first.type, "(\(condition.code) ? \(b.code) : \(first.code))")
            }
            return Value(first.type, "mix(\(first.code), \(b.code), \(condition.code))")
        }
        let code = Self.builtinNames[name] ?? name
        var result = first.type
        switch name {
        case "distance", "dot", "length", "determinant": result = "float"
        case "all", "any": result = "bool"
        case "pack4x8unorm", "pack2x16float": result = "uint"
        case "unpack4x8unorm": result = "vec4"
        case "unpack2x16float": result = "vec2"
        case "step", "smoothstep": result = args.last?.type ?? first.type
        case "transpose" where first.type.hasPrefix("mat"):
            result = "mat" + first.type.suffix(1) + "x" + first.type.dropFirst(3).prefix(1)
        default: break
        }
        let scalar = Self.scalar(result)
        let parameters = args.map { $0.converted(to: scalar) }.joined(separator: ", ")
        let call = "\(code)(\(parameters))"
        return Value(result, code == "dFdy" ? "(-\(call))" : call)
    }

    private func texture(_ name: String, args: [Value]) throws -> Value {
        guard let tex = args.first?.type, Self.shaderTextures.contains(tex) else {
            throw Error("WGSL: unknown shader texture")
        }
        let source = tex == "t_src"
        let a = args.map(\.code)
        switch name {
        case "textureDimensions" where a.count == 1 || a.count == 2:
            let level = a.count == 2 ? "int(\(a[1]))" : "0"
            return Value("uvec2", "uvec2(textureSize(\(tex), \(level)))")
        case "textureNumLevels" where a.count == 1: return Value("uint", "1u")
        case "textureLoad" where a.count == 3:
            if !source {
                return Value("vec4", "texelFetch(\(tex), ivec2(\(a[1])), int(\(a[2])))")
            }
            return Value("vec4", "texelFetch(\(tex), rune_gl_texel(ivec2(\(a[1])), int(\(a[2]))), int(\(a[2])))")
        default: break
        }
        guard a.count >= 3, args[1].type == "s_src" else { throw Error("WGSL: invalid texture operands") }
        let uv = source ? "rune_gl_uv(\(a[2]))" : a[2]
        switch name {
        case "textureSample" where a.count == 3: return Value("vec4", "texture(\(tex), \(uv))")
        case "textureSampleLevel" where a.count == 4: return Value("vec4", "textureLod(\(tex), \(uv), float(\(a[3])))")
        case "textureSampleBias" where a.count == 4: return Value("vec4", "texture(\(tex), \(uv), float(\(a[3])))")
        case "textureSampleGrad" where a.count == 5:
            if !source {
                return Value("vec4", "textureGrad(\(tex), \(uv), \(a[3]), -(\(a[4])))")
            }
            return Value("vec4", "textureGrad(\(tex), \(uv), \(a[3]) * vec2(1., -1.), \(a[4]) * vec2(-1., 1.))")
        default: throw Error("WGSL: unsupported texture call \(name)")
        }
    }
}
