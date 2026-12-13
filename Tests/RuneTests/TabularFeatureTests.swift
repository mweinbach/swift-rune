import Testing
@testable import Rune

@Suite("Family features in reusable run caches")
struct TabularFeatureTests {
    // rune-text/src/layout/tabular/tables/mod.rs
    @Test func defaultThenStyleThenCodeLigaturePolicy() {
        let defaults = [FontFeature("kern", 0), FontFeature("liga", 0), FontFeature("zero"),
                        FontFeature("dlig"), FontFeature("not-a-tag")]
        let plain = TextStyle(size: 14).features("'kern' 1, 'zero' 0, 'ss02' 2, 'liga' 1")
        let tags = TabularTableVerifier.activeFeatureTags(style: plain, defaults: defaults)
        #expect(tags.isSuperset(of: ["kern", "liga", "ss02", "dlig", "ccmp", "locl", "mark"]))
        #expect(tags.isDisjoint(with: ["zero", "not-a-tag"]))
        let codeTags = TabularTableVerifier.activeFeatureTags(style: plain.mono(), defaults: defaults)
        #expect(codeTags == tags.subtracting(["liga", "clig", "calt", "dlig"]))
    }

    // A standalone cache can outlive the system that observed a mask. Clearing
    // TextSystem's private templates on a family change isn't sufficient.
    @Test func changingFamilyDefaultsRequiresANewObservation() {
        let system = TextSystem(config: FontConfig())
        let table = TabularCache()
        let style = TextStyle(size: 14).mono().tabularNums()
        #expect(table.lookupOrVerify(text: "00:05", style: style, scale: 1, textSystem: system) == nil)
        #expect(table.count == 1)
        #expect(system.setFamilyFeatures("Inter", "'zero' 1"))
        #expect(table.lookupOrVerify(text: "12:08", style: style, scale: 1, textSystem: system) == nil)
        #expect(table.count == 2)
        #expect(!system.setFamilyFeatures("  INTER ", "zero=1"))
        #expect(table.lookupOrVerify(text: "12:08", style: style, scale: 1, textSystem: system) == nil)
        #expect(table.count == 2)
        _ = system.clearAllFamilyFeatures()
        #expect(table.lookupOrVerify(text: "00:05", style: style, scale: 1, textSystem: system) == nil)
        #expect(table.count == 2)
    }

    @Test func arbitraryFractionsUseTheNativeShaper() {
        let system = TextSystem(config: FontConfig())
        let style = TextStyle(size: 14).mono().tabularNums().features("'frac' 1")
        for digits in ["20/89", "31/97", "42/88"] {
            let shaped = system.layoutLiveTabular(digits, style: style, scale: 1)
            #expect(shaped.glyphs == nil)
            #expect(shaped.layout.drawnText == digits)
        }
    }

    @Test func externalRunCacheCannotUseAnotherSystemsChosenFeatures() {
        let first = TextSystem(config: FontConfig().familyFeatures("Inter", "'ss02' 1"))
        let second = TextSystem(config: FontConfig().familyFeatures("Inter", "'ss03' 1"))
        let cells = RunCellLayoutCache()
        let run = TextRun("Version 0")
        let style = TextStyle(size: 14)
        func lookup(_ system: TextSystem) -> TextRunCellLayout {
            cells.getOrCreate(run: run, textSystem: system, style: style, pixelScale: 1)
        }
        let a = lookup(first)
        let b = lookup(second)
        #expect(a !== b)
        #expect(lookup(first) === a)
        #expect(lookup(second) === b)
    }
}
