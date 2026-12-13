import Foundation
import Testing
@testable import RuneI18n

@Suite("Deferred message publication and language fallback")
struct CatalogPublicationTests {
    private func catalog(_ tags: [String]) -> Catalog {
        Catalog(keys: ["a", "b"], plurals: [], pluralForms: [],
                locales: tags.map { LocaleInfo($0) },
                messages: tags.map { _ in Messages.later() })
    }

    @Test func onlyWinningInitializerRunsAndFailedParseCanRetry() throws {
        let c = catalog(["en", "de", "fr"])
        try c.loadJSON(locale: 0, json: #"{"a":"source"}"#)
        #expect(throws: I18nError.self) {
            try c.loadJSON(locale: 1, json: #"{"a":"malformed""#)
        }
        #expect(!c.present(1))
        try c.loadJSON(locale: 1, json: #"{"a":"Eins","b":"Zwei"}"#)
        try c.loadJSON(locale: 1, json: "invalid")
        try c.loadBlob(locale: 1, text: "bad", spans: [])
        #expect(c.messages[1].get(0) == "Eins")
        let (text, spans) = Catalog.blob(keys: c.keys, message: { $0 == "a" ? "Un" : "Deux" })
        try c.loadBlob(locale: 2, text: text, spans: spans)
        try c.loadJSON(locale: 2, json: "invalid")
        #expect(c.messages[2].get(1) == "Deux")
        let published = c.messages[2].publishOnce { Issue.record("losing slot initialized twice"); return ("", []) }
        #expect(!published)
    }

    #if !os(WASI)
    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func increment() { lock.withLock { value += 1 } }
        var count: Int { lock.withLock { value } }
    }

    @Test func concurrentPublicationAndLocaleSwitchUseCompleteSnapshots() async throws {
        let slot = Messages.later()
        let initialized = Counter()
        let c = catalog(["en"])
        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0..<64 {
                group.addTask {
                    slot.publishOnce {
                        initialized.increment()
                        return Catalog.blob(keys: ["a", "b"], message: { _ in "\(index)" })
                    }
                    try c.loadJSON(locale: 0, json: #"{"a":"\#(index)","b":"\#(index)"}"#)
                }
            }
            try await group.waitForAll()
        }
        #expect(initialized.count == 1)
        for published in [slot, c.messages[0]] {
            #expect(published.present())
            let first = try #require(published.get(0))
            #expect(published.get(1) == first)
            #expect((0..<64).contains(Int(first) ?? -1))
        }

        let app = I18n(locale: "en", catalogs: ["en", "fr"].map { tag in
            Catalog(locale: LocaleInfo(tag), entries: [
                "items": .plural([.one: Template("\(tag)-one"), .other: Template("\(tag)-other")])
            ])
        })
        let hits = Counter()
        await withTaskGroup(of: Void.self) { group in
            for worker in 0..<8 {
                group.addTask {
                    for n in 0..<500 {
                        if worker < 4 { _ = app.localeController.setLocale(n % 2) }
                        let value = app.plural("items", count: 0)
                        if value == "fr-one" || value == "en-other" { hits.increment() }
                    }
                }
            }
        }
        #expect(hits.count == 4000)
    }
    #endif

    @Test func duplicatesSourceAndInvalidTagsDoNotCreateCyclesOrFalseMatches() {
        let c = catalog(["en-US", "en", "en-GB", "fr", "fr", "fr-CA", "fr_CA"])
        #expect(c.fallbackChain(0) == [0])
        #expect(c.fallbackChain(1) == [1, 0])
        #expect(c.fallbackChain(2) == [2, 1, 0])
        #expect(c.fallbackChain(5) == [5, 3, 0])
        #expect(c.fallbackChain(6) == [6, 3, 0])
        #expect(c.fallbackChain(.max) == [0])
        #expect(catalog([]).fallbackChain(0).isEmpty)
        #expect(negotiate(["en--US", "fr_CA"], supported: ["en-US", "fr"]) == 1)
        #expect(negotiate(["zh_HK"], supported: ["zh-CN", "zh-Hant"]) == 1)
        #expect(negotiate(["pa-PK"], supported: ["pa", "pa-Arab-PK"]) == 1)
        #expect(negotiate(["pa-IN"], supported: ["pa-Arab-PK"]) == nil)
        #expect(negotiate(["bo"], supported: ["bo-Latn", "bo-Tibt"]) == 1)
        #expect(negotiate(["en"], supported: ["en-US", "en"]) == 1)
    }

    @Test func browserTripleIsExplicitInCrossBuilds() {
        #expect(I18nCodegen.isBrowserTarget("wasm32-unknown-unknown"))
        for other in ["", "wasm32", "wasm32-wasi", "wasm32-unknown-wasip1", "wasm32-unknown-wasi",
                      "wasm32-unknown-emscripten", "wasm64-unknown-unknown", "x86_64-unknown-linux-gnu"] {
            #expect(!I18nCodegen.isBrowserTarget(other), "\(other)")
        }
    }

    @Test func compiledBlobsAndRuntimeJSONHaveTheSameRTLBoundaries() throws {
        let locales = [
            I18nManifestLocale(id: "en"), I18nManifestLocale(id: "fr"),
            I18nManifestLocale(id: "fr_ca", tag: "fr-CA"),
            I18nManifestLocale(id: "ar", rtl: true),
            I18nManifestLocale(id: "ar_eg", tag: "ar-EG", rtl: true),
            I18nManifestLocale(id: "pa"),
            I18nManifestLocale(id: "pa_arab", tag: "pa-Arab", rtl: true)
        ]
        let messages = [
            "en": ["hello": "Hello", "bye": "Goodbye", "docs.one": "one doc", "docs.other": "docs",
                   "files.one": "one file", "files.other": "files", "notes.one": "one note", "notes.other": "notes"],
            "fr": ["hello": "Bonjour"], "fr_ca": ["bye": "Salut"],
            "ar": ["hello": "مرحبا", "docs.one": "مستند", "files.other": "ملفات"],
            "ar_eg": [:], "pa": ["hello": "ਸਤ ਸ੍ਰੀ ਅਕਾਲ"], "pa_arab": [:]
        ]
        let output = try I18nCodegen.compile(manifest: I18nManifest(locales: locales),
                                             messagesByLocale: messages)
        let forms: [[UInt32]] = output.plurals.map { base in
            PluralCategory.allCases.map { category in
                output.keys.firstIndex(of: base + "." + category.rawValue).map { UInt32($0) } ?? .max
            }
        }
        for fromJSON in [false, true] {
            let c = Catalog(keys: output.keys, plurals: output.plurals, pluralForms: forms,
                            locales: locales.map { LocaleInfo(id: $0.id, tag: $0.tag, label: $0.label, rtl: $0.rtl) },
                            messages: locales.map { _ in .later() })
            for (index, locale) in locales.enumerated() {
                if fromJSON {
                    let data = try JSONEncoder().encode(messages[locale.id])
                    try c.loadJSON(locale: index, json: String(decoding: data, as: UTF8.self))
                } else {
                    let blob = try #require(output.blobsByLocale[locale.id])
                    try c.loadBlob(locale: index, text: blob.text, spans: blob.spans)
                }
            }
            let app = I18n(catalog: c)
            #expect(app.textIn(2, I18nKey("hello")) == "Bonjour")
            #expect(app.textIn(2, I18nKey("bye")) == "Salut")
            #expect(app.textIn(4, I18nKey("hello")) == "مرحبا")
            #expect(app.textIn(4, I18nKey("bye")) == "\u{2066}Goodbye\u{2069}")
            #expect(app.textIn(6, I18nKey("hello")) == "\u{2066}ਸਤ ਸ੍ਰੀ ਅਕਾਲ\u{2069}")
            #expect(app.localeController.setLocale(4))
            #expect(app.pluralForm(I18nPluralKey("files"), category: .one) == "ملفات")
            #expect(app.pluralForm(I18nPluralKey("docs"), category: .one) == "مستند")
            #expect(app.pluralForm(I18nPluralKey("notes"), category: .one) == "\u{2066}one note\u{2069}")
            #expect(app.pluralForm(I18nPluralKey("notes"), category: .other) == "\u{2066}notes\u{2069}")
        }
    }

    @Test func rtlSourceNeverInjectedAsLTR() throws {
        let c = catalog(["ar", "ar-EG"])
        try c.loadJSON(locale: 0, json: #"{"a":"عربي"}"#)
        try c.loadJSON(locale: 1, json: "{}")
        #expect(c.messages[1].get(0) == nil)
        #expect(I18n(catalog: c).textIn(1, I18nKey(index: 0)) == "عربي")
    }
}
