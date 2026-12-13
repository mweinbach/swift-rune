import Foundation

/// The host and replacement Swift image share their runtime, but only
/// reloadable view code can be switched in place. Keep stored properties,
/// conformances, function signatures and startup factories byte-for-token
/// stable across a plugin replacement.
struct SwiftLayoutGuard: Equatable {
    private let contract: [String]

    init(_ text: String) throws {
        let source = try ProjectSource(text, language: .swift)
        var header = [String]()
        var i = 0
        while i < source.tokens.count {
            if source[i] == "func" {
                guard i + 2 < source.tokens.count, source.tokens[i + 1].kind == .identifier ||
                    source.tokens[i + 1].kind == .symbol else { throw CLIError("incomplete Swift function") }
                let name = source[i + 1]
                if source[i + 2] == "{" { throw CLIError("missing parameter list for \(name)") }
                var next = i + 2
                var parameters = false
                while next < source.tokens.count {
                    if source[next] == "{" || source[next] == "}" || source[next] == ";" || source[next] == "func" { break }
                    if source[next] == "(" { parameters = true }
                    if let close = source.pairs[next], close > next { next = close }
                    next += 1
                }
                if parameters, source[next] == "{", let close = source.pairs[next] {
                    header += source.tokens[i...next].map(\.text)
                    let body = (next + 1)..<close
                    if Self.fixed(name: name, at: i, body: body, source: source) {
                        header += source.tokens[body].map(\.text)
                    }
                    header.append("}")
                    i = close + 1
                    continue
                }
            }
            header.append(source[i])
            i += 1
        }
        contract = header
    }

    private static func fixed(name: String, at i: Int, body: Range<Int>, source: ProjectSource) -> Bool {
        if ["main", "makePlugin", "runeHotCreatePlugin"].contains(name) { return true }
        var previous = i - 1
        while previous >= 0 {
            let token = source[previous]
            if [";", "}", "{", "func", "let", "var", "import"].contains(token) { break }
            if token == "@" && !["MainActor", "inline", "discardableResult", "Sendable", "available"].contains(source[previous + 1]) {
                return true
            }
            previous -= 1
        }
        let persistent: Set<String> = [
            "class", "struct", "actor", "enum", "extension", "protocol", "typealias", "func", "static", "macro",
        ]
        for index in body {
            if persistent.contains(source[index]) && source[index - 1] != "." { return true }
            if source[index] == "#" && !["file", "fileID", "filePath", "line", "column", "function"].contains(source[index + 1]) { return true }
        }
        return false
    }
}
