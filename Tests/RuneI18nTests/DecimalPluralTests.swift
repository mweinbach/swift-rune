import Foundation
import RuneI18n
import Testing

@Suite("Signed and fixed-decimal plural forms")
struct DecimalPluralTests {
    @Test func signedBoundsNeverLosePrecision() {
        let values: [Int64] = [.min, .min + 1, -1_000_000, -21, -11, -5, -2, -1, 0, 1, 2, 5, 11, 21, .max]
        let checks: [(String, PluralCategory, PluralCategory)] = [
            ("en-US", .other, .other), ("fr", .other, .many), ("ru", .many, .many),
            ("pl", .many, .many), ("ar", .few, .other)
        ]
        for (tag, min, million) in checks {
            let formats = LocaleFormats(tag)
            #expect(formats.pluralI64(.min) == min)
            #expect(formats.pluralI64(-1_000_000) == million)
            for n in values {
                #expect(formats.pluralI64(n) == formats.plural(n.magnitude))
                #expect(formats.pluralI64(n) == formats.pluralDecimal(FixedDecimal(n)))
            }
            #expect(formats.plural(UInt64.max) == formats.pluralDecimal(FixedDecimal(UInt64.max)))
        }
        #expect(LocaleFormats("en").integer(.min) == "-9,223,372,036,854,775,808")
        #expect(LocaleFormats("en").integer(.max) == "9,223,372,036,854,775,807")
    }

    @Test func visibleDigitsSignAndModulo() throws {
        let checks: [(String, PluralCategory, String)] = [
            ("en", .one, "1 -1"),
            ("en", .other, "1.0 1.00 -1.0 1.5 -1.5 0 0.0 -0 -0.0"),
            ("fr", .one, "0 0.0 0.5 1 1.0 1.5 -1 -1.5"),
            ("fr", .many, "1000000 -1000000 123456789123456789123456789000000"),
            ("fr", .other, "2 2.0 1000000.0"),
            ("ru", .one, "1 -1 21 123456789012345678901234567890123456789021"),
            ("ru", .few, "2 -2 22"),
            ("ru", .other, "1.0 1.5 -1.0 2.0 5.0 0.0 21.0"),
            ("ru", .many, "0 5 11 10000000000000000000000000000000000000011"),
            ("ar", .zero, "0 0.0 -0.0"), ("ar", .one, "1 1.0 -1.0"),
            ("ar", .two, "2 2.0"), ("ar", .few, "3.0 -10.0"),
            ("ar", .many, "11 11.0"), ("ar", .other, "1.5 2.5 3.5 11.5 100 100.0"),
            ("hr", .one, "0.1 0.21"), ("hr", .few, "0.2"),
            ("hr", .other, "0.10 0.20 0.11 1.0"),
            ("is", .one, "1.0 0.1 0.10 0.10000000000000000000000"), ("is", .other, "0.2 0.11"),
            ("lt", .many, "1.50 2.5 0.1000000000000000000000"), ("lt", .one, "1.0"),
            ("lv", .zero, "0.11 11.0"), ("lv", .one, "0.111 0.1 21"),
            ("pl", .other, "1.0 2.0 0.1"), ("cy", .few, "3 3.0"),
            ("ja", .other, "0 1 2 1.0"), ("pt-PT", .other, "0.0 1.0"),
        ]
        for (tag, expected, samples) in checks {
            let formats = LocaleFormats(tag)
            for sample in samples.split(separator: " ") {
                let value = try #require(FixedDecimal(String(sample)))
                #expect(value.description == sample)
                #expect(formats.pluralDecimal(value) == expected, "\(tag) \(sample)")
            }
        }
    }

