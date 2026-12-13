import Testing
@testable import Rune

@Suite struct WebFamilyFallbackTests {
    @Test func browserSlotsPreserveHostFamilyChoices() {
        #expect(FontFamily.systemUI.browserStack(sans: "", mono: "") == "")
        #expect(FontFamily.monospace.browserStack(sans: "", mono: "") == "")
        #expect(FontFamily.systemMono.browserStack(sans: "Geist", mono: "UI-Monospace") == "UI-Monospace")
        #expect(FontFamily.monospace.browserStack(sans: "Geist", mono: "JetBrains Mono") == "JetBrains Mono")
        #expect(FontFamily.custom("Georgia, serif").browserStack(sans: "Geist", mono: "M") == "Georgia, serif, Geist")
    }

    @Test func demandOnlyCountsTheAuthoredStack() {
        #expect(FontFamily.systemUI.browserNamesInter(sans: "Geist, 'iNtEr'", mono: "IBM Plex Mono"))
        #expect(!FontFamily.custom("Geist").browserNamesInter(sans: "Inter", mono: ""))
        #expect(!FontFamily.custom("'Geist, Inter'").browserNamesInter(sans: "Inter", mono: ""))
        #expect(!FontFamily.systemUI.browserNamesInter(sans: "Inter Tight", mono: "Inter"))
        #expect(FontFamily.custom("  Inter  ").browserNamesInter(sans: "", mono: ""))
        #expect(FontFamily.monospace.browserNamesInter(sans: "Inter", mono: "ui-monospace"))
        #expect(!FontFamily.systemMono.browserNamesInter(sans: "Inter", mono: "ui-monospace, Plex"))
        #expect(FontFamily.systemMono.browserNamesInter(sans: "", mono: "Plex, Inter"))
    }

    @Test func resolvedHostAliasesCannotSplitOrTruncateTheCSSStack() {
        let source = #""Page, Face", -apple-system, BlinkMacSystemFont, system-ui, "serif", Rune Platform"#
        #expect(FontFamily.browserCSSStack(source, resolved: FontFamily.candidates(in: source)) ==
            #""Page, Face", -apple-system, BlinkMacSystemFont, system-ui, "serif""#)
        let names = ["  Weird \"Font\"\\\n;body{} ", "weird \"font\"\\;body{}", "Ru\0ne", "Rune Platform",
                     "SANS-SERIF", "sans-serif", "ui-monospace", "JetBrains Mono"]
        #expect(FontFamily.browserCSSStack("", resolved: names) ==
            #""Weird \"Font\"\\;body{}", "Rune", SANS-SERIF, ui-monospace, "JetBrains Mono""#)
        #expect(FontFamily.browserCSSStack("", resolved: []) == "")
    }
}
