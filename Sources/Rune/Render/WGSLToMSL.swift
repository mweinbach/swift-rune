import Foundation

/// A small WGSL → Metal Shading Language translator for `El.shader` fragment code.
///
/// Upstream Rune compiles caller WGSL with wgpu/naga. Swift Rune renders through Metal, so caller
/// WGSL (appended after `elementShaderPreludeWGSL` upstream) is translated to MSL that runs
/// against `elementShaderPreludeMSL`. It covers the fragment-shader subset element effects use:
///
/// - module scope: `fn`, `struct`, `const`, scalar `override`, `alias`, attributes, `enable`/`requires`/`diagnostic`
///   (ignored); functions may be declared in any order (prototypes are emitted first)
/// - statements: `let`/`var`/`const`, assignment and compound assignment, `++`/`--`, `if`/`else`,
///   `for`, `while`, `loop` (without `continuing`), `break`, `continue`, `return`, `discard`,
///   phony `_ = e`
/// - types: scalars, `vecN<T>`/`vecNf|i|u|h`, `matCxR<T>`, `array<T, N>`, user structs/aliases
/// - built-ins: the Rune prelude helpers, `textureSample`, `textureSampleLevel`,
///   `textureSampleBias`, `textureSampleGrad`, `textureLoad`, `textureDimensions`,
///   `textureNumLevels`, `bitcast`, and renamed math (`inverseSqrt`, `dpdx`, `round`, …)
///
/// Unsupported constructs (pointers, `switch`, `continuing`, `break if`, module-scope
/// `var`, storage textures/buffers) throw `ElementShaderSourceError`; the element then draws
/// unshaded, matching an upstream WGSL validation failure.
public enum WGSLToMSL {
    public struct Output: Sendable, Equatable {
        /// Translated MSL (structs, constants, prototypes and function bodies).
        public var source: String
        /// Arguments the generated fragment wrapper passes to the entry point after `rune_env`.
        public var entryArguments: [String]
    }

    public static func translate(_ wgsl: String, entryPoint: String) throws -> Output {
        try translate(wgsl, entryPoint: entryPoint, features: nil)
    }

    /// Check feature-dependent types against a concrete adapter. Standalone
    /// source translation can omit a device while a pipeline cannot.
    public static func translate(
        _ wgsl: String, entryPoint: String, features: GpuRequiredFeatures?
    ) throws -> Output {
        try translate(wgsl, entryPoint: entryPoint, features: features, constants: [:])
    }

    public static func translate(
        _ wgsl: String, entryPoint: String, features: GpuRequiredFeatures? = nil, constants: [String: Double]
    ) throws -> Output {
        let source = try resolvingOverrides(wgsl, constants: constants)
        var t = Translator(tokens: try tokenize(source))
        if let features { try validateFeatures(t.tokens, features: features) }
        return try t.run(entryPoint: entryPoint)
    }

    public static func validateFeatures(_ wgsl: String, features: GpuRequiredFeatures) throws {
        try validateFeatures(tokenize(wgsl), features: features)
    }

    private static func validateFeatures(_ tokens: [Token], features: GpuRequiredFeatures) throws {
        var inEnable = false
        var enabled = false
        for token in tokens {
            if token.text == "enable" { inEnable = true }
            if token.text == ";" { inEnable = false }
            if inEnable && token.text == "f16" { enabled = true }
            let usesHalf = token.text == "f16" || (token.kind == .number && token.text.hasSuffix("h"))
                || (token.kind == .ident && token.text.hasSuffix("h")
                    && Translator.vectorShape(token.text)?.scalar == "half")
            if usesHalf {
                guard features.contains(.shaderF16) else {
                    throw ElementShaderSourceError("WGSL: f16 requires SHADER_F16 on this Metal device")
                }
                guard enabled else {
                    throw ElementShaderSourceError("WGSL: f16 requires an enable f16 directive")
                }
            }
        }
    }

    /// Translate helper functions whose inputs come from a separate
    /// Metal wrapper, so no user function needs fragment attributes.
    internal static func translateLibrary(_ wgsl: String, requiring function: String) throws -> String {
        try translateLibrary(wgsl, requiring: function, features: nil)
    }

