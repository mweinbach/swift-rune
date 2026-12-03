import Foundation
import Testing
@testable import Rune

/// Upstream e568b224b (CJK fallbacks for inline mono spans when sans covers CJK) and 75cb4df28
/// (canonical Linux CJK prewarm keys): `cjk_mono_tests.rs`, `warm_tests.rs`.
@Suite("Sync3355GraphicsText: CJK fallback routing")
struct Sync3355GraphicsTextCJKFallbackTests {

    // MARK: e568b224b

    /// `system_cjk_matching_sans_slot_stays_registered_for_mono_and_across_switches`.
    @Test("A system CJK family matching only the sans slot stays registered for mono")
    func sansOnlySystemCJKStaysRegistered() {
        let sysID: UInt64 = 7, plex: UInt64 = 2
        var all: [UInt64] = []
        #expect(SystemFontFallbackRules.registerSystemCJKIDs([sysID], sans: [sysID], mono: [plex], all: &all))
        #expect(all == [sysID], "sans-only system CJK family must remain in cjk_families")
        // Re-registering is idempotent.
        #expect(!SystemFontFallbackRules.registerSystemCJKIDs([sysID], sans: [sysID], mono: [plex], all: &all))
        #expect(all == [sysID])

        // A family shared by both sans and mono is already on every stack.
        var both: [UInt64] = []
        #expect(!SystemFontFallbackRules.registerSystemCJKIDs([sysID], sans: [sysID], mono: [sysID], all: &both))
        #expect(both.isEmpty)
        #expect(SystemFontFallbackRules.sharedPrimaryFamilyIDs(sans: [sysID, 3], mono: [3, sysID, 9]) == [sysID, 3])
    }

    /// `sync_cjk_fallbacks`: app non-primary families, CJK-capable sans-only families, then
    /// system CJK families not shared by both slots.
    @Test("syncCJKFallbacks shares CJK-capable sans families with mono")
    func syncSharesCJKCapableSans() {
        let inter: UInt64 = 1, yahei: UInt64 = 10, plex: UInt64 = 2, bundled: UInt64 = 20, pingfang: UInt64 = 30
        let next = SystemFontFallbackRules.syncCJKFallbacks(
            ownFamilies: [inter, bundled, plex],
            sans: [yahei, inter],
            mono: [plex],
            systemCJK: [pingfang, yahei],
            coversCJK: { $0 == yahei || $0 == pingfang }
        )
        #expect(next == [bundled, yahei, pingfang])

        // A Latin-only sans family is never added; a family in both slots never is either.
        let latin = SystemFontFallbackRules.syncCJKFallbacks(
            ownFamilies: [], sans: [inter], mono: [plex], systemCJK: [], coversCJK: { _ in false })
        #expect(latin.isEmpty)
        let shared = SystemFontFallbackRules.syncCJKFallbacks(
            ownFamilies: [], sans: [yahei], mono: [yahei], systemCJK: [yahei], coversCJK: { _ in true })
        #expect(shared.isEmpty)
    }

    @Test("familyCoversCJK probes common CJK characters before scanning the cmap")
    func familyCoversCJKProbe() {
        #expect(SystemFontFallbackRules.familyCoversCJK(covers: { $0 == "\u{3042}" }))
        #expect(!SystemFontFallbackRules.familyCoversCJK(covers: { $0.isASCII }))
        #expect(SystemFontFallbackRules.familyCoversCJK(covers: { _ in false }, mappedScalars: { ["A", "\u{4E8C}"] }))
        #expect(!SystemFontFallbackRules.familyCoversCJK(covers: { _ in false }, mappedScalars: { ["A", "B"] }))
    }

