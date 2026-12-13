import Foundation
import Testing
@testable import Rune
import RuneI18n

@MainActor
@Suite("Android system and per-application languages")
struct AndroidLanguageParityTests {
    @Test func applicationTagsTakePriorityKeepingTheFirstSpelling() {
        #expect(PlatformLanguages.parseBCP47TagList(" de-DE , , en-US , DE-de ") == ["de-DE", "en-US"])
        #expect(PlatformLanguages.mergeBCP47TagLists("fr, en-US", "de-DE, en-us, fr, es-ES") ==
                ["fr", "en-US", "de-DE", "es-ES"])
        #expect(PlatformLanguages.mergeBCP47TagLists("", "de-DE, en-US") == ["de-DE", "en-US"])
        #expect(PlatformLanguages.mergeBCP47TagLists("fr-FR", "") == ["fr-FR"])
        #expect(PlatformLanguages.mergeBCP47TagLists(", ,", ",") == [])
    }

    @Test func snapshotAndInWindowReadsStayOrderedAcrossConfigurationChanges() {
        let previous = PreferredLanguages.androidLanguages
        defer {
            if let previous { PreferredLanguages.setAndroidLanguages(previous) }
            else { PreferredLanguages.clearAndroidLanguages() }
        }
        PreferredLanguages.clearAndroidLanguages()
        #expect(PlatformLanguages.androidLanguages == nil)
        let first = PlatformLanguages.setAndroidLanguagesFromTags("de-DE,en-US")
        #expect(PreferredLanguages.androidLanguages == first)
        let runtime = Runtime<Int>(state: 0, viewport: Vec2(200, 80)) { _, cx in
            col().child(text(cx.locale() ?? "").key("locale"))
                .child(text(cx.systemLanguages().joined(separator: ",")).key("languages"))
        }
        _ = runtime.syncOSLanguages { PlatformLanguages.androidLanguages ?? [] }
        _ = runtime.frame(at: 0)
        #expect(runtime.element(byKey: "locale")?.text == "de-DE")
        #expect(runtime.element(byKey: "languages")?.text == "de-DE,en-US")
        let next = PreferredLanguages.setAndroidLanguagesMerged("fr, de-DE", "DE-DE,en-US,fr")
        #expect(PlatformLanguages.androidLanguages == next)
        let settings = AndroidHostSettings()
        let packet = Data(#"{"touch":true,"fontScale":1,"languages":["fr","de-DE","DE-DE","en-US","fr"]}"#.utf8)
        #expect(settings.apply("systemSettings", data: packet, to: runtime) == true)
        _ = runtime.frame(at: 1 / 60)
        #expect(runtime.element(byKey: "locale")?.text == "fr")
        #expect(runtime.element(byKey: "languages")?.text == "fr,de-DE,en-US")
        #expect(settings.apply("systemSettings", data: packet, to: runtime) == false)
        runtime.setLanguages(["pt-BR", "pt-br"])
        _ = settings.apply("systemSettings", data: packet, to: runtime)
        #expect(runtime.systemLanguages() == ["pt-BR"])
        #expect(PlatformLanguages.androidLanguages == ["fr", "de-DE", "en-US"])
    }
}
