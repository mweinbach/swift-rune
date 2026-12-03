import Foundation

// El / Runtime / Tx / App surfaces for per-span font family and OpenType features and per-script
// fallback fonts (upstream `2bc25b066`, #3228: `el/text/spans.rs`, `runtime/font_families.rs`,
// `runtime/api/settings.rs`, `el/tx/appearance.rs`, `app/options.rs`).

// MARK: - El (`el/text/spans.rs`)

public extension El {
    /// Overrides the font family over UTF-8 byte `range` of a `text` or `rich` element
    /// (`El::span_family`). Named families not registered via `addFont` load lazily from the system
    /// on first use, just as `FontFamily.custom` on an element does. Ignored on `textInput` fields.
    func spanFamily(_ range: Range<Int>, _ family: SpanFamily) -> El {
        spanStyle(SpanStyle(range).family(family))
    }

    /// Overrides the font family over multiple UTF-8 byte ranges (`El::span_families`).
    func spanFamilies(_ families: [(Range<Int>, SpanFamily)]) -> El {
        spanStyles(families.map { SpanStyle($0.0).family($0.1) })
    }

    /// Adds or overrides one OpenType feature (for example `("tnum", 1)` or `("smcp", 1)`) over UTF-8
    /// byte `range` on top of the element's features (`El::span_feature`).
    func spanFeature(_ range: Range<Int>, _ tag: String, _ value: UInt16 = 1) -> El {
        spanStyle(SpanStyle(range).feature(tag, value))
    }

    /// Adds or overrides OpenType features over UTF-8 byte `range` on top of the element's features
    /// (`El::span_features`).
    func spanFeatures(_ range: Range<Int>, _ features: [FontFeature]) -> El {
        spanStyle(SpanStyle(range).features(features))
    }

    /// Parses a CSS `font-feature-settings` string (for example `"'tnum' 1, 'smcp' 1"`) and layers
    /// its features over UTF-8 byte `range` (`El::span_features_css`).
    func spanFeaturesCSS(_ range: Range<Int>, _ css: String) -> El {
        spanStyle(SpanStyle(range).featuresCSS(css))
    }

    /// Attaches a per-range `SpanStyle` (font family and/or OpenType features) to a `text` or `rich`
    /// element (`El::span_style`). Ignored on `textInput`.
    func spanStyle(_ style: SpanStyle) -> El {
        spanStyles([style])
    }

    /// Attaches multiple per-range `SpanStyle` overrides (`El::span_styles`). Styles without an
    /// effect, empty after clamping to the text, or not on char boundaries are dropped.
    func spanStyles(_ styles: [SpanStyle]) -> El {
        guard !hasEditAccess, plainText != nil || richSpans != nil || liveText != nil, !styles.isEmpty else {
            return self
        }
        let kept = SpanStyle.sanitize(styles, in: authoredTextForNoWrap)
        guard !kept.isEmpty else { return self }
        var copy = self
        copy.textStyle.spanStyles.append(contentsOf: kept)
        return copy
    }

    /// Layers OpenType features (for example `[FontFeature("tnum"), FontFeature("zero")]`) onto this
    /// text element's `TextStyle.features` (`El::font_features`).
    func fontFeatures(_ features: [FontFeature]) -> El {
        guard !features.isEmpty, plainText != nil || richSpans != nil || liveText != nil || hasEditAccess else {
            return self
        }
        var copy = self
        copy.textStyle = copy.textStyle.fontFeatures(features)
        return copy
    }
}

// MARK: - Runtime (`runtime/font_families.rs`, `runtime/api/settings.rs`)

public extension Runtime {
    /// Sets or clears a per-script fallback font family across every runtime
    /// (`Runtime::set_script_fallback`), relaying out text.
    func setScriptFallback(_ script: ScriptTag, family: String?) {
        if ScriptFontsRegistry.choose(script, family: family) {
            textSystem.followScriptFonts()
            invalidateFontFamilyLayout(at: currentTime)
        }
    }

    /// Replaces the entire per-script fallback font map across every runtime
    /// (`Runtime::set_script_fallbacks`; pass no entries to clear).
    func setScriptFallbacks(_ entries: [(ScriptTag, String)]) {
        if ScriptFontsRegistry.choose(buildScriptMap(entries)) {
            textSystem.followScriptFonts()
            invalidateFontFamilyLayout(at: currentTime)
        }
    }

