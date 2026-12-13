import Foundation

/// Conservative edit guard for Rust projects. Reload ordinary function
/// bodies but retain all layout declarations, signatures, startup code,
/// persistent macros and constants that can affect any such item.
struct RustLayoutGuard {
    enum Outcome: Equatable {
        case compatible
        case restartNeeded
        case syntaxError(String)
    }
    struct Contract: Equatable {
        let declarations: [String]
        let localItems: [[String]]
    }

    private struct Dependency {
        let name: String
        let mode: RustConstant.Mode
        let references: Set<String>
    }
    private struct Substitution {
        let range: Range<Int>
        let normalized: [String]
        let unlessPinned: String?
    }
    private struct Body {
        var pinned = Set<String>()
        var dependencies = [Dependency]()
        var items = [(name: String?, range: Range<Int>)]()
    }
    private let parser: RustItems
    private let crateContext: Bool
    private let externalModule: Bool
    private var source: ProjectSource { parser.source }
    private var pinned = Set<String>()
    private var dependencies = [Dependency]()
    private var substitutions = [Substitution]()
    private var localItems = [[String]]()

    init(_ text: String, crateContext: Bool = false) throws {
        let source = try ProjectSource(text, language: .cargo)
        self.parser = RustItems(source: source)
        self.crateContext = crateContext
        externalModule = source.tokens.indices.contains { source[$0] == "mod" && source[$0 + 2] == ";" }
        try visitItems(0..<source.tokens.count, inImpl: false, depth: 0)
    }

    private mutating func visitItems(_ range: Range<Int>, inImpl: Bool, depth: Int) throws {
        guard depth < 128 else { throw parser.error(range.lowerBound, "nested modules are too deep") }
        var index = range.lowerBound
        while index < range.upperBound {
            guard let item = try parser.item(index, limit: range.upperBound, local: false) else {
                throw parser.error(index, "missing item")
            }
            index = item.range.upperBound
            switch item.kind {
            case "fn":
                guard let block = item.body, item.inert, !item.fixedFunction, inImpl || item.name != "main" else {
                    pinned.formUnion(parser.identifiers(item.range))
                    continue
                }
                pinned.formUnion(parser.identifiers(item.header))
                var body = Body()
                try visitBody(block, analysis: &body, depth: depth + 1)
                Self.propagate(&body.pinned, body.dependencies)
                pinned.formUnion(body.pinned)
                for member in body.items {
                    if let name = member.name, !body.pinned.contains(name) { continue }
                    localItems.append(parser.text(member.range))
                }
                substitutions.append(.init(range: block, normalized: [], unlessPinned: nil))
            case "mod" where item.inert:
                if let block = item.body { try visitItems(block, inImpl: false, depth: depth + 1) }
            case "impl" where item.inert && !item.traitImpl:
                pinned.formUnion(parser.identifiers(item.header))
                if let block = item.body { try visitItems(block, inImpl: true, depth: depth + 1) }
            case "use":
                // A renamed import must pin the original binding, even if
                // the only cross-file references use the alias.
                for i in item.range where source[i] == "as" && i > item.range.lowerBound {
                    pinned.insert(source[i - 1])
                }
            case "const":
                if let binding = constant(item, local: false), let value = item.initializer, let type = item.type {
                    pinned.formUnion(parser.identifiers(type))
                    dependencies.append(binding)
                    let replacement: [String]
                    switch binding.mode {
                    case .fixed: continue
                    case .value: replacement = ["@value"]
                    case .literals(let leaves): replacement = leaves
                    }
                    substitutions.append(.init(range: value, normalized: replacement, unlessPinned: binding.name))
                } else { pinned.formUnion(parser.identifiers(item.range)) }
            default:
                pinned.formUnion(parser.identifiers(item.range))
            }
        }
    }

