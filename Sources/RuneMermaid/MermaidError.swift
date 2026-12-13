import Foundation

/// Why a Mermaid diagram source could not be parsed or laid out (`rune_mermaid::MermaidError`).
///
/// `RuneMermaid` is intentionally lenient: a diagram that draws at least one valid item still
/// succeeds even if individual unrecognized statements were skipped. A `MermaidError` is returned
/// only when nothing could be rendered.
public enum MermaidError: Error, Equatable, Hashable, Sendable, CustomStringConvertible, LocalizedError {
    /// The source contained no diagram content (only whitespace, comments, directives, or front
    /// matter).
    case empty
    /// The diagram header names an unsupported or misspelled diagram type (for example `kanban`).
    case unsupportedDiagram(header: String)
    /// The diagram exceeded a configured item, participant, member, or attribute limit.
    /// `kind` is `"items"`, `"participants"`, `"members"`, or `"attributes"`.
    case itemLimitExceeded(diagram: String, limit: Int, kind: String)
    /// Nested blocks (subgraphs, composite states, sequence frames, block groups, C4 boundaries,
    /// or mindmap indentation) exceeded the maximum nesting depth.
    case depthLimitExceeded(diagram: String, limit: Int)
    /// Layered graph layout exceeded its edge-routing complexity limit (too many long-span
    /// crossing edges).
    case layoutLimitExceeded(diagram: String)
    /// The diagram header was recognized, but no valid drawable items were parsed.
    case noItems(diagram: String, line: Int?, statement: String?)
    /// An unexpected internal failure occurred while laying out the diagram.
    case internalError
    /// The optional web parser has yet to load or could not be loaded.
    case moduleUnavailable

    public var description: String {
        switch self {
        case .empty:
            return "diagram source is empty"
        case let .unsupportedDiagram(header):
            return "unsupported diagram type `\(header)`"
        case let .itemLimitExceeded(diagram, limit, kind):
            return "\(diagram) diagram exceeds maximum of \(limit) \(kind)"
        case let .depthLimitExceeded(diagram, limit):
            return "\(diagram) diagram exceeds maximum nesting depth of \(limit)"
        case let .layoutLimitExceeded(diagram):
            return "\(diagram) diagram exceeds layout complexity limit"
        case let .noItems(diagram, .some(line), .some(stmt)):
            return "\(diagram) diagram has no valid items (first unrecognized statement at line \(line): `\(stmt)`)"
        case let .noItems(diagram, .none, .some(stmt)):
            return "\(diagram) diagram has no valid items (first unrecognized statement: `\(stmt)`)"
        case let .noItems(diagram, _, _):
            return "\(diagram) diagram has no valid items"
        case .moduleUnavailable:
            return "mermaid wasm module is not ready"
        case .internalError:
            return "internal layout error"
        }
    }

    public var errorDescription: String? { description }
}

#if !os(WASI) || !RUNE_BROWSER_ASSETS
/// A cleaned line of diagram source together with its original 1-based line number and leading
/// indentation (`error::SourceLine`).
struct SourceLine: Equatable, Sendable {
    let line: Int
    let indent: Int
    let text: String
}

/// Internal failure returned by an individual diagram parser before attaching the header keyword
/// (`error::ParseFail`).
enum ParseFail: Error, Equatable, Sendable {
    case itemLimit(limit: Int, kind: String)
    case depthLimit(Int)
    case noItems(firstUnrecognized: (Int, String)?)

    static func == (lhs: ParseFail, rhs: ParseFail) -> Bool {
        switch (lhs, rhs) {
        case let (.itemLimit(l1, k1), .itemLimit(l2, k2)):
            return l1 == l2 && k1 == k2
        case let (.depthLimit(d1), .depthLimit(d2)):
            return d1 == d2
        case let (.noItems(a), .noItems(b)):
            return a?.0 == b?.0 && a?.1 == b?.1
        default:
            return false
        }
    }

    func intoError(diagram: String) -> MermaidError {
        switch self {
        case let .itemLimit(limit, kind):
            return .itemLimitExceeded(diagram: diagram, limit: limit, kind: kind)
        case let .depthLimit(limit):
            return .depthLimitExceeded(diagram: diagram, limit: limit)
        case let .noItems(firstUnrecognized):
            if let (l, s) = firstUnrecognized {
                return .noItems(diagram: diagram, line: l, statement: s)
            }
            return .noItems(diagram: diagram, line: nil, statement: nil)
        }
    }
}

/// Records the first unrecognized statement encountered while leniently parsing a diagram
/// (`error::Skipped`).
struct Skipped: Sendable {
    private var first: (Int, String)? = nil

    mutating func record(line: Int, statement: String) {
        if first == nil {
            let trimmed = statement.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                first = (line, Self.truncateStatement(trimmed, maxScalars: 80))
            }
        }
    }

    func intoNoItems() -> ParseFail {
        .noItems(firstUnrecognized: first)
    }

    /// Truncate at 80 Unicode scalar values (matching Rust `.chars().take(80)`), appending `…` if truncated.
    private static func truncateStatement(_ s: String, maxScalars: Int) -> String {
        var count = 0
        var idx = s.unicodeScalars.startIndex
        while idx < s.unicodeScalars.endIndex && count < maxScalars {
            idx = s.unicodeScalars.index(after: idx)
            count += 1
        }
        if idx < s.unicodeScalars.endIndex {
            return String(s.unicodeScalars[..<idx]) + "…"
        }
        return s
    }
}

/// Saturating `a * b` helper matching Rust `usize::saturating_mul`.
@inline(__always)
func saturatingMul(_ a: Int, _ b: Int) -> Int {
    let (res, overflow) = a.multipliedReportingOverflow(by: b)
    return overflow ? Int.max : res
}
#endif
