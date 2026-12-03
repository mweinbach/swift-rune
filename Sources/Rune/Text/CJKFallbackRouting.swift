import Foundation

// CJK fallback routing for inline mono spans and canonical script fallback cache keys
// (upstream e568b224b `fonts/system_fonts.rs` + `coverage.rs`, 75cb4df28 `coverage.rs` +
// `language.rs`). CoreText, Pango and DirectWrite run their own cascades in Swift, so this file
// ports the family bookkeeping as pure, generic logic the platform fallbacks consult.

extension SystemFontFallbackRules {
    /// Probe characters whose glyphs mark a face as CJK-capable (`family_covers_cjk`).
    public static let cjkProbeScalars: [Unicode.Scalar] = ["\u{4E00}", "\u{7684}", "\u{3042}", "\u{AC00}", "\u{3105}"]

    /// Whether a face covers CJK (`system_fonts.rs::family_covers_cjk`): any probe character maps
    /// to a non-zero glyph, else any mapped codepoint is CJK (`isCJK`).
    public static func familyCoversCJK(
        covers: (Unicode.Scalar) -> Bool,
        mappedScalars: () -> [Unicode.Scalar] = { [] }
    ) -> Bool {
        if cjkProbeScalars.contains(where: covers) { return true }
        return mappedScalars().contains(where: isCJK)
    }

    /// Family IDs present in *both* the sans and mono slots (`shared_primary_family_ids`). Only
    /// families in both slots are tried before CJK script fallbacks on every text stack; a CJK
    /// family in `sans` alone stays eligible for `cjk_families` so mono runs can fall back to it.
    public static func sharedPrimaryFamilyIDs<ID: Equatable>(sans: [ID], mono: [ID]) -> [ID] {
        var out: [ID] = []
        for id in sans where mono.contains(id) && !out.contains(id) {
            out.append(id)
        }
        return out
    }

    /// Appends newly loaded system CJK families to `all` unless shared by both slots or already
    /// present (`register_system_cjk_ids`). Returns whether `all` grew.
    @discardableResult
    public static func registerSystemCJKIDs<ID: Equatable>(_ added: [ID], sans: [ID], mono: [ID], all: inout [ID]) -> Bool {
        let shared = sharedPrimaryFamilyIDs(sans: sans, mono: mono)
        let before = all.count
        for id in added where !shared.contains(id) && !all.contains(id) {
            all.append(id)
        }
        return all.count > before
    }

    /// The CJK fallback families for all slots (`TextSystem::sync_cjk_fallbacks`): the app's
    /// non-primary families, any CJK-capable `sans` family absent from `mono` (so `Family::Mono`
    /// and inline `Span::mono()` runs inherit it instead of drawing `.notdef`), then loaded
    /// system CJK families not shared by both slots.
    public static func syncCJKFallbacks<ID: Equatable>(
        ownFamilies: [ID],
        sans: [ID],
        mono: [ID],
        systemCJK: [ID],
        coversCJK: (ID) -> Bool
    ) -> [ID] {
        var next: [ID] = []
        for id in ownFamilies where !sans.contains(id) && !mono.contains(id) && !next.contains(id) {
            next.append(id)
        }
        for id in sans where !mono.contains(id) && !next.contains(id) && coversCJK(id) {
            next.append(id)
        }
        for id in systemCJK {
            let inBoth = sans.contains(id) && mono.contains(id)
            if !inBoth && !next.contains(id) {
                next.append(id)
            }
        }
        return next
    }

    /// Canonical `(script, locale)` fallback cache key (`coverage.rs::canonical_script_cache_key`,
    /// upstream 75cb4df28), using fontique's `FallbackKey` locale canonicalization so `zh`,
    /// `zh-CN`, `zh-Hans` and `zh-Hans-CN` share one entry without collapsing distinct CJK locales
    /// (`zh-TW`/`zh-Hant`, `zh-HK`, `zh-MO`, `zh-SG`, `ja`, `ko`). Scripts fontique does not track
    /// per locale (e.g. `Hira`, `Hang`) key on the script alone.
    public static func canonicalScriptCacheKey(script: String, locale: String?) -> ScriptFallbackCacheKey {
        ScriptFallbackCacheKey(script: script, locale: canonicalFallbackLocale(script: script, locale: locale)?.locale)
    }

