import Foundation

/// Inspect a manifest without evaluating arbitrary Swift code. Direct package
/// declarations and immutable literal aliases can be checked offline. The
/// executable and target names are also used to choose a development binary.
struct SwiftProjectManifest {
    struct Argument {
        let label: String?
        let range: Range<Int>
        let valueRange: Range<Int>
        let literal: String?
    }
    struct Call {
        let name: String
        let open: Int
        let close: Int
        let arguments: [Argument]

        subscript(_ label: String) -> String? { arguments.first { $0.label == label }?.literal }
    }
    struct Dependency {
        let call: Call
        let source: String?
        let path: String?
        let identity: String
        let revision: String?
        let requirement: Argument?
        let usesRune: Bool

        var upstream: Bool { source.map { GitRepository.upstream($0, .swift) } ?? false }
    }

    let source: ProjectSource
    let calls: [Call]
    let dependencies: [Dependency]
    var packageName: String? { calls.first { $0.name == "Package" }?["name"] }
    var binaries: [String] { calls.filter { $0.name == "executable" }.compactMap { $0["name"] } }
    var targets: [Call] { calls.filter { $0.name == "executableTarget" } }

    init(_ text: String) throws {
        let source = try ProjectSource(text, language: .swift)
        self.source = source
        var constants = [String: String]()
        var ambiguous = Set<String>()
        let declarationHeads: Set<String> = [
            "let", "var", "func", "typealias", "struct", "class", "enum", "actor",
            "if", "guard", "return", "import", "private", "public", "internal", "#", "@",
        ]
        for i in source.tokens.indices where source[i] == "let" && i + 2 < source.tokens.count {
            let name = source[i + 1]
            let value = source[i + 2] == ":" && source[i + 3] == "String" ? i + 5 : i + 3
            guard source[value - 1] == "=", value < source.tokens.count,
                  let literal = Self.literal(source[value]) else { ambiguous.insert(name); continue }
            // A leading literal in a concatenation, member call or multiline
            // expression is not the value of the declaration.
            let next = source[value + 1]
            if !next.isEmpty, ![";", ",", "}"].contains(next), !declarationHeads.contains(next) {
                ambiguous.insert(name)
                continue
            }
            if constants.updateValue(literal, forKey: name) != nil { ambiguous.insert(name) }
        }
        for key in ambiguous { constants.removeValue(forKey: key) }

        let wanted: Set<String> = ["Package", "package", "product", "target", "executable", "executableTarget", "testTarget"]
        var calls = [Call]()
        for i in source.tokens.indices where wanted.contains(source[i]) && source[i + 1] == "(" {
            guard source[i] == "Package" || source[i - 1] == ".", let end = source.pairs[i + 1] else { continue }
            var arguments = [Argument]()
            for part in source.split((i + 2)..<end) where !part.isEmpty {
                let first = part.lowerBound
                let label = source[first + 1] == ":" ? source[first] : nil
                let value = first + (label == nil ? 0 : 2)
                guard value < part.upperBound else { throw CLIError("missing argument value in .\(source[i])") }
                let literal = value + 1 == part.upperBound ? Self.literal(source[value]) ?? constants[source[value]] : nil
                arguments.append(.init(label: label, range: part, valueRange: value..<part.upperBound, literal: literal))
            }
            calls.append(.init(name: source[i], open: i + 1, close: end, arguments: arguments))
        }
        self.calls = calls
        let runeProducts: Set<String> = ["Rune", "RuneKit", "RuneHot", "RuneDynamicRuntime", "RuneCore", "RuneText", "RuneHeadless"]
        let imports = Set(calls.filter { $0.name == "product" && runeProducts.contains($0["name"] ?? "") }
            .compactMap { $0["package"]?.lowercased() })
        dependencies = calls.filter { $0.name == "package" }.map { call in
            let url = call["url"]
            let path = call["path"]
            let id = call["name"]?.lowercased() ?? Self.identity(url ?? path ?? "")
            let selector = call.arguments.first { argument in
                guard let label = argument.label else { return true }
                return ["revision", "branch", "from", "exact"].contains(label)
            }
            var rev = call["revision"]
            if let requirement = selector, requirement.label == nil {
                let i = requirement.valueRange.lowerBound
                if source[i] == ".", source[i + 1] == "revision", source[i + 2] == "(",
                   source[i + 4] == ")", i + 5 == requirement.valueRange.upperBound {
                    rev = Self.literal(source[i + 3]) ?? constants[source[i + 3]]
                }
            }
            let usesRune = imports.contains(id) || id == "swift-rune" || (url.map { GitRepository.upstream($0, .swift) } ?? false)
            return Dependency(call: call, source: url, path: path, identity: id, revision: rev,
                              requirement: selector, usesRune: usesRune)
        }
    }

