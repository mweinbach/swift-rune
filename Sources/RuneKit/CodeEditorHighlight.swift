import Foundation
import Rune

// Cached per-revision syntax highlighting for `CodeEditor`: supports both the built-in
// `RuneHighlights` lexers (via `SyntaxHighlighter`) and custom `(String) -> [RichSpan]` span
// highlighters (`crates/rune-kit/src/code_editor/highlight.rs`, upstream `9c9667f5c`).

/// A custom span highlighter callback returning `RichSpan` byte ranges for a buffer
/// (`code_editor::HighlightSpanFn`).
public typealias HighlightSpanFn = (String) -> [RichSpan]

extension CodeEditorHighlight {
    /// Maximum bytes retained in the resolved-span cache beyond the last two commits.
    static let spanCacheBytes: Int = 2 << 20
}

/// Where `CodeEditor` gets its syntax spans (`highlight.rs::HighlightSource`).
internal enum CodeEditorHighlightSource {
    /// Built-in `RuneHighlights` or a custom `SyntaxHighlighter`.
    case syntax(SyntaxHighlighter)
    /// A generic user callback producing `RichSpan` directly.
    case spans(f: HighlightSpanFn, id: String)

    /// `HighlightSource::custom_spans`: identity is the authoring call site (Rust uses the
    /// closure's `TypeId`, which is likewise unique per closure literal).
    static func customSpans(_ f: @escaping HighlightSpanFn, site: String) -> CodeEditorHighlightSource {
        .spans(f: f, id: "spans:\(site)")
    }

    func withKey(_ key: String) -> CodeEditorHighlightSource {
        switch self {
        case .syntax(let h):
            return .syntax(h.key(key))
        case .spans(let f, let id):
            return .spans(f: f, id: "\(id)|key:\(key.utf8.count):\(key)")
        }
    }
}

internal enum CodeEditorHighlight {
    struct SpanKey: Hashable, Sendable {
        var kind: UInt8
        var id: String
        var lang: String?
        var theme: SyntaxTheme?
        var src: String
    }

    private final class RestFlag: @unchecked Sendable {
        var registered = false
    }

    private static var cache: BudgetCache<SpanKey, [RichSpan]> {
        let flag = runeExecutionLocal(forKey: "rune.kit.codeEditor.spanRestRegistered", create: RestFlag.init)
        if !flag.registered {
            flag.registered = true
            RuntimeRestHooks.register {
                CodeEditorHighlight.cache.rest()
            }
        }
        return runeExecutionLocal(forKey: "rune.kit.codeEditor.spanCache", create: {
            BudgetCache<SpanKey, [RichSpan]>(limitBytes: spanCacheBytes)
        })
    }

    /// Resolves syntax spans for `code`, cached per highlighter identity, language, theme, and
    /// buffer contents so caret moves, scrolling, and unrelated view rebuilds skip re-highlighting.
    static func resolveSpans(
        _ source: CodeEditorHighlightSource?,
        _ lang: String?,
        _ theme: SyntaxTheme,
        _ code: String
    ) -> [RichSpan] {
        if code.isEmpty {
            return []
        }
        switch source {
        case nil:
            guard let lang, !lang.trimmingCharacters(in: .whitespaces).isEmpty else {
                return []
            }
            return cachedSyntaxSpans(.builtin, lang, theme, code)
        case .syntax(let h):
            if h.isBuiltin && (lang?.trimmingCharacters(in: .whitespaces).isEmpty ?? true) {
                return []
            }
            return cachedSyntaxSpans(h, lang, theme, code)
        case .spans(let f, let id):
            return cachedCustomSpans(id, f, code)
        }
    }

    private static func cachedSyntaxSpans(
        _ highlighter: SyntaxHighlighter,
        _ lang: String?,
        _ theme: SyntaxTheme,
        _ code: String
    ) -> [RichSpan] {
        let key = SpanKey(kind: 0, id: "\(highlighter.isBuiltin):\(highlighter.id)", lang: lang, theme: theme, src: code)
        let cache = Self.cache
        if let hit = cache.get(key) {
            return hit
        }
        let highlights = highlighter.highlight(language: lang, code: code)
        let spans = theme.spans(highlights, offset: 0)
        let bytes = code.utf8.count + spans.count * MemoryLayout<RichSpan>.stride + 96
        cache.insert(key, value: spans, bytes: bytes)
        return spans
    }

    private static func cachedCustomSpans(_ id: String, _ f: HighlightSpanFn, _ code: String) -> [RichSpan] {
        let key = SpanKey(kind: 1, id: id, lang: nil, theme: nil, src: code)
        let cache = Self.cache
        if let hit = cache.get(key) {
            return hit
        }
        let utf8 = code.utf8
        let total = utf8.count
        var raw = f(code)
        raw.removeAll { s in
            let a = s.byteRange.lowerBound
            let b = s.byteRange.upperBound
            guard a < b, b <= total else { return true }
            let ai = utf8.index(utf8.startIndex, offsetBy: a)
            let bi = utf8.index(utf8.startIndex, offsetBy: b)
            return ai.samePosition(in: code.unicodeScalars) == nil || bi.samePosition(in: code.unicodeScalars) == nil
        }
        // Stable sort by start (Rust `sort_by_key` is stable).
        let spans = raw.enumerated()
            .sorted { $0.element.byteRange.lowerBound != $1.element.byteRange.lowerBound
                ? $0.element.byteRange.lowerBound < $1.element.byteRange.lowerBound
                : $0.offset < $1.offset }
            .map(\.element)
        let bytes = total + spans.count * MemoryLayout<RichSpan>.stride + 96
        cache.insert(key, value: spans, bytes: bytes)
        return spans
    }
}
