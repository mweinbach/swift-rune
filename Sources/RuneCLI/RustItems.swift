import Foundation

/// Boundary information used by the Rust edit guard. The lexer pairs
/// delimiters before this pass. A nested block in a const initializer is
/// part of the initializer, while an fn body's braces delimit an item.
struct RustItem {
    let range: Range<Int>
    let kind: String
    let name: String
    let body: Range<Int>?
    let type: Range<Int>?
    let initializer: Range<Int>?
    let inert: Bool
    let visible: Bool
    let fixedFunction: Bool
    let traitImpl: Bool

    var header: Range<Int> { range.lowerBound..<(body?.lowerBound ?? range.upperBound) }
}

struct RustItems {
    let source: ProjectSource
    private static let inert: Set<String> = ["doc", "inline", "cold", "allow"]
    private static let declarations: Set<String> = [
        "struct", "enum", "union", "trait", "type", "impl", "mod", "use", "fn", "static",
        "const", "extern", "macro", "macro_rules",
    ]
    static let safeMacros: Set<String> = [
        "format", "format_args", "vec", "matches", "println", "eprintln", "assert",
        "assert_eq", "debug_assert", "panic", "unreachable", "todo",
    ]

    func error(_ index: Int, _ reason: String) -> CLIError {
        let position = index < source.tokens.count ? source.tokens[index].range.lowerBound : source.bytes.count
        let line = 1 + source.bytes[..<position].filter { $0 == 10 }.count
        return CLIError("source line \(line): \(reason)")
    }

    func identifiers(_ range: Range<Int>) -> Set<String> {
        Set(source.tokens[range].compactMap { $0.kind == .identifier ? $0.text : nil })
    }

    func text(_ range: Range<Int>) -> [String] { source.tokens[range].map(\.text) }

    func macro(_ index: Int, limit: Int) -> (range: Range<Int>, body: Range<Int>, safe: Bool)? {
        guard index < limit, source.tokens[index].kind == .identifier else { return nil }
        var i = index + 1
        while i + 2 < limit, source[i] == ":", source[i + 1] == ":",
              source.tokens[i + 2].kind == .identifier { i += 3 }
        guard source[i] == "!", let close = source.pairs[i + 1], close < limit, close > i + 1 else { return nil }
        let name = source[index]
        let body = (i + 2)..<close
        var safe = i == index + 1 && Self.safeMacros.contains(name)
        if safe {
            // Ordinary macro arguments are comma-separated expressions.
            // vec! also accepts the [expr; count] form.
            let groups = source.split(body, by: ";")
            if groups.count > (name == "vec" ? 2 : 1) || source[close - 1] == ";" { safe = false }
        }
        return (index..<(close + 1), body, safe)
    }

