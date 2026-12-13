import Foundation
import Testing
@testable import Rune

@Suite("Literal names and CSS system monospace lists")
struct NamedFamilyListTests {
    @Test func expansionAndLazyLookupRespectCSSQuoting() {
        let engine = TextSystem(config: FontConfig().families("Inter", "Inter"))
        func candidates(_ css: String, _ mono: [String] = ["SF Mono", "Menlo"]) -> [String] {
            FontFamily.candidates(in: FontFamily.custom(css).stack(sans: "Inter", mono: "Inter", system: mono))
        }
        #expect(candidates("MissingFont, ui-monospace") == ["MissingFont", "SF Mono", "Menlo", "Inter"])
        #expect(candidates("Inter, UI-MONOSPACE").prefix(3) == ["Inter", "SF Mono", "Menlo"])
        #expect(candidates("MissingFont, ui-monospace", []) == ["MissingFont", "Inter"])
        #expect(candidates("ui-monospace") == ["ui-monospace", "Inter"])
        #expect(candidates(".SF NS") == [".SF NS", "Inter"])
        #expect(candidates("MissingFont, monospace") == ["MissingFont", "monospace", "Inter"])
        for css in ["ui-monospace, Inter", "Inter, UI-MONOSPACE", "MissingFont, ui-monospace"] {
            #expect(engine.needsSystemMono(.custom(css), monoSpan: false))
        }
        for css in ["ui-monospace", "'ui-monospace', Inter", "\"ui-monospace\", Inter",
                    "MissingFont, monospace", "Inter"] {
            #expect(!engine.needsSystemMono(.custom(css), monoSpan: false))
        }
        for css in ["'ui-monospace', Inter", "\"ui-monospace\", Inter"] {
            #expect(candidates(css).first == "ui-monospace")
            #expect(FontFamily.namedCandidates(in: css, singleLiteral: true) == ["ui-monospace", "Inter"])
        }
        #expect(FontFamily.namedCandidates(in: "ui-monospace, Inter", singleLiteral: true) == ["Inter"])
        #expect(FontFamily.namedCandidates(in: "ui-monospace", singleLiteral: true) == ["ui-monospace"])
        let inherited = TextSystem(config: FontConfig().families("ui-monospace, Inter", "Inter"))
        #expect(inherited.needsSystemMono(.custom("Inter"), monoSpan: false))
        let code = TextSystem(config: FontConfig().families("Inter", "ui-monospace, Inter"))
        #expect(!code.needsSystemMono(.custom("Inter"), monoSpan: false))
        #expect(code.needsSystemMono(.custom("Inter"), monoSpan: true))
    }

    #if !os(WASI)
    @Test func orderedCoverageSelectsOnlyNamedFamiliesAndRetainsSubsets() throws {
        let a = try FullFontFaceTests.subset(0xe123, 689)
        let b = try FullFontFaceTests.subset(0xe124, 292)
        let inter = try Data(contentsOf: #require(DefaultFonts.fontURL(named: "Inter-Regular")))
        var selection = LocalFontSelection()
        #expect(selection.add(inter) == ["Inter"])
        #expect(selection.add(a) == ["Puaux"])
        #expect(selection.add(b) == ["Puaux"])
        selection.faces["puaux"]?[1] = .init(name: "Puaux", nativeName: "second",
            weight: 400, italic: false, variable: false, fixedPitch: false, color: true, source: InstalledFontFace(b, index: 0))
        func coverage(_ css: String) -> FamilyCoverage {
            let stack = FontFamily.custom(css).stack(sans: "Inter", mono: "Inter", system: ["Puaux"])
            return selection.coverage(in: stack, weight: 400, italic: false)
        }
        let first = coverage("Missing, ui-monospace")
        #expect(first.families == ["Puaux", "Inter"])
        #expect(first.colorFamilies == ["Puaux"])
        #expect(first.covers("\u{e123}"))
        #expect(!first.covers("\u{e123}", colorOnly: true))
        #expect(first.covers("\u{e124}", colorOnly: true))
        #expect(first.covers("c"))
        #expect(!first.covers("\u{e125}"))
        #expect(coverage("Inter, ui-monospace").families == ["Inter", "Puaux"])
        #expect(coverage("'ui-monospace', Inter").families == ["Inter"])
        #expect(coverage("ui-monospace").families == ["Inter"])
    }

    @Test func aMappedAppGlyphDoesNotScheduleSystemFallback() throws {
        let cjk = try FullFontFaceTests.subset(0x4e00, 292)
        let engine = TextSystem(config: FontConfig().fonts([cjk]).families("Puaux", "Puaux"))
        let woke = DispatchSemaphore(value: 0)
        engine.setAsyncFallbackWaker { woke.signal() }
        let text = "一"
        engine.prepareSystemFonts(text, style: .init(size: 16, family: .custom("Puaux")), spans: nil)
        engine.prepareSystemFonts(text, style: .init(size: 16), spans: [TextSpan(text, monospace: true)])
        var style = TextStyle(size: 16)
        style.spanStyles = [SpanStyle(0, 3).family(.named("Puaux"))]
        engine.prepareSystemFonts(text, style: style, spans: nil)
        #expect(engine.asyncSystemFonts.pendingFamilies.isEmpty)
        #expect(!engine.asyncFallbacksReady)
        #expect(woke.wait(timeout: .now() + 0.03) == .timedOut)
        engine.setAsyncFallbackWaker(nil)
    }
    #endif

    #if canImport(CoreText) || os(Linux) || os(Windows)
    @Test func blockAndSpanUseTheSameOrderedFallback() {
        withFontFamilies(sans: "Inter", mono: "Inter") {
            let engine = TextSystem()
            let value = "iiiiiiii"
            func width(_ family: FontFamily, span: String? = nil) -> Float {
                var style = TextStyle(size: 18, family: family)
                if let span { style.spanStyles = [SpanStyle(0, value.utf8.count).family(.named(span))] }
                return engine.shape(text: value, style: style, maxWidth: nil, pixelScale: 2).size.x
            }
            let sans = width(.systemUI)
            let mono = width(.systemMono)
            #expect(abs(mono - sans) > 5)
            for css in ["MissingFont, ui-monospace", "ui-monospace, Inter"] {
                #expect(abs(width(.custom(css)) - mono) < 0.5)
                #expect(abs(width(.systemUI, span: css) - mono) < 0.5)
                #expect(engine.resolvedFamily(for: .custom(css)) == engine.resolvedFamily(for: .systemMono))
            }
            for css in ["Inter, ui-monospace", "'ui-monospace', Inter"] {
                #expect(abs(width(.custom(css)) - sans) < 0.5)
                #expect(abs(width(.systemUI, span: css) - sans) < 0.5)
                #expect(engine.resolvedFamily(for: .custom(css)) == "Inter")
            }
        }
    }
    #endif
}
