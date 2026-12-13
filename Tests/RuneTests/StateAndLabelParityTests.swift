import Testing
@testable import Rune

@Suite("Handler state and label ownership")
struct StateAndLabelParityTests {
    @Test func reborrowingUsesTheApplicationSlotFirstAndWritesBackOnThrow() {
        enum Stop: Error { case stop }
        var first = 5
        var second = 9
        #expect(throws: Stop.self) {
            try StateAccess.two(&first, &second) { access in
                access.reborrow { nested in
                    nested.downcast(Int.self) { $0 += 1 }
                }
                try access.reborrow { nested in
                    try nested.downcast(Int.self) { n in
                        n *= 3
                        throw Stop.stop
                    }
                }
            }
        }
        #expect(first == 18)
        #expect(second == 9)
        let readable = StateRef(first, extra: second)
        #expect(readable.cast(Int.self) == first)
        #expect(readable.cast(String.self) == nil)
    }

    @Test func readOnlyResolversSeeTheLatestMutableSlots() {
        var app = 2
        var extra = "row"
        StateAccess.two(&app, &extra) { access in
            let earlier = access.asStateRef()
            access.downcast(Int.self) { $0 += 5 }
            access.downcast(String.self) { $0 += "-key" }
            let latest = access.asStateRef()
            #expect(earlier.cast(Int.self) == 2)
            #expect(latest.cast(Int.self) == 7)
            #expect(latest.cast(String.self) == "row-key")
            #expect(latest.cast(Double.self) == nil)
        }
        var second = 12
        StateAccess.two(&app, &second) { access in
            #expect(access.asStateRef().cast(Int.self) == 7)
        }
        var value: Any = "erased app"
        StateAccess.erased(&value) { access in
            #expect(access.asStateRef().cast(String.self) == "erased app")
        }
    }

    @Test func editMenuLabelsAndCodeGutterActions() {
        let labels = RuneLabels()
        for (key, text): (RuneLabel, String) in [
            (.expandFold(1), "Expand fold at line 1"),
            (.collapseFold(36), "Collapse fold at line 36"),
            (.substitutions, "Substitutions"),
            (.smartQuotes, "Smart Quotes"),
            (.smartDashes, "Smart Dashes"),
            (.textReplacement, "Text Replacement"),
            (.spellingAndGrammar, "Spelling and Grammar"),
            (.checkSpellingWhileTyping, "Check Spelling While Typing"),
        ] {
            #expect(labels.label(for: key) == text)
        }
        labels.setLabels { key in key == .expandFold(1) ? "Open" : nil }
        #expect(labels.label(for: .expandFold(1)) == "Open")
        #expect(labels.label(for: .expandFold(2)) == "Expand fold at line 2")
    }

    @Test func explicitSameLanguageTagAndEnglishFallbackRemainDistinct() {
        let labels = RuneLabels()
        labels.setLocale("es-ES")
        labels.setLabels { key in
            if case .language(let tag) = key { return tag }
            if case .close = key { return labels.locale }
            return nil
        }
        #expect(labels.named(.language("de")) == "de")
        #expect(labels.label(for: .close) == "es-ES")
        #expect(labels.label(for: .matchCount(3, 8)) == "3 of 8")
        #expect(labels.named(.matchCount(3, 8)) == nil)
        labels.setLabels(nil)
        #expect(labels.named(.language("de")) == nil)
        #expect(labels.label(for: .close) == "Close")
    }

    @Test func aReplacedTranslatorCanReadTheRegistryOnDeinit() {
        final class Translator: Sendable {
            let registry: RuneLabels
            init(_ registry: RuneLabels) { self.registry = registry }
            deinit { registry.setLocale(registry.label(for: .copy)) }
        }
        let labels = RuneLabels()
        labels.setLabels { [previous = Translator(labels)] _ in previous.registry.locale }
        labels.setLabels { _ in "new" }
        #expect(labels.locale == "new")
    }
}