    /// Registered fallback family names for ISO 15924 `script` (empty when none;
    /// `Runtime::script_fallback`).
    func scriptFallback(_ script: ScriptTag) -> [String] {
        textSystem.scriptFallback(script)
    }
}

extension Runtime {
    /// Applies a commit's queued `Tx.setScriptFallback(s)` (`frame/latch.rs`, upstream `2bc25b066`).
    func applyTxScriptFallbacks(_ tx: Tx) {
        var changed = false
        if let map = tx.runtimeActions[Tx.scriptFallbacksKey] as? ScriptFallbackMap {
            changed = ScriptFontsRegistry.choose(map) || changed
        }
        if let updates = tx.runtimeActions[Tx.scriptFallbackUpdatesKey] as? [(ScriptTag, String?)] {
            for (tag, family) in updates {
                changed = ScriptFontsRegistry.choose(tag, family: family) || changed
            }
        }
        if changed {
            textSystem.followScriptFonts()
            invalidateFontFamilyLayout(at: currentTime)
        }
    }
}

// MARK: - Tx (`el/tx/appearance.rs`)

public extension Tx {
    internal static let scriptFallbacksKey = "scriptFallbacks"
    internal static let scriptFallbackUpdatesKey = "scriptFallbackUpdates"

    /// Queues setting or clearing (`nil`/empty) a per-script fallback font family (or
    /// comma-separated CSS family list) for ISO 15924 `script` across every window
    /// (`Tx::set_script_fallback`).
    mutating func setScriptFallback(_ script: ScriptTag, family: String?) {
        let normalized = family.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
        var updates = runtimeActions[Tx.scriptFallbackUpdatesKey] as? [(ScriptTag, String?)] ?? []
        updates.append((script, normalized))
        runtimeActions[Tx.scriptFallbackUpdatesKey] = updates
    }

    /// Queues replacing the entire per-script fallback font map (`Tx::set_script_fallbacks`; pass no
    /// entries to clear all per-script fallbacks).
    mutating func setScriptFallbacks(_ entries: [(ScriptTag, String)]) {
        runtimeActions[Tx.scriptFallbackUpdatesKey] = nil
        runtimeActions[Tx.scriptFallbacksKey] = buildScriptMap(entries)
    }

    /// The per-script fallback map queued by `setScriptFallbacks`, if any.
    var queuedScriptFallbacks: ScriptFallbackMap? {
        runtimeActions[Tx.scriptFallbacksKey] as? ScriptFallbackMap
    }

    /// The single-script fallback updates queued by `setScriptFallback`, in order.
    var queuedScriptFallbackUpdates: [(ScriptTag, String?)] {
        runtimeActions[Tx.scriptFallbackUpdatesKey] as? [(ScriptTag, String?)] ?? []
    }
}

// MARK: - App (`app/options.rs`)

public extension App {
    /// Registers a per-script fallback font family (or comma-separated CSS family list) for ISO
    /// 15924 `script` such as `"Hebr"`, `"Arab"`, `"Deva"`, `"Hani"`, `"Grek"`, or `"Zmth"`
    /// (`AppOptions::script_fallback`).
    ///
    /// Registered families are tried after a run's own families and before OS system fallbacks, so
    /// Latin/body text stays on the primary font. Repeated calls for the same script append
    /// deduplicated families in order. The mapping is process-wide (`ScriptFontsRegistry`).
    func scriptFallback(_ script: ScriptTag, _ family: String) -> App<State> {
        let names = parseScriptFamilies(family)
        guard !names.isEmpty else { return self }
        var map = ScriptFontsRegistry.snapshot().map
        var slot = map[script] ?? []
        for n in names where !slot.contains(n) { slot.append(n) }
        map[script] = slot
        ScriptFontsRegistry.choose(map)
        return self
    }

    /// Registers multiple `(script, family)` fallback entries (`AppOptions::script_fallbacks`).
    func scriptFallbacks(_ entries: [(ScriptTag, String)]) -> App<State> {
        var app = self
        for (script, family) in entries { app = app.scriptFallback(script, family) }
        return app
    }
}