    internal static func translateLibrary(
        _ wgsl: String, requiring function: String, features: GpuRequiredFeatures?
    ) throws -> String {
        var t = Translator(tokens: try tokenize(resolvingOverrides(wgsl)))
        if let features { try validateFeatures(t.tokens, features: features) }
        guard !t.tokens.contains(where: { $0.text == "#" }) else {
            throw ElementShaderSourceError("WGSL: preprocessor directives are unsupported")
        }
        let output = try t.run(entryPoint: nil)
        guard t.functions.contains(function) else {
            throw ElementShaderSourceError("WGSL: required function '\(function)' not found")
        }
        return output.source
    }

    /// Escapes WGSL identifiers that collide with C++ / MSL reserved words.
    public static func mangle(_ name: String) -> String {
        reserved.contains(name) ? name + "_" : name
    }

    static let reserved: Set<String> = [
        "alignas", "alignof", "and", "asm", "auto", "bitand", "bitor", "break", "case", "catch", "char",
        "class", "compl", "const_cast", "constexpr", "decltype", "default", "delete", "do", "double",
        "dynamic_cast", "enum", "explicit", "export", "extern", "float", "friend", "goto", "inline", "int",
        "long", "mutable", "namespace", "new", "noexcept", "not", "nullptr", "operator", "or", "private",
        "protected", "public", "register", "reinterpret_cast", "short", "signed", "sizeof", "static",
        "static_assert", "static_cast", "template", "this", "thread_local", "throw", "try", "typedef",
        "typeid", "typename", "union", "unsigned", "using", "virtual", "void", "volatile", "wchar_t", "xor",
        "kernel", "vertex", "fragment", "device", "constant", "thread", "threadgroup", "half", "uint",
        "ushort", "uchar", "sampler", "texture", "level", "bias", "gradient2d", "min_lod_clamp",
        "metal", "uint2", "uint3", "uint4", "int2", "int3", "int4", "float2", "float3", "float4",
        "half2", "half3", "half4", "bool2", "bool3", "bool4", "float2x2", "float3x3", "float4x4",
        "rune_env",
    ]

    // MARK: - Tokens

    enum Kind: Equatable { case ident, number, punct }

    struct Token: Equatable {
        var kind: Kind
        var text: String
    }

    static func tokenize(_ src: String, onToken: ((Int) -> Void)? = nil) throws -> [Token] {
        let s = Array(src.unicodeScalars)
        var out: [Token] = []
        var i = 0
        let puncts3: Set<String> = ["<<=", ">>="]
        let puncts2: Set<String> = ["->", "==", "!=", "<=", ">=", "&&", "||", "<<", ">>", "+=", "-=", "*=", "/=",
                                    "%=", "&=", "|=", "^=", "++", "--", "::"]
        func isIdentStart(_ c: Unicode.Scalar) -> Bool { c == "_" || CharacterSet.letters.contains(c) }
        func isIdent(_ c: Unicode.Scalar) -> Bool { c == "_" || CharacterSet.alphanumerics.contains(c) }
        func isDigit(_ c: Unicode.Scalar) -> Bool { c.value >= 48 && c.value <= 57 }
        while i < s.count {
            let c = s[i]
            if CharacterSet.whitespacesAndNewlines.contains(c) { i += 1; continue }
            if c == "/" && i + 1 < s.count && s[i + 1] == "/" {
                while i < s.count && s[i] != "\n" { i += 1 }
                continue
            }
            if c == "/" && i + 1 < s.count && s[i + 1] == "*" {
                var depth = 1
                i += 2
                while i < s.count && depth > 0 {
                    if s[i] == "/" && i + 1 < s.count && s[i + 1] == "*" { depth += 1; i += 2; continue }
                    if s[i] == "*" && i + 1 < s.count && s[i + 1] == "/" { depth -= 1; i += 2; continue }
                    i += 1
                }
                continue
            }
            onToken?(i)
            if isIdentStart(c) {
                var j = i
                while j < s.count && isIdent(s[j]) { j += 1 }
                out.append(Token(kind: .ident, text: String(String.UnicodeScalarView(s[i..<j]))))
                i = j
                continue
            }
            if isDigit(c) || (c == "." && i + 1 < s.count && isDigit(s[i + 1])) {
                var j = i
                if c == "0" && j + 1 < s.count && (s[j + 1] == "x" || s[j + 1] == "X") {
                    j += 2
                    while j < s.count && (isIdent(s[j]) || s[j] == ".") { j += 1 }
                } else {
                    while j < s.count {
                        let d = s[j]
                        if isDigit(d) || d == "." { j += 1; continue }
                        if (d == "e" || d == "E") && j + 1 < s.count && (isDigit(s[j + 1]) || s[j + 1] == "+" || s[j + 1] == "-") {
                            j += 2; continue
                        }
                        break
                    }
                    if j < s.count && (s[j] == "f" || s[j] == "h" || s[j] == "u" || s[j] == "i") { j += 1 }
                }
                out.append(Token(kind: .number, text: String(String.UnicodeScalarView(s[i..<j]))))
                i = j
                continue
            }
            if i + 2 < s.count {
                let three = String(String.UnicodeScalarView(s[i..<(i + 3)]))
                if puncts3.contains(three) { out.append(Token(kind: .punct, text: three)); i += 3; continue }
            }
            if i + 1 < s.count {
                let two = String(String.UnicodeScalarView(s[i..<(i + 2)]))
                if puncts2.contains(two) { out.append(Token(kind: .punct, text: two)); i += 2; continue }
            }
            let one = String(c)
            if "{}()[]<>;:,.=+-*/%&|^!~@?".contains(one) {
                out.append(Token(kind: .punct, text: one))
                i += 1
                continue
            }
            throw ElementShaderSourceError("WGSL: unexpected character '\(one)'")
        }
        return out
    }

