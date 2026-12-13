#if canImport(CoreText)
import CoreText
import Foundation
#endif
import OpenCodeTheme
@testable import Rune
import Testing

@Suite("App font selection with the bundled desktop defaults")
struct VariableAppFontTests {
    #if os(Linux) && canImport(CRuneDesktopText)
    @Test func onlyMatchingWeightsAndSlantsPreferThePrivateVariableFamily() throws {
        let registry = DesktopAppFonts()
        let families = ["Inter", "IBM Plex Mono"]
        #expect(registry.variableCandidates(families, weight: 440, italic: false) == families)
        registry.register(OpenCodeTheme.fonts)
        registry.register(OpenCodeTheme.fonts)

        let names = registry.variableCandidates(families, weight: 440, italic: false)
        let first = try #require(names.first)
        #expect(first.hasPrefix("RuneL"))
        #expect(names == [first] + families)
        #expect(registry.variableCandidates(["INTER"], weight: 600, italic: false) == [first, "INTER"])
        #expect(registry.variableCandidates(families, weight: 440, italic: true) == families)
        #expect(registry.variableCandidates(families, weight: 999, italic: false) == families)
    }
    #endif

    #if canImport(CoreText)
    @Test func variableWeightUsesTheSelectedFacesDesignAxes() throws {
        let system = TextSystem(config: FontConfig().fonts(OpenCodeTheme.fonts).systemFonts(false))
        let style = TextStyle(size: 13, weight: 440, family: .custom("Inter"))
            .variations("'opsz' 20").opticalSizing(.fixed(22))
        let font = system.resolveCTFont(style: style, pixelScale: 2)
        let axes = try #require(CTFontCopyVariation(font) as? [NSNumber: Double])
        #expect(axes[NSNumber(value: UInt32(0x6F70737A))] == 22)
    }
    #endif
}
