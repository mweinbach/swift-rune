import Foundation
import Testing
@testable import Rune
#if canImport(CoreText)
import CoreText
#endif

/// Upstream `2bc25b066` (#3228): per-span font family and OpenType features, and per-script
/// fallback fonts (`layout/span/style.rs`, `layout/span_style_tests.rs`, `fonts/script_fonts.rs`,
/// `runtime/tests/span_styles.rs`).
@Suite(.serialized)
struct Sync3355GraphicsTextSpanStyleTests {
    // MARK: - SpanStyle / SpanFamily (`layout/span/style.rs`)

    @Test("SpanStyle builder keeps family and features in application order (doc example)")
    func spanStyleBuilderDocExample() {
        let style = SpanStyle(0, 8)
            .family("IBM Plex Mono")
            .feature("tnum", 1)
            .feature("zero", 1)
        #expect(style.spanFamily == .named("IBM Plex Mono"))
        #expect(style.spanFeatures == [FontFeature("tnum", 1), FontFeature("zero", 1)])
        #expect(style.range == 0..<8)
        #expect(style.hasEffect)
    }

    @Test("empty or whitespace named families are ignored and empty ranges have no effect")
    func spanStyleIgnoresEmptyFamilyAndRange() {
        #expect(SpanStyle(0, 4).family(.named("   ")).spanFamily == nil)
        #expect(!SpanStyle(0, 4).hasEffect)
        #expect(!SpanStyle(4, 4).feature("tnum").hasEffect)
        #expect(SpanStyle(0, 4).family(SpanFamily(FontFamily.monospace)).spanFamily == .mono)
        #expect(SpanFamily(FontFamily.systemMono).isMono)
        #expect(SpanFamily.mono.isMono && !SpanFamily.sans.isMono && !SpanFamily.named("Inter").isMono)
        #expect(SpanFamily.named("Menlo").fontFamily == .custom("Menlo"))
        let moved = SpanStyle(1, 3).feature("smcp").withRange(5, 9)
        #expect(moved.range == 5..<9 && moved.spanFeatures == [FontFeature("smcp")])
    }

    @Test("pushFeature dedupes tags keeping first position while later values win")
    func pushFeatureDedupes() {
        var list: [FontFeature] = []
        SpanStyle.pushFeature(&list, FontFeature("tnum", 1))
        SpanStyle.pushFeature(&list, FontFeature("liga", 0))
        SpanStyle.pushFeature(&list, FontFeature("tnum", 0))
        SpanStyle.pushFeature(&list, FontFeature("bad", 1))
        #expect(list == [FontFeature("tnum", 0), FontFeature("liga", 0)])
    }

    @Test("parseCSSFeatures reads quoted tags, on/off, defaults and skips malformed entries")
    func parseCSSFeatures() {
        let parsed = SpanStyle.parseCSSFeatures("'tnum' 1, \"smcp\", 'liga' 0, 'ss01' on, 'calt' off, 'toolong' 1, 'zero' x, 'tnum' 2")
        #expect(parsed == [FontFeature("tnum", 2), FontFeature("smcp", 1), FontFeature("liga", 0), FontFeature("ss01", 1), FontFeature("calt", 0)])
        #expect(SpanStyle(0, 3).featuresCSS("'tnum' 1, 'smcp' 1").spanFeatures == [FontFeature("tnum"), FontFeature("smcp")])
        #expect(FontFeature.cssList([FontFeature("tnum"), FontFeature("liga", 0)]) == "'tnum' 1, 'liga' 0")
    }

    @Test("mergeFeatures layers extra over base and drops trak")
    func mergeFeaturesLayers() {
        let merged = SpanStyle.mergeFeatures(
            [FontFeature("liga", 1), FontFeature("trak", 1), FontFeature("kern", 1)],
            [FontFeature("liga", 0), FontFeature("tnum", 1), FontFeature("trak", 5)]
        )
        #expect(merged == [FontFeature("liga", 0), FontFeature("kern", 1), FontFeature("tnum", 1)])
    }