    // MARK: - Translator

    struct Param {
        var attrs: [String]
        var name: String
        var type: String
        var wgslType: String
    }

    struct Translator {
        var tokens: [Token]
        var pos = 0
        var functions: Set<String> = []
        var structs: Set<String> = ["RuneShaderIn", "RuneShaderUniforms", "RuneShaderTex"]
        var aliases: Set<String> = []

        static let preludeHelpers: Set<String> = [
            "rune_src_uv", "rune_sample", "rune_linear_to_srgb", "rune_srgb_to_linear", "rune_to_srgb",
            "rune_from_srgb", "rune_sample_srgb", "rune_param",
            "rune_p3_to_srgb_linear", "rune_tex_source", "rune_tex_convert", "rune_tex_sample", "rune_tex_size",
            "rune_tex0", "rune_tex0_srgb", "rune_tex0_size",
            "rune_tex1", "rune_tex1_srgb", "rune_tex1_size",
            "rune_tex2", "rune_tex2_srgb", "rune_tex2_size",
            "rune_tex3", "rune_tex3_srgb", "rune_tex3_size",
        ]
        static let renames: [String: String] = [
            "inverseSqrt": "rsqrt", "dpdx": "dfdx", "dpdy": "dfdy", "dpdxCoarse": "dfdx", "dpdxFine": "dfdx",
            "dpdyCoarse": "dfdy", "dpdyFine": "dfdy", "fwidthCoarse": "fwidth", "fwidthFine": "fwidth",
            "round": "rint", "faceForward": "faceforward", "countOneBits": "popcount", "reverseBits": "reverse_bits",
            "extractBits": "extract_bits", "insertBits": "insert_bits", "pack4x8unorm": "pack_float_to_unorm4x8",
            "unpack4x8unorm": "unpack_unorm4x8_to_float", "pack2x16float": "as_type<uint>", "inverse": "inverse",
        ]
        static let unsupported: Set<String> = [
            "ptr", "atomic", "switch", "continuing", "override", "texture_storage_2d", "workgroupBarrier",
            "storageBarrier", "arrayLength",
        ]

        init(tokens: [Token]) { self.tokens = tokens }

        func peek(_ k: Int = 0) -> Token? { pos + k < tokens.count ? tokens[pos + k] : nil }
        func at(_ text: String, _ k: Int = 0) -> Bool { peek(k)?.text == text }

        mutating func next() throws -> Token {
            guard pos < tokens.count else { throw ElementShaderSourceError("WGSL: unexpected end of source") }
            defer { pos += 1 }
            return tokens[pos]
        }

