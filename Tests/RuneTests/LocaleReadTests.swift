import Foundation
import Testing
import RuneI18n
@testable import Rune

@Suite("Catalog reads in selectors, regions and tracked scopes")
struct LocaleReadTests {
    private static func translator() throws -> I18n {
        let catalog = Catalog(
            keys: ["hello", "items.one", "items.other"], plurals: ["items"],
            pluralForms: [[.max, 1, .max, .max, .max, 2]],
            locales: [LocaleInfo("en"), LocaleInfo("fr")],
            messages: [Messages.later(), Messages.later()]
        )
        try catalog.loadJSON(locale: 0, json: #"{"hello":"Hello","items.one":"one item","items.other":"many"}"#)
        return I18n(catalog: catalog)
    }

    @Test func localeDependentMethodsRecordExactlyOneSignal() throws {
        let hi = I18nKey(index: 0), items = I18nPluralKey(index: 0)
        let decimal = try #require(FixedDecimal("1.0"))
        let operations: [(I18n) -> Void] = [
            { _ = $0.pluralI64(items, count: .min) }, { _ = $0.pluralDecimal(items, count: decimal) },
            { _ = $0.pluralFormatI64(items, count: -1) }, { _ = $0.pluralFormatDecimal(items, count: decimal) },
            { _ = $0.pluralCategoryI64(.min) }, { _ = $0.pluralCategoryDecimal(decimal) },
            { _ = $0.formatDecimal(decimal) },
            { _ = $0.locale() }, { _ = $0.localeIndex }, { _ = $0.info() },
            { _ = $0.currentLocale }, { _ = $0.isRTL },
            { _ = $0.text(hi) }, { _ = $0.t("hello") }, { _ = $0.format(hi) },
            { _ = $0.plural(items, count: 1) },
            { _ = $0.pluralFormat(items, count: 2) },
            { _ = $0.pluralForm(items, category: .one) },
            { _ = $0.pluralCategory(for: UInt64.max) },
            { _ = $0.integer(1_234) }, { _ = $0.decimal(1.25) },
            { _ = $0.list(["a","b"]) }, { _ = $0.listOr(["a","b"]) },
        ]
        for operation in operations {
            let translator = try Self.translator()
            let (_, dependencies) = trackedReads { operation(translator) }
            #expect(dependencies.count == 1)
            #expect(!dependencies.changed())
            #expect(!translator.localeController.setLocale(0))
            #expect(!translator.localeController.setLocale(2))
            #expect(!dependencies.changed())
            #expect(translator.localeController.setLocale(1))
            #expect(dependencies.changed())
        }
    }

    @Test func explicitSubscriptionsAndDetachedCopiesHaveIndependentLifetimes() throws {
        var owner: I18n? = try Self.translator()
        let (tokens, reads) = trackedReads {
            let i = owner!
            _ = i.catalog
            _ = i.locales
            _ = i.localeUntracked()
            _ = i.localeRevision
            _ = i.findLocale("fr")
            _ = i.negotiate(["fr"])
            _ = i.textIn(0, I18nKey(index: 0))
            return (i.localeToken(), i.trackedLocaleToken())
        }
        #expect(reads.isEmpty)
        let (_, explicit) = trackedReads { tokens.0.record(); tokens.1.record() }
        #expect(explicit.count == 1)
        let copy = owner!.detached()
        #expect(copy.localeToken() != tokens.0)
        #expect(copy.localeController.setLocale(1))
        #expect(!explicit.changed())
        owner!.localeController.invalidate()
        #expect(tokens.0.version == 1 && tokens.1.version == 1)
        #expect(explicit.changed())
        let (_, beforeDrop) = trackedReads { tokens.0.record() }
        owner = nil
        #expect(beforeDrop.changed())
        #expect(tokens.0.version == .max && tokens.1.version == .max)
    }

    @Test func deferredMessagesAndCrossThreadChangesInvalidateSelectors() async throws {
        let i = try Self.translator()
        let hi = I18nKey(index: 0)
        #expect(i.localeController.setLocale(1))
        let selector = RuneSelector.computed { i.text(hi) }
        #expect(selector.read() == "Hello")
        try i.catalog?.loadJSON(locale: 1, json: #"{"hello":"Bonjour"}"#)
        #expect(selector.read() == "Hello")
        i.localeController.invalidate()
        #expect(selector.read() == "Bonjour")
        let (_, reads) = trackedReads { i.text(hi) }
        #if !os(WASI)
        let switched = await Task.detached { i.localeController.setLocale(0) }.value
        #expect(switched)
        #else
        #expect(i.localeController.setLocale(0))
        #endif
        #expect(reads.changed())
        #expect(i.localeUntracked() == 0)
        #expect(i.localeRevision == 3)
    }

    @MainActor
    @Test func regionRebuildsOnlyAfterChanges() throws {
        let i = try Self.translator()
        try i.catalog?.loadJSON(locale: 1, json: #"{"hello":"Bonjour"}"#)
        let cache = MemoCache()
        let hi = I18nKey(index: 0)
        func build() -> El<Int> {
            region("greeting", cache: cache) { text(i.text(hi)) }
        }
        #expect(build().plainText == "Hello")
        #expect(build().memoRegionReused)
        #expect(i.localeController.setLocale(1))
        let new = build()
        #expect(new.plainText == "Bonjour")
        #expect(!new.memoRegionReused)
    }

    @MainActor
    @Test func platformOverridesAreNormalizedAndSkipSubsequentOSReads() {
        let rt = Runtime<Int>(state: 0, viewport: Vec2(80, 40)) { _, cx in
            text(cx.locale() ?? "").key("language")
        }
        let initial = rt.systemLanguages()
        #expect(!rt.syncOSLanguages { initial })
        #expect(rt.syncOSLanguages { [" zz-ZZ ", "en-GB", "zz-ZZ", ""] })
        #expect(!rt.syncOSLanguages { ["zz-ZZ", " en-GB"] })
        _ = rt.frame(at: 0)
        #expect(rt.element(byKey: "language")?.text == "zz-ZZ")
        #expect(rt.setLanguages([" de-DE ", "de-DE", "fr-FR"]))
        #expect(!rt.setLanguages(["de-DE", "fr-FR"]))
        var didRead = false
        let changed = rt.syncOSLanguages { didRead = true; return ["es"] }
        #expect(!didRead && !changed)
        #expect(!rt.receivePlatformLanguages(["pt"]))
        _ = rt.frame(at: 0.016)
        #expect(rt.element(byKey: "language")?.text == "de-DE")
        #expect(rt.systemLanguages() == ["de-DE", "fr-FR"])
    }

    @MainActor
    @Test func androidPreferenceChangesReachLanguageReads() {
        let rt = Runtime<Int>(state: 0, viewport: Vec2(80, 40)) { _, _ in el() }
        let source = AndroidHostSettings()
        let packet = Data(#"{"touch":true,"fontScale":1,"languages":["ja-JP","fr-FR","ja-JP"]}"#.utf8)
        _ = source.apply("systemSettings", data: packet, to: rt)
        #expect(rt.systemLanguages() == ["ja-JP", "fr-FR"])
        #expect(source.apply("systemSettings", data: packet, to: rt) == false)
        rt.setSystemLanguages(["oc"])
        _ = source.apply("systemSettings", data: packet, to: rt)
        #expect(rt.systemLanguages() == ["oc"])
    }
}