    @Test("overlapping span families flatten with later winning and features layering")
    func overlappingSpanStylesFlatten() {
        // span_style_tests.rs::overlapping_span_families_flatten_with_later_winning
        let flat = SpanStyle.flatten([
            SpanStyle(1, 5).family("Alpha Face").feature("tnum"),
            SpanStyle(3, 5).family("Beta Face").feature("zero"),
        ])
        #expect(flat.map(\.range) == [1..<3, 3..<5])
        #expect(flat[0].spanFamily == .named("Alpha Face") && flat[0].spanFeatures == [FontFeature("tnum")])
        #expect(flat[1].spanFamily == .named("Beta Face") && flat[1].spanFeatures == [FontFeature("tnum"), FontFeature("zero")])

        // Non-overlapping effective styles pass through untouched; no-effect styles drop.
        let sorted = [SpanStyle(0, 2).feature("tnum"), SpanStyle(4, 6).family(.mono)]
        #expect(SpanStyle.flatten(sorted) == sorted)
        #expect(SpanStyle.flatten([SpanStyle(0, 3)]).isEmpty)

        // Adjacent identical intervals coalesce.
        let coalesced = SpanStyle.flatten([SpanStyle(0, 4).feature("smcp"), SpanStyle(2, 6).feature("smcp"), SpanStyle(8, 9)])
        #expect(coalesced == [SpanStyle(0, 6).feature("smcp")])
    }

    @Test("span styles and element features mix into shape keys only when effective")
    func spanStylesMixIntoShapeKey() {
        // span_style_tests.rs::element_features_and_span_styles_mix_into_shape_key
        let k0: UInt64 = 0x1234_5678
        #expect(SpanStyle.mixSpanStyles(k0, []) == k0)
        #expect(SpanStyle.mixSpanStyles(k0, [SpanStyle(0, 1)]) == k0)
        #expect(SpanStyle.mixElementFeatures(k0, []) == k0)
        #expect(SpanStyle.mixElementFeatures(k0, [FontFeature("zero")]) != k0)
        let a = SpanStyle.mixSpanStyles(k0, [SpanStyle(0, 1).feature("zero")])
        let b = SpanStyle.mixSpanStyles(k0, [SpanStyle(0, 2).feature("zero")])
        let c = SpanStyle.mixSpanStyles(k0, [SpanStyle(0, 1).family(.mono)])
        #expect(a != k0 && a != b && a != c)
        // TextStyle carries span styles into Hashable cache keys.
        let base = TextStyle()
        #expect(base != base.spanStyle(SpanStyle(0, 1).feature("zero")))
        #expect(base == base.spanStyle(SpanStyle(0, 1)))
    }

    @Test("inSubrange clips and shifts; sanitize clamps and drops mid-UTF-8 ranges")
    func spanStyleSubrangeAndSanitize() {
        let styles = [SpanStyle(2, 8).feature("tnum"), SpanStyle(10, 12).family(.mono)]
        #expect(SpanStyle.inSubrange(styles, start: 5, end: 11) == [SpanStyle(0, 3).feature("tnum"), SpanStyle(5, 6).family(.mono)])
        let text = "aé b" // é is 2 bytes at 1..<3
        let kept = SpanStyle.sanitize([SpanStyle(0, 2).feature("tnum"), SpanStyle(1, 3).feature("smcp"), SpanStyle(3, 99).family(.mono)], in: text)
        #expect(kept == [SpanStyle(1, 3).feature("smcp"), SpanStyle(3, 5).family(.mono)])
    }

    @Test("TextSpan and RichSpan family/features become byte-range span styles")
    func textSpanAndRichSpanStyles() {
        let spans = [TextSpan("ab"), TextSpan("12").feature("tnum"), TextSpan("é").family("Menlo")]
        #expect(TextSpan.spanStyles(in: spans) == [SpanStyle(2, 4).feature("tnum"), SpanStyle(4, 6).family("Menlo")])
        #expect(TextSpan.spanStyles(in: [TextSpan("plain")]).isEmpty)
        // Layout spans keep family/feature spans so shape keys and attributed strings see them.
        let layout = TextSpan.layoutSpans(spans) ?? []
        #expect(layout.contains { $0.fontFeatures == [FontFeature("tnum")] })
        #expect(layout.contains { $0.fontFamily == .named("Menlo") })

        let text = "hello world"
        let flat = RichSpanFlattener.flatten([RichSpan(6..<11).family(.mono).featuresCSS("'zero' 1")], in: text, base: TextStyle())
        #expect(flat.map(\.text) == ["hello ", "world"])
        #expect(flat[1].fontFamily == .mono && flat[1].fontFeatures == [FontFeature("zero")])
        #expect(flat[0].fontFamily == nil)
    }