        mutating func expect(_ text: String) throws {
            let t = try next()
            guard t.text == text else { throw ElementShaderSourceError("WGSL: expected '\(text)', found '\(t.text)'") }
        }

        mutating func expectIdent() throws -> String {
            let t = try next()
            guard t.kind == .ident else { throw ElementShaderSourceError("WGSL: expected identifier, found '\(t.text)'") }
            return t.text
        }

        /// Consumes one `>` closing a template, splitting `>>` / `>=` / `>>=` when needed.
        mutating func closeTemplate() throws {
            guard let t = peek() else { throw ElementShaderSourceError("WGSL: unterminated template") }
            switch t.text {
            case ">": pos += 1
            case ">>": tokens[pos].text = ">"
            case ">=": tokens[pos].text = "="
            case ">>=": tokens[pos].text = ">="
            default: throw ElementShaderSourceError("WGSL: expected '>', found '\(t.text)'")
            }
        }

        /// Skips `@name` and `@name(...)`, returning the attribute names (with arguments).
        mutating func attributes() throws -> [String] {
            var out: [String] = []
            while at("@") {
                pos += 1
                var name = try expectIdent()
                if at("(") {
                    let close = try matching(pos)
                    name += tokens[pos...close].map(\.text).joined()
                    pos = close + 1
                }
                out.append(name)
            }
            return out
        }

        func matching(_ open: Int) throws -> Int {
            let pairs: [String: String] = ["(": ")", "[": "]", "{": "}"]
            guard let closeText = pairs[tokens[open].text] else { return open }
            var depth = 0
            var i = open
            while i < tokens.count {
                let t = tokens[i].text
                if pairs[t] != nil { depth += 1 } else if [")", "]", "}"].contains(t) {
                    depth -= 1
                    if depth == 0 {
                        guard t == closeText else { throw ElementShaderSourceError("WGSL: mismatched '\(t)'") }
                        return i
                    }
                }
                i += 1
            }
            throw ElementShaderSourceError("WGSL: unbalanced '\(tokens[open].text)'")
        }

        /// Index of the first token in `stops` at bracket depth 0, from `start`.
        func scan(to stops: Set<String>, from start: Int) throws -> Int {
            var depth = 0
            var i = start
            while i < tokens.count {
                let t = tokens[i].text
                if depth == 0 && stops.contains(t) { return i }
                if t == "(" || t == "[" || t == "{" { depth += 1 }
                if t == ")" || t == "]" || t == "}" {
                    if depth == 0 { return i }
                    depth -= 1
                }
                i += 1
            }
            throw ElementShaderSourceError("WGSL: expected one of \(stops.sorted())")
        }

        // MARK: Types

        static func scalar(_ name: String) -> String? {
            switch name {
            case "f32": return "float"
            case "i32": return "int"
            case "u32": return "uint"
            case "f16": return "half"
            case "bool": return "bool"
            default: return nil
            }
        }

        static func suffixScalar(_ c: Character) -> String? {
            switch c {
            case "f": return "float"
            case "i": return "int"
            case "u": return "uint"
            case "h": return "half"
            default: return nil
            }
        }

        func isTypeStart(_ name: String) -> Bool {
            if Self.scalar(name) != nil || structs.contains(name) || aliases.contains(name) || name == "array" { return true }
            if name.hasPrefix("vec") || name.hasPrefix("mat") { return Self.vectorShape(name) != nil }
            return false
        }

        /// `vec3` → (3, nil), `vec3f` → (3, float), `mat2x3h` → ("2x3", half).
        static func vectorShape(_ name: String) -> (shape: String, scalar: String?)? {
            let chars = Array(name)
            if name.hasPrefix("vec"), chars.count >= 4, let n = Int(String(chars[3])), (2...4).contains(n) {
                if chars.count == 4 { return ("\(n)", nil) }
                if chars.count == 5, let s = suffixScalar(chars[4]) { return ("\(n)", s) }
                return nil
            }
            if name.hasPrefix("mat"), chars.count >= 6, chars[4] == "x",
               let c = Int(String(chars[3])), let r = Int(String(chars[5])), (2...4).contains(c), (2...4).contains(r) {
                if chars.count == 6 { return ("\(c)x\(r)", nil) }
                if chars.count == 7, let s = suffixScalar(chars[6]), s == "float" || s == "half" { return ("\(c)x\(r)", s) }
                return nil
            }
            return nil
        }

