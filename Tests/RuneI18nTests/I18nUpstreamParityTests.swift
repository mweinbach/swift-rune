import Foundation
import Testing
@testable import RuneI18n

@Suite("RuneI18n Upstream Parity Tests")
struct I18nUpstreamParityTests {
    // MARK: - catalog_tests.rs

    @Test func getReturnsNoneWhenKeyIndexOverflowsSpanOffset() {
        let messages = Messages(text: "hi", spans: [0, 0, 0, 0, 2, 0, 0, 0])
        #expect(messages.get(0) == "hi")
        #expect(messages.get(1) == nil)
        #expect(messages.get(-1) == nil)
        #expect(messages.get(Int.min) == nil)
        #expect(messages.get(Int.max / 8) == nil)
        #expect(messages.get(Int.max / 8 + 1) == nil)
        #expect(messages.get(Int.max / 4) == nil)
        #expect(messages.get(Int.max) == nil)
    }

    @Test func getReturnsNoneWhenSpanEndOverflowsUInt32() {
        func entry(_ start: UInt32, _ len: UInt32) -> [UInt8] {
            [
                UInt8(truncatingIfNeeded: start),
                UInt8(truncatingIfNeeded: start >> 8),
                UInt8(truncatingIfNeeded: start >> 16),
                UInt8(truncatingIfNeeded: start >> 24),
                UInt8(truncatingIfNeeded: len),
                UInt8(truncatingIfNeeded: len >> 8),
                UInt8(truncatingIfNeeded: len >> 16),
                UInt8(truncatingIfNeeded: len >> 24),
            ]
        }
        let spans: [UInt8] = [
            entry(0, 2),
            entry(1, UInt32.max),
            entry(UInt32.max - 1, 2),
            entry(UInt32.max - 1, 3),
            entry(0x8000_0000, 0x8000_0000),
            entry(UInt32.max, 1),
            entry(1, UInt32.max - 1),
        ].flatMap { $0 }
        let messages = Messages(text: "hi", spans: spans)
        #expect(messages.get(0) == "hi")
        #expect(messages.get(1) == nil)
        #expect(messages.get(2) == nil)
        #expect(messages.get(3) == nil)
        #expect(messages.get(4) == nil)
        #expect(messages.get(5) == nil)
        #expect(messages.get(6) == nil)
    }

    @Test func localeLeftForRunTimeTakesBlobOnceAndRefusesAnotherBuilds() throws {
        let locales = [
            LocaleInfo(id: "en", tag: "en", label: "English", rtl: false),
            LocaleInfo(id: "de", tag: "de", label: "Deutsch", rtl: false),
        ]
        let messages = [
            Messages(text: "hi", spans: [0, 0, 0, 0, 2, 0, 0, 0]),
            Messages.later(),
        ]
        let catalog = Catalog(keys: ["greeting"], plurals: [], pluralForms: [], locales: locales, messages: messages)
        let key = Key.named(catalog.keys, "greeting")

        #expect(!catalog.present(1))
        #expect(throws: I18nError.invalidSpanTable(bytes: 5, keys: 1)) {
            try catalog.loadBlob(locale: 1, text: "hallo", spans: [0, 0, 0, 0, 5])
        }
        #expect(!catalog.present(1))

        try catalog.loadBlob(locale: 1, text: "hallo", spans: [0, 0, 0, 0, 5, 0, 0, 0])
        #expect(catalog.present(1))
        #expect(messages[1].get(key.index) == "hallo")

        // Already loaded: a second blob changes nothing.
        try catalog.loadBlob(locale: 1, text: "moin", spans: [0, 0, 0, 0, 4, 0, 0, 0])
        #expect(messages[1].get(key.index) == "hallo")