    /// `mono_span_cjk_triggers_fallback_when_named_sans_covers_cjk` /
    /// `span_style_mono_cjk_triggers_fallback_when_named_sans_covers_cjk`.
    @Test("CJK inside a mono span checks the mono stack, not the CJK-covering sans")
    func monoSpanCJKRequestsFallback() {
        var state = CJKFallbackCoverageState()
        state.markLocaleLoaded("zh-CN")
        let text = "ab漢字cd" // 漢字 at bytes 2..<8
        let monoRange = 2..<8
        let sansCovers: (Unicode.Scalar) -> Bool = { _ in true }
        let monoCovers: (Unicode.Scalar) -> Bool = { $0.isASCII }

        // Outside a mono span the CJK-covering sans suffices.
        let sansOnly = state.collectCJKFallbackRequests(
            in: text, locale: "zh-CN", hasSpanFamily: { _ in false }, inMono: { _ in false },
            primaryCovered: sansCovers, monoCovered: monoCovers, appCovered: { _ in false })
        #expect(sansOnly.isEmpty)

        // Inside the mono span the mono stack misses CJK, so a platform lookup is requested.
        let mono = state.collectCJKFallbackRequests(
            in: text, locale: "zh-CN", hasSpanFamily: { _ in false }, inMono: { monoRange.contains($0) },
            primaryCovered: sansCovers, monoCovered: monoCovers, appCovered: { _ in false })
        #expect(mono == ["漢", "字"])
        #expect(state.asked.contains("漢"))

        // A span with its own family never counts the slot's coverage either.
        var spanState = CJKFallbackCoverageState()
        spanState.markLocaleLoaded("zh-CN")
        let span = spanState.collectCJKFallbackRequests(
            in: "漢", locale: "zh-CN", hasSpanFamily: { _ in true }, inMono: { _ in false },
            primaryCovered: sansCovers, monoCovered: nil, appCovered: { _ in false })
        #expect(span == ["漢"])

        // A registered non-system CJK fallback (e.g. a CJK sans shared with mono) covers it.
        var appState = CJKFallbackCoverageState()
        appState.markLocaleLoaded("zh-CN")
        let app = appState.collectCJKFallbackRequests(
            in: text, locale: "zh-CN", hasSpanFamily: { _ in false }, inMono: { monoRange.contains($0) },
            primaryCovered: sansCovers, monoCovered: monoCovers, appCovered: { !$0.isASCII })
        #expect(app.isEmpty)
    }

    // MARK: 75cb4df28

    /// `canonical_script_cache_key_groups_zh_variants_and_preserves_distinct_cjk_locales`.
    @Test("Canonical script cache key groups zh variants and preserves distinct CJK locales")
    func canonicalScriptCacheKey() {
        func key(_ script: String, _ locale: String?) -> ScriptFallbackCacheKey {
            SystemFontFallbackRules.canonicalScriptCacheKey(script: script, locale: locale)
        }
        let zhCN = key("Hani", "zh-CN")
        #expect(key("Hani", "zh") == zhCN, "zh must share the zh-CN Han cache bucket")
        #expect(key("Hani", "zh-Hans") == zhCN, "zh-Hans must share the zh-CN Han cache bucket")
        #expect(key("Hani", "zh-Hans-CN") == zhCN, "zh-Hans-CN must share the zh-CN Han cache bucket")

        let zhTW = key("Hani", "zh-TW"), zhHK = key("Hani", "zh-HK")
        let ja = key("Hani", "ja"), ko = key("Hani", "ko"), none = key("Hani", nil)
        #expect(key("Hani", "zh-Hant") == zhTW, "zh-Hant must share the zh-TW Han cache bucket")
        #expect(key("Hani", "ja-JP") == ja, "ja-JP must share the ja Han cache bucket")
        #expect(key("Hani", "ko-KR") == ko, "ko-KR must share the ko Han cache bucket")

        #expect(zhCN != zhTW)
        #expect(zhCN != zhHK)
        #expect(zhTW != zhHK)
        #expect(zhCN != ja)
        #expect(zhCN != ko)
        #expect(ja != ko)
        #expect(zhCN != none, "explicit zh-CN and untagged Han must stay distinct")
        #expect(key("Hani", "zh-SG").locale == "zh-SG")
        #expect(key("Hani", "zh-MO").locale == "zh-MO")

        #expect(key("Hira", "ja") == key("Hira", nil))
        #expect(key("Hang", "ko") == key("Hang", nil))
        #expect(key("Arab", "fa").locale == "fa")
        #expect(key("Arab", "en").locale == nil)
    }

    @Test("Han zh-SG registers Simplified Chinese and the prewarm covers common UI locales")
    func hanZhSGAndPrewarmQueries() {
        #expect(SystemFontFallbackRules.hanFallbackWriting(locale: "zh-SG") == .simplifiedChinese)
        #expect(SystemFontFallbackRules.hanFallbackWriting(locale: nil) == .simplifiedChinese)
        #expect(SystemFontFallbackRules.hanFallbackWriting(locale: "zh-TW") == .traditionalChinese)
        #expect(SystemFontFallbackRules.hanFallbackWriting(locale: "ja") == .japanese)
        let hanLocales = SystemFontFallbackRules.commonCJKPrewarmQueries.filter { $0.sample == "\u{6F22}" }.map(\.locale)
        #expect(hanLocales == ["zh-CN", nil, "zh-TW", "zh-HK", "ja", "ko"])
    }
}
