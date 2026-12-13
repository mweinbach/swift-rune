// Universal fallback tables from rune-highlights/src/auto.rs.
enum AutoLexicon {
    static let plainTags: Set<String> = [
        "adoc", "ansi", "ascii", "asciidoc", "console", "csv", "log", "logs", "math",
        "no-highlight", "nohighlight", "none", "off", "org", "output", "plain", "plaintext", "raw",
        "rst", "stderr", "stdout", "terminal", "text", "tsv", "txt",
    ]

    static let controls: Set<String> = [
        "await", "break", "case", "catch", "continue", "default", "defer", "do", "elif", "else",
        "errdefer", "except", "fallthrough", "finally", "for", "goto", "handle", "if", "loop",
        "match", "perform", "raise", "resume", "return", "select", "switch", "then", "throw", "try",
        "unless", "until", "when", "while", "yield",
    ]

    static let constants: Set<String> = [
        "Err", "False", "None", "Ok", "Some", "True", "false", "iota", "nil", "none", "null",
        "true", "undefined",
    ]

    static let keywords: Set<String> = [
        "Self", "abstract", "alias", "alignas", "alignof", "and", "as", "async", "auto", "begin",
        "bit_set", "borrowed", "box", "by", "chan", "class", "comptime", "concept", "const",
        "constexpr", "context", "crate", "data", "def", "deriving", "distinct", "dyn", "effect",
        "end", "ensures", "enum", "export", "extend", "extends", "extern", "final", "fn", "forall",
        "foreign", "friend", "from", "fun", "func", "function", "global", "go", "has", "have",
        "impl", "implements", "import", "in", "inductive", "infix", "init", "inline", "inout",
        "instance", "interface", "internal", "into", "invariant", "is", "lemma", "let", "library",
        "local", "macro", "mod", "model", "module", "move", "mut", "mutable", "namespace", "native",
        "new", "noinline", "not", "of", "opaque", "open", "operator", "or", "out", "override",
        "owned", "package", "parallel", "priv", "private", "proc", "protected", "protocol", "pub",
        "public", "pure", "raw", "readonly", "record", "ref", "region", "register", "requires",
        "resource", "scoped", "sealed", "self", "shared", "sizeof", "sorry", "spawn", "static",
        "struct", "structure", "sub", "super", "syntax", "template", "test", "theorem", "this",
        "throws", "to", "trait", "type", "typedef", "typename", "typeof", "unchecked", "uniform",
        "union", "unsafe", "use", "using", "val", "var", "variable", "virtual", "volatile", "where",
        "with", "world", "xor",
    ]

    static let types: Set<String> = [
        "any", "b16", "b32", "b64", "b8", "bool", "boolean", "byte", "char", "complex128",
        "complex64", "cstring", "double", "f128", "f16", "f32", "f64", "float", "float16",
        "float32", "float64", "i128", "i16", "i32", "i64", "i8", "int", "int16", "int32", "int64",
        "int8", "isize", "mat2", "mat3", "mat4", "nat", "never", "rawptr", "rune", "str", "string",
        "u128", "u16", "u32", "u64", "u8", "uint", "uint16", "uint32", "uint64", "uint8", "uintptr",
        "unknown", "usize", "vec2", "vec3", "vec4", "void",
    ]

    static let directives: Set<String> = [
        "align", "assert", "bounds_check", "caller_location", "config", "define", "elif", "else",
        "endif", "error", "extension", "force_inline", "force_no_inline", "if", "ifdef", "ifndef",
        "import", "include", "line", "load", "location", "no_bounds_check", "optional_ok", "packed",
        "partial", "pragma", "raw_union", "shared_nil", "simd", "soa", "type", "undef", "version",
        "warning",
    ]

    static let declarations: Set<String> = ["def", "fn", "fun", "func", "function", "macro", "proc", "sub"]
    static let attributes: Set<String> = [
        "align", "assert", "bounds_check", "caller_location", "config", "force_inline", "force_no_inline",
        "load", "location", "no_bounds_check", "optional_ok", "packed", "partial", "raw_union", "shared_nil",
        "simd", "soa", "type"
    ]
}
