import Testing
@testable import RuneI18n

@Suite("Runtime and catalog language preference sources")
struct PreferredLanguagesTests {
    @Test func preferencesKeepTheirOSOrder() {
        var out = PreferredLanguages.normalize(["ja-JP", "  en-US  ", "", "ja-JP", "\t", "de-DE"])
        PreferredLanguages.pushTag(&out, " en-GB ")
        PreferredLanguages.pushTag(&out, "en-US")
        PreferredLanguages.pushTag(&out, " \n")
        #expect(out == ["ja-JP", "en-US", "de-DE", "en-GB"])
        #expect(PreferredLanguages.normalize([String]()).isEmpty)
    }

    @Test func osListsIgnoreTextAfterDoubleNullAndDecodeLossily() {
        let units = Array("zh-Hans-CN\0 en-US \0zh-Hans-CN\0\0fr-FR".utf16)
        #expect(PreferredLanguages.parseWideMultiSZ(units) == ["zh-Hans-CN", "en-US"])
        #expect(PreferredLanguages.parseWideMultiSZ(Array("de-DE".utf16)) == ["de-DE"])
        #expect(PreferredLanguages.parseWideMultiSZ([0xD800, 0]) == ["�"])
        #expect(PreferredLanguages.parseWideMultiSZ([0, 0]).isEmpty)
        #expect(PreferredLanguages.parseWideMultiSZ([]).isEmpty)
    }

    @Test func messageLanguagesPrecedeLocaleVariables() {
        let env = ["LANGUAGE": "sr_RS:hu_HU.UTF-8", "LC_ALL": "POSIX",
                   "LC_MESSAGES": "en_GB.UTF-8", "LANG": "sr_RS.UTF-8@latin"]
        #expect(PreferredLanguages.posixLanguages { env[$0] } == ["sr-RS", "hu-HU", "en-GB"])
        #expect(posixLanguages { _ in nil }.isEmpty)
        #expect(posixLanguages { $0 == "LANG" ? "C.UTF-8" : nil }.isEmpty)
    }
}