        /// Parses a WGSL type at `pos`, returning its MSL spelling and whether it is an array.
        mutating func parseType() throws -> (msl: String, isArray: Bool) {
            let name = try expectIdent()
            if Self.unsupported.contains(name) || name.hasPrefix("texture") || name == "sampler" {
                throw ElementShaderSourceError("WGSL: type '\(name)' is not supported in element shaders")
            }
            if let s = Self.scalar(name) { return (s, false) }
            if structs.contains(name) || aliases.contains(name) { return (name, false) }
            if name == "array" {
                try expect("<")
                let elem = try parseType().msl
                guard at(",") else { throw ElementShaderSourceError("WGSL: runtime-sized arrays are not supported") }
                pos += 1
                let start = pos
                var depth = 0
                while let t = peek() {
                    if depth == 0 && (t.text == ">" || t.text == ">>" || t.text == ">=" || t.text == ">>=") { break }
                    if t.text == "(" { depth += 1 }
                    if t.text == ")" { depth -= 1 }
                    pos += 1
                }
                let count = try translateSpan(start, pos)
                try closeTemplate()
                return ("array<\(elem), \(count)>", true)
            }
            if let shape = Self.vectorShape(name) {
                var scalar = shape.scalar
                if scalar == nil && at("<") {
                    pos += 1
                    scalar = try parseType().msl
                    try closeTemplate()
                }
                return ((scalar ?? "float") + shape.shape, false)
            }
            throw ElementShaderSourceError("WGSL: unknown type '\(name)'")
        }

        // MARK: Module

        mutating func run(entryPoint: String?) throws -> Output {
            // Pre-pass: names declared anywhere in the module.
            for i in 0..<max(0, tokens.count - 1) where tokens[i].kind == .ident && tokens[i + 1].kind == .ident {
                switch tokens[i].text {
                case "fn": functions.insert(tokens[i + 1].text)
                case "struct": structs.insert(tokens[i + 1].text)
                case "alias": aliases.insert(tokens[i + 1].text)
                default: break
                }
            }
            var structDecls: [String] = []
            var constDecls: [String] = []
            var prototypes: [String] = []
            var bodies: [String] = []
            var entryArgs: [String]?
            while pos < tokens.count {
                _ = try attributes()
                guard let t = peek() else { break }
                switch t.text {
                case ";":
                    pos += 1
                case "enable", "requires", "diagnostic", "const_assert":
                    pos = try scan(to: [";"], from: pos) + 1
                case "struct":
                    structDecls.append(try structDecl())
                case "alias":
                    pos += 1
                    let name = try expectIdent()
                    try expect("=")
                    let type = try parseType().msl
                    try expect(";")
                    constDecls.append("typedef \(type) \(name);")
                case "const":
                    pos += 1
                    constDecls.append("constant " + (try declaration(constQualifier: false)))
                case "fn":
                    let fn = try function(entryPoint: entryPoint)
                    prototypes.append(fn.signature + ";")
                    bodies.append(fn.signature + " " + fn.body)
                    if let args = fn.entryArguments { entryArgs = args }
                case "var", "override", "let":
                    throw ElementShaderSourceError("WGSL: module-scope '\(t.text)' is not supported in element shaders")
                default:
                    throw ElementShaderSourceError("WGSL: unexpected '\(t.text)' at module scope")
                }
            }
            if let entryPoint, entryArgs == nil {
                throw ElementShaderSourceError("WGSL: entry point '\(entryPoint)' not found")
            }
            let source = (structDecls + constDecls + prototypes + bodies).joined(separator: "\n\n") + "\n"
            return Output(source: source, entryArguments: entryArgs ?? [])
        }

        mutating func structDecl() throws -> String {
            try expect("struct")
            let name = try expectIdent()
            try expect("{")
            var members: [String] = []
            while !at("}") {
                _ = try attributes()
                if at("}") { break }
                let field = try expectIdent()
                try expect(":")
                let type = try parseType().msl
                members.append("    \(type) \(mangle(field));")
                if at(",") || at(";") { pos += 1 }
            }
            try expect("}")
            if at(";") { pos += 1 }
            return "struct \(name) {\n" + members.joined(separator: "\n") + "\n};"
        }