    func item(_ start: Int, limit: Int, local: Bool) throws -> RustItem? {
        guard start < limit else { return nil }
        var pos = start
        var inert = true, visible = false, constant = false
        var keyword = ""
        func make(_ end: Int, body: Range<Int>? = nil, type: Range<Int>? = nil,
                  value: Range<Int>? = nil, trait: Bool = false) -> RustItem {
            RustItem(range: start..<end, kind: keyword, name: source[pos + 1], body: body,
                     type: type, initializer: value, inert: inert, visible: visible,
                     fixedFunction: constant, traitImpl: trait)
        }

        while pos < limit {
            if source.tokens[pos].kind == .doc {
                pos += 1
                continue
            }
            if source[pos] != "#" { break }
            let inner = source[pos + 1] == "!"
            let open = pos + (inner ? 2 : 1)
            guard source[open] == "[", let close = source.pairs[open], close < limit else { break }
            if !inner, !Self.inert.contains(source[open + 1]) || source[open + 2] == ":" { inert = false }
            pos = close + 1
        }
        if source[pos] == "pub" {
            visible = true
            pos += 1
            if source[pos] == "(", let close = source.pairs[pos] { pos = close + 1 }
        }
        while pos < limit {
            let token = source[pos]
            if token == "const" && ["fn", "unsafe", "extern", "async"].contains(source[pos + 1]) {
                constant = true
            } else if token == "extern", source[pos + 1] == "fn" {
                // An ABI without a named calling convention.
            } else if token == "extern", pos + 2 < limit, source.tokens[pos + 1].kind == .string, source[pos + 2] == "fn" {
                pos += 1
            } else if !["async", "unsafe", "default", "auto"].contains(token) { break }
            pos += 1
        }
        guard pos < limit else {
            if local { return nil }
            throw error(start, "missing declaration")
        }
        keyword = source[pos]
        if !Self.declarations.contains(keyword) {
            if local { return nil }
            if let macro = macro(pos, limit: limit) {
                return make(macro.range.upperBound + (source[macro.range.upperBound] == ";" ? 1 : 0))
            }
            if keyword == ";" { return make(pos + 1) }
            if keyword == ":", source[pos + 1] == ":", let macro = macro(pos + 2, limit: limit) {
                return make(macro.range.upperBound)
            }
            throw error(pos, "expected a Rust item, found \(keyword)")
        }
        if local {
            // Types, lifetimes and inline const blocks can use the same
            // keywords without defining an item in the current body.
            if keyword == "fn" && source[pos + 1] == "(" { return nil }
            if keyword == "const" && source[pos + 1] == "{" { return nil }
            if keyword == "static" && source[pos - 1] == "'" { return nil }
            if keyword == "impl" && [":", ">", "<", "="].contains(source[pos - 1]) { return nil }
            if keyword == "union" && source[pos + 2] != "{" && source[pos + 2] != "<" { return nil }
            if keyword == "extern" && source[pos + 1] != "crate" && source[pos + 1] != "{" { return nil }
            if keyword == "type" && source[pos - 1] == "#" { return nil }
        }
        if ["fn", "struct", "enum", "mod", "const", "type"].contains(keyword),
           pos + 1 >= limit || source.tokens[pos + 1].kind != .identifier {
            throw error(pos, "expected a name after \(keyword)")
        }
        if keyword == "fn", !["(", "<"].contains(source[pos + 2]) {
            throw error(pos, "expected a parameter list")
        }
        let expression = ["const", "static", "type", "use"].contains(keyword)
        var angle = 0, i = pos + 1
        var equals: Int?, trait = false, whereClause = false, parameters = false
        while i < limit {
            let token = source[i]
            if token == ";" {
                if keyword == "fn" { throw error(pos, "expected a function body") }
                if keyword == "const" {
                    guard let equals, equals > pos + 3, equals + 1 < i else {
                        throw error(pos, "incomplete constant initializer")
                    }
                    if source[pos + 2] == ":" && !whereClause {
                        return make(i + 1, type: (pos + 3)..<equals, value: (equals + 1)..<i)
                    }
                }
                return make(i + 1)
            }
            if token == "(", angle == 0 { parameters = true }
            if token == "<" && equals == nil { angle += 1 }
            if token == ">" && angle > 0 && source[i - 1] != "-" { angle -= 1 }
            if token == "where", angle == 0 { whereClause = true }
            if token == "for", angle == 0, !whereClause { trait = true }
            if token == "=", angle == 0, equals == nil { equals = i }
            if let close = source.pairs[i], close > i, close < limit {
                if token == "{" && !expression && angle == 0 {
                    if keyword == "fn" && !parameters { throw error(pos, "expected a parameter list") }
                    if keyword == "fn" && source[i - 1] == ">" && source[i - 2] == "-" {
                        throw error(i, "missing return type")
                    }
                    return make(close + 1, body: (i + 1)..<close, trait: trait)
                }
                i = close
            }
            i += 1
        }
        if local && ["const", "static", "impl", "trait"].contains(keyword) { return nil }
        throw error(start, "incomplete \(keyword) declaration")
    }
}
