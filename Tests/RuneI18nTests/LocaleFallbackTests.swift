import Testing
@testable import RuneI18n

@Suite struct LocaleFallbackTests {
    @Test func exactRegionAndLanguageOutrankLikelyMatches() {
        #expect(negotiate(["pt-BR"], supported: ["pt-PT", "pt", "pt-BR"]) == 2)
        #expect(negotiate(["pt-BR"], supported: ["pt-PT", "pt"]) == 1)
        #expect(negotiate(["nn-SE"], supported: ["nb-NO", "nn-NO"]) == 1)
        #expect(negotiate(["no"], supported: ["nb", "no"]) == 1)
        #expect(negotiate(["en_US"], supported: ["en", "en-US"]) == 1)
    }

    @Test func dictionaryParentAndSource() {
        let translator = I18n(locale: "zh-Hant-HK", catalogs: [
            Catalog(locale: LocaleInfo("en"), entries: ["fallback": .single(Template("source"))]),
            Catalog(locale: LocaleInfo("zh"), entries: ["short": .single(Template("language"))]),
            Catalog(locale: LocaleInfo("zh-Hant"), entries: ["title": .single(Template("script"))]),
        ])
        #expect(translator.t("title") == "script")
        #expect(translator.t("short") == "language")
        #expect(translator.t("fallback") == "source")
        #expect(LocaleFallback.chains(["en", "zh", "ZH_Hant", "zh-Hant-HK-u-ca"])[3] == [3, 2, 1, 0])
    }

    @Test func deferredParentsAndPluralOrder() throws {
        let catalog = Catalog(
            keys: ["files.one", "files.other", "title"], plurals: ["files"],
            pluralForms: [[.max, 0, .max, .max, .max, 1]],
            locales: [LocaleInfo("en"), LocaleInfo("zh"), LocaleInfo("zh-Hant"), LocaleInfo("zh-Hant-HK")],
            messages: (0..<4).map { _ in Messages.later() }
        )
        var translator = I18n(catalog: catalog)
        try catalog.loadJSON(locale: 0, json: #"{"title":"source","files.one":"one file"}"#)
        try catalog.loadJSON(locale: 1, json: #"{"title":"language","files.one":"one"}"#)
        try catalog.loadJSON(locale: 2, json: #"{"title":"script","files.other":"many"}"#)
        let changed = translator.setLocale(3)
        #expect(changed)
        let repeated = translator.setLocale(3)
        #expect(!repeated)
        #expect(translator.localeRevision == 1)
        #expect(translator.t("title") == "script")
        #expect(translator.pluralForm(PluralKey(index: 0), category: .one) == "many")
        #expect(translator.textIn(99, Key(index: 2)) == "source")
        try catalog.loadJSON(locale: 3, json: #"{"title":"regional"}"#)
        translator.invalidate()
        #expect(translator.localeRevision == 2)
        #expect(translator.t("title") == "regional")
    }

    @Test func rtlParentIsNotShadowedByIsolatedSource() throws {
        let catalog = Catalog(keys: ["title"], plurals: [], pluralForms: [],
            locales: [LocaleInfo("en"), LocaleInfo("ar"), LocaleInfo("ar-EG")],
            messages: [Messages.later(), Messages.later(), Messages.later()])
        try catalog.loadJSON(locale: 0, json: #"{"title":"source"}"#)
        try catalog.loadJSON(locale: 1, json: #"{"title":"عنوان"}"#)
        try catalog.loadJSON(locale: 2, json: "{}")
        #expect(I18n(catalog: catalog).textIn(2, Key(index: 0)) == "عنوان")
    }
}