        /// After `let`/`var`/`const`: `name (: T)? (= expr)? ;` → `T name = expr;`.
        mutating func declaration(constQualifier: Bool, zeroInit: Bool = false, terminator: String = ";") throws -> String {
            let name = mangle(try expectIdent())
            var type: String?
            if at(":") {
                pos += 1
                type = try parseType().msl
            }
            var value: String?
            if at("=") {
                pos += 1
                let end = try scan(to: [terminator], from: pos)
                value = try translateSpan(pos, end)
                pos = end
            }
            try expect(terminator)
            let q = constQualifier ? "const " : ""
            if let value {
                return "\(q)\(type ?? "auto") \(name) = \(value);"
            }
            guard let type else { throw ElementShaderSourceError("WGSL: '\(name)' needs a type or initializer") }
            return zeroInit ? "\(type) \(name) = {};" : "\(q)\(type) \(name);"
        }

        mutating func function(entryPoint: String?) throws -> (signature: String, body: String, entryArguments: [String]?) {
            try expect("fn")
            let wgslName = try expectIdent()
            let name = mangle(wgslName)
            try expect("(")
            var params: [Param] = []
            while !at(")") {
                let attrs = try attributes()
                let pname = try expectIdent()
                try expect(":")
                let typeStart = pos
                let type = try parseType().msl
                let wgslType = tokens[typeStart..<pos].map(\.text).joined()
                params.append(Param(attrs: attrs, name: mangle(pname), type: type, wgslType: wgslType))
                if at(",") { pos += 1 }
            }
            try expect(")")
            var ret = "void"
            if at("->") {
                pos += 1
                _ = try attributes()
                ret = try parseType().msl
            }
            let args = (["thread const RuneEnv& rune_env"] + params.map { "\($0.type) \($0.name)" }).joined(separator: ", ")
            let signature = "\(ret) \(name)(\(args))"
            let body = try block(indent: "")
            var entryArgs: [String]?
            if wgslName == entryPoint {
                entryArgs = try params.map { p in
                    if p.wgslType == "RuneShaderIn" { return "in" }
                    if p.attrs.contains(where: { $0.hasPrefix("builtin(position") }) { return "in.pos" }
                    if p.attrs.contains(where: { $0.hasPrefix("location(0") }) { return "in.uv" }
                    throw ElementShaderSourceError("WGSL: entry parameter '\(p.name)' must be RuneShaderIn, @builtin(position) or @location(0)")
                }
            }
            return (signature, body, entryArgs)
        }

        // MARK: Statements

        mutating func block(indent: String) throws -> String {
            try expect("{")
            var out = "{\n"
            let inner = indent + "    "
            while !at("}") {
                guard peek() != nil else { throw ElementShaderSourceError("WGSL: unterminated block") }
                out += inner + (try statement(indent: inner)) + "\n"
            }
            try expect("}")
            return out + indent + "}"
        }

        mutating func condition() throws -> String {
            let end = try scan(to: ["{"], from: pos)
            let cond = try translateSpan(pos, end)
            pos = end
            return "(\(cond))"
        }

