import Testing
@testable import RuneI18n

@Suite("Value and shared language controllers")
struct LocaleControllerTests {
    private func make() -> I18n {
        I18n(locale: "en", catalogs: [
            Catalog(locale: LocaleInfo("en"), entries: ["title": .single(Template("Hello"))]),
            Catalog(locale: LocaleInfo("fr"), entries: ["title": .single(Template("Bonjour"))])
        ])
    }

    @Test func ordinaryCopiesRemainIndependent() {
        let source = make()
        var copy = source
        let original = source.localeToken()
        #expect(copy.localeToken() == original)
        let unchanged = copy.setLocale(0)
        #expect(!unchanged)
        #expect(copy.localeToken() == original)
        copy.setLocale("fr")
        #expect(copy.localeToken() != original)
        #expect(source.localeRevision == 0)
        #expect(copy.localeRevision == 1)
        #expect(source.t("title") == "Hello")
        #expect(copy.t("title") == "Bonjour")
        var another = copy
        another.invalidate()
        #expect(another.localeRevision == 2)
        #expect(copy.localeRevision == 1)
    }

    @Test func oneControllerPublishesUntilACopyDetaches() {
        let source = make()
        let controller = source.localeController
        var preview = source
        #expect(controller.setLocale("fr"))
        #expect(preview.locale() == 1 && source.locale() == 1)
        #expect(preview.t("title") == "Bonjour")
        let changed = preview.setLocale(0)
        #expect(changed)
        #expect(preview.t("title") == "Hello")
        #expect(source.t("title") == "Bonjour")
        #expect(controller.setLocale(0))
        controller.invalidate()
        #expect(source.localeRevision == 3)
        #expect(preview.localeRevision == 2)
    }

    @Test func tokenDoesNotKeepLanguageStorageAlive() {
        var translator: I18n? = make()
        let token = translator!.localeToken()
        translator!.localeController.invalidate()
        #expect(token.version == 1)
        translator = nil
        #expect(token.version == .max)
    }
}
