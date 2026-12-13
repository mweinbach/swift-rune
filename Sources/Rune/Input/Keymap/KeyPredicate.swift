// crates/rune/src/input/keymap/predicate.rs
import Foundation

/// Tags and values contributed by one focus scope. A child may explicitly
/// unset an inherited tag without affecting its siblings.
public struct KeyContext: Hashable, Sendable {
    private struct Entry<Value: Hashable & Sendable>: Hashable, Sendable {
        let name: String
        var value: Value
    }

    private var flags: [Entry<Bool>] = []
    private var fields: [Entry<String>] = []

    public init() {}

    public var isEmpty: Bool { flags.isEmpty && fields.isEmpty }
    public var tags: [String] { flags.compactMap { $0.value ? $0.name : nil } }
    public var values: [(String, String)] { fields.map { ($0.name, $0.value) } }

    public func withTag(_ tag: String) -> Self {
        var copy = self
        copy.insertTag(tag)
        return copy
    }

    public func withUnsetTag(_ tag: String) -> Self {
        var copy = self
        copy.unsetTag(tag)
        return copy
    }

    public func withKV(_ key: String, _ value: String) -> Self {
        var copy = self
        copy.insertKV(key, value)
        return copy
    }

    public mutating func insertTag(_ tag: String) { Self.put(tag, true, into: &flags) }
    public mutating func unsetTag(_ tag: String) { Self.put(tag, false, into: &flags) }
    public mutating func insertKV(_ key: String, _ value: String) { Self.put(key, value, into: &fields) }

    private static func put<V>(_ key: String, _ value: V, into entries: inout [Entry<V>]) {
        let name = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        if let index = entries.firstIndex(where: { $0.name == name }) { entries[index].value = value }
        else { entries.append(Entry(name: name, value: value)) }
    }

    public mutating func merge(from other: Self) {
        for tag in other.flags { Self.put(tag.name, tag.value, into: &flags) }
        for field in other.fields { insertKV(field.name, field.value) }
    }

    /// The first occurrence of each name wins, including explicit tag removals.
    public static func resolve<S: Sequence>(_ innermostToRoot: S) -> Self where S.Element == Self {
        var result = Self()
        for context in innermostToRoot {
            for tag in context.flags where !result.flags.contains(where: { $0.name == tag.name }) {
                result.flags.append(tag)
            }
            for field in context.fields where !result.fields.contains(where: { $0.name == field.name }) {
                result.fields.append(field)
            }
        }
        result.flags.removeAll { !$0.value }
        return result
    }

    public func hasTag(_ name: String) -> Bool { flag(name) == true }
    public func get(_ key: String) -> String? { fields.first { $0.name == key }?.value }
    public func matches(_ predicate: KeyPredicate) -> Bool { predicate.matches(self) }
    func defines(_ name: String) -> Bool { flag(name) != nil || get(name) != nil }

    private func flag(_ name: String) -> Bool? { flags.first { $0.name == name }?.value }

    fileprivate func truthy(_ name: String) -> Bool {
        if let flag = flag(name) { return flag }
        guard let value = get(name) else { return false }
        return !value.isEmpty && value != "false"
    }
}

/// A parsed `when` rule. Comparisons are case-sensitive. Negation binds
/// tighter than conjunction, which binds tighter than disjunction.
public struct KeyPredicate: Hashable, Sendable, CustomStringConvertible {
    private let expression: Expression
    private let names: [String]

    private init(_ expression: Expression) {
        self.expression = expression
        var names: [String] = []
        expression.collectNames(into: &names)
        self.names = names
    }

    public init(_ spec: String) {
        do { self = try Self.parse(spec) }
        catch { preconditionFailure(String(describing: error)) }
    }

    public static func parse(_ input: String) throws -> Self {
        var parser = Parser(input: input, rest: input[...])
        let expression = try parser.disjunction(depth: 0)
        parser.skipSpace()
        guard parser.rest.isEmpty else { throw parser.error("unexpected trailing tokens") }
        return Self(expression)
    }

    public func matches(_ context: KeyContext) -> Bool { expression.evaluate(context) }
    public var description: String { expression.format() }
    var specificity: Int { names.count }

    func deepestSetterDepth(_ rootToLeaf: [KeyContext]) -> Int? {
        rootToLeaf.lastIndex { context in names.contains(where: context.defines) }
    }