        #expect(throws: I18nError.unknownLocale(2)) {
            try catalog.loadBlob(locale: 2, text: "", spans: [])
        }
    }

    // MARK: - format_tests.rs

    @Test func localeFormatsIsSendableAndDebug() {
        func assertSendable<T: Sendable>(_: T.Type) {}
        assertSendable(LocaleFormats.self)
        let en = LocaleFormats("en-US")
        #expect(String(reflecting: en).contains("LocaleFormats"))
    }

    @Test func pluralsFollowCLDRCategoriesAcrossLanguages() {
        let en = LocaleFormats("en-US")
        #expect(en.plural(0) == .other)
        #expect(en.plural(1) == .one)
        #expect(en.plural(2) == .other)

        let pl = LocaleFormats("pl")
        #expect(pl.plural(1) == .one)
        #expect(pl.plural(2) == .few)
        #expect(pl.plural(5) == .many)
        #expect(pl.plural(22) == .few)

        let ru = LocaleFormats("ru")
        #expect(ru.plural(1) == .one)
        #expect(ru.plural(3) == .few)
        #expect(ru.plural(5) == .many)
        #expect(ru.plural(11) == .many)
        #expect(ru.plural(21) == .one)

        let ar = LocaleFormats("ar")
        #expect(ar.plural(0) == .zero)
        #expect(ar.plural(1) == .one)
        #expect(ar.plural(2) == .two)
        #expect(ar.plural(3) == .few)
        #expect(ar.plural(11) == .many)
        #expect(ar.plural(100) == .other)
    }

    @Test func integerAndDecimalRespectLocaleSeparatorsAndRounding() {
        let en = LocaleFormats("en-US")
        #expect(en.integer(0) == "0")
        #expect(en.integer(1_234_567) == "1,234,567")
        #expect(en.integer(-42_000) == "-42,000")
        #expect(en.decimal(1_234.5, maxFraction: 2) == "1,234.5")
        #expect(en.decimal(1.235, maxFraction: 2) == "1.24")
        #expect(en.decimal(2.0, maxFraction: 3) == "2")
        #expect(en.decimal(.nan, maxFraction: 2) == "NaN")

        let de = LocaleFormats("de-DE")
        #expect(de.integer(1_234_567) == "1.234.567")
        #expect(de.decimal(1_234.5, maxFraction: 2) == "1.234,5")
        #expect(de.decimal(1.235, maxFraction: 2) == "1,24")
    }

    @Test func conjunctionAndDisjunctionListsHandleAllLengths() {
        let en = LocaleFormats("en-US")
        #expect(en.list([]) == "")
        #expect(en.list(["a"]) == "a")
        #expect(en.list(["a", "b"]) == "a and b")
        #expect(en.list(["a", "b", "c"]) == "a, b, and c")
        #expect(en.list(["x", "y"]) == "x and y")

        #expect(en.listOr([]) == "")
        #expect(en.listOr(["a"]) == "a")
        #expect(en.listOr(["a", "b"]) == "a or b")
        #expect(en.listOr(["a", "b", "c"]) == "a, b, or c")
        #expect(en.listOr(["x", "y"]) == "x or y")

        let de = LocaleFormats("de-DE")
        #expect(de.list(["a", "b", "c"]) == "a, b und c")
        #expect(de.listOr(["a", "b", "c"]) == "a, b oder c")
    }

    @Test func invalidAndEmptyTagsFallBackToRootLocale() {
        let root = LocaleFormats("und")
        for tag in ["", "not_a_valid_locale!!!", "123-???"] {
            let formats = LocaleFormats(tag)
            #expect(formats.plural(1) == root.plural(1))
            #expect(formats.plural(2) == root.plural(2))
            #expect(formats.integer(1_234) == root.integer(1_234))
            #expect(formats.decimal(1_234.5, maxFraction: 2) == root.decimal(1_234.5, maxFraction: 2))
            #expect(formats.list(["a", "b", "c"]) == root.list(["a", "b", "c"]))
            #expect(formats.listOr(["a", "b", "c"]) == root.listOr(["a", "b", "c"]))
        }
    }

    // MARK: - i18n_tests.rs

    @Test func emptyCatalogFallsBackToRootLocaleWithoutPanicking() {
        let empty = Catalog(keys: [], plurals: [], pluralForms: [], locales: [], messages: [])
        var i18n = I18n(catalog: empty)
        let root = LocaleFormats.root

        let info = i18n.info()
        #expect(info.id == "und")
        #expect(info.tag == "und")
        #expect(info.label == "und")
        #expect(!info.rtl)

        #expect(i18n.integer(1234) == root.integer(1234))
        #expect(i18n.decimal(1234.5, maxFraction: 2) == root.decimal(1234.5, maxFraction: 2))
        #expect(i18n.list(["a", "b", "c"]) == root.list(["a", "b", "c"]))
        #expect(i18n.listOr(["a", "b", "c"]) == root.listOr(["a", "b", "c"]))
        #expect(i18n.pluralCategory(for: 1) == root.plural(1))
        #expect(i18n.pluralCategory(for: 2) == root.plural(2))
        #expect(i18n.plural(PluralKey(index: 0), count: 1) == "")
        #expect(i18n.pluralFormat(PluralKey(index: 0), count: 1) == "")
        #expect(i18n.text(Key(index: 0)) == "")
        let setZero = i18n.setLocale(0)
        #expect(!setZero)
        #expect(i18n.negotiateIndex(["en"]) == 0)
    }

    @Test func nonemptyCatalogUsesCurrentLocaleInfoAndFormats() {
        let locales = [
            LocaleInfo(id: "en", tag: "en", label: "English", rtl: false),
            LocaleInfo(id: "de", tag: "de", label: "Deutsch", rtl: false),
        ]
        let messages = [
            Messages(text: "", spans: []),
            Messages(text: "", spans: []),
        ]
        let catalog = Catalog(keys: [], plurals: [], pluralForms: [], locales: locales, messages: messages)
        var i18n = I18n(catalog: catalog)

        #expect(i18n.info().tag == "en")
        #expect(i18n.integer(1234) == "1,234")
        #expect(i18n.decimal(1.5, maxFraction: 2) == "1.5")
        #expect(i18n.listOr(["a", "b", "c"]) == "a, b, or c")
        #expect(i18n.pluralCategory(for: 1) == .one)
        #expect(i18n.pluralCategory(for: 2) == .other)

        let setDe = i18n.setLocale(1)
        #expect(setDe)
        #expect(i18n.info().tag == "de")
        #expect(i18n.integer(1234) == "1.234")
        #expect(i18n.decimal(1.5, maxFraction: 2) == "1,5")
        #expect(i18n.listOr(["a", "b", "c"]) == "a, b oder c")
    }

    // MARK: - system_tests.rs

    private static func encodeMultiSZ(_ entries: [String]) -> [UInt16] {
        var buf: [UInt16] = []
        for entry in entries {
            buf.append(contentsOf: entry.utf16)
            buf.append(0)
        }
        buf.append(0)
        return buf
    }

    @Test func posixLanguagesFollowsPriorityNormalizesAndDeduplicates() {
        let env: [String: String] = [
            "LANGUAGE": "zh_CN:de_AT.UTF-8@euro:C::zh_CN",
            "LC_ALL": "POSIX",
            "LC_MESSAGES": "en_US.UTF-8",
            "LANG": "de_AT.UTF-8",
        ]
        #expect(posixLanguages { env[$0] } == ["zh-CN", "de-AT", "en-US"])
    }

    @Test func posixLanguagesReturnsEmptyForCPosixAndMissingVars() {
        #expect(posixLanguages { _ in nil }.isEmpty)
        let env: [String: String] = [
            "LANGUAGE": "C:POSIX:",
            "LANG": "C.UTF-8",
        ]
        #expect(posixLanguages { env[$0] }.isEmpty)
    }

    @Test func parseWideMultiSZReadsDoubleNulBufferAndStopsAtSentinel() {
        var buf = Self.encodeMultiSZ(["zh-Hans-CN", "  en-US  ", "zh-Hans-CN", "it-IT"])
        // Append trailing junk after the double-NUL terminator; it must be ignored.
        buf.append(contentsOf: "fr-FR".utf16)
        buf.append(0)
        buf.append(0)
        #expect(parseWideMultiSZ(buf) == ["zh-Hans-CN", "en-US", "it-IT"])
    }

    @Test func parseWideMultiSZHandlesEmptyLeadingNulAndUnterminatedBuffers() {
        #expect(parseWideMultiSZ([]).isEmpty)
        #expect(parseWideMultiSZ([0]).isEmpty)
        #expect(parseWideMultiSZ([0, 0]).isEmpty)
        #expect(parseWideMultiSZ([0, UInt16(UInt8(ascii: "e")), UInt16(UInt8(ascii: "n")), 0, 0]).isEmpty)

        // Whitespace-only entries before the double-NUL are skipped without halting earlier valid entries.
        let spaced = Self.encodeMultiSZ(["  ", "ja-JP", "\t", "en-GB"])
        #expect(parseWideMultiSZ(spaced) == ["ja-JP", "en-GB"])

        // Missing trailing NUL still decodes the single entry cleanly.
        let unterminated = Array("de-DE".utf16)
        #expect(parseWideMultiSZ(unterminated) == ["de-DE"])
    }

    @Test func normalizeTagsTrimsAndDeduplicatesPreservingOrder() {
        #expect(
            normalizeTags(["  zh-CN ", "", "en-US", "zh-CN", "   ", "it-IT"])
                == ["zh-CN", "en-US", "it-IT"]
        )
    }

    #if os(Windows) && canImport(WinSDK)
    @Test func windowsPreferredLanguagesQueriesProfileAndUIAPIs() {
        let ui = windowsUILanguages()
        #expect(!ui.isEmpty, "GetUserPreferredUILanguages must return at least one language on Windows")
        for tag in ui {
            #expect(!tag.isEmpty)
            #expect(tag.trimmingCharacters(in: .whitespacesAndNewlines) == tag)
        }

        let profile = windowsProfileLanguages()
        if let langs = profile {
            #expect(!langs.isEmpty)
            for tag in langs {
                #expect(!tag.isEmpty)
                #expect(tag.trimmingCharacters(in: .whitespacesAndNewlines) == tag)
            }
        }

        let expected = profile ?? ui
        #expect(systemLanguages() == expected)
    }
    #endif

    // MARK: - codegen::generate_later & loadBlob round-trip

    @Test func codegenGenerateLaterDefersNonSourceLocalesAndWritesLoadableBlobs() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("rune-i18n-later-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: tmp) }

        let base = tmp.appendingPathComponent("base")
        try fm.createDirectory(at: base, withIntermediateDirectories: true)

        let localesJSON = """
        {
          "layers": ["base"],
          "locales": [
            { "id": "en", "tag": "en", "label": "English" },
            { "id": "de", "tag": "de", "label": "Deutsch" },
            { "id": "ar", "tag": "ar", "label": "العربية", "rtl": true }
          ]
        }
        """
        try Data(localesJSON.utf8).write(to: tmp.appendingPathComponent("locales.json"))
        try Data("""
        {
          "greeting": "Hello {{name}}",
          "only_en": "English only."
        }
        """.utf8).write(to: base.appendingPathComponent("en.json"))
        try Data("""
        {
          "greeting": "Hallo {{name}}"
        }
        """.utf8).write(to: base.appendingPathComponent("de.json"))
        try Data("""
        {
          "greeting": "مرحبا {{name}}"
        }
        """.utf8).write(to: base.appendingPathComponent("ar.json"))

        let outDir = tmp.appendingPathComponent("Generated")
        let outFile = outDir.appendingPathComponent("AppI18n.swift")
        let result = try I18nCodegen.generateLater(from: tmp, to: outFile, enumName: "AppI18n")

        #expect(result.deferNonSourceLocales)
        #expect(result.swiftSource.contains("Messages.later()"))
        #expect(result.swiftSource.contains("Hello {{name}}"))
        // Non-source translations must not be embedded in the generated Swift source.
        #expect(!result.swiftSource.contains("Hallo {{name}}"))
        #expect(!result.swiftSource.contains("مرحبا {{name}}"))

        // Prebuilt blob files (<id>.txt and <id>.spans) are written for every locale in outDir/i18n/.
        let blobsDir = outDir.appendingPathComponent("i18n")
        for id in ["en", "de", "ar"] {
            #expect(fm.fileExists(atPath: blobsDir.appendingPathComponent("\(id).txt").path))
            #expect(fm.fileExists(atPath: blobsDir.appendingPathComponent("\(id).spans").path))
        }

        // Round-trip loading the emitted blobs into a runtime Catalog via Catalog.loadBlob.
        let enTxt = try String(contentsOf: blobsDir.appendingPathComponent("en.txt"), encoding: .utf8)
        let enSpans = Array(try Data(contentsOf: blobsDir.appendingPathComponent("en.spans")))
        let deTxt = try String(contentsOf: blobsDir.appendingPathComponent("de.txt"), encoding: .utf8)
        let deSpans = Array(try Data(contentsOf: blobsDir.appendingPathComponent("de.spans")))
        let arTxt = try String(contentsOf: blobsDir.appendingPathComponent("ar.txt"), encoding: .utf8)
        let arSpans = Array(try Data(contentsOf: blobsDir.appendingPathComponent("ar.spans")))

        let catalog = Catalog(
            keys: result.keys,
            plurals: result.plurals,
            pluralForms: [],
            locales: result.locales.map { LocaleInfo(id: $0.id, tag: $0.tag, label: $0.label, rtl: $0.rtl) },
            messages: [
                Messages(text: enTxt, spans: enSpans),
                Messages.later(),
                Messages.later(),
            ]
        )
        #expect(catalog.present(0))
        #expect(!catalog.present(1))
        #expect(!catalog.present(2))

        try catalog.loadBlob(locale: 1, text: deTxt, spans: deSpans)
        try catalog.loadBlob(locale: 2, text: arTxt, spans: arSpans)
        #expect(catalog.present(1))
        #expect(catalog.present(2))

        let kGreeting = Key.named(catalog.keys, "greeting")
        let kOnlyEn = Key.named(catalog.keys, "only_en")
        var i18n = I18n(catalog: catalog)
        #expect(i18n.format(kGreeting, args: ["name": "Ada"]) == "Hello Ada")

        let switchedToDe = i18n.setLocale(1)
        #expect(switchedToDe)
        #expect(i18n.format(kGreeting, args: ["name": "Ada"]) == "Hallo Ada")
        #expect(i18n.text(kOnlyEn) == "English only.")

        let switchedToAr = i18n.setLocale(2)
        #expect(switchedToAr)
        #expect(i18n.format(kGreeting, args: ["name": "Ada"]) == "مرحبا Ada")
        // Missing LTR fallback in RTL blob is isolated with LRI..PDI.
        #expect(i18n.text(kOnlyEn) == "\u{2066}English only.\u{2069}")
    }
}