    @Test func exactFormattingAndRoundTrip() throws {
        let en = LocaleFormats("en"), de = LocaleFormats("de")
        let sample = try #require(FixedDecimal("1234.50"))
        let negative = try #require(FixedDecimal("-1.50"))
        #expect(en.formatDecimal(sample) == "1,234.50")
        #expect(de.formatDecimal(sample) == "1.234,50")
        #expect(en.formatDecimal(negative) == "-1.50")
        #expect(de.formatDecimal(negative) == "-1,50")
        #expect(FixedDecimal("1.000e2")?.description == "100.0")
        #expect(FixedDecimal("-1.230e-4")?.description == "-0.0001230")
        #expect(FixedDecimal("+0.00")?.description == "+0.00")
        let big = try #require(FixedDecimal("123456789012345678901234567890123456789.0000000100"))
        #expect(en.formatDecimal(big) == "123,456,789,012,345,678,901,234,567,890,123,456,789.0000000100")
        #expect(LocaleFormats("en-IN").formatDecimal(FixedDecimal(12345678)) == "1,23,45,678")
        #expect(LocaleFormats("invalid **").formatDecimal(sample) == LocaleFormats.root.formatDecimal(sample))
        #expect(try JSONDecoder().decode(FixedDecimal.self, from: JSONEncoder().encode(big)) == big)
        for invalid in ["", ".", "-", "+", "-+1", " 1", "01e", "1e--1", "1.0.0",
                        "9e999999", "1e-32769", "NaN", "inf", "∞", "１２"] {
            #expect(FixedDecimal(invalid) == nil, "\(invalid)")
        }
        #expect(en.decimal(-1.005, maxFraction: 2) == "-1.01")
        #expect(en.decimal(9.995, maxFraction: 2) == "10")
        #expect(en.decimal(0.005, maxFraction: 2) == "0.01")
        #expect(en.decimal(1.2e-14, maxFraction: 20) == "0.000000000000012")
        #expect(en.decimal(1.2e21, maxFraction: 0) == "1,200,000,000,000,000,000,000")
        #expect(en.decimal(1.1, maxFraction: .max) == "1.1")
    }

    @Test func generatedAndDynamicCatalogs() throws {
        let locales = ["en-US", "fr", "ru", "ar"].map { LocaleInfo($0) }
        let catalog = Catalog(
            keys: ["temp.few", "temp.many", "temp.one", "temp.other", "temp.two", "temp.zero"],
            plurals: ["temp"], pluralForms: [[5, 2, 4, 0, 1, 3]],
            locales: locales, messages: locales.map { _ in Messages.later() }
        )
        let source = #"{"temp":{"one":"one:{{count}} {{unit}}","other":"other:{{count}} {{unit}}"}}"#
        try catalog.loadJSON(locale: 0, json: #"{"temp.one":"one:{{count}} {{unit}}","temp.other":"other:{{count}} {{unit}}"}"#)
        for (i, tag) in ["en", "fr", "ru", "ar"].enumerated().dropFirst() {
            let forms = Dictionary(uniqueKeysWithValues: PluralCategory.allCases.map {
                ("temp." + $0.rawValue, "\(tag)-\($0.rawValue):{{count}}")
            })
            let data = try JSONEncoder().encode(forms)
            try catalog.loadJSON(locale: i, json: String(decoding: data, as: UTF8.self))
        }
        let i = I18n(catalog: catalog)
        let temp = I18nPluralKey(index: 0)
        let d = try #require(FixedDecimal("1.0"))
        let half = try #require(FixedDecimal("1.50"))
        #expect(i.pluralI64(temp, count: -1) == "one:{{count}} {{unit}}")
        #expect(i.pluralDecimal(temp, count: d) == "other:{{count}} {{unit}}")
        #expect(i.pluralFormatI64(temp, count: .min, args: ["unit": "°C"]) == "other:\(Int64.min) °C")
        #expect(i.pluralFormatI64(temp, count: -1234, args: ["unit": "°C", "count": i.integer(-1234)]) == "other:-1,234 °C")
        #expect(i.pluralFormatDecimal(temp, count: d, args: ["unit": "°C"]) == "other:1.0 °C")
        #expect(i.localeController.setLocale(1))
        #expect(i.pluralFormatDecimal(temp, count: d) == "fr-one:1.0")
        #expect(i.pluralFormatDecimal(temp, count: half, args: ["count": i.formatDecimal(half)]) == "fr-one:1,50")
        #expect(i.pluralFormatI64(temp, count: -1_000_000) == "fr-many:-1000000")
        #expect(i.localeController.setLocale(2))
        #expect(i.pluralFormatI64(temp, count: -2) == "ru-few:-2")
        #expect(i.pluralFormatDecimal(temp, count: d) == "ru-other:1.0")
        #expect(i.localeController.setLocale(3))
        #expect(i.pluralFormatI64(temp, count: 0) == "ar-zero:0")
        #expect(i.pluralFormatI64(temp, count: -2) == "ar-two:-2")
        #expect(i.pluralFormatI64(temp, count: .min) == "ar-few:\(Int64.min)")
        #expect(i.pluralFormatDecimal(temp, count: d) == "ar-one:1.0")
        let dynamic = try Catalog.fromJSON(locale: "en", data: Data(source.utf8))
        let app = I18n(locale: "en", fallback: "en", catalogs: [dynamic])
        #expect(app.plural("temp", count: d, args: ["unit": "°C"]) == "other:1.0 °C")
        #expect(app.pluralDecimal(I18nPluralKey("temp"), count: d) == "other:{{count}} {{unit}}")
    }
}