        mutating func statement(indent: String) throws -> String {
            _ = try attributes()
            guard let t = peek() else { throw ElementShaderSourceError("WGSL: unexpected end of block") }
            if Self.unsupported.contains(t.text) {
                throw ElementShaderSourceError("WGSL: '\(t.text)' is not supported in element shaders")
            }
            switch t.text {
            case "{":
                return try block(indent: indent)
            case ";":
                pos += 1
                return ";"
            case "let", "const":
                pos += 1
                return try declaration(constQualifier: true)
            case "var":
                pos += 1
                if at("<") {
                    pos = try scanTemplateEnd(from: pos)
                }
                return try declaration(constQualifier: false, zeroInit: true)
            case "if":
                pos += 1
                var out = "if " + (try condition()) + " " + (try block(indent: indent))
                while at("else") {
                    pos += 1
                    if at("if") {
                        pos += 1
                        out += " else if " + (try condition()) + " " + (try block(indent: indent))
                    } else {
                        out += " else " + (try block(indent: indent))
                    }
                }
                return out
            case "while":
                pos += 1
                return "while " + (try condition()) + " " + (try block(indent: indent))
            case "loop":
                pos += 1
                return "while (true) " + (try block(indent: indent))
            case "for":
                pos += 1
                try expect("(")
                var initPart = ""
                if at("var") || at("let") || at("const") {
                    let isConst = !at("var")
                    pos += 1
                    initPart = try declaration(constQualifier: isConst)
                    initPart.removeLast() // ';' re-added below
                } else {
                    let end = try scan(to: [";"], from: pos)
                    initPart = try translateSpan(pos, end)
                    pos = end + 1
                }
                let condEnd = try scan(to: [";"], from: pos)
                let cond = try translateSpan(pos, condEnd)
                pos = condEnd + 1
                let close = try scan(to: [")"], from: pos)
                let update = try translateSpan(pos, close)
                pos = close + 1
                return "for (\(initPart); \(cond); \(update)) " + (try block(indent: indent))
            case "return":
                pos += 1
                if at(";") { pos += 1; return "return;" }
                let end = try scan(to: [";"], from: pos)
                let value = try translateSpan(pos, end)
                pos = end + 1
                return "return \(value);"
            case "discard":
                pos += 1
                try expect(";")
                return "discard_fragment();"
            case "break":
                pos += 1
                if at("if") { throw ElementShaderSourceError("WGSL: 'break if' is not supported in element shaders") }
                try expect(";")
                return "break;"
            case "continue":
                pos += 1
                try expect(";")
                return "continue;"
            case "_" where at("=", 1):
                pos += 2
                let end = try scan(to: [";"], from: pos)
                let value = try translateSpan(pos, end)
                pos = end + 1
                return "(void)(\(value));"
            default:
                let end = try scan(to: [";"], from: pos)
                let expr = try translateSpan(pos, end)
                pos = end + 1
                return expr + ";"
            }
        }

        func scanTemplateEnd(from start: Int) throws -> Int {
            var i = start
            while i < tokens.count {
                if tokens[i].text == ">" { return i + 1 }
                i += 1
            }
            throw ElementShaderSourceError("WGSL: unterminated template")
        }

        // MARK: Expressions

        /// Splits `(a, b, c)` at `open` into translated argument strings; returns them and the
        /// index of the closing paren.
        mutating func arguments(at open: Int) throws -> (args: [String], close: Int) {
            let close = try matching(open)
            var args: [String] = []
            var start = open + 1
            while start < close {
                let end = try scan(to: [","], from: start)
                let stop = min(end, close)
                if stop > start { args.append(try translateSpan(start, stop)) }
                start = stop + 1
            }
            return (args, close)
        }

        static func number(_ text: String) -> String {
            var s = text
            if s.hasPrefix("0x") || s.hasPrefix("0X") {
                if s.hasSuffix("i") { s.removeLast() }
                return s
            }
            guard let last = s.last else { return s }
            switch last {
            case "i":
                s.removeLast()
                return s
            case "f", "h":
                s.removeLast()
                if !s.contains(".") && !s.contains("e") && !s.contains("E") { s += ".0" }
                return s + String(last)
            default:
                return s
            }
        }