    // Keep flat chains flat. Long configuration strings must not turn a row
    // of '&&' into thousands of recursive calls during evaluation or release.
    private enum Expression: Hashable, Sendable {
        case boolean(Bool)
        case identifier(String)
        case compare(String, String, equal: Bool)
        indirect case not(Expression)
        case all([Expression])
        case any([Expression])

        func evaluate(_ context: KeyContext) -> Bool {
            switch self {
            case .boolean(let value): value
            case .identifier(let name): context.truthy(name)
            case .compare(let key, let value, let equal): (context.get(key) == value) == equal
            case .not(let child): !child.evaluate(context)
            case .all(let children): children.allSatisfy { $0.evaluate(context) }
            case .any(let children): children.contains { $0.evaluate(context) }
            }
        }

        func collectNames(into names: inout [String]) {
            switch self {
            case .boolean: break
            case .identifier(let key), .compare(let key, _, _): names.append(key)
            case .not(let child): child.collectNames(into: &names)
            case .all(let children), .any(let children):
                for child in children { child.collectNames(into: &names) }
            }
        }

        func format(_ parent: Int = 0) -> String {
            switch self {
            case .boolean(let b): return String(b)
            case .identifier(let name): return name
            case .compare(let name, let text, let equal):
                let op = equal ? " == " : " != "
                if !text.isEmpty && text.allSatisfy(isIdentifierCharacter) { return name + op + text }
                let escaped = text.replacingOccurrences(of: "\\", with: "\\\\")
                    .replacingOccurrences(of: "\"", with: "\\\"")
                return name + op + "\"" + escaped + "\""
            case .not(let child): return "!" + child.format(3)
            case .all(let children):
                let body = children.map { $0.format(2) }.joined(separator: " && ")
                return parent > 2 ? "(" + body + ")" : body
            case .any(let children):
                let body = children.map { $0.format(1) }.joined(separator: " || ")
                return parent > 1 ? "(" + body + ")" : body
            }
        }
    }

    private static func isIdentifierCharacter(_ c: Character) -> Bool {
        c.isLetter || c.isNumber || "_-.:/".contains(c)
    }

    private struct Parser {
        let input: String
        var rest: Substring

        func error(_ detail: String) -> KeymapError { KeymapError("predicate", input, detail) }
        mutating func skipSpace() { rest = rest.drop(while: \.isWhitespace) }

        mutating func consume(_ token: String) -> Bool {
            skipSpace()
            guard rest.hasPrefix(token) else { return false }
            rest.removeFirst(token.count)
            return true
        }

        mutating func disjunction(depth: Int) throws -> Expression {
            var terms = [try conjunction(depth: depth)]
            while consume("||") { terms.append(try conjunction(depth: depth)) }
            return terms.count == 1 ? terms[0] : .any(terms)
        }

        mutating func conjunction(depth: Int) throws -> Expression {
            var terms = [try unary(depth: depth)]
            while consume("&&") { terms.append(try unary(depth: depth)) }
            return terms.count == 1 ? terms[0] : .all(terms)
        }

        mutating func unary(depth: Int) throws -> Expression {
            guard depth <= 64 else { throw error("predicate nesting too deep") }
            skipSpace()
            if !rest.hasPrefix("!=") && consume("!") { return .not(try unary(depth: depth + 1)) }
            if consume("(") {
                let inner = try disjunction(depth: depth + 1)
                guard consume(")") else { throw error("missing closing ')'") }
                return inner
            }
            let name = try identifier()
            if consume("==") { return .compare(name, try value(), equal: true) }
            if consume("!=") { return .compare(name, try value(), equal: false) }
            if let value = Bool(name) { return .boolean(value) }
            return .identifier(name)
        }

        mutating func identifier() throws -> String {
            skipSpace()
            let token = rest.prefix(while: isIdentifierCharacter)
            guard !token.isEmpty else { throw error("expected identifier") }
            rest = rest[token.endIndex...]
            return String(token)
        }

        mutating func value() throws -> String {
            skipSpace()
            guard let quote = rest.first else { throw error("expected value") }
            guard quote == "\"" || quote == "'" else { return try identifier() }
            rest.removeFirst()
            var result = ""
            while let c = rest.popFirst() {
                if c == quote { return result }
                if c == "\\" {
                    guard let escaped = rest.popFirst() else { break }
                    result.append(escaped)
                } else {
                    result.append(c)
                }
            }
            throw error("unterminated quoted string")
        }
    }
}
