import Foundation

/// Translation of the element-shader subset shared with WGSLToMSL. GLSL
/// has no inferred locals, so each expression carries its target type.
/// Resolve all signatures before emitting bodies to permit forward calls.
struct WGSLToGLSL {
    typealias Lexer = WGSLToMSL.Translator
    typealias Token = WGSLToMSL.Token
    typealias Error = ElementShaderSourceError

    struct Value {
        let type: String
        let code: String
        var literal = false

        init(_ type: String, _ code: String, literal: Bool = false) {
            self.type = type
            self.code = code
            self.literal = literal
        }
    }

    struct Field {
        let name: String
        let type: String
    }

    struct Function {
        let name: String
        let result: String
        let params: [Field]
        let body: Int

        var signature: String {
            let args = params.map { "\($0.type) wg_\($0.name)" }.joined(separator: ", ")
            return "\(result) wg_\(name)(\(args))"
        }
    }

    var lexer: Lexer
    var functions: [String: Function] = [:]
    var bindings: [String: String] = [:]
    var structures: [String: [Field]] = [:]
    var aliases: [String: String] = [:]
    var returnType = "void"
    var recursion = 0

    static let uniforms = [
        "size": "vec2", "pixel_size": "vec2", "layer_offset": "vec2", "layer_size": "vec2",
        "scale": "float", "time": "float", "param_count": "uint", "srgb_blend": "uint", "params": "vec4[16]", "tex": "RuneShaderTex[4]",
    ]

    init(_ source: String) throws {
        lexer = Lexer(tokens: try WGSLToMSL.tokenize(WGSLToMSL.resolvingOverrides(source)))
        for i in 0..<max(0, lexer.tokens.count - 1) where lexer.tokens[i].text == "struct" {
            lexer.structs.insert(lexer.tokens[i + 1].text)
        }
    }

    var next: String { lexer.peek()?.text ?? "" }

    mutating func eat(_ text: String) -> Bool {
        if !lexer.at(text) { return false }
        lexer.pos += 1
        return true
    }

    mutating func translate(entryPoint: String) throws -> String {
        var declarations: [String] = []
        var order: [String] = []
        var inputs: [String]?
        while lexer.peek() != nil {
            let attrs = try lexer.attributes()
            if eat(";") { continue }
            if eat("enable") || eat("requires") || eat("diagnostic") || eat("const_assert") {
                lexer.pos = try lexer.scan(to: [";"], from: lexer.pos) + 1
            } else if eat("alias") {
                let name = try lexer.expectIdent()
                try lexer.expect("=")
                aliases[name] = try parseType()
                try lexer.expect(";")
            } else if eat("struct") {
                let name = try lexer.expectIdent()
                let fields = try fields(open: "{", close: "}").map(\.0)
                structures["wg_" + name] = fields
                let content = fields.map { "    \($0.type) wg_\($0.name);" }.joined(separator: "\n")
                declarations.append("struct wg_\(name) {\n\(content)\n};")
            } else if eat("const") {
                declarations.append("const " + (try declaration()) + ";")
                try lexer.expect(";")
            } else if eat("fn") {
                let name = try lexer.expectIdent()
                guard functions[name] == nil else { throw Error("WGSL: duplicate function \(name)") }
                let fields = try fields(open: "(", close: ")")
                var result = "void"
                if eat("->") {
                    _ = try lexer.attributes()
                    result = try parseType()
                }
                if name == entryPoint {
                    guard attrs.contains("fragment"), result == "vec4" else {
                        throw Error("WGSL: \(name) must be a vec4 fragment entry point")
                    }
                    inputs = try fields.map { field, tags in
                        if field.type == "RuneShaderIn" { return "rune_in" }
                        if tags.contains("builtin(position)"), field.type == "vec4" { return "rune_in.pos" }
                        if tags.contains("location(0)"), field.type == "vec2" { return "rune_in.uv" }
                        throw Error("WGSL: unsupported fragment input \(field.name)")
                    }
                }
                guard lexer.at("{") else { throw Error("WGSL: expected a function body") }
                let function = Function(name: name, result: result, params: fields.map(\.0), body: lexer.pos)
                functions[name] = function
                order.append(name)
                lexer.pos = try lexer.matching(lexer.pos) + 1
            } else {
                throw Error("WGSL: unsupported global declaration \(next)")
            }
        }
        guard let inputs else { throw Error("WGSL: entry point \(entryPoint) not found") }
        let constants = bindings
        var bodies: [String] = []
        for name in order {
            guard let fn = functions[name] else { continue }
            declarations.append(fn.signature + ";")
            bindings = constants
            for parameter in fn.params { bindings[parameter.name] = parameter.type }
            lexer.pos = fn.body
            returnType = fn.result
            bodies.append(fn.signature + " " + (try block()))
        }
        let args = inputs.joined(separator: ", ")
        bodies.append("""
        void main() {
            vec2 pos = vec2(gl_FragCoord.x, float(textureSize(t_src, 0).y) - gl_FragCoord.y);
            vec2 uv = (pos + u_rune.layer_offset) / max(u_rune.pixel_size, vec2(1.0));
            RuneShaderIn rune_in = RuneShaderIn(vec4(pos, 0.0, 1.0), uv);
            rune_color = wg_\(entryPoint)(\(args));
        }
        """)
        return (declarations + bodies).joined(separator: "\n")
    }

    mutating func fields(open: String, close: String) throws -> [(Field, [String])] {
        try lexer.expect(open)
        var fields: [(Field, [String])] = []
        while !eat(close) {
            let attrs = try lexer.attributes()
            let name = try lexer.expectIdent()
            try lexer.expect(":")
            fields.append((Field(name: name, type: try parseType()), attrs))
            if !eat(",") && !lexer.at(close) { throw Error("WGSL: expected ',' or '\(close)'") }
        }
        return fields
    }