        /// Translates tokens `[start, end)` as an expression.
        mutating func translateSpan(_ start: Int, _ end: Int) throws -> String {
            let saved = pos
            defer { pos = saved }
            var out = ""
            var i = start
            func append(_ s: String) {
                if let l = out.last, let f = s.first,
                   (l.isLetter || l.isNumber || l == "_") && (f.isLetter || f.isNumber || f == "_") {
                    out += " "
                }
                out += s
            }
            while i < end {
                let tok = tokens[i]
                switch tok.kind {
                case .number:
                    append(Self.number(tok.text))
                    i += 1
                case .punct:
                    if tok.text == "@" { throw ElementShaderSourceError("WGSL: unexpected attribute in expression") }
                    if tok.text == "&" && (i == start || ["(", ",", "=", "&", "!"].contains(tokens[i - 1].text)) {
                        throw ElementShaderSourceError("WGSL: pointers are not supported in element shaders")
                    }
                    let spaced = ["==", "!=", "<=", ">=", "&&", "||", "+=", "-=", "*=", "/=", "=", "<", ">", "?", "%=", "&=", "|=", "^=", "<<=", ">>="]
                    if spaced.contains(tok.text) { out += " \(tok.text) " } else if tok.text == "," { out += ", " } else { out += tok.text }
                    i += 1
                case .ident:
                    let name = tok.text
                    if Self.unsupported.contains(name) {
                        throw ElementShaderSourceError("WGSL: '\(name)' is not supported in element shaders")
                    }
                    if isTypeStart(name) && name != "bool" || (name == "bool" && i + 1 < end && tokens[i + 1].text == "(") {
                        pos = i
                        let type = try parseType()
                        i = pos
                        if i < end && tokens[i].text == "(" && (type.isArray || structs.contains(type.msl)) {
                            let (args, close) = try arguments(at: i)
                            append("\(type.msl){\(args.joined(separator: ", "))}")
                            i = close + 1
                        } else {
                            append(type.msl)
                        }
                        continue
                    }
                    let callNext = i + 1 < end && tokens[i + 1].text == "("
                    switch name {
                    case "u_rune": append("(*rune_env.u)"); i += 1; continue
                    case "t_src", "t_tex0", "t_tex1", "t_tex2", "t_tex3":
                        append("rune_env." + name); i += 1; continue
                    case "s_src": append("rune_env.s_src"); i += 1; continue
                    case "bitcast" where i + 1 < end && tokens[i + 1].text == "<":
                        pos = i + 2
                        let type = try parseType().msl
                        try closeTemplate()
                        append("as_type<\(type)>")
                        i = pos
                        continue
                    default: break
                    }
                    if callNext, let rewritten = try textureCall(name, open: i + 1) {
                        append(rewritten.text)
                        i = rewritten.close + 1
                        continue
                    }
                    if callNext && (functions.contains(name) || Self.preludeHelpers.contains(name)) {
                        let empty = i + 2 < end && tokens[i + 2].text == ")"
                        append(mangle(name) + (empty ? "(rune_env" : "(rune_env, "))
                        i += 2
                        continue
                    }
                    if callNext, let renamed = Self.renames[name] {
                        append(renamed)
                        i += 1
                        continue
                    }
                    append(mangle(name))
                    i += 1
                }
            }
            return out
        }

        mutating func textureCall(_ name: String, open: Int) throws -> (text: String, close: Int)? {
            let known: Set<String> = ["textureSample", "textureSampleLevel", "textureSampleBias", "textureSampleGrad",
                                      "textureLoad", "textureDimensions", "textureNumLevels", "textureSampleCompare",
                                      "textureGather", "textureStore"]
            guard known.contains(name) else { return nil }
            let (a, close) = try arguments(at: open)
            func need(_ n: Int) throws {
                guard a.count >= n else { throw ElementShaderSourceError("WGSL: \(name) needs \(n) arguments") }
            }
            let text: String
            switch name {
            case "textureSample":
                try need(3)
                text = "\(a[0]).sample(\(a[1]), \(a[2]))"
            case "textureSampleLevel":
                try need(4)
                text = "\(a[0]).sample(\(a[1]), \(a[2]), level(\(a[3])))"
            case "textureSampleBias":
                try need(4)
                text = "\(a[0]).sample(\(a[1]), \(a[2]), bias(\(a[3])))"
            case "textureSampleGrad":
                try need(5)
                text = "\(a[0]).sample(\(a[1]), \(a[2]), gradient2d(\(a[3]), \(a[4])))"
            case "textureLoad":
                try need(2)
                text = "\(a[0]).read(uint2(\(a[1]))\(a.count > 2 ? ", uint(\(a[2]))" : ""))"
            case "textureDimensions":
                try need(1)
                let lvl = a.count > 1 ? "uint(\(a[1]))" : ""
                text = "uint2(\(a[0]).get_width(\(lvl)), \(a[0]).get_height(\(lvl)))"
            case "textureNumLevels":
                try need(1)
                text = "\(a[0]).get_num_mip_levels()"
            default:
                throw ElementShaderSourceError("WGSL: '\(name)' is not supported in element shaders")
            }
            return (text, close)
        }
    }
}