    static func identity(_ location: String) -> String {
        let base = location.split { $0 == "/" || $0 == ":" || $0 == "\\" }.last.map(String.init)?.lowercased() ?? ""
        return base.hasSuffix(".git") ? String(base.dropLast(4)) : base
    }

    /// Parse single-line Swift literals, including source-control paths
    /// quoted with raw delimiters. Interpolations remain unevaluated.
    static func literal(_ token: String) -> String? {
        let bytes = Array(token.utf8)
        let hashes = bytes.prefix { $0 == 35 }.count
        guard bytes.count >= (hashes + 1) * 2, bytes[hashes] == 34, bytes[bytes.count - hashes - 1] == 34 else { return nil }
        var index = hashes + 1
        let end = bytes.count - hashes - 1
        if index + 1 < end && bytes[index] == 34 && bytes[index + 1] == 34 { return nil }
        var result = [UInt8]()
        while index < end {
            let c = bytes[index]
            index += 1
            if c != 92 || index + hashes >= end || !bytes[index..<(index + hashes)].allSatisfy({ $0 == 35 }) {
                result.append(c)
                continue
            }
            index += hashes
            let escaped = bytes[index]
            index += 1
            switch escaped {
            case 48: result.append(0)
            case 110: result.append(10)
            case 114: result.append(13)
            case 116: result.append(9)
            case 34, 39, 92: result.append(escaped)
            case 117:
                guard index < end, bytes[index] == 123,
                      let close = bytes[index..<end].firstIndex(of: 125),
                      let value = UInt32(String(decoding: bytes[(index + 1)..<close], as: UTF8.self), radix: 16),
                      let scalar = Unicode.Scalar(value) else { return nil }
                result += String(scalar).utf8
                index = close + 1
            default: return nil
            }
        }
        return String(decoding: result, as: UTF8.self)
    }

    func check(resolved: String?, pin: RunePin?) throws -> [String] {
        let rune = dependencies.filter(\.usesRune)
        guard !rune.isEmpty else { return ["no Rune dependency found in the manifest"] }
        let git = rune.filter { $0.path == nil }
        if git.isEmpty { return [] }
        var problems = [String]()
        for dep in git {
            if dep.source == nil { problems.append("Package.swift: \(dep.identity) has no literal Git URL") }
            if dep.revision == nil { problems.append("Package.swift: \(dep.identity) needs a pinned `revision`") }
        }
        if let first = git.first, git.dropFirst().contains(where: {
            $0.revision != first.revision || !GitRepository.same($0.source ?? "", first.source ?? "")
        }) {
            problems.append("Package.swift: Rune dependencies must use the same Git URL and revision")
        }
        if let pin { problems += pin.issues(for: Set(git.filter(\.upstream).compactMap(\.revision))) }
        if let resolved {
            let pins = try Self.resolvedPins(resolved)
            let matches = pins.filter { url, _ in git.contains { GitRepository.same(url, $0.source ?? "") } }
            if matches.isEmpty { problems.append("Package.resolved: no package from the Rune git URL; run `swift package resolve`") }
            let commits = Set(matches.map { $0.1 })
            if commits.count > 1 { problems.append("Package.resolved: Rune resolves to more than one commit") }
            let wanted = Set(git.compactMap(\.revision))
            for hash in commits.sorted() where !wanted.isEmpty && !wanted.contains(where: { RunePin.matches($0, commit: hash) }) {
                problems.append("Package.resolved: Rune is locked at \(hash), not the manifest's revision; run `swift package resolve`")
            }
        }
        return problems
    }

    static func resolvedPins(_ text: String) throws -> [(String, String)] {
        let data = try JSONSerialization.jsonObject(with: Data(text.utf8))
        let root = data as? [String: Any]
        let body = root?["object"] as? [String: Any] ?? root
        guard let pins = body?["pins"] as? [[String: Any]] else {
            throw CLIError("invalid Package.resolved: missing pins")
        }
        return pins.compactMap { record -> (String, String)? in
            guard let url = (record["location"] ?? record["repositoryURL"]) as? String,
                  let state = record["state"] as? [String: Any], let revision = state["revision"] as? String else { return nil }
            return (url, revision)
        }
    }
}
