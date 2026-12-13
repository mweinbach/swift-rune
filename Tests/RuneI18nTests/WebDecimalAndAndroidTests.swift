import Testing
@testable import RuneI18n

@Suite("Browser decimals and Android language snapshots")
struct WebDecimalAndAndroidTests {
    @MainActor @Test func androidStoreConsultsFallbackOnlyBeforeFirstSync() {
        let old = PreferredLanguages.androidLanguages
        defer {
            if let old { PreferredLanguages.setAndroidLanguages(old) }
            else { PreferredLanguages.clearAndroidLanguages() }
        }
        PreferredLanguages.clearAndroidLanguages()
        var read = 0
        func current() -> [String] {
            PreferredLanguages.androidLanguages {
                read += 1
                return ["en-US"]
            }
        }
        #expect(current() == ["en-US"])
        #expect(PreferredLanguages.setAndroidLanguagesMerged("ja-JP,,zh-Hant, de-de", "JA-jp, en-US, DE-DE") ==
                ["ja-JP", "zh-Hant", "de-de", "en-US"])
        #expect(current() == ["ja-JP", "zh-Hant", "de-de", "en-US"])
        PreferredLanguages.setAndroidLanguagesFromTags(", fr-CA , , FR-ca")
        #expect(current() == ["fr-CA"])
        PreferredLanguages.setAndroidLanguages([])
        #expect(current().isEmpty)
        #expect(read == 1)
    }

    @Test func tagNormalizationRetainsFirstSpellingAndPOSIXOrder() {
        let normalized = PreferredLanguages.normalize([" ZH-Hant ","zh-hant", "de-de", "De-DE", "", "Á", "á"])
        #expect(normalized == ["ZH-Hant", "de-de", "Á", "á"])
        let environment = ["LANGUAGE": "en_GB:FR-fr:fr_FR.UTF-8", "LANG": "EN_gb.utf8"]
        #expect(PreferredLanguages.posixLanguages { environment[$0] } == ["en-GB", "FR-fr"])
        #expect(PreferredLanguages.parseWideMultiSZ(Array("fr-FR\0FR-fr\0de-DE\0".utf16)) == ["fr-FR", "de-DE"])
    }

    @Test func exactBrowserConstructorsAndMalformedUTF8() throws {
        for (input, expected) in [
            ("+000.0200", "+000.0200"), ("-.1", "-0.1"), ("005.20e0", "005.20"),
            ("-000.000e+25", "-000.000"), ("-1.230e-4", "-0.000123"),
            ("+100.20e2", "+10020"), ("1200e-3", "1.2"), (".50E1", "5")
        ] {
            let value = try FixedDecimal.tryFromStr(input)
            #expect(value.description == expected)
            #expect(try FixedDecimal.tryFromUTF8(Array(input.utf8)) == value)
        }
        #expect(FixedDecimal().isZero)
        #expect(try FixedDecimal.tryFromStr("-0.00").isZero)
        #expect(try !FixedDecimal.tryFromStr("0.01").isZero)
        #expect(throws: DecimalParseError.self) { try FixedDecimal.tryFromUTF8([0xff]) }
        for bad in [".", "1.", "-1.e2", "+", "1e", "1e1001", "1e-1001", "1.0.0", " 5", "+.e2", "e1", "1e2e0"] {
            #expect(throws: DecimalParseError.self) { try FixedDecimal.tryFromStr(bad) }
        }
    }

    @Test func preserveVisiblePluralDigitsAndRootGrouping() throws {
        #expect(WebIntl.pluralOperand(UInt64.max) == "1551615")
        #expect(WebIntl.pluralOperand(9_007_199_254_740_991 as UInt64) == "9007199254740991")
        for (input, operand, digits) in [
            ("10000001", "1000001", 0), ("-3.020", "3.020", 3),
            ("000000001234567890.12340", "1890.0340", 4),
            ("1.000000000000000", "1.000", 3),
            ("9.500000000000000", "9.500", 3),
        ] {
            let reduced = WebIntl.pluralOperand(try FixedDecimal.tryFromStr(input))
            #expect(reduced.text == operand)
            #expect(reduced.digits == digits)
        }
        #expect(WebIntl.root(FixedDecimal(Int64.min)) == "-9,223,372,036,854,775,808")
        #expect(try WebIntl.root(FixedDecimal.tryFromStr("+00012.3400")) == "+00,012.3400")
    }
}