    private func constant(_ item: RustItem, local: Bool) -> Dependency? {
        guard let type = item.type, let value = item.initializer, item.inert, item.name != "_" else { return nil }
        let mode = RustConstant(source: source).mode(
            type: type, value: value, escapes: !local && (item.visible || externalModule),
            crateContext: local || crateContext)
        return Dependency(name: item.name, mode: mode, references: parser.identifiers(value))
    }

    private func visitBody(_ range: Range<Int>, analysis: inout Body, depth: Int) throws {
        guard depth < 128 else { throw parser.error(range.lowerBound, "nested expressions are too deep") }
        var i = range.lowerBound
        while i < range.upperBound {
            if let call = parser.macro(i, limit: range.upperBound) {
                if call.safe {
                    try visitBody(call.body, analysis: &analysis, depth: depth + 1)
                } else {
                    analysis.items.append((nil, call.range))
                    analysis.pinned.formUnion(parser.identifiers(call.range))
                }
                i = call.range.upperBound
                continue
            }
            if let item = try parser.item(i, limit: range.upperBound, local: true) {
                if item.kind == "const", let binding = constant(item, local: true), let type = item.type {
                    analysis.pinned.formUnion(parser.identifiers(type))
                    analysis.dependencies.append(binding)
                    analysis.items.append((binding.mode.eligible ? binding.name : nil, item.range))
                } else {
                    analysis.pinned.formUnion(parser.identifiers(item.range))
                    analysis.items.append((nil, item.range))
                }
                i = item.range.upperBound
                continue
            }
            if source[i] == "let" && ["=", ";", ":"].contains(source[i + 1]) {
                throw parser.error(i, "expected a binding after let")
            }
            if source[i] == "=" && (i + 1 == range.upperBound || source[i + 1] == ";") {
                throw parser.error(i, "expected an expression after =")
            }
            if let end = source.pairs[i], end > i, end < range.upperBound {
                try visitBody((i + 1)..<end, analysis: &analysis, depth: depth + 1)
                i = end
            }
            i += 1
        }
    }

    /// Propagate references through chains of constants, including ones
    /// split over modules. Each reachable name is visited at most once.
    private static func propagate(_ pinned: inout Set<String>, _ dependencies: [Dependency]) {
        var edges = [String: Set<String>]()
        for dependency in dependencies {
            if !dependency.mode.eligible {
                pinned.formUnion(dependency.references)
            } else {
                edges[dependency.name, default: []].formUnion(dependency.references)
            }
        }
        var pending = Array(pinned)
        while let name = pending.popLast() {
            if let children = edges[name] {
                for child in children where pinned.insert(child).inserted { pending.append(child) }
            }
        }
    }

    static func pinnedNames<S: Sequence>(in siblings: S) -> Set<String> where S.Element == RustLayoutGuard {
        var pinned = Set<String>(), constants = [Dependency]()
        for sibling in siblings {
            pinned.formUnion(sibling.pinned)
            constants += sibling.dependencies
        }
        propagate(&pinned, constants)
        return pinned
    }

    func contract(pinnedElsewhere: Set<String> = []) -> Contract {
        var names = pinned.union(pinnedElsewhere)
        Self.propagate(&names, dependencies)
        var result = [String](), start = 0
        for edit in substitutions {
            if let name = edit.unlessPinned, names.contains(name) { continue }
            result += parser.text(start..<edit.range.lowerBound)
            result += edit.normalized
            start = edit.range.upperBound
        }
        result += parser.text(start..<source.tokens.count)
        return Contract(declarations: result, localItems: localItems)
    }

    static func check(_ before: String, _ after: String, siblings: [String]? = nil) -> Outcome {
        let context = siblings.flatMap { sources in
            try? sources.map { try Self($0, crateContext: true) }
        }
        let pinned = Self.pinnedNames(in: context ?? [])
        do {
            let a = try Self(before, crateContext: context != nil)
            let b = try Self(after, crateContext: context != nil)
            return a.contract(pinnedElsewhere: pinned) == b.contract(pinnedElsewhere: pinned) ? .compatible : .restartNeeded
        } catch { return .syntaxError(error.localizedDescription) }
    }
}