    @Test("TextStyle.fontFeatures layers onto the features string")
    func textStyleFontFeatures() {
        let style = TextStyle(features: "'liga' 1, 'tnum' 0").fontFeatures([FontFeature("tnum"), FontFeature("zero")])
        #expect(style.features == "'liga' 1, 'tnum' 1, 'zero' 1")
        #expect(style.isTabularNums)
    }

    // MARK: - El builders (`el/text/spans.rs`)

    @Test("El span builders store sanitized span styles on text and ignore text inputs")
    func elSpanBuilders() {
        let el: El<Int> = text("total 1234 zero")
            .spanFamily(6..<10, .mono)
            .spanFeature(6..<10, "tnum")
            .spanFeatures(11..<15, [FontFeature("zero")])
            .spanFeaturesCSS(0..<5, "'smcp' 1")
            .spanFamilies([(11..<15, SpanFamily.named("Menlo"))])
            .spanStyle(SpanStyle(0, 999).feature("ss01"))
            .spanStyle(SpanStyle(2, 2).feature("ss02"))
        #expect(el.textStyle.spanStyles == [
            SpanStyle(6, 10).family(.mono),
            SpanStyle(6, 10).feature("tnum"),
            SpanStyle(11, 15).feature("zero"),
            SpanStyle(0, 5).feature("smcp"),
            SpanStyle(11, 15).family("Menlo"),
            SpanStyle(0, 15).feature("ss01"),
        ])
        let featured: El<Int> = text("123").fontFeatures([FontFeature("tnum")])
        #expect(featured.textStyle.isTabularNums)
        // `font(_:)` after span builders keeps them (order-independent, as upstream's TextCold).
        let refonted: El<Int> = text("ab").spanFeature(0..<2, "tnum").font(TextStyle(size: 20))
        #expect(refonted.textStyle.spanStyles == [SpanStyle(0, 2).feature("tnum")] && refonted.textStyle.size == 20)
    }

    @Test("HTML export writes per-span font-family and font-feature-settings (css.rs)")
    func htmlExportSpanStyles() {
        let el: El<Int> = text("ab 12 cd").spanFamily(0..<2, .mono).spanFeature(3..<5, "tnum").spanFamily(6..<8, .named("Menlo"))
        let html = HTMLCSSExporter.textHTML(el)
        #expect(html.contains("<span style=\"font-family:var(--rune-mono)\">ab</span>"), "\(html)")
        #expect(html.contains("<span style=\"font-feature-settings:&#39;tnum&#39; 1\">12</span>"), "\(html)")
        #expect(html.contains("font-family:Menlo,var(--rune-sans)"), "\(html)")
        let plain: El<Int> = text("ab")
        #expect(HTMLCSSExporter.textHTML(plain) == "ab")
    }

    // MARK: - ScriptTag / script maps (`fonts/script_fonts.rs`)

    @Test("ScriptTag normalizes case and parse validates 4 ASCII letters")
    func scriptTagNormalization() {
        #expect(ScriptTag("hebr").rawValue == "Hebr")
        #expect(ScriptTag.parse("ARAB") == ScriptTag("Arab"))
        #expect(ScriptTag.parse("Ara") == nil)
        #expect(ScriptTag.parse("Ar4b") == nil)
        #expect(ScriptTag(bytes: Array("zMTH".utf8)) == .math)
        #expect(ScriptTag("Arab") < ScriptTag("Hebr"))
    }

    @Test("parseScriptFamilies and buildScriptMap dedupe, drop generics, and append per script")
    func scriptFamilyParsing() {
        #expect(parseScriptFamilies("SBL Hebrew, 'Noto Sans Hebrew', serif, SBL Hebrew, .SF Hebrew") == ["SBL Hebrew", "Noto Sans Hebrew", ".SF Hebrew"])
        #expect(parseScriptFamilies("  ").isEmpty)
        let map = buildScriptMap([("hebr", "A"), ("Arab", ""), ("HEBR", "B, A"), ("Hani", "Noto Sans CJK SC")])
        #expect(map == [ScriptTag("Hebr"): ["A", "B"], ScriptTag("Hani"): ["Noto Sans CJK SC"]])
    }

    @Test("script runs keep marks, joiners and script punctuation with their base letters")
    func scriptRunsResolution() {
        let reg: ScriptFallbackMap = [
            "Hebr": ["App Hebrew"], "Arab": ["App Arabic"], "Grek": ["App Greek"],
            "Hani": ["App CJK"], "Hira": ["App CJK"], "Deva": ["App Devanagari"],
            "Syrc": ["App Syriac"], "Ethi": ["App Ethiopic"], "Zmth": ["App Math"],
        ]
        func runs(_ s: String) -> [(String, String)] {
            let bytes = Array(s.utf8)
            return scriptRuns(s, registered: reg).map { (String(decoding: bytes[$0.range], as: UTF8.self), $0.tag.rawValue) }
        }
        // Hebrew with niqqud stays one run; Latin around it is untouched.
        let pointed = runs("Hi שָׁלוֹם!")
        #expect(pointed.count == 1 && pointed[0] == ("שָׁלוֹם", "Hebr"))
        // Arabic harakat and the Arabic comma stay in the Arabic run.
        let arabic = runs("x مَرْحَبًا، y")
        #expect(arabic.count == 1 && arabic[0] == ("مَرْحَبًا،", "Arab"))
        // Greek polytonic combining marks (Inherited) join the Greek run.
        let greek = runs("Ἀ\u{0301}λφα")
        #expect(greek.count == 1 && greek[0].1 == "Grek" && greek[0].0 == "Ἀ\u{0301}λφα")
        // CJK punctuation (Script_Extensions) and kana joins with their own registered scripts.
        let cjk = runs("漢字、かな")
        #expect(cjk.map(\.1) == ["Hani", "Hira"])
        #expect(cjk[0].0 == "漢字、")
        // ZWJ stays inside an Indic run; mono-script samples route to their scripts.
        #expect(runs("क\u{200D}ष").map(\.1) == ["Deva"])
        #expect(runs("ܫܠܡܐ").map(\.1) == ["Syrc"])
        #expect(runs("ሰላም").map(\.1) == ["Ethi"])
        // Math alphanumerics route to Zmth.
        #expect(runs("x = \u{1D465}").map(\.1) == ["Zmth"])
        // ASCII-only text skips the scan unless Latin is registered.
        #expect(scriptRuns("plain ascii", registered: reg).isEmpty)
        #expect(scriptRuns("ab", registered: ["Latn": ["L"]]).map(\.range) == [0..<2])
        #expect(scriptRuns("שלום", registered: [:]).isEmpty)
        // An unregistered script breaks the active run.
        #expect(runs("שלוםЖשלום").count == 2)
        #expect(charScriptTag("ש", registered: reg) == ScriptTag("Hebr"))
        #expect(charScriptTag("A", registered: reg) == nil)
        #expect(charScriptTag("\u{1D465}", registered: reg) == .math)
    }

    @Test("TextSystem script fallback setters report changes and dedupe")
    func textSystemScriptFallbackSetters() {
        // span_style_tests.rs::script_fallbacks_route_each_script_and_keep_latin_primary (API half)
        // and script_fallback_precedence_after_own_family_and_before_symbol_and_mono_fallbacks.
        clearScriptFonts()
        let ts = TextSystem()
        #expect(ts.setScriptFallback("hebr", "App Hebrew"))
        #expect(!ts.setScriptFallback("Hebr", "App Hebrew"), "repeating same fallback must be a no-op")
        #expect(ts.setScriptFallback("Arab", "App Arabic"))
        #expect(ts.scriptFallback("Arab") == ["App Arabic"])
        #expect(ts.setScriptFallback("Hebr", "App Hebrew Primary"))
        #expect(ts.addScriptFallback("Hebr", "App Hebrew Backup"))
        #expect(!ts.addScriptFallback("Hebr", "App Hebrew Backup"))
        #expect(ts.scriptFallback("Hebr") == ["App Hebrew Primary", "App Hebrew Backup"])
        #expect(ts.clearScriptFallback("Hebr"))
        #expect(!ts.clearScriptFallback("Hebr"))
        #expect(ts.setScriptFallback("Arab", "  "), "an empty family clears the script")
        #expect(ts.scriptFallback("Arab").isEmpty)
        #expect(ts.setScriptFallbacks([("Hani", "App CJK"), ("Hira", "App CJK")]))
        #expect(!ts.setScriptFallbacks([("Hani", "App CJK"), ("Hira", "App CJK")]))
        #expect(ts.scriptFallbacksMap == ["Hani": ["App CJK"], "Hira": ["App CJK"]])
    }

    @Test("setScriptFonts advances the font epoch and text systems follow it")
    func setScriptFontsSyncsTextSystems() {
        // span_style_tests.rs::set_script_fonts_syncs_text_system_and_font_epoch_per_thread
        clearScriptFonts()
        let ts = TextSystem()
        _ = ts.measure("x", style: TextStyle(), maxWidth: nil, pixelScale: 1)
        let ep0 = fontEpoch()
        setScriptFonts([("Hebr", "Thread Hebrew A")])
        let ep1 = fontEpoch()
        #expect(ep0 != ep1, "setScriptFonts must advance fontEpoch")
        #expect(ts.scriptFallback("Hebr") == ["Thread Hebrew A"])
        setScriptFonts([("Hebr", "Thread Hebrew A")])
        #expect(fontEpoch() == ep1, "an unchanged map keeps the epoch")
        chooseScriptFallback("Hebr", family: "Thread Hebrew B")
        #expect(ts.scriptFallback("Hebr") == ["Thread Hebrew B"])
        chooseScriptFallback("Hebr", family: nil)
        #expect(ts.scriptFallback("Hebr").isEmpty)
        clearScriptFonts()
    }

    @Test("Tx queues script fallback updates and maps")
    func txQueuesScriptFallbacks() {
        var tx = Tx()
        tx.setScriptFallback("Hebr", family: "  SBL Hebrew ")
        tx.setScriptFallback("Arab", family: "")
        #expect(tx.queuedScriptFallbackUpdates.map(\.0) == ["Hebr", "Arab"])
        #expect(tx.queuedScriptFallbackUpdates.map(\.1) == ["SBL Hebrew", nil])
        tx.setScriptFallbacks([("Deva", "Noto Sans Devanagari")])
        #expect(tx.queuedScriptFallbackUpdates.isEmpty)
        #expect(tx.queuedScriptFallbacks == ["Deva": ["Noto Sans Devanagari"]])
    }

    // MARK: - Shaping (`layout/shape_styles.rs`, `measure.rs::measure_styled`)

    @Test("segments split styled ranges at script runs and layout span edges")
    func shapeSegments() throws {
        let text = "ab שלום cd"
        let hebr = 3..<11
        let segs = ShapeStyles.segments(
            text: text,
            spanStyles: [SpanStyle(0, 5).feature("tnum")],
            scriptRuns: [(hebr, ScriptTag("Hebr"))],
            extraCuts: [1]
        )
        try #require(segs.map(\.range) == [0..<1, 1..<3, 3..<5, 5..<11])
        #expect(segs[0].features == [FontFeature("tnum")] && segs[0].script == nil)
        #expect(segs[2].features == [FontFeature("tnum")] && segs[2].script == ScriptTag("Hebr"))
        #expect(segs[3].features.isEmpty && segs[3].script == ScriptTag("Hebr"))
        #expect(ShapeStyles.utf16Offsets(of: [0, 3, 5, 11], in: text) == [0: 0, 3: 3, 5: 4, 11: 7])
    }

    #if canImport(CoreText) && os(macOS)
    @Test("measure reflects span features and span families")
    func measureReflectsSpanFamilyAndFeatures() {
        // span_style_tests.rs::measure_styled_reflects_span_family_and_features
        let ts = TextSystem()
        let base = TextStyle(size: 16)
        let digits = "11111111"
        let plain = ts.measure(digits, style: base, maxWidth: nil, pixelScale: 1).x
        let tnum = ts.measure(digits, style: base.spanStyle(SpanStyle(0, digits.utf8.count).feature("tnum")), maxWidth: nil, pixelScale: 1).x
        #expect(tnum > plain + 2, "tnum must widen '11111111': plain=\(plain), tnum=\(tnum)")

        let thin = "iiiiii"
        // A default text system uses Inter for both slots; give the mono slot its bundled face.
        ts.setFamilies(sans: DefaultFonts.sansFamily, mono: DefaultFonts.monoFamily)
        let sans = ts.measure(thin, style: base, maxWidth: nil, pixelScale: 1).x
        let monoSpan = ts.measure(thin, style: base.spanStyle(SpanStyle(0, thin.utf8.count).family(.mono)), maxWidth: nil, pixelScale: 1).x
        #expect(monoSpan > sans + 5, "mono span family must widen 'iiiiii': sans=\(sans), mono=\(monoSpan)")

        // Only the styled range changes: a span over half the text widens it less than over all.
        let half = ts.measure(thin, style: base.spanStyle(SpanStyle(0, 3).family(.mono)), maxWidth: nil, pixelScale: 1).x
        #expect(half > sans + 1 && half < monoSpan - 1)

        // Rich TextSpan family/features shape the same as the equivalent span styles.
        let rich = ts.shape(text: thin, spans: [TextSpan("iii").family(.mono), TextSpan("iii")], style: base, maxWidth: nil, pixelScale: 1, emitGlyphs: false)
        #expect(abs(rich.size.x - half) < 0.5, "rich=\(rich.size.x) half=\(half)")
    }

    @Test("script fallback cascade puts the registered family ahead of system fallbacks")
    func scriptFallbackCascadeRoutesFamily() throws {
        let probe = CTFontCreateWithName("Times New Roman" as CFString, 16, nil)
        guard (CTFontCopyFamilyName(probe) as String) == "Times New Roman" else { return }
        let ts = TextSystem()
        let base = ts.resolveCTFont(style: TextStyle(size: 16), pixelScale: 1)
        let hebrew = "שלום"
        func runFamilies(_ font: CTFont) -> [String] {
            let attr = CFAttributedStringCreate(nil, hebrew as CFString, [kCTFontAttributeName: font] as CFDictionary)!
            let line = CTLineCreateWithAttributedString(attr)
            return (CTLineGetGlyphRuns(line) as! [CTRun]).map { run in
                let attrs = CTRunGetAttributes(run) as! [CFString: Any]
                return CTFontCopyFamilyName(attrs[kCTFontAttributeName] as! CTFont) as String
            }
        }
        let systemFamilies = runFamilies(base)
        let routed = runFamilies(ts.scriptFallbackFont(base, families: ["Times New Roman"]))
        #expect(routed == ["Times New Roman"], "system=\(systemFamilies) routed=\(routed)")

        // End to end: the registered family changes the shaped Hebrew width; Latin stays put.
        clearScriptFonts()
        let style = TextStyle(size: 16)
        let before = ts.measure(hebrew, style: style, maxWidth: nil, pixelScale: 1).x
        let latin = ts.measure("Hello", style: style, maxWidth: nil, pixelScale: 1).x
        #expect(ts.setScriptFallback("Hebr", "Times New Roman"))
        let after = ts.measure(hebrew, style: style, maxWidth: nil, pixelScale: 1).x
        #expect(ts.measure("Hello", style: style, maxWidth: nil, pixelScale: 1).x == latin)
        if systemFamilies != ["Times New Roman"] {
            #expect(before != after, "Hebrew should reshape in Times New Roman: before=\(before) after=\(after)")
        }
        #expect(ts.clearScriptFallback("Hebr"))
        #expect(ts.measure(hebrew, style: style, maxWidth: nil, pixelScale: 1).x == before)
    }
    #endif
}