    mutating func parseType() throws -> String {
        guard recursion < 128 else { throw Error("WGSL: type nesting is too deep") }
        recursion += 1
        defer { recursion -= 1 }
        let name = try lexer.expectIdent()
        if let type = aliases[name] { return type }
        if let scalar = Lexer.scalar(name) { return scalar == "half" ? "float" : scalar }
        if name == "RuneShaderIn" || name == "RuneShaderTex" { return name }
        if lexer.structs.contains(name) { return "wg_" + name }
        if name == "array" {
            try lexer.expect("<")
            let element = try parseType()
            try lexer.expect(",")
            let token = try lexer.next()
            let count = token.text.hasSuffix("u") || token.text.hasSuffix("i") ?
                String(token.text.dropLast()) : token.text
            guard let size = Int(count), size > 0, size <= 65535 else {
                throw Error("WGSL: fixed-size array requires a positive constant length")
            }
            try lexer.closeTemplate()
            return "\(element)[\(size)]"
        }
        guard let shape = Lexer.vectorShape(name) else { throw Error("WGSL: unknown type \(name)") }
        var scalar = shape.scalar ?? "float"
        if shape.scalar == nil && eat("<") {
            scalar = try parseType()
            try lexer.closeTemplate()
        }
        if name.hasPrefix("mat") { return "mat" + shape.shape }
        return Self.vector(scalar, lanes: Int(shape.shape) ?? 1)
    }

    static func vector(_ scalar: String, lanes: Int) -> String {
        guard lanes > 1 else { return scalar }
        let prefix = scalar == "int" ? "i" : (scalar == "uint" ? "u" : (scalar == "bool" ? "b" : ""))
        return "\(prefix)vec\(lanes)"
    }

    static func scalar(_ type: String) -> String {
        if type.hasPrefix("ivec") { return "int" }
        if type.hasPrefix("uvec") { return "uint" }
        if type.hasPrefix("bvec") { return "bool" }
        if type.hasPrefix("vec") || type.hasPrefix("mat") { return "float" }
        return type
    }

    static func lanes(_ type: String) -> Int {
        guard type.contains("vec"), let last = type.last, let n = Int(String(last)) else { return 1 }
        return n
    }

    func zero(_ type: String, depth: Int = 0) throws -> String {
        guard depth < 24 else { throw Error("WGSL: recursive type") }
        if let fields = structures[type] {
            let args = try fields.map { try zero($0.type, depth: depth + 1) }
            return "\(type)(\(args.joined(separator: ", ")))"
        }
        if type.hasSuffix("]") { throw Error("WGSL: arrays need an initializer on OpenGL") }
        return "\(type)(0)"
    }

    mutating func declaration() throws -> String {
        let name = try lexer.expectIdent()
        var type = eat(":") ? try parseType() : nil
        let initializer: String
        if eat("=") {
            let value = try expression()
            if type == nil { type = value.type }
            initializer = value.converted(to: type ?? value.type)
        } else if let type {
            initializer = try zero(type)
        } else {
            throw Error("WGSL: \(name) requires a type or initializer")
        }
        guard let type, !type.isEmpty, type != "void" else { throw Error("WGSL: invalid local \(name)") }
        bindings[name] = type
        return "\(type) wg_\(name) = \(initializer)"
    }

    mutating func block() throws -> String {
        guard recursion < 128 else { throw Error("WGSL: block nesting is too deep") }
        recursion += 1
        let outer = bindings
        defer { bindings = outer; recursion -= 1 }
        try lexer.expect("{")
        var code = "{\n"
        while !eat("}") {
            _ = try lexer.attributes()
            if eat(";") { continue }
            if lexer.at("{") {
                code += try block()
            } else if eat("if") {
                code += "if (" + (try expression().code) + ") " + (try block())
                while eat("else") {
                    if eat("if") {
                        code += " else if (" + (try expression().code) + ") " + (try block())
                    } else {
                        code += " else " + (try block())
                        break
                    }
                }
            } else if eat("while") {
                code += "while (" + (try expression().code) + ") " + (try block())
            } else if eat("loop") {
                code += "while (true) " + (try block())
            } else if eat("for") {
                let outer = bindings
                try lexer.expect("(")
                let start = lexer.at(";") ? "" : try simple()
                try lexer.expect(";")
                let condition = lexer.at(";") ? "" : try expression().code
                try lexer.expect(";")
                let update = lexer.at(")") ? "" : try simple()
                try lexer.expect(")")
                code += "for (\(start); \(condition); \(update)) " + (try block())
                bindings = outer
            } else {
                code += try simple() + ";"
                try lexer.expect(";")
            }
            code += "\n"
        }
        return code + "}"
    }

    mutating func simple() throws -> String {
        if eat("let") || eat("const") || eat("var") { return try declaration() }
        if eat("return") {
            if lexer.at(";") { return "return" }
            return "return " + (try expression().converted(to: returnType))
        }
        if ["discard", "break", "continue"].contains(next) { return try lexer.next().text }
        if eat("_") {
            try lexer.expect("=")
            return try expression().code
        }
        let lhs = try expression()
        if eat("++") { return lhs.code + "++" }
        if eat("--") { return lhs.code + "--" }
        if ["=", "+=", "-=", "*=", "/=", "%=", "&=", "|=", "^=", "<<=", ">>="].contains(next) {
            let op = try lexer.next().text
            let rhs = try expression()
            return lhs.code + " \(op) " + rhs.converted(to: op == "=" ? lhs.type : Self.scalar(lhs.type))
        }
        return lhs.code
    }
}