    /// fontique `canonical_locale`: `nil` when the script/locale pair is untracked, else whether
    /// it is the script's default and its canonical locale tag.
    public static func canonicalFallbackLocale(script: String, locale: String?) -> (isDefault: Bool, locale: String?)? {
        guard let locale else { return (true, nil) }
        guard let normalized = TextLanguageRegistry.normalizeTag(locale) else { return nil }
        let parts = normalized.split(separator: "-").map(String.init)
        let lang = parts.first ?? ""
        let scriptSubtag = parts.dropFirst().first(where: { $0.count == 4 })
        let region = parts.dropFirst().first(where: { $0.count == 2 || ($0.count == 3 && $0.allSatisfy(\.isNumber)) }) ?? ""
        let table: [String: [(String, String, Bool, String)]] = [
            "Arab": [("ar", "", true, "ar"), ("ar", "IR", false, "ar-IR"), ("fa", "", false, "fa"), ("ks", "", false, "ks"),
                     ("ku", "IQ", false, "ku-IQ"), ("ku", "IR", false, "ku-IR"), ("la", "", false, "la"), ("ota", "", false, "ota"),
                     ("pa", "PK", false, "pa-PK"), ("ps", "AF", false, "ps-AF"), ("ps", "PK", false, "ps-PK"), ("sd", "", false, "sd"),
                     ("ug", "", false, "ug"), ("ur", "", false, "ur")],
            "Beng": [("bn", "", true, "bn"), ("as", "", false, "as"), ("mni", "", false, "mni")],
            "Deva": [("hi", "", true, "hi"), ("bh", "", false, "bh"), ("bho", "", false, "bho"), ("brx", "", false, "brx"),
                     ("doi", "", false, "doi"), ("hne", "", false, "hne"), ("kok", "", false, "kok"), ("mai", "", false, "mai"),
                     ("mr", "", false, "mr"), ("bne", "", false, "bne"), ("sa", "", false, "sa"), ("sat", "", false, "sat")],
            "Ethi": [("gez", "", true, "gez"), ("am", "", false, "am"), ("byn", "", false, "byn"), ("sid", "", false, "sid"),
                     ("ti", "ER", false, "ti-ER"), ("ti", "ET", false, "ti-ET"), ("tig", "", false, "tig"), ("wal", "", false, "wal")],
            "Hebr": [("he", "", true, "he"), ("yi", "", false, "yi")],
            "Tibt": [("bo", "", true, "bo"), ("dz", "", false, "dz")],
        ]
        if script == "Hani" {
            switch lang {
            case "ja": return (false, "ja")
            case "ko": return (false, "ko")
            case "zh":
                switch region {
                case "HK": return (false, "zh-HK")
                case "TW": return (false, "zh-TW")
                case "MO": return (false, "zh-MO")
                case "SG": return (false, "zh-SG")
                default: return scriptSubtag == "Hant" ? (false, "zh-TW") : (true, "zh-CN")
                }
            default: return nil
            }
        }
        guard let rows = table[script],
              let row = rows.first(where: { $0.0 == lang && $0.1 == region }) else { return nil }
        return (row.2, row.3)
    }

    /// Han fallback locales whose CJK fonts register for Han (`language.rs::register`): untagged
    /// Han and `zh-SG` use Simplified Chinese (upstream 75cb4df28 adds `zh-SG`).
    public static func hanFallbackWriting(locale: String?) -> TextWriting {
        switch locale {
        case nil, "zh-CN", "zh-SG": return .simplifiedChinese
        case "ja": return .japanese
        case "ko": return .korean
        case "zh-HK", "zh-MO": return .hongKongChinese
        default: return locale.flatMap { TextLanguageRegistry.parseWriting(from: $0)?.writing } ?? .simplifiedChinese
        }
    }

    /// The `(sample, locale)` CJK queries the Linux prewarm runs so common UI locales hit the
    /// canonical cache synchronously (`fontconfig.rs::preload_common_fallbacks`, 75cb4df28).
    public static let commonCJKPrewarmQueries: [(sample: Unicode.Scalar, locale: String?)] = [
        ("\u{6F22}", "zh-CN"), ("\u{6F22}", nil), ("\u{6F22}", "zh-TW"), ("\u{6F22}", "zh-HK"),
        ("\u{6F22}", "ja"), ("\u{6F22}", "ko"),
        ("\u{3042}", "ja"), ("\u{30A2}", "ja"), ("\u{D55C}", "ko"),
    ]
}

/// A canonical script fallback cache key (`([u8; 4], Option<Language>)`).
public struct ScriptFallbackCacheKey: Hashable, Sendable {
    public var script: String
    public var locale: String?
    public init(script: String, locale: String?) {
        self.script = script
        self.locale = locale
    }
}

extension CJKFallbackCoverageState {
    /// `load_fallbacks`' CJK branch (upstream e568b224b): a CJK scalar inside a span with its own
    /// family never counts as covered by the run's slot; one inside an inline mono span checks
    /// the mono stack, everything else the primary stack; then non-system CJK fallbacks actually
    /// registered (`appCovered`) are tried before any platform lookup is requested.
    ///
    /// - Parameters:
    ///   - hasSpanFamily: whether the UTF-8 byte offset lies in a span with a per-span family.
    ///   - inMono: whether the UTF-8 byte offset lies in an inline mono span.
    ///   - primaryCovered / monoCovered: the run slots' coverage (`monoCovered == nil` when the
    ///     paragraph itself is mono or has no mono spans).
    ///   - appCovered: coverage of `cjk_families` minus loaded system CJK families.
    @discardableResult
    public mutating func collectCJKFallbackRequests(
        in text: String,
        locale: String?,
        hasSpanFamily: (Int) -> Bool,
        inMono: (Int) -> Bool,
        primaryCovered: (Unicode.Scalar) -> Bool,
        monoCovered: ((Unicode.Scalar) -> Bool)?,
        appCovered: (Unicode.Scalar) -> Bool
    ) -> [Unicode.Scalar] {
        var byte = 0
        var uncovered = ""
        for scalar in text.unicodeScalars {
            defer { byte += String(scalar).utf8.count }
            guard SystemFontFallbackRules.isCJK(scalar) else { continue }
            let runCovered: Bool
            if hasSpanFamily(byte) {
                runCovered = false
            } else if inMono(byte), let monoCovered {
                runCovered = monoCovered(scalar)
            } else {
                runCovered = primaryCovered(scalar)
            }
            if runCovered || appCovered(scalar) { continue }
            uncovered.unicodeScalars.append(scalar)
        }
        return collectCJKFallbackRequests(in: uncovered, locale: locale)
    }
}
