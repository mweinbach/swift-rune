#if !RuneKitCoreOnly || RuneKitCodeEditor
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
    static let spanCacheBytes: Int = 1 << 20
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
        var id: KitSourceKey
        var lang: KitSourceKey?
        var theme: SyntaxTheme?
        var src: KitSourceKey
        var generation: UInt64 = 0
    }

    private struct Entry: Sendable {
        let source: SyntaxSharedSource
        let spans: [RichSpan]
    }

    private final class RestFlag: @unchecked Sendable {
        var registered = false
    }

    private static var cache: BudgetCache<SpanKey, Entry> {
        let flag = runeExecutionLocal(forKey: "rune.kit.codeEditor.spanRestRegistered", create: RestFlag.init)
        if !flag.registered {
            flag.registered = true
            RuntimeTrimHooks.register { CodeEditorHighlight.cache.trimUnused() }
            registerThreadRestHook {
                CodeEditorHighlight.cache.rest()
            }
        }
        return runeExecutionLocal(forKey: "rune.kit.codeEditor.spanCache", create: {
            BudgetCache<SpanKey, Entry>(limitBytes: spanCacheBytes, gauge: Syntax.memoryGauge)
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
            guard let lang, Syntax.known(lang) else {
                return []
            }
            return cachedSyntaxSpans(.builtin, lang, theme, code)
        case .syntax(let h):
            if h.isBuiltin && lang.map(Syntax.known) != true {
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
        let prefix = Syntax.limitedSource(code)
        guard !prefix.isEmpty else { return [] }
        let key = syntaxKey(highlighter, lang, theme, prefix)
        if let hit = cache.get(key) { return hit.spans }
        let (source, highlights, provisional) = highlighter.highlightWithSourceChecked(language: lang, code: prefix)
        let spans = theme.spans(highlights, offset: 0)
        return provisional ? spans : store(key, source, spans)
    }

    private static func syntaxKey(
        _ highlighter: SyntaxHighlighter, _ lang: String?, _ theme: SyntaxTheme, _ code: String
    ) -> SpanKey {
        SpanKey(kind: 0, id: KitSourceKey("\(highlighter.isBuiltin):\(highlighter.id)"),
                lang: lang.map(KitSourceKey.init), theme: theme, src: KitSourceKey(code),
                generation: Syntax.webModuleGeneration())
    }

    /// Store the lexer's exact source buffer, even when this request came from
    /// an equal but separately allocated String. Each cache budgets that buffer.
    /// Its SyntaxSharedSource is the only owner of its telemetry lease.
    private static func store(
        _ key: SpanKey, _ source: SyntaxSharedSource, _ spans: [RichSpan]
    ) -> [RichSpan] {
        var sharedKey = key
        sharedKey.src = source.key
        let bytes = spans.count * MemoryLayout<RichSpan>.stride + (key.lang?.source.utf8.count ?? 0) + 96
        cache.insertWithWeights(sharedKey, value: Entry(source: source, spans: spans),
                                bytes: source.source.utf8.count + bytes, gaugeBytes: bytes)
        return spans
    }

    static func cachedSyntaxSource(
        _ highlighter: SyntaxHighlighter, _ lang: String?, _ theme: SyntaxTheme, _ code: String
    ) -> SyntaxSharedSource? {
        cache.peek(syntaxKey(highlighter, lang, theme, Syntax.limitedSource(code)))?.source
    }

    static func restSpanCache() { cache.rest() }
    static var spanCacheStats: (count: Int, bytes: Int, payload: Int, leased: Int) {
        (cache.count, cache.bytes, cache.gaugePayloadBytes, cache.gaugeBytes)
    }

    private static func cachedCustomSpans(_ id: String, _ f: HighlightSpanFn, _ code: String) -> [RichSpan] {
        let key = SpanKey(kind: 1, id: KitSourceKey(id), lang: nil, theme: nil, src: KitSourceKey(code))
        if let hit = cache.get(key) { return hit.spans }
        let utf8 = code.utf8
        let total = utf8.count
        var raw = f(code)
        raw.removeAll { s in
            let a = s.byteRange.lowerBound
            let b = s.byteRange.upperBound
            guard a >= 0, a < b, b <= total else { return true }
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
        return store(key, SyntaxSharedSource(key.src), spans)
    }
}
#endif
